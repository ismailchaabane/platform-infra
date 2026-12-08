# Postmortem: a Spot eviction took ai-service down for 6 minutes

**Date:** 2026-12-07 · **Duration:** 6 min 19 s (22:41:54 → 22:48:13 UTC) · **Impact:** ai-service fully
unavailable: 633 of 1,082 probe requests failed (621 × 503, 3 × 502, 9 timeouts). Chaos experiment (step 6),
real Spot eviction: `az vm simulate-eviction` on `vm-k3s-agent`.

## Summary

The agent node is a Spot VM so that its eviction can be survived: ai-service runs two replicas "spread over
both nodes". It was not survived. Both replicas were on the agent, so the eviction removed every endpoint
and Kubernetes waited its default five minutes before moving them.

## Timeline (UTC)

| Time | Event |
|---|---|
| 22:13–22:40 | A rollout puts both new ai-service replicas on `k3s-agent` (nobody notices: nothing alerts on placement) |
| **22:41:51** | Spot eviction of `vm-k3s-agent` (Azure accepts at 22:41:53) |
| 22:41:54 | First failed request (Traefik: 502, then 503 "no available server") |
| ~22:42:35 | Node `k3s-agent` NotReady (≈40 s node-monitor grace period) |
| 22:42:25 | `AIServiceDown` pending |
| **22:44:24** | **`AIServiceDown` firing → email (detected 2 min 33 s after the eviction)** |
| ~22:47:51 | `TaintManagerEviction`: pods marked for deletion, 300 s after the node became unreachable |
| **22:48:13** | Two new replicas Ready on `k3s-server`: service back |
| 22:48:51 | `AIServiceDown` resolved |
| 22:52:22 → 22:52:57 | Agent VM started again, node Ready in 35 s |

## Root cause

1. `topologySpreadConstraints` used `whenUnsatisfiable: ScheduleAnyway`: a preference, not a rule. During
   the rollout the scheduler put both replicas on the less loaded node, the agent.
2. Pods tolerate `node.kubernetes.io/unreachable` for 300 s by default, so nothing moved for 5 minutes after
   the node was gone.

## What went well / badly

- ✅ The alert fired in 2 min 33 s and pointed at the runbook. Traefik is pinned to the server (troubleshooting
  #29), so the ingress itself survived. MLflow and Prometheus (server) were not affected.
- ❌ The design assumption ("one replica per node") was never enforced or checked.
- ❌ First fix wasn't enough: with `DoNotSchedule` the next rolling update still put both new pods on the
  agent, because the old pods (about to be deleted) counted in the skew when the new ones were placed.

## Action items

| # | Action | Status |
|---|---|---|
| 1 | Spread enforced: `DoNotSchedule`, `nodeTaintsPolicy: Honor` (an unreachable node doesn't count, so both replicas may run on the server while the agent is gone) | ✅ done (`charts/ai-service`) |
| 2 | Spread per revision: `matchLabelKeys: [pod-template-hash]` | ✅ done |
| 3 | Reschedule after 30 s (`tolerationSeconds: 30` for unreachable / not-ready) | ✅ done |
| 4 | Traefik retries on another pod on connection errors, 1 s dial timeout | ✅ done |
| 5 | Rebalance after the agent returns (both replicas stay on the server until the next rollout) | open: a descheduler, or accept it |

## Re-tests (same eviction, same probe)

| Run | Config | Failed requests | Longest gap |
|---|---|---|---|
| A (22:41) | before | **633 / 1,082** | 6 min 19 s |
| B (22:54) | + action items 1–3 | 10 / 609 (2 × 502, 8 timeouts) | first 45 s only (until the node was NotReady) |
| C (23:03) | + action item 4 | **0 / 353** | none; p95 1.35 s for ~45 s (1 s dial timeout before the retry) |

## Numbers

- Time to detect: **2 min 33 s** (`AIServiceDown`, `for: 2m`)
- Time to recover: **6 min 19 s** before → **0 failed requests** after the fixes
- Replacement pod Ready on the other node: 90–104 s after the eviction (after: 30 s toleration + start + model load)
- Error budget (availability, 99.5% over 30 days = 216 min): the outage cost **~6.3 min ≈ 3%** of the month's budget
