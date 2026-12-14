---
title: "Task 546h — Tool Payload Stability and Connector Prune"
issue: "https://github.com/EastStarAI/sanad-agent/issues/546"
status: completed
---

## Goal

Two defects remained in the deferred-tool design delivered by Task 546b, and both were cheap:

1. The model-facing tools array was byte-stable only by accident. `ToolsRegistry.payloadTools`
   was rebuilt every model step from map insertion order, so it stayed stable while registration
   order happened to stay stable. A shuffled registration order, a restart, or a tool that joined
   after the session began moved the array and invalidated the provider's cached prefix.
2. The registry only ever adds. A connector that was removed or disabled kept naming its tools in
   the embedded deferred listing, while `tool_call` refused those same tools. The listing and the
   callable set disagreed.

Both are fixed without provider `cache_control` markers, without preloading a connector tool, and
without dropping the embedded listing.

## Completion — 2026-12-14

Delivered on `fix/546-tools-stability` from `plan/546-capabilities-connectors` at `c2d5e43a`.
Implementation commit `345b60df`; this record is the following docs-only commit. No merge, no
`main` push, no pull request, per the task boundary.

### 1. Ordering guarantee

`ToolsRegistry.payloadTools` and `payloadSpecs` are the only model-facing projections, and the
total order lives inside them (`_comparePayloadOrder`, `agent/lib/capabilities/registry/
tools_registry.dart`): every non-bridge tool by name ascending, then the discovery bridges by name.
The comparison reads the registry's own keys, so no two payload entries can tie and the order is a
function of the tool set alone — never of registration timing, restart, or an assembly order that
puts a connector somewhere else.

- **Bridges last is now a payload law**, not a property of the catalog registering them last: the
  guarantee is in the projection and survives a caller that registers a bridge first.
  `agent/test/capabilities/tool_payload_order_test.dart` proves it for a bridges-first assembly.
- **No memoization.** The projection is rebuilt per model step; sorting a bounded list is cheaper
  than invalidating a cache on every registration, group-policy change, and connector mutation, and
  the projection stays a pure function of current state.
- **No caller sorts.** Every consumer (`AgentRunner`, the compaction orchestrator, the stream
  coordinator, the Gemini voice provider) maps the getter unchanged; the engine contract now states
  that the sequence transmits as returned.

Measured with the same fixture on the base commit and on this branch (a workspace turn: 14 tools,
7,410 payload characters):

| Scenario | Base commit | This branch |
|---|---|---|
| Same tool set, registration order reversed | arrays differ from byte 10 | byte-identical (`first_diff == length`) |
| A payload tool registered after the turn began | appended at position 14 of 15, first diff at byte 7,409 | sorted position 0 of 15, bridges still close the array |
| A connector added after the session began | payload differs at byte 6,080 | differs at byte 7,084 |

The last row is expected and unchanged in kind: no connector tool enters the payload, so the only
byte that moves is the deferred listing inside `tool_search`'s description, which must name the
newly deferred tools. The ordering contract governs the array order, not the listing content.

### 2. Connector prune design

The registry keeps every registration — the no-removal invariant for live tools is untouched. The
authoritative per-turn set is derived from the runtime manager, which already owns connector
liveness: `LocalRuntimeCatalog.buildTools` records `McpRuntimeManager.listToolSpecs`'s answer for
that turn through `ToolsRegistry.applyConnectorOffering` — the same answer it registers connector
tools from, so "what the turn registers" and "what the listing may name" cannot drift. The
registry's `deferredSpecs`, `getSpec`, `getTool`, and `resolveExecution` then stop serving a
`mcp_server` tool outside that set.

Why this shape rather than unregistering, a second catalog, or a separate liveness query:

- Unregistering would break the invariant and drop handlers that a reconnect still needs; a second
  catalog or set would be a second truth the bridges could disagree with.
- Deriving from `listToolSpecs` rather than from `listServers` + `enabled` keeps one source: it is
  exactly what the turn contributes (enabled *and* tool-selected), so a `disabledTools` entry is
  withdrawn too, and a connector that cannot be listed this turn — where its tools are not
  registered either — is not claimed as available.
- The gate is keyed on the connector source type, so a `plugin` tool is never withdrawn: no runtime
  manager owns it.
- A withdrawn name fails closed with the errors the paths already use: the listing and search index
  omit it, `tool_describe` and `tool_call` answer `notFound` (`Tool 'x' is not registered in this
  turn.`), and a call emitted by its own name resolves to nothing instead of being wrapped for the
  bridge.
- Group policy and connector liveness stay independent gates on the same projection; neither writes
  the other's document or touches registration.

A registry that was never given an offering (unit registries, a resumed copy that predates one)
serves every registration, which is the previous behavior; `copy()` carries the offering forward.

### 3. Snapshot diff

`agent/test/capabilities/tool_schema_snapshot_test.dart` now pins the array the provider actually
receives (`payloadTools`) instead of the catalog's assembly order, which is the contract that just
moved. No name, description, or JSON schema changed; only the recorded order did:

- Workspace turn: `web_search, web_fetch, skill_load, system_ask_user, shell_execute, file_read,
  file_write, file_edit, search_glob, search_grep, view_image, tool_search, tool_describe,
  tool_call` → `file_edit, file_read, file_write, search_glob, search_grep, shell_execute,
  skill_load, system_ask_user, view_image, web_fetch, web_search, tool_call, tool_describe,
  tool_search`.
- Owner turn: the same reordering, with `client_screenshot` first and the owner secret tools
  ordered `system_ask_user, system_delete_secret, system_list_secrets, system_request_secret`.
- Attachment-only turn: `skill_load, system_ask_user, view_image, web_fetch, web_search` then the
  bridges.

### 4. Verification

- `cd agent && fvm dart analyze` — clean, no issues.
- `fvm dart test test/capabilities` — 557 passed, 3 skipped (the pre-existing skips; 556 at
  delivery, plus one ordering test from the review repair below).
- New: `agent/test/capabilities/tool_payload_order_test.dart` (7 tests: shuffled registration is
  byte-identical, a deferred connector registers before or after the bridges with byte-identical
  output, a late tool lands in sorted position, bridges stay last when registered first, specs
  repeat the tool order, a deferred connector never enters the array, non-bridge names sorted
  with reserved names following) and `agent/test/capabilities/connector_tool_prune_test.dart` (7
  tests: withdrawn connector leaves the listing, search, describe, and call while staying
  registered; a live connector keeps its tools; a plugin is never withdrawn; an unscoped registry
  serves every registration; a copy keeps the offering; the catalog-level turn test for a connector
  removed between turns and for one still offered).
- Existing registry, bridge, catalog, group-policy, and payload-size suites stay green. The
  payload measurements did not move — `before 36 tools/15,125 chars → after 15 tools/10,422 chars`
  at 24 connectors and `before 60 tools/18,733 chars → after 15 tools/10,818 chars` at 48 — so the
  numbers recorded by Task 546b are unchanged and were not refreshed.
- `fvm dart test` (full package): only the pre-existing, environment-dependent failures remained —
  `test/evolution/sqlite_transaction_test.dart` (SQLITE_FULL simulation) and
  `test/evolution/session_lineage_schema_test.dart`, both reproduced identically on a clean
  worktree of `c2d5e43a`; likewise `test/interfaces/local_workspace_runtime_service_test.dart:
  browseWorkspaceTree returns system roots when path is empty`. A transient
  `connector_client_secret_test.dart` failure seen during one parallel interface run did not
  reproduce alone or on the base commit and is attributed to loopback OAuth callback port
  contention, not to this change.

### 5. What the study measured that this session could not reproduce

- **The exact byte offsets (2,337 and 8,407).** The study's fixture is not in this repository. The
  failure modes reproduce (first rows of the ordering table), but the offsets are a function of the
  study's tool set and its particular permutations, so no offset here can confirm or refute those
  two numbers.
- **Provider-reported cached-token preservation across a search and a routed call.** Reproducing it
  needs a real provider session reporting `cached_tokens` for this agent's request shape; no
  instrumented provider run was available in this environment. What is verifiable here is the
  precondition the study relies on — the transmitted array is now byte-identical for the same tool
  set under any assembly order — and the payload-size tests confirm no tool joined or left the
  array.

### 6. Review repair — 2026-12-14

The independent review found one gap in the ordering guarantee: `ToolSearchTool` cached its spec at
registration, so a turn whose bridges registered before its connectors froze an empty deferred
listing into `tool_search` and was not byte-identical to the same tool set registered connectors
first. The repair removes that snapshot: `ToolSearchTool.toolSpec` projects the listing from the
current deferred set, and `ToolsRegistry.payloadSpecs` / `getSpec` resolve the spec from the live
tool rather than a registration snapshot. A deferred connector still never enters the payload as a
schema; only the listing in `tool_search` names it. The added ordering test pins byte-identical
output for both assembly orders, the snapshot and payload suites stay unchanged, and the owning
docs now state the listing is projected on read. No payload-size measurement moved.

### 7. Open item

`graphify update .` was not run: the `graphify` CLI is not installed in this environment and this
worktree has no `graphify-out/` graph. Same open item Task 546b recorded.
