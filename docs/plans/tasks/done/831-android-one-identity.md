---
base_branch: main
merge_into: main
size: M
weight: 5
estimate_lines: 420
estimate_time: 150m
estimate_rationale: "M by three owners (Kotlin bridge/core, Dart adapter/service, docs) with one platform asymmetry; weight 5 by red-first tests on both identities, JVM tests, analyzers, guards, and the emulator-only rows that cannot run here."
---

# One identity for the two Android copies of an ask notification (card 460)

## Goal

On Android, the copy the relay posts and the copy the Client posts for the same ask
share one tray identity `(tag = session:kind@request_id, id = 0)`, so the later copy
replaces the earlier one, one withdrawal removes whichever copy is shown in either
arrival order (also while the app is closed), and a tap on either copy opens its own
conversation.

## Locked decisions and scope

1. **The server identity is fixed and read-only.** The relay builds
   `android.notification.tag = session:kind@request_id` and sends no notification id
   (`backend/app/services/push_providers.py` `_android_ask_tag`/`build_fcm_body`, commit
   `4745e4f9`; the checked-out backend HEAD has no push module, so it was read from its
   history without checkout). FCM 24.1.1 posts it with `notify(tag, 0, ...)`
   (`CommonNotificationBuilder.createNotificationInfo` constructs `DisplayNotificationInfo`
   with id 0). The Client must match that identity and the server must not change.
2. **The plugin cannot express the identity safely.** `flutter_local_notifications`
   accepts the tag but derives the content `PendingIntent` request code from the
   numeric id and the action request codes from `id * 16 + index`
   (`FlutterLocalNotificationsPlugin.createNotification`). With id 0 every ask's
   tap and Allow/Deny would share one `PendingIntent` and retarget the newest
   payload; task 719 already reverted exactly that. Therefore the ask copy is
   posted natively on Android under the relay identity, with one request code per
   ask and action, and the plugin stays the fallback.
3. **Native copy contract (Android):** `postAskCopy` on
   `com.eaststarai.sanad/mobilePush` receives `tag`, `title`, `body`,
   `channel_id`, `sound`, `actions` (`id`, `label`), and the canonical
   `envelope`. It posts `notify(tag, 0, ...)`, sets `onlyAlertOnce` so the
   Client copy never alerts when it updates the relay copy, and builds tap
   intents that route through the existing bounded tap FIFO (`sanad_envelope` +
   `sanad_local_ask` + `sanad_action_id`). A build without `google-services.json`
   keeps working: the local marker is not gated on Firebase.
4. **Fallback:** no request id (no tag), no envelope, or a failed native post
   falls back to today's plugin presentation unchanged.
5. **Withdrawal:** the tag is the common identity, so the existing native
   withdrawal (all tray entries under the tag) and the delivered-ask removal
   cover both copies. The Client's own cancel uses tray id 0 for a tagged ask.
   An app update leaves nothing orphaned: an old copy under any id is still
   matched by its tag and by the tray read-back.
6. **Out of scope:** iOS/macOS/Windows/Linux behavior, the relay, the
   `feat/828-origin-device-first` region of `NotificationService` before dedupe,
   and any emulator/device run (recorded for the live test).

## Gates

### G0 - Task record
- [x] Write this task file and commit it.

### G1 - Red tests
- [x] Dart: an Android ask copy is posted under the relay identity `(tag, 0)`
      through the native channel, and its withdrawal cancels that identity.
- [~] Kotlin JVM: the ask tray identity is `(tag, 0)`, request codes are stable and
      distinct per ask and action, and a withdrawal selects every id under its tag.
      The suites exist and pass, but the core did not exist before this branch, so
      the recorded red-first evidence is the Dart identity test above.

### G2 - Implementation
- [x] Kotlin `SanadAskCopy` core model/parser/request codes and bridge post,
      intent construction, and local-ask intent ingress.
- [x] Dart adapter: native post on Android, tray-id-0 cancel for a tagged ask;
      service gate no longer requires the iOS collapse identifier.

### G3 - Documentation
- [x] Update `docs/technical/mobile_push_delivery.md` and
      `client/lib/features/notifications/AGENTS.md` where the identity sentences
      become wrong.

### G4 - Verification and delivery
- [x] Focused Dart suites with durations, Kotlin JVM tests, `fvm flutter analyze`,
      `client/test/guards`.
      `notification_backend_native_test.dart` passed (25 tests, 3.1s); guards plus
      `mobile_push_service_test.dart`, `notification_display_matrix_test.dart` and
      `notification_push_wakeup_dedupe_test.dart` passed together (116 tests,
      19.4s, queue wait 100s); the JVM suites passed (`SanadAskCopyCoreTest` 6,
      `SanadPushBridgeCoreTest` 9, build 57s with `--no-daemon`); the analyzer is
      clean (10.7s).
- [x] Root landing checks (`check_plan_numbers.rb`, `check_done_gates.rb main`).
- [x] Move this task to `docs/plans/tasks/done/`, update `docs/llms.txt`, commit locally.

## Acceptance Criteria

- [x] Given an ask with a request id, when the Client presents it on Android, then
      the tray entry is `(session:kind@request_id, 0)`, the same identity the relay
      posted, and the Client copy is `onlyAlertOnce`.
- [x] Given two asks in the tray, when either copy is tapped or its action pressed,
      then the interaction names that ask's own envelope and action.
- [x] Given an answer, when the withdrawal runs, then every copy under the ask tag is
      removed in both arrival orders, including copies painted while the app was
      closed.
- [x] Given iOS, macOS, Windows, or Linux, when the change ships, then those paths
      behave as before.
- [~] Automated coverage proves the identity and the withdrawal selection; the
      device-only rows are listed for the live test. The identity and selection are
      covered; the emulator rows are listed in the hand-off report.

## Definition of Done

- [x] Focused suites, Kotlin JVM tests, analyzer, guards, and landing checks pass with durations recorded.
- [x] Owned docs match the code.
- [x] Task file moved to `docs/plans/tasks/done/` and indexed in `docs/llms.txt`.
- [x] Local commit only; no push, no PR, no attribution lines, no tracker update, no runtime started.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | 6982859f-48cb-4025-9821-1326b7d332bf/subq-savant-1.4 (terminal) | 81.0 | 0.0 | - | route terminal-only |
| reviewer r1 [review-831-android-one-identity] | 72a58d55-61e8-427d-b780-bb1a6d9fbf11/gpt-6.2-sol (terminal) | 1.8 | 25.7 | provider limit or slowness | route terminal-only |
| reviewer r2 [review-831-android-one-identity] | 411a17e1-393e-4c59-b1fa-88575db044ed/deepseek-v4.1-flash (terminal) | 12.7 | 0.1 | rework round | route changed from 72a58d55-61e8-427d-b780-bb1a6d9fbf11/gpt-6.2-sol to 411a17e1-393e-4c59-b1fa-88575db044ed/deepseek-v4.1-flash; route terminal-only |
| reviewer r1 [review-831-android-one-identity-r2] | 411a17e1-393e-4c59-b1fa-88575db044ed/deepseek-v4.1-flash (terminal) | 6.1 | 0.0 | - | route terminal-only |

Estimate vs actual: time 150m vs 128.8m wall; lines 420 vs 862; weight 5 vs -; review rounds 3
