# Postmortems

From the step 6 chaos experiments ([summary](../chaos.md)). Each has a timeline, the root cause, what went
well and badly, action items (with which ones were fixed and re-tested) and measured numbers.

| # | Title | Users affected | Key number |
|---|---|---|---|
| 1 | [A Spot eviction took ai-service down for 6 minutes](01-spot-eviction.md) | yes, 6 min 19 s | 633 failed requests → 0 after the fixes |
| 2 | [MLflow down: serving held, but restarted pods could never come back](02-mlflow-down.md) | no | 2 alerts that could not fire, now can |
| 3 | [A useless model in production, and the alert that would have needed hours](03-bad-model.md) | wrong answers, 15.5 min | detected in 12 min 10 s by the canary |
| 4 | [A broken release that passed every test](04-bad-release.md) | no | rollback in 10 s |
