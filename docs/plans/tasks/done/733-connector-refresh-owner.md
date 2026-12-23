---
base_branch: main
merge_into: main
size: S
weight: 3
estimate_lines: 150
estimate_time: "1h"
estimate_rationale: "S by one refresh owner in the MCP runtime manager and its two callers; weight 3 by rotating-token race tests, the exact-address binding that must stay, and one doc update."
---

# 733 — One owner of the OAuth refresh per connector (card 335)

## Goal

The first connector test after an access token expires succeeds instead of
failing with `authorization_required`, because one owner per connector performs
the refresh once and every later caller waits for it and reads the stored
rotated result.

## Locked decisions and scope

1. Cause is proven by a red test against a fake sign-in server that rotates the
   refresh token on every use and refuses a used one.
2. One owner of the refresh per connector is `McpOAuthRefreshOwner` in
   `agent/lib/capabilities/mcp/mcp_oauth_refresh_owner.dart`, used by
   `McpRuntimeManager`; it also owns the renewed-expiry cache. The extraction
   keeps `mcp_runtime_manager.dart` inside the 1000-line size ratchet (it was
   1032 lines with the owner inline). No second refresh implementation and no
   new package; the existing single-flight idiom (`Map<String, Future>`
   coalesced and removed in `finally`) is reused, as in
   `ProviderModelCacheService`.
3. The running connection (`_getOrConnectClient` -> `connectToClient`) and the
   connector test (`inspect_mcp_draft` -> `verifyMcpConnection`) both resolve
   through that owner. A supplied draft header is renewed only while it still is
   the stored sign-in; an ephemeral bearer or explicit header is used as given.
4. The exact-address binding of task 703 stays: a sign-in approved for another
   address is never renewed. No token or secret enters a log.
5. Out of scope: changing the OAuth service, the connector catalog, or the
   client; no live runtime.

## Gates

### G0 — Task file
- [x] Confirm 733 is free on main and in every worktree, then write this file.

### G1 — Red test
- [x] Add the rotating fake sign-in server test(s) to
      `agent/test/capabilities/mcp_refresh_credential_test.dart` and record the
      failing output before the fix.

Evidence: before the fix the two new cases failed with
`Expected: ['stored-refresh'] Actual: ['stored-refresh', 'stored-refresh']`
(two renewals of one rotating token) and
`Expected: Set:['Bearer access-1'] Actual: Set:['Bearer access-0', 'Bearer access-1']`
(the test used its stale copy).

### G2 — Minimal repair
- [x] Add the single-flight refresh owner in
      `agent/lib/capabilities/mcp/mcp_runtime_manager.dart` and route both
      callers through it.
- [x] Update `agent/lib/capabilities/mcp/AGENTS.md`.

The owner was extracted to `mcp_oauth_refresh_owner.dart` after the size
ratchet flagged the runtime manager at 1032 lines; it is now 961 lines.

### G3 — Verification and landing checks
- [x] Focused MCP tests with durations and `fvm dart analyze`
      (`TMPDIR=/Volumes/Storage/development/.tmp-tests`).
- [x] `test/guards` of the changed package; `check_plan_numbers.rb` and
      `check_done_gates.rb main` with `LC_ALL=en_US.UTF-8`.
- [x] Local commits only; no push, no runtime, no attribution lines.

Evidence: `fvm dart analyze` clean; `mcp_refresh_credential_test.dart`
4 passed (7.76s), related MCP files 75 passed (7.63s), `test/guards`
43 passed (15.05s); both Ruby checks exited 0.
`connector_authorization_revocation_test.dart` still fails its first case
(`[]` tools instead of `['mcp__azure-devops__wit_query']`) with the original
runtime manager restored, so that failure is pre-existing and unrelated.

## Acceptance Criteria

- [x] Given an expired stored access token and a rotating sign-in server, when
      two connector callers need headers at once, then the server sees exactly
      one refresh and both callers present the rotated access token.
- [x] Given the Edit-form test carries the stored header copy while the running
      connection renews, when both run at once, then the test waits and uses the
      rotated token instead of the stale one.
- [x] A sign-in bound to another address still never refreshes, and stored
      rotation still keeps its references (`reuseRefs`) (existing exact-address
      case still passes).

## Definition of Done

- [x] Focused tests and analyzer pass with recorded durations.
- [x] `agent/lib/capabilities/mcp/AGENTS.md` states the single owner.
- [x] Task plan moved to `docs/plans/tasks/done/` at landing.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | 6982859f-48cb-4025-9821-1326b7d332bf/subq-savant-1.4-free (terminal) | 23.7 | 6.2 | provider limit or slowness, unclassified | cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; route terminal-only; provider limit or slowness 3.5m; unclassified 2.6m |
| reviewer r1 [review-335-refresh-owner] | 6982859f-48cb-4025-9821-1326b7d332bf/deepseek-v4.1-flash (terminal) | 4.8 | 0.0 | - | route terminal-only |

Estimate vs actual: time 60m vs 40.7m wall; lines 150 vs 432; weight 3 vs -; review rounds 1
