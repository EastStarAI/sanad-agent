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
- [x] Extend unit tests in `client/test/unit/features/notifications/mobile_push_message_test.dart` for the relay's exact flat FCM `data` payload shape.
- [x] Confirm Settings text and capability answer stay true in both builds.
- [x] Update `docs/technical/mobile_push_delivery.md`, `client/lib/features/notifications/AGENTS.md`, and `docs/plans/tasks/174c-mobile-push-delivery.md`.
- [x] Build debug APK without `google-services.json` (`303s`, no Google Services resources) and with a temporary dummy `google-services.json` (`32s`, generated `google_app_id`/`gcm_defaultSenderId`/`project_id`), then delete the dummy file.
- [x] Run `fvm flutter analyze` (no issues), notification tests (`267 passed`), `client/test/guards` (`27 passed`), `check_plan_numbers.rb`, and `check_done_gates.rb main`.
- [x] Drop flat FCM fallback from `MobilePushMessage` (§7.11 requires `sanad_envelope`).
- [x] Bind/unbind `SanadPushBridge` channels per `FlutterEngine` (`MainActivity.cleanUpFlutterEngine`) with JVM lifecycle tests covering cold, warm, recreated, overlapping, and forged-intent guards.
- [x] Pair Android local notifications with `tag = "<session_id>:<kind>"` and `id = 0` to match FCM `CommonNotificationBuilder`.
- [x] Gate launcher intents on configured Firebase, forward only `sanad_envelope` with `action_id = "open"`, require `AuthAuthenticated` in `MobilePushService.handleInteraction`, and refuse unknown sessions in `NotificationSessionOpener.openSession` (removing `activeDeviceId` fallback).
- [!] Live Android emulator check with real Firebase project (owner-run).

## Acceptance Criteria

- [x] Build without `client/android/app/google-services.json` succeeds, never initializes Firebase, never registers a token, and leaves Settings text and capability honest.
- [x] Build with `client/android/app/google-services.json` applies `google-services`, fetches and emits the FCM token through `SanadPushBridge.onToken`, and forwards foreground messages through `SanadPushBridge.onDisplay`.
- [x] Background and terminated notification taps forward the relay's data extras through `SanadPushBridge.onInteraction(data, "open")` so Dart opens the exact session.
- [x] Automated test proves `MobilePushMessage` parses the relay's flat `routing_data()` shape (`event_id`, `request_id`, `session_id`, `kind`, `urgency`, `action_*`).
- [x] No `google-services.json` is committed or left on disk.

## Definition of Done

- [x] `fvm flutter analyze` and affected unit/widget/guard tests pass in `client/`.
- [x] Both debug APK builds succeed and durations are recorded.
- [x] `ruby scripts/ci/check_plan_numbers.rb` and `ruby scripts/ci/check_done_gates.rb main` pass with `LC_ALL=en_US.UTF-8`.
- [x] Owning docs updated; mismatches reported.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---|---|---|---|

Estimate vs actual: time -; lines -; weight -; review rounds -
