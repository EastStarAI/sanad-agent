---
title: "Plan 619: Make Context Compaction a First-Class, Controllable Engine Operation"
description: "Give compaction the same active state, Stop and terminal outcomes as tools across the existing owners, add a cancelled outcome, and remove compaction-specific client handling without a second lifecycle."
status: "pending"
current_gate: "Ready for 619a"
priority: "high"
depends_on: "Plan 53 durable context compaction (completed); Task 119 manual compaction timeout feedback (completed); #63 failed-turn behaviour and #212 promote-after-wait (land before 619b1)"
related_to: "docs/technical/context_compaction.md; docs/technical/communication_protocols.md; client/lib/features/conversations/AGENTS.md; docs/qa_maintenance/context_compaction_qa.md"
issue: "https://github.com/EastStarAI/sanad-agent/issues/619"
---

# Plan 619: Context Compaction as a First-Class Engine Operation

## 1. Goal and scope boundaries

Compaction is first-class in persistence (its own table, id, events and state
machine) but not in execution: it runs outside the `session_work_items` /
`ActiveRun` pipeline, so an idle manual `/compact` leaves the snapshot `idle`,
the Client offers no Stop, and there is no cancellation path. Tools share one
execution lifecycle and the Client projects their active state generically.

This plan gives compaction the **same lifecycle rule** as tools across the
owners that already exist: one active-state authority, one Stop entry point,
common terminal outcomes including **cancelled**, and one Client reducer. It
adds no parallel operation architecture, and compaction does **not** become a
model-invocable tool.

### Evidence at the current head (repository-relative)

- Manual admission checks an in-memory barrier, then awaits preparation and
  `runCompaction`, creating no work item or `ActiveRun`
  (`agent/lib/interfaces/runtime/session_compact_admission.dart:44-114,140-183`).
- The snapshot is computed from work items only, and the Client derives Stop
  from it (`agent/lib/evolution/db/runtime/session_execution_state_coordinator.dart:927-968`,
  `client/lib/features/conversations/domain/models/session_execution_snapshot.dart:141-153`).
- Compaction has no cancelled status, and its terminal writes are not Stop-aware
  (`agent/lib/engine/compaction/compaction_enums.dart:11-19`,
  `agent/lib/evolution/db/compaction_boundary_repository.dart:123-179,584-684`).
- The Client still special-cases compaction: pending/late settlement and toasts
  (`client/lib/features/conversations/data/transport/conversation_commands.dart:452-490,885-938`),
  a separate lifecycle rank (`client/lib/features/conversations/domain/stores/conversation_state.dart:586-606`).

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

## 3. Closed by the coordinator 2026-12-22

1. CRITIC.md findings **B1–B6** and **W1–W4** are accepted with their replacement
   text; the Antigravity report is folded in where it agrees (its CHECK-rebuild
   finding is B6, its old-Client parser finding is B4). Every cited line was
   re-verified at head; corrected references live in the owning task file, and
   real disagreements are recorded in the writer report.
2. **Smaller design (W1).** One lifecycle rule across the existing owners,
   without the operation envelope, identity DTO, repository adapters, owner
   columns or a second enum. The owner's "one shared lifecycle" is met by
   behaviour: the same active state, Stop, terminal outcomes and Client reducer
   for tools and compaction.
3. **Wire (B4 wins over the Antigravity finding 2).** A cancelled compaction
   travels as the legacy `context_compaction.failed` event with the additive
   `operation_status: cancelled`, so an old Client never shows an endless
   spinner. No `context_compaction.cancelled` event type is added.
4. **`sanad` CLI.** The compact command keeps telling its caller the final
   outcome, read from the lifecycle event of the same compaction id. It stays
   small because the CLI client already owns a broadcast event stream and a
   bounded correlated settlement precedent (`_steerAckFor`): one helper and its
   tests, not a new protocol.
5. Decision 5 of the brief (fold the four task files into one) is **withdrawn**
   by the owner. Plan 619 stays a plan with separate tasks, each branched from
   and merged into the plan branch; `main` receives only the finished plan
   branch. A second owner correction requires every task to weigh below 8, so
   619b (admission, Stop, queue, snapshot, restart, wire form, CLI) is split
   into 619b1 and 619b2.
6. Every gate names its tests. The delivery gate (619d) runs every agent test
   file and the Client suites once, in parallel groups.

## 4. Shared lifecycle rule (summary)

No new table, DTO, enum or event envelope; the lifecycle is a rule over existing
owners. Tools keep their canonical messages/checkpoints and turn/run ownership;
compaction keeps its row and gains one live in-memory owner reservation.
`SessionExecutionSnapshot` stays the only active-state authority (active work
item → active manual owner → queued → idle, `stopping` preserved until Stop
settles). `SessionStopCoordinator.requestStop` stays the only Stop entry and
invalidates the owning `RunCancellationScope` synchronously: a turn-owned
compaction cancels the turn, a standalone one cancels itself, captured queued
work is cancelled, later Sends survive and one FIFO drain follows.

Terminal outcomes are `completed | failed | cancelled` on the existing
`CompactionStatus` (tools keep `done | error | cancelled`); a cancelled
compaction writes no summary, metrics, failure reason or projection bump and
keeps the prior boundary. Existing event names stay: cancelled is
`context_compaction.failed` with legacy `status: failed` plus
`operation_status: cancelled`, the same `compaction_id`, in live events and
history. The new Client normalizes it to cancelled before decoding, an old
Client renders a terminal failed tile, and tool and compaction rows share one
`CanonicalEvent`/`EventStatus` reducer while the compaction tile and the
completed-only usage checkpoint stay.

## 5. Out of scope

- Model-invocable compaction or any change to the model tool catalog.
- Compaction threshold, target-ratio, summary prompt, summarisation, or token
  estimation changes.
- Unrelated tool behaviour, permission policy, or MCP/skill catalogs.
- Redesigning compaction metrics, history projection, or atomic boundary
  semantics beyond the cancelled terminal.
- In-place downgrade of an Agent binary after the schema accepts `cancelled`.

## 6. Task map

Each task is one write and review cycle on its own branch cut from the plan
branch and merged back into it; its frontmatter carries size, weight, time,
lines and rationale. Order: **619a → 619b1 → 619b2 → 619c → 619d**. 619b1 starts
only after #63 and #212 have landed in the plan branch.

| Task | Scope |
|---|---|
| [619a](tasks/619a-engine-cancelled-terminal-scope-and-migration.md) | Engine and database: cancelled terminal, Stop fence, scope through every compaction path, CHECK-rebuild migration |
| [619b1](tasks/619b1-session-admission-stop-queue-and-restart.md) | Session: admission reservation, Stop, queue capture, snapshot authority, restart sweep, controlled drain |
| [619b2](tasks/619b2-wire-form-and-cli-settlement.md) | Wire form (contract owner): legacy failed projection + `operation_status`, history parity, CLI settlement |
| [619c](tasks/619c-client-reducer-and-de-specialization.md) | Client (contract consumer): normalization, one reducer, remove toasts/notices/late settlement, kept tile |
| [619d](tasks/619d-documentation-qa-and-live-acceptance.md) | Docs, QA runbook, full delivery gate, live acceptance on a Test Home before landing |

**Contract ownership (D57):** 619b2 owns the wire form and publishes
`agent/test/fixtures/compaction_wire_contract.json` from the real Agent
producer; 619c decodes that fixture with the real Client mapper. Neither side
hand-writes it.

## 7. Verification approach

Per task: the owning analyzer plus the focused tests named in its gates, run
through `sanad-dev test`. 619d runs the full delivery gate and then real-daemon
live acceptance on a Test Home of the merged plan branch before it lands.
Migration, protocol skew and the terminal race are tested at the owning
boundary; the model tool list is asserted unchanged.

## 8. Acceptance criteria (global)

- [ ] During a manual compaction on an idle conversation the conversation shows
      active state and a Stop control.
- [ ] A cancelled compaction is a distinct terminal outcome, leaves the previous
      context intact, and never emits a second terminal.
- [ ] Stop during an automatic compaction cancels the whole turn.
- [ ] Queued messages captured by Stop are cancelled; later Sends survive.
- [ ] No compaction-specific toasts or pending notices exist in the client.
- [ ] The compaction tile keeps its current shape.
- [ ] The model's tool list is unchanged.
- [ ] An old Client renders a cancelled compaction as a terminal failed tile.

## 9. Status

Planning delivered by PR linked to issue #619. Implementation has not started;
619a is the first task.
