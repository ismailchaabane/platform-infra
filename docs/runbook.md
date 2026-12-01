# Runbook

Every alert with `owner=platform` links here through its `runbook_url` annotation. Each section answers:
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
1. **Spot eviction of `k3s-agent`** (`k get nodes` shows it `NotReady`): pods should reschedule onto
   `k3s-server` within ~5 min (tolerations default 300 s). If they don't, check `k -n ai-service get events`.
   Restart the VM: `az vm start -g <rg> -n k3s-agent` or `./scripts/up.sh`.
2. **Bad image / crash** (`CrashLoopBackOff`, `ImagePullBackOff`): roll back in git. Revert the CI commit
   that bumped `clusters/prod/apps/ai-service/values-prod.yaml`, push, ArgoCD redeploys (~1 min measured).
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

**Likely causes:** the VMs were off for longer than the 1 h catch-up window (expected, nothing to do: run it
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
