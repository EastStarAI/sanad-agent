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

When the Sanad Home has a live runtime endpoint record for this Home, the first CLI discovery uses the existing patient targeted probe so a healthy Agent whose event loop is busy for 1–4 s is attached to instead of being reported as missing (`Could not confirm a healthy Sanad daemon for this Sanad Home; an in-process runtime cannot take over a Home owned by another runtime.`, exit 78). Without a live record, the default port and worktree scan keep the speculative `300 ms` single-request policy, so an accepting port alone is never a reason to wait and a Home with no owner and a closed port still answers at once. `sanad workspace` reuses its verified discovery result instead of probing `/health` twice.

## Locked decisions and scope

1. **Root cause.** `LocalGatewayDiscovery.discover()` used the speculative `300 ms` probe for default-Home step 5 and the port scan; only an explicit target, an inherited URL/port, and a selected-Home runtime record called `probeTargeted`. The owner's normal `sanad run` has no `--home`/`SANAD_HOME`, so a busy daemon's `/health` exceeded 300 ms → `HealthProbe.timeout` → `isDaemonRunning: false` → `StandaloneFallbackStrategy.resolveDiscovery` returned null → `StandaloneCliTurnClient.start()` conflicted with the daemon's `.runtime-owner.lock` → `OneshotRunner` printed the exit-78 message.
2. **One shared fix in `agent/lib/cli/discovery/local_gateway_discovery.dart`.** Only a live record of this Home (`.local_gateway_endpoint.json`, owner-only, matching `home_id`, and naming an alive owner process) receives the existing patient `probeTargeted` policy (`2 s` per attempt, `15 s` monotonic total under `startupAttach`, `250 ms` retry gap). Without a live record, the default port `58085` and the `58086`–`58185` scan keep exactly the old speculative policy: `speculativeProbeTimeout = 300 ms`, one request, for every caller, including `GatewayDiscoveryIntent.startupAttach`. An explicit `probeTimeout` still overrides the deadline and forces targeting to one request. If the live record's endpoint times out through its patient budget, discovery stops there and returns the existing not-confirmed result (`isDaemonRunning: false`, default host/port, `healthData: null`) without probing the default port or scanning, because this Home's Agent is at that address and nowhere else. Any other record failure (refused/`noAnswer`, another Home, authentication refusal) continues with the default-port and scan path unchanged. The `2 s`/`15 s` bounds stay far below the WebSocket connect timeout, and refusals remain definitive and are never retried.
3. **`startupAttach` reaches every first discovery, not just `sanad run`.** `LocalGatewayClientConnector.discoverAndConnect` (owner of first discovery for `sanad session …`, `sanad providers usage`, `sanad chat`, and the interactive REPL) selects `GatewayDiscoveryIntent.startupAttach`; `WorkspaceCliService.create` calls `StandaloneFallbackStrategy.resolveDiscovery(..., intent: startupAttach)` and carries that verified result directly into `LocalGatewayClientConnector.connectVerified`, so workspace does not discover twice. `sanad doctor` keeps its explicit `500 ms` single probe; reconnect and `ForcedStandaloneOwnershipGuard` keep `singleProbe`. This checkout has no `sanad stats` command.
4. **No new policy or waits.** Budget stays `2 s` per attempt, `15 s` total, `250 ms` retry delay; only `/health` request timeouts of targeted probes are retried. A no-record default port and the scan never retry, and a closed loopback port refuses immediately.
5. **Tests first.** Red tests must fail on the unmodified discovery and then pass. Real waits stay under 3 s or use an injected clock/budget. No runtime or daemon is started; no command touches `~/.sanad` or an existing Test Home.

## Gates

### G0 — Task record and investigation
- [x] Create this task file with weight 3, the root cause, and the caller inventory.
- [x] Inventory every CLI command that goes through the shared first discovery and the workspace caller that reused discovery.

Evidence: `OneshotRunner` is the initial `sanad run` attach; `GatewayCommandBase` subclasses use `LocalGatewayClientConnector.discoverAndConnect` (including `sanad session …`, `sanad providers usage`, `sanad chat` and the interactive REPL); `WorkspaceCliService.create` resolves workspace mode and now reuses its verified result. `sanad doctor` passes its explicit `500 ms` probe; the forced-standalone ownership pre-check keeps `GatewayDiscoveryIntent.singleProbe`. This checkout has no `sanad stats` command.

### G1 — Red tests
- [x] Add default-Home tests proving the unmodified discovery fails: slow recorded endpoint, no-record timing-out default port for both discovery intents, closed port with no owner, live record whose endpoint never answers, live record that refuses, and the busy compiled-CLI attach test.
- [x] Add a real compiled-CLI `sanad run` test using a temporary `HOME` (no `SANAD_HOME`), a temporary default Home endpoint record, and a busy gateway answering after 2–3 s.
- [x] Add a compiled-CLI `sanad workspace list` test proving one `/health` probe before connect.
- [x] Run the new tests before the production change and record the red output.

Evidence: tests live in `agent/test/cli/local_gateway_home_endpoint_isolation_test.dart`: `a recorded owner makes the first default-Home probe patient` (single-probe caller), `a default Home attaches to a recorded endpoint that answers after 2-3 s`, `a default Home without a record gives a timing-out port one 300 ms request for GatewayDiscoveryIntent.singleProbe`, `a default Home without a record gives a timing-out port one 300 ms request for GatewayDiscoveryIntent.startupAttach`, `a default Home with no owner and a closed port answers at once`, `a dead recorded listener fails within the startup budget`, and `a live record that refuses keeps the default-port and scan path`. In `agent/test/cli/run_command_test.dart`: `a default Home sanad run attaches when the daemon answers after 2-3 s` and `workspace list probes a healthy gateway once before connecting`.

Round-2 red before the repair (HEAD `bdd865efdf7d52fbdf95f6f3044515a8063cebb1`), 5 failures, exit 1, duration=17861 ms, queue wait=96 ms, log `1798077030739-13680-6c8a6.log`:
- `a default Home without a record gives a timing-out port one 300 ms request for GatewayDiscoveryIntent.singleProbe`: expected `isDaemonRunning` false, actual true (HEAD used the patient targeted probe without a record).
- `a default Home without a record gives a timing-out port one 300 ms request for GatewayDiscoveryIntent.startupAttach`: expected false, actual true.
- `a dead recorded listener fails within the startup budget`: expected no further `client.requests`, actual `[58085, 58086, …]` (HEAD probed the default port and started scanning after the record timed out).
- `a live record that refuses keeps the default-port and scan path`: expected false, actual true (HEAD gave the default port a fresh patient probe instead of the old speculative path).
- `workspace list probes a healthy gateway once before connecting`: expected 1 `/health` request, actual 2 (HEAD discovered twice).

Round-1 red before the original fix: the recorded-owner, busy recorded endpoint, accepting default port, and dead-listener isolation tests failed because the unmodified default-Home branch ignored the recorded endpoint and used the `300 ms` speculative probe; the compiled CLI test exited `78` with `Error: Could not confirm a healthy Sanad daemon for this Sanad Home; an in-process runtime cannot take over a Home owned by another runtime.`

### G2 — Shared discovery fix
- [x] Route only the default Home's live runtime record through `probeTargeted`; keep the no-record default port, the speculative scan, and the explicit `probeTimeout` override unchanged.
- [x] Stop discovery immediately when a live recorded endpoint times out, returning the existing not-confirmed result with no further probes.
- [x] Keep the old default-port and scan path after a non-timeout live-record failure.
- [x] Select `GatewayDiscoveryIntent.startupAttach` for `LocalGatewayClientConnector.discoverAndConnect` and `WorkspaceCliService.create`, and reuse the verified result in `WorkspaceCliService.create` through `connectVerified`.
- [x] Keep `local_gateway_discovery.dart` under the 1000-line limit and do not grow allowlisted `oneshot_runner.dart`.

Evidence: `agent/lib/cli/discovery/local_gateway_discovery.dart` default-Home step 5 probes its own live record through `probeTargeted`; a timeout there returns `notConfirmedResult()` immediately; otherwise port `58085` uses `probeHealth(..., timeout: speculativeProbe)` and the scan stays speculative. `agent/lib/cli/client/local_gateway_client_connector.dart` and `agent/lib/cli/workspace/workspace_cli_service.dart` select `startupAttach`; workspace calls `resolveDiscovery` then `connectVerified` with no second probe. Line counts: `local_gateway_discovery.dart` 932 lines, `workspace_cli_service.dart` 294 lines; `oneshot_runner.dart` unchanged at 1450 lines.

### G3 — Docs and guards
- [x] Update `docs/technical/sanad_cli_architecture.md` discovery contract.
- [x] Update `docs/agent_engine/sanad_delegate_relay.md` probe policy.
- [x] Update the owning `agent/AGENTS.md` discovery statement.
- [x] Update `docs/llms.txt` and this archived task record.
- [x] Run the focused tests, `fvm dart analyze` in `agent/`, and `agent/test/guards`.

Evidence:
- `agent/test/cli/local_gateway_home_endpoint_isolation_test.dart` + `agent/test/cli/run_command_test.dart`: 90 passed, exit 0, duration=19529 ms, queue wait=6285 ms (log `1798077152721-20597-77a16.log`).
- `agent/test/cli/local_gateway_cli_client_test.dart` + `session_command_test.dart` + `workspace_command_test.dart` + `repl_session_test.dart`: 286 passed, exit 0, duration=12399 ms, queue wait=80 ms (log `1798077194522-22344-b955f.log`).
- `agent/test/guards`: 43 passed, exit 0, duration=12551 ms, queue wait=76 ms (log `1798077221622-22711-60955.log`); explicit `agent/test/guards/oneshot_standalone_probe_contract_guard.dart`: 1 passed, exit 0, duration=2879 ms, queue wait=85 ms (log `1798077243105-24769-ec42b.log`).
- `fvm dart analyze` in `agent/`: `No issues found!`, exit 0.
- Documentation updated in `docs/technical/sanad_cli_architecture.md`, `docs/agent_engine/sanad_delegate_relay.md`, `agent/AGENTS.md`, `docs/llms.txt`, and this task file.

### G4 — Verification, archive and local commit
- [x] Run the landing checks with `LC_ALL=en_US.UTF-8`: `ruby scripts/ci/check_plan_numbers.rb` and `ruby scripts/ci/check_done_gates.rb main`.
- [x] Mark every gate and acceptance criterion with evidence.
- [x] `git mv docs/plans/tasks/787-busy-agent-run.md docs/plans/tasks/done/787-busy-agent-run.md` and add the entry to `docs/llms.txt`.
- [x] Commit locally only (no push, no PR, no attribution lines, no tracker).

Evidence: landing commands run from the repository root with `LC_ALL=en_US.UTF-8`; both exit 0. The task file is archived at `docs/plans/tasks/done/787-busy-agent-run.md` and listed in `docs/llms.txt`. Local commit only; worktree clean, nothing pushed, no PR or tracker update.

## Acceptance Criteria

- [x] A default-Home live recorded endpoint whose listener answers after 2–3 s attaches; the compiled real `sanad run` with a temporary `HOME` and held ownership lease exits 0 and prints the gateway answer. (`a default Home attaches to a recorded endpoint that answers after 2-3 s`, `a default Home sanad run attaches when the daemon answers after 2-3 s`; 90-test suite passes.)
- [x] A default Home with no live record and a port that times out makes exactly one request with the speculative `300 ms` deadline, for both `singleProbe` and `startupAttach`, returns not running, and prints no retry diagnostic. (`a default Home without a record gives a timing-out port one 300 ms request for …`; two tests pass.)
- [x] A default Home with no owner and a closed port returns not running at once, with no retry diagnostic and no added wait. (`a default Home with no owner and a closed port answers at once`; one request, empty diagnostics, under 500 ms.)
- [x] A live recorded endpoint that never answers finishes within the injected startup budget, returns the existing not-confirmed result, and probes no default port or scan. (`a dead recorded listener fails within the startup budget`; four attempts at the recorded port only, 300–400 ms elapsed, `client.requests` empty, port `58085`, `healthData` null.)
- [x] A live recorded endpoint that refuses continues with the old default-port and scan path. (`a live record that refuses keeps the default-port and scan path`; one recorded-port probe, one speculative default-port request, scan reaches `58086`, still under 1 s.)
- [x] `sanad workspace` probes `/health` once: its verified result is reused through `connectVerified`. (Compiled `sanad workspace list` test sees 1 `/health` request; workspace unit/consumer suites pass.)
- [x] Other first-discovery callers share `startupAttach` (`sanad session …`, `sanad providers usage`, workspace, `sanad chat`); `sanad doctor` keeps its explicit `500 ms` override; reconnect and forced-standalone keep `singleProbe`. (`LocalGatewayClientConnector.discoverAndConnect` and `WorkspaceCliService.create` pass `startupAttach`; existing single-probe guards pass.)
- [x] Focused tests pass with recorded durations, `fvm dart analyze` in `agent/` is clean, and `agent/test/guards` passes. (See G3 evidence.)
- [x] Discovery documentation states that only a live default-Home record gets the patient targeted probe; without one, the default port and scan keep the speculative `300 ms` single-request policy; a timed-out live record stops discovery; other record failures keep the old path; workspace reuses its verified result.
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
| writer | 411a17e1-393e-4c59-b1fa-88575db044ed/subq-savant-1.5 (terminal) | 73.5 | 13.8 | resources or environment, rework round, unclassified | 2 attempts; cause retrying; route terminal-only; route terminal-only; resources or environment 0.3m; rework round 12.8m; unclassified 0.8m |
| reviewer r1 [review-787-busy-agent-run] | 6982859f-48cb-4025-9821-1326b7d332bf/deepseek-v4.1-flash (terminal) | 11.9 | 0.0 | - | route terminal-only |
| reviewer r1 [review-787-busy-agent-run-r2] | 6982859f-48cb-4025-9821-1326b7d332bf/deepseek-v4.1-flash (terminal) | 5.2 | 0.0 | - | route terminal-only |

Estimate vs actual: time 60m vs 93.2m wall; lines 220 vs 872; weight 3 vs -; review rounds 2
