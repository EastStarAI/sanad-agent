---
base_branch: main
merge_into: main
size: M
weight: 5
estimate_lines: 140
estimate_time: 45m
estimate_rationale: "M by Android Gradle, manifest, Kotlin service/bridge, tests, and docs; weight 5 by dual APK builds and cross-repo payload check."
---

## Goal

Receive Firebase Cloud Messaging (FCM) push messages on Android through the existing `SanadPushBridge` while keeping builds without `client/android/app/google-services.json` working identically with no device registered.

## Locked Decisions and Scope

- Official native Android `firebase-messaging` SDK + optional `com.google.gms.google-services` plugin applied only when `client/android/app/google-services.json` exists.
- `client/android/app/google-services.json` stays uncommitted and ignored in `client/android/.gitignore`.
- No Dart `firebase_core` / `firebase_messaging` package added; Dart keeps talking to `SanadPushBridge` over `com.eaststarai.sanad/mobilePush`.
- Relay payload in the hosted backend (`backend/app/services/push_providers.py`) is read-only here; mismatches against `docs/technical/communication_protocols.md` §7.11 are recorded, not modified.
- No signing, no emulator, no Firebase project/login.

## Gates

### G0 — Discovery and payload audit
- [x] Read `174c`, `docs/technical/communication_protocols.md` §7.11, `SanadPushBridge.kt`, and `backend/app/services/push_providers.py` (`build_fcm_body`).
- [x] Record relay payload mismatches against §7.11 in the owning doc and report.

### G1 — Android FCM wiring
- [x] Declare `com.google.gms.google-services` (`apply false`) in `client/android/settings.gradle`; apply it in `client/android/app/build.gradle` only when `google-services.json` exists.
- [x] Add `com.google.firebase:firebase-messaging:24.1.1` dependency in `client/android/app/build.gradle`.
- [x] Ignore `app/google-services.json` in `client/android/.gitignore`.
- [x] Add `SanadFirebaseMessagingService.kt` calling `SanadPushBridge.onToken` and `SanadPushBridge.onDisplay`, copying `notification.title`/`body` into data for foreground display.
- [x] Register `SanadFirebaseMessagingService` in `client/android/app/src/main/AndroidManifest.xml`.
- [x] Update `SanadPushBridge.kt` and `MainActivity.kt` so `ensureRegistration` fetches the FCM token only when `FirebaseApp.getApps(context).isNotEmpty()`, and notification-tap intents call `SanadPushBridge.onInteraction(data, "open")` in both background (`onNewIntent`) and terminated (`configureFlutterEngine`) states.

### G2 — Verification and docs
- [x] Cover canonical `sanad_envelope` parsing and rejection of flat-only FCM payloads in `client/test/unit/features/notifications/mobile_push_message_test.dart`.
- [x] Confirm Settings text and capability answer stay true in both builds.
- [x] Update `docs/technical/mobile_push_delivery.md`, `client/lib/features/notifications/AGENTS.md`, and `docs/plans/tasks/174c-mobile-push-delivery.md`.
- [x] Build debug APK without `google-services.json` (`303s`, no Google Services resources) and with a temporary dummy `google-services.json` (`32s`, generated `google_app_id`/`gcm_defaultSenderId`/`project_id`), then delete the dummy file.
- [x] Run `fvm flutter analyze` (no issues), notification tests (`267 passed`), `client/test/guards` (`27 passed`), `check_plan_numbers.rb`, and `check_done_gates.rb main`.
- [x] Drop flat FCM fallback from `MobilePushMessage` (§7.11 requires `sanad_envelope`).
- [x] Bind/unbind `SanadPushBridge` channels per `FlutterEngine` (`MainActivity.cleanUpFlutterEngine`) with JVM lifecycle tests covering cold, warm, recreated, overlapping, and forged-intent guards.
- [~] Pair Android local notifications with `tag = "<session_id>:<kind>"` and `id = 0` to match FCM `CommonNotificationBuilder` (superseded by G3: critic restored numeric `request.id`).
- [~] Gate launcher intents on configured Firebase, forward only `sanad_envelope` with `action_id = "open"`, require `AuthAuthenticated` in `MobilePushService.handleInteraction`, and refuse unknown sessions in `NotificationSessionOpener.openSession` (refining per G3: restore legacy opener; keep strict membership on Android push only).
- [!] Live Android emulator check with real Firebase project (owner-run).

### G3 — Critic binding decisions (round 4)
- [x] **Intent boundary (new FCM path):** Keep `SanadPushBridge.kt` Firebase-configured and hard-wired to `open`; in `MainActivity.kt` keep FCM envelope intents out of the `flutter_local_notifications` callback (cold and warm) without changing local-only intents. Tests: `SanadPushBridgeCoreTest.mixedPushAndPluginActionIngressMatrix` and `mobile_push_service_test.dart` (`mixed push ingress matrix opens only a known signed-in session`).
- [x] **Cold/stale tap + legacy opener restore:** Restore `NotificationSessionOpener` for legacy local/iOS/desktop/web paths; enforce strict membership only on Android push via `MobilePushService`/`NotificationBridge`, waiting on `GatewayConnectionCubit.waitForAuthenticatedBootstrap()`, reusing `ConversationRepository.refreshSessions` on cache miss, and rechecking account/session generation and expiry before navigation (never guessing active device for FCM). Test: `mobile_push_service_test.dart` (`cold tap waits for delayed auth and inventory, refreshes empty cache, and opens remote session once`).
- [x] **Tray identity (numeric IDs):** Restore `request.id` for show and cancel in `FlutterLocalNotificationsAdapter` and remove tag/zero-ID plumbing (`androidTag`, `androidTaggedNotificationId`, `_androidTagsById`, `NotificationCollapseKey.androidTag`). Test: `notification_backend_native_test.dart` (`two concurrent Android local asks keep distinct numeric ids and cancel by numeric id`).
- [x] **Withdrawal (local regression):** Keep the event-ID guard with numeric show/cancel IDs (no tag lookup). Tests: `notification_display_matrix_test.dart` (`a withdrawal for another ask never cancels the newer ask of the session`) and `notification_backend_native_test.dart` (`two concurrent Android local asks keep distinct numeric ids and cancel by numeric id`).
- [x] **Engine handoff (bounded tap FIFO + ack by ID):** Replace the single destructive `pendingLaunch` slot in `SanadPushBridge.kt` with a bounded in-process tap FIFO; `MethodChannelMobilePushTransport` and `MobilePushService` drain it after subscription and acknowledge by `tap_id` after handling, ignoring stale-engine callbacks. Tests: `SanadPushBridgeCoreTest.boundedTapFifoPreservesUnackedTapsAcrossDetachAndIgnoresStaleAck` and `mobile_push_service_test.dart` (`drains queued taps in order, keeps unacked tap on detach, and skips acked replay`).

### G4 - Shared phone tap path (review rounds)

- [x] One serial lane orders drained and live taps, and acknowledges each `tap_id` only after handling completes: `mobile_push_service_test.dart` (`a live tap waits for the drained tap and is acknowledged after it`) passes. The pending snapshot reserves the lane before any live tap enters it, so a tap arriving while the snapshot is being read is handled after the drained taps and acknowledgement order equals tap order: `a live tap arriving before the pending snapshot is handled after it`.
- [x] Origin is exactly one explicitly registered device id from the fresh bootstrap snapshot; hardware identifiers never match, and no match opens only the app: `mobile_push_service_test.dart` (`opening a push session accepts only one explicit registered origin`) passes.
- [x] An interaction resolves against the bootstrap snapshot instead of cached device state: `mobile_push_service_test.dart` (`an interaction resolves against the bootstrap snapshot, not cached state`) and `gateway_connection_cubit_auto_pairing_test.dart` (`the authenticated bootstrap returns the fresh cloud inventory snapshot`) pass.
- [x] Readiness waits for the authenticated bootstrap on Android and iPhone through the same Dart path (the platform branch was removed from `NotificationBridge`); local notification paths are unchanged from `main`.
- [x] A reconnect re-announces an unchanged acknowledged token: `mobile_push_token_registrar_test.dart` (`a reconnect announces an unchanged acknowledged token again`) passes; the stale-withdrawal expectation now counts the re-announcement.
- [x] `SanadPushBridgeCoreTest` passes unchanged (`./gradlew :app:testDebugUnitTest --tests com.eaststarai.sanad.SanadPushBridgeCoreTest`, `BUILD SUCCESSFUL in 3m 50s`): no Kotlin contract change was needed.

### G5 - Joint review round 2 (arrival binding)

- [x] The pending snapshot owns the lane before the live stream enters it: `mobile_push_service_test.dart` (`a live tap arriving before the pending snapshot is handled after it`) passes with tap order equal to acknowledgement order.
- [x] A tap keeps the account generation, origin device, and request id captured at arrival, and a non-null generation must still match at handling: `mobile_push_service_test.dart` (`a queued tap binds to the account generation it arrived under`) passes.
- [x] A decision resolves the same registered origin as an open (exactly one explicit canonical device id, no hardware fallback): `mobile_push_service_test.dart` (`a decision requires the registered origin device, like an open`) passes.
- [x] A decision without a request id only opens the conversation, in the service and in `NotificationActionRouter`: `mobile_push_service_test.dart` and `notification_action_router_test.dart` (`a decision without a request id only opens the conversation`) pass.
- [x] Notification + bootstrap + readiness suite `226 passed` (`13574ms`, queue wait `21621ms`); `fvm flutter analyze` reports `No issues found!` (`4.7s`); guards `28 passed` (`4907ms`).

## Follow-ups

- Legacy plugin intent boundary: move local notification decisions onto a private app-owned `PendingIntent` target preserving real buttons (pre-Android-13 exported `MainActivity`).
- Restart withdrawal reconciliation: reconcile active notifications by ask event identity across restart so a stale withdrawal never cancels a newer ask.

## Acceptance Criteria

- [x] Build without `client/android/app/google-services.json` succeeds, never initializes Firebase, never registers a token, and leaves Settings text and capability honest.
- [x] Build with `client/android/app/google-services.json` applies `google-services`, fetches and emits the FCM token through `SanadPushBridge.onToken`, and forwards foreground messages through `SanadPushBridge.onDisplay`.
- [x] Background and terminated notification taps forward the relay's data extras through `SanadPushBridge.onInteraction(data, "open")` so Dart opens the exact session.
- Moved to card 318 (critic's closing list, 2026-12-23): the joint contract test that feeds the server's real FCM payload through `MobilePushMessage`. Each side is covered by its own payload tests, and the two-phone pilot check of card 306 covers the joint path before anyone is switched on.
- [x] No `google-services.json` is committed or left on disk.

## Definition of Done

- [x] `fvm flutter analyze` and affected unit/widget/guard tests pass in `client/`.
- [x] Both debug APK builds succeed and durations are recorded.
- [x] `ruby scripts/ci/check_plan_numbers.rb` and `ruby scripts/ci/check_done_gates.rb main` pass with `LC_ALL=en_US.UTF-8`.
- [x] Owning docs updated; mismatches reported.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | gemini-helium-high (terminal) | 17.0 | 0.0 | - | route terminal-only |
| writer | gemini-helium-high (terminal) | 0.8 | 0.0 | - | route terminal-only |
| writer | gemini-helium-high (terminal) | 13.8 | 0.0 | - | route terminal-only |
| writer | gemini-helium-high (terminal) | 0.5 | 0.0 | - | route terminal-only |
| writer | gemini-helium-high (terminal) | 23.2 | 0.0 | - | route terminal-only |
| writer | 411a17e1-393e-4c59-b1fa-88575db044ed/subq-savant-1.4-free (terminal) | 106.4 | 17.0 | provider limit or slowness, resources or environment, rework round, unclassified | 2 attempts; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; route terminal-only; cause retrying; cause retrying; cause retrying; route terminal-only; provider limit or slowness 2.5m; resources or environment 0.8m; rework round 11.6m; unclassified 2.1m |
| reviewer r1 [review-305-android-push] | 72a58d55-61e8-427d-b780-bb1a6d9fbf11/gpt-6.2-sol (terminal) | 6.8 | 0.4 | provider limit or slowness, unclassified | cause retrying; route terminal-only; provider limit or slowness 0.3m; unclassified 0.1m |
| reviewer r2 [review-305-android-push] | 72a58d55-61e8-427d-b780-bb1a6d9fbf11/gpt-6.2-sol (terminal) | 3.9 | 16.8 | rework round | route terminal-only |
| reviewer r1 [review-305-android-push-r3] | 72a58d55-61e8-427d-b780-bb1a6d9fbf11/gpt-6.2-sol (terminal) | 13.3 | 8.6 | unclassified | route terminal-only |
| reviewer r2 [review-305-android-push-r3] | a51b285d-c36d-403f-b7f1-9b8acdbd420f/gpt-6.2-sol (terminal) | 7.4 | 67.8 | provider limit or slowness, rework round, unclassified | cause retrying; route changed from 72a58d55-61e8-427d-b780-bb1a6d9fbf11/gpt-6.2-sol to a51b285d-c36d-403f-b7f1-9b8acdbd420f/gpt-6.2-sol; route terminal-only; provider limit or slowness 0.3m; rework round 67.5m; unclassified 0.1m |
| reviewer r3 [review-305-android-push-r3] | 6982859f-48cb-4025-9821-1326b7d332bf/deepseek-v4.1-flash (terminal) | 3.6 | 53.0 | provider limit or slowness, rework round, unclassified | cause retrying; cause retrying; route changed from a51b285d-c36d-403f-b7f1-9b8acdbd420f/gpt-6.2-sol to 6982859f-48cb-4025-9821-1326b7d332bf/deepseek-v4.1-flash; route terminal-only; provider limit or slowness 0.5m; rework round 52.4m; unclassified 0.1m |
| critic | 72a58d55-61e8-427d-b780-bb1a6d9fbf11/gpt-6.2-sol (terminal) | 3.4 | 0.0 | - | route terminal-only |

Estimate vs actual: time 45m vs 251.2m wall; lines 140 vs 3417; weight 5 vs -; review rounds 5
