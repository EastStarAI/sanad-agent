---
title: "619a: Engine cancelled terminal, Stop fence, scope through every compaction path, and CHECK-rebuild migration"
status: "planned"
current_gate: "Not started"
remaining_estimate: "100%"
priority: "high"
parent_plan: docs/plans/619-context-compaction-first-class-operation.md
depends_on: "none (starts on the plan branch)"
base_branch: plan/619-compaction-first-class-operation
merge_into: plan/619-compaction-first-class-operation
size: M
weight: 5
estimate_time: "4h"
estimate_lines: 650
estimate_rationale: "M by files touched, weight 5 by data-safety and concurrency risk (migration rebuild plus a terminal-write race proven with a second connection). Lines cover about 210 production lines (status and outcome, cancelStarted fence, scope plumbing and classification, schema rebuild) and about 440 test lines (race orders, migration fixtures, scope inheritance)."
---

# 619a — Engine Cancelled Terminal, Stop Fence, Scope, Migration

## Goal

Make a compaction able to end as `cancelled` through the existing engine owners,
prove that Stop and activation cannot both commit, carry the owning
`RunCancellationScope` through every compaction provider path, and widen the
persisted status CHECK by a transactional table rebuild that preserves every
existing column, constraint and index.

## Locked decisions and scope

- Extend the existing `CompactionStatus` with `cancelled`; do not add a second
  lifecycle enum. A cancelled outcome has no failure reason and no candidate.
- The terminal fence is the database write, not the wall-clock Stop click:
  `cancelStarted` mirrors `completeStarted` in one synchronous SQLite
  transaction with `WHERE compaction_id = ? AND status = 'started'`. Activation
  also keeps owner validity and existing revision fences.
- Emit only committed outcomes. A failed or late write never emits a second
  terminal, and a cancelled acknowledgement is never sent for a failed write.
- Manual compaction owns a `RunCancellationScope` with `workItemId: null` and
  `generation: 0`; automatic and overflow compaction borrow the current
  `ActiveRun` scope. It travels in the existing
  `LLMRequestOptions.cancellationScope` through provider admission, transport
  and every full, chunk and reduction attempt. The Stop chain that invalidates
  it is 619b1's; this task creates and carries the scope and proves it reaches
  every provider path. Reuse `SessionStopCoordinator.requestStop`; no second
  cancel API.
- Typed cancellation propagates through broad catches without opening the
  circuit breaker, raising a failure notice, or invoking failed-turn closure.
- Migration is an idempotent transactional table rebuild inside
  `CompactionSchema`; no `user_version`, no owner columns, no historical
  backfill.
- No operation envelope, identity DTO, repository adapter, threshold or
  summarisation change.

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
- `agent/lib/engine/runtime/compaction_coordinator.dart:222-423` — claim,
  passes, activation, terminal emission.
- `agent/lib/engine/context/context_compaction_engine.dart:865-870,1480-1485` —
  the two `summarizeProvider` call sites; broad catches follow each.
- `agent/lib/engine/context/compaction_summarizer.dart:104-137` — the separately
  built turn adapter used by the summary.
- `agent/lib/engine/runtime/compaction_request_factory.dart:152-216` — options
  construction; preserves a valid base cancellation scope.
- `agent/lib/engine/agent_runner.dart:1542-1562,1615-1619` and
  `agent/lib/engine/runtime/runner_compaction_orchestrator.dart:540-603`,
  `agent/lib/engine/runtime/runner_recovery_coordinator.dart:535-578` —
  automatic and overflow requests.
- `agent/lib/engine/adapters/llm_request_options.dart:18-52` and
  `agent/lib/engine/adapters/provider_request_transport.dart:12-75` — the scope
  field and the transport that already honours it.
- `agent/lib/evolution/db/schema/compaction_schema.dart:26-141` — table,
  additive columns, both partial indexes.
- `agent/lib/evolution/db/schema/attachments_schema.dart:59-101` — the existing
  transactional rebuild precedent; `schema_migration_support.dart` owns
  `tableExists`, `columnExists` and `isBusyOrLocked`.
- `agent/lib/evolution/db/agent_state_database.dart:219-260,326-343` — the
  synchronous transaction boundary and the pinned schema order.

## Gates

Each gate is one commit. Write the named tests first and confirm they fail for
the expected reason before implementing.

### G1 — Cancelled terminal status and outcome

- [ ] **Red:** extend `agent/test/engine/compaction_types_test.dart` and
      `agent/test/evolution/compaction_operation_record_test.dart`: a cancelled
      outcome is terminal, has no failure reason and no candidate, and a
      cancelled record forbids summary, projection metrics and failure reason.
      They fail because `CompactionStatus.cancelled` does not exist.
- [ ] **Implement:** add `cancelled` to `CompactionStatus` (`isTerminal`
      includes it), add `CompactionOutcome.cancelled`, and extend the outcome
      assertions so only `failed` requires a failure reason and only
      `completed` requires a candidate.
- [ ] **Green:** both files pass, plus
      `agent/test/engine/runtime/compaction_coordinator_test.dart` unchanged.
- [ ] **Commit:** `feat(619a): add the cancelled compaction terminal`.

### G2 — Stop and activation cannot both commit

- [ ] **Red:** extend
      `agent/test/evolution/compaction_boundary_repository_test.dart` with a
      second-connection test for both orders: cancel commits first → activation
      returns `staleOperation`, no summary, no metrics, no projection bump and
      the prior boundary stays active; completion commits first → cancel
      updates 0 rows and emits no second terminal. Add a late-response case and
      a failed cancel write case (never acknowledge cancelled). Extend
      `agent/test/evolution/compaction_activation_service_test.dart` that a
      failed terminal write publishes nothing. They fail because `cancelStarted`
      does not exist and `_failClaimed` emits after an unchecked write.
- [ ] **Implement:** add `CompactionBoundaryRepository.cancelStarted` with the
      same synchronous transaction and `WHERE ... status = 'started'` guard as
      `completeStarted`; make `CompactionActivationService` and
      `CompactionCoordinator` emit only from the returned terminal outcome
      (`staleOperation` emits nothing), and map a committed cancelled write to a
      cancelled event and outcome. Never hold a transaction across provider
      I/O.
- [ ] **Green:** the two files above pass, plus
      `agent/test/evolution/compaction_rewind_supersession_repository_test.dart`
      and `agent/test/evolution/compaction_restart_persistence_test.dart`.
- [ ] **Commit:** `fix(619a): fence Stop against compaction activation`.

### G3 — Scope through every compaction path

- [ ] **Red:** extend
      `agent/test/engine/runtime/compaction_request_options_preservation_test.dart`,
      `agent/test/engine/context_compaction_engine_test.dart`,
      `agent/test/engine/provider_backed_compaction_test.dart`,
      `agent/test/engine/run_cancellation_scope_test.dart` and
      `agent/test/interfaces/runtime/compaction_failure_containment_test.dart`:
      manual compaction owns its own scope (null work item, generation 0);
      automatic and overflow inherit the active run scope; the scope reaches
      every full, chunk and reduction attempt; a cancelled scope before claim
      writes no compaction row; after claim it terminalizes as cancelled; a late
      provider response cannot activate a boundary after cancellation; no
      breaker open, failure notice or failed-turn closure is produced. They fail
      because manual compaction passes no scope and the compaction catches
      classify cancellation as a summary failure.
- [ ] **Implement:** create the manual scope in the admission owner and pass it
      through `CompactionRequestFactory` as the base options; keep the existing
      ActiveRun inheritance for automatic and overflow. Add scope checks before
      claim, before each pass, before activation and before ordinary
      dispatch/retry, and classify `ProviderRequestCancelledException` before
      every broad catch in the coordinator, engine and runner paths so it
      rethrows as cancellation rather than a failure.
- [ ] **Green:** the five files pass, plus
      `agent/test/engine/runtime/compaction_coordinator_test.dart` and
      `agent/test/engine/runtime/compaction_overflow_recovery_test.dart`.
- [ ] **Commit:** `feat(619a): carry one cancellation scope through compaction`.

### G4 — Status CHECK rebuild migration

- [ ] **Red:** extend
      `agent/test/evolution/agent_state_schema_snapshot_test.dart` and add the
      migration cases to `agent/test/evolution/compaction_boundary_repository_test.dart`:
      a legacy table without `cancelled` and a current table both migrate;
      every column, default, FK cascade, the source/tail CHECK, both partial
      indexes and `superseded_by_turn_id` survive; a forced rebuild failure
      rolls back and leaves the old table readable; reopen is idempotent; the
      unique-started invariant still rejects a second started row; history,
      fork and rewind queries return the same rows; completed-boundary
      eligibility is unchanged. They fail because the status CHECK rejects
      `cancelled`.
- [ ] **Implement:** in `CompactionSchema.apply`, detect from `sqlite_master`
      whether the status CHECK already accepts `cancelled`; if not, rebuild in
      one `BEGIN IMMEDIATE` transaction: create the current table shape with the
      widened CHECK, copy every current column by name, drop the old table,
      rename, and recreate both partial indexes. Preserve busy-retry
      classification. Update `CompactionOperationCodec` and every status switch
      for `cancelled`.
- [ ] **Green:** the migration cases pass, and
      `agent/test/evolution/compaction_restart_persistence_test.dart` and
      `agent/test/interfaces/compaction_history_parity_test.dart` stay green.
- [ ] **Commit:** `feat(619a): widen the compaction status CHECK by rebuild`.

### G5 — Documentation and verification

- [ ] Update `docs/technical/context_compaction.md` for the cancelled outcome,
      the terminal fence, scope ownership and the migration/downgrade limit.
- [ ] `fvm dart analyze` in `agent/` passes (bounded output, exit status kept).
- [ ] Run the focused files above through `sanad-dev test -- <file>...` from
      `agent/`, then the guard suite for the changed owners.
- [ ] **Commit:** `docs(619a): record the cancelled terminal and migration`.

## Acceptance criteria

- [ ] A compaction can end `cancelled`, distinct from `failed` and `completed`,
      with no new boundary, summary or projection revision.
- [ ] Cancel and activation cannot both commit; the loser is rejected by the
      started-row guard and emits nothing.
- [ ] A late provider response never activates after cancellation.
- [ ] Manual compaction uses its own scope; automatic and overflow use the
      active run scope; every provider attempt receives one.
- [ ] Cancellation never opens the breaker, shows a failure notice, or closes
      the turn as failed.
- [ ] Existing rows survive migration with identical fields, and an older Agent
      binary is documented as unable to read cancelled rows (no in-place
      downgrade).
- [ ] The model tool list is unchanged.

## Definition of Done

- [ ] Analyzer and the focused tests named above pass; the owning guard suite
      passes.
- [ ] `docs/technical/context_compaction.md` updated; any owning `AGENTS.md`
      contract updated only if a durable law changed.
- [ ] Size ratchet passes; no source, test, CI or unrelated change outside this
      task.
- [ ] Committed on the task branch, merged into the plan branch after review;
      no runtime restarted or switched (live acceptance is 619d).
- [ ] Task frontmatter status/gate updated and the task file remains in
      `docs/plans/tasks/` until the plan lands.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---|---|---|---|

Estimate vs actual: time -; lines -; weight -; review rounds -
