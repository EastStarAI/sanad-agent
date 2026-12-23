---
base_branch: fix/357-ios-notification-permission
merge_into: main
size: L
weight: 5
estimate_lines: 700
estimate_time: 4h
estimate_rationale: "L across FastAPI relay, iOS Swift, Android Kotlin, and shared Dart with focused tests in every package; weight 5 by two repositories and one iOS profile build."
---

## Goal

An ask answered on the computer disappears from the phone: the hosted relay forwards
`notification.withdraw` as a silent push, the phone removes the matching delivered
notification, and opening the ask's conversation removes its delivered notification.

## Locked Decisions and Scope

1. The Agent already composes the withdrawal (`NotificationPayloadComposer.composeWithdraw`,
   `agent/lib/interfaces/notifications/notification_payload.dart`); the relay accepts it
   on the existing authenticated canonical `device_event` ingress, with the same ownership
   checks, rate limits, owner allowlist, and kill switch as a dispatch. Nothing is deployed.
2. The relay stores no notification history, so it cannot know whether a dispatch of that
   ask ever left for the phone without new storage; it therefore always sends the silent
   withdrawal (scope 1 of the card).
3. iOS silent push: APNs `apns-push-type: background`, `apns-priority: 5`, payload
   `aps.content-available = 1` with no alert or sound, carrying only matching identity
   (`session_id`, `kind`, `event_id`, optional `request_id`, `collapse_key`).
   Android: one FCM data message with the same identity and no `notification` block.
   No payload or token is ever logged.
4. Matching is by ask identity. A delivered notification with another `event_id` for the
   same session and kind is a newer ask and is never removed; a withdrawal that arrives
   first or twice removes nothing.
5. The phone side stays native because a silent push may arrive with no Flutter engine:
   `SanadPushBridge`/`SanadPushCore` on iOS and `SanadPushBridge`/`SanadFirebaseMessagingService`
   on Android own the removal. `UIBackgroundModes` gains `remote-notification` on iOS.
6. Owner decision 396 (2026-12-23): the open/resume pending-state pass is removed. A
   notification leaves the phone only (1) through the silent withdrawal push at the
   moment of the answer, which stays as built, and (2) when the user opens its
   conversation. The open conversation shows the ask card itself, so no pending list is
   compared and no new request is made; removal uses the existing
   `deliveredAsks`/`removeDeliveredAsks` transport calls.
7. Out of scope: deployment, server access, sending a push, tracker updates, and any
   signed build or Keychain dialog.

## Gates

### G1 — Task file and index
- [x] Write `docs/plans/tasks/754-push-withdraw.md`, add its line to `docs/llms.txt`, and commit.

### G2 — Backend relay withdrawal
- [x] Accept `notification.withdraw` in `backend/app/services/push_delivery.py` and
      `backend/app/sanad_gateway/handlers/push_handler.py` with the same ingress,
      ownership, allowlist, kill switch, and bounded envelope validation.
- [x] Build the silent APNs payload/headers and the FCM data message in
      `backend/app/services/push_providers.py`, with no payload logging.
      Round 2: the FCM tray tag is the ask identity `session:kind@request_id` and the
      withdrawal data carries `request_id`, so a late withdrawal names its own ask.
      The withdrawal stays at NORMAL priority: it retires a notification instead of
      interrupting, so it never takes a high-priority wake-up; Doze may delay it and
      opening the conversation is the bounded fallback.
- [x] Add backend unit tests (payload, headers, allowlist, kill switch) and update the
      owning backend documentation.

### G3 — Phone-native withdrawal
- [x] iOS: add `remote-notification` to `client/ios/Runner/Info.plist`, handle the silent
      push in `AppDelegate.swift`/`SanadPushBridge`, and remove matching delivered
      notifications through `UNUserNotificationCenter`.
- [x] Android: cancel the delivered notification by the ask-identity tag in
      `SanadFirebaseMessagingService`/`SanadPushBridge`.
      Round 2: every active entry tagged `session:kind@request_id` is cancelled, and a
      withdrawal naming no request id cancels nothing. The Kotlin test
      `lateWithdrawOfAnOlderAskCannotMatchTheNewerAskTag` failed first.
- [x] Extend the existing Swift and Kotlin parse/matching tests.

### G4 — Conversation-open cleanup
- [x] Add delivered-ask listing/removal to `MobilePushTransport` and both native bridges.
      Round 2: a locally presented Android ask is posted with the same identity tag, so
      `deliveredAsks` lists it and removal cancels its numeric id too.
- [x] Remove the open/resume delivered-ask pass, its rerun, resolver, `askState`,
      `DeliveredAskState`, `pendingStateKnown`, and the pending-snapshot bookkeeping
      (decision 396).
      Round 4: the round-3 test `a warm resume never removes against the pending list
      known before it` covered the pass; the pass and its tests are deleted, and the
      conversations files it touched are back to `main` byte for byte.
- [x] When a conversation becomes visible (opened from the list or a tap, or already
      open on resume), remove that conversation's delivered ask notifications through
      the existing transport calls.
      Round 4: red first `opening A removes A's ask and keeps B's`,
      `resuming on open A removes its ask again`, and `resuming on the list removes
      nothing`; the presence listener is the one call site.
- [x] Withdraw a deleted conversation's pending asks through
      `NotificationDispatcher.onSessionTerminal` (round-2 review finding).
      `session_delete_notification_withdraw_test` failed first without the call.

### G5 — Verification and landing
- [x] `sanad-dev test` for every changed package, `fvm flutter analyze`, backend `pytest`.
      Round 2: Dart notification tests, Kotlin `SanadPushBridgeCoreTest`,
      the agent deletion test, backend push tests, both analyzers, and both guard suites
      pass with durations in `REPORT.md`.
- [x] One `fvm flutter build ios --profile --dart-define-from-file=config/prod.json --no-codesign`, then delete its output.
- [x] Landing checks: `test/guards` of every changed package, `ruby scripts/ci/check_plan_numbers.rb`,
      `ruby scripts/ci/check_done_gates.rb main` (with `LC_ALL=en_US.UTF-8` from the root).
- [x] Merge the latest base branches in both worktrees, archive the task file, leave both
      worktrees clean, and write `REPORT.md`.

## Acceptance Criteria

- [x] A withdraw instruction reaches the same account endpoints a dispatch would, with
      APNs background/priority-5/content-available and an FCM data message, and a
      disable or non-allowlisted account sends nothing.
- [x] The APNs payload has no `alert` or `sound`; the FCM body has no `notification` block;
      no log line contains the identity values or a token.
- [x] On iOS the delivered notification of that ask is removed from the notification
      center; on Android the ask-identity tag `session:kind@request_id` is cancelled,
      including for a locally presented ask.
      Round 2: the tag test failed first with the shared `session:kind` tag.
- [x] A withdrawal first or twice is harmless, and a newer ask of the same session stays.
      Round 2: proven on Android by `lateWithdrawOfAnOlderAskCannotMatchTheNewerAskTag`
      and on the relay by `test_a_late_withdrawal_of_an_older_ask_names_its_own_tag`.
- [x] When a conversation becomes the visible one, its delivered ask notifications are
      removed on iPhone and Android, and another conversation's ask stays; with the
      conversation list visible nothing is removed.
      Round 4: decision 396 removed the pending-state comparison entirely.
- [x] Analyzer, focused tests, guards, backend unit tests, and the unsigned iOS profile
      build succeed.

## Reference Grounding

Official documentation for the native behavior (checked while planning):

- Apple, "Pushing background updates to your App": `content-available`, `apns-push-type:
  background`, `apns-priority: 5` (https://developer.apple.com/documentation/usernotifications/pushing-background-updates-to-your-app).
- Apple, `UNUserNotificationCenter.removeDeliveredNotifications(withIdentifiers:)`
  (https://developer.apple.com/documentation/usernotifications/unusernotificationcenter/removedeliverednotifications(withidentifiers:)).
- Firebase, "Receive messages in a Flutter app" / `FirebaseMessagingService.onMessageReceived`
  for data messages (https://firebase.google.com/docs/cloud-messaging/flutter/receive).
- Android, `NotificationManager.cancel(String tag, int id)`
  (https://developer.android.com/reference/android/app/NotificationManager#cancel(java.lang.String,%20int)).

## Definition of Done

- [x] All gates ticked and committed in order.
- [x] Analyzer, focused tests, guards, backend unit tests, and iOS profile build pass.
- [x] Owning docs updated in both repositories; task archived; both worktrees clean.
      Round 2: `docs/technical/mobile_push_delivery.md`,
      `docs/technical/communication_protocols.md` §7.9,
      `client/lib/features/notifications/AGENTS.md`,
      `docs/technical/hosted_push_delivery.md`, and `backend/AGENTS.md` state the final
      identity tag, the local-ask removal, the NORMAL-priority reason, and the
      conversation-open removal rule added in Round 4.
- [x] No deployment, server access, push, tracker update, or signed build.

## Follow-up

- Card 371: `FlutterAppDelegate.respondsToSelector:` answered NO for `application:didReceiveRemoteNotification:fetchCompletionHandler:` because no plugin implements it, so the iOS withdrawal never ran; `AppDelegate` now answers that selector, completes a withdrawal once after the removal is ordered, and answers any other silent push `.noData` without forwarding it to the plugin chain. The iOS simulator never delivers `content-available` pushes ("only supported on-device"), so a simulator run cannot prove this path.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| reviewer r1 [review-754-push-withdraw] | 6982859f-48cb-4025-9821-1326b7d332bf/deepseek-v4.1-flash (terminal) | 18.3 | 0.3 | provider limit or slowness, unclassified | cause retrying; route terminal-only; provider limit or slowness 0.3m; unclassified 0m |
| reviewer r1 [review-754-push-withdraw-r2] | 6982859f-48cb-4025-9821-1326b7d332bf/deepseek-v4.1-flash (terminal) | 4.3 | 0.0 | - | route terminal-only |
| reviewer r1 [review-754-push-withdraw-r3] | 6982859f-48cb-4025-9821-1326b7d332bf/deepseek-v4.1-flash (terminal) | 8.2 | 0.0 | - | route terminal-only |
| reviewer r1 [review-754-push-withdraw-r4] | 6982859f-48cb-4025-9821-1326b7d332bf/deepseek-v4.1-flash (terminal) | 7.6 | 0.0 | - | route terminal-only |
| reviewer r1 [review-770-ios-silent-push] | 72a58d55-61e8-427d-b780-bb1a6d9fbf11/gpt-6.2-sol (terminal) | 2.0 | 0.0 | - | route terminal-only |
| reviewer r1 [review-770-ios-silent-push-r2] | 72a58d55-61e8-427d-b780-bb1a6d9fbf11/gpt-6.2-sol (terminal) | 0.6 | 0.0 | - | route terminal-only |
| writer | 6982859f-48cb-4025-9821-1326b7d332bf/subq-savant-1.4-free (terminal) | 213.0 | 56.4 | provider limit or slowness, rework round, unclassified | 4 attempts; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; route terminal-only; cause retrying; route terminal-only; route terminal-only; provider limit or slowness 4m; rework round 49.7m; unclassified 2.7m |
| writer | 6982859f-48cb-4025-9821-1326b7d332bf/subq-savant-1.4-free (terminal) | 49.1 | 2.9 | rework round | 2 attempts; route terminal-only |

Estimate vs actual: time 240m vs 381m wall; lines 700 vs 2310; weight 5 vs -; review rounds 6
