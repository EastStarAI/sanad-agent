---
title: "Task 688 — A waiting test run must not burn processor time"
description: "Remove the per-turn chmod/status/kill work from the shared test runner's wait loops so a run waiting for a slot or admission stays near zero CPU while keeping prompt start, dead-holder detection, and fairness."
status: done
base_branch: main
merge_into: main
size: S
weight: 3
estimate_lines: 120
estimate_time: "45m"
estimate_rationale: "S by a few localized loop changes plus one red-first probe test; weight 3 because the wait loops guard slot ownership and admission fairness."
---

# Task 688 — A waiting test run must not burn processor time

## Goal

A `sanad-dev test` run that only waits for a slot or for admission uses a
negligible share of a core instead of spinning through whole-file writes and
helper processes.

## Locked decisions and scope

- Measured on 2026-12-22: four waiting runs together used close to one full
  core while no test ran (each command ~45 s, three holders 70-96 s over
  11 min).
- Reproduce only in an isolated HOME with the runner's own capacity override
  (`SANAD_DEV_TEST_RUNNER_CAPACITY`); never touch the live runner state, runs,
  supervisor or queue.
- Keep: a run starts within about 5 s of capacity, cancellation and a dead
  holder are noticed as fast as today, fairness between waiting runs is
  unchanged.
- Local mode: no `gh`, push to `gitlab` only.

## Measured cause

One waiting run in an isolated HOME (`limit 1`, capacity `...,2`):

- `scripts/sanad_dev/lib/src/developer/developer_test_runner_cli.dart` polled
  the status every 50 ms and spawned `kill -0` on every turn: 3.49 s CPU/min.
- `scripts/sanad_dev/lib/src/developer/developer_test_runner_holder.dart`
  sampled the slot every 250 ms, rewriting the unchanged waiting status and
  re-running `prepareSharedTestRunnerRoot`: 9.17 s CPU/min for a holder
  waiting behind another holder.
- `scripts/sanad_dev/lib/src/infrastructure/secure_runtime_file.dart`
  (`_restrictRuntimePath`) spawned `chmod` for every path segment of every
  secure read/write, even when the mode was already correct; `sample` showed
  `__fork`/`__wait4` as the hot stacks.

Pair (command + slot-waiting holder) before: 12.7 s CPU/min ≈ 21 % of one core.

## Gates

### G0 — Discovery
- [x] Read `scripts/sanad_dev/AGENTS.md` §9 and §12 and the admission, ledger, holder, runner and secure-runtime-file sources.
- [x] Reproduced one waiting run in an isolated HOME with a simulated memory pressure and profiled it with `sample`; no live state touched.

### G1 — Red test
- [x] Added `a waiting run spawns a bounded number of helper processes` in `scripts/sanad_dev/test/developer/sanad_dev_test_runner_queue_probes_test.dart`, counting `chmod`/`kill` helper spawns through counting wrappers first on PATH and normalizing to per minute.
- [x] Recorded it failing before the fix: 104 helpers in 3003 ms → 2077/min against the ≤240/min bound.

### G2 — Fix
- [x] Holder slot wait: write the waiting status only on change and sample the slot once per second (`_sharedTestRunnerSlotWaitDelay`).
- [x] CLI poll: read/decode the status only when its stat (mtime and size) changed, and probe holder liveness with the `kill(0)` syscall resolved once through `dart:ffi` instead of spawning a process.
- [x] `_restrictRuntimePath`: skip `chmod` when the path already has 0700/0600.

### G3 — Verification
- [x] `fvm dart analyze` in `scripts/sanad_dev`: no issues.
- [x] Focused tests (`sanad_dev_secure_runtime_file_test.dart`, `sanad_dev_test_runner_queue_probes_test.dart`, `sanad_dev_test_runner_holder_probes_test.dart`, `sanad_dev_test_runner_test.dart`): 36 passed, 3 skipped, 73 s.
- [x] Re-measured the isolated waiting pair: command 0.24 s and slot-waiting holder 0.18 s CPU/min → 0.42 s/min ≈ 0.7 % of one core.
- [x] Full `sanad_dev` suite: 877 passed, 16 skipped, 95.3 s (`test`); one earlier run on the loaded machine failed the timing-sensitive `a failing, hung, or locked rebuild never changes the green verdict`, which passes alone and did not recur.

### G4 — Delivery
- [x] Merge the latest local `main` and rerun the affected tests.
- [x] Move this file to `docs/plans/tasks/done/` and add its `docs/llms.txt` line.
- [x] `ruby scripts/ci/check_done_gates.rb main`.
- [x] Push the branch to `gitlab`.

## Acceptance Criteria
- [x] Given a run waiting behind a held slot, when its helper spawns are counted for three seconds, then the per-minute rate is bounded: `a waiting run spawns a bounded number of helper processes` fails before the fix (2077/min) and passes after it.
- [x] Measured processor time of a waiting pair drops from 12.7 s/min (21 % of one core) to 0.42 s/min (0.7 %), below the 1 % target.
- [x] A freed slot is still noticed within one second, and the CLI still probes holder liveness every 50 ms.

## Definition of Done
- [x] Analyzer clean and focused tests green.
- [x] Full `sanad_dev` suite run once with its duration.
- [x] `docs/qa_maintenance/local_test_queue_qa.md` records the cause, the fix and the evidence.
- [x] Task plan moved to `docs/plans/tasks/done/` and `docs/llms.txt` updated.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|

Estimate vs actual: time -; lines -; weight -; review rounds -
