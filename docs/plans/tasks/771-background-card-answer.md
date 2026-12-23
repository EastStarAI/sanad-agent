---
title: "771: Keep a moved card answerable and reachable"
description: "Fix the live card defects from rows A7/A10/A11/A14: a card owned by a live background task survives every implicit clear, the Background tasks row opens it (phone: sheet first), and the tool-row x disappears once its task settles."
status: in-progress
current_gate: G3
remaining_estimate: "2 gates of 4"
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

- Client only. No Agent file, no protocol change, no runtime start.
- The Agent's `tool_permission_resolved` event stays the only explicit end of a
  card; a task's durable state stays the only proof that a wait continues.
- Do not touch write-772's files (`direct_execution_backend.dart`,
  `tool_background_registry.dart`, `background_task_restart_reconciler.dart`);
  no overlap is needed for this task.
- The composer stays usable and the card never hides it.

## Gates

### G0 - Root cause

- [x] Task file names each root cause as file:line (above).

### G1 - The card survives while the task waits

- [x] A red Client test proves a complete pending-ids snapshot cannot clear a card whose task is live.
- [x] `reconcileSnapshot` and the turn-terminal clear keep a card whose call has a live `background` row.
- [x] An explicit resolution, or a settled task, still clears it.
- [x] Owning AGENTS.md and the technical page state the rule.

### G2 - The waiting row opens its card

- [x] A red widget test proves the waiting row opens the card (and dismisses the sheet first).
- [x] The row of an awaiting task reveals its card in the conversation.
- [x] On the phone sheet the sheet closes first.
- [x] The card is highlighted so a multi-card tail is unambiguous.

### G3 - The x follows the task

- [ ] A red widget test proves the x is gone on a settled task while the panel entry is reachable.
- [ ] The row x renders only while the call or its task runs; the panel entry keeps its own icon.

### G4 - Verification and delivery

- [ ] Analyzer, guards and the focused suites pass with durations.
- [ ] The file is archived under `done/` with its `docs/llms.txt` line.
- [ ] The report names what only a live run can prove.
