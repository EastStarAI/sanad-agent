---
base_branch: main
merge_into: main
size: S
weight: 3
estimate_time: 45m
estimate_lines: 90
estimate_rationale: "S by one predicate in one owner plus focused tests; weight 3 by the in-flight call and the damaged document."
---

# Connector device users (card 499)

## Goal

Switching a connector off in the last workspace that uses it keeps its MCP
session while a conversation without a workspace can still use it, and closes
it only when nobody can.

## Locked decisions and scope

- `McpSessionUsage` (`agent/lib/capabilities/mcp/mcp_session_usage.dart`)
  stays the one owner of a connector mutation's session consequence. No second
  usage registry and no active-session lookup: enablement is answered from the
  same connector documents that decide it.
- A conversation without a workspace resolves the device-level (user) connector
  document, so that scope is one more user of the connector while it resolves
  the connector enabled. The registered workspaces are the others.
- A damaged connector document neither closes a session that may be in use nor
  crashes: an unreadable document keeps the session, in every scope.
- Card 383's repairs stay: off in one workspace keeps another workspace's
  session, and off in every scope (device and all workspaces) ends the session.
- Out of scope: per-configuration pooling, revocation (it deliberately drops
  the session), and tool-group narrowing (an execution gate, not a session
  owner).
- Delivery is local: commit only, no push, no PR, no tracker.

## Gates

### G0 - Discovery

- [x] Read `agent/AGENTS.md`, `agent/lib/capabilities/mcp/AGENTS.md`, the
      session-usage owner, the workspace MCP coordinator, and card 383's record.

### G1 - Red-first tests

- [x] Failing test on the real owner: with a tool call in flight for a
      conversation without a workspace, turning the connector off in the last
      workspace must not cut the session and the call must finish. Red before
      the fix (`Expected: empty, Actual: ['demo']`), green after.
- [x] Failing test: a damaged connector document keeps the session and throws
      nothing. Red before the fix (`Actual: ['demo']`), green after.
- [x] Keep card 383's coverage green by making the "off everywhere" cases turn
      the device scope off too.

### G2 - Implementation

- [x] Count the no-workspace scope among the connector's users in
      `McpSessionUsage`, keeping the fail-closed read of every other scope.

### G3 - Verification

- [x] Affected suites only, with durations: owner file 3248 ms (red run 2245 ms),
      `mcp_runtime_manager_test` + `mcp_configuration_test` 1806 ms;
      `fvm dart analyze` clean; `agent/test/guards` 14183 ms.

### G4 - Delivery

- [x] Owning docs updated where the described behaviour changed.
- [x] Archived to `docs/plans/tasks/done/` and indexed in `docs/llms.txt`.
- [x] Committed locally; no push, PR, tracker update, or runtime.

## Acceptance Criteria

- [x] Given a connector enabled at device level and a call in flight in a
      conversation without a workspace, when the last workspace using it turns
      it off, then the session stays and the call completes.
- [x] Given a connector off at device level and off in every workspace, when the
      last user turns it off, then the session is forgotten.
- [x] Given a damaged connector document, when a connector is turned off, then
      no session is forgotten and no error escapes.
- [x] Automated coverage proves all three in the owning test file.

## Definition of Done

- [x] Analyzer clean, affected tests green with durations, guards green.
- [x] Landing checks pass from the root.
- [x] Owning documentation updated in the same change.
- [x] Task plan moved to `docs/plans/tasks/done/` and `docs/llms.txt` updated.
- [x] Committed locally; no push, PR, tracker update, or runtime started.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | 411a17e1-393e-4c59-b1fa-88575db044ed/subq-savant-1.4 (terminal) | 10.9 | 0.0 | - | route terminal-only |
| reviewer r1 [review-821-connector-device-users] | 411a17e1-393e-4c59-b1fa-88575db044ed/deepseek-v4.1-flash (terminal) | 3.1 | 0.0 | - | route terminal-only |

Estimate vs actual: time 45m vs 14.5m wall; lines 90 vs 276; weight 3 vs -; review rounds 1
