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
- **Version 2 is additive and readable.** Version 1 group sets stay valid;
  writes always produce version 2; an unreadable or newer document fails closed
  and refuses writes instead of dropping a newer decision.
- **The Agent owns classification.** Ten groups are declared in
  `tool_groups.dart` and membership is derived from the live `LocalToolSpec`
  (name first, category second, `other` as the catch-all). The Client carries
  labels, never membership.
- **One write command.** `tools.set_group` gained `scope`, `tool_id`,
  `skill_id`, and `connector_id` instead of a family of new commands.
- **Connector narrowing never mutates connector configuration.** The documents
  hold only `disabled_connectors`; `enabled`, `disabledTools`, `toolSelection`,
  credentials, and OAuth stay with the connector.
- **Group switches do not rewrite member state.** Turning a group off leaves
  each member's remembered key alone, so turning it back on restores exactly
  the members that were on.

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

## Verification

- `agent/test/capabilities/tool_group_policy_test.dart`
- `agent/test/capabilities/tool_group_store_test.dart`
- `agent/test/capabilities/tool_group_enforcement_test.dart`
- `agent/test/interfaces/tool_groups_command_handler_test.dart`
- `agent/test/interfaces/platforms/sanad_gateway/tool_groups_local_daemon_dispatch_test.dart`
- `client/test/widget/settings/capabilities_page_test.dart`
- `client/test/widget/settings/settings_capabilities_round_trip_test.dart`
- `client/test/guards/computer_use_single_control_guard_test.dart`
- `fvm dart analyze` in `agent/`, `fvm flutter analyze` in `client/`.

## Known residual

The Client file-size ratchet reports two pre-existing overages on the branch
(`conversation_input_cubit.dart`, `session_messages_cubit.dart`). They are
unrelated to this task and were not touched.
