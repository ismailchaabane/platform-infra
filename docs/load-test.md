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
- **The HPA scaled on a CPU request that was too small.** 100m was sized for the placeholder. It scaled out
  already at ~50 req/s and spent the peak at max replicas, at 190% of target, while latency was still fine:
  it had no room left to react to more load. Measured cost: ~2.7m CPU per req/s at 50 req/s (2 pods at 67%),
  ~5m per req/s at 150 req/s (4 pods at 190%). Fixed in step 6: request **250m** (below).

## Re-test after the fix (step 6 traffic-spike experiment, 2026-12-08, request 250m, model v2)

| | 100m (2026-12-05) | **250m, 150 req/s** | **250m, 300 req/s** |
|---|---|---|---|
| Requests / errors | 60,298 / 0 | 60,300 / **0** | 120,291 / **0** (9 iterations dropped by k6) |
| p50 / p95 / p99 / max | 4.5 / 15.3 / 56.6 / 241 ms | 4.8 / 14.9 / **39.5** / 549 ms | 8.7 / 35.2 / 80.1 / 307 ms |
| Replicas at 50 req/s | 2 → 3 (67% → 90%) | **2** (35–67%) | 3 (73%) |
| Replicas / CPU at peak | 4 @ 190% (maxed) | 4 @ ~82% | 4 @ ~180% (maxed) |
| Prediction SLO (worst 5 min, > 100 ms) | held | held | **0.48%** of calls (SLO allows 1%) |

HPA timelines (seconds: current/desired @ CPU % of request):

```
150 req/s: 0:2/2@4%  64:2/2@67%  76:2/3@80%  93:3/3@63%  256:3/3@76%  273:3/4@82%  285:4/4@91%  303:4/4@108%  332..555:4/4@81-85%  631:4/4@2%
300 req/s: 33:4/3@18%  81..199:3/3@72-75%  215:3/4@88%  231:4/4@109%  317..559:4/4@172-185%  634:4/4@3%
```

- With 250m the HPA reacts to the spike instead of to the warm-up: 2 pods handle 50 req/s, the 3rd and 4th
  pods arrive during the ramp, and 150 req/s runs at the target with room to spare.
- **300 req/s is the limit of this setup, not of the SLO:** latency stays within the prediction SLO (p99 80 ms),
  but the HPA is at max replicas at 180%: more load would queue. Next lever: `maxReplicas` 6 (the 4-core
  cluster has room: ~1.8 cores used by ai-service at 300 req/s), not a larger request.

## Side effects to expect

- **Model drift signals (fixed).** The first test's random hostnames were mostly scored as phishing (the
  phishing share went to 73% for the hour), which would have fired `AIModelVerdictDrift` about 6 hours later.
  Since then k6 sends `X-Traffic-Source: load-test` (the generator sends `canary`), the service labels
  `ai_service_predictions_total` with `source`, and the drift rules and the score histogram leave load tests out.
- **Grafana** became unusable during the first attempts at the screenshot, unrelated to the load test itself
  (troubleshooting #33).
