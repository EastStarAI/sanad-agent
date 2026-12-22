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

- Reuse the existing owner `SessionStopCoordinator.serializeSessionOperation`; no new mechanism, flag, queue, or table.
- The chain covers the immediate duplicate lookup, the durable `running`/`queued` enqueue, the accepted acknowledgement, the busy projection, and the synchronous registration of the active run. It is released before provider execution, exactly like the queued Send path.
- The turn still starts from the admission block; the chain is never held across provider execution.
- Out of scope: client behavior, protocol changes, new Stop semantics.

## Gates

### G0 - Task file (first gate)

- [x] Write this task file with goal, locked decisions, gates, and acceptance, and commit it.

### G1 - Red test first

- [ ] Extend the owning Send/Stop chain test file with one test per order: Stop queued before Send, and Send queued before Stop, both while the shared chain is held.
- [ ] Confirm both tests fail on the unfixed immediate path for the structural reason (the Send does not wait for the chain).

### G2 - Fix

- [ ] Wrap the immediate admission block in `serializeSessionOperation` and return the started turn future from the chain callback so the chain releases after registration.
- [ ] Keep the existing duplicate, queued-acknowledgement, and busy handling behavior unchanged.

### G3 - Verification

- [ ] `fvm dart analyze` for `agent/`.
- [ ] Focused tests: the owning test file only, through `sanad-dev test`.

### G4 - Close

- [ ] Merge the latest local main and rerun the focused tests.
- [ ] Tick the gates, move this file to `docs/plans/tasks/done/`, and update `docs/llms.txt` and the owning runtime document.
- [ ] `LC_ALL=en_US.UTF-8 ruby scripts/ci/check_done_gates.rb main`.

## Acceptance Criteria

- [ ] A test sends and stops at the same moment in both orders; each order gives one clear outcome, and no message is lost or duplicated.
- [ ] While the shared chain is held, an immediate Send performs no admission and no provider call in either order.
- [ ] Stop-first: the Stop has no owner to stop, and the later Send answers exactly once.
- [ ] Send-first: the Send is admitted once, Stop cancels it once, one durable row remains, and no second answer is produced.

## Definition of Done

- [ ] Analyzer clean and focused tests pass with recorded durations.
- [ ] No production mechanism added beyond the existing chain owner; net production lines reported.
- [ ] Owning runtime contract updated in the same change; `docs/llms.txt` updated when this file moves.
- [ ] Final gate: task moved to `docs/plans/tasks/done/` and `check_done_gates.rb main` passes.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---|---|---|---|

Estimate vs actual: time -; lines -; weight -; review rounds -
