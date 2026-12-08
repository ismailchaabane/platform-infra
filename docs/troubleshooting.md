# Troubleshooting log

Every real problem hit while building the platform: what happened, why, and how it was fixed.
Newest at the bottom. Screenshots referenced are in the project's `screenshots/` folder.

| # | Date | Step | Problem | Fix |
|---|---|---|---|---|
| 1 | 2026-11-30 | 1 · Terraform | Spot quota too small for two Spot nodes | Server on regular price, agent on Spot |
| 2 | 2026-11-30 | 1 · Terraform | `terraform validate`: "Module not installed" | `terraform init -backend=false` before validate |
| 3 | 2026-11-30 | 1 · Setup | SSH key saved inside the repo folder | Moved to `~/.ssh/id_ed25519` |
| 4 | 2026-12-01 | 1 · Terraform | Spot VM: `SkuNotAvailable` in zone 2 | Agent moved to zone 3 |
| 5 | 2026-12-01 | 1 · Terraform | `PublicIPAddressCannotBeDeleted` on zone change | `replace_triggered_by` on the NIC |
| 6 | 2026-12-01 | 1 · Terraform | Spot VM: `OSProvisioningTimedOut` | Deleted the broken VM, re-applied; boot diagnostics added |
| 7 | 2026-12-01 | 1 · Terraform | Auto-shutdown: `LocationNotAvailableForResourceType` | Disabled (`auto_shutdown_time = null`) |
| 8 | 2026-12-01 | 1 · Git | Real email inside a public `.example` file | Replaced with a placeholder before the first commit |
| 9 | 2026-12-01 | 2 · k3s | Pods can't reach the Kubernetes API (`10.43.0.1:443` timeout) | `advertise-address` = private IP |
| 10 | 2026-12-01 | 2 · Helm | Sealed Secrets chart repo returns 404 | Chart moved to `bitnami.github.io/sealed-secrets` |
| 11 | 2026-12-01 | 1 · CI | `tflint` fails: no SSH public key on the runner | Throwaway key generated in the workflow |
| 12 | 2026-12-01 | 1 · Automation | Tenant blocks app registrations (needed for GitHub → Azure login) | User-assigned managed identity + federated credential |
| 13 | 2026-12-01 | 1 · Automation | `AADSTS700213`: no matching federated identity (GitHub sends IDs in the subject) | Subject set to the `owner@id/repo@id` form |
| 14 | 2026-12-01 | 1 · Automation | `AuthorizationFailed` on `networkInterfaces/read` in the workflow | Two read-only permissions added to the custom role |
| 15 | 2026-12-01 | 3 · ai-service | pytest: `ModuleNotFoundError: No module named 'app'` | `pythonpath = ["."]` in pytest config |
| 16 | 2026-12-01 | 3 · GitOps | Two installers for the same components (Helm script + ArgoCD) | ArgoCD adopted them; script and Helm records removed |
| 17 | 2026-12-01 | 3 · GitOps | Requests failed (`502`, timeouts) during rollouts | `preStop` sleep 5 s; 0 failed in the next two rollouts |
| 18 | 2026-12-01 | 4 · ArgoCD | ArgoCD stuck "Progressing" after adding kube-prometheus-stack | Controller memory 512Mi→1536Mi limit |
| 19 | 2026-12-01 | 4 · Grafana | Admin password from the SealedSecret rejected (401) | Trailing newline removed, resealed |
| 20 | 2026-12-01 | 4 · Grafana | Every PVC shows twice; local-path "PVC usage" is the node disk | Filter `job="kubelet"`; TSDB-size rule for Prometheus |
| 21 | 2026-12-01 | 4 · Uptime | UptimeRobot: ai-service down with `405` | `/health` and `/ready` accept `HEAD` |
| 22 | 2026-12-01 | 5 · MLflow | `ModuleNotFoundError: No module named 'psycopg'` | Image uses psycopg 3 (SQLAlchemy 2.1 default driver) |
| 23 | 2026-12-01 | 5 · MLflow | MLflow server `OOMKilled` at 1.5 Gi | 1 worker, job runner + AI gateway off: 379 Mi |
| 24 | 2026-12-02 | 5 · MLflow | Backup job: Postgres "Connection refused" on every attempt | Wait for Postgres: NetworkPolicy reaches new pods after ~2 s |
| 25 | 2026-12-02 | 5 · Workstation | Every download times out (pip, curl, gh) but kubectl works | Slow NAT DNS (10–30 s per lookup); worked around, fix noted |
| 26 | 2026-12-02 | 5 · Training | First training Job: `ModuleNotFoundError: No module named 'skops'` at `log_model` | skops kept, trusted-types list in our code (not read from the model), save+load test |
| 27 | 2026-12-04 | 1 · Terraform | Local DNS died mid-apply: `Failed to persist state to backend`, lock not released | `terraform state push errored.tfstate`, then `force-unlock` only if still locked |
| 28 | 2026-12-05 | 5 · Training | skops model 538 MB, 38 s to save, 31 s to load (training stalled) | Hashed n-grams (no vocabulary): 41.5 MB, 0.9 s load, same recall |
| 29 | 2026-12-05 | 5 · Edge | Per-IP rate limit was one bucket for everyone (Traefik saw node IPs) | `externalTrafficPolicy: Local`, Traefik pinned to k3s-server |
| 30 | 2026-12-05 | 5 · Alerts | `AIModelInferenceSlow` pending right after deploy: p99 62 ms | 30-min window + ≥ 300 calls; warm p99 is 9 ms |
| 31 | 2026-12-05 | 5 · Backups | MLflow DB backup had **never run** (02:30 UTC, VMs always off then) | Catch-up window 1 h → 24 h (training: 12 h → 4 days) |
| 32 | 2026-12-05 | 5 · Load test | First load test: every request `request timeout`, HPA flat at 3% CPU | Service port is 80, not the container's 8000 |
| 33 | 2026-12-05 | 4 · Grafana | Grafana 503 / dashboards 24-45 s; agent disk 81% busy | Page-cache thrashing at a 384 Mi limit: 320 Mi request / 768 Mi limit |

---

## 1. Spot quota too small for two Spot nodes

**Symptom.** The plan was two `Standard_D2s_v3` (2 vCPU each) Spot VMs in Spain Central.
The subscription's quotas: *Total Regional Low-priority (Spot) vCPUs* = **3**, *Standard DSv3 Family vCPUs* = **4**.

**Cause.** Two Spot D2s v3 need 4 Spot vCPUs; the Spot quota is 3.

**Fix.** Only one node runs on Spot:
- `k3s-server`: regular price, zone 1. It runs the control plane, so it must never be evicted.
- `k3s-agent`: Spot, zone 2. Its evictions are used as real chaos events in step 6.

`terraform/envs/prod/variables.tf`, `nodes` default:
```hcl
k3s-server = { role = "server", zone = "1", spot = false }
k3s-agent  = { role = "agent", zone = "2", spot = true }
```

**Lesson.** Check quotas (`az vm list-usage -l <region> -o table`) before designing the node layout.
Screenshot: `step1-03-quota-spaincentral.png`.

---

## 2. `terraform validate`: "Module not installed"

**Symptom.**
```
Error: Module not installed
  on main.tf line 7: module "network" {
This module is not yet installed. Run "terraform init" to install all modules required by this configuration.
```

**Cause.** The directory had never been initialised, so local modules and providers weren't installed.

**Fix.** `terraform init -backend=false` installs modules and providers without touching any backend or
state, which is all `validate` needs (it's also what CI does). The real init later is
`terraform init -reconfigure -backend-config=backend.hcl`; `-reconfigure` is needed because the
directory was first initialised without a backend.

---

## 3. SSH key saved inside the repo folder

**Symptom.** At `Enter file in which to save the key (/home/ubuntu/.ssh/id_ed25519):` the answer was `key`,
so `ssh-keygen` wrote `key` and `key.pub` into the current folder (`terraform/bootstrap/`), inside the repo.
The "randomart" box (`+--[ED25519 256]--+`) was also mistaken for the key itself.

**Cause.** A relative file name at that prompt is relative to the current directory. The randomart is only a
visual fingerprint, not the key.

**Fix.** Moved both files and set permissions:
```bash
mv key     ~/.ssh/id_ed25519      && chmod 600 ~/.ssh/id_ed25519
mv key.pub ~/.ssh/id_ed25519.pub  && chmod 644 ~/.ssh/id_ed25519.pub
ssh-keygen -l -f ~/.ssh/id_ed25519.pub   # same fingerprint as the private key = matching pair
```
`terraform.tfvars` keeps `ssh_public_key_path = "~/.ssh/id_ed25519.pub"`.

**Lesson.** Press Enter at that prompt to accept the default. A private key inside a repo is one `git add .` away from being public.

---

## 4. Spot VM: `SkuNotAvailable` in zone 2

**Symptom.** First `terraform apply`: everything was created except the agent VM.
```
Error: creating Linux Virtual Machine "vm-k3s-agent"
code: SkuNotAvailable
"Following SKUs have failed for Capacity Restrictions: Standard_D2s_v3 is currently not available
 in location 'SpainCentral'. Please try another size or deploy to a different location or different zone."
```

**Cause.** Azure had no spare **Spot capacity** for that size in zone 2 at that moment. Quota is not
capacity: quota says what you may use, capacity is what Azure can actually give right now.

**Fix.** Override the agent's zone in `terraform.tfvars` and re-plan:
```hcl
nodes = {
  k3s-server = { role = "server", zone = "1", spot = false }
  k3s-agent  = { role = "agent", zone = "3", spot = true }
}
```
Screenshot: `step1-06-spot-capacity-error-and-fix.png`.

**Lesson.** Spot capacity changes by zone and by hour. Keep the zone a variable so moving is a one-line change.
If no zone works, try a different Spot size (e.g. `Standard_D2as_v5`) after checking its quota.

---

## 5. `PublicIPAddressCannotBeDeleted` when changing the zone

**Symptom.** Applying the zone change:
```
Error: deleting Public IP Address "pip-k3s-agent": unexpected status 400
PublicIPAddressCannotBeDeleted: Public IP address ... can not be deleted since it is still allocated to
resource .../networkInterfaces/nic-k3s-agent/ipConfigurations/primary.
```

**Cause.** A Standard public IP is **zonal**, so a zone change forces Terraform to replace it. Terraform
planned to delete the IP and only *update* the NIC that uses it. Azure refuses to delete an IP that a NIC still holds.

**Fix.** In `terraform/modules/vm/main.tf`, replace the NIC whenever its public IP is replaced. Terraform then
destroys the NIC first, then the IP, and recreates both:
```hcl
resource "azurerm_network_interface" "this" {
  # ...
  lifecycle {
    replace_triggered_by = [azurerm_public_ip.this.id]
  }
}
```
New plan: `5 to add, 0 to change, 2 to destroy`; the apply log showed NIC and IP destroyed and recreated cleanly.

**Lesson.** When Azure refuses to delete a resource that's still in use, fix the order in Terraform
(`replace_triggered_by` / dependencies) instead of detaching it by hand, so the fix also works next time.

---

## 6. Spot VM: `OSProvisioningTimedOut`

**Symptom.** The agent VM showed `VM running` but stayed `Creating` for about 20 minutes, didn't answer SSH
(neither from outside nor from the server over the private network), then:
```
Status: "OSProvisioningTimedOut"
Message: "OS Provisioning for VM 'vm-k3s-agent' did not finish in the allotted time."
```
Then, trying to enable boot diagnostics on it:
```
OS provisioning failure has reached terminal state and is non-recoverable for VM 'vm-k3s-agent'.
Consider deleting and recreating this virtual machine.
```

**Cause.** The VM never booted far enough to report "ready" to Azure. The exact reason couldn't be seen,
because **boot diagnostics were off**, so there was no serial log. The same image and cloud-init booted fine
on the server, which points to the host it landed on rather than our config.

**Fix.**
1. Terraform hadn't saved the failed VM in its state, but it existed in Azure, so a plain apply would fail
   with "already exists". Deleted the broken VM and its OS disk (the NIC and IP are managed by Terraform and stayed):
   ```bash
   az vm delete   -g rg-platform-prod -n vm-k3s-agent     --yes
   az disk delete -g rg-platform-prod -n osdisk-k3s-agent --yes
   ```
2. Added boot diagnostics to `terraform/modules/vm/main.tf` (Azure-managed storage, no extra account):
   ```hcl
   boot_diagnostics {}
   ```
3. `terraform plan` + `apply`: the agent VM was created in **48 s** on the retry.

**Lesson.** Always enable boot diagnostics. Without the serial log, a VM stuck at boot is a black box.
Read it with `az vm boot-diagnostics get-boot-log -g <rg> -n <vm>`.

---

## 7. Auto-shutdown: `LocationNotAvailableForResourceType`

**Symptom.** The VMs were created, but both shutdown schedules failed:
```
LocationNotAvailableForResourceType: The provided location 'spaincentral' is not available for resource
type 'Microsoft.DevTestLab/schedules'.
```
(This also hit the server during the first apply, hidden behind error 4.)

**Cause.** The "auto-shutdown" feature for VMs is a DevTestLab resource, and Microsoft doesn't offer it in Spain Central.

**Fix.** Disabled it, so every apply doesn't fail on it: `auto_shutdown_time = null` (the default in
`variables.tf`, in `terraform.tfvars` and in the `.example`). Then `terraform plan` → **No changes**.
VMs are stopped with `./scripts/up.sh --down` until a replacement exists.

**Lesson.** Not every Azure feature exists in every region. Check the provider list of the resource type before choosing a region.
**Follow-up:** replace it with a scheduled job (e.g. a GitHub Actions cron running `az vm deallocate`).

---

## 8. Real email inside a public `.example` file

**Symptom.** A pre-commit scan of every file that git would commit found a real email address in
`terraform/bootstrap/terraform.tfvars.example`.

**Cause.** The real value was typed into the example file instead of only into the git-ignored `terraform.tfvars`.

**Fix.** Put the placeholder back (`alert_emails = ["you@example.com"]`). The real address stays in
`terraform.tfvars`, so the budget alerts still work.

**Lesson.** Before the first push, scan what will be committed, not just what's ignored:
```bash
git ls-files -co --exclude-standard | xargs grep -n -I -E '<subscription-id>|<your-ip>|@|PRIVATE KEY|password'
```

---

## 9. Pods can't reach the Kubernetes API

**Symptom.** After installing cert-manager, `cert-manager-cainjector`, `metrics-server` and `local-path-provisioner`
were in `CrashLoopBackOff`; CoreDNS was `0/1` with `Plugins not ready: "kubernetes"`.
```
failed to get server groups: Get "https://10.43.0.1:443/api": dial tcp 10.43.0.1:443: i/o timeout
```

**Debugging.**
1. From a test pod: the API on the **node's private IP** (`https://10.10.1.4:6443`) answered (`401`, expected),
   but the **service IP** (`https://10.43.0.1`) timed out. So it wasn't UFW, it was where the service pointed.
2. kube-proxy's iptables rules for `10.43.0.1` existed.
3. The `kubernetes` service's endpoint was the server's **public** IP:
   ```bash
   kubectl get endpointslices -n default -l kubernetes.io/service-name=kubernetes \
     -o jsonpath='{.items[0].endpoints[*].addresses}'
   ```

**Cause.** The k3s config sets `node-external-ip` to the public IP, and k3s then **advertises the public IP
as the API address**. Pod traffic to the API went out to the public IP, where the Azure NSG only allows port
6443 from the admin's IP, so it was dropped.

**Fix.** `ansible/playbooks/templates/k3s-server-config.yaml.j2`:
```yaml
advertise-address: {{ private_ip }}
```
Re-ran the playbook (it restarted k3s), deleted the crashing pods, and all pods became `Running`. The endpoint
is now `10.10.1.4`. External `kubectl` still works because the public IP is in `tls-san`.
Screenshot: `step2-07-debug-advertise-address.png`.

**Lesson.** On cloud VMs behind NAT, set the internal address explicitly (`node-ip`, `advertise-address`) and
the public one only where it's meant for outside traffic.

---

## 10. Sealed Secrets chart repo returns 404

**Symptom.**
```
Error: looks like "https://bitnami-labs.github.io/sealed-secrets" is not a valid chart repository or
cannot be reached: ... index.yaml : 404 Not Found
```

**Cause.** The project moved its Helm repository. The project's current README uses the new URL.

**Fix.**
```bash
helm repo add sealed-secrets https://bitnami.github.io/sealed-secrets
```
The chart is pinned (`2.22.0`, app `v0.41.2`) in `scripts/install-platform.sh`.

**Lesson.** When a well-known URL breaks, check the project's own current README or releases instead of old blog posts.

---

## 11. CI: `tflint` fails because the runner has no SSH key

**Symptom.** First GitHub Actions run: `fmt` and `validate` passed, `tflint` failed on `envs/prod`:
```
Error: Invalid function argument
  on main.tf line 31, in module "nodes":
  31:   ssh_public_key     = file(pathexpand(var.ssh_public_key_path))
Invalid value for "path" parameter: no file exists at "/home/runner/.ssh/id_ed25519.pub"
```

**Cause.** Unlike `terraform validate`, tflint evaluates expressions such as `file()`. The CI runner has no
`~/.ssh/id_ed25519.pub`, and it must never get the real one.

**Fix.** A workflow step creates a throwaway key just before tflint (it's never used for anything):
```yaml
- name: dummy SSH key for tflint
  run: ssh-keygen -q -t ed25519 -N "" -f ~/.ssh/id_ed25519
```

**Lesson.** CI runs on a clean machine. Anything the config reads from your home directory has to be provided
(or faked) there.

---

## 12. GitHub Actions can't get an Azure identity: app registrations are blocked

**Goal.** Replace the missing auto-shutdown (#7) with a GitHub Actions cron that deallocates the VMs at 23:00,
logging in to Azure with OIDC (no stored password).

**Symptom.** The usual way is an Entra ID *app registration* with a federated credential, but the tenant forbids it:
```bash
az rest --method get --url https://graph.microsoft.com/v1.0/policies/authorizationPolicy \
  --query defaultUserRolePermissions.allowedToCreateApps     # -> false
```
(Common on student / school tenants.) The account is still **Owner** of the subscription.

**Fix.** A **user-assigned managed identity** is an ordinary Azure resource (subscription Owner is enough), and it
supports federated credentials too. `terraform/bootstrap/github-actions.tf`:
- `azurerm_user_assigned_identity` + `azurerm_federated_identity_credential` with subject
  `repo:<owner>/platform-infra:ref:refs/heads/main`, so only workflows on `main` of this repo can use it;
- a custom role **VM Power Operator** that can only read, start and deallocate VMs;
- it's in `bootstrap/`, so it survives `terraform destroy` of prod.

`.github/workflows/vm-power.yml` logs in with `azure/login@v2` (client ID, tenant ID and subscription ID as
repo secrets, set by `scripts/set-github-secrets.sh`).

**Lesson.** When a tenant policy blocks the standard path, look for an equivalent you already have rights to.
Least privilege still applies: the identity can't create, delete or change anything.

---

## 13. `AADSTS700213`: GitHub's OIDC subject includes numeric IDs

**Symptom.** First run of `vm-power`:
```
Federated token details:
 subject claim - repo:<owner>@<owner-id>/platform-infra@<repo-id>:ref:refs/heads/main
AADSTS700213: No matching federated identity record found for presented assertion subject
'repo:<owner>@<owner-id>/platform-infra@<repo-id>:ref:refs/heads/main'.
```

**Cause.** The federated credential expected the classic subject `repo:<owner>/platform-infra:ref:refs/heads/main`.
This repo's tokens use GitHub's **immutable** subject format, which adds the numeric owner and repo IDs, so a
renamed or re-created repo with the same name can't take over the identity.

**Fix.** A variable for the repo part of the subject, set to exactly what the failed run printed
(`terraform/bootstrap/github-actions.tf`):
```hcl
subject = "repo:${coalesce(var.github_oidc_repo_claim, var.github_repo)}:ref:refs/heads/main"
```
```hcl
# terraform.tfvars
github_oidc_repo_claim = "<owner>@<owner-id>/platform-infra@<repo-id>"
```

**Lesson.** For OIDC, copy the subject from the token itself (the `azure/login` log prints it) instead of
writing it from memory of the docs.

---

## 14. `AuthorizationFailed` on `networkInterfaces/read` in the workflow

**Symptom.** Login worked, then:
```
ERROR: (AuthorizationFailed) The client '***' ... does not have authorization to perform action
'Microsoft.Network/networkInterfaces/read' over scope '.../networkInterfaces/nic-k3s-agent'
```

**Cause.** `az vm list -d` ("details", which includes the power state) also reads each VM's NIC and public IP.
The custom role only had VM permissions.

**Fix.** Two read-only actions added to **VM Power Operator**:
```hcl
"Microsoft.Network/networkInterfaces/read",
"Microsoft.Network/publicIPAddresses/read",
```
The next run succeeded and listed both VMs.

**Lesson.** With least-privilege roles, expect one or two missing permissions on the first run. The error names
exactly the action to add; add only that.

---

## 15. pytest: `ModuleNotFoundError: No module named 'app'`

**Symptom.** `uv run pytest` in `ai-service` stopped at collection:
```
ImportError while importing test module '.../tests/test_api.py'.
E   ModuleNotFoundError: No module named 'app'
```

**Cause.** The project isn't installed as a package (`uv sync --no-install-project` style layout), and pytest
doesn't add the project root to `sys.path` by itself.

**Fix.** In `pyproject.toml`:
```toml
[tool.pytest.ini_options]
testpaths = ["tests"]
pythonpath = ["."]
```

---

## 16. Two installers for the same components (Helm script + ArgoCD)

**Symptom.** cert-manager and Sealed Secrets were first installed by `scripts/install-platform.sh`
(`helm upgrade --install`), then ArgoCD Applications were added for them. Two tools now claimed the same objects,
and running the script again would undo whatever ArgoCD had applied from git.

**Fix.**
1. The ArgoCD Applications use the same chart, version, release name and values, so ArgoCD **adopted** the
   running objects without recreating anything (all apps went `Synced` / `Healthy`, no pod restarts).
2. Deleted Helm's release records (`sh.helm.release.v1.*` secrets), which only hold Helm's bookkeeping, not the workloads:
   ```bash
   kubectl -n cert-manager delete secret -l owner=helm,name=cert-manager
   ```
3. Removed `install-platform.sh`; `up.sh` now calls `scripts/bootstrap-argocd.sh` (ArgoCD + root app only).

**Lesson.** One source of truth per object. Once GitOps owns something, no script or `helm`/`kubectl` command should
change it.

---

## 17. Requests failed during rollouts (`502` and timeouts)

**Symptom.** While measuring the rollback by `git revert`, a request every second to `https://ai.<domain>/`:
`93 OK, 1 failed`. After a first attempt at a fix, the roll forward was worse: `35 OK, 3 failed (000 000 502)`
(`000` = no answer within the curl timeout).

**Debugging.**
1. A controlled test, deleting one pod while requesting every 0.2 s (git unchanged), gave **0 failures in ~200 requests**.
2. The difference: during the measured rollout, the pods being **shut down were the old ones, created before the
   fix**, so they still stopped abruptly. A pod-spec fix only protects pods that already carry it.

**Cause.** When a pod is deleted, the kubelet stops it while the endpoints controller and Traefik are still removing
it from routing, concurrently. For a moment Traefik still sends requests to a pod whose port is closing:
`502` (connection refused) or a hang.

**Fix.** `charts/ai-service/templates/deployment.yaml`: the pod keeps serving for 5 s after it's marked for deletion:
```yaml
terminationGracePeriodSeconds: 30
containers:
  - lifecycle:
      preStop:
        sleep:
          seconds: 5      # native sleep action, no shell needed in the image
```
Together with `maxUnavailable: 0` and readiness probes, the next two GitOps rollouts measured
**99 OK / 0 failed** (rollback) and **159 OK / 0 failed** (roll forward), with a request every 0.2 s.

**Lesson.** "Rolling update" isn't automatically zero-downtime: measure it under traffic. And when testing a
shutdown fix, remember the first rollout after it still stops pods that don't have it.
Screenshot: `step3-09-rollback-zero-downtime.png`.

## 18. ArgoCD stuck "Progressing" forever after adding kube-prometheus-stack

**Symptom.** Every monitoring pod was `Running`, but the `monitoring` app stayed `OutOfSync/Progressing` for 10+
minutes with `waiting for healthy state of ... CustomResourceDefinition/alertmanagerconfigs... and 72 more resources`.
No hook Job was stuck.

**Debugging.**
1. `kubectl -n argocd get sts` showed `argocd-application-controller 0/1`: readiness probe timing out.
2. `kubectl top pod`: **748Mi used of a 768Mi limit**. The kube-prometheus-stack CRDs are huge (OpenAPI schemas
   of several MB) and the controller caches every resource and schema in memory, so it GC-thrashed at the limit
   instead of reconciling.

**Fix.** `clusters/prod/argocd/values.yaml`: controller `requests 512Mi / limits 1536Mi`. Because the controller was
the thing that was broken, ArgoCD couldn't apply its own fix: pushed to git first, then patched the live StatefulSet
to the same values (so self-heal agrees with git). The StatefulSet still didn't roll: with the default
`OrderedReady` policy it **won't replace a pod that isn't Ready**, so the pod had to be deleted by hand.
All 8 apps `Synced/Healthy` within a minute.

**Lesson.** Size the GitOps controller for the biggest CRDs you'll install, not for today's apps. And a not-Ready
StatefulSet pod blocks its own rolling update: delete the pod.

## 19. Grafana rejects the admin password from the SealedSecret (401)

**Symptom.** `curl -u admin:<password> /api/org` returned `401`, even though the SealedSecret was `Synced=True`.

**Cause.** The password file was written with `openssl rand ... | tr ... > file`, which keeps the trailing
newline, and `kubectl create secret --from-file` copies the file byte for byte. The real password was
`<password>\n`.

**Fix.** Strip the newline (`tr -d '\n'`), reseal, push. Grafana has no persistent storage here, so a restart
recreates the admin user from the new secret. After that: sealed password `200`, chart default `prom-operator` `401`.
Note the first restart came too early (ArgoCD hadn't applied the new SealedSecret yet, `generation` still 1):
wait for the new generation before restarting.

**Lesson.** Use `--from-literal` or `printf '%s'` for secrets, never a file that may end in a newline.

## 20. Every PVC shows twice in Grafana, and local-path "PVC usage" is really the node disk

**Symptom.** The PVC panel listed each volume twice (`monitoring/prometheus-…` and `default/prometheus-…`),
and volumes I expected to report nothing (local-path) showed ~10% used.

**Debugging.** `kubelet_volume_stats_capacity_bytes` by label:
- one copy has `job="kubelet"`, `node="k3s-server"`; the other `job="apiserver"`, no node, namespace `default`.
- capacity = **65 GB** for both a 1 Gi and a 10 Gi PVC: the size of the node's OS disk.

**Cause.**
1. k3s runs the API server, kubelet, scheduler, etc. in **one process with one metrics registry**, so the
   apiserver's `/metrics` endpoint also exports kubelet metrics. The `apiserver` ServiceMonitor scrapes them a
   second time (and Prometheus puts the target's namespace, `default`, on them).
2. local-path PVCs are plain directories on the node disk. kubelet reports `statfs` of that directory, which is
   the whole filesystem: there's no per-PVC limit or usage to report.

**Fix.** Filter kubelet-sourced metrics on `job="kubelet"` (panel + `PersistentVolumeUsageHigh`), and keep the
dedicated `PrometheusVolumeUsageHigh` rule (TSDB size against the 10 Gi request) as the real fill level of
the Prometheus volume. Descriptions in the dashboard, rule and runbook say what the numbers mean.

**Lesson.** On k3s, check `job` labels before trusting a sum: some metric families are exported twice. And a
PVC "size" means nothing on local-path: the disk is shared by everything on the node.

## 21. UptimeRobot says ai-service is down: `405 Method Not Allowed`

**Symptom.** The new UptimeRobot monitor on `https://ai.platform-infra.duckdns.org/health` went red right away
(`Down | 405`), while the ArgoCD and Grafana monitors were green and `curl` of the same URL returned 200.
No platform alert fired.

**Debugging.** The incident page showed the request: `HEAD https://ai…/health`. Reproduced with
`curl -I https://ai.platform-infra.duckdns.org/health` → `405`, `Allow: GET`.

**Cause.** UptimeRobot's HTTP monitor probes with `HEAD`. FastAPI's `@app.get(...)` registers only `GET`
(unlike some frameworks, it doesn't add `HEAD` automatically), so the app answered 405. ArgoCD and Grafana
accept `HEAD`, hence green.

**Fix.** ai-service `app/main.py`: `@app.api_route("/health", methods=["GET", "HEAD"])` (same for `/ready`),
plus a test (`test_health_answers_head`). Shipped through the normal pipeline (CI → image → tag bump → ArgoCD):
`HEAD /health` → 200, monitor green.

**Why no alert fired.** 405 is a 4xx, not a 5xx, so it doesn't count against the availability SLO.
That's correct: the service was healthy, it just refused one HTTP method.

**Lesson.** Test health endpoints the way the real checkers call them. An external monitor is worth having for
exactly this: it tests from the outside, the way a stranger's tool does.

## 22. MLflow: `ModuleNotFoundError: No module named 'psycopg'`

**Symptom.** First deploy of MLflow: the `db-upgrade` init container crashed with
`sqlalchemy/dialects/postgresql/psycopg.py ... import psycopg → ModuleNotFoundError`. The image had
`psycopg2-binary` installed.

**Cause.** SQLAlchemy 2.1 changed the default driver for a plain `postgresql://` URL from psycopg2 to
**psycopg (version 3)**. MLflow 3.18 pulls SQLAlchemy 2.1, so the URL asked for a driver the image didn't have.

**Fix.** `images/mlflow/requirements.txt`: `psycopg[binary]==3.3.9` instead of psycopg2. The alternative
(`postgresql+psycopg2://`) would have meant resealing the secrets, and psycopg 3 is the maintained driver anyway.

**Lesson.** Pin the driver *and* know which one the URL scheme picks. A dependency's minor version can change a default.

## 23. MLflow server `OOMKilled` at 1.5 Gi

**Symptom.** MLflow started, then the startup probe timed out and the container was killed: `OOMKilled`,
CPU at 1.9 cores while starting, `kubectl exec` failing with "procReady not received (possibly OOM-killed)".

**Cause.** MLflow 3.x is mostly a GenAI platform now. Out of the box `mlflow server` starts the uvicorn
parent, N workers (each importing all of MLflow), **plus** a background job runner (huey consumers) and the AI
gateway. With `--workers=2` that went over 1.5 Gi.

**Fix.** `--workers=1` (the traffic is a few requests per training run), `MLFLOW_SERVER_ENABLE_JOB_EXECUTION=false`,
`MLFLOW_ENABLE_AI_GATEWAY=false`, probe timeout 5 s. Steady state: **379 Mi**, no restarts.
Turning off unused features also reduces what's exposed.

**Lesson.** Read the startup logs of a new component: every "backend discovered", "started process" line is
memory. Turn off what you don't use.

## 24. Backup job: Postgres "Connection refused" on every attempt

**Symptom.** First manual run of the backup CronJob: `pg_dump: connection to server at "mlflow-postgres" ...
Connection refused`, 3 attempts, job failed. The MLflow server was talking to the same Postgres fine.

**Debugging.** A test pod with the same label (`app=mlflow-postgres-backup`) running `pg_isready` in a loop:
attempt 1 "no response", attempt 2 (2 s later) "accepting connections". So the policy allowed it, just not yet.

**Cause.** k3s enforces NetworkPolicy with kube-router, which adds a new pod's IP to its allow-lists a
couple of seconds after the pod starts. A short-lived job that connects in its first second hits the
default-deny rule (rejected → "Connection refused"). Each retry is a new pod with a new IP, so it lost the race again.

**Fix.** The backup script waits for `pg_isready` (up to 60 s) before dumping. Same pattern needed for every
short-lived job behind a NetworkPolicy (the training job in step 5.3).

**Lesson.** "Connection refused" behind a NetworkPolicy isn't always a wrong policy. Test with the same labels
and a retry loop to tell "blocked" from "not yet".

## 25. Workstation: every download times out but kubectl works

**Symptom.** On the local VM, `uv pip install`, `curl https://github.com` and `gh` timed out
(`operation timed out`, 25 s), while `kubectl` to the cluster worked.

**Debugging.** `getent ahostsv4 github.com` took 10 s, `getent ahostsv6` 30 s. `curl --resolve github.com:443:<ip>`
answered in 50 ms. So the network was fine and DNS was slow: the VMware NAT resolver (`192.168.172.2`).

**Workaround.** Longer timeouts (`git push`, `gh` still work, slowly), and tool lookups (image tags, MLflow
options) run in a throwaway pod **in the cluster**, which has normal DNS.

**Fix (on the workstation, needs sudo, until reboot):** `sudo resolvectl dns ens33 1.1.1.1 9.9.9.9`.

## 26. First training Job: `No module named 'skops'` when saving the model

**Symptom.** The first in-cluster training run (`train-manual-1`) trained all 4 candidates with the same
numbers as the local run (deterministic: best `logreg_ngrams_plus_features`, test recall 0.614 at 1.16% FPR),
then crashed in `mlflow.sklearn.log_model` → `_save_model` → `import skops.io` → `ModuleNotFoundError`.
Both attempts (`backoffLimit: 1`) failed the same way; nothing was registered, production unchanged.

**Cause.** MLflow 3.18's sklearn flavour saves with **skops** by default instead of pickle. skops is a
restricted format: loading only rebuilds types on an allow-list, so a tampered model file can't run code
the way a pickle can. The image didn't include `skops`.

**Fix.** Kept the safer default (ai-service `ed1198f`):
- `skops` added to the dependencies; `app/modelio.py` holds an explicit `TRUSTED_TYPES` list (our 4
  `app.features` classes, `frozenset`, `OrderedDict`, LightGBM's `Booster`/`LGBMClassifier`; found with
  `skops.io.get_untrusted_types` on every candidate).
- The trainer saves with `serialization_format="skops", skops_trusted_types=TRUSTED_TYPES`.
- **The service does not use `mlflow.sklearn.load_model`.** That function reads the trusted list from the
  model's own `MLmodel` file, so a tampered model could whitelist dangerous types itself. The service
  downloads the artifact and calls `skops.io.load(path, trusted=TRUSTED_TYPES)` with the list from our code.
- `tests/test_modelio.py`: every candidate goes through the real MLflow save path and loads back with
  identical scores; a file with an unlisted type is refused; a new estimator type fails the test until it's
  added to the list.

```python
mlflow.artifacts.download_artifacts(f"models:/{MODEL_NAME}/{mv.version}", dst_path=d)
detector = skops.io.load(next(Path(d).rglob("model.skops")), trusted=TRUSTED_TYPES)
```

**Lesson.** A library's default can change in a security-relevant direction; that's a feature to adopt, not
an error to silence.

## 27. Local DNS stopped mid-`apply`: state not saved, lock not released

**Symptom.** `up.sh` was updating the NSG for a new home IP when the machine's DNS resolver (the VM's NAT
DNS) stopped answering. The Azure change itself completed, then:

```
Error: Failed to persist state to backend
... written to the file "errored.tfstate" in the current working directory.
Error: Error releasing the state lock
dial tcp: lookup <state account>.blob.core.windows.net on 127.0.0.53:53: ... i/o timeout
```

**Cause.** Not Terraform or Azure: the local resolver. Public resolvers (1.1.1.1) answered fine the whole time.

**Fix.** Point the machine at working DNS (`sudo resolvectl dns ens33 1.1.1.1 8.8.8.8`), then, from
`terraform/envs/prod`:

```bash
terraform state push errored.tfstate   # the newest state, with the NSG change in it
terraform plan                          # if it says "locked": force-unlock <LOCK_ID> (only we run terraform)
rm errored.tfstate
```

**Lesson.** Terraform never loses state on a backend error: it writes `errored.tfstate` locally. Push it back
before running anything else, or the next run plans from the old state.

## 28. skops: the n-gram model was 538 MB and took 38 s to save

**Symptom.** After the skops fix (#26), the next training Job (`train-manual-2`) was still on the second
candidate after 9 minutes; the whole run used to take ~3 minutes. Stopped it by hand.

**Cause.** `TfidfVectorizer` keeps a Python dict of its 300k-entry n-gram vocabulary, plus `stop_words_`: every
n-gram it dropped (over a million here). Pickle writes these in one go; skops writes every dict entry
separately. Measured on a 1.26M-entry vocabulary: pickle 0.4 s / 26 MB, **skops 38 s / 538 MB to save, 31 s to
load**. Over the gate's 100 MB size limit, and the service's 512Mi memory limit.

**Fix.** Hash the n-grams instead of keeping a vocabulary: `HashingVectorizer(analyzer="char",
ngram_range=(2, 5), n_features=2**20, alternate_sign=False, norm=None)` + `TfidfTransformer(sublinear_tf=True)`.
The model keeps only a fixed-size idf array (numpy, which skops stores natively). Re-measured on the full data,
same split, before shipping:

| Best model | Vocabulary | Hashed |
|---|---|---|
| test recall @ 1% FPR | 0.614 | 0.614 |
| PR-AUC | 0.883 | 0.883 |
| sanity flagged | 0/60 | 0/60 |
| skops size | ≥ 538 MB | 41.5 MB |
| save / load | 38 s / 31 s | 1.1 s / 0.9 s |

**Lesson.** A safer serialization format can have a different cost model: measure the save/load time and size
of the real model, not a toy one. The gate's size limit would have refused this model anyway.

## 29. The per-IP rate limit was really one bucket for everyone

**Symptom.** Found by checking, not by an outage. The ai-service rate limit (Traefik `rateLimit`, 20 req/s,
burst 40, per source IP) worked in a burst test (89 × `200`, 61 × `429`), but Traefik's Service had
`externalTrafficPolicy: Cluster`.

**Cause.** With `Cluster`, k3s ServiceLB (klipper-lb) forwards to Traefik through the node and rewrites
the source address to a node IP. Traefik never sees the client's IP, so every client shares one bucket: one
noisy client gets everybody `429`s.

**Fix.** `externalTrafficPolicy: Local` (the source IP is kept), in the k3s `HelmChartConfig` for Traefik. With
`Local`, only nodes running a Traefik pod accept traffic. DNS points at k3s-server, so Traefik is pinned
there with `nodeSelector` (it was already running there, but nothing guaranteed it).

**Proof.** Two clients at once: this machine sent 300 parallel requests (136 × `200`, 164 × `429`) while the
agent VM (another public IP) sent 30 slow ones: **30/30 `200`**.

**Lesson.** "Per client IP" settings depend on the whole path keeping the IP. Test with two real clients.

## 30. `AIModelInferenceSlow` pending minutes after the first model went live

**Symptom.** Right after the first deploy with a model: `ai_model:inference_seconds:p99_5m` = **62 ms**, alert
pending (threshold 50 ms). Locally the same model measured p99 2.7 ms.

**Cause.** Low traffic, not a slow model. Each pod had ~80 inferences, 2-3 of them 25-100 ms: the first calls
after loading (warm-up), while the pod was still at 200-300m CPU from the load. With ~80 samples, a 5-minute
p99 *is* the slowest call. Warm, 300 calls inside a pod: p50 4.6 ms, **p99 9.3 ms** (with HTTP).

**Fix.** p99 over **30 min**, and the alert needs **≥ 300 inferences** in that window
(`rules-ai-model.yaml`). Same idea as the volume floor on `AIModelVerdictDrift`.

**Lesson.** A percentile alert needs a minimum sample count; otherwise it alerts on one data point.

## 31. The MLflow database backup had never run

**Symptom.** `MLflowBackupMissing` firing; `kubectl -n mlflow get cronjob` showed `LAST SCHEDULE <none>` after
3 days.

**Cause.** The backup is scheduled at 02:30 UTC; the VMs are deallocated every night from 22:00 UTC
(`vm-power`). The CronJob's `startingDeadlineSeconds: 3600` meant "if you missed it by more than 1 h, skip
it", so every run was skipped. The weekly training (Sunday 03:00 UTC, 12 h window) had the same weakness.

**Fix.** When the cluster starts, the CronJob controller runs the most recent missed schedule if it is within
`startingDeadlineSeconds`. Backup: **24 h** (it runs at start-up after any night off); training: **4 days**.
Ran a backup by hand right away (6 s, Complete).

**Lesson.** Schedules written for a 24/7 cluster silently do nothing on a cluster that sleeps. The alert
caught it; the restore drill had used a manual backup, so it didn't.

## 32. First load test measured nothing: every request timed out

**Symptom.** The first 10-minute k6 load test ran to the end, but ai-service CPU stayed at 3% and the HPA never
moved. k6 logs: `Post "http://ai-service.ai-service.svc.cluster.local:8000/predict": request timeout`.

**Cause.** The `ai-service` Service listens on port **80** (`targetPort: http` → 8000 in the container). Nothing
listens on the ClusterIP at 8000, so the packets are dropped (timeout, not "connection refused").

**Fix.** `BASE_URL=http://ai-service.ai-service.svc.cluster.local`. Checked first with a one-off curl pod in
the `load-test` namespace (HTTP 200) before re-running the 10-minute test.

**Lesson.** Before a long test, send one request through the exact same path. A flat CPU graph under "load"
means the load isn't arriving.

## 33. Grafana: 503s and 45-second dashboards (page-cache thrashing)

**Symptom.** Screenshots of the new *AI model* dashboard came out empty; then `grafana login failed: 503`
(Traefik: `no available server`). Grafana flapped between Ready and not Ready
(`Readiness probe failed: ... /api/health: context deadline exceeded`). Even the old dashboards took **24-45 s**
through the API. A restart didn't help. Grafana sat at ~180m CPU with nobody using it.

**Investigation.** Node metrics: the agent's disk **81% busy, 64% iowait**, no CPU steal. Per container:
Grafana **reading ~170 MB/s** and writing almost nothing. Its memory: ~290 Mi of a **384 Mi** limit.

**Cause.** Page-cache thrashing inside the container's memory limit. Grafana 13 is a large binary that is
memory-mapped; mapped file pages count against the cgroup limit. With only ~90 Mi of headroom, the kernel kept
evicting Grafana's own code pages and reading them back from disk on the next access: constant reads,
slow everything, health checks over their 1 s timeout. The limit was set in step 4 from an idle Grafana.

**Fix.** `grafana.resources`: request 320 Mi (real use), limit **768 Mi**. After the rollout: reads **0 MB/s**,
agent iowait 0.3%, dashboard API **0.45 s**, Grafana CPU 12m.

**Lesson.** A memory limit just above resident memory doesn't OOM-kill: it makes the process slow and the
disk busy. When a pod is slow with high reads and no writes, look at memory headroom.


## 34. promtool in CI: `path '*.test.yml' does not exist`

**Symptom.** The new `rules` workflow failed: `promtool: error: path '*.test.yml' does not exist`.

**Cause.** The glob was expanded by the runner's shell in the repository root, then passed to a container
whose working directory was `tests/rules`: nothing matched, so the literal `*.test.yml` reached promtool.

**Fix.** Run the container from the repository root with `tests/rules/*.test.yml`. Two test expectations were
wrong too: `round()` drops the metric name (expected labels `{}`), and rules evaluated every 5 min see an error at
11 min only at the 15-min evaluation.

**Lesson.** A shell glob is expanded where the shell runs, not inside the container.

## 35. A Spot eviction took ai-service down for 6 minutes (both replicas on one node)

**Symptom.** Chaos experiment: `az vm simulate-eviction` on the agent → `AIServiceDown`, 633 / 1,082 probe
requests failed for 6 min 19 s.

**Cause.** `topologySpreadConstraints` with `ScheduleAnyway` is a preference: both replicas were on the agent.
Pods tolerate an unreachable node for 300 s by default before being moved.

**Fix.** `DoNotSchedule` + `nodeTaintsPolicy: Honor`, `tolerationSeconds: 30`, then #36 and a Traefik retry
middleware. Re-test: 0 / 353 failed. Full story: [postmortem 1](postmortems/01-spot-eviction.md).

**Lesson.** "Spread over both nodes" has to be enforced and tested, not assumed.

## 36. Even with `DoNotSchedule`, a rolling update put both replicas on the same node

**Symptom.** After #35's fix, the next rollout ended with both new pods on `k3s-agent` again.

**Cause.** The spread is computed over every pod matching the label selector, old ReplicaSet included. With
two old pods on the server, the new pods were "spread" onto the agent; then the old pods were deleted.

**Fix.** `matchLabelKeys: [pod-template-hash]`: each revision is spread on its own. Next rollout: one per node.

**Lesson.** Topology spread is evaluated at scheduling time only; a rollout changes what it was evaluated against.

## 37. With MLflow down, a new ai-service pod crash-looped instead of waiting

**Symptom.** Chaos experiment (MLflow scaled to 0): a replacement pod restarted every ~2 min; `TargetDown`, no
`ai_service_*` metrics, so `AIModelNotLoaded` could not fire.

**Cause.** The first model load ran inside the app startup; MLflow's client retries for ~15 minutes, so the
port never opened and the startup probe (2 min) killed the pod.

**Fix.** First load in the background poller thread (ai-service `80bbdcb`): the pod is up, `/ready` 503,
`model_version 0`; verified live during the outage. [Postmortem 2](postmortems/02-mlflow-down.md).

**Lesson.** Nothing on the startup path should wait on another service, especially with a retrying client.

## 38. MLflow client retries hid a registry outage from the alert built for it

**Symptom.** In 27 minutes of MLflow outage the serving pod recorded **1** failed registry poll;
`AIModelRegistryUnreachable` (> 50% failed polls) never fired. A training Job hung 26 min before failing.

**Cause.** MLflow's HTTP client defaults to 7 retries with exponential backoff (and training had a 300 s
timeout per attempt): each call failed only after many minutes.

**Fix.** ai-service: `MLFLOW_HTTP_REQUEST_TIMEOUT=30`, `MLFLOW_HTTP_REQUEST_MAX_RETRIES=1`. Training: 3 retries,
and an init container that gives up after 2 min if MLflow is down (re-test: Job failed in ~3 min per attempt).

**Lesson.** A rate-of-failures alert needs failures to be recorded; retries with backoff turn an outage into
a few slow calls.

## 39. A missing model alias was reported as "registry unreachable"

**Symptom.** Bad-release experiment (alias typo): `AIModelRegistryUnreachable` fired while MLflow was fine.

**Cause.** Every exception of a registry check counted as `result="error"`.

**Fix.** "MLflow answered: not found" is now `result="not_found"`. First attempt matched
`RESOURCE_DOES_NOT_EXIST` only; the live server answers **`INVALID_PARAMETER_VALUE` "Registered model alias …
not found."** for a missing alias. Checked with curl, tests now use the exact payloads.

**Lesson.** Match error handling against the real server's answer, not the one you expect.

## 40. Rollback delayed 10 minutes by my own command

**Symptom.** During the bad-release experiment the rollback "ran" but nothing changed; the bad pod stayed.

**Cause.** `git revert --no-edit <sha> -q`: `git revert` has no `-q`; it printed usage and exited, and the
rest of the script waited for a sync that never came (wrong `KUBECONFIG` in the background shell too).

**Fix.** The exact rollback commands are now in the runbook ([Rollback a release](runbook.md#rollback-a-release)).

**Lesson.** Rehearse the rollback command itself; incident time is not the moment to discover its options.

## 41. A failing test was pushed: `pytest | tail -1` hides the exit code

**Symptom.** A commit with a failing test reached ai-service `main` (CI stopped it at the test step).

**Cause.** `uv run pytest -q | tail -1 && git commit ... && git push`: the pipeline's exit code is `tail`'s (0).

**Fix.** Check the result before committing (`set -o pipefail`, or test first, commit in a separate step).

**Lesson.** `&&` after a pipe tests the last command of the pipe only.

## 42. After a Postgres restart, MLflow's first request got a 503

**Symptom.** Chaos experiment (Postgres pod killed): Postgres was Ready in 2–3 s, but the first MLflow request
afterwards answered 503 (`psycopg.OperationalError: server closed the connection unexpectedly` in the basic-auth
`_before_request`); the next one was fine.

**Cause.** A pooled connection to the old Postgres process was reused once before being discarded.

**Fix.** None needed (one request, retried by clients). No data lost: 21 runs, 2 versions, 384 metrics before
and after. Known, documented.

## 43. Deleting an ArgoCD Application left its resources running

**Symptom.** The step-2 test site was removed by deleting its Application from git; ArgoCD showed it gone, but
the `test` namespace, nginx, its Ingress and certificate were still there (and the site still answered).

**Cause.** Pruning is done by the parent (root) app on the *Application object* only. The Application's own
resources are deleted in cascade only if it carries the `resources-finalizer.argocd.argoproj.io` finalizer.

**Fix.** `kubectl delete ns test` (everything of the site was in it). For future removals, add the finalizer
to the Application first, let it sync, then delete the file.

**Lesson.** In app-of-apps, removing an app from git removes the app, not necessarily what it deployed.
