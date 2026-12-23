---
base_branch: main
merge_into: main
size: S
weight: 2
estimate_lines: 120
estimate_time: "40m"
estimate_rationale: "S by touching one runner helper, one queue env helper, one doc sentence, and one-line fixes in any failing agent tests; weight 2 by focused regression tests."
---

## Goal

Ensure local `sanad-dev test` and `sanad-dev test-queue` runs never inherit the owner's prepared Sanad Home: when `SANAD_HOME` is unset, point it to a unique unprepared path under `TMPDIR`, remove anything left there afterwards, preserve an explicit caller `SANAD_HOME`, and repair any agent tests that fail under that boundary.

## Locked Decisions and Scope

- Keep `SANAD_STATE_HOME` uninjected when unset so `hasExplicitSanadStateIsolation()` in `agent/lib/core/constants.dart` stays false and both `home_unprepared` and unisolated-state guards fail as on GitHub CI.
- A caller that explicitly sets a non-empty `SANAD_HOME` keeps it untouched and the runner does not delete it.
- Do not change CI workflows (`.github/workflows/ci.yml`, `macos-full-suite.yml`): they already have no prepared Home.
- Client Home readers already honor `SANAD_HOME`, and Client tests mock `SharedPreferences` in memory; no extra Client preference variable is required.
- Do not run full agent shards locally; run only targeted suites and package guards/analyzers.

## Gates

### G0 — Plan and red reproduction
- [x] Confirm plan number 744 is free across `main` and all worktrees and write this task file.
- [x] Prove red first: an unisolated settings-reading test fails with `home_unprepared` under the runner (`SanadSettingsStore().readAgentSettingsDocument()`, exit=1, 1477ms).

### G1 — Runner and test-queue unprepared Home
- [x] Add one shared unprepared-Home helper in `scripts/sanad_dev/lib/src/developer/developer_test_runner_state.dart`.
- [x] Wire it into `developer_test_runner_holder.dart` (`sanad-dev test`) with best-effort cleanup after the workload tree exits, and into `developer_test_queue_disk.dart` (`testQueueJobTempEnvironment`), which is already removed by `removeTestQueueJobTempDir`.
- [x] Add focused `scripts/sanad_dev` tests proving unprepared `SANAD_HOME`, caller override preservation, and cleanup.

### G2 — Audit and repair unisolated agent suites
- [x] Check Client Home/preference isolation and CI lanes (Client readers honor `SANAD_HOME`, tests mock `SharedPreferences` in memory, CI workflows have no prepared Home; no CI edits).
- [x] Search `agent/test/` for readers of settings, tool groups, secrets, and auth stores without `useIsolatedSanadTestHome`, run 58 targeted suites under `TMPDIR` with `./scripts/sanad-dev test` (all 668 tests passed, 3 skipped; no agent test repairs needed after PR 669's `f1c0fffdf`).

### G3 — Docs, verification, and landing checks
- [x] Add one sentence in `docs/qa_maintenance/local_test_queue_qa.md`.
- [x] Run analyzers, focused tests with durations, `scripts/sanad_dev` tests, and `check_plan_numbers.rb` + `check_done_gates.rb main`.
- [x] Merge local `main` before delivery, move this task file to `docs/plans/tasks/done/744-test-runner-unprepared-home.md`, and update `docs/llms.txt`.

## Acceptance Criteria

- [x] Given `SANAD_HOME` is unset, when `sanad-dev test` or `testQueueJobTempEnvironment` runs a test process, then `SANAD_HOME` points to a unique non-existent path under `TMPDIR`, `SANAD_STATE_HOME` is not injected, and anything written there is removed after the run finishes.
- [x] Given the caller sets `SANAD_HOME`, when `sanad-dev test` or `testQueueJobTempEnvironment` runs, then the caller's `SANAD_HOME` is preserved and not deleted.
- [x] Given an agent test reads settings without `useIsolatedSanadTestHome`, when it runs under `sanad-dev test`, then it fails locally with `home_unprepared`.
- [x] All targeted unisolated agent tests pass, and `sanad_dev` tests, analyzer, and plan/gate checks pass.

## Definition of Done

- [x] Changes committed locally without attribution lines or push.
- [x] Task plan moved to `docs/plans/tasks/done/744-test-runner-unprepared-home.md` and `docs/llms.txt` updated.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | gemini-helium-high (terminal) | 8.5 | 0.0 | - | route terminal-only |
| reviewer r1 [review-337-test-home] | 72a58d55-61e8-427d-b780-bb1a6d9fbf11/gpt-6.2-sol (terminal) | 7.4 | 0.0 | - | route terminal-only |
| reviewer r1 [review-337-test-home-r2] | 72a58d55-61e8-427d-b780-bb1a6d9fbf11/gpt-6.2-sol (terminal) | 10.8 | 0.9 | provider limit or slowness, unclassified | cause retrying; cause retrying; route terminal-only; provider limit or slowness 0.5m; unclassified 0.4m |

Estimate vs actual: time 40m vs 28m wall; lines 120 vs 271; weight 2 vs -; review rounds 2
