---
title: "855: Delete a waiting steer without a live run"
status: "completed"
current_gate: "G3"
remaining_estimate: "0%"
priority: "normal"
parent_plan: "../252-background-tools.md"
base_branch: "plan/252-background-tools"
merge_into: "plan/252-background-tools"
size: S
weight: 3
estimate_time: "90m"
estimate_lines: 70
estimate_rationale: "S by one Stop branch, one delete owner fallback, and one queue park; weight 3 because both waiting-message kinds, both actions, and the unchanged UI Stop must agree."
reestimate_time: "45m"
reestimate_weight: 2
reestimate_reason: "Owner decision 547 kept only the pending-steer Delete repair; queued-message preservation, its tests and its docs were removed from this branch."
---

# 855 - Delete a waiting steer without a live run

## Goal

A pending steer (text and files) that is waiting when an outside Stop ends the
turn (CLI stop, Retry, Edit) stays pending, is never sent by itself, and keeps
its actions: Send now runs exactly one turn carrying its files, and Delete
removes it once and returns its content once. The app's Stop button keeps
today's draft-recovery behavior.

## Locked decisions and scope

- Owner decision (card 531): the waiting message stays where it is; the user
  sends it with Send now or deletes it. Returning it to the composer was
  rejected.
- Owner decision (card 547): this branch keeps only the Delete repair for a
  pending steer when no run is active. Everything about queued messages was
  removed; that work needs its own design.
- The waiting row's own run/generation authorize the cancel only when no run is
  active. An older row deleted while a newer run is active is still rejected as
  `stale_owner` (characterized); repairing it changes outcomes pinned by other
  tests, so it belongs to the queued-message redesign.
- The UI Stop (owner token) and daemon shutdown are unchanged: they still
  recover drafts.
- No schema change and no new protocol field.
- History is not rewritten: `a7d73a802` stays reachable for the queued-message
  work.

## Gates

### G0 - Characterization
- [x] Round 1 recorded the outside-stop behavior for both waiting kinds.
- [x] Round 2 re-characterized the older-row Delete while a newer run is
  active: `stale_owner`, row stays pending, no recovery emitted.

### G1 - Implementation
- [x] `SessionPendingSteerCommandCoordinator` cancels a pending steer with the
  row's own owner identity instead of requiring the active run.
- [x] `session_queue_coordinator.dart`, `session_send_admission_coordinator.dart`
  and `session_stop_coordinator.dart` are back at main's version.

### G2 - Verification
- [x] `pending_steer_send_now_test.dart` outside-stop group: 8 tests pass
  (text and both shapes for Send now and Delete, Retry and Edit stops, Delete
  racing Send now, older-row Delete during a newer run).
- [x] Affected suites and `test/guards` pass in `agent/`;
  `fvm dart analyze` reports no issues.

### G3 - Documentation and delivery
- [x] `docs/technical/agent_runtime.md` keeps only the no-live-run Delete note;
  `agent/AGENTS.md` is back at main's version.
- [x] Task file updated and `docs/llms.txt` entry narrowed.
- [x] New commit on the branch; `a7d73a802` untouched; no push.

## Acceptance Criteria
- [x] After a CLI stop, Retry or Edit, a pending steer with text and files is
  still pending and nothing runs by itself.
- [x] Send now after that stop runs exactly one turn that carries its files.
- [x] Delete after that stop removes it once and returns its content once; a
  second Delete returns `already_cancelled` and no second recovery.
- [x] Delete racing Send now has exactly one winner.
- [x] Delete of an older row while a newer run is active is characterized
  (`stale_owner`, row stays pending, newer run untouched) and not repaired.
- [x] The UI Stop still captures its drafts into the composer.

## Definition of Done
- [x] Analyzers and focused/affected tests above.
- [x] Owning documentation updated where behavior changed.
- [x] Commit in the worktree; no push, no PR.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|

Estimate vs actual: time -; lines -; weight -; review rounds -
