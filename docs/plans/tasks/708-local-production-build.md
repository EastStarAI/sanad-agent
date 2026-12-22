---
base_branch: main
merge_into: main
size: S
weight: 3
estimate_lines: 220
line_ceiling: 260
estimate_time: 3h
estimate_rationale: "S by scope (one local script, one doc section, no product code) and weight 3 by the daily-runtime exposure; under 8 because launchd, codesign and the service CLI already exist and the one risky step (Keychain/TCC) is an owner-present gate."
---

# 708 - Run the owner's primary Sanad from a signed local production build

## Goal

The owner's daily Sanad is the ordinary installed pair - a Developer ID-signed macOS Client `.app` and an AOT Agent at `~/.sanad/bin/sanad` under launchd - built locally from a named commit by one script, installed over the previous version, restarted at the safe checkpoint, and rolled back on failure. No `sanad-dev` change and no new runtime identity.

## Locked Decisions

- **The installed release is the design.** `~/.sanad` stays the Home (`scripts/install.sh:130-143`), port 58085 stays the default (`agent/lib/core/config.dart:23,384-385`), and launchd owns the Agent (`agent/lib/core/setup/service_manager.dart:498`). The r1 plan's `sanad-dev` surgery (launcher record, non-VM Client identity, switch transaction) is dropped.
- **One script owns build, sign, install, restart, logs and rollback.** It reuses `client/release/macos/build_macos_dmg.sh`, `dart compile exe` as in `.github/workflows/release.yml:624-630`, and `sanad service install|start|uninstall`.
- **The signing identity is an input, never a literal.** The script takes it from an argument or `SANAD_SIGNING_IDENTITY` and stops with one clear sentence when it is missing. The team id is not copied into a new file: it is already tracked (`client/release/macos/build_macos_dmg.sh:101`, `scripts/install.sh:509`), so the script compares the signed team with the team named inside the identity.
- **The owner imports the certificate himself.** He opens `Sanad-Developer-ID-Application.p12` in Finder and types its password in the system window, and answers the first `codesign` prompt with Always Allow. No document or script ever shows a password as a command argument, and no partition-list command is used.
- **Restart with running tasks is the checkpoint restart, not `sanad restart`.** Post `/restart` with the local token and then `sanad service start`, because a controlled restart exits 0 (`agent/lib/interfaces/runtime/daemon_restart_coordinator.dart:274`) and launchd does not relaunch after a successful exit (`agent/lib/core/setup/service_manager.dart:288-295`). `sanad restart` on macOS is unload+bootout then load (`service_manager.dart:215-220,304-312`), a hard SIGTERM without the checkpoint.
- **`install` never stops another runtime.** It refuses to start while a source pair serves the same port and names `sanad-dev stop` as the command that stops it.
- **No self-update for the local pair.** The Client build has `SUEnableAutomaticChecks` and `SUAutomaticallyUpdate` set to false before signing (`client/macos/Runner/Info.plist:41-48`); the Agent has no scheduled check, so no version hack or local marker is added.
- **No notarization.** A locally built app has no quarantine attribute; notarization is a distribution step (`client/release/macos/notarize_macos.sh:9`).
- **Accepted losses:** `sanad-dev ui`, hot reload/restart and the VM service. `TURN_STAGE_TRACE` stays possible because it is read from the Home env at runtime (`agent/lib/core/config.dart:71-72,373`).

## Gates

### G0 - Owner signing import (owner runs it himself; blocks G2)

- [ ] The owner opens `Sanad-Developer-ID-Application.p12` in Finder and types its password in the system window; the agent never opens, lists, copies or prints any file of `~/.sanad-signing`.
- [ ] The owner answers the first `codesign` prompt with Always Allow.
- [ ] `security find-identity -v -p codesigning` lists `Developer ID Application: NanoSoft LY LLC (UC2824B99G)`.
- [ ] The owner answers the first-run Keychain, microphone and permission prompts; each answer is recorded.

### G1 - Local script: build and sign

- [x] New `scripts/local_primary/build_and_install_macos.sh` with `build`, `install`, `restart`, `logs`, `rollback` subcommands, a `--commit <sha>` input that exports the commit into a detached worktree, and `--dry-run`.
- [x] The identity comes from `--identity` or `SANAD_SIGNING_IDENTITY`; a missing identity stops with one clear sentence.
- [x] Agent: `fvm dart compile exe -DSANAD_AGENT_VERSION=<version> -DSANAD_AGENT_COMMIT=<sha> bin/sanad_agent.dart`, then `codesign --force --options runtime --timestamp --identifier com.eaststarai.sanad.agent --entitlements .github/release/macos_agent.entitlements`.
- [ ] Client: `client/release/macos/build_macos_dmg.sh` unchanged, then the Sparkle keys are set to false and the outer app is re-signed with `Release.entitlements`; `codesign --verify --deep --strict` passes and the signed team equals the team named in the identity. Code is written; the real build needs the owner's identity because the reused script verifies team `UC2824B99G`.
- [x] Artifacts land under `~/.sanad/local-build/<sha>/`; only that build and `.previous` are kept.
- [x] The port is `--port`, default `58085`; the Home `.env` is never read.
- [x] `install` refuses while a source pair serves the port and names `sanad-dev stop`, never stopping it; it asks a running `Sanad.app` to quit and stops when it does not, checkpoint-exits the Agent, swaps the pair by rename from the same volume, installs the service and waits until `/health` reports the new version and commit (an old Agent answering is a failure). A failure restores the previous pair; a failed first install removes the service, binary and app and names `sanad-dev run`.

### G2 - First switch from the source pair (owner present)

- [ ] Build while the source pair runs; switch when idle: stop the source pair, copy the Agent to `~/.sanad/bin/sanad`, then `~/.sanad/bin/sanad service install --expected-version <version> --health-timeout 60` (`agent/lib/cli/runner/commands/service_command.dart:80,89`).
- [ ] Copy the signed Client to `/Applications` (previous app kept), open it, and prove `/health`, `sanad service status` and a Client connection.
- [ ] A source Test Home still runs beside it with `SANAD_HOME` and `SANAD_SERVICE_INSTANCE` (`service_manager.dart:19-22,502`) on its own port.

### G3 - Checkpoint restart and logs

- [x] `restart` posts `/restart` with the local token, leaves the daemon running on a refusal, waits for the accepted exit and then runs `sanad service start`; it never falls back to a hard stop, and it starts the Agent even when the Client asked for the restart.
- [x] `logs` follows `~/.sanad/logs/daemon.log` and `daemon.error.log` (`service_manager.dart:500-501`).
- [ ] With one running task, the daemon reaches the checkpoint and exits, the task resumes from the same session, and a `TURN_STAGE_TRACE=true` turn writes its stages to the log.

### G4 - Rollback and way back

- [x] `rollback` checkpoint-exits a running Agent, restores the `.previous` Agent and app by rename, reinstalls the service, proves the previous version, and a broken new binary never stays installed.
- [ ] `sanad service uninstall` (`service_command.dart:129-146`) then the source pair via `sanad-dev` restores today's setup; the same Home keeps sessions and state.

### G5 - Documentation

- [x] One section in `docs/operations/release_and_signing.md`: the owner's one-time import, the script's commands, the prompts, the lost features, and the way back.

## Follow-ups

- The Client's own restart (`client/lib/features/devices/data/daemon/standalone_daemon_controller.dart:296-318`) posts `/restart` and then waits for `KeepAlive` to relaunch the Agent, but a controlled restart exits 0 and the plist keeps `KeepAlive { SuccessfulExit = false }`, so an installed Agent stays stopped after the button and the tray/connection callers ignore the false result. This affects every installed release; it is listed here, not repaired in this task.

## Definition of Done

- The owner's daily pair runs from the signed local production build on the same Home and port, survives a checkpoint restart with a running task, and returns to the source pair on demand.
- No self-update path replaces the local Client, and the Agent updates only when explicitly asked.
- The script and its document together stay within the 260-line ceiling; `~/.sanad-signing` is only named, never opened.

## Out of scope

Windows and Linux, the release pipeline, universal-to-arm64 tuning, and any change to the Home layout, port defaults or `sanad-dev`.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|

Estimate vs actual: time -; lines -; weight -; review rounds -
