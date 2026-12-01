#!/usr/bin/env bash
# Install the cluster's platform components with pinned chart versions.
# Idempotent (helm upgrade --install). ArgoCD takes these over in step 3.
#
#   KUBECONFIG=~/.kube/platform.yaml ./scripts/install-platform.sh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
VALUES="$ROOT/clusters/prod/platform"

CERT_MANAGER_VERSION="v1.21.3"
SEALED_SECRETS_VERSION="2.22.0" # app v0.41.2

helm repo add jetstack https://charts.jetstack.io >/dev/null
helm repo add sealed-secrets https://bitnami.github.io/sealed-secrets >/dev/null
helm repo update jetstack sealed-secrets >/dev/null

helm upgrade --install cert-manager jetstack/cert-manager \
  --namespace cert-manager --create-namespace \
  --version "$CERT_MANAGER_VERSION" \
  -f "$VALUES/cert-manager/values.yaml" --wait

helm upgrade --install sealed-secrets sealed-secrets/sealed-secrets \
  --namespace kube-system \
  --version "$SEALED_SECRETS_VERSION" \
  -f "$VALUES/sealed-secrets/values.yaml" --wait

kubectl get pods -n cert-manager
kubectl get pods -n kube-system -l app.kubernetes.io/name=sealed-secrets
