#!/usr/bin/env bash
# Generate and seal the MLflow secrets. Nothing is printed in clear.
#   ./scripts/seal-mlflow-secrets.sh all   # first install: passwords + SAS tokens
#   ./scripts/seal-mlflow-secrets.sh sas   # yearly: new SAS tokens only (see docs/runbook.md#mlflow)
#
# Writes into clusters/prod/platform/mlflow/ (safe to commit, only the cluster can decrypt):
#   mlflow-postgres.sealedsecret.yaml  POSTGRES_PASSWORD
#   mlflow-server.sealedsecret.yaml    MLFLOW_BACKEND_STORE_URI, MLFLOW_AUTH_ADMIN_PASSWORD,
#                                      MLFLOW_FLASK_SERVER_SECRET_KEY, basic_auth.ini
#   mlflow-blob-sas.sealedsecret.yaml  AZURE_STORAGE_CONNECTION_STRING  (mlflow-artifacts: read/add/create/write/delete/list)
#                                      BACKUP_CONTAINER_URL             (db-backups: create/write only, no read/delete)
# The MLflow admin password is also saved to ~/.config/platform/mlflow-admin.password (0600, no newline).
#
# "all" refuses to run once Postgres has data: POSTGRES_PASSWORD is only read on first init, so a new
# value would no longer match the database. Rotating it means ALTER USER inside Postgres first.
set -euo pipefail
cd "$(dirname "$0")/.."
export KUBECONFIG="${KUBECONFIG:-$HOME/.kube/platform.yaml}"
KUBESEAL="$(command -v kubeseal || echo "$HOME/.local/bin/kubeseal")"
NS=mlflow
DIR=clusters/prod/platform/mlflow
MODE="${1:-}"
[[ "$MODE" == all || "$MODE" == sas ]] || { echo "usage: $0 all|sas" >&2; exit 2; }

seal() { # seal <secret-name> <out-file> [kubectl create secret args...]
  local name="$1" out="$2"; shift 2
  kubectl create secret generic "$name" -n "$NS" "$@" --dry-run=client -o yaml \
    | "$KUBESEAL" --controller-name sealed-secrets-controller --controller-namespace kube-system -o yaml > "$out"
  echo "wrote $out"
}

TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT; chmod 700 "$TMP"

if [[ "$MODE" == all ]]; then
  if kubectl -n "$NS" get pvc data-mlflow-postgres-0 >/dev/null 2>&1; then
    echo "Postgres volume already exists: refusing to generate a new DB password (see header)." >&2; exit 1
  fi
  PG_PASSWORD="$(openssl rand -hex 24)"        # hex: safe inside a URI without escaping
  ADMIN_PASSWORD="$(openssl rand -base64 33 | tr -d '/+=\n' | cut -c1-32)"
  FLASK_KEY="$(openssl rand -hex 32)"

  printf '%s' "$PG_PASSWORD" > "$TMP/pg"
  seal mlflow-postgres "$DIR/mlflow-postgres.sealedsecret.yaml" --from-file=POSTGRES_PASSWORD="$TMP/pg"

  cat > "$TMP/basic_auth.ini" <<EOF
[mlflow]
default_permission = NO_PERMISSIONS
database_uri = postgresql://mlflow:${PG_PASSWORD}@mlflow-postgres:5432/mlflow_auth
admin_username = admin
authorization_function = mlflow.server.auth:authenticate_request_basic_auth
grant_default_workspace_access = false
EOF
  printf '%s' "postgresql://mlflow:${PG_PASSWORD}@mlflow-postgres:5432/mlflow" > "$TMP/uri"
  printf '%s' "$ADMIN_PASSWORD" > "$TMP/admin"
  printf '%s' "$FLASK_KEY" > "$TMP/flask"
  seal mlflow-server "$DIR/mlflow-server.sealedsecret.yaml" \
    --from-file=MLFLOW_BACKEND_STORE_URI="$TMP/uri" \
    --from-file=MLFLOW_AUTH_ADMIN_PASSWORD="$TMP/admin" \
    --from-file=MLFLOW_FLASK_SERVER_SECRET_KEY="$TMP/flask" \
    --from-file=basic_auth.ini="$TMP/basic_auth.ini"

  install -m 700 -d "$HOME/.config/platform"
  install -m 600 "$TMP/admin" "$HOME/.config/platform/mlflow-admin.password"
  echo "saved MLflow admin password to ~/.config/platform/mlflow-admin.password"
  unset PG_PASSWORD ADMIN_PASSWORD FLASK_KEY
fi

# SAS tokens: service SAS on one container each, HTTPS only, 1 year.
SA="$(terraform -chdir=terraform/envs/prod output -raw storage_account)"
EXPIRY="$(date -u -d '+365 days' +%Y-%m-%dT%H:%MZ)"
sas() { az storage container generate-sas --only-show-errors --auth-mode key --account-name "$SA" \
          --name "$1" --permissions "$2" --expiry "$EXPIRY" --https-only -o tsv; }
ART_SAS="$(sas mlflow-artifacts racwdl)"
BAK_SAS="$(sas db-backups cw)"
[[ -n "$ART_SAS" && -n "$BAK_SAS" ]] || { echo "SAS generation failed" >&2; exit 1; }
printf '%s' "BlobEndpoint=https://${SA}.blob.core.windows.net/;SharedAccessSignature=${ART_SAS}" > "$TMP/art"
printf '%s' "https://${SA}.blob.core.windows.net/db-backups?${BAK_SAS}" > "$TMP/bak"
unset ART_SAS BAK_SAS
seal mlflow-blob-sas "$DIR/mlflow-blob-sas.sealedsecret.yaml" \
  --from-file=AZURE_STORAGE_CONNECTION_STRING="$TMP/art" \
  --from-file=BACKUP_CONTAINER_URL="$TMP/bak"
# Record the expiry (not secret) where the runbook and the next rotation can find it.
sed -i "1i # SAS tokens expire ${EXPIRY}: rotate before with ./scripts/seal-mlflow-secrets.sh sas" "$DIR/mlflow-blob-sas.sealedsecret.yaml"
echo "SAS expiry: $EXPIRY"
