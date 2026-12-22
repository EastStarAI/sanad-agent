---
title: "619a: Engine cancelled terminal, legacy wire projection and parity, Stop fence, scope through every compaction path, CHECK-rebuild migration"
status: "in_review"
current_gate: "closed"
remaining_estimate: "0%"
priority: "high"
parent_plan: docs/plans/619-context-compaction-first-class-operation.md
depends_on: "none (starts now on its branch cut from the plan branch; it does not wait for #63 or #212)"
base_branch: plan/619-compaction-first-class-operation
merge_into: plan/619-compaction-first-class-operation
size: L
weight: 5
estimate_time: "5h"
estimate_lines: 800
estimate_rationale: "L by files touched, weight 5 by migration and concurrency risk with a wire contract in the same task. Lines cover about 260 production lines (status and outcome, legacy wire projection, cancelStarted fence, scope plumbing and classification, schema rebuild, the sample emitter) and about 540 test lines (migration fixtures, race orders, scope inheritance, live/history parity)."
---

# 619a — Cancelled Terminal, Wire Projection, Stop Fence, Scope, Migration

## Goal

Make a compaction able to end as `cancelled` through the existing engine
owners, project that terminal in the legacy wire form with live/history parity,
prove that Stop and activation cannot both commit, carry the owning
`RunCancellationScope` through every compaction provider path, and widen the
persisted status CHECK by a transactional table rebuild that preserves every
existing column, constraint and index.

This file is self-contained: a writer with only this file has every rule and
reference needed for the task.

## Locked decisions and scope

- Extend the existing `CompactionStatus` with `cancelled`; do not add a second
  lifecycle enum. A cancelled outcome has no failure reason and no candidate.
- **Wire rule (B4).** For a cancelled boundary use `context_compaction.failed`
  with legacy `status: failed` and an additive `operation_status: cancelled`;
  the new Client normalizes it before decoding, in live and history, with the
  same `compaction_id`. Do not persist it as failed. The old Client sees a
  terminal failed tile, not an endless spinner. Keep the correlated
  `session.compact_result` in its legacy shape (accepted on admission, no late
  terminal reply). An old Client's compiled busy/no-op/timeout notices cannot be
  removed remotely; no-toast is a new-Client guarantee.
- **Terminal fence.** The decisive order is the terminal write, not the Stop
  click. `cancelStarted` mirrors `completeStarted`: one synchronous SQLite
  transaction with `WHERE compaction_id = ? AND status = 'started'`. Activation
  keeps owner validity and the existing revision fences. If cancel commits
  first, there is no summary, metrics or projection bump and the prior boundary
  stays. If completion commits first, it stays completed and Stop still ends a
  containing turn and drops the captured queue. Fail or late success emits no
  second terminal, and a failed write never acknowledges cancelled. Never hold a
  transaction across provider I/O.
- **Scope.** Manual admission creates one `RunCancellationScope` keyed by
  `compactionId` before preparation, passes that exact instance, and hands it to
  619b1's reservation; there is no separate registry or API in 619a. Automatic
  and overflow compaction borrow the current `ActiveRun` scope and pass it
  explicitly. The scope travels in the existing
  `LLMRequestOptions.cancellationScope` through provider admission, transport
  and every full, chunk and reduction attempt, and is checked before
  normalization can drop a closed scope
  (`agent/lib/engine/runtime/compaction_request_factory.dart:192-207`), before
  claim, before subsequent passes, before activation, and before ordinary
  dispatch/retry. Typed cancellation and a termination returned by the adapter
  both propagate through broad catches without opening the circuit breaker,
  raising a failure notice, or invoking failed-turn closure. Before a durable
  claim, a cancelled preparation writes no compaction row; after claim it is
  finalized as cancelled from the committed row. Reuse
  `SessionStopCoordinator.requestStop`; no second cancel API and no new
  wait-owner transition here.
- Migration is an idempotent transactional table rebuild inside
  `CompactionSchema`; no `user_version`, no owner columns, no historical
  backfill. An older Agent binary cannot read cancelled rows (no in-place
  downgrade); mixed Client/Agent wire support is a separate concern.
- No operation envelope, identity DTO, repository adapter, threshold or
  summarisation change.
- **Initiator-neutral fence (scope clarification).** Terminal cancel/activate
  CAS and scope plumbing are initiator-neutral; test that invalidating the
  *same* scope fences a late summary in the already named
  `compaction_boundary_repository_test.dart` and `compaction_coordinator_test.dart`
  cases. Session interruption/promotion is not here.

## Reference map at head (repository-relative)

- `agent/lib/engine/compaction/compaction_enums.dart:11-19` — `CompactionStatus`
  and `isTerminal`.
- `agent/lib/engine/compaction/compaction_outcome.dart:8-80` — outcome
  assertions and factories.
- `agent/lib/evolution/db/compaction_boundary_repository.dart:123-179`
  (`completeStarted`), `:584-684` (`failStarted`), `:693-710`
  (`recoverInterruptedStartedOperations`).
- `agent/lib/evolution/compaction/compaction_activation_service.dart:26-76` —
  activation and failure publication after a terminal write.
- `agent/lib/engine/runtime/compaction_coordinator.dart:51-54,222-423` —
  `eventIdFor`, claim, passes, activation and terminal emission.
- `agent/lib/engine/context/context_compaction_engine.dart:865-870,1480-1485` —
  the two `summarizeProvider` call sites; broad catches follow each.
- `agent/lib/engine/context/compaction_summarizer.dart:104-137` — the separately
  built turn adapter used by the summary.
- `agent/lib/engine/runtime/compaction_request_factory.dart:152-216` — options
  construction; preserves a valid base scope and drops a closed one at
  `:192-197`.
- `agent/lib/engine/agent_runner.dart:1542-1562,1615-1619`,
  `agent/lib/engine/runtime/runner_compaction_orchestrator.dart:540-603`,
  `agent/lib/engine/runtime/runner_recovery_coordinator.dart:535-578` —
  automatic and overflow requests.
- `agent/lib/engine/adapters/llm_request_options.dart:18-52` and
  `agent/lib/engine/adapters/provider_request_transport.dart:12-75` — the scope
  field and the transport that already honours it.
- `agent/lib/interfaces/runtime/compaction_lifecycle_broadcaster.dart:15-21` —
  the exhaustive status switch that the enum addition breaks.
- `agent/lib/interfaces/platforms/sanad_gateway/handlers/session_history/history_row_placement.dart:164-216`
  — the history lifecycle row and its exhaustive status switch.
- `agent/lib/interfaces/runtime/session_compact_admission.dart:90-114,153-159`
  — where the manual `compactionId` exists, and where a successful legacy reply
  already carries it.
- `agent/lib/evolution/db/schema/compaction_schema.dart:26-141` — table,
  additive columns, both partial indexes.
- `agent/lib/evolution/db/schema/attachments_schema.dart:59-101` — the existing
  transactional rebuild precedent; `schema_migration_support.dart` owns
  `tableExists`, `columnExists` and `isBusyOrLocked`.
- `agent/lib/evolution/db/agent_state_database.dart:219-260,326-343` — the
  synchronous transaction boundary and the pinned schema order.

## Gates

Each gate is one commit. Inside a gate, follow the stated order exactly; never
leave a gate that does not compile or that writes `cancelled` before the CHECK
accepts it.

### G1 — Status CHECK widening and codec first

- [x] **Red:** extend
      `agent/test/evolution/agent_state_schema_snapshot_test.dart` and
      `agent/test/evolution/compaction_boundary_repository_test.dart` using the
      raw string `'cancelled'` (not the enum, which does not exist yet): a
      legacy table without it and a current table both migrate; every column,
      default, FK cascade, the source/tail CHECK, both partial indexes and
      `superseded_by_turn_id` survive; a forced rebuild failure rolls back and
      leaves the old table readable; reopen is idempotent; the unique-started
      invariant still rejects a second started row; history returns the same
      rows; completed-boundary eligibility is unchanged. The codec read of a
      `cancelled` row lands in G2 with the enum value it needs
      (`CompactionStatus` has no `cancelled` yet).
- [x] **Implement:** in `CompactionSchema.apply`, detect from `sqlite_master`
      whether the status CHECK already accepts `cancelled`; if not, rebuild in
      one `BEGIN IMMEDIATE` transaction: widen only that CHECK in the table's
      own stored DDL, copy every current column by name, drop the old table, and
      recreate both partial indexes. Preserve busy-retry classification. The
      codec needs no change: it maps the stored wire value through the enum.
- [x] **Green:** `agent/test/evolution/agent_state_schema_snapshot_test.dart`
      ("fresh and migrated databases accept the raw cancelled status"),
      `agent/test/evolution/compaction_boundary_repository_test.dart`
      ("cancelled status CHECK migration"), and
      `agent/test/evolution/compaction_restart_persistence_test.dart` +
      `agent/test/interfaces/compaction_history_parity_test.dart` stay green.
- [x] **Commit:** `feat(619a): widen the compaction status CHECK by rebuild`.

### G2 — Cancelled enum, legacy wire projection and parity in one commit

- [x] **Red:** extend `agent/test/engine/compaction_types_test.dart` and
      `agent/test/evolution/compaction_operation_record_test.dart` (cancelled is
      terminal, no failure reason, no candidate, no summary/metrics) and extend
      `agent/test/interfaces/compaction_lifecycle_broadcaster_test.dart` plus
      `agent/test/interfaces/compaction_history_parity_test.dart` with the exact
      B4 projection: event type `context_compaction.failed`, `status` exactly
      `failed`, `operation_status` exactly `cancelled`, the same
      `compaction_id` and event id in live and history; no legacy status field
      ever carries `cancelled`; started/completed/failed payloads stay
      byte-identical; a reconnect replays one terminal. They fail because the
      enum has no cancelled.
- [x] **Implement, in this order inside the gate:** add `cancelled` to
      `CompactionStatus` and `isTerminal`; add `CompactionOutcome.cancelled` and
      relax the outcome assertions so only `failed` requires a failure reason
      and only `completed` requires a candidate; update **every** exhaustive
      switch in the same edit, naming
      `compaction_lifecycle_broadcaster.dart:15-21` and
      `history_row_placement.dart:165-174`, mapping cancelled to the legacy
      failed type plus the additive field and keeping
      `eventIdFor(compactionId, cancelled)` on both sides. No temporary
      fallback.
- [x] **Green:** "a cancelled terminal keeps the legacy failed projection"
      (broadcaster), "a cancelled terminal keeps the live legacy projection in
      history" (parity), "cancelled factory is terminal without reason,
      candidate or summary" (types), "reads a cancelled row with no summary,
      metrics or reason" (codec) pass, plus
      `agent/test/engine/runtime/compaction_coordinator_test.dart`.
- [x] **Commit:** `feat(619a): project the cancelled terminal in the legacy wire form`.

### G3 — Stop and activation cannot both commit

- [x] **Red:** extend
      `agent/test/evolution/compaction_boundary_repository_test.dart` with a
      second-connection test for both orders (cancel first → activation returns
      `staleOperation`, no summary, metrics or projection bump, prior boundary
      active; completion first → cancel updates 0 rows and emits no second
      terminal), a late-response case, and a failed cancel write (never
      acknowledge cancelled). Extend
      `agent/test/evolution/compaction_activation_service_test.dart`: a failed
      terminal write publishes nothing. They fail because `cancelStarted` does
      not exist and the failure path emits after an unchecked write.
- [x] **Implement:** add `CompactionBoundaryRepository.cancelStarted` with the
      `completeStarted` transaction and started-row guard; emit only from the
      returned terminal outcome (a `staleOperation` emits nothing) in
      `CompactionActivationService` and `CompactionCoordinator`, and map a
      committed cancelled write to a cancelled outcome. The fence is neutral
      about who cancels, so no compaction-only cancel entry point is added; the
      coordinator's cancellation mapping is finalized with the scope checks in
      G4.
- [x] **Green:** "cancelled terminal fence" in
      `agent/test/evolution/compaction_boundary_repository_test.dart` ("cancel
      first keeps the prior boundary active and blocks activation", "completion
      first makes the later cancel a stale no-op with no second terminal", "a
      failed cancel write is never acknowledged as cancelled"),
      "cancel publishes once for a committed write and never for a stale one"
      in `agent/test/evolution/compaction_activation_service_test.dart`, plus
      `agent/test/evolution/compaction_rewind_supersession_repository_test.dart`.
- [x] **Commit:** `fix(619a): fence Stop against compaction activation`.

### G4 — Scope through every compaction path

- [x] **Red:** extend
      `agent/test/engine/runtime/compaction_request_options_preservation_test.dart`,
      `agent/test/engine/context_compaction_engine_test.dart`,
      `agent/test/engine/provider_backed_compaction_test.dart`,
      `agent/test/engine/run_cancellation_scope_test.dart` and
      `agent/test/interfaces/runtime/compaction_failure_containment_test.dart`:
      manual compaction creates one scope keyed by `compactionId` before
      preparation and passes that exact instance; automatic and overflow
      inherit the active run scope explicitly; the scope reaches every full,
      chunk and reduction attempt; a closed scope is checked before option
      normalization can drop it; a cancelled scope before claim writes no row;
      after claim the committed row is finalized cancelled; a late provider
      response cannot activate; a typed throw and an adapter-returned
      termination both end as cancellation; no breaker, failure notice or
      failed-turn closure. They fail because manual compaction passes no scope
      and the catches classify cancellation as summary failure.
- [x] **Implement:** create the manual scope in the admission owner and pass it
      through `CompactionRequestFactory`; pass the borrowed turn scope
      explicitly for automatic/overflow. Add the checks at the five points in
      the scope rule and classify cancellation before every broad catch in the
      coordinator, engine and runner paths.
- [x] **Green:** the five files pass, plus
      `agent/test/engine/runtime/compaction_overflow_recovery_test.dart` and
      `agent/test/engine/runtime/compaction_failure_notice_test.dart`.
- [x] **Commit:** `feat(619a): carry one cancellation scope through compaction`.

### G5 — Sample emitter, documentation, main sync, archive

- [x] Add `agent/tool/compaction_wire_samples.dart`: a small entry that prints
      one JSON document per terminal from the **real** broadcaster and the
      **real** history row builder (`event_type`, `status`, `operation_status`
      when present, `compaction_id`, and the history row fields). It exists for
      the joint handoff test in 619c; it persists no artifact and is not a
      fixture generator.
- [x] Update `docs/technical/context_compaction.md` and
      `docs/technical/communication_protocols.md` for the cancelled outcome,
      the legacy wire projection, the terminal fence, scope ownership and the
      migration/downgrade limit.
- [x] Merge the current `main` into the task branch before final review, rerun
      the focused tests and analyzer, and if #63 has landed recheck the shared
      runner catches against its parked/failure paths. If either card is still
      pending, do not wait: 619b1 syncs again once both are in `main`.
- [x] `fvm dart analyze` in `agent/` passes (bounded output, exit status kept);
      run every focused file through `sanad-dev test -- <file>...`.
- [x] Archive this file: `git mv docs/plans/tasks/619a-...md
      docs/plans/tasks/done/619a-...md` and add its entry to `docs/llms.txt`.
- [x] **Commit:** `docs(619a): close the cancelled terminal and archive the task`.

## Acceptance criteria

- [x] A compaction can end `cancelled`, distinct from `failed` and `completed`,
      with no new boundary, summary or projection revision.
- [x] Cancel and activation cannot both commit; the loser is rejected by the
      started-row guard and emits nothing.
- [x] A late provider response never activates after cancellation.
- [x] Manual compaction uses its own scope; automatic and overflow use the
      active run scope; every provider attempt receives one.
- [x] Cancellation never opens the breaker, shows a failure notice, or closes
      the turn as failed.
- [x] Live and history carry the same legacy failed projection with
      `operation_status: cancelled` and the same event id.
- [x] Existing rows survive migration with identical fields.
- [x] The model tool list is unchanged.

## Definition of Done

- [x] Analyzer and the focused tests named above pass; the owning guard suite
      passes.
- [x] Owning documentation updated; any owning `AGENTS.md` contract updated only
      if a durable law changed.
- [x] Size ratchet passes; no unrelated change.
- [x] Committed on the task branch; the plan-branch merge follows review; no
      runtime restarted or switched (live acceptance is 619d).
- [x] This file moved to `docs/plans/tasks/done/` and indexed in `docs/llms.txt`.

## Round 2 review rework (accepted findings)

1. Migration: SQLite's documented order (create new, copy, drop old, rename
   new), every dependent index and trigger captured and restored, FK
   enforcement switched outside the transaction with `foreign_key_check`
   before the commit, and the decision rechecked under the writer lock.
   Recorded limit: the under-lock recheck is proven by the sequential
   second-starter regression, not by a real concurrent race.
2. Overflow: a cancelled outcome or typed cancellation leaves through
   `RuntimeRecoveryCancelled` before any retry, notice or failure branch.
   The in-flight Stop is represented at that boundary by its two terminal
   shapes (thrown cancellation, cancelled outcome); the scope closure itself
   is covered by the coordinator and admission tests, and Session Stop wiring
   is 619b1.
3. Scope ownership: the admission closes the manual scope in a finally that
   spans every exit after allocation; a borrowed turn scope stays open.
   The prompt-only `CompactionSummarizer.summarize({prompt})` has no options
   parameter and 11 implementations, so the scope is not threaded into it;
   the engine checks between attempts and the coordinator before activation
   are what cover that path.
4. The new `outcome: cancelled` reply token is removed: cancellation answers
   the existing `no_op` reply, and the terminal travels only on the lifecycle
   event.
5. The cancelled winner is asserted across a close and reopen.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | 6982859f-48cb-4025-9821-1326b7d332bf/subq-savant-1.4-free (terminal) | 108.4 | 11.2 | rework round | 2 attempts; route terminal-only |
| reviewer r1 [review-216-compaction-engine] | a51b285d-c36d-403f-b7f1-9b8acdbd420f/gpt-6.2-sol (terminal) | 9.8 | 0.0 | - | route terminal-only |
| reviewer r2 [review-216-compaction-engine] | 411a17e1-393e-4c59-b1fa-88575db044ed/deepseek-v4.1-flash (terminal) | 4.8 | 26.9 | rework round | route changed from a51b285d-c36d-403f-b7f1-9b8acdbd420f/gpt-6.2-sol to 411a17e1-393e-4c59-b1fa-88575db044ed/deepseek-v4.1-flash; route terminal-only |

Estimate vs actual: time 300m vs 125m wall; lines 800 vs 3357; weight 5 vs -; review rounds 2
