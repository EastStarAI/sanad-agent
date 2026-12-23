---
title: "Android phone app is portrait only"
card: 393
base_branch: main
merge_into: main
size: S
weight: 1
estimate_time: 20m
estimate_lines: 6
estimate_rationale: "S by one manifest line, one existing test assertion, one doc line and one APK build; weight 1 by a single native manifest surface."
---

# Android phone app is portrait only

## Goal

The Android phone app holds portrait, matching iPhone, while tablets keep their
current behaviour. iOS needs nothing: `client/ios/Runner/Info.plist` already
declares portrait only for iPhone and every orientation for iPad.

## Locked decisions and scope

- Owner decision (card 393): the phone app is portrait only, like any chat app;
  tablets stay as they are.
- Smallest native change: `android:screenOrientation="portrait"` on
  `.MainActivity` in `client/android/app/src/main/AndroidManifest.xml`. No Dart
  orientation code.
- Tablets are not locked at this project's target SDK. The Client targets API
  36 (Flutter 3.47.0 default `targetSdkVersion`, `FlutterExtension.kt`), and for
  apps targeting Android 16 (API 36) the system ignores `screenOrientation` on
  displays with smallest width >= 600dp: tablets, inner displays of large
  foldables and desktop windowing. Source:
  https://developer.android.com/develop/adaptive-apps/guides/app-orientation-aspect-ratio-resizability
  ("The overrides apply to devices with smallest width >= 600dp ...";
  `screenOrientation` `portrait` is listed as ignored). Exceptions are games,
  displays below sw600dp and a user aspect-ratio opt-in, so no tablet code was
  added.
- Known limit: on Android releases before 16 the platform has no large-screen
  override, so the attribute still applies there.

## Gates

### G0 - Discovery
- [x] Confirmed iPhone is portrait only and iPad keeps all orientations, and
      that Android declared no orientation.
- [x] Confirmed target SDK 36 and the large-screen exemption with its source.

### G1 - Implementation
- [x] Added portrait to the main activity.
- [x] Extended the existing manifest contract test
      `client/test/tool/mobile_auth_platform_contract_test.dart`.
- [x] Added one line to `docs/product/client_interface.md`.

### G2 - Verification
- [x] Debug APK built once and the merged manifest contains
      `android:screenOrientation="portrait"`; build output deleted.
- [x] Focused test and Client guards pass.
- [x] `ruby scripts/ci/check_plan_numbers.rb` and
      `ruby scripts/ci/check_done_gates.rb main` pass from the root.

## Acceptance criteria

- [x] Android phones hold portrait.
- [x] Tablets are not locked on Android 16+, where sw >= 600dp ignores the
      attribute.
- [x] No Dart orientation code.
- [x] The existing manifest test fails if the portrait declaration disappears.

## Definition of Done

- [x] Focused test and guards green, and the manifest merges in a debug APK.
- [x] Owning product doc updated.
- [x] Committed on `fix/761-android-portrait`; no push, pull request or tracker
      update.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | 411a17e1-393e-4c59-b1fa-88575db044ed/subq-savant-1.4-free (terminal) | 23.9 | 0.0 | - | route terminal-only |
| reviewer r1 [review-761-android-portrait] | 6982859f-48cb-4025-9821-1326b7d332bf/deepseek-v4.1-flash (terminal) | 5.6 | 0.0 | - | route terminal-only |

Estimate vs actual: time 20m vs 34.7m wall; lines 6 vs 90; weight 1 vs -; review rounds 1
