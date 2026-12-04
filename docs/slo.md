# Service level objectives: ai-service

Dashboard: [AI service SLOs](https://grafana.platform-infra.duckdns.org/d/ai-service-slo) ·
Rules: [`rules-ai-service-slo.yaml`](../clusters/prod/platform/monitoring/manifests/rules-ai-service-slo.yaml) ·
What to do when an alert fires: [runbook](runbook.md)

## The objectives

| SLO | Objective | Window | Error budget |
|---|---|---|---|
| **Availability** | **99.5%** of requests get a non-5xx response | 30 days, rolling | 0.5% of requests (≈ 3 h 36 min of total downtime) |
| **Latency** | **95%** of requests are served in **under 500 ms** | 30 days, rolling | 5% of requests may be slower |

Why these numbers: one regular VM plus one Spot VM that Azure can take back at any time. 99.9% would leave
43 minutes a month, less than a single Spot eviction plus a slow node recovery. 99.5% is honest for this
hardware and still strict enough that a bad deploy or a crash loop shows up immediately. 500 ms is generous
for today's placeholder endpoint; it's chosen for Step 5, when `/predict` runs a model.

## How they're measured (SLIs)

Both SLIs come from **Traefik**, the ingress controller every external request goes through, not from the
app itself:

```promql
# availability: share of requests that are 5xx
sum(rate(traefik_service_requests_total{service="ai-service-ai-service-http@kubernetes", code=~"5.."}[W]))
/
sum(rate(traefik_service_requests_total{service="ai-service-ai-service-http@kubernetes"}[W]))

# latency: share of requests slower than 500 ms
1 - sum(rate(traefik_service_request_duration_seconds_bucket{service="...", le="0.5"}[W]))
  / sum(rate(traefik_service_request_duration_seconds_count{service="..."}[W]))
```

- Measuring at the edge counts what users see. When every pod is down the app can't count its own failures,
  but Traefik still answers `502`/`503`, and those burn the budget.
- Traefik's default latency buckets (0.1, 0.3, 1.2, 5 s) have no 0.5 s boundary, so a ratio at exactly
  500 ms would be impossible. The bucket list is overridden in
  [`traefik-helmchartconfig.yaml`](../clusters/prod/platform/monitoring/manifests/traefik-helmchartconfig.yaml).
- Kubelet probes don't go through Traefik, so they don't inflate the numbers. The external uptime check
  (UptimeRobot, `HEAD /health` every 5 min from Europe) and the k6 traffic generator do, on purpose:
  they're real HTTP clients.
- Traffic comes from the [k6 CronJob](../clusters/prod/apps/traffic-generator/k6.yaml) (2 req/s for 2 min every
  5 min) plus real visitors. Without it, a quiet service would have no SLI at all.

Recording rules precompute both ratios for windows 5m, 30m, 1h, 2h, 6h, 1d, 3d (every 30 s) and 30d
(every 5 min), plus:

| Series | Meaning |
|---|---|
| `ai_service:slo_availability:ratio_rate30d` | availability over 30 days |
| `ai_service:slo_availability:error_budget_remaining` | 1 = untouched, 0 = spent, < 0 = SLO broken |
| `ai_service:slo_latency:error_budget_remaining` | same for latency |
| `ai_service:slo_errors:ratio_rate<W> / 0.005` | **burn rate** over window W (1 = budget lasts exactly 30 days) |

Prometheus keeps 30 days of data (capped at 8 GB) so the 30-day window is real. Until the platform has been
running 30 days, "30d" means "since Prometheus was installed" (2026-12-01).

## Alerting on burn rate

Alerting on "error rate > X" is either noisy or slow. Instead, the alerts follow the multi-window,
multi-burn-rate method from the [Google SRE workbook](https://sre.google/workbook/alerting-on-slos/):

| Alert | Fires when | Budget spent before it fires | Severity |
|---|---|---|---|
| `…BudgetBurnFast` | burn > **14.4x** over 1 h **and** 5 min | 2% in 1 hour | critical (phone) |
| | or burn > **6x** over 6 h **and** 30 min | 5% in 6 hours | critical (phone) |
| `…BudgetBurnSlow` | burn > **3x** over 1 d **and** 2 h | 10% in 1 day | warning |
| | or burn > **1x** over 3 d **and** 6 h | 10% in 3 days | warning |

The long window proves the problem is significant; the short window makes the alert stop soon after the
problem is fixed. There's one pair of alerts for availability (`AIServiceErrorBudgetBurn*`) and one for
latency (`AIServiceLatencyBudgetBurn*`). `AIServiceDown` fires independently after 2 minutes with no
healthy pod, because a total outage deserves a page even before the burn-rate math catches up.

Known limitation: at low traffic a handful of errors is a large ratio, so the fast-burn alert can fire on
small absolute numbers. With the generator sending ~240 requests every 5 minutes, one error in a 5-minute
window is 0.4%, below the 7.2% fast-burn threshold.

## Prediction latency

A third SLO, for the model itself (step 5), measured **inside the app** (`http_request_duration_seconds` with
`path="/predict"`), so it isolates the model + request handling from network and Traefik:

- **SLO:** 99% of `POST /predict` requests are answered in **< 100 ms** over 30 days → budget 1%.
- **Alert:** `AIModelPredictLatencyBudgetBurnFast` (critical) at 14.4x over 1 h and 5 min.
- Why 100 ms: the promotion gate already guarantees model p99 ≤ 20 ms; 100 ms leaves room for request
  parsing and GC pauses, and is still invisible inside the 500 ms edge SLO.

Model-quality signals (version, age, verdict drift, load failures) are alerts, not SLOs: see
`clusters/prod/platform/monitoring/manifests/rules-ai-model.yaml` and the [runbook](runbook.md#aimodelnotloaded).

## Error budget policy

What happens depending on the budget left (it's a personal project, so "the team" is me):

- **> 50% left:** ship freely, chaos experiments (Step 6) allowed.
- **< 50% left:** look at what spent it before the next risky change; write it down in the postmortem if it was an incident.
- **≤ 0% (SLO broken):** no feature deploys and no chaos experiments until the 30-day availability is back
  above 99.5%. Only fixes and reliability work.

## Measured

Numbers are filled in from the dashboard, never estimated.

| Date | Availability (30d) | Under 500 ms (30d) | Budget left | Note |
|---|---|---|---|---|
| 2026-12-01 | 100% | 100% | 100% / 100% | Prometheus installed today; first k6 run 241/241 OK, edge p95 ≈ 24 ms. Fill in again after 30 days. |
