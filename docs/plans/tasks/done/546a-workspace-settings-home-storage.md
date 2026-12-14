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

Open exception: `graphify update .` was not run — the `graphify` CLI is not installed in this
environment and no `graphify-out/` graph exists in this worktree.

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

- [ ] Map every reader and writer of the workspace documents: settings store, policy store,
      workspace-scoped connector configuration, import/export, and any client-side cache.
- [ ] Confirm the home boundary exposes what the migration needs (strict child paths, atomic
      replace, owner-only permissions) and identify gaps.
- [ ] Record the existing test surface that must keep passing.

### G1 — Home-owned storage

- [ ] Resolve the target directory from the workspace identity through the home boundary.
- [ ] Move every workspace document read and write to the target path.
- [ ] Keep the previous path readable; refuse to write there once migration is complete.

### G2 — Migration

- [ ] Import the previous documents into the Home copy without overwriting newer Home data.
- [ ] Write the migration marker only after a successful atomic write.
- [ ] Keep the operation idempotent when it is interrupted and re-run.

### G3 — Contract and documentation

- [ ] Update the owning daemon contract to state that workspace settings live under the Home.
- [ ] Update the user-facing configuration documentation.

## Acceptance Criteria

- [ ] Given a workspace with a legacy `.sanad` folder, when the daemon starts, then the effective
      configuration equals the legacy content and the Home copy exists with owner-only permissions.
- [ ] Given a migrated workspace, when settings change, then no write lands in the project folder.
- [ ] Given a workspace without legacy files, when settings are written, then only the Home copy
      exists.
- [ ] Automated coverage proves the migration path, the conflict path, and the permission bits.

## Definition of Done

- [ ] `fvm dart analyze` clean in `agent/`.
- [ ] Focused suites for the settings store and the policy store pass, including new cases.
- [ ] Documentation and the local contract updated in the same change.
- [ ] `graphify update .` — the `graphify` CLI is not installed in this environment and this
      worktree has no `graphify-out/` graph, so the graph refresh is an open item.
- [x] Delivered in [PR 552](https://github.com/EastStarAI/sanad-agent/pull/552).
      Merged on `plan/546-capabilities-connectors`, not independently to `main`.
