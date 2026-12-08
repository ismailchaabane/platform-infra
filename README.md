# platform-infra

[![terraform](https://github.com/ismailchaabane/platform-infra/actions/workflows/terraform.yml/badge.svg)](https://github.com/ismailchaabane/platform-infra/actions/workflows/terraform.yml)
[![rules](https://github.com/ismailchaabane/platform-infra/actions/workflows/rules.yml/badge.svg)](https://github.com/ismailchaabane/platform-infra/actions/workflows/rules.yml)
[![ai-service ci](https://github.com/ismailchaabane/ai-service/actions/workflows/ci.yml/badge.svg)](https://github.com/ismailchaabane/ai-service/actions/workflows/ci.yml)

A small production-style platform on Azure, built to run one ML model the way a real team would: infrastructure
as code, a hardened Kubernetes cluster, GitOps deploys, SLOs and alerts, a gated training pipeline, and
**seven chaos experiments with postmortems and measured numbers**.

The model: a **phishing URL detector** ([ai-service](https://github.com/ismailchaabane/ai-service)). It catches
**61% of phishing sites at a 1% false-alarm rate** on sites it has never seen (rules baseline: 46%), answers in
**15 ms p95 at 150 req/s**, retrains weekly through a promotion gate, and a deliberately broken model was
**blocked by the gate twice**; forced past it by hand, it was **caught in 12 minutes** by a canary with known answers.

## Architecture

```mermaid
flowchart LR
  user([Users / UptimeRobot]) -->|HTTPS| traefik
  dev([git push]) --> gha[GitHub Actions<br/>tests · build · Trivy · push GHCR]
  gha -->|commit image tag| repo[(platform-infra<br/>git)]
  repo -->|sync| argocd

  subgraph azure[Azure · Spain Central · Terraform]
    subgraph server[k3s-server · D2s_v3 · regular price]
      traefik[Traefik<br/>TLS · rate limit · retry]
      argocd[ArgoCD]
      mlflow[MLflow<br/>basic auth]
      pg[(Postgres)]
      prom[Prometheus · Grafana<br/>Alertmanager]
    end
    subgraph agent[k3s-agent · D2s_v3 · Spot]
      train[Training Job<br/>weekly CronJob]
      k6[k6 canary]
    end
    svc[ai-service<br/>2–4 pods, 1 per node]
    blob[(Blob: model artifacts,<br/>training data, DB backups)]
  end

  traefik --> svc
  svc -->|poll champion every 5 min| mlflow
  train -->|register version · gate · alias| mlflow
  mlflow --> pg
  mlflow --> blob
  k6 -->|known answers| traefik
  prom -->|scrape| svc
  prom -->|email| alerts([Alert email])
```

| Layer | What |
|---|---|
| Azure (Terraform) | VNet, NSG (80/443 public; 22/6443 admin IP only), 2 × `Standard_D2s_v3` (server regular, **agent Spot**), static IPs, Blob storage, $15 budget alert, remote state |
| Nodes (Ansible) | Ubuntu 24.04, unattended upgrades, SSH keys only, fail2ban, UFW; k3s |
| Cluster | Traefik (pinned to the server, real client IPs), cert-manager + Let's Encrypt, Sealed Secrets, NetworkPolicies (default deny per app) |
| GitOps | ArgoCD app-of-apps: automated sync, prune, self-heal. CI only commits image tags here |
| Observability | kube-prometheus-stack, 4 dashboards as JSON in git, SLOs with multi-window burn-rate alerts, **alert unit tests (promtool) in CI**, email, external uptime checks |
| ML | MLflow (own image, Postgres, artifacts in Blob, auth, daily backups + restore drill), weekly training CronJob, promotion gate, hot reload of the champion model, model alerts, canary with known answers |
| Cost | VMs deallocated every night by a GitHub Action (`vm-power`); everything else is cents a day |

## Results (all measured)

| Metric | Value | Source |
|---|---|---|
| Empty subscription → working cluster | **5 min 49 s** (Terraform 149 s, Ansible 148 s) | step 1–2 logs |
| Restart after the nightly shutdown | **161 s** (`./scripts/up.sh`) | |
| Commit → live in production | **130 s** | step 3 |
| Rollback of a bad release (`git revert`) | **10 s** push → bad pod gone | [postmortem 4](docs/postmortems/04-bad-release.md) |
| Model: recall at 1% false positives (unseen sites) | **0.613** vs. rules baseline 0.458 | [model card](https://github.com/ismailchaabane/ai-service/blob/main/docs/model-card.md) |
| `/predict` at 150 req/s / 300 req/s | p95 **14.9 ms** / 35 ms, **0 errors** in 180,591 requests | [load test](docs/load-test.md) |
| Training in the cluster (4 candidates, gate, register) | **5 min 50 s** | |
| Promotion → served by every pod (hot reload, no restart) | **≤ 5 min** (measured 2–2.5 min) | [chaos](docs/chaos.md) |
| Spot eviction of a node | 6 min 19 s outage → **0 failed requests** after the fixes | [postmortem 1](docs/postmortems/01-spot-eviction.md) |
| Bad model forced into production | detected in **12 min 10 s** (canary); drift alert: hours | [postmortem 3](docs/postmortems/03-bad-model.md) |
| MLflow database pod killed | back in **3 s**, 0 data lost, 0 failed user requests | [chaos](docs/chaos.md) |
| ai-service image | 716 MB (scikit-learn, LightGBM, MLflow client), 0 CRITICAL CVEs | CI |

## Docs

- [Chaos experiments](docs/chaos.md) and [postmortems](docs/postmortems/)
- [SLOs](docs/slo.md) · [Runbook](docs/runbook.md) (every alert links to its section) · [Load test](docs/load-test.md)
- [MLflow](docs/mlflow.md) (auth, backups, restore drill) · [Model card](https://github.com/ismailchaabane/ai-service/blob/main/docs/model-card.md)
- [Troubleshooting log](docs/troubleshooting.md): **42 real problems**, each with symptom, cause, fix and lesson

## Layout

```
terraform/          bootstrap/ (remote state + budget), modules/ (network, vm, storage), envs/prod/
ansible/            node hardening + k3s install (idempotent)
charts/ai-service/  Helm chart: HPA, PDB, spread 1 per node, rate limit + retry, NetworkPolicy, ServiceMonitor
clusters/prod/
  argocd/           ArgoCD values, root app, apps/ (one Application per component)
  platform/         cert-manager, sealed-secrets, monitoring (rules, dashboards), mlflow
  apps/             ai-service values (image tag bumped by CI), ml-training, traffic-generator, load-test
scripts/            up.sh, gen-dashboards.py, mlflow-*.sh, seal-*.sh
tests/rules/        promtool unit tests for the alerts
docs/               SLOs, runbook, chaos + postmortems, load test, troubleshooting
```

## Rebuild from zero

Needs: an Azure subscription (`az login`), Terraform, Ansible, kubectl, `gh`, a DuckDNS domain.

```bash
# 1. Remote state + budget (once)
cd terraform/bootstrap && cp terraform.tfvars.example terraform.tfvars   # fill in
terraform init && terraform apply
terraform output -raw backend_hcl > ../envs/prod/backend.hcl

# 2. Infrastructure
cd ../envs/prod && cp terraform.tfvars.example terraform.tfvars          # fill in
terraform init -backend-config=backend.hcl && terraform apply

# 3. Nodes + k3s (writes ~/.kube/platform.yaml)
terraform output -raw ansible_inventory > ../../../ansible/inventory.ini
cd ../../../ansible && ansible-playbook playbooks/k3s.yml

# 4. GitOps: ArgoCD + root app; ArgoCD installs everything else from git
cd .. && KUBECONFIG=~/.kube/platform.yaml ./scripts/bootstrap-argocd.sh

# 5. Secrets that can't be in git (sealed for this cluster's key)
./scripts/seal-alertmanager-config.sh        # alert email
./scripts/seal-mlflow-secrets.sh all         # MLflow admin, DB, Blob SAS
./scripts/seal-training-data-sas.sh          # read-only SAS for the training data
# MLflow identities (trainer: registers models; ai-service: read only), see docs/mlflow.md#identities
./scripts/mlflow-create-user.sh trainer ml-training clusters/prod/apps/ml-training/mlflow-trainer.sealedsecret.yaml
./scripts/mlflow-create-user.sh ai-service ai-service clusters/prod/apps/ai-service/secrets/mlflow-ai-service.sealedsecret.yaml
./scripts/mlflow-grant.sh ai-service registered_model phishing-url-detector READ
git add clusters && git commit -m "sealed secrets" && git push   # ArgoCD applies them
```

Or, after the first build, all of it in one command: `./scripts/up.sh` (starts the VMs, follows a changed home
IP, checks Terraform, re-runs Ansible, waits until every ArgoCD app is Synced and Healthy).

Stop paying for compute: `./scripts/up.sh --down`, or GitHub → Actions → **vm-power** (also runs every night).

## Data and licences

Training data: [PhiUSIIL Phishing URL dataset](https://archive.ics.uci.edu/dataset/967) (UCI, CC BY 4.0) and
[Majestic Million](https://majestic.com/reports/majestic-million) (CC BY 3.0), pinned by sha256.
