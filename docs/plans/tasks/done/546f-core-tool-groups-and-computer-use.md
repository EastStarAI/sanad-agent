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

- [x] Map where the current computer-use setting is stored and every reader of it.
- [x] Confirm the workspace policy document from 546a can carry group state, and what versioning it
      needs.
- [x] Define the group taxonomy and the fallback for uncategorized tools.

Evidence: the single control and its readers are in `device_overview_page.dart` (status line only),
`capability_tool_group_detail.dart`, and `tool_groups.dart`; the group set is a workspace-scoped
document of the 546a settings store (`tool_group_store.dart`), and the taxonomy with its
uncategorized fallback lives in `tool_groups.dart`.

### G1 — Storage and enforcement

- [x] Persist disabled groups per workspace.
- [x] Filter the catalog and the executor by the persisted set.
- [x] Treat an unknown group or uncategorized tool as enabled only when explicitly classified,
      otherwise fail closed on invocation.

Evidence: `tool_group_store.dart` (persistence), `tools_registry.dart` and the executor policy in
`tool_group_policy.dart` (catalog and execution filtering, fail-closed classification).

### G2 — Surface

- [x] Render groups with counts, enable switch, and bulk actions.
- [x] Move the computer-use control into its group row with permission state and grant action.
- [x] Remove the duplicate control from device overview and leave a status line with a link.

Evidence: `capabilities_tools_tab.dart`, `capability_tool_group_detail.dart`, and
`device_overview_page.dart` (status line that opens the Tools tab).

### G3 — Verification

- [x] Prove that a disabled group reaches neither the catalog nor the executor.
- [x] Prove the toggle survives a daemon restart and a workspace switch.
- [x] Prove computer use has exactly one writable control in the client.

Evidence: `tool_group_enforcement_test.dart` and `tool_group_policy_test.dart`;
`tool_group_store_test.dart` (restart and per-workspace isolation);
`client/test/guards/computer_use_single_control_guard_test.dart` (ran in the 71-test client batch).

## Acceptance Criteria

- [x] Given a disabled core group, when a turn runs, then its tools are absent from the payload and
      an attempted call is rejected.
- [x] Given a disabled connector group, when the connector reconnects, then its tools stay
      disabled.
- [x] Given a workspace switch, when the user returns, then each workspace keeps its own disabled
      set.
- [x] Given computer use, when the user opens its group, then the switch, permission state, and
      grant action are present and no other writable control exists.
- [x] Automated coverage proves enforcement, persistence, and single-control ownership.

Evidence: `tool_group_enforcement_test.dart`, `tool_group_store_test.dart`,
`tool_group_policy_test.dart`, `capabilities_page_test.dart`, and the computer-use guard test.

## Definition of Done

- [x] `fvm flutter analyze` clean in `client/`; `fvm dart analyze` clean in `agent/`.
- [x] Focused tests pass on both sides.
- [x] Permissions and tool documentation updated.
- [x] Localization for `en` and `ar` complete.

Evidence: both analyzers report no issues; the agent tool-group suites passed in the 191-test gate
batch (3.6 s) and the client capabilities suites in the 71-test batch (9.8 s);
`docs/technical/tool_groups.md` documents the groups and `app_en.arb`/`app_ar.arb` carry the copy.
  - [x] Delivered in [PR 552](https://github.com/EastStarAI/sanad-agent/pull/552).
