---
title: "546i — Workspace Tool Control"
description: "Agent-level tool baseline narrowed per workspace, ten agent-owned groups, scoped protocol writes, and the device/workspace capability surfaces."
---

# 546i — Workspace Tool Control

Plan: `docs/plans/done/546-capabilities-connectors.md`.
Owning contract: `docs/technical/tool_groups.md`.

## Goal

Make tool control two-scoped. A device keeps one baseline; each workspace can
only narrow it. The Tools and Skills surfaces edit whichever document the
inspected page owns, and no scope can widen another.

## Decisions

- **One document shape, two locations.** The versioned `tool_groups` block stays
  in the settings documents the Agent Home already owns: the baseline in
  `<SANAD_HOME>/settings.json`, the narrowing in
  `<SANAD_HOME>/workspaces/<id>/settings.json`. No third file and nothing in the
  project folder.
- **Narrowing, not override.** Effective state is global AND local, so there is
  no tri-state value and no override badge. A workspace turning something on
  while the baseline is off is refused as `locked_by_global`.
- **Version 3 is additive and readable.** Version 1 group sets and version 2
  documents stay valid; writes always produce version 3; an unreadable, newer,
  or malformed document fails closed and refuses writes instead of dropping a
  newer decision. Version 3 adds `disabled_connector_tools`, a bounded map of
  exact connector name to sorted exact tool names (omitted when empty). An
  older build reading version 3 fails closed instead of widening access.
- **The Agent owns classification.** Ten groups are declared in
  `tool_groups.dart` and membership is derived from the live `LocalToolSpec`
  (name first, category second, `other` as the catch-all). The Client carries
  labels, never membership.
- **One write command.** `tools.set_group` gained `scope`, `tool_id`,
  `skill_id`, and `connector_id` instead of a family of new commands.
- **Connector narrowing never mutates connector configuration.** The documents
  hold connector-level `disabled_connectors` and per-connector-tool
  `disabled_connector_tools` narrowing; `enabled`, `disabledTools`,
  `toolSelection`, credentials, and OAuth stay with the connector and are an
  independent gate. A tool the connector configuration excludes stays off and
  locked on this surface; the surface never writes connector configuration.
- **Every connector tool is controllable like an agent member.** Global scope
  writes the baseline per-tool narrowing and workspace scope writes only local
  narrowing; global off stays off everywhere and a workspace cannot re-enable
  it. Turning a connector master off preserves its remembered per-tool states.
  The Tools connector group detail lists all tools the connector exposes with
  one writable switch each (device and workspace), keeps the master switch and
  the `Open Connectors` handoff, and reports disabled/unreachable reads with a
  bounded error, preserving previously known tools and disabling writes.
- **Settings reads open no MCP connection.** `tools.groups` stays a settings
  read and never connects to a server; connector tool discovery uses the
  existing lazy inspection/cache path with the resolved scope and workspace.
- **Connector tool writes extend `tools.set_group`.** A connector tool write is
  addressed by `connector_id` + `tool_id` together (the only allowed two-field
  target; all other combinations remain rejected) beside `group_id` and
  `enabled`, with the same `scope`/`workspace_id` rules and typed refusals
  (`locked_by_global`, `workspace_required`, `forbidden`, `unsupported_document`,
  `invalid_request`). Projection and result report the member's
  `enabled/global_enabled/workspace_enabled/locked/editable` state.
- **Group switches do not rewrite member state.** Turning a group off leaves
  each member's remembered key alone, so turning it back on restores exactly
  the members that were on.
- **Disabled connector tools refuse with named `permission_denied`, never
  `not_found` (owner decision 2026-12-22, replacing the accepted deviation).**
  A connector tool disabled by the tool-control document — global baseline
  narrowing, workspace narrowing, the connector master switch, or a known
  connector config exclusion — is withheld from `tool_search` listings and
  results and refused by `tool_describe`, `tool_call`, and the direct-call
  rejection path with `ToolResultErrorCode.permissionDenied` and a named
  message. This holds whether the turn registered the tool before narrowing or
  withheld it before registration. Ordinary unknown tool names stay
  `not_found`; refusing never opens a connector connection and produces zero
  connector `tools/call` traffic; connector config, `disabledTools`,
  `toolSelection`, credentials, and OAuth are never mutated; no config or
  secret value appears in the refusal.

## Workstreams

- **Agent model and store:** `tool_group_policy.dart` (versioned parse/serialize,
  legacy read, fail-closed, unresolved ids), `tool_group_store.dart` (both
  scopes, serialized mutations, locked-by-global and all-together refusals,
  migration).
- **Agent enforcement:** `ToolsRegistry`, `LocalRuntimeCatalog`, discovery
  bridges, `SkillRegistry`/`SkillLoadService`/`LocalWorkspaceRuntimeService`,
  and `McpRuntimeManager.executeTool`.
- **Protocol:** `tools.groups` and `tools.set_group` projection and refusals in
  the gateway command handler.
- **Client:** scope-aware `ToolGroupsClient`, the Tools tab with global and
  workspace modes, per-group detail with members and computer-use access, the
  Skills tab with availability and scoped switches, the workspace page hosting
  the scoped Capabilities surface, and the Settings wiring.
- **Localization:** group titles and descriptions, scope notes, and skills
  availability strings in `en` and `ar`.

## Gates — connector per-tool control follow-up (owner-approved 2026-12-22)

- [x] **G1 Policy and store:** version 3 document with
  `disabled_connector_tools`; v1/v2 migration; fail-closed parsing and bounded
  entries; global baseline + workspace narrowing; connector-tool toggle,
  remembered state on master off, owner-config gate, serialized writes.
- [x] **G2 Enforcement:** catalog/registry/executor (`McpRuntimeManager.executeTool`)
  and deferred discovery (search/describe/call/routing) withhold disabled
  connector tools with named `permission_denied`; config/credentials/OAuth are
  never mutated; fail-closed holds.
- [x] **G3 Protocol:** `tools.groups` projection and `tools.set_group`
  connector-tool write/refusals; no MCP connection during settings reads;
  lazy discovery/cache path supports scope/workspace; canonical admission and
  result events updated; no workspace paths/secrets leaked.
- [x] **G4 Client:** connector group detail in Tools shows each connector tool
  with a writable switch in global and workspace scope, locked/disabled when
  global or connector config is off, bounded error state, master switch and
  `Open Connectors` retained; en/ar localization via ARB with no hardcoded
  strings.
- [x] **G5 Docs and contracts:** `docs/technical/tool_groups.md`,
  `docs/agent_engine/capability_runtime.md`, relevant `AGENTS.md` files, and
  this task file updated; version 3 shape and connector tool semantics stated.
- [x] **G6 Focused verification:** agent and client analyzers + focused tests
  below pass; no full suite, no allowlist/ratchet raises; commit and push the
  task branch fast-forward.
- [x] **G7 Refusal typing (owner decision 2026-12-22):** disabled connector
  tools stay withheld from catalog/search and are refused with named
  `permission_denied` in deferred describe/call and direct rejection — never
  `not_found` — whether registered before narrowing or withheld before
  registration; global-off, workspace narrowing, connector master, and known
  config exclusion all refuse; unknown names stay `not_found`; zero connector
  calls on refusal; focused tests cover all of these.

### Acceptance criteria
- Opening any connector group in Tools (device and workspace) lists its tools
  and lets the user turn each off/on subject to global/owner locks, matching
  agent group behavior; writing changes only the `tool_groups` document.
- No mutation of connector config/`disabledTools`/`toolSelection`/OAuth/credentials.
- Old v1/v2 docs readable; unknown/newer/malformed docs fail closed; settings
  reads never open MCP connections.

## Verification

- `agent/test/capabilities/tool_group_policy_test.dart`
- `agent/test/capabilities/tool_group_store_test.dart`
- `agent/test/capabilities/tool_group_enforcement_test.dart`
- `agent/test/capabilities/tool_group_deferred_path_test.dart`
- `agent/test/capabilities/connector_tool_prune_test.dart`
- `agent/test/capabilities/discovery/tool_search_bridges_test.dart`
- `agent/test/capabilities/mcp_runtime_manager_test.dart`
- `agent/test/interfaces/tool_groups_command_handler_test.dart`
- `agent/test/interfaces/platforms/sanad_gateway/tool_groups_local_daemon_dispatch_test.dart`
- `client/test/widget/settings/capabilities_page_test.dart`
- `client/test/widget/settings/settings_capabilities_round_trip_test.dart`
- `client/test/guards/computer_use_single_control_guard_test.dart`
- `client/test/guards/no_hardcoded_ui_strings_guard_test.dart`
- `fvm dart analyze` in `agent/`, `fvm flutter analyze` in `client/`.

## Known residual

The Client file-size ratchet reports two pre-existing overages on the branch
(`conversation_input_cubit.dart`, `session_messages_cubit.dart`). They are
unrelated to this task and were not touched.
