---
title: "Task 546a — Workspace Settings Storage Moves Under the Agent Home"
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

Stop writing workspace-scoped agent settings inside the user's project folder. Effective settings
and connector configuration move under the resolved Agent Home, with owner-only permissions, and a
one-time migration from the previous location.

## Locked decisions

- Target layout is `<SANAD_HOME>/workspaces/<workspace-id>/`, with `settings.json` and the
  connector document beside it.
- All reads and writes flow through the existing home boundary helper, which owns path
  containment, atomic replacement, and owner-only permissions. No new direct `File` writer.
- A workspace identity is stable even when the folder moves; the previous path-keyed lookup stays
  readable during migration only.
- Migration runs once per workspace. A completed migration writes a marker inside the Home copy;
  the old folder is never deleted by the daemon.
- A conflicting pair (both locations present with different content) keeps the Home copy and
  records a bounded warning without a path in the log.

## Gates

### G0 — Discovery

- [x] Map every reader and writer of the workspace documents: settings store, policy store,
      workspace-scoped connector configuration, import/export, and any client-side cache.
- [x] Confirm the home boundary exposes what the migration needs (strict child paths, atomic
      replace, owner-only permissions) and identify gaps.
- [x] Record the existing test surface that must keep passing.

Evidence: `WorkspaceSettingsHome` is the only owner of the workspace document paths and
`SanadSettingsStore` their only reader/writer (used by the tool-group policy store, the workspace
MCP coordinator, and `sanad mcp list`); the Client keeps no file cache of them and reads daemon
snapshots. `SanadHomeBootstrap` provides strict child paths, atomic replacement, and owner-only
permissions. Existing surface: `sanad_settings_store_test.dart`, `tool_group_store_test.dart`,
`mcp_list_command_test.dart`, `connector_authorization_revocation_test.dart`.

### G1 — Home-owned storage

- [x] Resolve the target directory from the workspace identity through the home boundary.
- [x] Move every workspace document read and write to the target path.
- [x] Keep the previous path readable; refuse to write there once migration is complete.

Evidence: `workspace_settings_home.dart` resolves `<SANAD_HOME>/workspaces/<id>` and writes only
there; the legacy `.sanad` path stays readable through `readLegacyDocument` and is never written
(`sanad_settings_store_test.dart`: no write lands in the project folder once migrated).

### G2 — Migration

- [x] Import the previous documents into the Home copy without overwriting newer Home data.
- [x] Write the migration marker only after a successful atomic write.
- [x] Keep the operation idempotent when it is interrupted and re-run.

Evidence: `_runMigration` keeps the Home copy on a conflicting pair with one bounded path-free
warning, writes the marker only after every import succeeded, and repeats cleanly after an
interruption (`sanad_settings_store_test.dart`).

### G3 — Contract and documentation

- [x] Update the owning daemon contract to state that workspace settings live under the Home.
- [x] Update the user-facing configuration documentation.

Evidence: `agent/lib/capabilities/mcp/AGENTS.md` (workspace settings section) and
`docs/technical/mcp_server_configuration.md`.

## Acceptance Criteria

- [x] Given a workspace with a legacy `.sanad` folder, when the daemon starts, then the effective
      configuration equals the legacy content and the Home copy exists with owner-only permissions.
- [x] Given a migrated workspace, when settings change, then no write lands in the project folder.
- [x] Given a workspace without legacy files, when settings are written, then only the Home copy
      exists.
- [x] Automated coverage proves the migration path, the conflict path, and the permission bits.

Evidence: the nine tests of `agent/test/capabilities/sanad_settings_store_test.dart` cover the
legacy import with permission bits, the migrated no-write case, the Home-only write, the
conflicting pair, and the interrupted resume.

## Definition of Done

- [x] `fvm dart analyze` clean in `agent/`.
- [x] Focused suites for the settings store and the policy store pass, including new cases.
- [x] Documentation and the local contract updated in the same change.

Evidence: `fvm dart analyze` reports no issues; `sanad_settings_store_test.dart` and
`tool_group_store_test.dart` pass in the 191-test gate batch (3.6 s).
- [x] Delivered in [PR 552](https://github.com/EastStarAI/sanad-agent/pull/552).
      Merged on `plan/546-capabilities-connectors`, not independently to `main`.
