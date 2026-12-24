---
base_branch: main
merge_into: main
size: M
weight: 3
estimate_lines: 420
estimate_time: "2h"
estimate_rationale: "Original estimate: M by moving one process-command classification owner into a shared package and threading it through Agent record discovery, sanad-dev helpers, and test fixtures; weight 3 by stale-vs-busy ownership safety and focused cross-package tests."
reestimate_lines: 60
reestimate_time: "1h"
reestimate_weight: 3
reestimate_reason: "Round 2 coordinator decision: remove shared/process_identity, sanad-dev changes, CI and pubspec changes; use a conservative sub-60-line check in local_gateway_endpoint_record.dart and exclude a stale default-Home recorded port."
---

# 795 — A stale Agent record is not a running Agent (card 476)

## Goal

`LocalGatewayEndpointRecord.ownerProcessIsAlive` no longer treats a live
process that clearly is not Sanad as the Home's Agent. The record is stale when
its PID is gone, or when its command was read and its whole command line
(lower-case) contains neither `sanad` nor `daemon.dart`. Unreadable, empty,
late, or current-process cases stay alive. A busy Agent is never read as stale
because liveness never probes the endpoint.

## Locked decisions and scope (Round 2)

1. Restore `shared/process_identity/`, `scripts/sanad_dev/`, CI, pubspec, and
   the unrelated import changes to `main` in one local commit (no history
   rewrite). `sanad-dev` keeps its own strict task-730 classifier untouched.
2. In `agent/lib/interfaces/platforms/sanad_gateway/local_gateway_endpoint_record.dart`
   only: a live owner is stale only when its command was read and is clearly
   unrelated (whole lower-case command line contains neither `sanad` nor
   `daemon.dart`). No argument splitting, no executable list. The current PID
   needs no command read.
3. One `ps` (POSIX) or CIM (Windows) helper call with a 2 s time limit; a late
   answer means alive and the helper process is ended. Unreadable, empty, or
   late commands stay alive. A reused PID whose command happens to contain
   `sanad` stays alive: that is today's wait, accepted and documented as the
   shortcut's limit.
4. Default Home: when the record is stale, its recorded port is not probed with
   a token by either the default-port probe (`58085`) or the range scan
   (`58086`–`58185`); every other port behaves as today. Selected Home already
   fails closed before probing.
5. Out of scope: changing `/health` identity, ownership-lock or shutdown
   semantics, starting/stopping any runtime, touching Home state, and changing
   `sanad-dev` process policies.

## Caller inventory

| Symbol | Caller | What changes |
|---|---|---|
| `ownerProcessIsAlive` | `agent/lib/cli/discovery/local_gateway_discovery.dart` selected-Home step 3 | Awaits it; a stale record (gone PID or clearly unrelated command) fails closed as `home_runtime_stale` with no probe or token. |
| `ownerProcessIsAlive` | `agent/lib/cli/discovery/local_gateway_discovery.dart` default-Home step 5 | Awaits it; a stale record yields no recorded-endpoint probe and its recorded port is skipped by the default probe and range scan. |
| `isProcessAlive` | `LocalGatewayEndpointRecord.ownerProcessIsAlive` | Remains the local existence check in the same file; the record then performs the bounded command read. |
| `isProcessAlive` | `agent/lib/core/sanad_home/runtime_ownership.dart` `SanadRuntimeOwnershipHolder.isAlive` | Unchanged local helper; the exclusive lock is authority. |
| `isProcessAlive` | `agent/lib/core/sanad_home/supervisor_launcher_lease.dart` `_launcherRunning` | Unchanged local helper; the launcher is not an Agent command. |
| `isProcessAlive` | `LocalGatewayEndpointRecord.removeOwnedOnExit` / `removeIfOwned` | No change: shutdown paths never consult liveness. |
| `isProcessAlive` | Client `ClientCliOwnership.isProcessAlive` | Separate Client runtime record; unchanged. |
| `isProcessAlive` | `agent/test/interfaces/platforms/sanad_gateway/local_gateway_endpoint_record_test.dart` | Existing existence assertions stay unchanged. |

## Gates

### G0 — Task file and caller inventory
- [x] Record the Round 2 locked decision and caller inventory, reopening replaced gates.

### G1 — Tests
- [x] Add a command-line table covering real launch forms (source, supervised
      child, sanad-dev native build, installed binary, service, app bundle;
      spaced paths; macOS/Linux/Windows) staying live, and browser/shell/database
      commands going stale.
- [x] Cover unreadable, empty, late/stalled reader (helper ended), current PID,
      and gone PID behavior.
- [x] Add discovery tests: selected-Home live unrelated process stale with no
      probe/token; default-Home stale record skips recorded port `58085` and a
      port inside the scan range.

### G2 — Narrow local implementation
- [x] Restore shared package, sanad-dev, CI, pubspec, and unrelated import changes to `main`.
- [x] Implement the conservative whole-command-line check, bounded helper read
      with timeout+kill, and current-PID shortcut in `local_gateway_endpoint_record.dart`.
- [x] Exclude a stale default-Home recorded port from the default probe and scan.

### G3 — Docs, analyzer, guards
- [x] Update `agent/AGENTS.md` (or closest owner), `docs/technical/sanad_cli_architecture.md`,
      and `docs/llms.txt` for the narrow behavior and accepted shortcut.
- [x] Run focused tests with durations, `fvm dart analyze`, and `agent/test/guards`. Focused 72 passed + 1 skipped (5 s test, 12.8 s runner); analyzer clean; guards 43 passed (12 s test, 16.3 s runner).

### G4 — Verification, archive, local commit
- [x] Keep non-test production code changes under 60 lines (55 changed: 47 added, 8 removed).
- [x] Run landing checks: `test/guards` of every changed package,
      `ruby scripts/ci/check_plan_numbers.rb`, and
      `LC_ALL=en_US.UTF-8 ruby scripts/ci/check_done_gates.rb main`; `check_plan_numbers.rb` exit 0 and done-gates exit 0.
- [x] Move this task to `docs/plans/tasks/done/795-stale-agent-record.md` and
      commit locally only (no push, no PR, no attribution, no tracker).

## Acceptance Criteria

- [x] A dead owner PID is stale; a live unrelated PID whose command was read
      clearly unrelated is stale with no probe or token, and leaves no trace in
      default or range scans for its recorded port.
- [x] Real Agent command lines stay live regardless of argument splitting;
      unreadable, empty, late, and current-process answers stay live.
- [x] A stalled helper is ended after the 2 s limit and its answer is treated alive.
- [x] The doc comment and CLI architecture doc state the reused-PID containing `sanad` limit.
- [x] No shared package, sanad-dev, CI, or pubspec change remains; production
      code diff without tests and docs is 55 changed lines (47 added, 8 removed), under 60.
- [x] Focused tests (72 passed, 1 skipped), analyzer, guards (43), and landing scripts pass with durations.

## Definition of Done

- [x] Tests, analyzer, guards, and landing checks pass with evidence (recorded above and in `REPORT-r2.md`).
- [x] Documentation and `docs/llms.txt` updated; task archived in `done/`.
- [x] Local commit only; report written to `REPORT-r2.md`.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | 6982859f-48cb-4025-9821-1326b7d332bf/deepseek-v4.1-flash (terminal) | 62.0 | 8.0 | rework round | 2 attempts; route terminal-only |
| reviewer r1 [review-795-stale-agent-record] | 72a58d55-61e8-427d-b780-bb1a6d9fbf11/gpt-6.2-sol (terminal) | 6.7 | 0.0 | - | route terminal-only |
| reviewer r1 [review-795-stale-agent-record-r2] | 72a58d55-61e8-427d-b780-bb1a6d9fbf11/gpt-6.2-sol (terminal) | 4.9 | 0.3 | unclassified | route terminal-only |

Estimate vs actual: time 120m vs 75.5m wall; lines 420 vs 519; weight 3 vs 3; review rounds 2
