---
base_branch: main
merge_into: main
size: M
weight: 3
estimate_lines: 180
estimate_time: 45m
estimate_rationale: "M across iOS Swift, Android Kotlin, shared Dart notification adapter/cubit/bridge, focused tests, and docs; weight 3 by platform verification and one iOS profile build."
---

## Goal

Report undecided notification permission honestly on iOS and Android 13+, and ask for notification permission once automatically on phones after sign-in in the foreground when it was never asked, leaving desktop and web Settings-only.

## Locked Decisions and Scope

1. iOS handles `checkNotificationAuthorization` on `com.eaststarai.sanad/permissions` in `client/ios/Runner/AppDelegate.swift` (no `project.pbxproj` or `Info.plist` edit, no new package); Dart shares one native authorization read across macOS, iOS, and Android.
2. Owner decision (card 356): on iOS and Android, Sanad asks once automatically after sign-in, while in the foreground, only when permission was never asked. After a refusal it never asks automatically again; Settings remains the way to turn it on. macOS, Windows, Linux, and web stay Settings-only.
3. The automatic ask reuses `NotificationSettingsCubit.requestPermission()` (no second path, no pre-prompt screen) and never disturbs start or sign-in on failure.
4. Android 13+ (API 33+): `areNotificationsEnabled()` returns `false` both before the first ask and after refusal; distinguish API 33+ on the same permissions channel and keep "asked once" durable across restarts using `notifications_permission_requested`. Android 12 and earlier have no runtime prompt and stay unchanged.
5. Update the stale "explicit Settings action" comment in `client/ios/Runner/AppDelegate.swift` and the matching statements in owning docs and contract files.
6. Out of scope: push registration, tokens, relay, Agent, device/simulator installs, pushing, or opening a PR.

## Gates

### G0 — Task plan and index
- [x] Write `docs/plans/tasks/750-phone-notification-permission.md` and add its line in `docs/llms.txt`; commit.

### G1 — Native authorization reads and shared Dart adapter
- [x] Add `checkNotificationAuthorization` on `com.eaststarai.sanad/permissions` in `client/ios/Runner/AppDelegate.swift` and update the stale `ensureRegistration` comment.
- [x] Add `checkNotificationAuthorization` on `com.eaststarai.sanad/permissions` in `client/android/app/src/main/kotlin/com/eaststarai/sanad/MainActivity.kt` (API 33+ only; API 32- unchanged; cleared in `cleanUpFlutterEngine`).
- [x] Share `_readNativeAuthorization()` with its 5 s timeout across macOS, iOS, and Android in `client/lib/features/notifications/infrastructure/notification_backend_native.dart`, keeping plugin fallbacks and returning Android's direct boolean request result; update stale iOS comment.

### G2 — Automatic once-only mobile ask
- [x] Keep iOS `needsPermissionRequest` truthful while native status is `unknown` in `client/lib/features/notifications/presentation/bloc/notification_settings_state.dart`.
- [x] Add `ensureMobilePermissionPrompted` and Android 13+ `wasPermissionRequested` normalization in `client/lib/features/notifications/presentation/bloc/notification_settings_cubit.dart`.
- [x] Wire `ensureMobilePermissionPrompted` in `client/lib/features/notifications/presentation/notification_bridge.dart` after pipeline load, on sign-in, and on foreground resume, guarded so failures never disturb start or sign-in.

### G3 — Tests and docs
- [x] Extend `client/test/unit/features/notifications/notification_backend_native_test.dart` for iOS (`notDetermined`, `denied`, `granted`, fallback) and Android (API 33+ `notDetermined`, `granted`, fallback, direct request result).
- [x] Extend `client/test/unit/features/notifications/notification_settings_cubit_test.dart` for automatic ask once after sign-in, not before sign-in, not in background, not while loading, not again after refusal or restart, not on macOS, iOS interrupted ask, and Android 13+ asked-and-refused.
- [x] Update `client/lib/features/notifications/AGENTS.md`, `docs/technical/mobile_push_delivery.md`, and `docs/plans/tasks/174c-mobile-push-delivery.md`.

### G4 — Verification and landing checks
- [x] Run focused notification tests with `sanad-dev test`, `fvm flutter analyze`, and `sanad-dev test -- test/guards` in `client/`.
- [x] Run `fvm flutter build ios --profile --no-codesign --dart-define-from-file=config/prod.json` once from `client/`.
- [x] Confirm latest local `main` is merged (re-run focused tests if updated), run `check_plan_numbers.rb` and `check_done_gates.rb main`, leave a clean worktree, and write `REPORT.md`.

## Acceptance Criteria

- [x] On iOS, `.notDetermined` maps to `unknown` (Settings shows Enable), `.denied` maps to `denied` (Settings shows Open system settings), and `.authorized`/`.provisional`/`.ephemeral` map to `granted`; missing native answer falls back to the plugin.
- [x] On Android 13+, ungranted before first ask maps to `unknown` and after a recorded ask maps to `denied` across restarts; Android 12 and earlier stay unchanged.
- [x] On iOS and Android, Sanad asks once automatically through `NotificationSettingsCubit.requestPermission()` only after sign-in, while in the foreground, after initial load, and only when never asked; refusal, restart, and macOS/desktop/web never auto-ask.
- [x] `fvm flutter analyze`, focused tests, client guards, and the unsigned iOS profile build succeed.

## Definition of Done

- [x] All gates ticked and committed in order.
- [x] Analyzer, focused tests, client guards, iOS profile build, and plan/done-gate checks pass.
- [x] Clean worktree with no push and no PR; report written.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | gemini-helium-high (terminal) | 22.1 | 0.0 | - | route terminal-only |
| reviewer r1 [review-750-ios-permission] | 6982859f-48cb-4025-9821-1326b7d332bf/deepseek-v4.1-flash (terminal) | 16.4 | 0.0 | - | route terminal-only |

Estimate vs actual: time 45m vs 38.9m wall; lines 180 vs 605; weight 3 vs -; review rounds 1
