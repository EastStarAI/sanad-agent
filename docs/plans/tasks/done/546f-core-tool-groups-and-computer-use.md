---
title: "Task 546f — Core Tool-Group Toggles and Computer-Use Relocation"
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

Let a user switch whole tool groups off, and give computer use a single home inside its tool group
instead of a second control in device overview.

## Locked decisions

- Group membership is derived, not hand-maintained: connector groups from the tool namespace,
  core groups from the tool's declared category.
- Disabling a group removes its tools from the model-facing catalog and from execution, and the
  executor fails closed if a disabled tool is invoked anyway.
- Toggles are optimistic with revert on failure; writes are serialized because each toggle is a
  read-modify-write of one document.
- Bulk actions reuse the single-toggle path; no separate batch writer.
- The computer-use control moves into its group row together with its permission state and a
  grant action. The old control is removed in the same change.
- Connector groups reuse the existing per-server tool disables; core groups use the workspace-scoped
  policy added here.

## Gates

### G0 — Discovery

- [ ] Map where the current computer-use setting is stored and every reader of it.
- [ ] Confirm the workspace policy document from 546a can carry group state, and what versioning it
      needs.
- [ ] Define the group taxonomy and the fallback for uncategorized tools.

### G1 — Storage and enforcement

- [ ] Persist disabled groups per workspace.
- [ ] Filter the catalog and the executor by the persisted set.
- [ ] Treat an unknown group or uncategorized tool as enabled only when explicitly classified,
      otherwise fail closed on invocation.

### G2 — Surface

- [ ] Render groups with counts, enable switch, and bulk actions.
- [ ] Move the computer-use control into its group row with permission state and grant action.
- [ ] Remove the duplicate control from device overview and leave a status line with a link.

### G3 — Verification

- [ ] Prove that a disabled group reaches neither the catalog nor the executor.
- [ ] Prove the toggle survives a daemon restart and a workspace switch.
- [ ] Prove computer use has exactly one writable control in the client.

## Acceptance Criteria

- [ ] Given a disabled core group, when a turn runs, then its tools are absent from the payload and
      an attempted call is rejected.
- [ ] Given a disabled connector group, when the connector reconnects, then its tools stay
      disabled.
- [ ] Given a workspace switch, when the user returns, then each workspace keeps its own disabled
      set.
- [ ] Given computer use, when the user opens its group, then the switch, permission state, and
      grant action are present and no other writable control exists.
- [ ] Automated coverage proves enforcement, persistence, and single-control ownership.

## Definition of Done

- [ ] `fvm flutter analyze` clean in `client/`; `fvm dart analyze` clean in `agent/`.
- [ ] Focused tests pass on both sides.
- [ ] Permissions and tool documentation updated.
- [ ] Localization for `en` and `ar` complete.
- [ ] `graphify update .` — the `graphify` CLI is not installed in this environment and this
      worktree has no `graphify-out/` graph, so the graph refresh is an open item.
- [x] Delivered in [PR 552](https://github.com/EastStarAI/sanad-agent/pull/552).
