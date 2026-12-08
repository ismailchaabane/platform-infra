# Runbook

Every alert (`owner=platform` and `owner=ml`) links here through its `runbook_url` annotation. Each section answers:
what it means, how to confirm it, what to do, how to know it's fixed.

Shortcuts used below:

```bash
export KUBECONFIG=~/.kube/platform.yaml
k() { kubectl "$@"; }
```

Links: [Grafana](https://grafana.platform-infra.duckdns.org) · [ArgoCD](https://argocd.platform-infra.duckdns.org) ·
[SLOs](slo.md) · [MLflow](mlflow.md) · [Troubleshooting log](troubleshooting.md)

**Where alerts arrive:** email (Alertmanager → Gmail SMTP; config sealed, template in
`clusters/prod/platform/monitoring/alertmanager.yaml.tmpl`). Independently of the cluster, **UptimeRobot**
checks `ai…/health`, `argocd…/healthz` and `grafana…/api/health` every 5 minutes and emails too: if UptimeRobot
says "down" but no Alertmanager email came, the whole cluster (or its network) is probably down.

If the cluster itself is unreachable (no Grafana, no kubectl): the VMs may be deallocated or evicted.
Run `./scripts/up.sh` from the repo root; it starts the VMs, updates DNS and waits for ArgoCD.

---

## AIServiceDown

**Means:** for 2 minutes no ai-service pod has been scrapeable by Prometheus, or the Deployment has had
0 available replicas. Users get `502`/`503` from Traefik. Severity: critical.

**Confirm:**
```bash
curl -si https://ai.platform-infra.duckdns.org/health | head -1
k -n ai-service get pods -o wide
k -n ai-service describe deploy ai-service | tail -20
k get nodes
```

**Likely causes and fixes:**
1. **Spot eviction of `k3s-agent`** (`k get nodes` shows it `NotReady`): the replica on `k3s-server` keeps
   serving (one replica per node is enforced, and Traefik retries on the live pod); the evicted replica is
   recreated on the server ~30 s after the node is unreachable ([postmortem 1](postmortems/01-spot-eviction.md)).
   If both replicas were on the agent, check the spread constraint. Restart the VM:
   `az vm start -g rg-platform-prod -n vm-k3s-agent` or `./scripts/up.sh`.
2. **Bad image / crash** (`CrashLoopBackOff`, `ImagePullBackOff`): roll back in git, see
   [Rollback a release](#rollback-a-release).
3. **Readiness failing** (`0/1 Running`): `k -n ai-service logs deploy/ai-service`, then fix forward or roll back.
4. **NetworkPolicy change** blocking Prometheus only: the service works from outside but `up == 0`.
   Check `k -n ai-service get networkpolicy ai-service -o yaml`.

**Fixed when:** `/health` returns 200, the alert resolves, and the AI service dashboard shows traffic again.
Then write a postmortem if users were affected for more than a few minutes.

## AIServiceErrorBudgetBurnFast

**Means:** the share of 5xx responses is high enough that the 30-day budget (0.5%) would be gone in about
2 days (14.4x over 1 h) or 5 days (6x over 6 h). Severity: critical.

**Confirm:** [SLO dashboard](https://grafana.platform-infra.duckdns.org/d/ai-service-slo) → burn rate panel,
and the "Requests/s by status code" panel on the
[AI service dashboard](https://grafana.platform-infra.duckdns.org/d/ai-service): which code, which path?

```bash
k -n ai-service get pods
k -n ai-service logs deploy/ai-service --since=15m | grep -iE "error|exception|traceback" | tail
k -n argocd get application ai-service -o jsonpath='{.status.history[-1]}'   # was there a recent deploy?
```

**Do:**
- `502`/`503`/`504` (the edge couldn't reach a pod): see [AIServiceDown](#aiservicedown), pods may be restarting.
- `500` (the app is failing): if it started with a deploy, **roll back first, debug after** (revert the image
  bump commit). Otherwise read the logs.

**Fixed when:** the 5-minute burn rate drops below 1 and the alert resolves (the short window makes this
happen within minutes). Note the budget consumed for the postmortem.

## AIServiceErrorBudgetBurnSlow

**Means:** a smaller but sustained error rate: 3x over a day, or 1x over 3 days. Not an emergency, but left
alone it spends the whole month's budget. Severity: warning.

**Confirm / do:** same queries as above, but look for a pattern over hours: one path, one pod, one node,
a time of day (e.g. every Spot eviction, every k6 run). Fix within the day; check the
[error budget policy](slo.md#error-budget-policy).

## AIServiceLatencyBudgetBurnFast

**Means:** more than 72% (14.4 × 5%) of requests over 1 h, or 30% over 6 h, take longer than 500 ms.
Severity: critical.

**Confirm:** AI service dashboard → latency panels. Compare **edge** and **app** latency:
- app latency high too → the code is slow (Step 5: the model), or CPU is throttled. Check the CPU panel and
  `k -n ai-service top pods`.
- only edge latency high → network/node problem or Traefik. Check the cluster dashboard (node CPU, network)
  and `k -n kube-system logs deploy/traefik --since=15m`.

**Do:** if a deploy caused it, roll back. If one pod is slow (noisy neighbour, node under pressure),
delete it so it reschedules. If both nodes are saturated, look at what grew in "CPU by namespace".

**Fixed when:** p95 is back under 500 ms and the alert resolves.

## AIServiceLatencyBudgetBurnSlow

**Means:** latency is above target for a sustained period (3x over a day, or 1x over 3 days). Severity: warning.

**Do:** find the trend (a deploy, growing data, a busier node), then fix it or change the SLO deliberately in
[slo.md](slo.md) if the target was wrong. Don't just keep ignoring it.

## PodCrashLooping

**Means:** a container has been in `CrashLoopBackOff` for 5 minutes. Severity: warning (it becomes
`AIServiceDown` if it's all ai-service pods).

**Confirm:**
```bash
k get pods -A | grep -i crash
k -n <ns> describe pod <pod> | sed -n '/State:/,/Ready:/p;/Events:/,$p'
k -n <ns> logs <pod> -c <container> --previous
```

**Common causes:** a bad config or missing secret (logs say so on start), `OOMKilled` (Last State reason:
raise the memory limit in git), a failing liveness probe (probe too strict, or the app is really hanging),
a dependency that isn't up yet.

**Do:** fix in git (never `kubectl edit`, ArgoCD would revert it), push, watch the pod come up. For a
platform component, check the [troubleshooting log](troubleshooting.md) first: it may have happened before.

**Fixed when:** the pod is Running and Ready and the restart count stops increasing.

## NodeDiskUsageHigh

**Means:** a node's root filesystem is more than 80% full. local-path PVCs (Prometheus, Alertmanager,
later MLflow/Postgres) are stored on this disk, so a full disk takes them down too. Severity: warning.

**Confirm:**
```bash
ssh <node> 'df -h / && sudo du -xh --max-depth=2 /var/lib/rancher 2>/dev/null | sort -h | tail'
```

**Do:**
- Unused container images: `ssh <node> 'sudo k3s crictl rmi --prune'`.
- Logs: `ssh <node> 'sudo journalctl --vacuum-size=200M'`.
- A PVC that grew: see [PersistentVolumeUsageHigh](#persistentvolumeusagehigh).
- Still not enough: increase the OS disk size in Terraform (`modules/vm`), apply, grow the filesystem.

**Fixed when:** under 80% and the alert resolves.

## PersistentVolumeUsageHigh

**Means:** a PVC is more than 80% full. Two rules use this section:
- `PersistentVolumeUsageHigh`: kubelet volume stats. Exact for CSI volumes; for local-path PVCs (plain
  directories on the node disk) kubelet reports the whole disk, so it then fires together with
  [NodeDiskUsageHigh](#nodediskusagehigh): treat it as that.
- `PrometheusVolumeUsageHigh`: the Prometheus 10 Gi local-path volume, computed from the TSDB's own size
  against the 10 Gi request (the only real fill level for a local-path PVC).

**Do (Prometheus):** retention is 30 days with an 8 GB size cap, so Prometheus deletes old data before the
volume fills. If the alert fires anyway, something adds a lot of series (high-cardinality labels):
```promql
topk(10, count by (__name__) ({__name__=~".+"}))
```
Drop the offending metric/label (relabeling in the ServiceMonitor) or lower `retentionSize` in
`clusters/prod/platform/monitoring/values.yaml`.

**Do (other PVCs):** find what grows and clean it up, or raise the PVC size in git (only if the storage class
allows expansion; local-path doesn't, which means recreating the volume, so back up first).

**Fixed when:** under 80%.

## CertificateExpiresSoon

**Means:** a TLS certificate expires in under 14 days. cert-manager renews 30 days before expiry, so renewal
has been failing for more than 2 weeks. `CertificateNotReady` (a certificate not Ready for 30 min) also points
here. Severity: warning, becomes an outage on the expiry date.

**Confirm:**
```bash
k get certificate -A
k -n <ns> describe certificate <name>
k get certificaterequests,orders,challenges -A
k -n cert-manager logs deploy/cert-manager --since=1h | grep -iE "error|fail" | tail
```

**Common causes:**
- HTTP-01 challenge can't be reached: DNS points to an old IP after a rebuild (run
  `scripts/duckdns-update.sh`), or port 80 is blocked (NSG / Traefik).
- Let's Encrypt rate limits (too many re-issues while testing): wait, or use `letsencrypt-staging` meanwhile.

**Do:** fix the cause, then force a retry: `k -n <ns> delete certificaterequest <name>` (cert-manager creates a
new one). Check the issued date with `k -n <ns> get secret <tls-secret> -o jsonpath='{.data.tls\.crt}' | base64 -d | openssl x509 -noout -dates`.

**Fixed when:** the certificate is Ready and `notAfter` is ~90 days away.

## AIModelNotLoaded

**Means:** an ai-service pod has had no model for 10 min (`ai_service_model_version == 0`). It stays
not-ready, so Traefik sends traffic to the others. If no pod has a model, `AIServiceDown` fires too.

**Confirm:**
```bash
k -n ai-service get pods
k -n ai-service logs deploy/ai-service --tail=50 | grep -i "model\|registry"
```

**Likely causes:**
1. MLflow down or unreachable at pod start: see [MLflowDown](#mlflowdown) and
   [AIModelRegistryUnreachable](#aimodelregistryunreachable). Pods retry every 5 minutes on their own.
2. No `champion` alias yet (fresh registry, or someone deleted it): set it to the last good version:
   MLflow UI → Models → phishing-url-detector → version → Aliases, or
   `MlflowClient().set_registered_model_alias("phishing-url-detector", "champion", "<version>")`.
3. Load error: see [AIModelLoadFailing](#aimodelloadfailing).

**Fixed when:** the pod is Ready and the "Served version" panel on the AI model dashboard is > 0.

## AIModelVersionsDiverge

**Means:** pods have served different model versions for 15 min. Normal for up to ~5 min after a promotion
(each pod polls the registry every 5 minutes). Longer means a load fails on some pods.

**Confirm:** `k -n ai-service logs <pod> | grep -i loaded` on each pod; see [AIModelLoadFailing](#aimodelloadfailing).

**Do:** if one pod is stuck, delete it (`k -n ai-service delete pod <pod>`): the new one loads the champion at start.

## AIModelLoadFailing

**Means:** the champion changed but a pod couldn't load it. **Pods keep serving the previous model**; nothing
is down, but the promotion didn't happen.

**Confirm:** `k -n ai-service logs deploy/ai-service | grep -A5 "loading .* failed"`.

**Likely causes:**
1. `UntrustedTypesFoundException`: the new model contains a type that isn't in `TRUSTED_TYPES`
   (`ai-service/app/modelio.py`). The test `tests/test_modelio.py` should have caught it; add the type
   (after checking it's safe), release, and the pods load it on the next poll.
2. Artifact download failed (Blob SAS expired → `AuthenticationFailed`): see [MLflowDown](#mlflowdown) cause 3.
3. Memory: a much bigger model OOM-kills the pod while loading (`k -n ai-service describe pod`, `OOMKilled`).

**Rollback** (if the new version itself is bad): point `champion` back at the previous version (see
AIModelNotLoaded, cause 2). Pods follow within 5 minutes.

## AIModelRegistryUnreachable

**Means:** more than half of ai-service's registry checks failed for 30+ min. **Serving continues** with the
model in memory; promotions don't reach production and new pods (HPA scale-up, restarts) can't become ready.

**Confirm:**
```bash
k -n ai-service logs deploy/ai-service --tail=30 | grep "registry check failed"
curl -s -o /dev/null -w '%{http_code}\n' https://mlflow.platform-infra.duckdns.org/health
```

**Likely causes:** MLflow down ([MLflowDown](#mlflowdown)); the `ai-service` MLflow user lost its permissions
or its password was rotated without restarting the pods (`401`/`403` in the logs: re-run
`scripts/mlflow-create-user.sh`, see [mlflow.md](mlflow.md#identities)); NetworkPolicy changed in `mlflow`.

**Fixed when:** the poll panel on the AI model dashboard shows only `ok`.

## AIModelStale

**Means:** the served model was registered more than 15 days ago: two weekly trainings in a row didn't
produce a champion.

**Confirm:**
```bash
k -n ml-training get cronjob train-phishing
k -n ml-training get jobs --sort-by=.metadata.creationTimestamp | tail -3
k -n ml-training logs job/<last-job> | grep -i "gate\|error"
```

**Likely causes:**
1. Jobs failed (OOM, MLflow down, data SAS expired `403`): fix and re-run
   `k -n ml-training create job --from=cronjob/train-phishing train-manual-$(date +%s)`.
2. Jobs ran but the **gate refused** every new model (`gate: failed` tag on the MLflow run, reasons listed). That
   is the gate working: the old model is still the best one. Investigate the data/metrics before relaxing anything.
3. VMs were off from Sunday 03:00 UTC for more than 4 days (the catch-up window): run it by hand.

## AIModelCanaryWrong

**Means:** the k6 canary sends URLs whose right verdict it knows (`X-Expected-Verdict`), and the served model
got more than 20% of them wrong over 15 minutes (normally 0%). Only model-scored answers count (known-good
sites never reach the model). Severity: critical: a bad model is serving.

**Confirm:** AI model dashboard → "Canary known answers". Did the served version change just before?

**Do:** roll back the champion now, then investigate:
```bash
# point champion at the previous good version (MLflow UI → Models → phishing-url-detector → Aliases, or:)
MLFLOW_TRACKING_URI=https://mlflow.platform-infra.duckdns.org MLFLOW_TRACKING_USERNAME=admin \
MLFLOW_TRACKING_PASSWORD="$(cat ~/.config/platform/mlflow-admin.password)" \
python -c 'from mlflow import MlflowClient; MlflowClient().set_registered_model_alias("phishing-url-detector", "champion", "<good version>")'
```
Pods follow within 5 minutes (registry poll). Then check how the bad version got the alias: the gate tags
every version (`gate`, `gate_reasons`); a version without `gate=passed` was promoted by hand.

If the version did not change, a canary URL may have changed (edited k6 list) or the world did (a canary
"legitimate" host went bad): check the per-host answers with `curl` before blaming the model.

## AIModelErrors

**Means:** the model raised on at least one `/predict` call in the last 10 minutes; those calls got a 500
(`ai_service_model_errors_total`). Any count is a bug.

**Confirm:** `k -n ai-service logs deploy/ai-service | grep -A15 "failed on host"` (traceback + the host that
broke it, cut at 100 characters).

**Do:** reproduce locally with that host (`PhishingDetector.explain([host])` on the same version from MLflow).
If it started with a new champion, roll back the champion (see [AIModelNotLoaded](#aimodelnotloaded), cause 2)
and add the input to the tests before the next promotion.

## AIModelInferenceSlow

**Means:** model p99 inference time > 50 ms over 30 min with at least 300 calls, for 15 min (the gate allows 20 ms at promotion). The first calls after a model load are slower (warm-up); the volume floor keeps them from firing this at low traffic.

**Confirm:** AI model dashboard → Speed; AI service dashboard → CPU per pod; `k top pods -n ai-service`.

**Likely causes:** CPU starvation on the node (other workloads, the training job landed on the same node as
ai-service: check `k get pods -A -o wide`); HPA at max replicas (traffic spike); a new model that is slower
than the gate measured (then roll back the champion).

## AIModelVerdictDrift

**Means:** the share of `phishing` verdicts in the last 6 h is over 2x or under half its 7-day value, with
more than 500 predictions. Either the inputs changed or the model did.

**Confirm:** AI model dashboard → Answers. Did the served version change at the same time (Served version
panel)? Did traffic change (Predictions/s by reason: a jump in `allowlist` means more popular sites asked)?

Load tests are excluded (`X-Traffic-Source: load-test`); the k6 generator's own traffic (`canary`) counts.

**Do:**
1. Version changed at that moment → the new model behaves differently from the old one on real traffic:
   roll back the champion, then compare the two runs in MLflow.
2. Same version → the inputs changed (new traffic source, a phishing campaign, the traffic generator was
   edited). Check the logs; a real shift in inputs is a reason to look at retraining data, not an outage.

The model never sees labels in production, so this is a proxy signal, not accuracy. See the
[model card](https://github.com/ismailchaabane/ai-service/blob/main/docs/model-card.md#monitoring).

## AIModelPredictLatencyBudgetBurnFast

**Means:** the prediction SLO (99% of `/predict` < 100 ms inside the app, [slo.md](slo.md#prediction-latency))
is burning 14.4x: > 14% of calls are slow, for 1 h and the last 5 min. Severity: critical.

**Confirm:** AI model dashboard → Speed (is it inference or the rest of the request?); CPU per pod; HPA replicas.

**Do:** if CPU-bound and the HPA is at max → raise `hpa.maxReplicas` (if the nodes have room) or reduce load
(rate limit); if inference is slow → see [AIModelInferenceSlow](#aimodelinferenceslow).

## MLflowDown

`MLflowPostgresDown` also points here.

**Means:** the MLflow server (or its Postgres) has had no ready replica for 10 min (5 min for Postgres).
Training runs and model promotion fail. **ai-service keeps serving**: it has its model in memory and only
talks to MLflow when a new champion is promoted. Severity: warning.

**Confirm:**
```bash
k -n mlflow get pods -o wide
k -n mlflow describe pod -l app=mlflow | sed -n '/Last State/,/Ready:/p;/Events:/,$p'
k -n mlflow logs deploy/mlflow --tail=50
```

**Likely causes:**
1. `OOMKilled`: see [troubleshooting #23](troubleshooting.md#23-mlflow-server-oomkilled-at-15-gi). Check that
   the job runner and the AI gateway are still off.
2. Postgres down. MLflow fails its DB connection on start; `k -n mlflow logs mlflow-postgres-0`. Disk full on
   k3s-server: [NodeDiskUsageHigh](#nodediskusagehigh).
3. SAS token expired (2027-12-01): artifact uploads/downloads fail with `AuthenticationFailed` in the logs,
   the UI still works. Run `./scripts/seal-mlflow-secrets.sh sas`, commit, restart the deployment.

**Fixed when:** `curl -s -o /dev/null -w '%{http_code}' https://mlflow.platform-infra.duckdns.org/health` → 200
and the alert resolves.

## MLflowBackupMissing

**Means:** no successful Postgres backup for more than 26 h. Severity: warning (data isn't lost yet, but the
next incident could lose a day or more of runs).

**Confirm:**
```bash
k -n mlflow get cronjob mlflow-postgres-backup
k -n mlflow get jobs --sort-by=.metadata.creationTimestamp | tail -3
k -n mlflow logs job/<last-job> -c dump; k -n mlflow logs job/<last-job> -c upload
```

**Likely causes:** the VMs were off for longer than the 24 h catch-up window (expected, nothing to do: run it
by hand), SAS expired (`403` in the upload log, see above), Postgres down.

**Do:** fix the cause, then run a backup now: `k -n mlflow create job --from=cronjob/mlflow-postgres-backup backup-manual-$(date +%s)`.

**Fixed when:** the job completes and the alert resolves.

## MLflow restore

For a **real** restore (Postgres volume lost or data corrupted). Practise with
`./scripts/mlflow-restore-test.sh` first; it only touches a throwaway namespace.

1. Stop writers: `k -n mlflow scale deploy/mlflow --replicas=0` (and suspend the training CronJob).
2. If the volume is gone, let ArgoCD recreate the StatefulSet. Postgres starts empty with the same password
   from the SealedSecret.
3. Pick the backup (`az storage blob list --auth-mode key --account-name <sa> -c db-backups --prefix mlflow/ -o table`),
   download both `.dump` files, then:
   ```bash
   for db in mlflow mlflow_auth; do
     k -n mlflow exec -i mlflow-postgres-0 -- pg_restore -U mlflow -d $db --clean --if-exists --no-owner < $db.dump
   done
   ```
4. `k -n mlflow scale deploy/mlflow --replicas=1`, log in, check the latest runs and the `champion` alias.
5. Postmortem: what was lost (runs since the backup), how long it took.

---

## Rollback a release

Every deploy is one commit by CI (`ai-service: deploy <tag>`). Roll back = revert it (measured: 10 s from push
to the bad pod gone, [postmortem 4](postmortems/04-bad-release.md)):

```bash
cd platform-infra && git pull
git log --oneline -5 -- clusters/prod/apps/ai-service/values-prod.yaml     # find the bad "deploy <tag>" commit
git revert --no-edit <sha> && git push                                     # (git revert has no -q option)
k -n argocd annotate app ai-service argocd.argoproj.io/refresh=normal --overwrite   # don't wait for the 60 s poll
k -n ai-service rollout status deploy/ai-service
```

Then fix forward in ai-service (a revert commit there deploys a new tag through CI as usual).

**Model rollback** is different: move the `champion` alias (see [AIModelCanaryWrong](#aimodelcanarywrong)).
Pods follow within 5 minutes; to switch at once, delete the pods one at a time
(`k -n ai-service delete pod <pod>`, wait for Ready, next): each new pod loads the current champion at start.

## Built-in kube-prometheus-stack alerts

The chart also ships ~150 generic Kubernetes alerts (`KubePodNotReady`, `NodeFilesystemAlmostOutOfSpace`,
`TargetDown`, …). They show in Alertmanager and Grafana, carry their own `runbook_url` to
[runbooks.prometheus-operator.dev](https://runbooks.prometheus-operator.dev/), and only the **critical** ones are
sent to the phone. Several overlap with the alerts above; when both fire, start with the section here.

`Watchdog` is always firing on purpose: it proves the alerting pipeline works. It is never sent to the phone.

## Testing the alert pipeline

Send a test alert straight to Alertmanager (it's emailed like a real one; done 2026-12-01, received):

```bash
k -n monitoring port-forward svc/kps-kube-prometheus-stack-alertmanager 9093 &
curl -s -XPOST localhost:9093/api/v2/alerts -H 'Content-Type: application/json' -d '[{
  "labels": {"alertname": "TestAlert", "severity": "critical", "owner": "platform"},
  "annotations": {"summary": "Test alert from the runbook", "runbook_url": "https://github.com/ismailchaabane/platform-infra/blob/main/docs/runbook.md#testing-the-alert-pipeline"}
}]'
```
