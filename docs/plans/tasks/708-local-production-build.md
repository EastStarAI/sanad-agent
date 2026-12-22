---
base_branch: main
merge_into: main
size: S
weight: 3
estimate_lines: 220
line_ceiling: 230
estimate_time: 3h
estimate_rationale: "S by scope (one local script, one doc section, no product code) and weight 3 by the daily-runtime exposure; under 8 because launchd, codesign and the service CLI already exist and the risky steps (Keychain/TCC, the live switch) are owner-present gates."
---

# 708 - Run the owner's primary Sanad from a signed local production build

## Goal

The owner's daily Sanad is the ordinary installed pair - a Developer ID-signed macOS Client `.app` and an AOT Agent at `~/.sanad/bin/sanad` under launchd - built locally from a named commit by one script, installed through one guarded transaction, and left exactly as before on any failure. No `sanad-dev` change and no new runtime identity.

## Locked Decisions

- **The installed release is the design.** `~/.sanad` stays the Home (`scripts/install.sh:130-143`), port 58085 stays the default (`agent/lib/core/config.dart:23,384-385`), and launchd owns the Agent (`agent/lib/core/setup/service_manager.dart:498`). Decision 282 (C) rejects both changing `scripts/install.sh` and a symlinked launcher.
- **Two verbs.** `build` writes one immutable per-commit directory; `install` is the only mutator. Manual rollback is `install --commit <previous-sha>` from a kept build (`local-build` keeps the current and the previous one), and the way back to the source pair is `~/.sanad/bin/sanad service uninstall` then `sanad-dev run` on the same Home.
- **Build is atomic.** It compiles, signs and verifies in a staging directory on the same volume, writes `version`, `commit` and the binary `sha256` last, and renames the directory to `~/.sanad/local-build/<sha>/` only when complete; a failed build changes no build directory.
- **Install is a transaction.** It reads the pre-state (LaunchAgent plist, binary, app, running), keeps the old files under `local-build/.txn`, copies the immutable build beside each target and renames the copy in, and restores fail-closed - by the trap or by the next invocation before any other step - after a failure or a kill between the renames. There is no destructive `.previous` erasure. The plist is read from the user's home (`$HOME/Library/LaunchAgents`), never from the Sanad Home.
- **The served proof is the process, not the file.** Success requires the old daemon PID gone, the port listener whose `ps -ww -o command=` is exactly `"$SANAD_BIN daemon"` (anchored, never a substring), a different start time, `/health` reporting the built version with `is_source:false` (`http_control_routes.dart:128-155`), and the installed binary's sha256 equal to the build manifest. `/health` has no commit field, so the commit is proved by the manifest hash.
- **The supervisor, not a hard stop.** `sanad daemon` is a supervisor and the served daemon is its `--child-process` child, so `install` renames the new files into place while the old Agent runs (a rename leaves the running process alive), then posts `/restart` with the token from `$SANAD_HOME/.local_token` (`agent/lib/interfaces/platforms/sanad_gateway/local_gateway_credentials.dart:19`); the child exits at its checkpoint and the supervisor starts the new file (`agent/lib/core/hot_restart_manager.dart`, `decideSupervisedChildExit`). `service start` (or `service install` only when no plist existed before) covers a stopped Agent. The supervisor process itself stays the old build until the service is started again, which matters only for supervisor-level changes. A refusal restores the files and restarts once.
- **The Client is quit, never killed.** A running `/Applications/Sanad.app` is identified by its exact executable path, asked to quit, and the script stops when it does not. It is reopened after a successful install.
- **Port is `--port`, default 58085.** The Home `.env` is never read; a non-default `.env` port is a documented limit that fails closed at the health proof.
- **The signing identity is input.** `--identity` or `SANAD_SIGNING_IDENTITY`; a missing or team-less identity stops with one sentence. The team id is not copied into a new file - it is already tracked (`client/release/macos/build_macos_dmg.sh:101`, `scripts/install.sh:509`) and is read from the identity.
- **Owner import.** The owner opens `Sanad-Developer-ID-Application.p12` in Finder, types its password in the system window, and answers the first `codesign` prompt with Always Allow. No document or script shows a password as a command argument, and no partition-list command exists.
- **No self-update for the local pair.** The three Sparkle keys are set false before signing (`client/macos/Runner/Info.plist:43-48`); the Agent has no scheduled check. `sanad update` and the Client's Check for updates still point at the official feed - an owner-accepted limit.
- **No notarization.** A locally built app has no quarantine attribute (`client/release/macos/notarize_macos.sh:9`).
- **Accepted losses:** `sanad-dev ui`, hot reload/restart and the VM service. `TURN_STAGE_TRACE` stays possible from the Home env (`agent/lib/core/config.dart:71-72,373`).

## Gates

### G0 - Owner signing import (owner runs it himself; blocks G3)

- [ ] owner: open `Sanad-Developer-ID-Application.p12` in Finder and type its password in the system window; the agent never opens, lists, copies or prints anything in `~/.sanad-signing`.
- [ ] owner: answer the first `codesign` prompt with Always Allow.
- [ ] owner: `security find-identity -v -p codesigning` lists `Developer ID Application: NanoSoft LY LLC (UC2824B99G)`.
- [ ] owner: answer the first-run Keychain, microphone and permission prompts; each answer is recorded.

### G1 - Build (coordinator)

- [x] `build --commit <sha>` exports the commit into a detached worktree and stages under `local-build` on the same volume.
- [x] Agent: `fvm dart compile exe -DSANAD_AGENT_VERSION=<version> -DSANAD_AGENT_COMMIT=<sha> bin/sanad_agent.dart`, then `codesign --options runtime --identifier com.eaststarai.sanad.agent --entitlements .github/release/macos_agent.entitlements`, then the team check against the identity.
- [x] Client: `client/release/macos/build_macos_dmg.sh` unchanged, the three Sparkle keys set false, the outer app re-signed with `Release.entitlements`, `codesign --verify --deep --strict` and the team check.
- [ ] The real Client build needs the owner's identity: the reused script verifies team `UC2824B99G`, which an ad-hoc identity cannot pass.
- [x] A manifest with `version`, `commit` and binary `sha256` is written last, and the staging directory is renamed into place only when complete.

### G2 - Install transaction (coordinator)

- [x] An incomplete build is refused before any change.
- [x] Preflight refuses any other runtime on the port (it names `sanad-dev stop`) and never stops it.
- [x] A running Client at the exact app path is asked to quit; if it does not, the script stops with nothing changed.
- [x] The two renames happen while the old Agent runs, then `/restart` makes the child exit at its checkpoint so the supervisor starts the new build; the served proof requires the new child PID with a later start time.
- [x] The build stays complete after an install: the swap copies it beside the target, so `install --commit <previous>` works again.
- [x] The plist is read from the user's home, so a failed update never uninstalls the owner's service.
- [x] Any failure after the swap restores the pre-state by rename and restarts once: files, service (started only if a plist existed, `service uninstall` otherwise) and app; a failed fresh install leaves no plist.
- [x] A kill between the renames is recovered by the next run before any other step.
- [x] Success requires the served proof above, then prunes builds to the current and previous one.

### G3 - First switch and update (owner present)

- [ ] Build while the source pair runs; `install` when idle (`sanad-dev stop` first).
- [ ] `/health` reports the built version with `is_source:false`, the new PID, path and hash; `sanad service status` is running; the app connects; Home data is intact.
- [ ] With one running task, `install` the next build: the task resumes in the same session under the new build, and a `TURN_STAGE_TRACE=true` turn writes its stages to `daemon.log`.

### G4 - Failure drill and way back

- [ ] A deliberately broken build fails and the old pair is restored healthy.
- [ ] `install --commit <previous>` returns to the previous build.
- [ ] `sanad service uninstall` then `sanad-dev run` restores today's source pair on the same Home.

### G5 - Documentation

- [x] One section in `docs/operations/release_and_signing.md`: the owner's one-time import, the two commands, the prompts, the lost features and the way back, with the owner and coordinator steps in order.

## Follow-ups

- The Client's own restart (`client/lib/features/devices/data/daemon/standalone_daemon_controller.dart:296-318`) posts `/restart` and then relies on `KeepAlive`, but a controlled restart exits 0 and the plist keeps `KeepAlive { SuccessfulExit = false }`, so an installed Agent stays stopped. This affects every installed release and is not repaired here.
- `sanad update` and the Client's Check for updates can replace the local build with a newer official release; the owner accepted this in G0.

## Definition of Done

- The owner's daily pair runs from the signed local production build on the same Home and port, resumes a running task across an update, and returns to the source pair on demand.
- Script and document together stay within the 230-line ceiling; the tracked stub test stays within 80 lines; `~/.sanad-signing` is only named, never opened.

## Out of scope

Windows and Linux, the release pipeline, product code, and any change to the Home layout, port defaults or `sanad-dev`.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|

Estimate vs actual: time -; lines -; weight -; review rounds -
