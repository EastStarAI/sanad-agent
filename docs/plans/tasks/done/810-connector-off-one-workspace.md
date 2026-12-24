---
base_branch: main
merge_into: main
size: S
weight: 3
estimate_time: 60m
estimate_lines: 120
estimate_rationale: "S by one session-usage owner plus one focused test file; weight 3 by red-first coverage of two faults and one regression."
---

# Connector off in one workspace

## Goal

Turning a connector off, or removing it, in one workspace closes the shared MCP session
only when no registered workspace still resolves that connector enabled, and never closes
a session another workspace still uses.

## Locked decisions and scope

- The connection pool in `McpRuntimeManager` is keyed by connector name and shared by
  every workspace, so one workspace-scoped mutation owns no session by itself.
- **One owner decides "is this session still used":** `McpSessionUsage`
  (`agent/lib/capabilities/mcp/mcp_session_usage.dart`) answers it from the effective
  connector configurations of the registered workspaces, the same documents that decide
  enablement. `WorkspaceMcpCoordinator` invokes it after a save or delete. No separate
  usage counter is added: the configuration documents already are that record.
- **Fault 1 (under-close):** a workspace that turns a connector off by creating its first
  workspace entry never closed the session, even when it was the last workspace resolving
  it (`existing == null` skipped the teardown branch).
- **Fault 2 (over-close):** editing an old workspace-scoped entry to off closed the shared
  session although another workspace still resolved it.
- A workspace counts as a user while its effective MCP configuration resolves the
  connector `enabled`; the tool-group narrowing stays an execution gate and does not own
  session lifetime. A device-scope-only session can reconnect on demand.
- **Out of scope:** per-configuration pooling (the recorded 757 follow-up), revocation
  (it deliberately drops the session and cached tools), and tool-group policy changes.
- Delivery is local: commit only, no push, no PR, no tracker.

## Execution gates

### G0 - Discovery
- [x] Read `agent/AGENTS.md`, `agent/lib/capabilities/mcp/AGENTS.md`, the MCP runtime
      manager, the workspace MCP coordinator, and the 757 decisions.
- [x] Confirm the two faults on the save path: `_saveMcpServerUnlocked` only tore down
      when the edited scope already had an entry whose `enabled` changed.

### G1 - Red-first tests
- [x] Add `agent/test/interfaces/workspace_mcp_session_ownership_test.dart` covering:
      off here while another workspace resolves it (no close); off here as the last
      workspace user (close); an old workspace entry edited to off while another
      workspace resolves it (no close); turning it on again opens a new session.
- [x] Record all four failing against the previous code: two over-closed (forgot a
      session another workspace resolved), one under-closed (kept it as the last
      workspace user), and one did not reconnect after being turned on again.

### G2 - Implementation
- [x] Give `WorkspaceMcpCoordinator` the registered workspace list from
      `LocalWorkspaceRuntimeService` (the same owner warm-up and workspace policy use).
- [x] After a save or delete, close the session only when no registered workspace still
      resolves the connector enabled; keep it otherwise. An unreadable document keeps
      the session (fail closed).
- [x] Extract the session consequence into `McpSessionUsage` so the coordinator stays
      under the file-size ratchet (991 lines): the new owner holds the fence and release
      decision, the coordinator keeps its mutation serialization.

### G3 - Verification
- [x] Focused test file green with durations (3016 ms), `fvm dart analyze` clean,
      `agent/test/guards` green (13183 ms). Related suites also green:
      connector_authorization_revocation (3789 ms), connector_catalog_commands
      (5188 ms), mcp_configuration (1866 ms), local_workspace_runtime_service (2785 ms),
      mcp_runtime_manager (3503 ms), connector_removal_deferred (2563 ms).
- [x] `ruby scripts/ci/check_plan_numbers.rb` and
      `ruby scripts/ci/check_done_gates.rb main` from the root with
      `LC_ALL=en_US.UTF-8`.

### G4 - Delivery
- [x] Owning docs updated where the described behavior changed.
- [x] Archive this file to `docs/plans/tasks/done/` and update `docs/llms.txt`.
- [x] Commit locally with no push, PR, tracker update, or runtime.

## Acceptance Criteria

- [x] Given two workspaces resolve a connector enabled, when one turns it off, then its
      MCP session stays open.
- [x] Given one workspace was the last to resolve a connector enabled, when it turns it
      off, then the session closes.
- [x] Given an old workspace-scoped entry, when it is edited to off while another
      workspace resolves the connector, then the session stays open.
- [x] Given the session closed, when the connector is enabled again, then the next
      listing opens a new session.
- [x] Automated coverage proves all four cases in one focused test file.

## Definition of Done

- [x] Analyzer clean, focused tests green with durations, guards green.
- [x] Landing checks pass from the root.
- [x] Owning documentation updated in the same change.
- [x] Task plan moved to `docs/plans/tasks/done/` and `docs/llms.txt` updated.
- [x] Committed locally; no push, PR, tracker update, or runtime started.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | 6982859f-48cb-4025-9821-1326b7d332bf/subq-savant-1.4 (terminal) | 15.4 | 0.0 | - | route terminal-only |
| reviewer r1 [review-810-connector-off-one-workspace] | 411a17e1-393e-4c59-b1fa-88575db044ed/deepseek-v4.1-flash (terminal) | 6.7 | 0.0 | - | route terminal-only |

Estimate vs actual: time 60m vs 22.5m wall; lines 120 vs 422; weight 3 vs -; review rounds 1
