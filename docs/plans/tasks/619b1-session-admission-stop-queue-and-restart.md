---
title: "619b1: Session admission reservation, Stop, queue capture, snapshot authority, restart sweep and controlled drain"
status: "planned"
current_gate: "Not started"
remaining_estimate: "100%"
priority: "high"
parent_plan: docs/plans/619-context-compaction-first-class-operation.md
depends_on: "619a; #63 failed-turn behaviour; #212 promote-after-wait (both merged into the plan branch's main)"
base_branch: plan/619-compaction-first-class-operation
merge_into: plan/619-compaction-first-class-operation
size: L
weight: 5
estimate_time: "4h"
estimate_lines: 680
estimate_rationale: "L by files touched and weight 5 by an async bounded child plus the #63/#212 ownership intersection. Lines cover about 220 production lines (admission reservation, snapshot authority source, Stop capture and release, restart sweep, drain) and about 460 test lines (admission races, snapshot transitions, queue FIFO, crash matrix)."
---

# 619b1 — Session Admission, Stop, Queue, Snapshot, Restart

## Goal

Make a manual compaction a real session operation without a second chain: it
reserves one exact owner under the existing admission/Stop chain before its
first preparation await, publishes ordinary `running`/`stopping` through the
execution snapshot, is cancelled by the same Stop decision that captures queued
work, and is reconciled at startup even when no work item exists.

## Locked decisions and scope

- Reserve one exact manual owner under the session admission/Stop chain before
  the first preparation await; retain it through pre-claim preparation; do not
  hold the chain during provider work.
- Acknowledge admission once (`accepted`/`busy`/`no_op` as applicable) and never
  wait for the summary. Freeze the input before later queued messages can enter
  it.
- Publish `running`/`stopping` via the execution snapshot; commit and recompute
  at claim and terminal; preserve `stopping` until Stop settles. A standalone
  manual compaction has a null work item and the compact request id; in-turn
  compaction keeps the turn identity.
- Capture the queue and invalidate in the same Stop decision; cancel only
  captured work; preserve later Sends; release only the matching owner; drain
  FIFO once after settlement; assert idle only when no later work exists.
- Do not replace the pre-claim reservation with a query of `started` rows, and
  do not let manual admission masquerade as a steerable or replaceable turn.
- Reuse #63's Stop/admission chain and its one accepted Send/claim path; do not
  add a second chain or drain. The manual lease must not look like parked
  failed-turn work. Preserve exact work-item CAS, prepared tool terminals and
  publish-only recovery clear; do not revive legacy failed-turn reconciliation.
- Reuse #212's waiting/resuming transition and Stop fence. Automatic summaries
  keep the exact parent owner for admission-wait transitions (never substitute
  the summary request id); a standalone summary wait must not park or wake a
  turn. Add no second waiting/resuming transition.
- Startup sweeps orphan claims and recomputes affected manual snapshots before
  history and queue restore, including an owner that died before claim and
  sessions with no work items. Do not replay standalone compaction, convert a
  committed cancellation into interruption, or roll back completed boundaries.
  Automatic work uses ordinary parent-turn recovery.
- No wire change (619b2 owns it), no Client change (619c), no schema change
  (619a).

## Reference map at head (repository-relative)

- `agent/lib/interfaces/runtime/session_compact_admission.dart:44-114,140-183`
  — barrier checks, preparation awaits, awaited `runCompaction`.
- `agent/lib/interfaces/runtime/session_run_orchestrator.dart:310-330,640-663,733-752,1162-1189`
  — busy/compaction projections, owner map, classifier, queue drain.
- `agent/lib/interfaces/runtime/session_stop_coordinator.dart:73-147,348-540`
  — the serialization chain, `requestStop`, capture, tool terminalization,
  queue removal and the single drain.
- `agent/lib/evolution/db/runtime/session_execution_state_coordinator.dart:927-968`
  — `_recomputeInTransaction` and `preserveStopping`.
- `agent/lib/evolution/db/runtime/session_execution_snapshot_repository.dart:45-119`
  — snapshot fields and update.
- `agent/lib/interfaces/runtime/session_recovery_restorer.dart:65-102,574-611`
  — startup reconcile then work-item iteration, queue restore.
- `agent/lib/interfaces/runtime/session_restart_checkpoint_manager.dart:89-117`
  — controlled restart drain.
- `agent/lib/engine/runtime/runner_recovery_coordinator.dart:535-578` and
  `agent/lib/core/provider_runtime/runtime_recovery_service.dart` — overflow
  path and #212's wait owner on its branch.
- `fix/63-failed-turn-behaviour` (head `20d41646`, work commits `de851417`,
  `5d244387`, `d18dc987`) and `fix/212-promote-after-wait` (`a79b0a5e`).

## Gates

Each gate is one commit. Write the named tests first and confirm they fail for
the expected reason before implementing.

### G1 — Dependency baseline and ownership intersection

- [ ] Merge the plan branch with `main` after #63 and #212 land. Record their
      exact chain, lease and wait APIs, and their work-item CAS.
- [ ] **Red:** extend the owning #63 file
      `agent/test/interfaces/runtime/blocked_request_replacement_test.dart`
      plus `agent/test/core/provider_runtime/runtime_recovery_service_test.dart`
      with 619's cases: parked replacement during a manual compaction, queued
      claim retry, Send on either side of Stop, and a wait release racing Stop
      with no stale wake, failed tool promotion or new provider dispatch. They
      fail until the manual owner is represented in that chain.
- [ ] **Green:** existing #63/#212 tests pass before any 619 change is added.
- [ ] **Commit:** `test(619b1): pin the #63 and #212 ownership intersection`.

### G2 — Admission reservation and single acknowledgement

- [ ] **Red:** extend
      `agent/test/interfaces/runtime/compaction_queue_integration_test.dart`
      and add the admission cases there: a Send arriving during preparation is
      classified against the reserved owner; a duplicate `/compact` is busy
      with no second row; Stop during preparation settles through the same
      chain; admission returns once and never waits for the summary. They fail
      because the barrier is set after the preparation awaits and the command
      awaits `runCompaction`.
- [ ] **Implement:** in `session_compact_admission.dart`, run the checks,
      reservation and preparation inside `serializeSessionOperation`, set the
      exact owner before the first await, leave the chain before provider work,
      and return the typed admission result immediately. Keep one owner map in
      `session_run_orchestrator.dart`.
- [ ] **Green:** the file passes, plus `agent/test/cli/session_command_test.dart`
      for the command surface.
- [ ] **Commit:** `feat(619b1): reserve one manual owner under the Stop chain`.

### G3 — Snapshot active state and stopping

- [ ] **Red:** extend
      `agent/test/evolution/session_execution_state_coordinator_test.dart`:
      a manual compaction on an idle session publishes `running` with a null
      work item, the compact request id and a start time; `canStop` is true;
      `stopping` is preserved until Stop settles; claim and terminal recompute
      in the same transaction; an in-turn compaction keeps the turn identity.
      They fail because only work items are consulted.
- [ ] **Implement:** add one active-manual-owner lookup to the execution state
      coordinator (precedence active work item → active manual owner → queued →
      idle), publish from the owner registry at reservation and terminal, and
      recompute on release.
- [ ] **Green:** the file passes, plus
      `agent/test/interfaces/compaction_queue_integration_test.dart`.
- [ ] **Commit:** `feat(619b1): project a manual compaction into the snapshot`.

### G4 — Stop capture, queue preservation and one drain

- [ ] **Red:** extend the Stop coverage in
      `agent/test/interfaces/runtime/pre_start_failure_queue_release_test.dart`
      and `agent/test/interfaces/compaction_queue_integration_test.dart`: only
      work captured by the Stop decision is cancelled; a Send after synchronous
      invalidation stays queued; the matching owner is released and another
      owner is not; exactly one FIFO drain follows settlement; idle is asserted
      only when no later work exists. They fail because a manual owner is not
      part of the Stop decision.
- [ ] **Implement:** route the manual owner through
      `SessionStopCoordinator.requestStop` (invalidate the scope, capture and
      cancel, release the matching owner, drain once). No second cancel API and
      no second drain.
- [ ] **Green:** both files pass, plus
      `agent/test/interfaces/runtime/session_restart_checkpoint_test.dart`.
- [ ] **Commit:** `feat(619b1): cancel the manual owner in the Stop decision`.

### G5 — Restart sweep and controlled drain

- [ ] **Red:** extend
      `agent/test/evolution/compaction_restart_persistence_test.dart` and
      `agent/test/interfaces/runtime/session_restart_checkpoint_test.dart` with
      crash points before claim, after claim, and after terminal commit but
      before publication, each with and without queued work, and one session
      with a non-idle snapshot and no work item. A controlled drain rejects new
      admissions and settles the manual owner through the existing policy.
      They fail because startup iterates only restorable work items.
- [ ] **Implement:** after the orphan reconcile, recompute every non-idle
      snapshot that has no restorable work item before history/queue restore;
      make the drain aware of manual owners. Keep orphan `started` rows mapping
      to `failed/interrupted`, and never convert a committed cancellation into
      interruption.
- [ ] **Green:** both files pass, plus
      `agent/test/interfaces/runtime/session_recovery_send_router_test.dart`.
- [ ] **Commit:** `fix(619b1): reconcile snapshot-only compaction at startup`.

### G6 — Documentation and verification

- [ ] Update `docs/technical/context_compaction.md` and
      `agent/lib/interfaces/runtime/AGENTS.md` only where a durable contract
      changed (admission acknowledgement, snapshot authority, Stop ownership).
- [ ] `fvm dart analyze` in `agent/` passes (bounded output, exit status kept).
- [ ] Run every focused file above through `sanad-dev test -- <file>...` from
      `agent/`.
- [ ] **Commit:** `docs(619b1): record the session owner contract`.

## Acceptance criteria

- [ ] `/compact` on an idle session returns one acknowledgement and the
      execution snapshot reports `running` with a null work item; the Client can
      show Stop from the snapshot alone.
- [ ] Stop during a manual compaction commits a cancelled owner, returns the
      session to idle, creates no boundary or summary, and keeps the prior
      boundary eligible.
- [ ] Stop during automatic/overflow compaction cancels the whole turn; no
      further model request is dispatched and queued work is cancelled as today.
- [ ] Messages queued during manual compaction stay out of the frozen summary
      input; messages sent after Stop remain queued.
- [ ] A second `/compact` during an active compaction creates no second row.
- [ ] Restart at every crash point leaves the snapshot consistent with the
      durable row and never replays a standalone compaction.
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
- [ ] Task frontmatter status/gate updated.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---|---|---|---|

Estimate vs actual: time -; lines -; weight -; review rounds -
