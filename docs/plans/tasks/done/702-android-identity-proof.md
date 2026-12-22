---
base_branch: main
merge_into: main
size: S
weight: 2
estimate_lines: 50
estimate_time: 30m
estimate_rationale: "S by files touched (two workflows, one operations page, task plan and index); weight 2 by one red-to-green ownership guard and offline validator checks."
---

# One Android Identity Proof for Release Build and Store Upload (Card 98)

## Goal
`release.yml`'s `client-android` job proves the Android release artifact set through the same shared owner (`client/release/android/verify_android_release.sh`) that `play-upload.yml` and `client/release/android/build_signed_aab.sh` already call, and the `ci.yml` ownership guard rejects any direct `apksigner` call in `client-android`.

## Locked decisions and scope
- Card 98 (`Issue #469`) evidence re-pinned from `008dbe6a` to `a362aac2`:
  - Inline verification: `.github/workflows/release.yml:1136-1137` (was `:1019-1022`).
  - Shared owner: `client/release/android/verify_android_release.sh:1-208`.
  - Existing callers: `.github/workflows/play-upload.yml:225-230` (was `:225`) and `client/release/android/build_signed_aab.sh:99,122-129` (was `:28`).
  - Existing CI guards: `.github/workflows/ci.yml:1316-1317` (was `:1161-1162`) and `:1414` (was `:1214`).
- **D1 (closed 2026-11-15) — Expected identity passed by the release job:** card 98 selected both expected signer certificate and package + version from `release/release-contract.json`, under the assumption that `verify_android_release.sh` accepts an expected certificate pin. It does not: it verifies `client/android/app/build.gradle` `applicationId`, APK signature integrity (`apksigner verify --verbose`), APK badging (`package`, `versionName`, `versionCode`), and APK-vs-AAB signer certificate equality (`keytool -printcert -jarfile`). No expected signer certificate fingerprint exists in the repository, workflows, or `release/release-contract.json`. Under least code (no new script, job, secret, or input; change the shared script only if the job cannot call it otherwise), `client-android` calls `verify_android_release.sh` unchanged in the shape `play-upload.yml` uses, passing `--package com.eaststarai.sanad`, `--version-name` (`needs.validate.outputs.version`), `--version-code` (`needs.validate.outputs.build`), `--apk`, and `--aab` (with `ARTIFACT_VERSION` for the filename so RC and Stable tags both match `pubspec.yaml`). Pinning an external expected signer fingerprint is recorded as a follow-up.
- **D2 (closed 2026-11-15) — Guard strength:** grep-based workflow-ownership check next to the existing one in `.github/workflows/ci.yml` covering `.github/workflows/release.yml`'s `client-android` job: it must invoke `bash client/release/android/verify_android_release.sh` and must not invoke `apksigner`.
- Out of scope: new scripts, jobs, secrets, or inputs; modifying `client/release/android/verify_android_release.sh`; running a real Android release build or triggering GitHub workflows.

## Gates

### G1 — Task plan
- [x] Write `docs/plans/tasks/702-android-identity-proof.md` with re-pinned line numbers, locked decisions, gates, acceptance criteria, and an empty Timing table.
- [x] Commit locally.

### G2 — Red ownership guard
- [x] Extend the existing workflow-ownership guard in `.github/workflows/ci.yml` so `client-android` in `.github/workflows/release.yml` must call `bash client/release/android/verify_android_release.sh` and must contain no `apksigner` call.
- [x] Run the guard against unchanged `.github/workflows/release.yml` and record the failing output: exit 1, `::error::client-android in release.yml must not invoke apksigner directly.`
- [x] Commit locally.

### G3 — Shared proof in release workflow
- [x] Remove the inline `apksigner` command from `.github/workflows/release.yml`'s `client-android` job and add a `Verify signed Android artifacts` step calling `bash client/release/android/verify_android_release.sh` in the shape `.github/workflows/play-upload.yml` uses.
- [x] Commit locally.

### G4 — Green verification
- [x] Run the extended ownership guard (30 ms, exit 0) plus negative checks proving an injected `apksigner` call (24 ms) or a missing shared-script call (23 ms) is rejected.
- [x] Run `client/release/android/test_verify_android_release.sh` (1063 ms), `test_build_signed_aab.sh` (88 ms), `check_workflow_fork_guards.rb` (115 ms), `test_workflow_fork_guards.sh` (830 ms), `test_hosting_envelope.rb` (67 ms), `test_release_macos_gate.sh` (838 ms), YAML checks (`release.yml` 51 ms, `ci.yml` 48 ms), and `actionlint -shellcheck=` (exit 0; plain `actionlint` exit 1, 458 ms, only pre-existing shellcheck hints outside edited lines).
- [x] Commit Gate 4 results.

### G5 — Docs and archive
- [x] Update `docs/operations/release_and_signing.md` only where it is now wrong.
- [x] Move this task file to `docs/plans/tasks/done/702-android-identity-proof.md` and index it in `docs/llms.txt`.
- [x] Commit locally.

## Acceptance Criteria
- [x] `.github/workflows/release.yml`'s `client-android` job contains no direct `apksigner` invocation and calls `bash client/release/android/verify_android_release.sh` for the built APK and AAB with `--package`, `--version-name`, and `--version-code`.
- [x] `.github/workflows/ci.yml`'s ownership guard fails when `client-android` contains an `apksigner` call or drops the shared-script invocation.
- [x] `client/release/android/test_verify_android_release.sh` and the applicable `ci.yml` workflow validators pass locally.
- [x] `docs/operations/release_and_signing.md` names the shared script as the single identity owner for both the release build and the store upload.
- [x] Task plan moved to `docs/plans/tasks/done/702-android-identity-proof.md` and indexed in `docs/llms.txt`.

## Definition of Done
- [x] Red guard observed before fixing `release.yml`, green afterwards.
- [x] All local checks run with durations recorded; unproven real-release-build scope stated plainly.
- [x] Committed locally on `fix/98-android-identity-proof` with no push and no attribution lines.

## Round 2 (coordinator decisions, 2026-12-22)
- **D1 revised:** This task checks package, version, APK signature integrity, and that the APK and AAB carry the same signer. No expected signer certificate exists in the repository, and Google Play itself refuses a bundle signed with another upload key; do not add a secret, input, or pin.
- **Guard tightened:** `.github/workflows/ci.yml`'s `client-android` ownership guard must require an uncommented command line calling `bash client/release/android/verify_android_release.sh` (a commented-out call must fail) and include an in-step negative check covering restored inline `apksigner`, missing call, and commented-out call.
- [x] Reviewer commit `7a2f595b` (`client/release/android/verify_android_release.sh` caller comment) kept.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | gemini-helium-high (terminal) | 3.0 | 5.1 | seat wait | route terminal-only |
| reviewer r1 [review-98-android-identity] | a51b285d-c36d-403f-b7f1-9b8acdbd420f/gpt-6.2-sol (terminal) | 2.9 | 15.7 | seat wait | route terminal-only |
| writer r2 | gemini-helium-high (terminal) | 0.7 | 6.3 | seat wait | route terminal-only |
| reviewer r2 [review-98-android-identity] | a51b285d-c36d-403f-b7f1-9b8acdbd420f/gpt-6.2-sol (terminal) | 1.6 | 11.1 | seat wait, rework round | route terminal-only; seat wait 0.9m; rework round 10.1m |

Estimate vs actual: time 30m vs 39.8m wall; lines 50 vs 123; weight 2 vs -; review rounds 2
