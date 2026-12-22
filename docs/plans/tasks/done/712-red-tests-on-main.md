---
base_branch: main
merge_into: main
size: S
weight: 2
estimate_lines: 40
estimate_time: "1h"
estimate_rationale: "S by three known red tests; weight 2 because one cause is environment-dependent (umask)."
---

# 712 — Red tests on main after card 237

## Goal

The red tests left on `main` after card 237 are green again without weakening
what they protect: the stale 503 retry test states card 237's ownerless
contract, the selected-Home tests create an owner-only token instead of
depending on the runner umask, and the usage-window host fake implements the
ownership getters the coordinator now reads.

## Gates

### G0 — Reproduction
- [x] `sanad-dev test -- test/engine/agent_runner_test.dart test/cli/session_command_test.dart` from `agent/`: 3 failures (503 call count, two selected-Home token-permission answers).
- [x] Read `docs/plans/tasks/done/694-retry-ladder.md`: temporary failures moved to `TransientRetryLadder` (five retries), and decision 5 keeps the short path for a runner without a durable owner.

### G1 — Fixes
- [x] 503 upstream reset: the runner in the test has no durable owner, so it parks after one attempt with no ladder budget published (694 decision 5); the old "three total attempts" expectation was pre-237.
- [x] Selected Home endpoint: the `.local_token` fixture is chmod 0600; under `umask 022` the product's owner-only check answered before the missing runtime record.
- [x] `usage_window_lifecycle_test.dart` `_Host` implements `authoritativeWorkItemId`/`authoritativeGeneration`, read by the coordinator's durable-owner check.

### G2 — Verification
- [x] Both named files green under `umask 022` and `umask 077`.
- [x] Recovery/runner-importing test files run: only `usage_window_lifecycle_test.dart` was stale, and it is green after the fix.

## Acceptance Criteria

- [x] The 503 test protects the ownerless short path (one attempt, no ladder wait) instead of the pre-237 count.
- [x] Both selected-Home tests pass under `umask 022` and `umask 077`.
- [x] Net change at most 40 lines (+4 net).

## Definition of Done

- [x] Focused tests and `fvm dart analyze` with durations.
- [x] Local commit only; no push; no runtime restart.
- [x] REPORT.md at the brief's path.

## Evidence

- `agent_runner_test.dart` + `session_command_test.dart` (umask 022): 218 passed, runner duration 19.8s.
- `usage_window_lifecycle_test.dart`: 16 passed, duration 5.3s (2m queue wait).
- 19 recovery/runner-importing files before the fix: 6 failures, all in `usage_window_lifecycle_test.dart`.
- `fvm dart analyze` in `agent/`: no issues, 9.4s.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | 411a17e1-393e-4c59-b1fa-88575db044ed/subq-savant-1.4-free (terminal) | 19.3 | 0.0 | - | route terminal-only |
| reviewer r1 [review-284-red-tests] | 72a58d55-61e8-427d-b780-bb1a6d9fbf11/gpt-6.2-sol (terminal) | 3.9 | 3.2 | seat wait | route terminal-only |

Estimate vs actual: time 60m vs 26.8m wall; lines 40 vs 115; weight 2 vs -; review rounds 1
