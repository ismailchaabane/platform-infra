#!/usr/bin/env bash
# Restore drill: restore the latest MLflow backup into a throwaway Postgres and compare it with live.
#   ./scripts/mlflow-restore-test.sh            # latest backup
#   ./scripts/mlflow-restore-test.sh <prefix>   # e.g. mlflow/2026-12-01T2307Z
# Uses a read-only SAS valid for 1 hour (never printed), a temporary namespace "restore-test" that is
# deleted at the end, and never touches the live database (live counts are read-only queries).
# For a REAL restore (data loss), see docs/runbook.md#mlflow-restore.
set -euo pipefail
cd "$(dirname "$0")/.."
export KUBECONFIG="${KUBECONFIG:-$HOME/.kube/platform.yaml}"
SA="$(terraform -chdir=terraform/envs/prod output -raw storage_account)"
NS=restore-test
IMAGE=postgres:18.7-alpine

PREFIX="${1:-}"
if [[ -z "$PREFIX" ]]; then
  PREFIX="$(az storage blob list --only-show-errors --auth-mode key --account-name "$SA" -c db-backups \
              --prefix mlflow/ --query "[?ends_with(name, 'mlflow.dump')].name" -o tsv | sort | tail -1)"
  PREFIX="${PREFIX%/mlflow.dump}"
fi
[[ -n "$PREFIX" ]] || { echo "no backup found in db-backups/mlflow/" >&2; exit 1; }
echo "backup: db-backups/$PREFIX"

EXPIRY="$(date -u -d '+1 hour' +%Y-%m-%dT%H:%MZ)"
SAS="$(az storage container generate-sas --only-show-errors --auth-mode key --account-name "$SA" \
         --name db-backups --permissions r --expiry "$EXPIRY" --https-only -o tsv)"

cleanup() { kubectl delete ns "$NS" --wait=false >/dev/null 2>&1 || true; }
trap cleanup EXIT
kubectl create ns "$NS" >/dev/null
kubectl label ns "$NS" pod-security.kubernetes.io/enforce=restricted >/dev/null
printf '%s' "https://${SA}.blob.core.windows.net/db-backups?${SAS}" \
  | kubectl -n "$NS" create secret generic restore-sas --from-file=URL=/dev/stdin >/dev/null
unset SAS

QUERIES="select 'experiments', count(*) from experiments union all select 'runs', count(*) from runs union all select 'metrics', count(*) from metrics union all select 'registered_models', count(*) from registered_models union all select 'model_versions', count(*) from model_versions"
AUTH_QUERY="select 'users', count(*) from users"

kubectl -n "$NS" apply -f - >/dev/null <<EOF
apiVersion: v1
kind: Pod
metadata: { name: restore }
spec:
  restartPolicy: Never
  automountServiceAccountToken: false
  securityContext: { runAsNonRoot: true, runAsUser: 70, runAsGroup: 70, seccompProfile: { type: RuntimeDefault } }
  containers:
    - name: restore
      image: $IMAGE
      env:
        - name: URL
          valueFrom: { secretKeyRef: { name: restore-sas, key: URL } }
        - { name: PREFIX, value: "$PREFIX" }
        - { name: PGDATA, value: /tmp/pg }
      command:
        - sh
        - -ec
        - |
          base="\${URL%%\?*}"; sas="\${URL#*\?}"
          initdb -U postgres --auth=trust >/dev/null
          pg_ctl -w -l /tmp/pg.log -o "-c listen_addresses='' -k /tmp" start >/dev/null
          for db in mlflow mlflow_auth; do
            wget -q -O "/tmp/\$db.dump" "\$base/\$PREFIX/\$db.dump?\$sas"
            createdb -h /tmp -U postgres "\$db"
            pg_restore -h /tmp -U postgres -d "\$db" --no-owner --exit-on-error "/tmp/\$db.dump"
          done
          echo "=== restored"
          psql -h /tmp -U postgres -d mlflow -tA -F ' ' -c "$QUERIES"
          psql -h /tmp -U postgres -d mlflow_auth -tA -F ' ' -c "$AUTH_QUERY"
      resources:
        requests: { cpu: 100m, memory: 128Mi }
        limits: { memory: 512Mi }
      securityContext: { allowPrivilegeEscalation: false, capabilities: { drop: ["ALL"] } }
      volumeMounts: [{ name: tmp, mountPath: /tmp }]
  volumes: [{ name: tmp, emptyDir: {} }]
EOF

kubectl -n "$NS" wait --for=jsonpath='{.status.phase}'=Succeeded pod/restore --timeout=300s >/dev/null \
  || { kubectl -n "$NS" logs restore; echo "RESTORE FAILED" >&2; exit 1; }
RESTORED="$(kubectl -n "$NS" logs restore | sed -n '/=== restored/,$p' | tail -n +2)"

LIVE="$(kubectl -n mlflow exec mlflow-postgres-0 -- psql -U mlflow -d mlflow -tA -F ' ' -c "$QUERIES";
        kubectl -n mlflow exec mlflow-postgres-0 -- psql -U mlflow -d mlflow_auth -tA -F ' ' -c "$AUTH_QUERY")"

printf '%-20s %10s %10s\n' table restored live
paste -d' ' <(echo "$RESTORED") <(echo "$LIVE" | awk '{print $2}') | awk '{printf "%-20s %10s %10s\n", $1, $2, $3}'
echo "(live can be ahead of the backup: anything logged since $PREFIX)"
echo "RESTORE OK"
