---
title: "Workspace Tool Control"
description: "The agent-level tool baseline and per-workspace narrowing, the versioned tool_groups document, catalog and executor enforcement, the tools.groups and tools.set_group protocol, and the two capability surfaces."
---

# Workspace Tool Control

Tool control is the product surface that lets a user switch a whole family of
tools off without editing configuration. This page owns the storage, the
classification, the enforcement, the protocol, and the surface ownership of that
feature.

Task 546f introduced the first workspace-scoped version; the workspace tool
control task extended it to an agent-level baseline narrowed per workspace.
`docs/plans/done/546-capabilities-connectors.md` owns the plan context and
`docs/plans/tasks/546i-workspace-tool-control.md` the task record.

## Two documents, one effective answer

The same versioned `tool_groups` block is stored twice:

- **Global baseline** in the Agent Home's agent-level settings,
  `<SANAD_HOME>/settings.json`.
- **Workspace narrowing** in one workspace's settings document,
  `<SANAD_HOME>/workspaces/<workspace-id>/settings.json`.

The effective state is the baseline narrowed by the workspace:

```
enabled = globally enabled AND not locally disabled
```

A workspace can only take capability away. It can never turn on something the
baseline switched off, which is why there is no tri-state override and no
override badge. Nothing is written inside the user's project folder, and there
is no third document.

Reads and writes go through the existing settings owner (`SanadSettingsStore`,
with `WorkspaceSettingsHome` for workspace paths), which owns path containment,
atomic replacement, owner-only permissions, and the one-time migration from the
previous project-folder location.

## Document versioning

The block is versioned so a downgrade never widens access:

- A document with no block disables nothing.
- A block without a `version`, with a version this build does not implement, or
  with a shape it cannot parse is **not guessed at**. Every control it describes
  is treated as switched off, and a write over it is refused instead of
  replacing the newer decision with an empty set. A versioned block without its
  `disabled` list is truncated, not empty, and fails closed the same way.
- Version 1 documents remain readable. Version 1 stored only a group set;
  reading it keeps every existing decision valid, and the next write produces
  version 2.
- A group, tool, skill, or connector id this build cannot name is kept verbatim
  and reported as unresolved, so a newer build's decision survives an older
  one's write.

Version 2 stores four sets under the same block:

```json
{
  "tool_groups": {
    "version": 2,
    "disabled": ["shell"],
    "disabled_tools": ["view_image"],
    "disabled_skills": ["release-notes"],
    "disabled_connectors": ["github"]
  }
}
```

Mutations are serialized in the store: each toggle is a read-modify-write of one
document, so two toggles that arrive together cannot lose one another. A group
switch never edits the member sets: switching a group off leaves each member's
remembered state alone, so switching it back on restores exactly the members
that were on.

## Group taxonomy

Every agent-owned group is declared by the Agent, in
`agent/lib/capabilities/registry/tool_groups.dart`. Membership is derived from
the live `LocalToolSpec`, never from a Client-side list: a recognized tool name
wins, then the declared category, and anything left over joins `other` so no
tool is ever invisible to the surface.

| Group | Kind | Covers |
|---|---|---|
| `files` | per tool | workspace read/write/search tools and `view_image` |
| `shell` | per tool | `shell_execute` |
| `web_search` | per tool | `web_search`, `web_fetch` |
| `computer_use` | per tool | screenshot, mouse, and keyboard tools |
| `planning_memory` | per tool | memory and scheduled tasks |
| `skills` | per tool | `skill_load` plus each installed skill |
| `interaction_secrets` | per tool | ask-user and secret-vault tools |
| `host_platform` | per tool | host discovery and client-provided platform tools |
| `discovery` | all together | `tool_search`, `tool_describe`, `tool_call` |
| `other` | per tool | tools no named group placed |

Every group, including the `other` catch-all, starts enabled: the document stores only what was switched off, so an empty policy is the default-on posture and a group appears disabled only because a scope recorded it. A group with no members is omitted from the projection and from the Tools list instead of rendering a zero-tool row, so `other` appears only when an unclassified live agent tool gives it a member; its default-on policy is unchanged whenever it is shown. An all-together group still reports its member count, and its Tools row states both the count and the one-switch note.

Connectors are not agent-owned groups. A connector's row is the MCP server
namespace, and its own `enabled` flag and `disabledTools` list stay with the
connector configuration. The tool-control documents only add a narrowing on top
(`disabled_connectors`), never a second copy of the connector's own settings.

## Enforcement

Two independent places consume the same policy, because a tool that was offered
in an earlier turn is still reachable through the registry:

1. **Catalog.** `LocalRuntimeCatalog.buildTools` reads the effective policy once
   per turn, applies it to the registry, and returns only the allowed tools.
   Host discovery is decided from the filtered set, so a switched-off shell never
   grants a host-`PATH` tool. Connector specs are filtered from the connector
   offering the turn assembled, so a connector narrowed off in either scope is
   withheld from the payload and from the deferred set.
2. **Registry and executor.** `ToolsRegistry` filters `allTools`, `allSpecs`,
   `getTool`, `getSpec`, and the searchable catalog, which is what the
   model-facing payload is built from. `ToolExecutionCoordinator` rejects a call
   to a blocked name with a typed `permission_denied` result naming the group, so
   an invocation that arrives anyway fails closed instead of running.

Skills and connectors are enforced at their own owners too:
`SkillRegistry`, `SkillLoadService`, and the workspace runtime service report
and load only available skills; `McpRuntimeManager.executeTool` refuses a
connector or connector tool narrowed off in either scope. A connector's
configuration, credentials, and OAuth are never touched by this policy.

## Deferred tools

Deferral and tool policy compose in one direction. A tool switched off is
withheld from the payload *and* absent from the deferred set, so the deferred
path narrows what the model sees but never restores what was disabled:

- `tool_search` does not list or return it, and `tool_describe` and `tool_call` refuse
  it with the same named `permission_denied` reason the executor reports;
- `ToolsRegistry.resolveExecution` returns no resolution for a blocked name, so a call
  by the tool's own name is refused by policy instead of being wrapped for the bridge.

A plugin tool is the case where both rules meet: plugins are deferred by
source, and a plugin that declares a core category is subject to that
category's group. A connector's own `enabled` flag and `disabledTools` list are a
second, independent gate on the same deferred set.

## Protocol

| Command | Result event | Meaning |
|---|---|---|
| `tools.groups` | `tools_groups_result` | The group inventory with its effective, global, and workspace state in one scope |
| `tools.set_group` | `tools_set_group_result` | One control switched on or off, answered with the authoritative projection |

Both accept `scope` (`global` or `workspace`, defaulting to workspace), a
`workspace_id` (or `workspace_path`), and the write accepts exactly one of
`tool_id`, `skill_id`, or `connector_id` beside `group_id` and `enabled`.

The projection reports, per group: `kind`, `copy_key`, `title`, `description`,
`tool_count`, `enabled`, `global_enabled`, `workspace_enabled`, `locked`, and its
members. A group whose `tool_count` is zero is omitted from `groups`; clients
apply the same rule so an empty row never reaches the surface. A member reports the same state fields, plus `editable`, which is false
for an all-together group whose members mirror the group switch. Connector and
skill entries follow the same shape.

The projection is a settings read, so it never opens an MCP connection. Agent
group membership comes from the declared built-in inventory plus installed
skills; connector tools are reported by their connector entry, never copied into
an agent group. Platform tools are turn-scoped (the connected client sends them
with a turn), so the durable inventory neither invents them nor folds them into
`other`, which stays the catch-all for an agent specification this build cannot
place. `host_capability_discovery` is projected only where the catalog can offer
it: a resolved workspace, owner authority, a workspace policy that leaves
host discovery present, and no direct shell already reaching the host `PATH`.

The write requires `CommandAuthority.owner`. In workspace scope it also
requires a resolvable workspace. It is refused with:

- `unsupported_group` for a group id this Agent does not classify;
- `group_not_splittable` when a member write targets an all-together group;
- `locked_by_global` when a workspace tries to turn something on that the
  baseline switched off;
- `unsupported_document` when either stored document cannot be read;
- `workspace_required` when no workspace is named;
- `forbidden` when the turn is not the device owner.

The hosting gateway command handler never returns a stored path or any other
workspace internals. A command reaches that handler only if the one canonical
admission table (`CanonicalCommandTranslator`, the same table the bridge
dispatches from) accepts it; a command missing from that table is dropped by the
transport with no envelope at all, which is not a handler refusal.

## Surface ownership

- **Device Capabilities** (`Settings → <device> → Capabilities`) writes the
  global baseline. Its Tools tab reads `scope: global`.
- **Workspace Capabilities** (`Settings → <device> → <workspace> →
  Capabilities`) writes that workspace's narrowing. Its Tools tab reads
  `scope: workspace`, opens on Tools, and reports a baseline-disabled group as
  locked instead of offering an override.
- `client/lib/features/settings/presentation/widgets/settings_pages/capabilities_tools_tab.dart`
  owns the Tools projection and the write queue;
  `capability_tool_group_detail.dart` owns the one writable switch per group and
  its computer-use access block; `capability_tool_group_models.dart` owns the
  row model and localized labels.
- Connector rows mirror the state their connector owns (read-only for the
  connector's own enablement, with a handoff to the Connectors tab). What this
  surface adds is the workspace narrowing.
- The **switch for a group lives in that group's detail**, not in the list row,
  so a wide layout that renders both never mounts two writable controls for one
  setting.
- Toggles are optimistic and revert to the previous value when the Agent rejects
  the write; writes are serialized in the Client as well, and bulk enable/disable
  reuses the single-toggle path one group at a time rather than a separate batch
  writer.

### Computer use

Computer use is one setting with one writable control. Its group detail carries
the switch, the OS permission state, and the single grant action, which requests
the accessibility and screen-recording permissions and then turns the device
capability on. Device overview keeps a status line with a link to the Tools tab
and offers no switch of its own.

The two axes stay distinct on purpose: the group switch records intent, and the
device capability plus OS permission decide whether the tools can actually be
offered. A group that is on while access is missing states exactly that and
offers the grant action.

`client/test/guards/computer_use_single_control_guard_test.dart` fails if a
second writer of `computer_use_enabled` or a second computer-use switch appears
in the Client.

## Verification

- `agent/test/capabilities/tool_group_policy_test.dart` — classification, document
  versioning, and the "never widen" read/write rules.
- `agent/test/capabilities/tool_group_store_test.dart` — persistence under the Agent
  Home, survival across a restart, per-workspace isolation, migration from version 1,
  locked-by-global refusals, and serialized writes.
- `agent/test/capabilities/tool_group_enforcement_test.dart` — a switched-off group
  reaches neither the catalog nor the executor, a rejected call carries
  `permission_denied`, connector enforcement honours a fail-closed document, and
  connector/skill narrowing never mutates configuration.
- `agent/test/capabilities/tool_group_deferred_path_test.dart` — group policy and the
  deferred discovery path compose: a switched-off group removes a deferred tool from
  search, describe, call, and routing with the named `permission_denied` reason, and
  switching it back on restores the path in the same registry.
- `agent/test/capabilities/mcp_runtime_manager_test.dart` — a disabled connector tool
  stays disabled after the server reconnects.
- `agent/test/interfaces/tool_groups_command_handler_test.dart` — the protocol
  projection, its host-discovery and connector boundaries, scope handling, and
  its refusals.
- `agent/test/interfaces/platforms/sanad_gateway/tool_groups_local_daemon_dispatch_test.dart` —
  both commands sent over the local daemon's own WebSocket answer with their result
  envelopes, end to end.
- `client/test/widget/settings/capabilities_page_test.dart` — global and workspace
  reads, the locked state, skills availability, optimistic revert, the bulk path,
  computer-use permission state, and the grant action.
- `client/test/widget/settings/settings_capabilities_round_trip_test.dart` — tab
  state and the Settings route round trip.
- `client/test/guards/computer_use_single_control_guard_test.dart` — single-control
  ownership.
