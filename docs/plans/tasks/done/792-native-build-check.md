---
base_branch: main
merge_into: main
size: M
weight: 3
estimate_lines: 130
estimate_time: 60m
estimate_rationale: "One CI workflow with three gated compile lanes and their aggregate wiring, two skill rules, one task record and one operations-doc update; weight 3 for the workflow contract and the two native toolchains."
---

# Task 792 — Native code is built for its platform before delivery (card 469)

## Goal

A change to a platform's native client file is compiled for that platform before it is reported: the writer runs the compile command and records it, the reviewer refuses without that evidence, and Public CI compiles the platform automatically when that platform's native files or the Client dependency manifests change.

## Locked Decisions and Scope

1. **Native file:** Swift, Objective-C, Kotlin, Java, Gradle, plist, Podfile, CMake, or C++ under `client/<platform>/` (`ios`, `macos`, `android`). The defect this task answers is a Swift private function called from another class in `client/ios/Runner/AppDelegate.swift` that passed its writer and two reviews without compiling.
2. **Writer command (proved on this machine):** iOS `fvm flutter build ios --simulator --debug` (161 s cold in this worktree), macOS `fvm flutter build macos --debug`, Android `fvm flutter build apk --debug` (299 s). The Android build works without the private `google-services.json`: `client/android/app/build.gradle` applies the Google Services plugin only when that file exists.
3. **Writer report:** the command and its result (pass, or the first compiler error) go into the report; generated noise such as `client/ios/Podfile.lock` is restored, never committed.
4. **Reviewer:** does not approve a native platform change without the writer's compile evidence for that platform; it builds it itself when the evidence is missing and it can.
5. **CI gating:** `classify` gains one output per platform (`client_ios`, `client_macos`, `client_android`), set by the changed-path filter it already runs from `client/<platform>/*` or `client/pubspec.yaml`/`client/pubspec.lock`; a Public CI full-matrix run selects all three. See the [current triggers](../../../operations/continuous_integration.md); release tags run the separate release workflow.
6. **CI jobs:** three compile-only jobs — `client-ios-compile` and `client-macos-compile` on `macos-26`, `client-android-compile` on `ubuntu-24.04` — with `actions/checkout@v6` and `./.github/actions/setup-fvm` as elsewhere, no signing, no secrets, no cache, and no app or runtime started. They are ordered inside the D30 hosting envelope (at most two concurrent macOS jobs) and included in `All required checks pass`.
7. **Out of scope:** signed/release builds, store upload, starting any runtime or environment, tracker updates, push or pull request.
8. **Skills:** one sentence each, in the owning section, no new section: `sanad-agentic-developer` requires the compile before the report; `sanad-pull-request-review` blocks approval without the evidence.

## Gates

### G0 — Task plan
- [x] Confirm plan number 792 is free; write `docs/plans/tasks/792-native-build-check.md` with weight 3.

### G1 — Skill rules
- [x] `sanad-agentic-developer` §5: compile the platform before the report, command and result recorded.
- [x] `sanad-pull-request-review` step 5: no approval without that evidence, or build it.

### G2 — CI compile lanes
- [x] Per-platform `classify` outputs from the existing changed-path filter, with the full-matrix fallback.
- [x] Three compile-only jobs, no signing or secrets, ordered inside the D30 envelope.
- [x] `All required checks pass` includes the three results.

### G3 — Proof and checks
- [x] iOS compile command run once on this machine: `fvm flutter build ios --simulator --debug` -> `Runner.app` in 161 s.
- [x] Android compile command run once on this machine without `google-services.json`: `fvm flutter build apk --debug` -> `app-debug.apk` in 299 s.
- [x] Workflow guards, hosting envelope, platform-path fixtures, bundled-skill check, and the affected Agent tool tests pass with their durations recorded in the report.
- [x] `ruby scripts/ci/check_plan_numbers.rb` and `ruby scripts/ci/check_done_gates.rb main` pass from the root.
- [x] Task file moved to `docs/plans/tasks/done/` and `docs/llms.txt` updated.

## Acceptance Criteria
- [x] A pull request changing only `client/ios/Runner/AppDelegate.swift` selects exactly the iOS compile lane, and a change to `client/pubspec.lock` selects all three (proved by running the real classify script on fixture diffs: ios/macos/android each selected only their own lane, the lockfile selected all three, a plain Dart file selected none).
- [x] The compile lanes need no signing identity, secret, or private file, so they can run in a fork pull request (iOS simulator build and the Android APK build were run here without them).
- [x] A failed or missing required compile lane fails `All required checks pass` (the lane result is a REQUIRED entry compared with the job result in the aggregate).
- [x] Both skills carry the rule, and the bundled-skill generator check stays clean (`generate_bundled_skills.dart --check` exit 0, 0.6 s).

## Definition of Done
- [x] Workflow guard tests, hosting envelope, platform-path fixtures, and the workflow-reading Agent tests pass (fork guards 0.05 s, fork-guard fixture 0.7 s, platform paths 0.06 s, hosting envelope 0.07 s with stages 4-6 at 2 macOS or less, 56 workflow-reading tests in 8 s).
- [x] `docs/operations/continuous_integration.md` documents the compile lanes, their gating, and their stage.
- [x] `docs/llms.txt` records the archived task.
- [x] Local commit only: no push, no pull request, no tracker update, no attribution lines.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | 6982859f-48cb-4025-9821-1326b7d332bf/subq-savant-1.4 (terminal) | 15.2 | 0.0 | - | route terminal-only |
| reviewer r1 [review-792-native-build-check] | 6982859f-48cb-4025-9821-1326b7d332bf/deepseek-v4.1-flash (terminal) | 9.0 | 0.0 | - | route terminal-only |

Estimate vs actual: time 60m vs 24.8m wall; lines 130 vs 273; weight 3 vs -; review rounds 1
