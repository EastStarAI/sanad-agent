---
title: "725: open a file from the conversation"
status: "done"
current_gate: "complete"
remaining_estimate: "0%"
priority: "normal"
parent_plan: "../308-right-panel.md"
depends_on: "724"
base_branch: "plan/308-right-panel"
merge_into: "plan/308-right-panel"
size: S
weight: 3
estimate_time: "3h"
estimate_lines: 200
estimate_rationale: "S by files; weight 3 because it threads an open intent through grouped and standalone rows but adds no data path."
---

# 725 - Open a file from the conversation

## Goal

A file name in the conversation opens (or activates) the same file tab the tree
opens, so the tree is not the only entry point.

## Locked decisions and scope

- Same workspace-scoped open intent and tab identity as the tree; one tab per
  workspace-relative path.
- Path semantics come from the Agent path model, not the phone OS. Relative
  paths resolve against the session workspace; an absolute path outside it shows
  refusal, never a rebase.
- Both callers are covered: grouped rows and standalone rows.
- The row keeps its behavior (markdown toggle, read-view switch, copy) and hit
  targets; the new action is explicit.
- No Markdown-link interception, and no tool payload is used as viewer content.
- If the panel is closed it opens; on a phone the sheet opens full height with
  the file tab active.
- Dismiss/back behaves as in 721.

## Reference map at head (repository-relative)

- `client/lib/features/conversations/presentation/widgets/tools/file_tool_tile.dart:17,261,369`.
- `client/lib/features/conversations/presentation/widgets/tools/tool_group_tile.dart:207`.
- `client/lib/features/conversations/presentation/widgets/event_tile.dart:857`.
- `client/lib/features/conversations/presentation/screens/brain_activity_view.dart:1299-1344`.
- `client/lib/features/right_panel/right_panel_controller.dart` (721).

## Gates

### G1 - Callback plumbing
- [x] **Red:** a grouped read row and a standalone read row each invoke `onOpenFile` once with the row's path; a row without a path shows no action.
- [x] **Implement:** pass the callback through both callers. (Delivered as the inherited `RightPanelOpenIntent` the row's `EventTile` reads: `brain_activity_view.dart` sits at its file-size ratchet and may not grow, and both grouped and standalone rows reach the same bridge.)
- [x] **Green:** widget tests.
- [x] **Commit:** `feat(725): expose open-file from tool rows`.

### G2 - Panel behavior
- [x] **Red:** a closed panel opens; an existing tab activates; a second tap does not duplicate; an outside path shows refusal; read, write and edit rows all map.
- [x] **Implement:** controller call + Agent path normalization. (`workspaceRelativePath` keeps the Agent-reported workspace root's segment boundary; the panel call is `RightPanelController.open(RightPanelTab.file(path))`.)
- [x] **Green:** controller test.
- [x] **Commit:** `feat(725): open file tabs from the conversation`.

### G3 - Phone and RTL
- [x] **Red:** at 390x844 the sheet opens full height with the file tab active and the conversation behind it; the path is LTR inside an RTL row; the action is 48 px; back and dismiss behave.
- [x] **Implement:** phone wiring.
- [x] **Green:** phone-width test.
- [x] **Commit:** `feat(725): open files from the conversation on a phone`.

### G4 - Verification and archive
- [x] `fvm flutter analyze`, focused tests, archive with timing and UI evidence. (Analyzer clean on the merged tree; UI evidence is the 390x844 RTL sheet test and the grouped/standalone row tests; the timing table stays for the coordinator.)
- [x] **Commit:** `docs(725): archive the task`.

## Acceptance criteria

- [x] Tree and conversation are the two entry points to the same tab.
- [x] Tool rows are unchanged apart from the new action.
- [x] Phone-width test at 390x844 passes.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | 411a17e1-393e-4c59-b1fa-88575db044ed/subq-savant-1.4-free (terminal) | 47.6 | 4.5 | provider limit or slowness, unclassified | cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; route terminal-only; provider limit or slowness 2.8m; unclassified 1.8m |
| reviewer r1 [review-725-open-from-chat] | 6982859f-48cb-4025-9821-1326b7d332bf/deepseek-v4.1-flash (terminal) | 8.2 | 0.9 | provider limit or slowness, unclassified | cause retrying; cause retrying; cause retrying; route terminal-only; provider limit or slowness 0.8m; unclassified 0.2m |

Estimate vs actual: time 180m vs 63m wall; lines 200 vs 534; weight 3 vs -; review rounds 1
