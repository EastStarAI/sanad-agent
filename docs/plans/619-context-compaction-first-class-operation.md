---
title: "Plan 619: Make Context Compaction a First-Class, Controllable Engine Operation"
description: "Introduce one shared engine-level operation lifecycle for tools and compaction, add a cancelled terminal state and cancellation path, and remove compaction-specific client special-casing."
status: "pending"
current_gate: "Ready for 619a"
priority: "high"
depends_on: "Plan 53 durable context compaction (completed); Task 119 manual compaction timeout feedback (completed)"
related_to: "docs/technical/context_compaction.md; docs/technical/communication_protocols.md; client/lib/features/conversations/AGENTS.md; docs/qa_maintenance/context_compaction_qa.md"
issue: "https://github.com/EastStarAI/sanad-agent/issues/619"
---

# Plan 619: Context Compaction as a First-Class Engine Operation

## 1. Goal and scope boundaries

Context compaction is first-class in persistence (its own table, id, events, and
state machine) but not in execution: it runs outside the `session_work_items` /
`ActiveRun` pipeline. An idle manual `/compact` therefore leaves the session
execution snapshot `idle`, the client offers no Stop, and there is no compaction
cancellation path at all. Tools, by contrast, share one execution lifecycle and
the client projects their active state and Stop generically.

This plan defines one shared engine-level **operation** lifecycle that tools and
compaction both realise: identity, active state, cancellation, terminal outcomes
including a **cancelled** state, durable record, and client projection. Compaction
does **not** become a model-invocable tool.

### Evidence from the design study (relative paths)

- Manual admission sets only an in-memory barrier and awaits `runCompaction`; it
  creates no work item or `ActiveRun` (`agent/lib/interfaces/runtime/session_compact_admission.dart:140-183`,
  `agent/lib/interfaces/runtime/session_run_orchestrator.dart:600-612`).
- The execution snapshot is computed from active/queued work items; with none it
  is `idle` (`agent/lib/evolution/db/runtime/session_execution_state_coordinator.dart:1106-1161`).
- The client derives active state and Stop from `SessionExecutionSnapshot`
  (`client/lib/features/conversations/domain/models/session_execution_snapshot.dart:139-153`,
  `client/lib/features/conversations/presentation/widgets/conversation_input/composer_send_stop_button.dart:96-107`).
- Compaction has no cancellation command, no coordinator flag, and no cancelled
  status or failure reason; only `started → completed | failed`
  (`agent/lib/engine/compaction/compaction_enums.dart:11-56`,
  `agent/lib/engine/runtime/compaction_coordinator.dart:218-230`).
- Tools use `tool_use`/`tool_result` with run/turn/model-step/tool-call identity;
  compaction uses separate `context_compaction.*` system events
  (`agent/lib/interfaces/runtime/turn_event_publisher.dart:42-119`,
  `agent/lib/interfaces/runtime/compaction_lifecycle_broadcaster.dart:15-72`).
- Compaction-specific client handling today includes delayed/pending notices,
  failure toasts, late-result settlement, a separate lifecycle enum and merge
  rank, dedicated failure formatting, and toasts
  (`client/lib/features/conversations/data/transport/conversation_commands.dart:399-437,813-866`,
  `client/lib/features/conversations/presentation/widgets/conversation_input_panel.dart:370-427`,
  `client/lib/features/conversations/domain/models/compaction_event_snapshot.dart:3-13,195-279`).

## 2. Locked decisions

The owner decided and locked the following; do not re-litigate them.

1. **Shared engine-level operation abstraction (option 2).** Tools and compaction
   must realise **one** execution lifecycle: active state, cancellation, events,
   terminal outcomes, durable record, client projection. Compaction must **not**
   become a model-invocable tool.
2. **Compaction keeps exactly two differences:** (i) its **visual
   representation** stays the current one (the "Context compacting" tile) rather
   than a tool tile; (ii) its **origin** is a UI command (`/compact`) or an
   engine threshold — it is not model-emitted.
3. **Client de-specialization.** Remove every compaction-specific client
   behaviour: the delayed-compaction toast, the failure toast, pending notices,
   any bespoke awaiting of a compaction result, any separate status handling.
   Once the lifecycle is shared, the conversation's active state and the Stop
   affordance must come from the shared operation state automatically — not from
   compaction-specific code.
4. **Stop inside an automatic compaction cancels the whole turn** (exactly like
   stopping a tool). A manual compaction's Stop cancels the compaction.
5. **Queued messages are cancelled on Stop**, as they are today for a turn —
   compaction must not change that behaviour.

## 3. Out of scope

- Model-invocable compaction or any change to the model tool catalog.
- Compaction threshold, target-ratio, summary prompt, summarisation, or token
  estimation changes.
- Unrelated tool behaviour, permission policy, or MCP/skill catalogs.
- Redesigning compaction metrics, history projection, or atomic boundary
  semantics beyond adding the cancelled terminal outcome.

## 4. Shared operation contract (summary)

- **Kind/origin:** `OperationKind { tool, compaction }`,
  `OperationOrigin { modelToolCall, uiCommand, engineThreshold }`.
- **State:** `running → completed | failed | cancelled`; no terminal regression;
  same-status enrichment keeps identity.
- **Identity:** stable `operationId`, `sessionId`, `kind`, `origin`, optional
  run/turn/model-step/generation/work-item owner fields, optional tool-specific
  (`toolCallId`, `toolName`) or compaction-specific (`compactionId`,
  `compactionTrigger`) fields.
- **Events:** engine-internal `OperationLifecycleEvent`; wire keeps existing names
  (`tool_use`/`tool_result`, `context_compaction.started|completed|failed`) and adds
  `context_compaction.cancelled`, plus an additive `operation` envelope.
- **Durable record:** tool adapter over existing messages/checkpoints; compaction
  extends `session_compaction_operations` with `cancelled` and owner columns.
- **Active state:** `SessionExecutionSnapshot` gains optional operation identity;
  precedence is active work item → active operation → queued → idle, recomputed
  in the same transaction as operation claim/terminal transitions.
- **Cancellation:** one engine runtime entry point invoked by
  `SessionStopCoordinator.requestStop`; a live run's operation cancels the whole
  turn, a standalone operation cancels itself with a terminal `cancelled` outcome.

## 5. Task map

| Task | Depends on | Role |
|---|---|---|
| [619a — engine operation contract, cancellation, schema](docs/plans/tasks/619a-engine-operation-contract-and-cancellation.md) | none | shared types, cancelled state, cancellation entry point, migration |
| [619b — session active state, Stop, queue, protocol](docs/plans/tasks/619b-session-state-stop-queue-and-protocol.md) | 619a | **integration gate**: daemon active state/Stop/queue and wire cancelled event |
| [619c — client de-specialization](docs/plans/tasks/619c-client-de-specialization.md) | 619b | delete compaction-specific client behaviour; shared lifecycle, Stop, kept tile |
| [619d — documentation and live verification](docs/plans/tasks/619d-documentation-and-live-verification.md) | 619b, 619c | docs, QA runbook, daemon-backed E2E |

### Phase order and integration gate

- Order: **619a → 619b → 619c → 619d**.
- **619b is the integration gate.** It must not merge before the protocol changes
  (`context_compaction.cancelled` and the additive operation envelope with
  backwards compatibility) are in place in the same task, and it must not leave
  the client dependent on removed compaction-only responses. 619c must land with
  or after 619b; a daemon-only cancellation that the client reports through old
  toasts is not an acceptable merged state.
- 619a introduces the shared contract additively so existing paths keep working
  until 619b switches them.

## 6. Verification approach

- Static analysis with FVM for `agent/` and `client/`; focused unit/widget tests
  per task; full fast suite for the shared engine and protocol surfaces.
- Real daemon-backed E2E in 619d for manual compaction active state and Stop,
  automatic compaction Stop cancelling the turn, queued-message cancellation,
  cancelled terminal tile, restart recovery, and schema migration.
- Migration compatibility and old/new protocol skew are tested at the owning
  boundary; the model tool list is asserted unchanged by the tool-schema surface.
- No guarantee is claimed from code inspection alone; every acceptance item names
  an observable, testable outcome.

## 7. Acceptance criteria (global)

- [ ] During a manual compaction on an idle conversation the conversation shows
      active state and a Stop control.
- [ ] A cancelled compaction is a distinct terminal outcome, leaving the previous
      context intact.
- [ ] Stop during an automatic compaction cancels the whole turn.
- [ ] Queued messages are cancelled on Stop.
- [ ] No compaction-specific toasts or pending notices exist in the client.
- [ ] The compaction tile keeps its current shape.
- [ ] The model's tool list is unchanged.

## 8. Status

Planning delivered by PR linked to issue #619. Implementation has not started.
