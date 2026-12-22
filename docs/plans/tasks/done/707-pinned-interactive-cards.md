---
base_branch: main
merge_into: main
size: S
weight: 3
estimate_lines: 130
estimate_time: 45m
estimate_rationale: "S by isolated Client surface (store, attention/messages/input state, composer container, pinned tray); weight 3 by widget tests for 3 card types, ordering, phone width, and Arabic."
---

## Goal
Keep the composer visible and usable while question, permission, and secret cards are pending by rendering the existing cards as the last items inside the conversation's own scroll (after any newer message or tool row), ordered by request time and keyed by request id.

## Round 2 owner correction
The owner saw the live result and replaced the fixed tray above the composer: cards must NOT be fixed above the composer. They scroll with the conversation like any message while always remaining the last items at its end, ordered by request time. Scrolling up moves a card away with the messages; scrolling back to the end brings it back. A new card uses the same bounded tail-follow path as text and tool rows (card 262, no second path); opening a conversation with a waiting card shows it.

## Where cards currently replace the composer
- `client/lib/features/conversations/presentation/widgets/conversation_input/composer_container.dart:120-129` replaces the composer field and bottom row with `ConversationPermissionCard` when `pendingSuspendedRequest != null`.
- `client/lib/features/conversations/presentation/widgets/conversation_input/composer_container.dart:387-415` hides the model and thinking chips while a request is pending.
- `client/lib/features/conversations/presentation/widgets/conversation_input/composer_send_stop_button.dart:105` disables Send while a request is pending.
- `client/lib/features/conversations/presentation/bloc/conversation_input_cubit.dart:355-362` rejects `sendMessage` while a request is pending.
- `client/lib/features/conversations/domain/stores/device_conversation_store.dart:75` stores only one `DeviceSuspendedRequest` per session instead of a per-session map keyed by `requestId`.

## Smallest change
- Add optional `createdAt` to `DeviceSuspendedRequest` (parsed from `created_at` / `requested_at` / `timestamp`, serialized when present, preserved on reconnect updates without timestamp).
- Key pending requests in `DeviceConversationStore` by `sessionId -> LinkedHashMap<requestId, DeviceSuspendedRequest>`, keeping existing single-request getters/streams pointing at the earliest pending request and exposing the ordered list on `SessionAttentionState`.
- Carry `pendingSuspendedRequests` through `SessionMessagesState`, `SessionMessagesCubit`, `ConversationInputState`, `ConversationInputCubit`, and per-request removal in `SessionInterventionCoordinator.respondToSuspendedRequest`.
- Remove the composer replacement, chip hiding (keeping `ComposerPermissionGate.shouldShow` unchanged for the permission-mode picker), and send blocking so typing while a card waits follows today's busy-session path.
- Render `PendingInteractiveCards` as the last item of `BrainActivityView`'s trailing sliver (before its bottom composer inset), with no fixed tray, no `maxHeightFor`, no inner scroll, and no `LayoutBuilder` around `Stack`.
- Route new-card appearance through `BrainActivityView`'s existing `_reveal.scheduleFollowAfterFrame()` / `StreamRevealTimelineController` follow path (card 262, no second path) and treat the pending cards box as `latestEventBox` when present.
- Update `BrainActivityView`'s `waitingIndicator` selector to match any pending request tool name instead of only the first.
- Keep `ClarifyingQuestionCard`, `PermissionRequestCard`, and `SecretRequestCard` texts, buttons, and keyboard shortcuts unchanged; they take desktop focus only when no other widget owns it so a new card never steals focus from the composer, and the cards container is a semantics live region so a new card is announced.
- Leave the Agent untouched; ceiling 210 net production lines (raised from 160 in round 3 to keep the review's draft-retention, focus, and live-region safety repairs).

## Gates

### G0 — Discovery & plan
- [x] Map all `pendingSuspendedRequest` callers and replacement sites.
- [x] Record scope and test list in this task file.

### G1 — Store, models, and state
- [x] Add `createdAt` to `DeviceSuspendedRequest` and `created_at` fallback in `ConversationEventHandler`.
- [x] Key `DeviceConversationStore` pending requests by `requestId` per session with deterministic UTC ordering.
- [x] Thread `pendingSuspendedRequests` through `SessionAttentionState`, `SessionMessagesState`/`Cubit`, `SessionInterventionCoordinator`, and `ConversationInputState`/`Cubit`.

### G2 — Pinned cards & composer (superseded by G4)
- [x] Add `PinnedInteractiveCards` and mount it above `ConversationInputPanel` in `BrainActivityView`.
- [x] Remove composer replacement, model/thinking chip hiding, and send-blocking guards.
- [x] Update `waitingIndicator` selector to match all pending request tool names.

### G3 — Tests & docs (round 1, updated in G4)
- [x] Update unit tests for per-request-id storage, ordering, reconnect dedupe, and busy-session send.
- [x] Replace old composer-replacement widget test and add widget tests (updated in G4 for timeline scrolling).
- [x] Update owning docs (`client/lib/features/conversations/presentation/AGENTS.md`, `docs/technical/execution_trust_and_permission_authority.md`).

### G4 — Round 2: scroll with the conversation
- [x] Merge `main` (card 262 tail-follow changes) into `feat/252h-pinned-cards`.
- [x] Move pending cards to the end of `BrainActivityView`'s trailing sliver (before bottom inset) and remove fixed tray, `maxHeightFor`, inner scroll, and `LayoutBuilder` around `Stack`.
- [x] Rename `PinnedInteractiveCards` / `pinned_*` symbols and keys to `PendingInteractiveCards` / `pending_*`.
- [x] Route new-card appearance and opening alignment through the existing card 262 follow path (`_reveal.scheduleFollowAfterFrame()` / `latestEventBox`).
- [x] Update tests for scrolling away, scrolling back, staying last after a newer message, following only when at the end, opening a conversation with a waiting card, tall card on a phone, focus/digit guard, live-region announcement, Arabic RTL, and reconnect dedupe.
- [x] Update owning docs (`client/lib/features/conversations/presentation/AGENTS.md`, `docs/technical/execution_trust_and_permission_authority.md`); net production diff `+173` vs `main` (`+181` before round 2, `+207` after review `ca1ba11d`).

### G5 — Round 3: review closure (follow growth/resolve & session isolation)
- [x] Raise ceiling to 210 net production lines in this task file and keep total `client/lib` Dart net diff <= 210 (`+205`).
- [x] Filter pending cards by the presented `widget.sessionId` and key card state/item by `sessionId:requestId` so A→B with the same `requestId` shows zero stale card or draft, not for one frame.
- [x] Guard `_requestMissingSavedAnchor()` when `_hasPendingCards` is true so a waiting card wins initial opening without overwriting the saved reading anchor.
- [x] Add tests: running answer + Deny expand + resolve (at tail and while reading higher up), waiting card wins over saved older anchor without overwriting it, waiting fork, and A→B switch with both waiting and same `requestId`.
- [x] Merge `main`, run affected tests, analyzer, and landing checks, and commit locally.

## Acceptance Criteria
- [x] Composer input and Send stay visible and usable with a question, permission, or secret card pending.
- [x] Two pending requests in one session render in request-time order and resolving one removes only that card while its tool row shows the outcome.
- [x] Reconnect restoring the same `request_id` shows its card once; an old Agent without `created_at` preserves arrival order.
- [x] Pending cards scroll with the conversation (move away when scrolled up, return at the end), remain last after any newer message or tool row, follow via the existing card 262 path only when at the end, and are shown on open when already waiting.
- [x] Tall cards scroll cleanly as part of the conversation on a phone width without overflow, and the composer remains usable.
- [x] A new card never steals focus from the composer (digits type into the composer), and cards are announced via a semantics live region.
- [x] Arabic RTL renders cards and composer cleanly without overflow.

## Definition of Done
- [x] `fvm flutter analyze` passes in `client/`.
- [x] Affected tests and `test/guards` pass through `sanad-dev test`.
- [x] `check_plan_numbers.rb` and `check_done_gates.rb main` pass.
- [x] Owning docs updated; live check steps handed off in `REPORT.md`.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | gemini-helium-high (terminal) | 21.6 | 9.8 | seat wait | route terminal-only |
| writer | gemini-helium-high (terminal) | 10.1 | 1.2 | seat wait | route terminal-only |
| writer | gemini-helium-high (terminal) | 4.5 | 1.7 | seat wait | route terminal-only |
| reviewer r1 [review-268-pinned-cards] | 411a17e1-393e-4c59-b1fa-88575db044ed/deepseek-v4.1-flash (terminal) | 15.7 | 0.3 | unclassified | route terminal-only |
| reviewer r1 [review-268-in-timeline] | 72a58d55-61e8-427d-b780-bb1a6d9fbf11/gpt-6.2-sol (terminal) | 30.5 | 0.0 | - | route terminal-only |
| reviewer r2 [review-268-in-timeline] | 72a58d55-61e8-427d-b780-bb1a6d9fbf11/gpt-6.2-sol (terminal) | 11.2 | 6.8 | rework round | route terminal-only |
| live | 6982859f-48cb-4025-9821-1326b7d332bf/subq-savant-1.4-free (terminal) | 22.8 | 0.5 | rework round | 2 attempts; route terminal-only |

Estimate vs actual: time 45m vs 227m wall; lines 130 vs 1972; weight 3 vs -; review rounds 3
