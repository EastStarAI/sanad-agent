---
title: "Task 546c — Connector Catalog Schema and Daemon Commands"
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

## Goal

Add a review-gated connector catalog that the daemon owns, plus the commands a client needs to
list catalog entries and connect one without manual configuration.

## Locked decisions

- Catalog entries are data files in the repository, validated by the daemon at load time. Presence
  in the catalog directory is the approval signal; there is no remote registration service.
- An entry may declare: identity, description, category, transport (remote URL, or a pre-declared
  local command), authorization kind, required scopes as non-secret metadata, default tool
  selection, and advisory post-connection text.
- An entry may not declare install steps, repository clones, bootstrap commands, or executable
  text. Validation rejects unknown keys and unknown values.
- Secret values are never part of an entry. A user-supplied client is referenced by name and
  resolved from the Agent vault.
- Invalid entries are skipped with a bounded diagnostic; an entry with an unsupported schema
  version is skipped without failing the catalog.
- Tool selection supports include and exclude lists with glob patterns, and a reinstall preserves
  the user's prior selection over catalog defaults.
- Connecting a catalog entry creates or updates one ordinary connector configuration; there is no
  second configuration model.

## Gates

### G0 — Discovery

- [x] Confirm the existing configuration model absorbs catalog-declared fields without a parallel
      type.
- [x] Enumerate the required commands and their protocol events.
- [x] Decide the catalog asset layout and its validation entry point.

Evidence: `connector_catalog_entry.dart` projects into `McpServerConfig`; the commands and events
are in `mcp_command_handler.dart` and `docs/technical/communication_protocols.md`; the assets live
under `agent/lib/capabilities/mcp/catalog/` with `connector_catalog.dart` as the load-time
validator.

### G1 — Schema and validation

- [x] Implement the entry model, parser, and strict validation with forward-compatible version
      handling.
- [x] Reject execution authority, unknown keys, and secret material.
- [x] Seed the catalog with entries covering: OAuth with dynamic registration, no-auth, and one
      provider that requires a user-supplied client.

Evidence: `agent/lib/capabilities/mcp/catalog/connector_catalog.dart` (strict validation,
forward-compatible skipping) and `generated_connector_catalog.dart` (67 reviewed entries across
the three authorization kinds); `connector_catalog_test.dart` covers rejections and skipping.

### G2 — Commands

- [x] Add a command that lists catalog entries with connection state, without secret material.
- [x] Add a command that connects an entry, reusing the existing authorization flow.
- [x] Persist through the same settings owner used by runtime discovery, under the Home-owned
      location from 546a.

Evidence: `mcp_command_handler.dart` (`list_connector_catalog`, `connect_connector`) and
`connector_catalog_commands_test.dart`; persistence goes through `SanadSettingsStore` under
`WorkspaceSettingsHome`.

### G3 — Tool selection

- [x] Implement glob-aware include/exclude application with the documented precedence:
      user selection, then catalog default, then all tools.
- [x] Keep the previous selection when a probe fails or the server is unreachable.
- [x] Never widen an explicit empty selection on a later turn.

Evidence: `agent/lib/capabilities/mcp/tool_selection.dart` (glob sets, stored explicit empty as
`exclude: ['*']`, documented precedence); `tool_selection_test.dart` covers the failed-probe and
empty-selection cases.

## Acceptance Criteria

- [x] Given a valid entry, when the client lists the catalog, then the entry appears with its
      connection state and no secret values.
- [x] Given an entry declaring an install command or a secret, when the catalog loads, then the
      entry is rejected and the rest of the catalog still loads.
- [x] Given a connected entry, when its configuration is saved, then it is an ordinary connector
      configuration written under the Home.
- [x] Given an unreachable server, when defaults are applied, then the previous tool selection is
      preserved.
- [x] Automated coverage proves validation rejections, forward-compatible skipping, and the
      selection precedence.

Evidence: `connector_catalog_test.dart`, `connector_catalog_commands_test.dart`, and
`tool_selection_test.dart` (all in the 191-test gate batch, 3.6 s).

## Definition of Done

- [x] `fvm dart analyze` clean in `agent/`.
- [x] Focused catalog and settings suites pass.
- [x] Catalog format documented for future maintainers, including what is forbidden.

Evidence: `fvm dart analyze` reports no issues; `connector_catalog_test.dart`,
`connector_catalog_commands_test.dart`, `tool_selection_test.dart`, and the settings suites pass;
the format and its forbidden declarations are documented in `agent/lib/capabilities/mcp/AGENTS.md`
and `docs/technical/mcp_server_configuration.md`.
- [x] Delivered in [PR 552](https://github.com/EastStarAI/sanad-agent/pull/552).
