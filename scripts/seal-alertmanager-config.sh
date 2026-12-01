#!/usr/bin/env bash
# Fill in clusters/prod/platform/monitoring/alertmanager.yaml.tmpl and seal it for the cluster.
#   ./scripts/seal-alertmanager-config.sh
# Asks for the alert email address and the SMTP password (hidden). Default SMTP = Gmail
# (smtp.gmail.com:587), which needs a Gmail *app password*: https://myaccount.google.com/apppasswords
# Writes clusters/prod/platform/monitoring/manifests/alertmanager-config.sealedsecret.yaml: safe to
# commit, only the cluster's sealed-secrets controller can decrypt it. Nothing is printed in clear.
set -euo pipefail
cd "$(dirname "$0")/.."
export KUBECONFIG="${KUBECONFIG:-$HOME/.kube/platform.yaml}"
KUBESEAL="$(command -v kubeseal || echo "$HOME/.local/bin/kubeseal")"
TMPL=clusters/prod/platform/monitoring/alertmanager.yaml.tmpl
OUT=clusters/prod/platform/monitoring/manifests/alertmanager-config.sealedsecret.yaml
AM_POD=alertmanager-kps-kube-prometheus-stack-alertmanager-0

read -rp  "Send alerts to (email): " ALERT_EMAIL
read -rp  "SMTP login (email) [${ALERT_EMAIL}]: " SMTP_USER; SMTP_USER="${SMTP_USER:-$ALERT_EMAIL}"
read -rp  "SMTP server [smtp.gmail.com:587]: " SMTP_HOST; SMTP_HOST="${SMTP_HOST:-smtp.gmail.com:587}"
read -rsp "SMTP password / Gmail app password (hidden): " SMTP_PASSWORD; echo
SMTP_PASSWORD="${SMTP_PASSWORD//[[:space:]]/}" # Google shows app passwords as "abcd efgh ijkl mnop"
for v in ALERT_EMAIL SMTP_USER; do
  [[ "${!v}" =~ ^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$ ]] || { echo "$v is not an email address" >&2; exit 1; }
done
[[ -n "$SMTP_PASSWORD" ]] || { echo "empty password" >&2; exit 1; }

TMP="$(mktemp)"; trap 'rm -f "$TMP"' EXIT; chmod 600 "$TMP"
ALERT_EMAIL="$ALERT_EMAIL" SMTP_USER="$SMTP_USER" SMTP_HOST="$SMTP_HOST" SMTP_PASSWORD="$SMTP_PASSWORD" \
python3 - "$TMPL" "$TMP" <<'PY'
import os, sys
s = open(sys.argv[1]).read()
for k in ("ALERT_EMAIL", "SMTP_USER", "SMTP_HOST", "SMTP_PASSWORD"):
    s = s.replace(f"__{k}__", os.environ[k])
open(sys.argv[2], "w").write(s)
PY
unset SMTP_PASSWORD

echo "Validating with amtool (inside the Alertmanager pod)..."
kubectl -n monitoring exec -i "$AM_POD" -c alertmanager -- amtool check-config /dev/stdin < "$TMP" | grep -E "SUCCESS|FAILED|error" || true
kubectl -n monitoring exec -i "$AM_POD" -c alertmanager -- amtool check-config /dev/stdin < "$TMP" >/dev/null

kubectl create secret generic alertmanager-config -n monitoring \
  --from-file=alertmanager.yaml="$TMP" --dry-run=client -o yaml \
  | "$KUBESEAL" --controller-name sealed-secrets-controller --controller-namespace kube-system -o yaml > "$OUT"
echo "Wrote $OUT"
