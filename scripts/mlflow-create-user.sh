#!/usr/bin/env bash
# Create (or rotate the password of) an MLflow user and seal its credentials for one namespace.
#   ./scripts/mlflow-create-user.sh <username> <namespace> <output .sealedsecret.yaml>
#   e.g. ./scripts/mlflow-create-user.sh trainer ml-training clusters/prod/apps/ml-training/mlflow-trainer.sealedsecret.yaml
#
# The Secret "mlflow-<username>" holds MLFLOW_TRACKING_USERNAME / MLFLOW_TRACKING_PASSWORD, the variables
# the MLflow client reads. New users have NO permissions (default_permission = NO_PERMISSIONS): a user
# gets MANAGE on what it creates; anything else is granted explicitly (see docs/mlflow.md#identities).
# Nothing is printed in clear; the password is never on a command line (it goes through 0600 files).
set -euo pipefail
cd "$(dirname "$0")/.."
export KUBECONFIG="${KUBECONFIG:-$HOME/.kube/platform.yaml}"
KUBESEAL="$(command -v kubeseal || echo "$HOME/.local/bin/kubeseal")"
USER_NAME="${1:?username}"; NS="${2:?namespace}"; OUT="${3:?output file}"
[[ "$USER_NAME" =~ ^[a-z][a-z0-9-]{2,30}$ ]] || { echo "bad username" >&2; exit 2; }
URL=https://mlflow.platform-infra.duckdns.org
ADMIN_PW_FILE="$HOME/.config/platform/mlflow-admin.password"

TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT; chmod 700 "$TMP"
printf 'machine mlflow.platform-infra.duckdns.org login admin password %s\n' "$(cat "$ADMIN_PW_FILE")" > "$TMP/netrc"
PW="$(openssl rand -base64 33 | tr -d '/+=\n' | cut -c1-32)"
printf '%s' "$PW" > "$TMP/pw"
python3 -c 'import json,sys; print(json.dumps({"username": sys.argv[1], "password": open(sys.argv[2]).read()}))' \
  "$USER_NAME" "$TMP/pw" > "$TMP/body.json"
unset PW

api() { curl -sS --max-time 60 --netrc-file "$TMP/netrc" -o "$TMP/resp" -w '%{http_code}' -H 'Content-Type: application/json' "$@"; }
code="$(api -X POST "$URL/api/2.0/mlflow/users/create" --data @"$TMP/body.json")"
if [[ "$code" == 200 ]]; then
  echo "created MLflow user $USER_NAME"
elif grep -q RESOURCE_ALREADY_EXISTS "$TMP/resp"; then
  code="$(api -X PATCH "$URL/api/2.0/mlflow/users/update-password" --data @"$TMP/body.json")"
  [[ "$code" == 200 ]] || { echo "update-password failed: HTTP $code" >&2; exit 1; }
  echo "MLflow user $USER_NAME exists: password rotated (restart its pods after the new secret syncs)"
else
  echo "create user failed: HTTP $code $(head -c 200 "$TMP/resp")" >&2; exit 1
fi

printf '%s' "$USER_NAME" > "$TMP/user"
kubectl create secret generic "mlflow-$USER_NAME" -n "$NS" \
  --from-file=MLFLOW_TRACKING_USERNAME="$TMP/user" --from-file=MLFLOW_TRACKING_PASSWORD="$TMP/pw" \
  --dry-run=client -o yaml \
  | "$KUBESEAL" --controller-name sealed-secrets-controller --controller-namespace kube-system -o yaml > "$OUT"
echo "wrote $OUT"
