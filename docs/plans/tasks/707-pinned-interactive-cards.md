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
Keep the composer visible and usable while question, permission, and secret cards are pending by pinning the existing cards at the bottom of the conversation above the composer, ordered by request time and keyed by request id.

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
- Add `PinnedInteractiveCards` above `ConversationInputPanel` inside `BrainActivityView`'s bottom `Positioned` slot, height-bounded from viewport `LayoutBuilder` so tall cards scroll while the composer stays usable on a phone with the keyboard open.
- Update `BrainActivityView`'s `waitingIndicator` selector to match any pending request tool name instead of only the first.
- Keep `ClarifyingQuestionCard`, `PermissionRequestCard`, and `SecretRequestCard` texts, buttons, and keyboard shortcuts unchanged; they take desktop focus only when no other widget owns it so a new card never steals focus from the composer, and the pinned tray is a live region so a new card is announced.
- Leave the Agent untouched; ceiling 160 net production lines.

## Gates

### G0 — Discovery & plan
- [x] Map all `pendingSuspendedRequest` callers and replacement sites.
- [x] Record scope and test list in this task file.

### G1 — Store, models, and state
- [x] Add `createdAt` to `DeviceSuspendedRequest` and `created_at` fallback in `ConversationEventHandler`.
- [x] Key `DeviceConversationStore` pending requests by `requestId` per session with deterministic UTC ordering.
- [x] Thread `pendingSuspendedRequests` through `SessionAttentionState`, `SessionMessagesState`/`Cubit`, `SessionInterventionCoordinator`, and `ConversationInputState`/`Cubit`.

### G2 — Pinned cards & composer
- [x] Add `PinnedInteractiveCards` and mount it above `ConversationInputPanel` in `BrainActivityView`.
- [x] Remove composer replacement, model/thinking chip hiding, and send-blocking guards.
- [x] Update `waitingIndicator` selector to match all pending request tool names.

### G3 — Tests & docs
- [x] Update unit tests for per-request-id storage, ordering, reconnect dedupe, and busy-session send.
- [x] Replace old composer-replacement widget test and add pinned-cards widget tests (all 3 cards with composer visible, 2 cards in order, closing hides card and updates row, scrolled-up timeline, tall scroll/phone width with keyboard height, Arabic RTL).
- [x] Update owning docs (`client/lib/features/conversations/presentation/AGENTS.md`, `docs/technical/execution_trust_and_permission_authority.md`).

## Acceptance Criteria
- [x] Composer input and Send stay visible and usable with a question, permission, or secret card pending.
- [x] Two pending requests in one session render in request-time order and resolving one removes only that card while its tool row shows the outcome.
- [x] Reconnect restoring the same `request_id` shows its card once; an old Agent without `created_at` preserves arrival order.
- [x] Pinned cards stay visible when scrolled up, scroll vertically when taller than the available space, and leave the composer usable on a phone with the keyboard open.
- [x] Arabic RTL renders pinned cards and composer cleanly without overflow.

## Definition of Done
- [x] `fvm flutter analyze` passes in `client/`.
- [x] Affected tests and `test/guards` pass through `sanad-dev test`.
- [x] `check_plan_numbers.rb` and `check_done_gates.rb main` pass.
- [x] Owning docs updated; live check steps handed off in `REPORT.md`.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---|---|---|---|

Estimate vs actual: time -; lines -; weight -; review rounds -
