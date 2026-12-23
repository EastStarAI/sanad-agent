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
- [x] Widget test in `client/test/widget/conversations/pending_interactive_cards_test.dart` reproduces the missing card on a mounted `BrainActivityView`.

### G2 — Repair
- [x] Remove `eventType == 'tool_result'` from the pending-request clear condition in `client/lib/features/conversations/data/transport/conversation_event_handler.dart`.

### G3 — Verification and delivery
- [x] Run `fvm flutter analyze` and affected tests (unit, widget, guards) cleanly.
- [x] Confirm owning docs reflect the invariant (`client/lib/features/conversations/data/AGENTS.md` and `docs/technical/communication_protocols.md`).
- [x] Move task file to `docs/plans/tasks/done/` and update `docs/llms.txt`.
- [x] Run `ruby scripts/ci/check_plan_numbers.rb` and `ruby scripts/ci/check_done_gates.rb main` with `LC_ALL=en_US.UTF-8`.

## Acceptance Criteria
- [x] A `tool_result` (with no `request_id`) and a cloud event from another Agent leave the session's pending permission request in `DeviceConversationStore`.
- [x] The mounted `BrainActivityView` keeps `PendingInteractiveCards` visible after a sibling `tool_result`.
- [x] `tool_permission_resolved` (and terminal turn events `stopped`, `final_answer`, `error`) still clear the pending request.

## Definition of Done
- [x] Analyzer clean on `client/`.
- [x] Affected unit, widget, and guard tests pass.
- [x] Owning docs checked and task file archived under `docs/plans/tasks/done/` with `docs/llms.txt` updated.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | gemini-helium-high (terminal) | 7.6 | 0.0 | - | route terminal-only |
| reviewer r1 [review-341-permission-card] | 72a58d55-61e8-427d-b780-bb1a6d9fbf11/gpt-6.2-sol (terminal) | 6.5 | 0.6 | provider limit or slowness, seat wait, unclassified | cause retrying; route terminal-only; provider limit or slowness 0.3m; seat wait 0.2m; unclassified 0.1m |

Estimate vs actual: time 30m vs 15m wall; lines 20 vs 353; weight 2 vs -; review rounds 1
