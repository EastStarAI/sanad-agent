---
base_branch: main
merge_into: main
size: S
weight: 3
estimate_lines: 220
estimate_time: "60m"
estimate_rationale: "S by one shared discovery owner plus caller intent and focused tests; weight 3 by timeout/ownership safety and default-Home and cross-command coverage."
---

# 787 — Busy Agent is not a missing Agent for `sanad run` (card 466)

## Goal

When the Sanad Home has a recorded runtime owner or its port accepts a connection, the first CLI discovery uses the existing patient targeted probe so a healthy Agent whose event loop is busy for 1–4 s is attached to instead of being reported as missing (`Could not confirm a healthy Sanad daemon for this Sanad Home; an in-process runtime cannot take over a Home owned by another runtime.`, exit 78). A Home with no recorded owner and a closed port still answers at once.

## Locked decisions and scope

1. **Root cause.** `LocalGatewayDiscovery.discover()` used the speculative `300 ms` probe for default-Home step 5 and the port scan; only an explicit target, an inherited URL/port, and a selected-Home runtime record called `probeTargeted`. The owner's normal `sanad run` has no `--home`/`SANAD_HOME`, so a busy daemon's `/health` exceeded 300 ms → `HealthProbe.timeout` → `isDaemonRunning: false` → `StandaloneFallbackStrategy.resolveDiscovery` returned null → `StandaloneCliTurnClient.start()` conflicted with the daemon's `.runtime-owner.lock` → `OneshotRunner` printed the exit-78 message.
2. **One shared fix in `agent/lib/cli/discovery/local_gateway_discovery.dart`.** For the default Home, first probe its own `.local_gateway_endpoint.json` when it is owner-only, matches this Home, and its owner process is alive, using the existing `probeTargeted` policy. Otherwise probe the default port `58085` with `probeTargeted` instead of the speculative `probeHealth`. Refusals remain definitive (`HealthProbe.noAnswer` is never retried), so a Home with no owner and a closed port answers at once. The `58086`–`58185` scan keeps the speculative bound. No new timeout constant or policy is introduced; `probeTimeout` still forces one request per targeted probe.
3. **`startupAttach` reaches every first discovery, not just `sanad run`.** `LocalGatewayClientConnector.discoverAndConnect` (owner of first discovery for `sanad session …`, `sanad providers usage`, workspace gateway client, and `sanad chat`) and `WorkspaceCliService.create` select `GatewayDiscoveryIntent.startupAttach`. `sanad doctor` keeps its explicit `500 ms` single probe; reconnect and `ForcedStandaloneOwnershipGuard` keep `singleProbe`. This checkout has no `sanad stats` command.
4. **No new policy or waits.** Budget stays `2 s` per attempt, `15 s` total, `250 ms` retry delay; only `/health` request timeouts are retried. A closed loopback port refuses immediately, so no-owner/closed-port runs do not wait.
5. **Tests first.** Red tests must fail on the unmodified discovery and then pass. Real waits stay under 3 s or use an injected clock/budget. No runtime or daemon is started; no command touches `~/.sanad` or an existing Test Home.

## Gates

### G0 — Task record and investigation
- [x] Create this task file with weight 3, the root cause, and the caller inventory.
- [x] Inventory every CLI command that goes through the shared first discovery.

Evidence: `OneshotRunner` is the initial `sanad run` attach; `GatewayCommandBase` subclasses use `LocalGatewayClientConnector.discoverAndConnect` (including `sanad session …`, `sanad providers usage`, `sanad chat` and the interactive REPL); `WorkspaceCliService.create` resolves workspace mode. `sanad doctor` passes its explicit `500 ms` probe; the forced-standalone ownership pre-check keeps `GatewayDiscoveryIntent.singleProbe`. This checkout has no `sanad stats` command.

### G1 — Red tests
- [x] Add default-Home tests proving the unmodified discovery fails: slow recorded endpoint, accepting default port with no record, closed port with no owner, dead listener with a live recorded owner, and a single-probe caller.
- [x] Add a real compiled-CLI `sanad run` test using a temporary `HOME` (no `SANAD_HOME`), a temporary default Home endpoint record, and a busy gateway answering after 2–3 s.
- [x] Run the new tests before the production change and record the red output.

Evidence: added in `agent/test/cli/local_gateway_home_endpoint_isolation_test.dart`: `a recorded owner makes the first default-Home probe patient` (single-probe caller), `a default Home attaches to a recorded endpoint that answers after 2-3 s`, `a default Home without a record probes an accepting port patiently`, `a default Home with no owner and a closed port answers at once`, and `a dead recorded listener fails within the startup budget`. Added in `agent/test/cli/run_command_test.dart`: `a default Home sanad run attaches when the daemon answers after 2-3 s`.

Red before the production change: the first, second, third, and fifth isolation tests failed because the unmodified default-Home branch ignored the recorded endpoint and used the `300 ms` speculative probe (`result.isDaemonRunning` was false; the dead-record diagnostics were empty instead of `daemon busy; retrying health probe (attempt 2).`). The no-owner closed-port test passed before and after as the no-added-wait guard. The compiled CLI test exited `78` with `Error: Could not confirm a healthy Sanad daemon for this Sanad Home; an in-process runtime cannot take over a Home owned by another runtime.`

### G2 — Shared discovery fix
- [x] Route the default Home's live runtime record and default-port probe through `probeTargeted` without changing the speculative scan or the explicit `probeTimeout` override.
- [x] Select `GatewayDiscoveryIntent.startupAttach` for `LocalGatewayClientConnector.discoverAndConnect` and `WorkspaceCliService.create`.
- [x] Keep `local_gateway_discovery.dart` under the 1000-line limit and do not grow allowlisted `oneshot_runner.dart`.

Evidence: `agent/lib/cli/discovery/local_gateway_discovery.dart` default-Home step 5 reads its own live endpoint record and probes it through `probeTargeted`, then probes default port `58085` through `probeTargeted` unless the recorded probe already exhausted the startup budget; the `58086`–`58185` scan remains speculative. `agent/lib/cli/client/local_gateway_client_connector.dart` and `agent/lib/cli/workspace/workspace_cli_service.dart` select `startupAttach`. Line counts: `local_gateway_discovery.dart` 928 lines; `oneshot_runner.dart` unchanged at 1450 lines.

### G3 — Docs and guards
- [x] Update `docs/technical/sanad_cli_architecture.md` discovery contract.
- [x] Update `docs/agent_engine/sanad_delegate_relay.md` probe policy.
- [x] Update the owning AGENTS discovery statement if it is made stale.
- [x] Run the focused tests, `fvm dart analyze` in `agent/`, and `agent/test/guards`.

Evidence:
- `agent/test/cli/local_gateway_home_endpoint_isolation_test.dart` + `agent/test/cli/run_command_test.dart`: 87 passed, exit 0, duration=11702ms, queue wait=77ms (latest combined run; log `1798075074517-93363-80d4.log`).
- `agent/test/cli/local_gateway_cli_client_test.dart` + `session_command_test.dart` + `workspace_command_test.dart` + `repl_session_test.dart`: 286 passed, exit 0, duration=13455ms, queue wait=80ms (log `1798075239934-96396-acc43.log`).
- `agent/test/guards`: 43 passed, exit 0, duration=13262ms, queue wait=71ms (log `1798075099931-93694-7dc1f.log`); explicit `agent/test/guards/oneshot_standalone_probe_contract_guard.dart`: 1 passed, exit 0, duration=1299ms, queue wait=76ms (log `1798075115840-95380-ca79a.log`).
- `fvm dart analyze` in `agent/`: `No issues found!`, exit 0.
- Documentation updated in `docs/technical/sanad_cli_architecture.md`, `docs/agent_engine/sanad_delegate_relay.md`, and `agent/AGENTS.md`.

### G4 — Verification, archive and local commit
- [x] Run the landing checks with `LC_ALL=en_US.UTF-8`: `ruby scripts/ci/check_plan_numbers.rb` and `ruby scripts/ci/check_done_gates.rb main`.
- [x] Mark every gate and acceptance criterion with evidence.
- [x] `git mv docs/plans/tasks/787-busy-agent-run.md docs/plans/tasks/done/787-busy-agent-run.md` and add the entry to `docs/llms.txt`.
- [x] Commit locally only (no push, no PR, no attribution lines, no tracker).

Evidence: landing commands run from the repository root with `LC_ALL=en_US.UTF-8`; both exit 0. The task file is archived at `docs/plans/tasks/done/787-busy-agent-run.md` and listed in `docs/llms.txt`. Local commit only; worktree clean, nothing pushed, no PR or tracker update.

## Acceptance Criteria

- [x] A default-Home recorded endpoint whose listener answers after 2–3 s attaches; the compiled real `sanad run` with a temporary `HOME` exits 0 and prints the gateway answer. (Isolation test and compiled CLI test pass.)
- [x] A default Home with no record whose port accepts the connection but answers slower than 300 ms uses the patient targeted probe and attaches. (`a default Home without a record probes an accepting port patiently`.)
- [x] A default Home with no owner and a closed port returns not running at once, with no retry diagnostic and no added wait. (`a default Home with no owner and a closed port answers at once`; one request, empty diagnostics, under 500 ms.)
- [x] A default Home with a dead listener named by a live recorded owner fails within the startup budget (no unbounded wait and no second budget). (`a dead recorded listener fails within the startup budget`; injected budget, four attempts, at most 400 ms.)
- [x] Other first-discovery callers share the patient policy (`sanad session …`, `sanad providers usage`, workspace, `sanad chat`); `sanad doctor` keeps its explicit `500 ms` override; reconnect and forced-standalone keep `singleProbe`. (`LocalGatewayClientConnector.discoverAndConnect` and `WorkspaceCliService.create` pass `startupAttach`; existing single-probe guards pass.)
- [x] Focused tests pass with recorded durations, `fvm dart analyze` in `agent/` is clean, and `agent/test/guards` passes.
- [x] Discovery documentation states that a default Home with a recorded owner or an accepting port uses the patient targeted probe while a no-owner/closed-port Home answers at once.
- [x] Task file lives at `docs/plans/tasks/done/787-busy-agent-run.md`, `docs/llms.txt` lists it, and the landing scripts pass.

## Definition of Done

- [x] Red evidence exists for the new tests before the fix.
- [x] Focused test commands and durations are recorded.
- [x] `fvm dart analyze` in `agent/` is clean.
- [x] `agent/test/guards` passes.
- [x] `check_plan_numbers.rb` and `check_done_gates.rb main` pass from the repository root with `LC_ALL=en_US.UTF-8`.
- [x] Documentation updated in the same commit.
- [x] Local commit only; task file archived and indexed in `docs/llms.txt`.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | subq-savant-1.5 (terminal) | - | - | - | route terminal-only; single local session |

Estimate vs actual: time 60m vs not separately timed; lines 220 vs 485 changed (583 with this task record and its index line); weight 3 vs -; review rounds 0
