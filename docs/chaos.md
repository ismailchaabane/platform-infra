# Chaos experiments (step 6)

Seven ways to break the platform on purpose, each measured the same way: an outside probe (`POST /predict`
on the public URL every 0.5 s, from outside Azure), Prometheus `ALERTS` and Alertmanager polled every 10 s,
Kubernetes state every 5 s. All times UTC, 2026-12-07/08. Every finding has a fix in git and, where it
mattered, a re-test. Long form: [postmortems](postmortems/).

| # | Experiment | What happened | Detected by / in | User impact | Fixed & re-tested |
|---|---|---|---|---|---|
| 1 | **MLflow Postgres pod killed** (`kubectl delete pod mlflow-postgres-0`, twice) | Postgres Ready in **2–3 s**; MLflow API unavailable ~5 s (one request timed out; once a stale pooled connection gave one 503) | nothing (correct: `MLflowPostgresDown` waits 5 min) | **0** / 293 probe requests failed; **0 data lost** (21 runs, 2 versions, 384 metrics before and after) | n/a (troubleshooting #42) |
| 2 | **Bad release** (model alias typo pushed through CI) | 48/48 tests green; new pod never ready, rollout stuck, old pods served | `AIModelNotLoaded` in **10 min 26 s** (and a misleading `AIModelRegistryUnreachable`) | **0** / 2,573 | test added; "not found" ≠ "unreachable"; rollback **10 s** by `git revert` → [postmortem 4](postmortems/04-bad-release.md) |
| 3 | **Node down: real Spot eviction** (`az vm simulate-eviction`) | Both replicas were on the evicted node; pods moved only after the 300 s default toleration | `AIServiceDown` in **2 min 33 s** | **6 min 19 s outage**, 633 / 1,082 failed | enforced spread + 30 s toleration + Traefik retry → re-test **0 / 353 failed** → [postmortem 1](postmortems/01-spot-eviction.md) |
| 4 | **Bad model** (trained on shuffled labels) | Gate blocked it **2 / 2** times (recall 0.010 vs bar 0.50). Forced by hand: pods served it after 95 s | new canary alert `AIModelCanaryWrong` in **12 min 10 s**; the drift alert would have needed hours | 0 errors, **~15.5 min of wrong answers** (phishing share 93% → 12%) | canary known answers + critical alert (built before the forced run, fired) → [postmortem 3](postmortems/03-bad-model.md) |
| 5 | **Traffic spike** (k6 in-cluster, 150 and 300 req/s) | 100m request: HPA maxed out at 50 req/s. 250m: 2→3→4 during the ramp, 82% at 150 req/s | n/a | **0 errors** in 180,591 requests; p99 39.5 ms (150 req/s), 80 ms (300 req/s); prediction SLO held | CPU request 100m → 250m, re-tested → [load-test.md](load-test.md#re-test-after-the-fix-step-6-traffic-spike-experiment-2026-12-08-request-250m-model-v2) |
| 6 | **MLflow down** 27 min (scaled to 0) | Running pod kept serving. A restarted pod **crash-looped** (startup waited on MLflow), so `AIModelNotLoaded` couldn't fire; `AIModelRegistryUnreachable` never fired (retries) | `MLflowDown` in **10 min 40 s** | **0** / 3,198 | non-blocking startup (verified live during the outage), bounded MLflow retries → [postmortem 2](postmortems/02-mlflow-down.md) |
| 7 | **Retraining fails** (training Job during the MLflow outage) | Trained 5 min, then hung in client retries; failed after **26 min 17 s** | `KubeJobFailed`; `AIModelStale` after 15 days without a champion is proven by a **promtool unit test** ([tests/rules](../tests/rules/ai-model.test.yml)), not live | none (the old champion keeps serving) | init container fails the Job in ~3 min if MLflow is down; re-tested (398 s for both attempts) |

Also proven live: **hot reload of a new model** without a restart: the weekly CronJob promoted v2 on 2026-12-06
at 03:08:00, pods switched at 03:10 and 03:11; v4 and back in experiment 4; v5 promoted by the retried Job.

## How to run them again

```bash
export KUBECONFIG=~/.kube/platform.yaml
# 1 DB pod
kubectl -n mlflow delete pod mlflow-postgres-0
# 3 Spot eviction (Azure really evicts the VM; start it again afterwards)
az vm simulate-eviction -g rg-platform-prod -n vm-k3s-agent
az vm start -g rg-platform-prod -n vm-k3s-agent
# 4 bad model through the pipeline (the gate must refuse it)
kubectl -n ml-training create job --from=cronjob/train-phishing chaos-shuffled --dry-run=client -o json \
  | jq '.spec.template.spec.containers[0].args += ["--chaos-shuffle-labels","--only","logreg_ngrams_plus_features"]' \
  | kubectl create -f -
# 5 traffic spike (PEAK_RPS in the CronJob, default 150)
kubectl -n load-test create job --from=cronjob/k6-load load-$(date +%s)
# 6 MLflow down (pause ArgoCD self-heal for this app only, then undo both)
kubectl -n argocd annotate app mlflow argocd.argoproj.io/skip-reconcile=true
kubectl -n mlflow scale deploy mlflow --replicas=0
kubectl -n argocd annotate app mlflow argocd.argoproj.io/skip-reconcile-      # ArgoCD restores it
```

## Error budget

Availability SLO: 99.5% over 30 days = 216 min. The only user-facing outage, experiment 3 before the fix,
cost ~6.3 min (**~3% of the month's budget**). Every other experiment: 0 failed requests.
