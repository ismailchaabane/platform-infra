# Postmortem: MLflow down: serving held, but pods that restarted could never come back

**Date:** 2026-12-07/08 · **Duration:** 27 min 21 s of MLflow outage (23:44:16 → 00:11:37 UTC), plus a
7-minute re-test · **Impact:** none for users (3,198 / 3,198 probe requests OK); half of the serving capacity
lost for the whole outage; one training run lost 26 minutes. Chaos experiment (step 6).

## Summary

The design said: "MLflow down → running pods keep serving the model in memory; a pod that starts while MLflow
is down stays not ready". The first half held. The second didn't: a new pod crash-looped, and because it
crash-looped it exported no metrics, so the alert written for exactly this case could not fire.

## Timeline (UTC)

| Time | Event |
|---|---|
| **23:44:16** | MLflow scaled to 0 (ArgoCD `skip-reconcile` on the app so self-heal doesn't undo it) |
| 23:45:06 | One ai-service pod deleted (as a node failure or an HPA scale-up would) |
| 23:45:07 | A training Job starts (as the weekly CronJob would) |
| 23:45:31 | `TargetDown` (ai-service) pending: Prometheus can't scrape the new pod |
| 23:47–00:01 | The new pod restarts every ~2 min (6 restarts): startup probe never answered |
| **23:54:56** | **`MLflowDown` firing (10 min 40 s)** |
| 00:00:07 | Fix A deployed during the outage: the new pod stays up, `/ready` 503, `model_version 0`, 0 restarts |
| **00:11:05** | **`AIModelNotLoaded` firing** for the fixed pod (possible only after fix A) |
| 00:11:24 | Training pod fails after **26 min 17 s** (5 min of training, then MLflow client retries) |
| **00:11:37** | MLflow restored (annotation removed, ArgoCD syncs): Ready in 40 s, all ai-service pods Ready at +154 s |
| 00:17:21 | The Job's automatic retry (started 00:11:34) registers v5; gate passed, promoted |

## Root cause

1. `ModelHolder.start()` did the first registry call **inside the app's startup**. MLflow's client retries 7
   times with backoff (~15 min), so uvicorn never opened the port; the startup probe (2 min) killed the pod.
2. The same retries made every registry check hang ~15 minutes, so in 27 minutes the serving pod recorded
   **1** failed poll: `AIModelRegistryUnreachable` (> 50% failed polls) could never fire.
3. Training had the same retries with a 300 s timeout: it trained for 5 minutes, then hung.

## What went well / badly

- ✅ Serving was unaffected: the model in memory, no MLflow call on the request path.
- ✅ `MLflowDown` fired, and recovery was automatic (ArgoCD restored the replica count).
- ❌ Two alerts written for this scenario (`AIModelNotLoaded`, `AIModelRegistryUnreachable`) could not fire.
- ❌ Capacity: the deployment ran on one pod for the whole outage; any further failure = outage.

## Action items

| # | Action | Status |
|---|---|---|
| 1 | First model load in the poller thread: the pod starts, is not ready, exports `model_version 0` (ai-service `80bbdcb`, test `test_start_returns_while_the_registry_hangs`) | ✅ done, verified live during the outage |
| 2 | ai-service MLflow client: 30 s timeout, 1 retry, so a check fails in ~1 min and the registry alert can fire | ✅ done |
| 3 | Training: init container waits ≤ 2 min for MLflow, else fails; 3 retries instead of 7 | ✅ done, re-tested |
| 4 | Keep pods restartable without MLflow: bake the champion into a fallback (e.g. a copy in Blob the pod can read) | open |

## Numbers

| | Before | After |
|---|---|---|
| New pod while MLflow down | crash loop, 6 restarts, no metrics | up, not ready, 0 restarts |
| Time to `AIModelNotLoaded` | never | 10 min (its `for`) |
| Training Job during the outage | fails after 26 min 17 s per attempt | fails after ~3 min per attempt (398 s for both attempts) |
| Users | 0 failed requests | 0 failed requests |

Time to detect: 10 min 40 s (`MLflowDown`). Time to recover after MLflow was back: 40 s (MLflow), 154 s (all ai-service pods).
