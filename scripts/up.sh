#!/usr/bin/env bash
# Bring the platform back to its declared state.
# Use it after a Spot eviction, after auto-shutdown, or any time something drifted.
#
#   ./scripts/up.sh          start stopped/evicted VMs, then terraform apply
#   ./scripts/up.sh --down   deallocate all VMs (stop paying for compute)
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TF_DIR="$ROOT/terraform/envs/prod"
RG="rg-platform-prod"

vm_ids_not_running() {
  az vm list -g "$RG" -d --query "[?powerState!='VM running'].id" -o tsv 2>/dev/null || true
}

if [[ "${1:-}" == "--down" ]]; then
  ids=$(az vm list -g "$RG" --query "[].id" -o tsv)
  [[ -n "$ids" ]] && az vm deallocate --ids $ids
  echo "All VMs deallocated."
  exit 0
fi

# 1. Start whatever exists but is stopped (Spot eviction / auto-shutdown).
#    A Spot start can fail with a capacity error; retry a few times before giving up.
ids=$(vm_ids_not_running)
if [[ -n "$ids" ]]; then
  for attempt in 1 2 3 4 5; do
    echo "Starting VMs (attempt $attempt)..."
    if az vm start --ids $ids; then break; fi
    if [[ $attempt -eq 5 ]]; then
      echo "Spot capacity still unavailable. Try later, or change that node's zone in terraform.tfvars." >&2
      exit 1
    fi
    sleep 60
    ids=$(vm_ids_not_running)
    [[ -z "$ids" ]] && break
  done
fi

# 2. Recreate anything missing and fix anything that drifted.
cd "$TF_DIR"
terraform init -input=false -backend-config=backend.hcl >/dev/null
terraform apply -input=false -auto-approve

# 3. DNS: a rebuilt server has a new public IP. Skipped (with a warning) if no DuckDNS token is set up.
"$ROOT/scripts/duckdns-update.sh" || echo "WARNING: DuckDNS not updated; HTTPS names may point at an old IP." >&2

# 4. Re-run the cluster playbook, which is idempotent, so it's safe every time.
terraform output -raw ansible_inventory > "$ROOT/ansible/inventory.ini"
ANSIBLE_CONFIG="$ROOT/ansible/ansible.cfg" \
  ansible-playbook -i "$ROOT/ansible/inventory.ini" "$ROOT/ansible/playbooks/k3s.yml"

# 5. Platform components (idempotent helm upgrade --install) and the Let's Encrypt issuers.
export KUBECONFIG="${KUBECONFIG:-$HOME/.kube/platform.yaml}"
"$ROOT/scripts/install-platform.sh"
kubectl apply -f "$ROOT/clusters/prod/platform/cert-manager/cluster-issuers.yaml"

terraform output nodes
