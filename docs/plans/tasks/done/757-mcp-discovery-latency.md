---
base_branch: main
merge_into: main
size: M
weight: 3
estimate_lines: 340
estimate_time: 90m
estimate_rationale: "M: two owned lib files, one new focused test file, two existing tests updated, three docs; weight 3 for the concurrency, cache-sharing, and warm-up contracts."
---

# Task 757: MCP discovery latency

## Goal

A turn never waits for connector tool listing it could already have: connectors
that miss are listed at the same time, an answer cached for one effective
configuration serves every workspace, and the listing is already running when
the first message arrives after a daemon restart.

## Evidence

Measured on the owner's machine today (`turn_stage` trace, 17 turns):
`discovery_mcp` is the largest part of the time before the user's message is
echoed. Median 1.08 s, p90 3.2 s, twice 14.8 s and 16.2 s right after a restart;
with a cached answer 1-2 ms. Three connectors listed one after another; the
slow one is remote with 84 tools. 12 of 17 turns were a miss.

## Locked Decisions and Scope

- **D1 - Cache identity is the connector's effective configuration, not the
  workspace.** `McpToolSpecsListing` keeps `name -> fingerprint -> entry`.
  A workspace is only a way to resolve that configuration: two workspaces that
  resolve the same effective configuration share one answer, and a different
  configuration (draft test, stale edit, workspace override) never serves
  another workspace's tools. A failure is recorded under its own fingerprint,
  so it is never spread to another configuration.
- **D2 - One request per configuration.** Concurrent misses for the same
  `name + fingerprint` join a single in-flight future (a turn and the warm-up,
  or two turns). The entry is removed from the in-flight map when it settles.
- **D3 - Connectors are listed concurrently, the result stays ordered.**
  Every enabled connector starts at once; specs are concatenated in the
  configured order, not completion order. Each connector's `mcp_server` trace
  line keeps its configured `index` and reports that connector's own measured
  duration, emitted in configured order after the pass.
- **D4 - The listing no longer closes live connections.** The pool is
  process-wide and keyed by connector name, so a workspace-scoped listing has
  no authority over a session another workspace may be using; closing it
  forced that workspace to reconnect without invalidating its (shared) answer -
  the reconnect loop this task must avoid. Connection lifetime keeps its
  existing owners: the save that disables or removes a connector (it closes the
  session at that moment), a changed configuration in `_getOrConnectClient`, a
  failed listing, a cancelled execution, `forgetServer` on revocation and
  deletion, and `dispose`. A listing running when its connector is revoked,
  deleted, or fenced writes nothing back and is not retried. The `disconnected`
  field stays in the `discovery_mcp` marker (extend, do not rename) and reports
  `0`.
- **D5 - Warm-up starts once at daemon readiness.** For the default scope and
  every registered workspace, enabled connectors are listed in the background:
  unawaited, never in front of startup, never opening a disabled connector,
  never starting a sign-in or showing a card (listing only connects; an
  OAuth-less connector fails with a bounded authorization-required error), and
  silent on failure. Warm-up records only successful answers: a transient
  failure at startup must not be cached as the connector's answer and suppress
  the first turn's retry. A turn that arrives while warm-up runs joins its
  request (D2). Scopes are warmed one at a time so two workspaces with
  different configurations of one connector cannot close each other's
  connection in the same pass; within a scope all connectors run at once. One
  pass attempts each connector name and configuration once, failed ones
  included.
- **Out of scope:** no new user-facing option, no new dependency, no change to
  the connection pool's name key (that is a larger ownership change), no
  change to the OAuth flow, and no rename of any existing trace stage or field.

## References

- `refrence_projects/hermes-agent` at `111c23a34751e73dab85a307181577cea2197766`:
  `tools/mcp/manager.py` `_discover_all` connects every candidate with
  `asyncio.gather` under a bounded semaphore and records each server's outcome
  separately.
- `refrence_projects/opencode` at `e441dafb09857d797416c9e4573a2217b63e8797`:
  `packages/core/src/mcp/index.ts` keeps entries keyed by server name with
  their config, starts initial connections asynchronously so one slow server
  does not block startup, and serializes shared remote endpoints instead of
  bursting them.

## Gates

### G0 - Discovery and decisions
- [x] Confirm 757 is free on `main` and in open PRs. (`git ls-tree main | grep 757` empty; no open PR named 757 or MCP; the merged `main` later brought 755/756, so 757 is still the next number.)
- [x] Read `agent/AGENTS.md`, `agent/lib/capabilities/mcp/AGENTS.md`, the MCP
      listing and runtime manager source, and the docs that state the old
      behavior.
- [x] Record D1-D5 above, including the connection-teardown decision.

### G1 - Tests first (red)
- [x] New `agent/test/capabilities/mcp_tool_specs_listing_test.dart`: three fake
      connectors with delays prove the parallel time and the configured order.
- [x] A second workspace with the same effective configuration makes no
      request; a different configuration makes one.
- [x] Concurrent misses for one connector make one request.
- [x] Failure isolation: a failing connector never withdraws another's answer,
      and its failure stays under its own configuration. (Round 2, card 381: a listing fenced by revocation, deletion, or a reconfiguration writes neither tools nor a failure back and is not retried.)
- [x] Warm-up joins the first turn instead of starting a second request.
- [x] Revocation empties every workspace and configuration of one connector.
- [x] Update the existing tests that encode the old per-workspace cache, the
      listing teardown, and the concurrent-connect path
      (`mcp_runtime_manager_test.dart`, `mcp_elicitation_runtime_test.dart`,
      `connector_tool_prune_test.dart`).
- [x] Run the new tests and record the red output. (Red: `warmUp` undefined and the constructor seam not yet changed.)

### G2 - Implementation
- [x] `McpToolSpecsListing`: shared configuration-keyed cache, in-flight
      coalescing, concurrent listing with ordered assembly, no connection
      teardown, per-connector trace durations. (Round 2, card 381: a per-name fence checked before storing and before the retry connects; the save path closes a disabled or removed connector's session. Round 4: the retry gate reads that same fence, a reconfigure save leaves the session for the next connect, and a call interrupted by a closed session is never sent again.)
- [x] `McpToolSpecsListing.warmUp`: enabled connectors only, successes only,
      never throws. (Round 2, card 381: one pass attempts each name+configuration once, failed ones included.)
- [x] `McpRuntimeManager`: expose `warmUpToolSpecs`, drop the unused
      `activeServerNames` seam, keep `record`/`forgetServer`/`cachedFor`.
- [x] `agent/bin/daemon.dart`: start warm-up once after readiness, unawaited,
      with registered workspace paths, failure swallowed.

### G3 - Documentation
- [x] `agent/lib/capabilities/mcp/AGENTS.md`: cache identity and sharing,
      parallel listing, single-flight, warm-up, teardown ownership, trace
      fields. (Round 2: fence, save-path teardown, per-pass dedupe, trace markers.)
- [x] `docs/technical/mcp_server_configuration.md`: the same durable facts.
- [x] `docs/qa_maintenance/agent_turn_startup_performance_qa.md`: stage order
      and the warm-up.
- [x] Any other doc stating the old per-workspace cache or sequential listing.
      (None other found: the runtime contracts already described the pool by
      name and the per-connector invalidation.)

### G4 - Verification and delivery
- [x] `fvm dart analyze` in `agent/` is clean.
- [x] Focused tests pass and report durations: listing suite 15/15 (parallel
      case bounded by its 300 ms slowest connector inside the asserted
      [280, 470) ms window versus a 500 ms sequential sum; sharing cases add
      50-54 ms each; the controlled-clock trace test asserts configured index
      order, per-connector ms 10.00/5.00, `shared`/`connection=reuse`, and the
      `discovery_mcp` summary); 241 tests across the 16 affected files; 43
      guard tests; MCP suites re-run green after merging `main`.
- [x] `sanad-dev test -- test/guards` for the changed packages.
- [x] `ruby scripts/ci/check_plan_numbers.rb` and
      `ruby scripts/ci/check_done_gates.rb main`.
- [x] Merge the latest `main`, review the full diff, commit (no push, no PR).
- [x] Archive this file under `docs/plans/tasks/done/` and update
      `docs/llms.txt`.

## Acceptance Criteria

- [x] Given three connectors with different delays, when one turn lists them,
      then every connector starts before the first finishes and the returned
      specs follow the configured order.
- [x] Given a second workspace whose effective configuration equals the first,
      when it lists, then no connector request is made.
- [x] Given a workspace with a different effective configuration, when it
      lists, then it asks once and the first workspace's cached answer is
      unchanged.
- [x] Given two concurrent misses for one connector configuration, then exactly
      one request runs and both callers receive its answer.
- [x] Given one failing connector, then the other connectors' specs are still
      returned, the failure is answered from cache only for that
      configuration, and another configuration retries.
- [x] Given a warm-up already running, when the first turn lists the same
      configuration, then it joins that request instead of opening a second.
- [x] Given a warm-up that fails, then no failure is cached, nothing is logged
      to the user, and the first turn still tries.
- [x] Given revocation or deletion, then every workspace and configuration of
      that connector loses its cached answer and its session, and a listing
      already running writes nothing back and is not retried.
- [x] Given a connector enabled in one workspace and not in another, then
      listing the other workspace closes no live session.
- [x] Given a connector disabled or removed through the save path, then its
      live session is closed at that moment (Round 2, card 381).
- [x] Given a warm-up pass over several scopes, then each connector
      configuration is attempted once, failed ones included (Round 2).
- [x] Given a discovery trace, then `mcp_server` lines keep the configured
      `index` order with each connector's own duration and a `shared` marker,
      and `discovery_mcp` reports `shared` and `disconnected` (Round 2).
- [x] Existing behavior kept: fingerprint invalidation, `forgetServer` on
      revocation and deletion, `record()` from an inspection, `cachedFor` never
      connecting, and the existing trace stage names.

## Definition of Done

- [x] Analyzer clean and focused tests green with durations reported.
- [x] Guards and CI plan checks pass.
- [x] Owning docs updated in the same commit series.
- [x] Committed on `fix/757-mcp-discovery` with `main` merged; no push, no PR,
      no tracker update, no runtime started.
- [x] Task plan moved to `docs/plans/tasks/done/` and `docs/llms.txt` updated.

## Follow-ups

- The connection pool is still keyed by connector name only. Two workspaces
  with different configurations of one connector replace each other's session
  on demand; a per-configuration pool is the next ownership step.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | 6982859f-48cb-4025-9821-1326b7d332bf/subq-savant-1.4-free (terminal) | 61.0 | 31.6 | provider limit or slowness, resources or environment, rework round, unclassified | 4 attempts; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; route terminal-only; route terminal-only; provider limit or slowness 1m; resources or environment 0.3m; rework round 28.8m; unclassified 1.5m |
| reviewer r1 [review-757-mcp-discovery] | 6982859f-48cb-4025-9821-1326b7d332bf/deepseek-v4.1-flash (terminal) | 9.2 | 0.3 | provider limit or slowness, seat wait, unclassified | cause retrying; route terminal-only; provider limit or slowness 0.3m; seat wait 0m; unclassified 0m |
| reviewer r1 [review-757-mcp-discovery-r2] | 6982859f-48cb-4025-9821-1326b7d332bf/deepseek-v4.1-flash (terminal) | 5.2 | 0.0 | - | route terminal-only |
| reviewer r1 [review-757-mcp-discovery-r3] | 6982859f-48cb-4025-9821-1326b7d332bf/deepseek-v4.1-flash (terminal) | 3.7 | 0.0 | - | route terminal-only |
| reviewer r1 [review-757-mcp-discovery-r4] | 6982859f-48cb-4025-9821-1326b7d332bf/deepseek-v4.1-flash (terminal) | 2.7 | 0.3 | unclassified | route terminal-only |
| reviewer r2 [review-757-mcp-discovery-r4] | 6982859f-48cb-4025-9821-1326b7d332bf/deepseek-v4.1-flash (terminal) | 3.6 | 0.5 | rework round | route terminal-only |

Estimate vs actual: time 90m vs 100m wall; lines 340 vs 1405; weight 3 vs -; review rounds 5
