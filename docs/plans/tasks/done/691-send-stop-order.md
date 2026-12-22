---
base_branch: main
merge_into: main
size: S
weight: 3
estimate_lines: 70
estimate_time: 45m
estimate_rationale: "S by files touched (one orchestrator block, two tests); weight 3 by two race-order tests in one owning file."
---

## Goal

An immediate (idle-conversation) Send is admitted on the same per-session serialization chain as Stop, so concurrent Send and Stop can never interleave admission with stop cleanup.

## Locked decisions and scope

- `SessionSendAdmissionCoordinator` owns the immediate admission as well as the queued one; both run on `SessionStopCoordinator.serializeSessionOperation`, and the duplicate-Send decision lives in one private method. No new mechanism, flag, queue, or table.
- The chain covers the duplicate lookup, the durable `running`/`queued` enqueue, the queued acknowledgement, the busy projection, and the synchronous start of the turn. It is released before provider execution, exactly like the queued Send path.
- The orchestrator keeps one `admitImmediate` call and awaits the started turn; the chain is never held across provider execution.
- Out of scope: client behavior, protocol changes, new Stop semantics.

## Gates

### G0 - Task file (first gate)

- [x] Write this task file with goal, locked decisions, gates, and acceptance, and commit it.

### G1 - Red test first

- [x] Extend the owning Send/Stop chain test file with one test per order: Stop queued before Send, and Send queued before Stop, both while the shared chain is held.
- [x] Confirm both tests fail on the unfixed immediate path for the structural reason (the Send does not wait for the chain).

### G2 - Fix

- [x] Wrap the immediate admission block in `serializeSessionOperation` and return the started turn future from the chain callback so the chain releases after registration.
- [x] Keep the existing duplicate, queued-acknowledgement, and busy handling behavior unchanged.

### G3 - Verification

- [x] `fvm dart analyze` for `agent/`.
- [x] Focused tests: the owning test file only, through `sanad-dev test`.

### G4 - Close

- [x] Merge the latest local main and rerun the focused tests.
- [x] Tick the gates, move this file to `docs/plans/tasks/done/`, and update `docs/llms.txt` and the owning runtime document.
- [x] `LC_ALL=en_US.UTF-8 ruby scripts/ci/check_done_gates.rb main`.

## Acceptance Criteria

- [x] A test sends and stops at the same moment in both orders; each order gives one clear outcome, and no message is lost or duplicated.
- [x] While the shared chain is held, an immediate Send performs no admission and no provider call in either order.
- [x] Stop-first: the Stop has no owner to stop, and the later Send answers exactly once.
- [x] Send-first: the Send is admitted once, Stop cancels it once, one durable row remains, and no second answer is produced.

## Definition of Done

- [x] Analyzer clean and focused tests pass with recorded durations.
- [x] No production mechanism added beyond the existing chain owner; net production lines reported.
- [x] Owning runtime contract updated in the same change; `docs/llms.txt` updated when this file moves.
- [x] Final gate: task moved to `docs/plans/tasks/done/` and `check_done_gates.rb main` passes.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | 6982859f-48cb-4025-9821-1326b7d332bf/subq-savant-1.4-free (terminal) | 36.2 | 5.1 | seat wait, rework round | 2 attempts; route terminal-only; seat wait 3.7m; rework round 1.4m |
| reviewer r1 [review-201-send-stop-order-r2] | 6982859f-48cb-4025-9821-1326b7d332bf/deepseek-v4.1-flash (terminal) | 8.7 | 0.0 | - | route terminal-only |

Estimate vs actual: time 45m vs 50.6m wall; lines 70 vs 485; weight 3 vs -; review rounds 1
