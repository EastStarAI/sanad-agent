---
base_branch: main
merge_into: main
size: M
weight: 3
estimate_lines: 120
estimate_time: 45m
estimate_rationale: "Two targeted fixes across Agent session_history and Client store/event handler plus focused regressions and docs."
---

## Goal
Clear stale answered or timed-out permission cards on reconnect and on older Agents without `tool_permission_resolved`, while never hiding a live open permission request.

## Locked Decisions and Scope
- **(a) Reconnect reconciliation:** `session_history` adds an additive `pending_permission_request_ids` list containing every open request id for the session (live bridge waiters merged with durable `awaiting_permission` checkpoints, deduplicated). On the Client, `DeviceConversationStore.hydrateSessionState` reconciles against `pending_permission_request_ids` when present as a complete valid list of non-empty strings, while preserving any live request that arrived while `get_session_history` was in flight. An old single-request `pending_permission_request` snapshot (without `pending_permission_request_ids`) is never read as a complete list and never evicts other cards. Older Clients ignore the additive field.
- **(b) Older Agents without `tool_permission_resolved`:** Before any `tool_permission_resolved` event is observed from the connected Agent, a `tool_result` while the session has pending permission requests triggers one coalesced `get_session_history` (`reconcileTail`) refresh. The handler never clears pending cards on `tool_result` itself, so card 341 stays safe. Once `tool_permission_resolved` is observed, no refresh fires on `tool_result`.
- **Known limitation (legacy Agents):** An older Agent that emits neither `tool_permission_resolved` nor `pending_permission_request_ids` cannot tell the Client which specific request closed when another request remains open (it only returns one `pending_permission_request`), nor when no `tool_result` arrives before turn end. In those cases the Client refuses to guess and retains the card until the Agent reports `pending_permission_request: null` or a clearing terminal event (`stopped`, `final_answer`, `error`).
- **Out of scope:** `session_status` stays unchanged; no new capability flag; card 341 tests stay green and unchanged (except tightening the foreign-Agent event's session id in `device_conversation_event_handler_test.dart:615` for Gate 4).

## Gates

### G1 — Task file and red tests
- [x] Confirm plan number `749` is free on `main` and every local branch.
- [x] Add red test (a): `req-a` answered while disconnected, `req-b` still open, `session_history` carries `pending_permission_request_ids: ['req-b']`.
- [x] Add red test (b): Agent without `tool_permission_resolved`, `req-a` answered elsewhere or timed out, sibling `tool_result` asks Agent once (coalesced) without clearing cards itself.

### G2 — Complete pending request IDs on reconnect (a)
- [x] Agent emits additive `pending_permission_request_ids` in `session_history` runtime state, merging live bridge requests and durable `awaiting_permission` checkpoints.
- [x] Client `PendingSuspendedRequestRegistry.reconcileSnapshot` and `DeviceConversationStore.hydrateSessionState` reconcile against `pending_permission_request_ids` while protecting in-flight live arrivals and live clears (including terminal clears) newer than the read, and never treating a legacy singleton as complete. *(Round 2: unticked after review finding 1 showed an older singleton reply reviving a card after a live clear; fixed via monotonic arrival/clear seq tracking in `PendingSuspendedRequestRegistry` and passed to both `loadSessionHistory` and `getSessions`, then re-ticked.)*
- [x] Agent and Client tests pass for (a). *(Round 2: red-then-green across permission, clarification, secret, and elicitation for live clear, terminal clear, live arrival, clear-then-rearrival, and `getSessions`.)*

### G3 — Coalesced refresh for older Agents (b)
- [x] `ConversationEventHandler` triggers one coalesced `onPendingPermissionsRefreshRequired` callback on `tool_result` when pending requests exist and no `tool_permission_resolved` has been observed, keeping at most one bounded retry when a later `tool_result` arrives during an inconclusive refresh; `SocketConversationClient` wires it to `loadSessionHistory(sessionId, intent: HistoryHydrationIntent.reconcileTail)`. *(Round 2: unticked after review finding 2 showed a `tool_result` arriving while a refresh was in flight being dropped on an older Agent; fixed with one bounded retry bit cleared on resolution/reset/dispose while keeping the common burst at one request, then re-ticked.)*
- [x] Client tests pass for (b) (coalescing, one bounded retry on inconclusive reply, clears when legacy Agent returns null, keeps live card when Agent returns it, stops refreshing after `tool_permission_resolved`).

### G4 — Isolation test, docs, verification, and archive
- [x] Tighten the foreign-Agent event in `client/test/unit/services/device_conversation_event_handler_test.dart:615` to use the same `session_id` (`session-1`) and verify rejection separately.
- [x] Update owning docs (`docs/technical/communication_protocols.md`; review closest `AGENTS.md` files and update only if stale).
- [x] Run affected tests in one command, both analyzers, guards, and landing checks (`check_plan_numbers.rb`, `check_done_gates.rb main`).
- [x] Task plan moved to `docs/plans/tasks/done/` and `docs/llms.txt` updated.

## Acceptance Criteria
- [x] Given `req-a` and `req-b` are shown and `req-a` is answered offline, when `session_history` arrives with `pending_permission_request_ids: ['req-b']` and `pending_permission_request: req-b`, then `req-a` is removed and `req-b` stays visible.
- [x] Given `req-a` and `req-b` are shown and an older Agent returns only `pending_permission_request: req-b` (no `pending_permission_request_ids`), then neither card is evicted.
- [x] Given a live `tool_permission_request` (`req-c`) arrives while `get_session_history` is in flight, when the older snapshot arrives without `req-c`, then `req-c` remains visible.
- [x] Given no `tool_permission_resolved` has arrived and `req-a` is pending, when sibling `tool_result` events arrive in a burst, then exactly one coalesced `get_session_history` refresh is issued and the handler never clears `req-a` itself. *(Round 2: if the first reply does not settle the session while another `tool_result` arrived in flight, exactly one bounded retry follows; a burst settled by the first reply stays one request.)*
- [x] Given an older Agent responds to that refresh with `pending_permission_request: null`, then `req-a` clears; given a current Agent responds with `pending_permission_request_ids: ['req-a']`, then `req-a` stays visible.
- [x] Given `tool_permission_resolved` has been observed, then subsequent `tool_result` events trigger no refresh.
- [x] Foreign-Agent `tool_result` with the same `session_id` is rejected without mutating messages or pending cards.

## Definition of Done
- [x] `fvm dart analyze` in `agent/` and `fvm flutter analyze` in `client/` pass cleanly.
- [x] Affected Agent and Client tests and package guards pass.
- [x] Owning docs updated and closest `AGENTS.md` reviewed.
- [x] Task plan moved to `docs/plans/tasks/done/` and `docs/llms.txt` updated.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | gemini-helium-high (terminal) | 6.9 | 0.0 | - | route terminal-only |
| reviewer r1 [review-343-stale-card] | 72a58d55-61e8-427d-b780-bb1a6d9fbf11/gpt-6.2-sol (terminal) | 10.0 | 0.8 | provider limit or slowness, unclassified | cause retrying; cause retrying; route terminal-only; provider limit or slowness 0.5m; unclassified 0.3m |
| writer | gemini-helium-high (terminal) | 4.5 | 0.0 | - | route terminal-only |
| reviewer r1 [review-343-stale-card-r2] | 72a58d55-61e8-427d-b780-bb1a6d9fbf11 (terminal) | 0.0 | 2.4 | provider limit or slowness | route terminal-only |
| reviewer r2 [review-343-stale-card-r2] | a51b285d-c36d-403f-b7f1-9b8acdbd420f/gpt-6.2-sol (terminal) | 0.0 | 0.5 | provider limit or slowness, rework round | route changed from 72a58d55-61e8-427d-b780-bb1a6d9fbf11 to a51b285d-c36d-403f-b7f1-9b8acdbd420f/gpt-6.2-sol; route terminal-only; provider limit or slowness 0.3m; rework round 0.2m |
| reviewer r3 [review-343-stale-card-r2] | 6982859f-48cb-4025-9821-1326b7d332bf/deepseek-v4.1-flash (terminal) | 5.6 | 0.6 | provider limit or slowness, rework round, unclassified | cause retrying; route changed from a51b285d-c36d-403f-b7f1-9b8acdbd420f/gpt-6.2-sol to 6982859f-48cb-4025-9821-1326b7d332bf/deepseek-v4.1-flash; route terminal-only; provider limit or slowness 0.3m; rework round 0.3m; unclassified 0.1m |

Estimate vs actual: time 45m vs 37.3m wall; lines 120 vs 1140; weight 3 vs -; review rounds 4
