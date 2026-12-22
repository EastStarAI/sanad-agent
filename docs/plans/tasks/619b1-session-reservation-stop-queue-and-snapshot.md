---
title: "619b1: Session reservation-only admission chain, Stop, queue capture and snapshot authority"
status: "planned"
current_gate: "G3"
remaining_estimate: "60%"
priority: "high"
parent_plan: docs/plans/619-context-compaction-first-class-operation.md
depends_on: "619a; #63 failed-turn behaviour; #212 promote-after-wait (both in main before this starts)"
base_branch: plan/619-compaction-first-class-operation
merge_into: plan/619-compaction-first-class-operation
size: L
weight: 5
estimate_time: "4h"
estimate_lines: 600
estimate_rationale: "L by files touched, weight 5 by an async bounded child plus the #63/#212 ownership intersection. Lines cover about 200 production lines (reservation, snapshot authority source, Stop capture and release, transaction seam) and about 400 test lines (latch races, snapshot transitions, queue FIFO, completion-first Stop through the real session path)."
---

# 619b1 — Session Reservation, Stop, Queue, Snapshot

## Goal

Make a manual compaction a real session operation without a second chain: it
reserves one exact owner under the existing admission/Stop chain, prepares
outside that chain, rechecks the owner and pinned input at claim, publishes
ordinary `running`/`stopping` through the execution snapshot, and is cancelled
by the same Stop decision that captures queued work.

## Locked decisions and scope

- **Reservation-only chain.** Under `serializeSessionOperation`, perform only
  checks and the reservation, and freeze the input or pin its exact revision;
  release before **any** awaited preparation. Prepare outside the chain, then
  recheck the exact owner/scope and the pinned input at claim. Stop and Send must
  get access while preparation is blocked.
- Use the existing admission result shape; return **one** admission result after
  claim/no-op is known and before summary I/O. An accepted id guarantees a
  terminal; a Stop before claim leaves no row and must not produce an accepted id
  the CLI will wait on.
- **Snapshot and transaction seam.** Persist the claim and the terminal snapshot
  recompute in the same transaction, publish after commit, and release the exact
  live reservation without projecting it as running again. On Stop keep
  `stopping` until capture and cancellation settle; terminalize before
  acknowledging cancellation, and never clear or drain a newer owner. If
  completion wins, keep the committed boundary; Stop still cancels its
  containing turn and the captured queue. Idle only when no later work exists.
- A Stop that loses the race to a committed terminal reports that terminal, never
  `no_op` (review of 619a: `compaction_coordinator.dart` returns null for a stale
  cancel, and `session_compact_admission.dart` maps null to `no_op`).
- Capture the queue and invalidate in the same Stop decision; cancel only
  captured work; preserve later Sends; release only the matching owner; drain
  FIFO once after settlement.
- Manual reservation exposes a stable owner identity and a shared post-commit
  release/cancel seam; it is not an `ActiveRun`. Stop keeps the captured-queue
  rule. Send now and passive steer handoff are downstream consumers of this
  seam (619b1s owns them), so this task must not drain or hand off on its own.
- Do not replace the reservation with a query of `started` rows, and do not let
  manual admission masquerade as a steerable or replaceable turn.
- **Owner baseline (corrected 2026-12-22).** #63, #212, #201 and #202 are all
  in `main` (`84308752`), and this branch is cut from it: a failed turn parks
  and resumes (#63);
  `agent/lib/evolution/db/runtime/provider_admission_wait.dart` parks and
  wakes the exact waiting owner and keeps its callback and Stop fence (#212);
  an immediate Send is admitted in
  `SessionSendAdmissionCoordinator.admitImmediate` on the same per-session
  chain as Stop (#201); and startup and the running queue share one
  `_canDrainQueue` guard and one bounded claim retry (#202). This task adds no
  second admission, wait, retry or stop path. Gate items those owners already
  satisfy are dropped: G1's merge (the base already contains it) and any new
  drain or wait transition (the existing one is reused, not rebuilt).
- **#63:** use its chain and one accepted Send/claim
  path for manual busy/Stop, not a second chain or drain. The lease must not look
  like parked failed-turn work. Preserve exact work-item CAS, prepared tool
  terminals and publish-only recovery clear; do not revive legacy failed-turn
  reconciliation.
- **#212:** automatic summaries keep the exact parent owner for admission-wait
  transitions (never substitute the summary request id); a standalone summary
  wait must not park or wake a turn. Preserve its callback and Stop fence; add no
  second waiting/resuming transition.
- **Standalone `/compact` wait banner (owner decision 7, 2026-12-22, card
  226).** #212 removes this banner for now; this task restores it as
  compaction-owned. While the reservation waits for the provider, publish the
  existing `RuntimeNotice` (status `waiting`, actions `stop` and
  `changeProvider`) attributed to the exact reservation: its compaction id is
  the owner identity, never the summary attempt id and never a turn's request
  id or run id. Stop goes through G4's Stop decision and cancels that
  compaction. Change provider is accepted only when the arriving `request_id`
  matches that notice: it rewrites the route and cancels only that compaction,
  never resuming a turn and never touching another owner's notice. A
  mismatched or stale request is refused with the notice, reservation and
  route unchanged. An automatic compaction inside a turn keeps #212's parent
  owner, so its wait is the turn's and the turn banner's Stop and Change
  provider stay correct.
- Keep and regression-test existing tool terminalization and captured-queue
  policy; do not rebuild them.
- Crash sweep and controlled drain are **619b1r**, not this task. No wire change
  (619a owns it), no Client change, no schema change.

## Reference map at head (repository-relative)

- `agent/lib/interfaces/runtime/session_compact_admission.dart:33-39,49-215`
  — barrier checks (`:53`, `:63`), the started-row check, preparation awaits
  (`:120-129`), the owner entry (`:168`), the awaited `runCompaction` (`:170`)
  and its `finally` release (`:209`).
- `agent/lib/interfaces/runtime/session_run_orchestrator.dart:82-83,115-121,340-375,677-700,780-790,1127-1170`
  — the compaction owner map and projections, the admission wiring, the owner
  entry/release, the classifier's older-work projection, and the single
  `_canDrainQueue` guard with its bounded claim retry.
- `agent/lib/interfaces/runtime/session_stop_coordinator.dart:74-122,111-159,382-575`
  — the serialization chain, `requestStop`, and `_executeStop` (capture, tool
  terminalization, queue removal, durable cancel and the single drain).
- `agent/lib/evolution/db/runtime/session_execution_state_coordinator.dart:923-974`
  — `recomputeCommittedInTransaction` and `_recomputeInTransaction` with
  `preserveStopping`.
- `agent/lib/evolution/db/runtime/session_execution_snapshot_repository.dart:45-146`
  — snapshot fields and the transactional update.
- `agent/lib/core/provider_runtime/runtime_recovery_service.dart:395-460`
  and `.../runtime_notice.dart:14-17,75,80-125,169-175` — the wait notice,
  its owner fields and its action set.
- `agent/lib/interfaces/platforms/sanad_gateway/handlers/session_recovery_command_handler.dart:184-300`
  — `continue_with_provider`: today it reads the session's active notice
  without matching the request id.
- #63 (`failed-turn behaviour`) and #212 (`provider_admission_wait.dart`) are
  merged in `main`; no task branch is rebased onto separately.

## Gates

Each gate is one commit. Write the named tests first and confirm they fail for
the expected reason before implementing.

### G1 — Dependency baseline

- [x] Merge the current `main` (with #63 and #212) into the task branch and
      record their exact chain, lease, wait and CAS APIs. Dropped as already
      satisfied: the branch base is the plan branch merged with `main`
      (`84308752`), and the APIs are recorded in the owner baseline above.
- [x] Run their unchanged tests first and record the green baseline:
      `agent/test/interfaces/runtime/blocked_request_replacement_test.dart`,
      `agent/test/core/provider_runtime/runtime_recovery_service_test.dart`,
      `agent/test/engine/runtime/runner_admission_gate_test.dart`.
      Result: 62 tests passed, 7.7s.
- [x] No 619-specific red cases in this commit; each belongs to its
      implementing gate below.
- [x] **Commit:** `chore(619b1): sync the #63 and #212 ownership baseline`.

### G2 — Reservation-only admission and single result

- [x] **Red:** extend
      `agent/test/interfaces/compaction_queue_integration_test.dart` with a
      test latch that holds preparation. Prove: Send and Stop both settle while
      preparation is blocked; a duplicate `/compact` is busy with no second row;
      the owner and pinned input are rechecked at claim; a Stop before claim
      leaves no row and returns no accepted id; the result is returned once,
      after claim/no-op, before summary I/O. It fails because the chain is held
      across preparation and the command awaits the summary.
      Done: five cases in the `manual compaction reservation` group; the early
      result was re-checked red by awaiting the execution again (the case
      timed out), then restored.
- [x] **Implement:** the reservation-only chain rule above in
      `session_compact_admission.dart`, with one owner map in
      `session_run_orchestrator.dart`. Prepare outside the chain and recheck at
      claim. The engine side moved to `manual_compaction_engine.dart` and the
      owner identity to `manual_compaction_reservation.dart` so the
      orchestrator shrank (1297 to 1293 lines) instead of growing.
- [x] **Green:** the file passes, plus `agent/test/cli/session_command_test.dart`.
      Result: 8 tests in the file (5.4s total with the other compaction owners),
      137 CLI tests (3.1s).
- [x] **Commit:** `feat(619b1): reserve the manual owner without holding the chain`.

### G3 — Snapshot authority and the transaction seam

> Stopped after G2: the remaining gates (G3 snapshot/provider-wait/Change
> provider, G4 Stop capture and completion-first, G5 docs) clearly exceed the
> task's 600-line/4h estimate, so the change is not grown further in this
> session. The G3/G4 items below remain open.

- [ ] **Red:** extend
      `agent/test/evolution/session_execution_state_coordinator_test.dart`:
      a manual compaction publishes `running` with a null work item, the compact
      request id and a start time, and `canStop` is true; claim and terminal
      recompute in the same transaction and publish after commit; the exact
      reservation is released without a second running projection; `stopping` is
      preserved until capture/cancellation settles; terminalization precedes the
      cancellation acknowledgement; a newer owner is neither cleared nor
      drained; idle only when no later work exists. In
      `agent/test/interfaces/compaction_queue_integration_test.dart`, add the
      provider wait: a manual compaction during its provider wait publishes one
      waiting notice owned by the reservation, the snapshot stays `running`
      with `canStop`, no work item is parked or promoted, and the terminal
      clears that notice. It fails because only work items are consulted.
- [ ] **Implement:** one active-manual-owner lookup in the execution state
      coordinator (active work item → active manual owner → queued → idle),
      with the transaction seam above.
- [ ] **Green:** the file passes, plus
      `agent/test/interfaces/compaction_queue_integration_test.dart`.
- [ ] **Commit:** `feat(619b1): project and settle the manual owner atomically`.

### G4 — Stop capture, queue preservation, one drain, completion-first

- [ ] **Red:** extend
      `agent/test/interfaces/compaction_queue_integration_test.dart` and
      `agent/test/interfaces/runtime/pre_start_failure_queue_release_test.dart`:
      only work captured by the Stop decision is cancelled; a Send after
      synchronous invalidation stays queued; the matching owner is released and
      another is not, without an early drain while the interruption chain owns
      handoff; exactly one FIFO drain follows; idle only when no later work
      exists. Add a **completion-first** Stop through the real session path
      (not only the repository): the committed boundary stays, the containing
      turn and captured queue are still cancelled, and no second terminal is
      emitted. Extend it with the wait: Stop settles that reservation cancelled
      once and clears the notice; Change provider with the notice's request id
      rewrites the route and cancels only that compaction; a mismatched or
      stale request id is refused with notice, reservation and route unchanged;
      in `agent/test/interfaces/sanad_bridge_provider_test.dart`, a turn-owned
      notice still resumes the turn while the compaction-owned path never calls
      that resume. They fail because the manual owner is not part of the
      decision.
- [ ] **Implement:** route the manual owner through
      `SessionStopCoordinator.requestStop` (invalidate, capture and cancel,
      release the matching owner, drain once), with no second cancel API.
- [ ] **Green:** both files pass, plus
      `agent/test/interfaces/runtime/session_restart_checkpoint_test.dart` and
      `agent/test/interfaces/sanad_bridge_provider_test.dart`.
- [ ] **Commit:** `feat(619b1): cancel the manual owner inside the Stop decision`.

### G5 — Documentation, verification, archive

- [ ] Update `docs/technical/context_compaction.md` and
      `agent/lib/interfaces/runtime/AGENTS.md` only where a durable contract
      changed (one admission result, snapshot authority, Stop ownership).
- [ ] `fvm dart analyze` in `agent/` passes (bounded output, exit status kept);
      run every focused file above through `sanad-dev test -- <file>...`.
- [ ] Archive this file: `git mv docs/plans/tasks/619b1-...md
      docs/plans/tasks/done/619b1-...md` and add its entry to `docs/llms.txt`.
- [ ] **Commit:** `docs(619b1): close the session owner contract and archive the task`.

## Acceptance criteria

- [ ] `/compact` on an idle session returns one result after claim or no-op, and
      the snapshot reports `running` with a null work item so the Client can
      show Stop from the snapshot alone.
- [ ] Send and Stop are served while preparation is blocked.
- [ ] Stop during manual compaction commits a cancelled owner, returns the
      session to idle, creates no boundary or summary, and keeps the prior
      boundary eligible.
- [ ] Completion-first Stop keeps the boundary and still cancels the turn and
      captured queue.
- [ ] Messages queued during compaction stay out of the frozen input; messages
      sent after Stop remain queued.
- [ ] While a manual compaction waits for the provider, the existing banner is
      live; Stop cancels it; Change provider with its owner cancels only it, and
      a stale action is a no-op that touches no turn.
- [ ] A second `/compact` during an active compaction creates no second row.
- [ ] #63's parked replacement, queued claim retry and prepared terminals still
      behave, and #212's wait release still fences Stop.

## Definition of Done

- [ ] Analyzer and the focused tests named above pass; the owning guard suite
      passes.
- [ ] Owning documentation updated; `client/lib/features/conversations/AGENTS.md`
      untouched (619c owns it).
- [ ] Size ratchet passes; no unrelated change.
- [ ] Committed on the task branch, merged into the plan branch after review; no
      runtime restarted or switched (live acceptance is 619d).
- [ ] This file moved to `docs/plans/tasks/done/` and indexed in `docs/llms.txt`.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---|---|---|---|

Estimate vs actual: time -; lines -; weight -; review rounds -
