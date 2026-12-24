---
base_branch: main
merge_into: main
size: M
weight: 3
estimate_lines: 420
estimate_time: "2h"
estimate_rationale: "M by moving one process-command classification owner into a shared package and threading it through Agent record discovery, sanad-dev helpers, and test fixtures; weight 3 by stale-vs-busy ownership safety and focused cross-package tests."
---

# 795 — A stale Agent record is not a running Agent (card 476)

## Goal

`LocalGatewayEndpointRecord.ownerProcessIsAlive` no longer treats a live
unrelated process that reused the recorded PID as the Home's Agent: the record
is live only when the process exists and its command is a Sanad Agent runtime
(source run or compiled binary, any name in use). A busy or slow Agent is never
read as stale because liveness never probes the endpoint; when the command
cannot be read at all, the record keeps today's answer (alive) so a false stale
record can never let a second Agent start on the same Home.

## Locked decisions and scope

1. Move task 730's Agent-command check (`isAgentRuntimeCommand`) and the
   process identity reader it consumes out of `scripts/sanad_dev/` into one
   shared Pure-Dart owner (`shared/process_identity/`) consumed by both the
   Agent CLI and `sanad-dev`; never copy the check or keep a second classifier.
2. Recognize every Agent runtime command in use: source runs under
   `dart run`/`flutter run`/`sanad-dev` (`bin/sanad_agent.dart` + daemon role,
   or `bin/daemon.dart`), and compiled binaries (`sanad`, `sanad.exe`,
   `sanad-<sha>`, release names, and the app's bundled Agent under an app
   bundle) carrying the daemon/start role.
3. A live unrelated process with the recorded PID is stale: no `/health`
   probe, no token sent, same `home_runtime_stale` fail-closed behavior. A
   real Agent command stays live. An unreadable command keeps the existing
   alive answer, stated in the owner's doc comment.
4. Keep `isProcessAlive` pure existence liveness for existing callers and
   record every caller here:

   | Symbol | Caller | What changes |
   |---|---|---|
   | `ownerProcessIsAlive` | `agent/lib/cli/discovery/local_gateway_discovery.dart` selected-Home step 3 | Awaits the shared Agent-process check; a live non-Agent PID now fails closed as `home_runtime_stale` with no probe or token. |
   | `ownerProcessIsAlive` | `agent/lib/cli/discovery/local_gateway_discovery.dart` default-Home step 5 | Awaits it; only a live Agent command earns the patient recorded-endpoint probe; a live non-Agent PID falls back to the speculative default/scan path instead of waiting up to 15 s and sending the token. |
   | `isProcessAlive` | `LocalGatewayEndpointRecord.ownerProcessIsAlive` (moves to shared owner) | Still the existence check; the record adds the Agent-command check after it. |
   | `isProcessAlive` | `agent/lib/core/sanad_home/runtime_ownership.dart` `SanadRuntimeOwnershipHolder.isAlive` | Import moves to the shared owner; behavior unchanged — the exclusive lock is authority and the holder record may be a daemon or in-process standalone CLI, so existence-only remains correct for naming a holder. |
   | `isProcessAlive` | `agent/lib/core/sanad_home/supervisor_launcher_lease.dart` `_launcherRunning` | Import moves to the shared owner; behavior unchanged — the launcher is a `sanad-dev`/Dart process, not an Agent command. |
   | `isProcessAlive` | `LocalGatewayEndpointRecord.removeOwnedOnExit` / `removeIfOwned` shutdown paths | No change: they never consult liveness; they remove only a record matching their own pid/port atomically on every exit path. |
   | `isProcessAlive` | client `ClientCliOwnership.isProcessAlive` (separate Client CLI runtime record) | Not this helper and not the Agent endpoint record; unchanged. |
   | `isProcessAlive` | `agent/test/interfaces/platforms/sanad_gateway/local_gateway_endpoint_record_test.dart` | Import moves; existing existence assertions keep their answers. |

5. Out of scope: changing `/health` identity, changing ownership-lock or
   shutdown semantics, starting/stopping any real runtime, and touching Home
   state.

## Gates

### G0 — Task file and caller inventory
- [x] Create this task file with weight 3 and the full caller inventory.

### G1 — Red tests
- [x] Add focused tests proving a live unrelated process with the recorded PID
      is stale with no probe/token, before the production change.
- [x] Record the failing output and duration.
  - Red evidence: the focused isolation suite failed before the fix with
    `isDaemonRunning` true instead of `home_runtime_stale`; exit 1; 7750 ms.

### G2 — Shared owner and wiring
- [x] Create `shared/process_identity/` owning process existence/identity
      reading and the widened Agent-command classifier.
- [x] Move the task 730 check and sanad-dev identity reader there; remove the
      old definitions and update both packages' dependencies/imports.
- [x] Wire `LocalGatewayEndpointRecord.ownerProcessIsAlive` and its two
      discovery callers.
- [x] Keep existing record/discovery tests green with a live Agent-command
      test process fixture where they model a live owner.

### G3 — Tests, docs, guards
- [x] Cover live unrelated PID stale, real Agent commands live (source,
      `sanad`, `sanad-<sha>`, bundled app Agent), unreadable command alive, and
      platform-specific identity formats supported by the existing reader.
- [x] Update `agent/AGENTS.md` (or closest owner), `docs/technical/sanad_cli_architecture.md`,
      and `docs/llms.txt`.
- [x] Run focused tests with durations, `fvm dart analyze` for changed packages,
      and `agent/test/guards`.
  - Evidence: shared/process_identity 11 passed (1.3 s); agent endpoint record
    16 passed (7.8 s); agent Home isolation 47 passed, 1 skipped (6.1 s); local
    gateway CLI client 79 passed (17.3 s); focused `run_command` 1 passed
    (16.1 s); sanad_dev runtime ownership 9 passed (5.2 s), process chain 10
    passed (1.3 s), fingerprint 3 passed (5.8 s), bootstrap 20 passed, 1 skipped
    (18.0 s); `fvm dart analyze` clean for agent (13.2 s), scripts/sanad_dev
    (4.0 s), shared/process_identity (2.1 s); `agent/test/guards` 43 passed
    (13.6 s).

### G4 — Verification, archive, local commit
- [x] Run landing checks: `test/guards` of every changed package,
      `ruby scripts/ci/check_plan_numbers.rb`,
      `ruby scripts/ci/check_done_gates.rb main` with `LC_ALL=en_US.UTF-8`.
- [x] Move this task to `docs/plans/tasks/done/795-stale-agent-record.md`.
- [x] Commit locally only; no push, no PR, no attribution lines, no tracker.

## Acceptance Criteria

- [x] A live unrelated process holding the recorded PID is read as stale: no
      `/health` probe and no token sent.
- [x] A real Agent command line (source run or compiled `sanad`, `sanad-<sha>`,
      or app-bundled Agent) is read as live.
- [x] An unreadable process command keeps today's answer (alive), documented in
      the owner's doc comment.
- [x] A busy or slow Agent is never read as stale by this check.
- [x] Every `ownerProcessIsAlive` and `isProcessAlive` caller is accounted for
      above, including ownership/lock and shutdown paths.
- [x] Focused tests pass with recorded durations, analyzers are clean, and
      `agent/test/guards` plus landing scripts pass.

## Definition of Done

- [x] Red test evidence recorded before the fix.
- [x] Shared owner exists and both packages consume it; no copied classifier.
- [x] Focused tests and analyzers pass with durations.
- [x] Documentation and `docs/llms.txt` updated.
- [x] Task archived under `docs/plans/tasks/done/` and committed locally only.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---|---|---|---|
| Writer | deepseek-v4.1-flash | 32 | 0 | none | 04:05–04:37 EET; task file created 04:17 EET |

Estimate vs actual: time 32 min vs 2 h; lines ~810 vs 420; weight 3; review rounds 0
