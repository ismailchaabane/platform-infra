# Load test: ai-service `/predict` with autoscaling (step 5.6)

On-demand k6 Job (`clusters/prod/apps/load-test/k6-load.yaml`, suspended CronJob). It calls the Service inside
the cluster, because the public ingress is rate limited per client IP (20 req/s, burst 40) and all cluster
traffic leaves through one IP.

```bash
kubectl -n load-test create job --from=cronjob/k6-load load-$(date +%s)
kubectl -n load-test logs -f job/<name>          # summary at the end
```

Profile: random hostnames (so caches don't flatter the result), `POST /predict` only. Warm up to 50 req/s
(1 min), hold 50 (2 min), ramp to 150 (2 min), hold 150 (4 min), back down (1 min). Pass criteria:
< 1% errors, p95 < 500 ms (the edge latency SLO).

## Results (2026-12-05, model v1, 2 × D2s_v3 nodes)

| Metric | Value |
|---|---|
| Requests | **60,298** in 10 min (100 req/s average, 150 peak) |
| Errors | **0** (0.00%) |
| Latency p50 / p95 / p99 / max | **4.5 / 15.3 / 56.6 / 241 ms** |
| Replicas | 2 → **4** (max) |
| Scale-out reaction | target crossed at ~66 s (67% → 90%), 3rd pod at ~98 s, 4th Ready by ~115 s |
| CPU at 150 req/s | ~190% of request per pod = **~0.19 core per pod, ~0.76 core total** |
| Back to baseline | 2 pods after the 5-min scale-down window |

HPA timeline (seconds since start: current/desired replicas @ CPU % of request):

```
0:2/2@6%  50:2/2@38%  66:2/2@67%  82:2/3@90%  98:3/4@123%  115:4/4@128%  163:4/4@85%  212:4/4@64%
260:4/4@122%  320:4/4@177%  385:4/4@193%  502:4/4@192%  567:4/4@174%  584:4/4@116%  646:4/4@6%
```

## What it shows

- **The service holds 150 req/s with p95 15 ms and no errors** on two small nodes. The prediction SLO
  (99% of `/predict` < 100 ms) held during the whole test, scale-out included.
- The p99 (57 ms) and max (241 ms) come from the scale-out: new pods take their first requests while still
  warming up (same effect as troubleshooting #30).
- **The HPA scales on a CPU request that is too small.** 100m was sized for the placeholder. It scaled out
  already at ~50 req/s and spent the peak at max replicas, at 190% of target, while latency was still fine:
  it had no room left to react to more load. Measured cost: ~2.7m CPU per req/s at 50 req/s (2 pods at 67%),
  ~5m per req/s at 150 req/s (4 pods at 190%), so 2 pods cross the 70% target at ~50 req/s. Options: raise the request to ~250m (4 pods would reserve 1 core of the 4 in the cluster) or
  raise `maxReplicas`. Kept as is for now; revisit in step 6 (traffic spike experiment).

## Side effects to expect

- **Model drift signals.** The test's random hostnames are mostly scored as phishing (the phishing share went
  to 73% for the hour). About 6 hours later, when the test leaves the 6-hour window but is still in the 7-day
  one, `AIModelVerdictDrift` can fire (6 h share < half the 7-day share). Expected after a load test:
  silence it in Alertmanager for 7 days, or ignore it. Synthetic traffic and drift signals don't mix; tagging
  synthetic requests so the model metrics can exclude them is a step 6 item.
- **Grafana** became unusable during the first attempts at the screenshot, unrelated to the load test itself
  (troubleshooting #33).
