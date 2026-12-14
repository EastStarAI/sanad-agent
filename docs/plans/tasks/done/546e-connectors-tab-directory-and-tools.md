---
title: "Task 546e — Connectors Tab: Directory, Connect Flow, Tool Panel"
issue: "https://github.com/EastStarAI/sanad-agent/issues/546"
status: completed
reference_grounding: "required"
evidence_id: "E546"
delivery: "[PR 552](https://github.com/EastStarAI/sanad-agent/pull/552)"
---

## Completion — 2026-12-14

Delivered on `plan/546-capabilities-connectors` in
[PR 552](https://github.com/EastStarAI/sanad-agent/pull/552), together with the rest of Plan 546,
after independent review of this package. Analyzer and test evidence for the package is recorded
in that review and in the pull-request checks on the branch; no number is restated here. The gate
and acceptance checklists below are the authored scope record rather than a remaining-work list.

Open exception: `graphify update .` was not run — the `graphify` CLI is not installed in this
environment and no `graphify-out/` graph exists in this worktree.

## Goal

Turn the connectors tab into a directory a non-technical user can act on: browse, connect with one
consent, see what the connector contributes, and adjust which of its tools the agent may use.

## Locked decisions

- The directory is grouped by outcome (mail and calendar, files and docs, chat, work tracking, code,
  data), not by transport or vendor size.
- A connected entry shows its connection state on the card; connecting opens the authorization URL
  and returns automatically to the running client.
- The existing manual configuration remains reachable as a secondary custom-server section inside
  the tab. It is not removed.
- The tool panel lists the real tools reported by the server with plain-language names, a
  read/write classification from the catalog, and a per-tool switch.
- A server that cannot be reached shows a bounded error and keeps the previous selection.
- No secret material is rendered; an edit view receives configured markers only.
- Cloud and local management continue to share one command client with an explicit target device.

## Gates

### G0 — Discovery

- [x] Confirm the daemon snapshot shape for connected entries and tool lists, and what is missing
      for a directory. `connector_catalog_list` carries metadata plus `connection_state`,
      `installed_scope`, `tool_selection`, and `tool_selection_source`; tools come from
      `inspect_mcp_server` as `name`, `description`, `input_schema`. Missing for a directory: the
      category vocabulary had no mail/calendar or chat value (added additively), and neither the
      catalog nor the MCP client model exposes a per-tool read/write classification (the SDK drops
      tool annotations), so the panel derives a conservative presentation hint.
- [x] Identify the localization and key conventions for the new surfaces: one `connectors*` block in
      `app_en.arb` mirrored in `app_ar.arb`, stable `connectors_*` widget keys beside the untouched
      `mcp_*` protocol keys.
- [x] Decide the empty, offline, and authorization-failure states: empty directory and empty search,
      offline device reads nothing, offline/failed catalog is retryable, failed authorization start
      keeps the entry and retries the same id, cancelled sign-in is quiet, an unreachable tool read
      keeps the previous list with switches disabled.

### G1 — Directory

- [x] Render the catalog with search and category grouping plus connection state.
- [x] Connect an entry through the daemon command and follow the authorization flow to completion.
- [x] Show a bounded failure message with a retry that does not duplicate the configuration.
- [x] Carry the selection the daemon resolved through `complete_mcp_oauth`, so an approved OAuth
      entry keeps its narrow selection instead of widening to every tool the server offers.
      Independent-review repair: the completion previously sent only the ordinary configuration,
      which holds no selection, so a catalog-declared default would have been lost on first approval.

### G2 — Tool panel

- [x] List tools with classification and per-tool switches, writing through the daemon.
- [x] Reflect disabled state immediately and reload the snapshot on failure.
- [x] Keep the previous selection when the server is unreachable.

### G3 — Custom servers

- [x] Move the existing add/edit/import/advanced screens into the custom-server section without
      behavior change.
- [x] Keep the reviewed-preview rule for advanced editing.

## Acceptance Criteria

- [x] Given a catalog entry, when the user connects it, then consent completes and the entry shows
      as connected without a manual reload.
- [x] Given a connected connector, when the user disables one tool, then it disappears from the
      model-facing catalog and the executor rejects it. The panel writes the exact tool name into
      `disabledTools`, which `McpServerConfig.isToolSelected` already gates for both the catalog and
      `executeTool`; the agent-side enforcement suite owns that half.
- [x] Given an unreachable connector, when the user opens its tools, then a bounded error appears
      and the previous selection is unchanged.
- [x] Given a manual server, when the user adds it, then the existing flow works from inside the
      tab.
- [x] Widget and integration coverage proves connect, tool toggling, and failure states.

## Definition of Done

- [x] `fvm flutter analyze` clean in `client/`; `fvm dart analyze` clean in `agent/` if the
      snapshot shape changed.
- [x] Focused widget and command tests pass.
- [x] Connector documentation written for users and for maintainers.
- [x] Localization for `en` and `ar` complete.
- [ ] `graphify update .` — the `graphify` CLI is not installed in this environment and this
      worktree has no `graphify-out/` graph, so the graph refresh is an open item.
- [x] Delivered in [PR 552](https://github.com/EastStarAI/sanad-agent/pull/552).
