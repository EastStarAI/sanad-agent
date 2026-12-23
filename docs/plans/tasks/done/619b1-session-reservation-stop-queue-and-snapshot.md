---
title: "619b1: Session reservation-only admission chain, Stop, queue capture and snapshot authority"
status: "done"
current_gate: "G5 complete (round 5 review rework closed)"
remaining_estimate: "0%"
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
- **Coordinator decisions after the G2 critic (2026-12-22).** G2 alone added 312
  production lines against about 200 for the whole task. The guarantees stay;
  the code shrinks in G2b before G3 starts:
  1. Delete `manual_compaction_engine.dart`; its lookups return to
     `session_compact_admission.dart`, where they were.
  2. `ManualCompactionReservation` keeps the identity, the scope, `stopping`,
     `settled`, `requestStop()` and `settle()`. The phase enum, `beginPreparing`,
     the `settled` future nobody awaits and the test-only constructor go.
  3. No `pinInput`/`isInputCurrent`: the prepared request already carries the
     history revision and the activation transaction refuses a stale one
     (`compaction_request_factory.dart:42,107`,
     `compaction_boundary_repository.dart:164-172`). The claim rechecks the exact
     owner only.
  4. No `_ManualClaim` enum and no `_settle` wrapper.
  5. Keep the second chain entry at claim, the early reply after the durable
     claim (619b2 needs it) and the one release seam.
  6. The provider-wait banner moved to 619b1w (its own write-and-review cycle).
  Ceiling: G2 with G2b at most 90 net production lines, G3 and G4 together at
  most 130. Going over is a stop-and-report, not a reason to continue.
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

### G2b - Shrink the reservation

- [x] Apply coordinator decisions 1 to 5. Behaviour and the five reservation
      cases stay; tests that only covered a deleted seam go with it.
      Done: `manual_compaction_engine.dart` deleted and its lookups inline in
      `session_compact_admission.dart`; the reservation is 42 lines (identity,
      scope, `stopping`, `settled`, `requestStop`, `settle`); no `_ManualClaim`,
      no `_settle` wrapper, no `pinInput`; the orchestrator is 1286 lines with
      one owner map. The accepted id after the durable claim and the duplicate
      busy are re-covered at the real path in
      `agent/test/engine/runtime/compaction_preflight_integration_test.dart`;
      a preparation failure answers failed without an id (card 221) in
      `agent/test/interfaces/runtime/handle_compact_command_test.dart`. The
      changed-pinned-input case goes with the removed seam (decision 3). The
      Stop-before-claim and Send-before-claim cases are not proven here; Stop is
      re-covered in G4 through the real Stop path.
- [x] **Green:** the G2 files, the owning guards and the analyzer; record the net
      production lines against the plan branch.
      Result: 87 net production lines against the G1 baseline; 259 focused tests
      (5s), 43 guard tests (13s), analyzer clean. The shared test runner was
      capacity-unavailable (memory pressure), so the focused files ran through
      `fvm dart test`.
- [x] **Commit:** `refactor(619b1): shrink the manual reservation`.

### G3 — Snapshot authority and the transaction seam

- [x] **Red:** extend
      `agent/test/evolution/session_execution_state_coordinator_test.dart`:
      a manual compaction publishes `running` with a null work item, the compact
      request id and a start time, and `canStop` is true; claim and terminal
      recompute in the same transaction and publish after commit; the exact
      reservation is released without a second running projection; `stopping` is
      preserved until capture/cancellation settles; terminalization precedes the
      cancellation acknowledgement; a newer owner is neither cleared nor
      drained; idle only when no later work exists. It fails because only work items are consulted.
      Done: six tests in the `manual owner authority` group cover the running
      projection (null work item, compact request id, start time; the Client's
      `canStop` is true for `running`), publish after commit (the listener sees
      the committed row), release without a second running projection,
      `stopping` preserved while the owner exists and cleared after settle,
      a newer owner kept, and `queued` when later work exists. Not covered
      here: terminalization order and the drain (they belong to the Stop path
      in G4).
- [x] **Implement:** one active-manual-owner lookup in the execution state
      coordinator (active work item → active manual owner → queued → idle),
      with the transaction seam above.
      Done: the lookup is `ManualOwnerProjection` (new owner in
      `agent/lib/evolution/db/runtime/manual_owner_projection.dart`, because
      `session_execution_state_coordinator.dart` is ratcheted at 1031 and is
      1030 now) and is consulted between the active work item and the queue.
      The admission registers its exact reservation, recomputes after the
      durable claim and after release, and clears the projection on release.
      Decision (coordinator, 2026-12-22): the post-commit recompute is accepted.
      The owner lives in memory, so a recompute inside the boundary transaction
      would persist nothing more. A crash between the two is closed by the
      restart sweep of 619b1r.
- [x] **Green:** the file passes, plus
      `agent/test/interfaces/compaction_queue_integration_test.dart`.
      Result: 10 tests in the coordinator file, 3 in the queue file, 269
      focused tests in total (5s), 43 guard tests (11s), analyzer clean.
- [x] **Commit:** `feat(619b1): project and settle the manual owner atomically`.

### G4 — Stop capture, queue preservation, one drain, completion-first

- [x] **Red:** extend
      `agent/test/interfaces/compaction_queue_integration_test.dart` and
      `agent/test/interfaces/runtime/pre_start_failure_queue_release_test.dart`:
      only work captured by the Stop decision is cancelled; a Send after
      synchronous invalidation stays queued; the matching owner is released and
      another is not, without an early drain while the interruption chain owns
      handoff; exactly one FIFO drain follows; idle only when no later work
      exists. Add a **completion-first** Stop through the real session path
      (not only the repository): the committed boundary stays, the containing
      turn and captured queue are still cancelled, and no second terminal is
      emitted. It fails because the manual owner is not part
      of the decision.
      Result: 3 cases added to the queue file (Stop before the claim, Send
      before the claim, Stop after the owner completed). The first two fail on
      a manual owner that Stop does not see; the third asserts the settled
      owner is not settled again and the containing turn is stopped once. The
      committed-boundary-stays invariant stays owned by
      `agent/test/evolution/compaction_boundary_repository_test.dart`.
- [x] **Implement:** route the manual owner through
      `SessionStopCoordinator.requestStop` (invalidate, capture and cancel,
      release the matching owner, drain once), with no second cancel API.
      Done: `SessionStopCoordinator` takes the orchestrator's one owner map,
      counts the owner as work, invalidates it synchronously beside the active
      run, and releases only the identical owner before the durable cleanup.
      The single drain at the end is unchanged; the admission's later release
      finds no owner and does not drain.
- [x] **Green:** both files pass, plus
      `agent/test/interfaces/runtime/session_restart_checkpoint_test.dart`.
      Result: 24 tests in the three owning files, 75 with the preflight,
      admission and coordinator files (5s), guards 43 (12s), analyzer clean.
- [x] **Commit:** `feat(619b1): cancel the manual owner inside the Stop decision`.

### G5 — Documentation, verification, archive

- [x] Update `docs/technical/context_compaction.md` and
      `agent/lib/interfaces/runtime/AGENTS.md` only where a durable contract
      changed (one admission result, snapshot authority, Stop ownership).
- [x] `fvm dart analyze` in `agent/` passes (bounded output, exit status kept);
      run every focused file above through `sanad-dev test -- <file>...`.
      Result: 78 owning tests (7s), 43 guards (12s), analyzer clean.
- [x] Archive this file: `git mv docs/plans/tasks/619b1-...md
      docs/plans/tasks/done/619b1-...md` and add its entry to `docs/llms.txt`.
- [x] **Commit:** `docs(619b1): close the session owner contract and archive the task`.

## Acceptance criteria

- [x] `/compact` on an idle session returns one result after claim or no-op, and
      the snapshot reports `running` with a null work item so the Client can
      show Stop from the snapshot alone.
- [x] Send and Stop are served while preparation is blocked.
- [x] Stop during manual compaction commits a cancelled owner, returns the
      session to idle, creates no boundary or summary, and keeps the prior
      boundary eligible.
- [x] Completion-first Stop keeps the boundary and still cancels the turn and
      captured queue. Boundary-stays is owned by the boundary repository tests;
      the session-level case asserts the settled owner is not settled again and
      the containing turn is stopped once.
- [x] Messages queued during compaction stay out of the frozen input; messages
      sent after Stop remain queued.
- [x] A second `/compact` during an active compaction creates no second row.
- [x] #63's parked replacement, queued claim retry and prepared terminals still
      behave, and #212's wait release still fences Stop.

## Definition of Done

- [x] Analyzer and the focused tests named above pass; the owning guard suite
      passes.
- [x] Owning documentation updated; `client/lib/features/conversations/AGENTS.md`
      untouched (619c owns it).
- [x] Size ratchet passes; no unrelated change.
- [x] Committed on the task branch, merged into the plan branch after review; no
      runtime restarted or switched (live acceptance is 619d).
- [x] This file moved to `docs/plans/tasks/done/` and indexed in `docs/llms.txt`.

## Round 5 review rework

Four review blockers reopened G2, G3 and G4 (Red and Green) and the G5
verification. All four are re-closed, each with a test observed red before its
fix:

- Stop during an admitted summary: the exact owner stays mapped until its row
  is terminal; `SessionStopCoordinator` commits the started-row cancellation
  (`CompactionCoordinator.cancelClaimed`) before the acknowledgement and the
  drain. A terminal committed first is kept and not emitted again.
- Send against `/compact`: the serialized immediate Send decision rechecks the
  manual owner, so a Send that classified idle earlier is queued. The one order
  and the duplicate check are unchanged.
- Only a claimed reservation is projected as running; release always
  recomputes to queued or idle.
- An exception after the durable claim is inside the coordinator's protected
  region, so the row is settled and the exact owner is still released.

No public shape changed: `ManualCompactionReservation`, the owner map and
`requestStop` are untouched. Production delta: 49 net lines (ceiling 60).

## Round 6 review rework

Round 6 applies the critic's sections 2 and 4 to `bacb06c3`:

- **One settlement point.** `SessionCompactAdmission._release` becomes
  `settleOwner(reservation, {drain})`: it matches the exact owner, clears both
  the owner map and the claimed id, settles once, projects, and drains in a
  `finally` only when the settlement won. The admission calls it with
  `drain: true`; a projection throw can no longer strand queued Sends.
- **Stop retry (B1/B2).** Stop calls `requestStop()` for its synchronous
  invalidation but no longer gates settlement on its result: for a mapped owner
  it commits the started-row cancellation and then settles through the one
  settlement point (an internal `settleManualOwner` callback). A failed cancel
  write therefore leaves the owner for the retry, and the retry still cancels,
  clears and acknowledges. `requestStopAll` stays with 619b1r.
- **Zero-line acknowledgement (B3).** The serialized Send acknowledges the
  queued reply when `enqueue` returns null as well as when it reports queued.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | 6982859f-48cb-4025-9821-1326b7d332bf/subq-savant-1.4-free (terminal) | 113.0 | 33.4 | seat wait, rework round | 6 attempts; route terminal-only; seat wait 3.2m; rework round 30.2m |
| agy | gemini-helium-medium (terminal) | 0.9 | 0.0 | - | route terminal-only |
| reviewer r1 [review-219-compaction-session-state] | a51b285d-c36d-403f-b7f1-9b8acdbd420f/gpt-6.2-sol (terminal) | 3.2 | 3.5 | seat wait | route terminal-only |
| reviewer r2 [review-219-compaction-session-state] | a51b285d-c36d-403f-b7f1-9b8acdbd420f/gpt-6.2-sol (terminal) | 5.5 | 23.5 | seat wait, rework round | route terminal-only; seat wait 1.3m; rework round 22.1m |
| reviewer r3 [review-219-compaction-session-state] | 411a17e1-393e-4c59-b1fa-88575db044ed/deepseek-v4.1-flash (terminal) | 6.2 | 38.7 | rework round, unclassified | route changed from a51b285d-c36d-403f-b7f1-9b8acdbd420f/gpt-6.2-sol to 411a17e1-393e-4c59-b1fa-88575db044ed/deepseek-v4.1-flash; route terminal-only; rework round 38.5m; unclassified 0.3m |
| agy | - | - | - | - | task did not start |
| agy | - | - | - | - | task did not start |
| agy | - | - | - | - | task did not start |
| critic | gemini-helium-high (terminal) | 2.6 | 6.8 | seat wait | route terminal-only |
| agy | gemini-helium-high (terminal) | 2.5 | 0.0 | - | route terminal-only |

Estimate vs actual: time 240m vs 154.3m wall; lines 600 vs 4300; weight 5 vs -; review rounds 3
