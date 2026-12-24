---
title: "807: Stop keeps the pending cards it reports"
status: "completed"
current_gate: "G3"
remaining_estimate: "0%"
priority: "normal"
parent_plan: "../252-background-tools.md"
base_branch: "plan/252-background-tools"
merge_into: "plan/252-background-tools"
size: S
weight: 3
estimate_time: "45m"
estimate_lines: 60
estimate_rationale: "S by one Agent transaction boundary plus one focused regression test; weight 3 because the reported kept ids and the surviving checkpoints must never disagree on any Stop path."
---

# 807 - Stop keeps the pending cards it reports

## Goal

A Stop publishes `session.stop_draft_recovery` with exactly the pending drafts
it did not consume, and the `stopped` payload names exactly the cards whose
durable checkpoints survived, so the Client keeps those cards and clears the
rest.

Found by the pending-steer/send-now suite after the merge of
`feat/741-restart-reconciliation` (fails from `c1f157bf4`, passes at
`53c74a222`).

## Root cause (file:line)

`agent/lib/interfaces/runtime/session_stop_coordinator.dart` awaited a separate
background-ownership lookup (`_backgroundKeptRequestIds`, removed here) between
capturing the Stop and committing its durable cleanup. That yield let the
concurrent promoted-batch owner run inside the Stop.

Evidence, all with the test
`stop recovers only genuinely pending and queued drafts while queued promoted
batch stays history` (`agent/test/interfaces/runtime/pending_steer_send_now_test.dart`):

- the pre-merge-741 coordinator file fails (`session.stop_draft_recovery`,
  expected length 1, actual 0);
- the fixed coordinator passes;
- re-inserting one `await Future<void>.value()` at the same point fails again,
  so the yield, not the lookup's query, is the trigger;
- a probe at the publication point shows the recovery outcome was captured
  (2 items) and `_emitResponse` was called, yet no such response reached the
  client stream.

## Locked decisions and scope

- Agent only; the test's expectations are never changed.
- The kept-id rule stays the checkpoint repository's: a checkpoint owned by an
  unfinished background task survives a Stop. The delete now returns the
  surviving request ids from the same transaction, so no caller can observe or
  report a different set than the one it committed.
- Every Stop caller gets the closed gap: `requestStop`, Stop from Send now
  (`interruptActiveTurn`), and Stop all (which delegates to `requestStop`).
- Task 741 stays satisfied: background-task cards survive a Stop and their
  request ids are in the `stopped` payload (`kept_request_ids`).
- No runtime, Test Home, or environment is started here; only live proof is
  listed for the live test.

## Gates

### G0 - Cause and task file
- [x] Reproduce with the named test and bisected commits.
- [x] Record the root cause as `file:line`, the scope and the estimate.

### G1 - Smallest fix
- [x] `SuspendedCheckpointRepository.deleteSuspendedCheckpointsForSession`
  deletes and returns the surviving kept request ids in one transaction.
- [x] `PersistedRuntimeStateRepository` forwards that result.
- [x] `SessionStopCoordinator` publishes the result directly in both Stop
  paths; the separate async lookup is deleted.
- [x] Regression test: `interruptActiveTurn` keeps a background card and
  returns its id without an await gap
  (`agent/test/interfaces/runtime/background_card_stop_restart_test.dart`).

### G2 - Plan-branch merge and kept-id exactness
- [x] Merge `plan/252-background-tools` (with 777's checkpoint work) into the
  task branch; resolve the checkpoint repository conflict.
- [x] Recheck the kept-id rule against 777's states: the recoverable statuses
  stay `awaiting_permission`, `decision_ready`, `executing_tool` (legacy
  `approved`/`denied` retire at startup), and the SQL matches the same
  unfinished-task ownership (`running`, `awaiting_user`) as the delete.

### G3 - Verification and delivery
- [x] Affected runtime suites and checkpoint repository tests pass.
- [x] `fvm dart analyze` in `agent/` reports no issues.
- [x] `agent/test/guards` passes.
- [x] Task file archived to `docs/plans/tasks/done/` and `docs/llms.txt`
  updated.

## Acceptance Criteria
- [x] The named test passes, unmodified, on the merged branch.
- [x] A Stop's reported kept ids are the checkpoints that survived its own
  delete (same transaction), for plain Stop, Send now and Stop all.
- [x] `background_card_stop_restart_test.dart` still proves a background
  card's checkpoint survives a Stop and its id is in the interruption result.

## Definition of Done
- [x] Analyzer and focused tests above.
- [x] Owning documentation updated where behavior changed.
- [x] Commit in the worktree; no push, no PR.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | gemini-helium-high (terminal) | 4.2 | 0.0 | - | route terminal-only |
| writer | 6982859f-48cb-4025-9821-1326b7d332bf/subq-savant-1.4 (terminal) | 7.2 | 0.0 | - | route terminal-only |
| reviewer r1 [review-807-stop-recovers-drafts] | 6982859f-48cb-4025-9821-1326b7d332bf/deepseek-v4.1-flash (terminal) | 10.8 | 0.0 | - | route terminal-only |

Estimate vs actual: time 45m vs 23.6m wall; lines 60 vs 236; weight 3 vs -; review rounds 1
