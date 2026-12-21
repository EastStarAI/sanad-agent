---
title: "Workspace Tool Groups"
description: "Derived core and connector tool groups, the versioned workspace-scoped disabled set under the Agent Home, catalog and executor enforcement, the tools.groups and tools.set_group protocol, and the single computer-use control."
---

# Workspace Tool Groups

Tool groups are the product surface that lets a user switch a whole family of tools
off without editing configuration. This page owns the storage, the classification, the
enforcement, the protocol, and the surface ownership of that feature.

Task 546f introduced it; `docs/plans/done/546-capabilities-connectors.md` owns the plan
context and `docs/plans/tasks/done/546f-core-tool-groups-and-computer-use.md` the gate
record.

## Why groups, not tool lists

A user reasons about "the shell", "files", "web search", "computer use", and each
connected service — not about 30 individual tool names. A group is therefore a
presentation over capability ownership that already exists:

- **Core groups** are derived from the category each tool declares on its
  `LocalToolSpec`. Nothing in the Client declares membership.
- **Connector groups** are derived from the MCP server namespace. Their state stays
  with the connector: the existing per-server `enabled` flag and `disabledTools`
  list. A connector group is never written into the workspace group document, so no
  setting has two owners.

## Core group taxonomy

| Group id | Declared categories | Tools |
|---|---|---|
| `files` | `workspace_io`, `workspace_search` | `file_read`, `file_write`, `file_edit`, `view_image`, `search_glob`, `search_grep` |
| `shell` | `shell_execution` | `shell_execute` |
| `web_search` | `web` | `web_search`, `web_fetch` |
| `computer_use` | `system_control` | `system_screenshot`, `system_mouse`, `system_keyboard` |

Categories that belong to no group are listed explicitly (`core`, `system`, `skills`,
`platform`, `mcp`, `host_discovery`, `tool_discovery`, `unknown`). A category in
neither list is **unproven**: as long as any group is switched off, such a tool does
not run, so a family the build cannot place is never enabled by omission. A workspace
that never used this surface behaves exactly as before.

## Storage and versioning

The disabled set is one block inside the workspace settings document the Agent Home
already owns:

```
<SANAD_HOME>/workspaces/<workspace-id>/settings.json
{
  "tool_groups": { "version": 1, "disabled": ["shell", "computer_use"] }
}
```

Nothing is written inside the user's project folder, and there is no second document.
Reads and writes go through the existing workspace-settings owner
(`WorkspaceSettingsHome` → `SanadSettingsStore`), which owns path containment, atomic
replacement, owner-only permissions, and the one-time migration from the previous
project-folder location.

The block is **versioned so a downgrade never widens access**:

- A document with no block disables nothing.
- A block without a `version`, with a version this build does not implement, or with a
  shape it cannot parse is **not guessed at**. Every core group it describes is treated
  as switched off until the build that wrote it reads it again, and a write over it is
  refused instead of replacing the newer decision with an empty set.
- A group id this build cannot name is kept verbatim and reported as unresolved, so a
  newer build's decision survives an older one's write.

Mutations are serialized in the store: each toggle is a read-modify-write of one
document, so two toggles that arrive together cannot lose one another.

## Enforcement

Two independent places consume the same policy, because a tool that was offered in an
earlier turn is still reachable through the registry:

1. **Catalog.** `LocalRuntimeCatalog.buildTools` reads the workspace policy once per
   turn, applies it to the registry, and returns only the allowed tools. Host
   discovery is decided from the filtered set, so a switched-off shell never grants a
   host-`PATH` tool. The three deferred-tool discovery bridges are exempt from that
   filter: they carry the ungrouped `tool_discovery` category, so no group switch
   narrows them.
2. **Registry and executor.** `ToolsRegistry` filters `allTools`, `allSpecs`, `getTool`,
   `getSpec`, and the searchable catalog, which is what the model-facing payload is
   built from. `ToolExecutionCoordinator` rejects a call to a blocked name with a
   typed `permission_denied` result naming the group, so an invocation that arrives
   anyway fails closed instead of running.

Connector tools are not governed by this document. `McpRuntimeManager` already
excludes a disabled server or a disabled tool when it assembles connector specs, and
`executeTool` refuses a disabled server or tool, so a reconnect keeps the connector's
own decision without a second source of truth.

## Deferred tools

Deferral and group policy compose in one direction. A tool the workspace switched off
is withheld from the payload *and* absent from the deferred set, so the deferred path
narrows what the model sees but never restores what the workspace disabled:

- `tool_search` does not list or return it, and `tool_describe` and `tool_call` refuse
  it with the same named `permission_denied` reason the executor reports;
- `ToolsRegistry.resolveExecution` returns no resolution for a blocked name, so a call
  by the tool's own name is refused by policy instead of being wrapped for the bridge.

A plugin tool is the case where both rules meet: plugins are deferred by source, and a
plugin that declares a core category is subject to that category's group.
`agent/test/capabilities/tool_group_deferred_path_test.dart` proves both directions of
this composition.

A connector's own `enabled` flag and `disabledTools` list are a second, independent
gate on the same deferred set. `McpRuntimeManager.listToolSpecs` already answers which
connector tools the turn offers; the catalog records that answer as the turn's
connector offering, and a tool outside it leaves the deferred listing and the bridge
lookups with an ordinary `not_found` while its registration stays. A group switched off
and a connector switched off therefore both narrow discovery, and neither unregisters
a tool.

## Protocol

| Command | Result event | Meaning |
|---|---|---|
| `tools.groups` | `tools_groups_result` | The derived core groups, their declared tool counts, and the workspace's stored set |
| `tools.set_group` | `tools_set_group_result` | One group switched on or off, answered with the authoritative projection |

Both accept an optional `workspace_id` (or `workspace_path`). The write requires
`CommandAuthority.owner` and a resolvable workspace; it is refused as
`unsupported_group` for a connector group id, `unsupported_document` for a document
this build cannot read, and `workspace_required` when no workspace is named. The
hosting gateway command handler never returns a stored path or any other workspace
internals.

A command reaches that handler only if the one canonical admission table
(`CanonicalCommandTranslator`, the same table the bridge dispatches from) accepts it.
Both commands are declared there as payload commands, so the local and cloud
transports translate them identically; a command missing from that table is dropped
by the transport with no envelope at all, which is not a handler refusal.

## Surface ownership

- `client/lib/features/settings/presentation/widgets/settings_pages/capabilities_tools_tab.dart`
  owns the Tools tab projection: connector rows mirror the state their connector owns
  (read-only, with a handoff to the Connectors tab), and core rows show the daemon's
  counts and state.
- The **switch for a group lives in that group's detail**, not in the list row, so a
  wide layout that renders both never mounts two writable controls for one setting.
- Toggles are optimistic and revert to the previous value when the Agent rejects the
  write; writes are serialized in the Client as well, and bulk enable/disable reuses
  the single-toggle path one group at a time rather than a separate batch writer.
- Core groups are workspace-scoped. Settings passes the selected workspace (or the
  first one) into the page; with no workspace the tab states that instead of inventing
  a scope.

### Computer use

Computer use is one setting with one writable control. Its group detail carries the
switch, the OS permission state, and the single grant action, which requests the
accessibility and screen-recording permissions and then turns the device capability
on. Device overview keeps a status line with a link to the Tools tab and offers no
switch of its own.

The two axes stay distinct on purpose: the group switch records the workspace's
intent, and the device capability plus OS permission decide whether the tools can
actually be offered. A group that is on while access is missing states exactly that
and offers the grant action.

`client/test/guards/computer_use_single_control_guard_test.dart` fails if a second
writer of `computer_use_enabled` or a second computer-use switch appears in the Client.

## Verification

- `agent/test/capabilities/tool_group_policy_test.dart` — classification, document
  versioning, and the "never widen" read/write rules.
- `agent/test/capabilities/tool_group_store_test.dart` — persistence under the Agent
  Home, survival across a restart, per-workspace isolation, and serialized writes.
- `agent/test/capabilities/tool_group_enforcement_test.dart` — a switched-off group
  reaches neither the catalog nor the executor, and a rejected call carries
  `permission_denied`.
- `agent/test/capabilities/tool_group_deferred_path_test.dart` — group policy and the
  deferred discovery path compose: a switched-off group removes a deferred tool from
  search, describe, call, and routing with the named `permission_denied` reason, and
  switching it back on restores the path in the same registry.
- `agent/test/capabilities/mcp_runtime_manager_test.dart` — a disabled connector tool
  stays disabled after the server reconnects.
- `agent/test/interfaces/tool_groups_command_handler_test.dart` — the protocol
  projection and its refusals.
- `agent/test/interfaces/platforms/sanad_gateway/protocol/canonical_command_translator_test.dart` —
  both commands are admitted by the canonical translator, so neither transport drops
  them.
- `agent/test/interfaces/platforms/sanad_gateway/tool_groups_local_daemon_dispatch_test.dart` —
  `tools.groups` and `tools.set_group` sent over the local daemon's own WebSocket
  answer with their result envelopes, end to end.
- `client/test/widget/settings/capabilities_page_test.dart` — counts, switches,
  optimistic revert, bulk path, computer-use permission state and grant action.
- `client/test/guards/computer_use_single_control_guard_test.dart` — single-control
  ownership.
