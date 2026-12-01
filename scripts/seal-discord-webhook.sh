#!/usr/bin/env bash
# Seal the Discord webhook URL for Alertmanager, without it ever touching the terminal history,
# the chat or git in clear text.
#   ./scripts/seal-discord-webhook.sh            (prompts, input hidden)
# Writes clusters/prod/platform/monitoring/manifests/alertmanager-discord.sealedsecret.yaml
# (safe to commit: only the cluster's sealed-secrets controller can decrypt it).
set -euo pipefail
cd "$(dirname "$0")/.."
export KUBECONFIG="${KUBECONFIG:-$HOME/.kube/platform.yaml}"
KUBESEAL="$(command -v kubeseal || echo "$HOME/.local/bin/kubeseal")"
OUT=clusters/prod/platform/monitoring/manifests/alertmanager-discord.sealedsecret.yaml

read -rsp "Discord webhook URL (hidden): " URL; echo
URL="${URL//[[:space:]]/}"
if [[ ! "$URL" =~ ^https://(discord|discordapp)\.com/api/webhooks/[0-9]+/[A-Za-z0-9_-]+$ ]]; then
  echo "That doesn't look like a Discord webhook URL (https://discord.com/api/webhooks/<id>/<token>)." >&2
  exit 1
fi

# printf '%s': no trailing newline in the secret (troubleshooting #19).
kubectl create secret generic alertmanager-discord -n monitoring \
  --from-literal=webhook-url="$(printf '%s' "$URL")" --dry-run=client -o yaml \
  | "$KUBESEAL" --controller-name sealed-secrets-controller --controller-namespace kube-system -o yaml > "$OUT"
unset URL
echo "Wrote $OUT"
