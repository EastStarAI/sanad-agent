---
title: "Plan 619: Make Context Compaction a First-Class, Controllable Engine Operation"
description: "Give compaction the same active state, Stop and terminal outcomes as tools across the existing owners, add a cancelled outcome, and remove compaction-specific client handling without a second lifecycle."
status: "completed"
current_gate: "Delivered"
priority: "high"
depends_on: "Plan 53 durable context compaction (completed); Task 119 manual compaction timeout feedback (completed); #63 failed-turn behaviour and #212 promote-after-wait (619b1 syncs on them, 619a does not wait)"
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
6. **Send now during a compaction (owner, 2026-12-22).** While a compaction
   runs, a steer message appears in the conversation with its Send now button.
   Send now cancels the compaction, puts the message into the context and
   continues the conversation, like any tool.
7. **The standalone `/compact` provider-wait banner belongs to this plan
   (owner, 2026-12-22, card 226).** Card 212 removes the provider-wait banner
   for a standalone `/compact` for now (the compaction waits for the provider
   and then completes by itself); the correct banner comes with this plan.
   While a manual compaction waits for the provider, the user sees the
   **existing** wait banner; **Stop cancels that compaction**; **Change
   provider acts on that compaction's wait and never on a turn's recovery**.
   Reuse the existing notice and banner; add no new wire event or Client state
   unless the code proves it is needed, with the reason. An automatic
   compaction inside a turn needs no different rule: its wait belongs to the
   parent turn, so the existing turn banner, Stop and Change provider stay
   correct.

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
   outcome, read from the lifecycle event of the same compaction id, with one
   additive `phase: admitted` marker on new-Agent accepted replies so the CLI
   can tell an early admission from an old Agent's final reply.
5. Decision 5 of the brief (fold the four task files into one) is **withdrawn**
   by the owner. Plan 619 stays a plan with separate tasks, each branched from
   and merged into the plan branch; `main` receives only the finished plan
   branch. A second owner correction requires every task to weigh below 8.
6. Every gate names its tests. The delivery gate (619d) runs every agent test
   file and the Client suites once, in parallel groups.
7. **Round 2 accepted.** The critic's Round 2 points are applied with their
   exact rules: the wire projection lives in 619a (its enum addition must update
   every exhaustive switch in the same gate); 619a starts now without waiting
   for #63/#212; 619b1 reserves only under the session chain and prepares
   outside it; crash sweep and controlled drain are 619b1r (M/3) after 619b1 and
   before live acceptance; 619b2 is CLI settlement only; the wire contract is
   proven by one joint test from the real Agent output into the real Client
   mapper, not a generated golden; every completed task archives its own file.
8. **Round 3 accepted (owner decision 6, 2026-12-22).** Send now during a
   compaction is a first-class delivery path, not a passive queue: two new
   tasks carry it, 619b1s (session and durable handoff, L/5) and 619b1p (runner
   continuation, M/5); 619b1 exposes the stable owner identity and shared
   post-commit release/cancel seam they consume; 619b1r and 619b2 gain their
   evidence cases; 619c shows Send now on the daemon pending row, not the tile;
   and 619d is re-estimated from M/3 to M/5 for the live acceptance matrix
   without editing its first estimate.
9. **Round 4 accepted (owner decision 7, 2026-12-22, card 226).** The
   compaction-owned wait banner is restored by this plan: 619b1 owns the manual
   reservation's notice attribution and the Change provider target check,
   619b1s owns exact wait attribution for Send now, 619c proves the existing
   Client banner and actions with no new state, and 619d runs it live. No task
   weight changes; none reaches 8.
10. **Split after the G2 critic (coordinator, 2026-12-22).** 619b1's share of
   decision 9 is its own task, 619b1w, because it is its own write-and-review
   cycle. 619b1 keeps the owner, the snapshot and Stop.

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
history. The new Client normalizes it to the existing `EventStatus`, an old
Client renders a terminal failed tile, and tool and compaction rows share one
`CanonicalEvent`/`EventStatus` reducer while the compaction tile and the
completed-only usage checkpoint stay.

**Send now during compaction (decision 6)** follows the tool rule in all three
origins (preflight, overflow, manual): interrupt the old turn or the exact manual
reservation, promote every still-pending steering row in receipt order into its
own canonical root in one fresh batch ahead of ordinary FIFO, and continue the
conversation without repeating the cancelled compaction. 619a's started-row
fence decides whether the cancellation or the boundary won; the session tasks
own interruption and promotion, and the runner task owns the first-step
continuation.

**Standalone `/compact` provider wait (decision 7).** A manual compaction's
wait is compaction-owned: the existing notice names the reservation, the
existing banner offers Stop and Change provider, and both actions resolve their
target from that owner, not from the session. An automatic compaction inside a
turn keeps #212's parent owner, so its wait is the turn's and the turn banner's
Stop and Change provider remain correct.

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
lines and rationale, and its final gate archives its own file.

| Task | Scope | Depends on |
|---|---|---|
| [619a](tasks/619a-engine-cancelled-terminal-wire-scope-and-migration.md) | Engine and database: cancelled terminal, legacy wire projection + parity, Stop fence, scope through every path, CHECK rebuild | none |
| [619b1](tasks/619b1-session-reservation-stop-queue-and-snapshot.md) | Session: reservation-only chain, stable owner identity, shared post-commit release/cancel seam, Stop, queue capture, snapshot authority | 619a, #63, #212 |
| [619b1w](tasks/619b1w-manual-compaction-wait-banner.md) | Session: provider-wait banner of a manual compaction, Stop and Change provider on its exact owner | 619b1 |
| [619b1s](tasks/619b1s-session-send-now-and-durable-handoff.md) | Session: three-case Send now admission, interruption and durable promotion, manual click and passive handoff | 619b1 |
| [619b1p](tasks/619b1p-runner-continuation.md) | Runner: promoted-batch marker, first-step continuation, no compaction bounce, hard overflow, in-turn no-click delivery | 619b1s |
| [619b1r](tasks/619b1r-crash-sweep-and-controlled-drain.md) | Restart: stale snapshot repair, pending-row reconciliation, controlled drain and Stop-all accounting | 619b1s |
| [619b2](tasks/619b2-cli-admission-and-settlement.md) | CLI: legacy rejection tokens, `phase: admitted`, correlated settlement, Send now settles the compact id | 619b1 |
| [619c](tasks/619c-client-reducer-and-de-specialization.md) | Client: normalize to `EventStatus`, one reducer, remove the lifecycle enum/rank/result DTO/toasts, kept tile, Send now on the pending row | 619a |
| [619d](tasks/619d-documentation-qa-and-live-acceptance.md) | QA runbook, full delivery gate, Send now live acceptance matrix with both skew directions, Test Home before landing | 619a–619c |

**Start order:** 619a now. 619b1 after 619a and after #63/#212 are in `main`.
619b1s after 619b1; 619b1w after 619b1, before 619d; 619b1p after 619b1s. 619b2 can run beside 619b1s and
619b1p; 619b1r runs its restart evidence with the 619b1s changes, beside
619b1p. 619c may run beside the session tasks once 619a's wire projection is on
the plan branch. 619d last, before the plan lands; its weight is re-estimated
from 3 to 5 in its frontmatter without editing the first estimate.

**Contract ownership (D57):** 619a owns the wire form. 619c is the consumer.
One joint test runs the real Agent live/history output into the real Client
mapper; no generated golden, checked-in fixture or workspace loader is added
unless that test demonstrably needs a persisted artifact.

## 7. Verification approach

Per task: the owning analyzer plus the focused tests named in its gates, run
through `sanad-dev test`. 619d ran real-daemon live acceptance on a Test Home of
the merged plan branch before it lands, with both skew directions named; the
whole suites run once on GitHub with the plan's pull request (card 234).
Migration, protocol skew and the terminal race are tested at the owning
boundary; the model tool list is unchanged (no named catalog assertion yet).

## 8. Acceptance criteria (global)

- [x] While a compaction runs, a steer message appears in the conversation with
      its Send now button. Send now cancels the compaction, puts the message into
      the context and continues the conversation, like any tool.
      Evidence: 222d rows 1 and 3 live; daemon E2E F.53.12.
- [x] While a manual compaction waits for the provider, the existing wait banner
      is shown; Stop cancels that compaction; Change provider acts only on that
      compaction's wait, never on a turn's recovery, and a mismatched or stale
      banner action changes nothing.
      Evidence: test-proven, not live: `compaction_queue_integration_test.dart`
      (manual compaction provider wait) and `sanad_bridge_provider_test.dart`.
- [x] During a manual compaction on an idle conversation the conversation shows
      active state and a Stop control.
      Evidence: 222c row 2 live (cancelled tile, idle, context kept).
- [x] A cancelled compaction is a distinct terminal outcome, leaves the previous
      context intact, and never emits a second terminal.
      Evidence: 222c row 2 live; `compaction_types_test.dart` and
      `compaction_coordinator_test.dart` (cancelled scope and late summary).
- [x] Stop during an automatic compaction cancels the whole turn.
      Evidence: `pending_steer_send_now_test.dart` "Stop during preflight
      cancels the whole turn without another dispatch".
- [x] Queued messages captured by Stop are cancelled; later Sends survive.
      Evidence: 222d rows 2 and 4 live (queued row captured by Stop; one drain).
- [x] No compaction-specific toasts or pending notices exist in the new client.
      Evidence: `compact_command_dispatch_test.dart` and
      `device_conversation_commands_test.dart` (test, not live).
- [x] The compaction tile keeps its current shape.
      Evidence: `compaction_event_tile_test.dart`; live tiles in 222c/222d.
- [x] The model's tool list is unchanged.
      Evidence: `git diff --stat main...HEAD -- agent/lib/tool agent/lib/capabilities`
      is empty and no `ToolSchema(` or `registerTool(` line is added or removed
      in `agent/lib`.
- [x] An old Client renders a cancelled compaction as a terminal failed tile.
      Evidence: `compaction_wire_handoff_test.dart` (legacy status keeps the
      failed tile; test-proven, not live).

## 9. Status

Every task 619a–619d is delivered on the plan branch. The plan is complete and
lands on local `main`; it reaches GitHub in a batch pull request (card 234).
