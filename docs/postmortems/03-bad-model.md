# Postmortem: a useless model in production, and the alert that would have needed hours

**Date:** 2026-12-07 · **Duration:** bad model served for ~15.5 min (23:27:29 → 23:43:02 UTC) ·
**Impact:** 0 failed requests, but wrong answers: on model-scored URLs the phishing verdicts fell from 93% to
12%; every phishing URL of the canary was answered "legitimate". Chaos experiment (step 6).

## Summary

A model trained on **shuffled labels** (it learns nothing) was trained twice through the normal pipeline. The
promotion gate refused it both times. Then the gate was bypassed by hand, the way a person in a hurry
would ("just set the alias"): pods picked it up within 2.5 minutes, as designed. The existing drift alert would
have needed hours to notice. A canary with known answers, added before the experiment, caught it in 12 minutes.

## Timeline (UTC)

| Time | Event |
|---|---|
| 23:12:54 | Training Job with `--chaos-shuffle-labels` (rules + n-grams/features candidates) |
| 23:19:23 | Shuffled model: validation recall 0.011, so the run's "best" was the rules baseline → **v3, gate failed** (not 0.05 above the baseline, < 0.5, worse than champion) |
| 23:25:37 | Shuffled model alone → **v4, gate failed** (test recall 0.010 < 0.5; worse than champion 0.613) |
| **23:25:54** | **Gate bypassed: `champion` alias set to v4 by hand** |
| 23:27:29 | First request answered by v4 (probe, +95 s); all pods on v4 by 23:28:29 (5-min poll) |
| 23:33:00 | `AIModelCanaryWrong` pending: 32% of the canary's known answers wrong (normal 0%) |
| **23:38:04** | **`AIModelCanaryWrong` firing (critical) → email: 12 min 10 s after the bad promotion** |
| 23:38:16 | Rollback: alias back to v2 (runbook) |
| 23:43:02 | All pods on v2 (286 s: the 5-minute poll) |

## Root cause

The gate protects the pipeline, but the alias can be moved by anyone with admin rights on the MLflow model,
and nothing in production measured whether answers were right: production has no labels. The only model
alert for this (`AIModelVerdictDrift`) compares the phishing share of 6 hours with 7 days: after 15 minutes
of a useless model the ratio was 0.61 (it fires below 0.5) and still falling. Hours, not minutes.

## What went well / badly

- ✅ The gate blocked the bad model twice, with readable reasons on the version (`gate=failed`, `gate_reasons`).
- ✅ Hot reload worked both ways without a restart (also seen live on 2026-12-06: v2 promoted by the weekly
  CronJob at 03:08:00, pods switched at 03:10 and 03:11).
- ✅ 0 failed requests: a bad model doesn't look like an outage, which is the point of this experiment.
- ❌ Without the canary, no alert in the first hours. ❌ Rollback is bound to the 5-minute poll.

## Action items

| # | Action | Status |
|---|---|---|
| 1 | Canary with known answers: k6 sends `X-Expected-Verdict`; ai-service counts `ai_service_canary_predictions_total{expected,verdict,reason}`; `AIModelCanaryWrong` (> 20% wrong over 15 min, model-scored only) + runbook + promtool test | ✅ done **before** the forced promotion; fired in 12 min |
| 2 | Only the trainer can move the alias in normal operation (the admin did here): require the `gate=passed` tag in the serving pods, refuse to load a version without it | open |
| 3 | Faster rollback: a "reload now" endpoint or a shorter poll after an alias change | open (runbook: delete the pods one at a time to reload at once) |

## Numbers

| | |
|---|---|
| Gate | blocked 2 / 2 bad models (test recall 0.010 vs. bar 0.50) |
| Promotion → served | 95 s (first request), 2.5 min (all pods) |
| Time to detect | **12 min 10 s** (canary) vs. > hours (verdict drift: ratio 0.61 after 15 min, needs < 0.5) |
| Rollback | 286 s (alias → all pods) |
| Bad answers served | ~15.5 min of traffic |
