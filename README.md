# platform-infra

Infrastructure and cluster configuration for a production-style platform on Azure that runs an ML model
(trained, versioned in MLflow, served, monitored against SLOs, and broken on purpose to measure recovery).

**Status:** steps 1–2 done (Terraform infrastructure, hardened k3s cluster with HTTPS). GitOps, observability
and the model come next.

## Architecture (so far)

| Layer | What |
|---|---|
| Azure (Terraform) | VNet + subnet, NSG (80/443 public; 22 and 6443 admin IP only), 2 × `Standard_D2s_v3`, static public IPs, storage for backups / MLflow artifacts / training data, $15 budget alert, remote state in Azure Blob |
| Nodes | `k3s-server`: regular price (control plane, never evicted) · `k3s-agent`: **Spot** (cheap; evictions are used as chaos experiments) |
| OS (Ansible) | Ubuntu 24.04, unattended-upgrades, SSH keys only, fail2ban, UFW |
| Cluster | k3s, Traefik ingress, cert-manager (Let's Encrypt), Sealed Secrets |

## Layout

```
terraform/
  bootstrap/        remote-state storage account + budget (applied once)
  modules/          network, vm, storage
  envs/prod/        the environment
ansible/            node hardening + k3s install (idempotent)
clusters/prod/      what runs in the cluster (ArgoCD will sync this)
scripts/            up.sh (bring everything back), install-platform.sh
docs/               troubleshooting.md: every problem hit and how it was fixed
```

## Rebuild from zero

```bash
# 1. Remote state (once)
cd terraform/bootstrap && cp terraform.tfvars.example terraform.tfvars   # fill in
terraform init && terraform apply
terraform output -raw backend_hcl > ../envs/prod/backend.hcl

# 2. Infrastructure
cd ../envs/prod && cp terraform.tfvars.example terraform.tfvars          # fill in
terraform init -backend-config=backend.hcl
terraform apply

# 3. Nodes + k3s (writes ~/.kube/platform.yaml)
terraform output -raw ansible_inventory > ../../../ansible/inventory.ini
cd ../../../ansible && ansible-playbook playbooks/k3s.yml

# 4. Platform components
cd .. && KUBECONFIG=~/.kube/platform.yaml ./scripts/install-platform.sh
kubectl apply -f clusters/prod/platform/cert-manager/cluster-issuers.yaml
```

Stop paying for compute when not working: `./scripts/up.sh --down`. Bring it back: `./scripts/up.sh`.

## Problems solved

See [docs/troubleshooting.md](docs/troubleshooting.md): Spot quota and capacity limits, a zonal public IP
that Azure refused to delete, a Spot VM that never finished provisioning, a region without auto-shutdown,
and pods that couldn't reach the Kubernetes API.
