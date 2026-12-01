#!/usr/bin/env bash
# Let ai-service CI push image-tag bumps into platform-infra, and nothing else:
# a write deploy key on platform-infra only, whose private half is a secret in ai-service.
# The private key exists only in a temp dir during this script, then is deleted.
#
#   ./scripts/setup-ai-service-deploy-key.sh <owner>
set -euo pipefail

OWNER="${1:?usage: $0 <github-owner>}"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

ssh-keygen -q -t ed25519 -N "" -C "ai-service-ci -> platform-infra" -f "$tmp/key"
gh repo deploy-key add "$tmp/key.pub" -R "$OWNER/platform-infra" --allow-write --title "ai-service-ci"
gh secret set PLATFORM_INFRA_DEPLOY_KEY -R "$OWNER/ai-service" < "$tmp/key"

gh repo deploy-key list -R "$OWNER/platform-infra"
gh secret list -R "$OWNER/ai-service"
