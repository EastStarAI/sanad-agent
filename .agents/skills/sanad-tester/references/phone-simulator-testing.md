# Phone live tests on simulators and emulators

Use this reference for live tests on a phone-sized iOS simulator or Android emulator. Control the **app UI only through `sanad-dev ui`** and the **device level through `agent-device`** (home/background, reopen/resume, app discovery, device logs). Do not swap their roles: `sanad-dev ui` cannot press Home or reopen the app, and `agent-device` must not drive the Flutter app UI.

## Preconditions

- Work only against the coordinator-handed Test Home and its already-running managed runtime and simulator/emulator. Do not start, stop, restart, rebuild, sign in, or touch another Home, runtime, or device.
- Run `sanad-dev status` from the Test Home worktree first and prove the managed Agent, Client, Home, endpoints, and Client device are the intended ones. If status shows no live runtime or Client, stop and report instead of starting one.
- Inspect the app UI with `sanad-dev ui` before acting. If it shows a sign-in screen, stop and report; never enter credentials or sign in. If `sanad-dev ui` fails closed on discovery, stop and report.
- Confirm the intended Agent is the Client's active device using the Client UI via `sanad-dev ui` or Client log lines (`device.activate.*`, inventory resolution); otherwise Agent-side timestamps may belong to a different Agent.
- Confirm the route from Client logs (`Connecting to cloud gateway`, `auth_success`) and/or the Agent cloud tag. A phone Client normally resolves the cloud route; do not assume a local loopback route.

## App UI: `sanad-dev ui`

Run from the Test Home worktree. Use text-first snapshots and stable keys, and keep output bounded.

```bash
sanad-dev ui snapshot --interactive --compact --json
sanad-dev ui find --key <key> --json
sanad-dev ui tap --key <key>
sanad-dev ui enter-text --key <key> --text "<value>"
```

- Bound large trees with `--within <key>`, `--filter <text>`, `--only-keys`, or a targeted `find` instead of dumping a full snapshot.
- Snapshot before each decision, act on one current key, and verify the transition. Take a screenshot only when visual evidence is required.
- Use `sanad-dev ui` for every in-app interaction (tap, enter-text, scroll); never use `agent-device press`/`fill`/`type` for app UI.

## Device level: `agent-device`

Discover the device and app identity first; never invent either.

```bash
agent-device devices
agent-device apps --platform ios --udid <sim-udid>
agent-device apps --platform android --serial <emulator-serial>
```

Pin the device on **every** device command with `--platform` plus `--udid <sim-udid>` (iOS) or `--serial <emulator-serial>` (Android) and a named `--session <session-name>`, so physical devices carrying the same bundle/package id are never selected. Verify the binding with `agent-device session list`.

```bash
agent-device open <bundle-id> --session <session-name> --platform ios --udid <sim-udid>
agent-device home --session <session-name> --platform ios --udid <sim-udid>
agent-device open <bundle-id> --session <session-name> --platform ios --udid <sim-udid>
```

- The first `open` creates the named session and foregrounds the app; that open may itself be an observable resume and can take several seconds — account for it or establish the session before a measured cycle.
- Background = `agent-device home` (leaves the app session open, moves the foreground away).
- Resume = `agent-device open <bundle-id>` **without** `--relaunch`. `--relaunch` terminates the app process and launches it again, which tests cold start instead.
- `agent-device appstate` requires an active session; open the session first.
- On an Android emulator use the same shapes with `--platform android --serial <emulator-serial>` and the discovered package id. Use only commands and flags documented by `agent-device -h` / `agent-device help <command>`; do not invent flags.

## Bounded logs and timing

- Read bounded windows only; never follow or stream logs (`sanad-dev logs ... -f`/`--follow`). Use `sanad-dev logs client -n <N>`, `sanad-dev logs agent -n <N>`, and `agent-device logs path` / `logs mark` for device/app logs.
- Client log lines look like `flutter: HH:MM:SS.mmm [LEVEL] [Tag]: ...`. `app.lifecycle` reports `inactive|hidden|paused|resumed`; socket lines name outgoing commands (`⬆️ [command get_sessions]`, `[command get_session_history]`), replies (`⬇️ [event sessions_list]`, `[event session_history]`), and `reconnect skipped: connection is current`.
- Filter out streaming noise (`tool_use`, `tool_result`, `reasoning_stream`, `thought_stream`) and bound the time window before reading lifecycle/command lines.
- Measure the real paused→resumed window from Client `app.lifecycle` timestamps, not the requested wait: `home`/`open` command latency adds seconds on both ends. Report both the requested wait and the measured window.
- Correlate each resume on `app.lifecycle state=resumed` plus the socket/ready lines and only commands in that same window. Later UI activity such as `device.activate.start` is not resume traffic; compute list→history gaps only when both commands exist.

## Known limits

- The iOS simulator does not suspend the app or drop the cloud socket in the background. Even a long `home` background can keep stream events arriving while lifecycle is `paused`; each resume then logs `app.lifecycle state=resumed` followed by `reconnect skipped: connection is current` and issues zero conversation commands. `home`/`open` alone therefore cannot reproduce the socket-drop/resume path; that path needs a physical device. Never present a simulator resume as proof of the physical-device path.
- `agent-device` has no offline toggle: `agent-device help network` exposes only `network dump` and `network log` (HTTP traffic parsing). Do not claim a simulator/emulator network-drop test from `agent-device`.
- Do not assume Android emulator background behavior matches either the iOS simulator or a physical device; report only what the Client lifecycle logs actually show.
