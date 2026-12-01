#!/usr/bin/env bash
# Read-only SAS token for the "training-data" Blob container, sealed for the training namespace.
#   ./scripts/seal-training-data-sas.sh     (yearly: the token expires after 365 days)
# Permission "r" only: the training job can download the pinned snapshots, not list, change or delete them.
set -euo pipefail
cd "$(dirname "$0")/.."
export KUBECONFIG="${KUBECONFIG:-$HOME/.kube/platform.yaml}"
KUBESEAL="$(command -v kubeseal || echo "$HOME/.local/bin/kubeseal")"
NS=ml-training
OUT=clusters/prod/apps/ml-training/training-data-sas.sealedsecret.yaml
SA="$(terraform -chdir=terraform/envs/prod output -raw storage_account)"
EXPIRY="$(date -u -d '+365 days' +%Y-%m-%dT%H:%MZ)"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT; chmod 700 "$TMP"
az storage container generate-sas --only-show-errors --auth-mode key --account-name "$SA" --name training-data \
  --permissions r --expiry "$EXPIRY" --https-only -o tsv | tr -d '\n' > "$TMP/sas"
[[ -s "$TMP/sas" ]] || { echo "SAS generation failed" >&2; exit 1; }
kubectl create secret generic training-data-sas -n "$NS" --from-file=TRAINING_DATA_SAS="$TMP/sas" \
  --dry-run=client -o yaml \
  | "$KUBESEAL" --controller-name sealed-secrets-controller --controller-namespace kube-system -o yaml > "$OUT"
sed -i "1i # SAS token expires ${EXPIRY}: rotate before with ./scripts/seal-training-data-sas.sh" "$OUT"
echo "wrote $OUT (expires $EXPIRY)"
