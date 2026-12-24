---
base_branch: main
merge_into: main
size: M
weight: 5
estimate_lines: 420
estimate_time: 150m
estimate_rationale: "M by the iOS lane + Dart display/reconcile/withdrawal changes across notifications; weight 5 by per-row tests, Swift host tests, r2 blocker fixes, analyzers, and guards."
---

## Goal

Give every phone notification one correct state matching the owner-approved table across both phones (steps 1, 3-8) and iOS single-identity presentation (step 2 for iOS), while keeping the desktop path untouched and leaving no Agent or server changes.

## Locked Decisions and Scope

1. Approved behaviour table:
   - App closed or in the background: one notification.
   - App opened from its icon: nothing new is shown.
   - Left the app seconds before the ask: one notification.
   - The conversation is open in front of the user on this device: none.
   - Another conversation is open: one.
   - Open on one device, another device does not show it: a notification on the other.
   - Conversation opened, not answered: the notification stays (delete `removeDeliveredAsksForVisibleConversation` and its contract).
   - Answered on any device, or the ask ended: removed from every device.
   - Phone was offline when it was answered: removed when the app opens or resumes and its own connected device's fresh authoritative open-ask snapshot (or replay proof) proves it answered.
2. Never gate showing an ask on "push is active".
3. When the tray cannot be read or times out, show.
4. Never remove what authoritative replay did not prove.
5. Desktop path stays untouched; no Agent or server change.
6. Step 2 for Android (shared `(tag, id)` between system and local copy) is a separate card; tray read-back before showing covers Android's opened-from-icon row.
7. Reuse from `fix/773-one-phone-notification` only what fits (native iOS post under relay's identity, `DeliveredPushAsk.matches`, bounded read) without reintroducing any of its four r2 review blockers:
   - Swift lane and silent withdrawal have bounded waits with once-only replies; silent withdrawal goes through the lane and late adds reconcile against exact-event withdrawals.
   - Dart dedupes before claiming, uses owner-checked claim releases, invalidates older tokens before awaiting, and rechecks ownership before plugin fallback.
   - Removal and ahead-of-post checks enforce `kind` and exact event/request identity instead of blind shared-ID deletes.
   - Locally posted envelope asks preserve one presentation across resume without re-emitting a consumed event id, and current plugin fallback ask taps route through the single replay queue.

## Gates

### G0 - Task record
- [x] Write this task file with the locked decisions and approved table.

### G1 - Red tests
- [x] Swift host tests in `client/ios/RunnerTests/SanadPushCoreTests.swift`: lane post/cancel/supersede, `kind`+identity check, bounded timeout with once-only reply, silent withdrawal ordered after in-flight post, late-add reconciliation, plugin fallback ask envelope conversion, and `device_id` scoping.
- [x] Dart unit/widget tests covering every row of the approved table at display and removal boundaries, plus tray read failure/timeout, account switch, two Agents with the same session/kind, claim/duplicate/stale-fallback races, and durable ask event-id dedupe.

### G2 - Implementation
- [x] iOS `SanadPushCore.swift` and `AppDelegate.swift`: `SanadAskCopyLane` with bounded timeouts and once-only replies, silent withdrawal routed through the lane, exact-identity matching with `device_id`, `willPresent` single presentation for local ask copies, and `didReceive` replay conversion for plugin fallback asks.
- [x] Dart models (`DeliveredPushAsk.matches`, `NotificationPayload.relayCollapseKey`, `NotificationPresentationRequest`, `NativeAskCopyPresenter` without dead `alreadyPresent`).
- [x] `NotificationAskRegistry`: device-scoped pending/resolved tracking and `isProvenResolved`.
- [x] `NotificationService`: bounded tray read-back before local ask show (fail-open to show), owner-checked display claims and fallback guard, mobile withdrawal callback for tray entries not in `_presented`, and bounded durable ask event-id dedupe.
- [x] `MobilePushService` and `NotificationBridge`: delete `removeDeliveredAsksForVisibleConversation`, add replay-proven `reconcileDeliveredAsks` scoped to account generation and bootstrap proof, and keep desktop untouched.
- [x] Round 2 repairs: pass `payload.deviceId` through `NotificationActionRouter` to `NotificationAskRegistry.pendingFor`; store `(token, eventId, requestId, deviceId)` in `NotificationService._activeDisplays` and require exact identity (no id-less fallthrough in `matchesKey`, `NotificationAskRegistry.observe`, `MobilePushService.removeMatchingDeliveredAsks`, or `SanadPushIdentity.matches`); send `allow_whole_session: true` only for terminal `stopped` events from Dart to `SanadAskCopyLane`.

### G3 - Documentation
- [x] Update `docs/technical/mobile_push_delivery.md`, `client/lib/features/notifications/AGENTS.md`, and `docs/llms.txt`.

### G4 - Verification and delivery
- [x] Run Swift host tests, focused Flutter tests with durations, `fvm flutter analyze` in `client/`, and `client` `test/guards`.
- [x] Run `LC_ALL=en_US.UTF-8 ruby scripts/ci/check_plan_numbers.rb` and `LC_ALL=en_US.UTF-8 ruby scripts/ci/check_done_gates.rb main`.
- [x] Move task file to `docs/plans/tasks/done/785-phone-notification-states.md` with all boxes checked, update `docs/llms.txt`, and commit locally.

### G5 - Round 3 row 7 repair
- [x] `SessionAttentionState.pendingStateKnown` comes only from a complete `pending_permission_request_ids` snapshot; resume, disconnect, and transport-scope switches invalidate loaded snapshots, and a reply to a read issued before invalidation cannot restore proof.
- [x] `MobilePushService.reconcileDeliveredAsks` removes an ask only on replay proof or when its own connected device's loaded complete snapshot lacks its request id; `NotificationBridge` resolves each delivered ask against its own device, reruns the pass on attention-state changes, and invalidates snapshots on resume.
- [x] Real-envelope tests cover cold start (answered and open asks), resume with a fresh snapshot and an ignored pre-resume reply, offline device, late snapshot, new ask during a snapshot read, account switch, conversation-only open, and two devices using only their own snapshots.
- [x] Re-run focused tests with durations, `fvm flutter analyze`, `client` `test/guards`, one iOS simulator debug build, and root landing checks.

## Acceptance Criteria

- [x] Every row of the approved table passes at its owning display or removal boundary.
- [x] A tray read failure or timeout still shows the notification.
- [x] Opening or resuming a conversation removes no delivered notification.
- [x] Replay or snapshot reconciliation removes nothing while offline, unbootstrapped, without a fresh authoritative snapshot, or after an account switch.
- [x] An ask answered while the app was closed or suspended is removed on open/resume from its own connected device's fresh authoritative open-ask snapshot, without removing open, newer, offline, or unproven asks.
- [x] Two Agents with the same session and kind do not cross-match or cross-remove each other's asks.
- [x] None of the four `fix/773` r2 blockers reproduces in Swift or Dart tests.
- [x] Desktop notification paths remain unchanged.

## Definition of Done

- [x] Swift host tests, focused Flutter tests, `fvm flutter analyze`, and `client` `test/guards` pass.
- [x] One iOS simulator debug build passes and root landing checks pass.
- [x] `docs/technical/mobile_push_delivery.md`, `client/lib/features/notifications/AGENTS.md`, and `docs/llms.txt` match the code.
- [x] Task file moved to `docs/plans/tasks/done/785-phone-notification-states.md` with every box true.
- [x] Local commit only; no push, no PR, no attribution lines, no tracker updates, no runtime started.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | gemini-helium-high (terminal) | 7.1 | 0.0 | - | route terminal-only |
| writer | gemini-helium-high (terminal) | 7.6 | 0.0 | - | route terminal-only |
| writer | 411a17e1-393e-4c59-b1fa-88575db044ed/deepseek-v4.1-flash (terminal) | 56.6 | 0.0 | - | route terminal-only |
| reviewer r1 [review-785-phone-notification-states] | 6982859f-48cb-4025-9821-1326b7d332bf/deepseek-v4.1-flash (terminal) | 9.0 | 0.5 | unclassified | route terminal-only |
| reviewer r1 [review-785-phone-notification-states-r2] | 6982859f-48cb-4025-9821-1326b7d332bf/deepseek-v4.1-flash (terminal) | 6.2 | 0.0 | - | route terminal-only |
| reviewer r1 [review-785-phone-notification-states-r3] | 6982859f-48cb-4025-9821-1326b7d332bf/deepseek-v4.1-flash (terminal) | 7.3 | 0.0 | - | route terminal-only |
| live | 6982859f-48cb-4025-9821-1326b7d332bf/subq-savant-1.5 (terminal) | 26.4 | 0.5 | unclassified | route terminal-only |
| live | 6982859f-48cb-4025-9821-1326b7d332bf/subq-savant-1.5 (terminal) | 28.4 | 34.7 | unclassified | cause blocked; route terminal-only |
| live | 6982859f-48cb-4025-9821-1326b7d332bf/subq-savant-1.5 (terminal) | 120.1 | 0.0 | - | route terminal-only |
| live | 6982859f-48cb-4025-9821-1326b7d332bf/subq-savant-1.5 (terminal) | 86.2 | 0.0 | - | route terminal-only |
| live | unknown | 0.0 | 0.0 | - | route unknown |

Estimate vs actual: time 150m vs 401.2m wall; lines 420 vs 3433; weight 5 vs -; review rounds 3
