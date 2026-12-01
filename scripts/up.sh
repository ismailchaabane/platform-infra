#!/usr/bin/env bash
# Bring the platform back to its declared state.
# Use it after a Spot eviction, after auto-shutdown, or any time something drifted.
#
#   ./scripts/up.sh          start VMs, fix firewall for a new home IP, terraform apply,
#                            Ansible, ArgoCD; waits until every app is Synced/Healthy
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

# 2. Your home IP may have changed since last time; SSH (22) and the k8s API (6443) only accept
#    admin_cidrs. If the current IP isn't there, replace the list with it (old file kept as .bak).
cd "$TF_DIR"
my_ip=$(curl -fsS --max-time 10 https://ifconfig.me || true)
if [[ "$my_ip" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]] && ! grep -q "\"$my_ip/32\"" terraform.tfvars; then
  echo "Your public IP changed: allowing only the new one for SSH and kubectl."
  cp terraform.tfvars terraform.tfvars.bak
  sed -i -E "s|^admin_cidrs *=.*|admin_cidrs = [\"$my_ip/32\"]|" terraform.tfvars
fi

# 3. Recreate anything missing and fix anything that drifted.
terraform init -input=false -backend-config=backend.hcl >/dev/null
terraform apply -input=false -auto-approve

# 4. DNS: a rebuilt server has a new public IP. Skipped (with a warning) if no DuckDNS token is set up.
"$ROOT/scripts/duckdns-update.sh" || echo "WARNING: DuckDNS not updated; HTTPS names may point at an old IP." >&2

# 5. Re-run the cluster playbook, which is idempotent, so it's safe every time.
terraform output -raw ansible_inventory > "$ROOT/ansible/inventory.ini"
ANSIBLE_CONFIG="$ROOT/ansible/ansible.cfg" \
  ansible-playbook -i "$ROOT/ansible/inventory.ini" "$ROOT/ansible/playbooks/k3s.yml"

# 6. GitOps: install ArgoCD (if missing) and the root app; ArgoCD deploys everything else from git.
export KUBECONFIG="${KUBECONFIG:-$HOME/.kube/platform.yaml}"
"$ROOT/scripts/bootstrap-argocd.sh"

# 7. Wait until ArgoCD reports every app Synced + Healthy, then show the state.
echo "Waiting for ArgoCD apps to be Synced/Healthy..."
for _ in $(seq 1 60); do
  not_ok=$(kubectl -n argocd get applications -o jsonpath='{range .items[*]}{.status.sync.status}/{.status.health.status}{"\n"}{end}' | grep -vc '^Synced/Healthy$' || true)
  [[ "$not_ok" == "0" ]] && break
  sleep 10
done
kubectl get nodes
kubectl -n argocd get applications
[[ "$not_ok" == "0" ]] && echo "Platform is up." || echo "WARNING: some apps are not Synced/Healthy yet (see above)." >&2
