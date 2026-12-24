---
title: "771: Keep a moved card answerable and reachable"
description: "Fix the live card defects from rows A7/A10/A11/A14: a card owned by a live background task survives every implicit clear, the Background tasks row opens it (phone: sheet first), and the tool-row x disappears once its task settles."
status: done
current_gate: R3
remaining_estimate: "2 deferred follow-ups"
base_branch: plan/252-background-tools
merge_into: plan/252-background-tools
size_class: M
weight: 3
estimate_time: "3-5 h"
estimate_rationale: "Four Client surfaces with one shared rule, each with a red test. Size M: no new owner, no protocol change, no Agent file. Weight 3: the card lifecycle is the risky part, but the Agent's atomic claim and the existing resolution event stay the authority, so a wrong Client guess can only hide or keep one card, never execute a tool twice."
estimate_lines: 350
---

# 771 - Keep a moved card answerable and reachable

## Goal

A waiting permission, question or secret card whose call moved to the background
stays answerable for as long as the Agent says the task waits: live, after a
reload, after a reconnect, and on a second device. The Background tasks row of
that task leads to the card, and the tool row's x disappears once the task
settles.
Evidence: `live-276-background-agent` rows A7, A10, A11, A14 and its Product
defects 1 and 3.

## Root causes (file:line)

1. **A card the Agent still owns is dropped by an implicit clear.** The pending
   registry has no notion of a card owned by a live background task, so
   `PendingSuspendedRequestRegistry.reconcileSnapshot`
   (`client/lib/features/conversations/domain/stores/pending_suspended_request_registry.dart:87`)
   keeps only the ids a complete snapshot names, and
   `DeviceConversationStore.hydrateSessionState`
   (`client/lib/features/conversations/domain/stores/device_conversation_store.dart:826`)
   treats the Agent's list as exhaustive. The turn-terminal clear
   (`client/lib/features/conversations/data/transport/conversation_event_handler.dart:388`)
   has the same blind spot when the event names no permission request.
   A10: card `permission-1798031717247169` created 13:15:17Z, its call moved
   13:15:47Z, a `session_history` reconcile followed at 13:15:47Z and a final
   answer at 13:15:49Z; no `tool_permission_resolved` was ever emitted and the
   task stayed `awaiting_user`, yet the card left the conversation. A14's card
   survived 35 minutes only because no such clear followed it.
2. **The waiting row leads nowhere.**
   `client/lib/features/right_panel/presentation/tabs/background_tasks_tab.dart:115`
   is the only tap target of a task row and it only toggles the details; no
   `onOpenCard` path exists in the tab, its host, or the tab registry.
3. **The x outlives its task.**
   `client/lib/features/conversations/presentation/widgets/tools/background_tool_controls.dart:116`
   returns early only when the call is not running, the task is not running,
   *and* the panel entry is unreachable. With a reachable panel the x at line
   165 renders on a delivered task, contrary to the same file's own contract
   ("the x appears while the call runs and while its background task is still
   running").
4. **Late answer and denial are unreachable, not unsendable.** The answer path
   (`SessionInterventionCoordinator.respondToSuspendedRequest`) already sends
   one response per card and the Agent's claim is atomic (`already_resolved`
   for the loser), so the fix is reaching the card, not a new send path.

## Locked scope and ownership

- Client only except the one additive read in R1.2 (an Agent list field; the
  singleton stays for old Clients). No new command, no runtime start.
- The Agent's `tool_permission_resolved` event stays the only explicit end of a
  card; a task's durable state stays the only proof that a wait continues.
- Do not touch write-772's files (`direct_execution_backend.dart`,
  `tool_background_registry.dart`, `background_task_restart_reconciler.dart`);
  no overlap is needed for this task.
- The composer stays usable and the card never hides it.

## Review round 1 (CHANGES REQUIRED)

The four blocking findings of
`review-771-background-card-answer/review.md`, each with its root cause:

1. **Fresh authority decides.** `conversation_history_commands.dart:118`
   reconciles pending cards before applying the fresh history, so
   `device_conversation_store.dart:840` protects a card from the old timeline;
   and a live result only settles the row (`conversation_state.dart:333`),
   leaving the card to a later manual hydration.
2. **Every waiting card reaches a fresh Client with its payload.**
   `session_runtime_projection.dart:79-103` sends one payload plus ids;
   `pending_suspended_request_registry.dart:90-97` keeps only ids it holds a
   payload for, so a second device cannot answer the other waits.
3. **The row leads to exactly its own card.** `home_screen.dart:308` forwards
   only a call id; `pending_cards_tail.dart:61-85` drops the intent when the
   lazy tail is unmounted and scrolls to the list end, not the card.
4. **No per-task projection on every emission.**
   `background_tasks_projection.dart:136-145` runs inside the selector of
   `BackgroundTasksTabHost` on every message emission; value equality saves
   the rebuild, not the work.

Fact for R1.3: the tab projects only the presented conversation's tasks
(`SessionMessagesCubit` of the open conversation), so a row never belongs to
another session and no session-opening path is added; the reveal still carries
its session so a stale intent cannot fire in another conversation.

### R1 - Review findings

- [x] R1.1 Red test: a history answer carrying the settled task clears its card in the same pass, and a live result clears it too (the test's second manual hydration is removed). Red: both tests failed before the fix; green after (78 passed, 3.6s).
- [x] R1.1 History/status reconciliation uses the fresh payload's timeline as its authority, and a settled task ends its card in the same pass.
- [x] R1.2 Red test: a fresh Client builds and answers every waiting card of a conversation with two waits from one authoritative read. Red before the list support; green after (Client 53 passed, 3.0s; Agent 6 passed, 2.6s).
- [x] R1.2 The Agent's authoritative read carries an additive list of every waiting request payload; the singleton stays, and the Client falls back to it with an old Agent.
- [x] R1.3 Red test: a reveal requested while the lazy tail is unmounted still reaches exactly the requested card, which ends visible; the row routes by session plus request id. The new widget test was red on its visibility assertions before the tail kept the intent; green after (30 widget tests, 14.2s).
- [x] R1.3 The intent is kept until the destination mounts, then scrolls that card into view (not the list end), after sheet dismissal.
- [x] R1.4 Red counter test: an unrelated message emission does not project again; a real task or card change does. The counter showed 2 projections after a text delta before the gate; green after (selector + tab suites, 10 tests, 1s).
- [x] R1.4 The tab host projects only behind a cheap change signal.

## Gates

### G0 - Root cause

- [x] Task file names each root cause as file:line (above).

### G1 - The card survives while the task waits

- [x] A red Client test proves a complete pending-ids snapshot cannot clear a card whose task is live.
- [x] `reconcileSnapshot` and the turn-terminal clear keep a card whose call has a live `background` row.
- [x] An explicit resolution, or a settled task, still clears it. (Reopened by R1.1: a settled task was only cleared by a second manual hydration.)
- [x] Owning AGENTS.md and the technical page state the rule.

### G2 - The waiting row opens its card

- [x] A red widget test proves the waiting row opens the card (and dismisses the sheet first).
- [x] The row of an awaiting task reveals its card in the conversation. (Reopened by R1.3: it jumped to the list end, not the requested card.)
- [x] On the phone sheet the sheet closes first.
- [x] The card is highlighted so a multi-card tail is unambiguous. (Reopened by R1.3: the intent was lost when the lazy tail was unmounted.)

### G3 - The x follows the task

- [x] A red widget test proves the x is gone on a settled task while the panel entry is reachable.
- [x] The row x renders only while the call or its task runs; the panel entry keeps its own icon.

### R3 - Review round 2 repair (card 412)

- [x] R3.1 Red test: a task settled while offline, its moved row outside the fetched page, a sibling still waiting - the settled card goes and the sibling stays answerable with its payload. Red before (the retained row kept `perm-a`); green after (history reconcile 27 passed, 0s; event handler + pending cards 74 passed, 7s).
- [x] R3.1 When a read carries the complete waiting payload list, that list alone decides which cards stay (plus live arrivals newer than the read); `protectedIds` apply only to a peer without the list.
- [x] R3.2 The history answer builds the waiting list once and derives the single field and the ids from it (Agent focused 17 passed, 1s).
- [x] Fact settling the "a row must open its conversation" finding: the tab projects the open conversation's messages only (`SessionMessagesCubit`), so a row of another conversation cannot exist and no session opening is needed.

Deferred follow-ups, not this round:

- A size bound with paging for the waiting payload list (`SessionRuntimeProjection.pendingPermissionRequests`).
- A cheaper change signal than the metadata scan while the Background tasks tab is open.

### G4 - Verification and delivery

- [x] Analyzer, guards and the focused suites pass with durations.
- [x] The file is archived under `done/` with its `docs/llms.txt` line.
- [x] The report names what only a live run can prove.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | 411a17e1-393e-4c59-b1fa-88575db044ed/subq-savant-1.4-free (terminal) | 140.6 | 15.1 | rework round | 3 attempts; route terminal-only; rework round 15.1m |
| reviewer r1 [review-771-background-card-answer] | 72a58d55-61e8-427d-b780-bb1a6d9fbf11/gpt-6.2-sol (terminal) | 7.8 | 0.0 | - | route terminal-only |
| reviewer r1 [review-771-background-card-answer-r2] | 72a58d55-61e8-427d-b780-bb1a6d9fbf11/gpt-6.2-sol (terminal) | 5.6 | 0.0 | - | route terminal-only |
| reviewer r1 [review-771-background-card-answer-r3] | 72a58d55-61e8-427d-b780-bb1a6d9fbf11/gpt-6.2-sol (terminal) | 2.5 | 0.0 | - | route terminal-only |
| reviewer r1 [review-771-background-card-answer-r4] | 72a58d55-61e8-427d-b780-bb1a6d9fbf11/gpt-6.2-sol (terminal) | 1.2 | 0.0 | - | route terminal-only |

Estimate vs actual: time 300m vs 514.4m wall; lines 350 vs 1474; weight 3 vs -; review rounds 4
