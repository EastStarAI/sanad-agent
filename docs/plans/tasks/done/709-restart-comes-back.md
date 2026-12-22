---
title: "Card 279 - An installed Agent comes back after a restart from the Client"
description: "Prove who restarts the Agent after a Client-requested restart, repair the Client's restart confirmation so it waits, starts the registered service once when needed, and shows one localized message instead of silently reporting failure."
base_branch: main
merge_into: main
size: S
weight: 3
estimate_lines: 70
estimate_time: "2h"
estimate_rationale: "S by one bounded wait plus one fallback start in the daemon controllers and one message; weight 3 because a wrong wait or an unbounded retry can report the wrong outcome or start the Agent twice."
---

# Card 279 - An installed Agent comes back after a restart from the Client

## Goal

An installed Agent that receives a Client-requested restart ends up running
again, or the Client shows exactly one clear localized message. The repair must
work for an already installed service whose unit file is old, must keep a
normal stop stopped, and must not loop when the start fails.

## Findings (Gate 1)

The Lead's premise is **disproved for current installs**: the Agent process that
exits `0` is the supervised child, and the in-process supervisor - not launchd,
systemd, or the Windows task - starts its replacement.

- `agent/bin/sanad_agent.dart:53` runs `HotRestartManager.run` for `daemon` and
  `start` before any runtime is composed
  (`shouldDeferSanadHomeBootstrapToChild`, `agent/lib/core/hot_restart_manager.dart:84`).
- A controlled restart exits `0` (`agent/lib/interfaces/runtime/daemon_restart_coordinator.dart`,
  `_exitAfterCleanup(0)` in `completePreparedRestart`); a permanent stop and a
  pause exit `123`.
- The supervisor decides from that status, not from a signal:
  `decideSupervisedChildExit` (`agent/lib/core/hot_restart_manager.dart:68`)
  restarts on `0` (`:76`), stops on `123` (`:73`), ignores exits while shutting
  down, and `SupervisorCrashLoopGuard.recordExit` (`:240`) always respawns on
  `0`. On a permanent stop the supervisor itself exits `0` (`:362`-`:367`), so
  the service manager does not relaunch it either.
- The service managers only supervise the supervisor, and only on failure:
  macOS `KeepAlive { SuccessfulExit = false }`
  (`agent/lib/core/setup/service_manager.dart:498`), systemd
  `Restart=on-failure` (`agent/lib/core/setup/service_unit_builder.dart:66`),
  Windows scheduled task `-RestartCount 3`
  (`agent/lib/core/setup/service_manager.dart:539`). Linux also declares
  `SuccessExitStatus=130 143`.
- Live, read-only evidence on this machine: `ps` shows the supervisor
  (`bin/sanad_agent.dart daemon`) owning a `daemon --child-process`, and
  `~/.sanad/logs/agent-supervisor.log` records
  `event=respawn ... child exit code 0 after ...ms, waiting 500ms`.
- `docs/technical/agent_runtime.md` section 5.1 already states this contract.

Who starts the Agent again today:

- **Installed service (macOS/Linux/Windows):** the supervisor child of the
  registered service; the service manager only after an unsuccessful exit. A
  unit file is just `<executable> daemon`, so an old unit file still gets the
  supervisor from the current executable. Only an old executable without the
  supervisor (or a service that is genuinely stopped) leaves the Agent down.
- **Client-started source runtime:** the Client spawns the supervisor and
  restarts it if that process exits (`client/lib/features/devices/data/daemon/source_daemon_controller.dart:130`).
- **Terminal:** the supervisor in the foreground; `r` requests the same
  controlled restart.

The part of the report that is real is the Client: after an accepted restart it
waits 1500 ms and probes health exactly once
(`client/lib/features/devices/data/daemon/standalone_daemon_controller.dart:296`-`318`),
the result is dropped by `GatewayConnectionCubit.restartLocalGateway`
(`client/lib/features/devices/presentation/bloc/gateway_connection_cubit.dart:68`-`73`),
and both action sites are fire-and-forget
(`client/lib/features/home/presentation/widgets/status_bar.dart:318`,
`client/lib/features/devices/presentation/widgets/gateway_connection_indicator.dart:96`).
A slow but healthy startup therefore reads as a failed restart, and a real
failure shows nothing.

## Locked decisions

- Do not change the supervisor or the exit decision: `0` restart, `123` stop,
  `128 + signal` signal status are documented and tested, and the update path
  intentionally stops on Windows before the scheduled replacement
  (`agent/lib/interfaces/platforms/sanad_gateway/local_daemon/http_control_routes.dart:197`-`203`).
- Do not touch `sanad-dev restart agent`, the Home/runtime lease, or the unit
  file.
- Repair the Client confirmation: bounded wait, at most one `startDaemon()`
  attempt, accurate result, one localized message.
- No new screen; the message is shown from the existing restart action.

## Gates

### G0 - Evidence (done)
- [x] Read the supervisor, service, coordinator, and Client restart owners.
- [x] Record read-only runtime evidence (`ps`, supervisor logs).
- [x] Write this task file with `base_branch: main`, `merge_into: main`.

### G1 - Client repair
- [x] `StandaloneDaemonController.restartDaemon` waits for health with a
      bounded probe schedule whose first probe is past the old process's exit,
      then starts the registered service once, then waits again; it returns the
      final outcome. The restart POST is a test seam.
- [x] `SourceDaemonController.restartDaemon` uses the same bounded wait.
- [x] `GatewayConnectionCubit.restartLocalGateway` returns that outcome.
- [x] Both restart actions show one localized message when it is false.

### G2 - Tests and docs
- [x] Controller tests: accepted restart recovers; no recovery starts the
      service exactly once; fallback recovers; a refused request while the
      Agent runs is reported as running, without a start (review); failed fallback fails without a loop.
- [x] Message tests: shown once on failure, never on success.
- [x] Correct `docs/technical/client_local_daemon_control.md`.

## Acceptance criteria

- [x] A Client-requested restart ends with the Agent running or exactly one
      localized message.
- [x] A normal stop stays stopped, and a failed start never loops.
- [x] The `sanad-dev restart agent` task-continuation path is untouched.
- [x] The exit decision stays `0` restart, `123` stop, update unchanged.
- [x] Affected tests and analyzers pass once; local commit, no push.

## Verification

- `client`: `fvm flutter analyze`; `sanad-dev test test/unit/services/local_daemon_controller_test.dart test/widget/newer_agent_notice_test.dart`.
- `agent`: unchanged; exit-decision coverage remains
  `agent/test/core/hot_restart_manager_test.dart` and
  `agent/test/interfaces/runtime/daemon_restart_coordinator_test.dart`. The
  Windows update branch is a `Platform.isWindows` ternary with no seam; its two
  outcomes are the already-tested stop and restart paths.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | 6982859f-48cb-4025-9821-1326b7d332bf/subq-savant-1.4-free (terminal) | 30.3 | 0.0 | - | route terminal-only |
| reviewer r1 [review-279-restart-comes-back] | 6982859f-48cb-4025-9821-1326b7d332bf/deepseek-v4.1-flash (terminal) | 9.4 | 0.0 | - | route terminal-only |

Estimate vs actual: time 120m vs 39.8m wall; lines 70 vs 455; weight 3 vs -; review rounds 1
