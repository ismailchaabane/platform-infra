#!/usr/bin/env bash
# Grant an MLflow user a permission on one resource (MLflow 3.18 unified grant API, /api/3.0).
#   ./scripts/mlflow-grant.sh <username> <registered_model|experiment> <name or id> <READ|EDIT|MANAGE>
#   e.g. ./scripts/mlflow-grant.sh ai-service registered_model phishing-url-detector READ
#        ./scripts/mlflow-grant.sh ai-service experiment 2 READ   # model files are served via the experiment
# Prints the user's grants afterwards. The admin password goes through a 0600 netrc file, never argv.
set -euo pipefail
USER_NAME="${1:?username}"; TYPE="${2:?resource type}"; ID="${3:?resource id}"; PERM="${4:?permission}"
[[ "$PERM" =~ ^(READ|EDIT|MANAGE|NO_PERMISSIONS)$ ]] || { echo "bad permission" >&2; exit 2; }
URL=https://mlflow.platform-infra.duckdns.org/api/3.0/mlflow/users/permissions
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT; chmod 700 "$TMP"
printf 'machine mlflow.platform-infra.duckdns.org login admin password %s\n' \
  "$(cat "$HOME/.config/platform/mlflow-admin.password")" > "$TMP/netrc"
python3 -c 'import json,sys; print(json.dumps(dict(zip(["username","resource_type","resource_id","permission"], sys.argv[1:]))))' \
  "$USER_NAME" "$TYPE" "$ID" "$PERM" > "$TMP/body.json"
code="$(curl -sS --max-time 60 --netrc-file "$TMP/netrc" -o "$TMP/resp" -w '%{http_code}' \
  -H 'Content-Type: application/json' -X POST "$URL/grant" --data @"$TMP/body.json")"
if [[ "$code" != 200 ]] && grep -q RESOURCE_ALREADY_EXISTS "$TMP/resp"; then
  echo "already granted (to change the level: revoke first, or use the MLflow UI)"; code=200
fi
[[ "$code" == 200 ]] || { echo "grant failed: HTTP $code $(head -c 200 "$TMP/resp")" >&2; exit 1; }
curl -sS --max-time 60 --netrc-file "$TMP/netrc" -G "$URL/list" --data-urlencode "username=$USER_NAME" \
  | python3 -c 'import json,sys; [print("%-17s %-25s %s" % (p["resource_type"], p["resource_pattern"], p["permission"])) for p in json.load(sys.stdin)["permissions"]]'
