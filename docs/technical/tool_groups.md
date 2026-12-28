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
  the current version. Version 2 documents are read the same way: its four sets
  stay authoritative and the next write produces version 3.
- A group, tool, skill, or connector id this build cannot name is kept verbatim
  and reported as unresolved, so a newer build's decision survives an older
  one's write.

Version 3 stores four sets plus the `disabled_connector_tools` map under the
same block. Adding a group does not change this version: an id absent from the
stored document is enabled by default, and the `disabled` set already keeps
ids this build cannot name, so `background_tasks` needed no schema bump:

```json
{
  "tool_groups": {
    "version": 3,
    "disabled": ["shell"],
    "disabled_tools": ["view_image"],
    "disabled_skills": ["release-notes"],
    "disabled_connectors": ["github"],
    "disabled_connector_tools": {"github": ["create_issue"]}
  }
}
```

`disabled_connector_tools` maps a connector id to the tool names narrowed off
inside it, and is omitted when empty. A connector tool name is the spec's
source `original_name` when the server reports one; otherwise the
`mcp__<server>__` namespace prefix is stripped from the spec name to leave the
raw tool segment, or the whole spec name when that prefix does not match.
Reading is fail-closed like the other fields: a non-map, a non-list value, a
non-string or empty name, or more than the bounded number of stored entries
unreads the whole document instead of guessing. Connector names are compared
trimmed and lower-cased, exactly as the effective server merge keys them, so a
decision stored for `GitHub` applies to a server named `github`; stored names
stay verbatim, and a write for a connector already decided under another
spelling replaces that key instead of adding a second one. A connector key
repeated with different whitespace is merged, and narrowing is additive
(`narrowedBy` unions the sets).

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
| `background_tasks` | all together | `background_task`, the background arguments on capable tools, and moves |
| `skills` | per tool | `skill_load` plus each installed skill |
| `interaction_secrets` | per tool | ask-user and secret-vault tools |
| `host_platform` | per tool | host discovery and client-provided platform tools |
| `discovery` | all together | `tool_search`, `tool_describe`, `tool_call` |
| `other` | per tool | tools no named group placed |

Every group, including the `other` catch-all, starts enabled: the document stores only what was switched off, so an empty policy is the default-on posture and a group appears disabled only because a scope recorded it. A group with no members is omitted from the projection and from the Tools list instead of rendering a zero-tool row, so `other` appears only when an unclassified live agent tool gives it a member; its default-on policy is unchanged whenever it is shown. An all-together group still reports its member count, and its Tools row states both the count and the one-switch note.

Connectors are not agent-owned groups. A connector's row is the MCP server
namespace, and its own `enabled` flag and `disabledTools` list stay with the
connector configuration. The tool-control documents only add a narrowing on top
(`disabled_connectors` for the whole connector, `disabled_connector_tools` for
one of its tools), never a second copy of the connector's own settings.

A connector tool entry is enabled only where all of these agree: the global
master for that tool, the connector configuration's own selection of it, the
workspace master, and no narrowing in either scope. Its `locked` flag is true
when the connector configuration excludes it, or when a workspace sees it
disabled by the global baseline; `editable` is false only for a tool the
connector configuration does not offer.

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

`background_tasks` is one all-together switch. `LocalRuntimeCatalog.buildTools`
combines `turnAllowsBackgroundTools(request.metadata)` with the effective policy,
so switching the group off withdraws `background_task` and removes the shared
`background` and `background_after_ms` arguments from every background-capable
tool while keeping `timeout_ms`. `ToolExecutionCoordinator` passes the same
decision as `allowMove`, so neither an argument, the 60-second timer, nor a
manual move request can move a call. Already-running background tasks keep
running, deliver their results, and stay cancellable from the Background tasks
panel. The Agent keeps `background_tools_v1` advertised: it is a device
capability and also gates the panel's task list and Stop controls. Instead, each
background-capable call's `tool_use` start event carries the additive
`background_move: false` flag whenever the effective policy (global baseline,
workspace narrowing, or a foreground-only turn) disallows moving; absent means
allowed for older Agents. The Client hides only the Send-to-background control
when that flag is false, so Stop, the background mark, the panel, its menu entry,
and the inline link stay available. A still-running call reopened from history
gets the same flag from the active checkpoint projection.

Skills and connectors are enforced at their own owners too:
`SkillRegistry`, `SkillLoadService`, and the workspace runtime service report
and load only available skills; `McpRuntimeManager.executeTool` refuses a
connector or connector tool narrowed off in either scope, naming both the tool
and its connector in the `permission_denied` reason. A connector's
configuration, credentials, and OAuth are never touched by this policy.

## Deferred tools

Deferral and tool policy compose in one direction. A tool switched off is
withheld from the payload *and* absent from the deferred set, so the deferred
path narrows what the model sees but never restores what was disabled:

- `tool_search` does not list or return it, and `tool_describe` and `tool_call` refuse
  it with the same named `permission_denied` reason the executor reports;
- `ToolsRegistry.resolveExecution` returns no resolution for a blocked name, so a call
  by the tool's own name is refused by policy instead of being wrapped for the bridge.

A connector tool narrowed off by the tool-control document (global baseline or
workspace narrowing, including the connector master switch) is refused the same
way even when the turn withheld it before registration: the registry classifies
its namespaced `mcp__<connector>__<tool>` name against the policy, so
`tool_describe`, `tool_call`, and the direct-call rejection return
`ToolResultErrorCode.permissionDenied` with the tool and connector named, never
`not_found`. A registered connector tool the turn's connector offering no longer
offers (removed, disabled, or excluded by configuration) is also refused as a
named `permission_denied` instead of `not_found`. Ordinary unknown names stay
`not_found`; refusing opens no connector connection and produces zero connector
`tools/call` traffic.

A plugin tool is the case where both rules meet: plugins are deferred by
source, and a plugin that declares a core category is subject to that
category's group. A connector's own `enabled` flag and `disabledTools` list are a
second, independent gate on the same deferred set.

## Protocol

| Command | Result event | Meaning |
|---|---|---|
| `tools.groups` | `tools_groups_result` | The group inventory with its effective, global, and workspace state in one scope |
| `tools.set_group` | `tools_set_group_result` | One control switched on or off, answered with the authoritative projection |

Both accept `scope` (`global` or `workspace`, defaulting to workspace) and a
`workspace_id` (or `workspace_path`). The write accepts exactly one target:
`tool_id`, `skill_id`, `connector_id`, or the pair `connector_id` and `tool_id`
together (the only two-field target), beside `group_id` and `enabled`. A
connector-tool write must name `group_id` as `connector:<connector_id>`, and the
connector must be configured and offer that tool; otherwise it is refused with
`invalid_request`. The entry it controls is validated against the same
global-baseline lock as an agent group.

The projection reports, per group: `kind`, `copy_key`, `title`, `description`,
`tool_count`, `enabled`, `global_enabled`, `workspace_enabled`, `locked`, and its
members. A group whose `tool_count` is zero is omitted from `groups`; clients
apply the same rule so an empty row never reaches the surface. A member reports the same state fields, plus `editable`, which is false
for an all-together group whose members mirror the group switch. Connector and
skill entries follow the same shape; a connector entry also reports `tools`
(one member entry per tool, carrying `config_enabled` beside the usual state
fields: a tool the connector configuration excludes is locked, and one it does
not offer is not editable) and `tools_known`, which is true only when that list
is the complete discovered inventory.

The read stays side-effect free: connector tools come from the tool-specs
cache only, so a connector never inspected in this workspace reports
`tools_known: false` with what the Agent already knows. The Client opens the
existing lazy `inspect_mcp_server` path when a connector detail is opened with
unknown tools, then re-reads `tools.groups`.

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
  surface adds is the workspace narrowing. A connector detail lists each of its
  tools with one switch, honoring the member's `editable`/`locked` state, and
  says so when the list is not yet fully known.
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
  switching it back on restores the path in the same registry. Connector tools
  narrowed off globally or per workspace — including a turn that withheld them before
  registration and a switched-off connector master — refuse `tool_describe`,
  `tool_call`, and the direct-call rejection with named `permission_denied`, never
  `not_found`, while unknown names stay `not_found` with zero connector calls.
- `agent/test/capabilities/connector_tool_prune_test.dart` — a connector tool withdrawn
  from the turn's connector offering leaves the listing, search, describe, and call
  with a named `permission_denied` refusal instead of `not_found`.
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
