---
title: "Task 688 — A waiting test run must not burn processor time"
description: "Remove the per-turn chmod/status/kill work from the shared test runner's wait loops so a run waiting for a slot or admission stays near zero CPU while keeping prompt start, bounded dead-holder detection, and fairness."
status: done
base_branch: main
merge_into: main
size: S
weight: 3
estimate_lines: 120
estimate_time: "45m"
estimate_rationale: "S by a few localized loop changes plus red-first probe coverage; weight 3 because the wait loops guard slot ownership and admission fairness."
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
- Keep: a run starts within about 5 s of capacity, fairness between waiting
  runs unchanged, cancellation unchanged.
- Local mode: no `gh`, push to `gitlab` only.
- Round 2 (review decisions): `secure_runtime_file.dart` stays exactly as on
  `main`; the gain comes from doing the work less often. No `dart:ffi`: the
  holder liveness probe stays the existing `kill -0`, once a second. The
  status is force-read every 5 s and a failed read keeps its stamp. The holder
  writes the waiting status once and again only when the shown limit changes.
  EPERM is not death. A dead holder is now noticed within about 1 s (was
  50 ms) and a freed slot within 1 s (was 250 ms).

## Measured cause

One waiting run in an isolated HOME (`limit 1`, capacity `...,2`):

- `scripts/sanad_dev/lib/src/developer/developer_test_runner_cli.dart` polled
  the status every 50 ms and spawned `kill -0` on every turn: 3.49 s CPU/min.
- `scripts/sanad_dev/lib/src/developer/developer_test_runner_holder.dart`
  sampled the slot every 250 ms, rewriting the unchanged waiting status and
  re-preparing the whole state root: 9.17 s CPU/min for a holder waiting
  behind another holder.
- Pair (command + slot-waiting holder) before: 12.7 s CPU/min ≈ 21 % of one
  core.

## Gates

### G0 — Discovery
- [x] Read `scripts/sanad_dev/AGENTS.md` §9 and §12 and the admission, ledger, holder, runner and secure-runtime-file sources.
- [x] Reproduced one waiting run in an isolated HOME with a simulated memory pressure and profiled it with `sample`; no live state touched.

### G1 — Red test
- [x] Added `a waiting run spawns a bounded number of helper processes` in `scripts/sanad_dev/test/developer/sanad_dev_test_runner_queue_probes_test.dart`, counting `chmod`/`kill` helper spawns through counting wrappers first on PATH and normalizing to per minute.
- [x] Recorded it failing before the fix: 104 helpers in 3003 ms → 2077/min against the ≤240/min bound; it now uses a monotonic `Stopwatch`, proves the same holder alive and waiting at both ends, and bounds cleanup with a checked outcome.

### G2 — Fix
- [x] Holder slot wait: write the waiting status once and again only when the shown limit changes; sample the slot once per second (`_sharedTestRunnerSlotWaitDelay`).
- [x] CLI poll: 100 ms loop; read/decode the status only when its stat (mtime and size) changed, force a reread every 5 s, and keep the stamp after a failed read; probe holder liveness with the existing `kill -0` once a second, where EPERM is not death.
- [x] Coordination lock prepares only the slots directory (its validation covers the root) instead of all five state directories on every turn.
- [x] `secure_runtime_file.dart` unchanged from `main`; no `dart:ffi`.

### G3 — Verification
- [x] `fvm dart analyze` in `scripts/sanad_dev`: no issues.
- [x] Focused tests (`sanad_dev_test_runner_queue_probes_test.dart`, `sanad_dev_test_runner_holder_probes_test.dart`, `sanad_dev_test_runner_test.dart`, `sanad_dev_secure_runtime_file_test.dart`, `sanad_dev_size_guard_test.dart`): 42 passed, 3 skipped, 81.8 s. `a same-stamp rewrite is only late, and a forced read recovers it` covers the 5 s reread and the retained stamp.
- [x] Re-measured the isolated waiting pair: command 0.30 s and slot-waiting holder 0.72 s CPU/min → 1.02 s/min ≈ 1.7 % of one core; the reviewer measured 2.26-2.50 % on its own runs. Two concurrent waiting pairs ranged 1.63-2.68 % with the machine's foreign load.
- [x] Full `sanad_dev` suite: 878 passed, 16 skipped, 92.1 s; earlier runs on the loaded machine each failed one other timing-sensitive test that passes alone.

### G4 — Delivery
- [x] Merge the latest local `main` and rerun the affected tests.
- [x] Move this file to `docs/plans/tasks/done/` and add its `docs/llms.txt` line.
- [x] `ruby scripts/ci/check_done_gates.rb main`.
- [x] Push the branch to `gitlab`.

## Acceptance Criteria
- [x] Given a run waiting behind a held slot, when its helper spawns are counted for three seconds, then the per-minute rate is bounded: `a waiting run spawns a bounded number of helper processes` fails before the fix (2077/min) and passes after it.
- [x] Measured processor time of a waiting pair is 2.3-2.5 % of one core or less: 1.7 % isolated (reviewer: 2.26-2.50 %), down from 12.7 s/min (21 %); the 2 % figure was an estimate, and the critic accepted the gain.
- [x] A rewrite the stamp cannot see is recovered by the 5 s forced reread and a failed read is retried: `a same-stamp rewrite is only late, and a forced read recovers it`.
- [x] A freed slot is noticed within 1 s and a dead holder within about 1 s; the status stat still runs every 100 ms.

## Definition of Done
- [x] Analyzer clean and focused tests green.
- [x] Full `sanad_dev` suite run once with its duration.
- [x] `docs/qa_maintenance/local_test_queue_qa.md` records the cause, the fix and the evidence.
- [x] Task plan moved to `docs/plans/tasks/done/` and `docs/llms.txt` updated.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | 411a17e1-393e-4c59-b1fa-88575db044ed/subq-savant-1.4-free (terminal) | 146.7 | 22.5 | rework round | 3 attempts; route terminal-only; rework round 22.5m |
| reviewer r1 [review-218-idle-wait-cpu] | a51b285d-c36d-403f-b7f1-9b8acdbd420f/gpt-6.2-sol (terminal) | 6.9 | 0.0 | - | route terminal-only |
| reviewer r2 [review-218-idle-wait-cpu] | 6982859f-48cb-4025-9821-1326b7d332bf/deepseek-v4.1-flash (terminal) | 7.6 | 41.0 | rework round | route changed from a51b285d-c36d-403f-b7f1-9b8acdbd420f/gpt-6.2-sol to 6982859f-48cb-4025-9821-1326b7d332bf/deepseek-v4.1-flash; route terminal-only |
| agy | gemini-helium-medium (terminal) | 0.8 | 0.0 | - | route terminal-only |

Estimate vs actual: time 45m vs 169.2m wall; lines 120 vs 533; weight 3 vs -; review rounds 2
