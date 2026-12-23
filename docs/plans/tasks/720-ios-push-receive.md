---
base_branch: feat/305-android-push
merge_into: main
size: M
weight: 5
estimate_lines: 180
estimate_time: 120m
estimate_rationale: "M by one Swift delegate, the iOS entitlement, release-script guard, docs, and one simulator build; weight 5 because device behavior needs the owner-held signing profile and a live tester."
---

## Goal

An iPhone Client that receives the relay's APNs alert for a Sanad notification
turns it into exactly one visible notification, or one routed action, on the same
rules Android already follows: the Dart pipeline owns presentation, an
interaction may only open an existing session of the signed-in account, and a
notification never answers a permission or a question by a plain tap.

## Locked Decisions and Scope

- `aps-environment` (`development`) returns to `client/ios/Runner/Runner.entitlements`
  with its explanatory comment. A distribution profile upgrades it to
  `production` at signing time.
- **Owner gate (met 2026-12-22, card 312):** Push Notifications is enabled on the
  Apple App ID and a new App Store profile with the Push grant exists. The profile
  must reach the release secrets before the first store build that uses it.
- The native delegate is not a second presentation owner. A foreground remote
  notification is forwarded to the existing Dart pipeline (`MobilePushService`)
  and the operating system copy is suppressed, so the single entry carries the
  copy that comes over the socket and is deduplicated against it by `event_id`.
- Token callbacks keep the Flutter plugin chain; the delegate is installed at
  launch so a tap that started the process cannot arrive before it.
- No new authorization path: every action still resolves through
  `tool_permission_response`, and `NotificationSessionOpener.openSession` still
  refuses a session absent from the signed-in account's cached devices.
- Out of scope: no simulator boot, no device signing, no Apple account, no
  Keychain, no secret file, no Kotlin edit (the Android branch is in review).

## Gates

### G0 - Discovery
- [x] Read `docs/technical/communication_protocols.md` §7.11, `mobile_push_delivery.md`,
      `client/ios/Runner/AppDelegate.swift`, `SceneDelegate.swift`, `Info.plist`,
      the Dart push pipeline, `SanadPushBridge.kt` (read-only), and the iOS release scripts.
- [x] Record what the relay sends (§7.11: aps alert, `sanad_envelope`, top-level `session_id`).

### G1 - Entitlement and release verification
- [x] Restore `<key>aps-environment</key><string>development</string>` with its comment.
- [x] State whether `client/release/ios/*.sh` checks the signed app's entitlement:
      `build_signed_ipa.sh` already checks the signed app's Associated Domains and the
      embedded profile's identity and grant; `upload_ipa.sh` checks only the SDK.
- [x] Extend that existing check with the `aps-environment` assertion, pipeline contract test
      first (red before the script change, green after).

### G2 - Native delegate repair
- [x] Forward a foreground arrival to Dart and suppress the OS copy (one entry, socket copy);
      `setVisibleSession` stays an accepted no-op, like Android.
- [x] Confirm registration, rotation, and failure callbacks reach Dart through the bridge's
      token event (the plugin chain is unchanged; the callbacks cannot call `super` because
      `FlutterAppDelegate` does not declare them).
- [x] Install the notification delegate at launch, and keep the idempotent engine-init install,
      so a tap that started the process cannot arrive before the delegate.
- [x] Confirm cold and warm taps, action buttons, and the withdraw path; document the limits.
      No runnable native test exists on this host (RunnerTests needs a booted simulator), so
      the delegate change is proven by the build and left to the live tester.

### G3 - Build proof
- [x] `fvm flutter build ios --simulator --debug --dart-define-from-file=config/prod.json` once:
      `125s` wall (`Xcode build done 116.5s`), `✓ Built build/ios/iphonesimulator/Runner.app`,
      no Podfile change (the Rust proc-macro error did not occur).
- [!] Prove the built app carries `aps-environment`: the simulator app is ad-hoc signed with an
      empty entitlements dictionary (`codesign -d --entitlements :-` returns `<dict></dict>`;
      Associated Domains is absent too, and no `.xcent` exists in the build output), because
      Flutter never applies app entitlements to a simulator build. The entitlement is proven in
      source, wired into all three Xcode configurations, and enforced by the signed-IPA check;
      the artifact-level proof needs a signed build after the owner gate.

### G4 - Tester payload and docs
- [x] Write the exact §7.11 payload for `xcrun simctl push` for the tester, and prove it parses
      through `MobilePushMessage`/`NotificationPayload` (kind, session, request, event, actions).
      Its `sim-311-session` id is a placeholder: a tap fails closed until the tester replaces
      it with a session already cached for the signed-in account.
- [x] Update `docs/technical/mobile_push_delivery.md` (prerequisite table, foreground rule,
      withdraw limit).
- [!] Live simulator/device verification of foreground, background, terminated, action, and
      withdraw cases. Owner: tester with a booted simulator and a renewed profile.

### G5 - Shared tap queue and delegate ownership (review rounds)

- [x] The delegate is installed at launch, before the engine, and the tap FIFO is process state, so a tap that starts the process is kept and drained by the next engine through `takePendingInteractions`; `takeInitialMessage` is a non-destructive peek of the first queued tap.
- [x] The iOS FIFO is bounded (16, oldest first), carries a generated `tap_id`, and removes a tap only from `ackInteraction`, the same contract as Android.
- [x] Each system completion handler is owned by the first delegate that responds to it, even when it answers later; the bridge completes it itself only when nobody responds and never answers early with an empty result. `SanadPushCoreTests` (`testCompletionBelongsToTheFirstResponderEvenWhenItAnswersLater`, `testAResponderThatNeverAnswersIsNotAnsweredFor`, `testForwardedPresentationOptionsAreDeliveredUnchanged`, `testTwoAnswersFromOneHandlerCompleteOnce`) pass on the host; the RunnerTests bundle needs a booted simulator.
- [x] iOS approval actions carry `DarwinNotificationActionOption.authenticationRequired`, and the plain tap carries none: `notification_backend_native_test.dart` (`iOS decision actions require the phone to be unlocked`) passes.
- [x] Registration success and failure callbacks still reach the plugin chain (super call) after the bridge records the token; a reconnect re-announces an unchanged token (Dart registrar test above).
- [x] `fvm flutter build ios --simulator --debug --dart-define-from-file=config/prod.json` succeeds with the reworked delegate: the first attempt failed to compile (`tokenPayload` used without `Self`; 102.3s), and the fixed rebuild reports `Xcode build done 23.9s` (incremental) and `✓ Built build/ios/iphonesimulator/Runner.app`.

### G6 - Joint review round 2 (one FIFO, one owner)

- [x] `SanadPushCore` holds one bounded FIFO (16, oldest first) and the process token; the shared `pendingMessages`, `pendingTaps`, `nextTapId`, and mutable `eventSink` are deleted from the bridge.
- [x] Sink, drain, and acknowledgement belong to the active engine binding; a superseded engine's listen, cancel, drain, and ack are ignored: `SanadPushCoreTests` (`testAttachReplacesTheEngineAndIgnoresSupersededCalls`, `testAcknowledgeOnlyFromTheActiveEngine`, `testListenAndCancelAreScopedToTheActiveEngine`, `testOneBoundedFifoKeepsTheNewestTapsInOrder`) pass.
- [x] A display is delivered only to a listening engine and dropped otherwise; no unbounded second queue exists.
- [x] The queue and completion rules are a pure Foundation type, compiled and tested without a phone: `swift test --package-path /tmp/sanad-push-host` executes `client/ios/RunnerTests/SanadPushCoreTests.swift` against `client/ios/Runner/SanadPushCore.swift` through a temporary SwiftPM package mirroring the `Runner` module: `10 tests, 0 failures`, `14.959s` wall including build.
- [x] `fvm flutter build ios --simulator --debug` succeeds after the refactor: `Xcode build done 28.3s`, `✓ Built build/ios/iphonesimulator/Runner.app`.
- [!] Execute the RunnerTests bundle: needs a booted simulator. `client/ios/RunnerTests/SanadPushCoreTests.swift` is ready in the target; the owner will run it.

## Acceptance Criteria

- [x] `client/ios/Runner/Runner.entitlements` carries `aps-environment = development`, is
      referenced by all three Xcode configurations, and is the file the signed-IPA check reads.
      (The simulator artifact carries no entitlements at all; see G3.)
- [x] A signed IPA whose app or profile lacks `aps-environment` fails the release check with a
      message naming the Push capability.
- [x] In the foreground, one remote notification produces at most one visible entry, and the
      entry is the Dart-presented one for the canonical envelope (the system copy is suppressed
      and the arrival joins the existing `event_id` dedupe).
- [x] A push interaction while signed out, or for an unknown session, changes nothing (the
      shared Dart rules already enforce it; no second authorization path was added).
- [x] The simulator build completes and its duration is recorded.

## Definition of Done

- [x] `fvm flutter analyze` clean in `client/` (`No issues found!`).
- [x] Affected notification tests (`272 passed`) and `client/test/guards` (`28 passed`) pass
      through the shared runner.
- [x] `ruby scripts/ci/check_plan_numbers.rb` and `ruby scripts/ci/check_done_gates.rb main`
      pass with `LC_ALL=en_US.UTF-8`.
- [x] Owning docs updated in the same change.
- [x] Local commits only, no push.
- [ ] Task file stays in the active folder until the live check on a real iPhone (G4) is recorded; it runs with the two-phone pilot of card 306.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | 6982859f-48cb-4025-9821-1326b7d332bf/subq-savant-1.4-free (terminal) | 50.0 | 0.9 | unclassified | cause provider_unavailable; cause auto_resume; route terminal-only; unclassified 0.9m |
| reviewer r1 [review-311-ios-push] | 72a58d55-61e8-427d-b780-bb1a6d9fbf11/gpt-6.2-sol (terminal) | 15.2 | 0.0 | - | route terminal-only |

Estimate vs actual: time 120m vs 66.5m wall; lines 180 vs 3417; weight 5 vs -; review rounds 1
