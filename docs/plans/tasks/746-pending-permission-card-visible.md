---
base_branch: main
merge_into: main
size: S
weight: 2
estimate_lines: 20
estimate_time: 30m
estimate_rationale: "Single-condition root cause in ConversationEventHandler plus unit and widget regression tests."
---

## Goal
Keep a pending tool permission request visible in the open conversation until it is resolved, answered, or its turn ends.

## Cause and Scope
- Cause: cleared by another event. `AgentToCanonical.translate` emits no `request_id` on `tool_result` events. `ConversationEventHandler.handleIncomingEvent` therefore called `clearPendingSuspendedRequestForSession(eventSessionId, requestId: null)` on every `tool_result`, which caused `PendingSuspendedRequestRegistry.remove` to clear all pending permission requests for the session (for example when a sibling tool finished while `/etc/hosts` awaited approval).
- Cloud copies of another Agent's events are rejected by device identity and keyed by session id; session filtering and card rendering were intact.
- Present on `main` without `plan/308-right-panel`.
- Smallest repair: remove `tool_result` from the post-apply clear check in `client/lib/features/conversations/data/transport/conversation_event_handler.dart`.

## Gates

### G1 — Reproduce at the real boundary
- [x] Unit test in `client/test/unit/services/device_conversation_event_handler_test.dart` reproduces `tool_result` clearing a pending permission request.
- [x] Widget test in `client/test/widget/conversations/pending_interactive_cards_test.dart` reproduces the missing card and waiting icon on a mounted `BrainActivityView`.

### G2 — Repair
- [x] Remove `eventType == 'tool_result'` from the pending-request clear condition in `client/lib/features/conversations/data/transport/conversation_event_handler.dart`.

### G3 — Verification and delivery
- [ ] Run `fvm flutter analyze` and affected tests (unit, widget, guards) cleanly.
- [ ] Confirm owning docs reflect the invariant (`client/lib/features/conversations/data/AGENTS.md`).
- [ ] Move task file to `docs/plans/tasks/done/` and update `docs/llms.txt`.
- [ ] Run `ruby scripts/ci/check_plan_numbers.rb` and `ruby scripts/ci/check_done_gates.rb main` with `LC_ALL=en_US.UTF-8`.

## Acceptance Criteria
- [x] A `tool_result` (with no `request_id`) and a cloud event from another Agent leave the session's pending permission request in `DeviceConversationStore`.
- [x] The mounted `BrainActivityView` keeps `PendingInteractiveCards` and `tool_waiting_permission_icon` visible after a sibling `tool_result`.
- [x] `tool_permission_resolved` (and terminal turn events `stopped`, `final_answer`, `error`) still clear the pending request.

## Definition of Done
- [ ] Analyzer clean on `client/`.
- [ ] Affected unit, widget, and guard tests pass.
- [ ] Owning docs checked and task file archived under `docs/plans/tasks/done/` with `docs/llms.txt` updated.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---|---|---|---|

Estimate vs actual: time -; lines -; weight -; review rounds -
