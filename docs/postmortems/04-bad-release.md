# Postmortem: a broken release that passed every test (and hurt nobody)

**Date:** 2026-12-07 · **Duration:** bad version in the cluster 21 min (22:13:39 → 22:35:04 UTC) ·
**Impact:** none: 2,573 / 2,573 probe requests OK. Chaos experiment (step 6).

## Summary

A one-character typo in the model alias (`champoin`) was pushed to ai-service `main`. All 48 tests passed, the
image was built, scanned and deployed by GitOps. The new pod never found its model, never became ready, and the
rolling update (`maxUnavailable: 0`) kept the old pods serving. Rollback = revert the tag-bump commit.

## Timeline (UTC)

| Time | Event |
|---|---|
| 22:10:02 | Commit `05b4591` (typo) pushed; CI green (48 tests, Trivy) |
| 22:13:39 | CI commits the new tag to platform-infra; ArgoCD syncs |
| 22:14:04 | New pod Running 0/1 (`/ready` 503); rollout stuck, old pods serve |
| 22:16:00 | `AIModelRegistryUnreachable` pending (**misleading**: MLflow was fine, the alias didn't exist) |
| **22:24:30** | **`AIModelNotLoaded` firing (10 min 26 s after the pod started)**; `KubeDeploymentRolloutStuck` pending |
| 22:24–22:34 | My rollback command failed (`git revert -q` is not an option): 10 min lost |
| **22:34:54** | Revert of the tag bump pushed |
| 22:34:58 | ArgoCD synced (+4 s, refresh requested by hand) |
| 22:35:04 | Bad pod gone (+10 s) |

## Root cause

No test pinned the default alias, and nothing checked the new version against the registry before rollout.

## What went well / badly

- ✅ Readiness + `maxUnavailable: 0` + a PDB turned a broken release into a stuck rollout, not an outage.
- ✅ Rollback by `git revert`: 10 s from push to the bad pod gone.
- ❌ The first alert to fire had the wrong name (registry "unreachable").
- ❌ Human error during the rollback (wrong command) cost 10 minutes; no user noticed only because of the design.

## Action items

| # | Action | Status |
|---|---|---|
| 1 | Test the default alias and the `ModelHolder` behaviour (`tests/test_model.py`, 7 tests) | ✅ done |
| 2 | A missing alias / model is counted as `ai_service_model_polls_total{result="not_found"}`, not as a registry error, so `AIModelRegistryUnreachable` stays quiet (matched against the live server's real answer: `INVALID_PARAMETER_VALUE ... alias not found`, not the `RESOURCE_DOES_NOT_EXIST` I first assumed) | ✅ done |
| 3 | Rollback command in the runbook, copy-pasteable | ✅ done ([runbook](../runbook.md#rollback-a-release)) |

## Numbers

Time to detect 10 min 26 s (`AIModelNotLoaded`) · rollback 10 s (push → bad pod gone) · user impact 0 / 2,573.
