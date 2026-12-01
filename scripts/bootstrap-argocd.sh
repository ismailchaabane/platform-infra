#!/usr/bin/env bash
# One-time GitOps bootstrap: install ArgoCD, set the admin password, apply the root app-of-apps.
# After this, everything in clusters/prod/ is deployed by ArgoCD from git, including ArgoCD itself.
# Idempotent: safe to re-run (e.g. after a rebuild; up.sh calls it).
#
#   KUBECONFIG=~/.kube/platform.yaml ./scripts/bootstrap-argocd.sh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
ARGOCD_CHART_VERSION="10.20.2" # keep equal to clusters/prod/argocd/apps/argocd.yaml
PASSWORD_FILE="${ARGOCD_PASSWORD_FILE:-$HOME/.config/platform/argocd-admin.password}"

helm repo add argo https://argoproj.github.io/argo-helm >/dev/null
helm repo update argo >/dev/null

if ! kubectl get deploy -n argocd argocd-server >/dev/null 2>&1; then
  helm upgrade --install argocd argo/argo-cd \
    --namespace argocd --create-namespace \
    --version "$ARGOCD_CHART_VERSION" \
    -f "$ROOT/clusters/prod/argocd/values.yaml" --wait --timeout 10m
fi

# Admin password: random, kept only on this machine (never in git), set as a bcrypt hash.
if [[ ! -s "$PASSWORD_FILE" ]]; then
  mkdir -p "$(dirname "$PASSWORD_FILE")"
  python3 -c 'import secrets; print(secrets.token_urlsafe(24), end="")' > "$PASSWORD_FILE"
  chmod 600 "$PASSWORD_FILE"
fi
hash=$(python3 -c 'import sys, bcrypt; print(bcrypt.hashpw(open(sys.argv[1], "rb").read(), bcrypt.gensalt()).decode())' "$PASSWORD_FILE")
kubectl -n argocd patch secret argocd-secret --type merge \
  -p "{\"stringData\": {\"admin.password\": \"$hash\", \"admin.passwordMtime\": \"$(date -u +%FT%TZ)\"}}" >/dev/null
kubectl -n argocd delete secret argocd-initial-admin-secret --ignore-not-found >/dev/null

kubectl apply -f "$ROOT/clusters/prod/argocd/root.yaml"
echo "ArgoCD: https://$(grep -m1 'domain:' "$ROOT/clusters/prod/argocd/values.yaml" | awk '{print $2}')  user: admin  password: $PASSWORD_FILE"
