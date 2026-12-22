---
base_branch: main
merge_into: main
size: S
weight: 3
estimate_lines: 220
line_ceiling: 105
estimate_time: 3h
estimate_rationale: "S by scope (one local script, one doc section, no product code) and weight 3 by the daily-runtime exposure; under 8 because launchd, codesign and the service CLI already exist and the risky steps (Keychain/TCC, the live switch) are owner-present gates."
---

# 708 - Run the owner's primary Sanad from a signed local production build

## Goal

The owner's daily Sanad comes from a Developer ID-signed local production pair built by one script for a full SHA, and it is switched and updated by an attended runbook with verified backups and a written recovery. No installer code exists.

## Locked Decisions

- **Decision D (card 285) is binding: build only.** `scripts/local_primary/build_macos.sh` builds; the coordinator performs the switch and the updates from the runbook in `docs/operations/release_and_signing.md`. A maintenance window is accepted: an interruption may leave Sanad down or the files mixed, so verified backups and the recovery steps are the safety, not an atomic switch.
- **The build is immutable and never replaced.** One directory per full SHA under `~/.sanad/local-build/<sha>/`; an existing SHA is refused, publishers are serialized by a lock directory, and the manifest (Agent version, commit, digest and Client version) is written last in a unique same-volume staging directory that is renamed into place. The detached checkout and intermediate outputs use `TMPDIR`; attended rollback backups live separately under `~/.sanad/local-build-backups/`.
- **Full SHA, detached checkout, intended publisher.** `--commit` is a full 40-character SHA that resolves to itself, the checkout is detached at it, the expected Developer ID Application identity is required, and the expected team is verified on both staged artifacts.
- **The build reuses the production Client build** (`client/release/macos/build_macos_dmg.sh`) with no skip or config override, sets the three Sparkle automatic keys false, re-signs with `Release.entitlements`, deep-strict verifies the copied app, and checks the embedded Agent version, commit and digest.
- **Failures leave only disposable staging.** A failed build touches neither an existing build nor the running pair.
- **There is no install path in code.** No Home/port/app overrides, PID/HTTP/client helpers, swap, recovery, activation or pruning, and no automated cleanup of backups or builds.
- **Owner gates.** The certificate import, the Always Allow prompt, and consent to the profile writes of `service install` (`~/.zshrc`, `~/.bash_profile`, `~/.bashrc`, `~/.profile`, `~/.zprofile`, `~/.local/bin/sanad` link) are the owner's.

## Gates

### G0 - Owner signing import and consent (owner; blocks G1)

- [ ] owner opens `Sanad-Developer-ID-Application.p12` in Finder and types its password in the system window.
- [ ] owner answers the first `codesign` prompt with Always Allow.
- [ ] owner: `security find-identity -v -p codesigning` lists `Developer ID Application: NanoSoft LY LLC (UC2824B99G)`.
- [ ] owner agrees to the `service install` profile writes before the first switch.

### G1 - Build script (coordinator)

- [x] `scripts/local_primary/build_macos.sh` takes a full SHA and an identity, refuses a branch or short name, and stops on a missing or team-less identity.
- [x] It builds the Agent and the Client in a detached worktree, signs both, verifies the team, and writes the manifest last.
- [x] It refuses an existing complete SHA and publishes from a locked staging directory; the stub check proves a bad signature publishes nothing and an existing build is preserved.
- [x] Stub checks on system Bash 3.2 cover all three Client signing calls with and without `KEYCHAIN_PATH`; the real build still needs the owner's identity.

### G2 - Runbook (coordinator)

- [x] The document carries the nine steps: record, back up and stage, stop the source pair, pause the Agent, swap and start, prove, failure, restore, way back.
- [x] The profile writes of `service install` are named as the owner's consent gate.

### G3 - First switch (owner present)

- [ ] Build, then run steps 1-6 with the owner present and idle; `/health`, the app and the same Home data show the new pair.
- [ ] Step 4 pauses a running Agent, and steps 7-8 recover an interrupted switch.

### G4 - Update and way back

- [ ] With one running task, a second build is installed through steps 1-6 and the task resumes.
- [ ] Step 9 returns to the source pair on the same Home.

### G5 - Documentation

- [x] One section with the runbook; the install code and its stubs are deleted.

## Follow-ups

- The Client's own restart (`client/lib/features/devices/data/daemon/standalone_daemon_controller.dart:296-318`) posts `/restart` and then relies on `KeepAlive`, but a controlled restart exits 0 and the plist keeps `KeepAlive { SuccessfulExit = false }`, so an installed Agent stays stopped. This affects every installed release and is not repaired here.
- `sanad update` and the Client's Check for updates can replace the local pair with a newer official release; the owner accepted this in G0.

## Definition of Done

- The owner's daily pair runs from the signed local production build on the same Home, updates through the runbook with a running task, and returns to the source pair on demand.
- Script and document together stay within the 105-line ceiling and the stub check within 40; `~/.sanad-signing` is only named, never opened.

## Out of scope

Windows and Linux, the release pipeline, product code, installer or transaction code, and any change to the Home layout, port defaults or `sanad-dev`.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| reviewer r1 [review-257-build-only] | 72a58d55-61e8-427d-b780-bb1a6d9fbf11/gpt-6.2-sol (terminal) | 7.3 | 2.3 | seat wait | route terminal-only |
| reviewer r2 [review-257-build-only] | 72a58d55-61e8-427d-b780-bb1a6d9fbf11/gpt-6.2-sol (terminal) | 2.8 | 4.8 | rework round, unclassified | route terminal-only; rework round 1.9m; unclassified 2.9m |
| reviewer r1 [review-257-local-build-r4] | a51b285d-c36d-403f-b7f1-9b8acdbd420f/gpt-6.2-sol (terminal) | 6.7 | 0.0 | - | route terminal-only |
| reviewer r1 [review-257-local-production-build] | 411a17e1-393e-4c59-b1fa-88575db044ed/deepseek-v4.1-flash (terminal) | 16.7 | 0.0 | - | route terminal-only |
| writer | 411a17e1-393e-4c59-b1fa-88575db044ed/subq-savant-1.4-free (terminal) | 77.1 | 42.0 | seat wait, rework round | 5 attempts; route terminal-only; seat wait 4.4m; rework round 37.6m |

Estimate vs actual: time 180m vs 136.8m wall; lines 220 vs 213; weight 3 vs -; review rounds 4
