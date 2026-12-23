---
title: "722: Files tab - the workspace tree"
status: "done"
current_gate: "done"
remaining_estimate: "0%"
priority: "normal"
parent_plan: "../308-right-panel.md"
depends_on: "721"
base_branch: "plan/308-right-panel"
merge_into: "plan/308-right-panel"
size: M
weight: 5
estimate_time: "4h"
estimate_lines: 300
estimate_rationale: "M by files; weight 5 because the tree is lazy, remote and capped, and a careless request can browse outside the selected workspace."
---

# 722 - Files tab: the workspace tree

## Goal

A Files tab that shows the registered workspace as an expandable tree through the
existing workspace-tree command, and opens a file tab when a file is tapped.

## Locked decisions and scope

- Always send the selected registered workspace id; never browse unscoped. A
  missing or unscoped workspace shows an empty/unavailable state and sends
  nothing.
- Show directories and files (the existing dialog filters directories only).
- Lazy expansion: one request per expanded directory with its path; folder
  requests share the existing repository and its in-flight ownership.
- The 200-entry cap limits returned rows, not listing or sorting work: show the
  truncation notice and a refresh action, never hide entries silently.
- States: loading, empty, error with retry, truncated.
- Tapping a file opens exactly one file tab (placeholder body until 724);
  tapping it again activates the tab.
- Back, dismiss and rotation keep the expanded tree and scroll position.
- Phone: 48 px rows, long names ellipsized, RTL chevrons, paths LTR.

## Reference map at head (repository-relative)

- `client/lib/features/conversations/data/transport/workspace_commands.dart:87-108` - `browseWorkspaceTree`.
- `client/lib/features/conversations/data/repositories/conversation_cache_repository.dart:498`.
- `client/lib/features/conversations/data/repositories/socket_conversation_repository.dart:525`.
- `client/lib/features/conversations/data/clients/socket_conversation_client.dart:606`.
- `client/lib/features/conversations/domain/models/workspace_tree_snapshot.dart`, `workspace_tree_entry.dart`.
- `agent/lib/interfaces/platforms/sanad_gateway/handlers/workspace_command_handler.dart:174`.
- `agent/lib/interfaces/runtime/local_workspace_runtime_service.dart:300-310`.
- `agent/lib/interfaces/runtime/workspace_file_system_coordinator.dart:64-100,130-161,198-254` - unscoped local can browse system roots; managed skips links; `truncated` at `:236`; entry fields at `:245-254`.
- `client/lib/features/conversations/presentation/widgets/workspace_browser_dialog.dart:563` - truncation wording.

## Gates

### G1 - Tree data and rows
- [x] **Red:** a snapshot with nested directories renders expanded/collapsed rows, icons by type and size/mtime for files; expanding a second folder requests only that path and never an unscoped one.
- [x] **Implement:** tree widget and lazy loader.
- [x] **Green:** widget test with a fake repository.
- [x] **Commit:** `feat(722): show the workspace tree`.

### G2 - States and workspace identity
- [x] **Red:** empty, error+retry and truncated snapshots each render once; a missing workspace shows unavailable with zero requests; retry re-requests.
- [x] **Implement:** states.
- [x] **Green:** state tests.
- [x] **Commit:** `feat(722): handle tree states`.

### G3 - File tap and retention
- [x] **Red:** a file tap calls `onOpenFile(path)` once; a directory tap never does; a second tap activates the existing tab; dismiss and rotation keep expansion and scroll.
- [x] **Implement:** wiring into the controller.
- [x] **Green:** controller + widget test.
- [x] **Commit:** `feat(722): open a file tab from the tree`.

### G4 - Phone and RTL
- [x] **Red:** at 390x844 in the sheet the tree scrolls with 48 px rows, ellipsized names and mirrored chevrons; paths stay LTR.
- [x] **Implement:** phone sizing.
- [x] **Green:** phone-width test.
- [x] **Commit:** `feat(722): fit the tree on a phone`.

### G5 - Verification and archive
- [x] `fvm flutter analyze`, focused tests, archive with timing and UI evidence.
- [x] **Commit:** `docs(722): archive the task`.

## Verification

- `fvm flutter analyze` in `client/`: No issues found (5.5s post-merge).
- Right panel + home wiring suite (`test/unit/right_panel test/widget/right_panel test/widget/home_keyboard_dismiss_wiring_test.dart`): 50 passed in 35.3s (wait 3.2s).
- Post-merge guards + files tab (`test/guards test/widget/right_panel/files_tab_test.dart`): 32 passed in 17.5s (wait 24.5s).
- UI evidence (widget tests): 390x844 Arabic RTL sheet with 48 px rows/refresh target, mirrored collapsed chevrons, ellipsized names, LTR paths; dismiss/rotate preserves expanded folders and scroll offset with zero extra requests.
- Size note: 903 insertions vs 300 estimate (512 production/ARB lines, 357 test lines, 34 task doc lines). `WorkspaceTreeRequests` was extracted after merging `plan/308-right-panel` (`727`) so `conversation_cache_repository.dart` stays at 991 lines (< 1000 ratchet).
- Landing checks: `LC_ALL=en_US.UTF-8 ruby scripts/ci/check_plan_numbers.rb` and `LC_ALL=en_US.UTF-8 ruby scripts/ci/check_done_gates.rb main` exit 0.

## Acceptance criteria

- [x] The tree uses the existing command and the registered workspace id only.
- [x] Truncation and errors are visible states.
- [x] Phone-width test at 390x844 passes in Arabic RTL.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | gemini-helium-high (terminal) | 31.4 | 0.0 | - | route terminal-only |
| reviewer r1 [review-722-files-tree] | 6982859f-48cb-4025-9821-1326b7d332bf/deepseek-v4.1-flash (terminal) | 7.3 | 0.5 | provider limit or slowness, unclassified | cause retrying; route terminal-only; provider limit or slowness 0.3m; unclassified 0.3m |

Estimate vs actual: time 240m vs 40.1m wall; lines 300 vs 1096; weight 5 vs -; review rounds 1
