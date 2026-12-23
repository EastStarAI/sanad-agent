---
title: "252k: right panel foundation and the Background tasks tab"
status: "todo"
current_gate: "G1"
remaining_estimate: "100%"
priority: "normal"
parent_plan: "../252-background-tools.md"
depends_on: "252i"
base_branch: "plan/252-background-tools"
merge_into: "plan/252-background-tools"
size: M
weight: 3
estimate_time: "3h"
estimate_lines: 260
estimate_rationale: "M by files; weight 3 because it is additive UI with no runtime state, but it must not disturb the existing workspace layout on any breakpoint."
---

# 252k - Right panel foundation

## Changed scope (coordinator, 2026-12-23)

The right panel foundation (host, tabs, width, phone sheet) is delivered by
plan 308 and is NOT built here. This task registers one tab, Background tasks,
in that panel's existing registry, with the stop icon per task. Every gate below
that builds the panel itself is replaced by using plan 308's owner.

## Goal

Put the foundation of the right panel in place and make it useful for background tasks: typed tabs with several instances of one kind, and one Background tasks tab that lists every task of the conversation in one place with a stop icon and details on tap.

## Locked decisions and scope

- A tab controller with typed kinds and instance ids: open, close, activate,
  several tabs of one kind. A tab strip with new and close.
- A builder registry maps a kind to its widget; only the Background tasks kind
  ships here.
- The host sits in the workspace Row on desktop/tablet (>= 900 logical pixels)
  with a fixed width. No resizable host: the smaller form is taken.
- On a phone the same list opens as a **bottom sheet** (owner, card 267), not a
  full-screen route.
- The Background tasks list shows all tasks of the conversation in one place,
  each with a **stop icon** (not an x) that cancels that task; tapping a task
  shows its details (tool, times, status, result when finished).
- The task list is projected from the two entries and the background records; no
  filter requirement.
- Conversation details, the file tree and the file viewer are not built here.
- Nothing in the existing workspace layout changes when the panel is closed.

## Reference map at head (repository-relative)

- `client/lib/features/home/presentation/widgets/conversation_workspace_layout.dart:296-310` - the Row.
- `client/lib/features/home/presentation/screens/home_screen.dart:242` - tablet breakpoint.
- `client/lib/features/conversations/presentation/widgets/sidebar/sidebar_composition.dart:34-44` - shared breakpoints.
- `client/lib/utils/app_platform.dart:18` - mobile detection.
- `client/lib/features/conversations/presentation/screens/brain_activity_view.dart:799,1139` - mobile scroll pin, layout.
- `client/lib/features/conversations/presentation/widgets/tools/terminal_tool_tile.dart` - the row the details mirror.

## Gates

### G1 - Controller
- [ ] **Red:** open two tabs of one kind, activate, close the active one, close the last one; ids are stable.
- [ ] **Implement:** the controller and tab model.
- [ ] **Green:** the controller test.
- [ ] **Commit:** `feat(252k): add the right panel tab controller`.

### G2 - Host and tab strip (desktop/tablet)
- [ ] **Red:** the panel is present at >= 900 with a tab strip and absent below; the conversation width adjusts without overflow.
- [ ] **Implement:** the host in the Row and the strip.
- [ ] **Green:** the widget test at both breakpoints.
- [ ] **Commit:** `feat(252k): host the right panel`.

### G3 - Phone bottom sheet
- [ ] **Red:** below 900 the list opens as a bottom sheet and not as a route.
- [ ] **Implement:** the sheet entry point.
- [ ] **Green:** the phone widget test.
- [ ] **Commit:** `feat(252k): open background tasks as a bottom sheet`.

### G4 - Background tasks tab
- [ ] **Red:** every task of the conversation appears once, ordered, with a stop icon that cancels exactly that task; details show the record; a finished task stays until the session ends.
- [ ] **Implement:** the tab and its details.
- [ ] **Green:** the tab widget test.
- [ ] **Commit:** `feat(252k): list background tasks with their details`.

### G5 - Verification and archive
- [ ] `fvm flutter analyze` and the focused widget tests; archive.
- [ ] **Commit:** `docs(252k): archive the task`.

## Acceptance criteria

- [ ] Several tabs of one kind work.
- [ ] The panel is absent on a phone and the list opens as a bottom sheet.
- [ ] Every background task is reachable in one place and stoppable from it.
- [ ] The tool row keeps its own x.
- [ ] No other tab kind is required for the build.
