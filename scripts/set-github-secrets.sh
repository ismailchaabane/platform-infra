#!/usr/bin/env bash
# Copy the VM-power identity (terraform/bootstrap output) into the repo's GitHub Actions secrets.
# Values are piped straight from Terraform to gh and never printed.
#
#   ./scripts/set-github-secrets.sh owner/repo
set -euo pipefail

REPO="${1:?usage: $0 owner/repo}"
cd "$(dirname "$0")/../terraform/bootstrap"

json="$(terraform output -json github_actions_azure)"
for key in AZURE_CLIENT_ID AZURE_TENANT_ID AZURE_SUBSCRIPTION_ID; do
  python3 -c "import sys, json; sys.stdout.write(json.loads(sys.argv[1])[sys.argv[2]])" "$json" "$key" |
    gh secret set "$key" -R "$REPO"
done
gh secret list -R "$REPO"
