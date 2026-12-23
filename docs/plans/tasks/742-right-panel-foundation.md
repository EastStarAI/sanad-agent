---
title: "252k: the Background tasks tab of the right panel"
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

# 252k - The Background tasks tab

## Changed scope (coordinator, 2026-12-23)

The right panel foundation (host, tabs, width, phone sheet) is delivered by
plan 308 and is NOT built here. This task registers one tab, Background tasks,
in that panel's existing registry, with the stop icon per task. Every gate below
that builds the panel itself is replaced by using plan 308's owner.

## Goal

One Background tasks tab in the existing right panel registry: every
background task of the conversation in one place, with its state, a stop icon
on a running one, and details on tap.

## Locked decisions and scope

- Plan 308 owns the panel: one controller, one host, one sheet, one registry.
  This task adds one tab kind to them and builds no second of any.
- The tab lists every background task of the conversation once, ordered, with
  its state. A running task carries a **stop icon** (not an x) that cancels
  exactly that task through the same request the tool row uses; tapping a task
  shows its tool, times, status and result when finished. A finished task stays
  until the session ends.
- The list is projected from the entries and background records the Client
  already has. No new Agent request is added. A need for one would first be
  written into this file with its reason.
- Entry points: the panel's own way of opening tabs, and the tool row of a
  background task. The tool row keeps its own x. An Agent without the
  capability shows no tab.
- en and ar strings, RTL, and a 360-wide phone sheet.
- Nothing in the existing workspace layout changes when the panel is closed.

## Reference map at head (repository-relative)

- `client/lib/features/right_panel/presentation/right_panel_registry.dart` - the registry one tab is added to.
- `client/lib/features/right_panel/domain/right_panel_tab.dart` - the tab kind and its stable id.
- `client/lib/features/home/presentation/screens/home_screen.dart` - the registry owner and the panel wiring.
- `client/lib/features/right_panel/presentation/widgets/right_panel_app_bar_action.dart` - the panel's own way of opening tabs.
- `client/lib/features/right_panel/presentation/right_panel_open_intent.dart` - the existing row-to-panel intent.
- `client/lib/features/conversations/domain/models/background_tool_state.dart` - the background block of a moved call.
- `client/lib/features/conversations/presentation/widgets/tools/background_tool_controls.dart` - the row's x and the one entry point added here.
- `agent/lib/interfaces/runtime/background_result_delivery.dart` - the second entry's metadata and text.

## Gates

### G1 - Background tasks tab
- [ ] **Red:** two tasks of one conversation (one running, one finished) each appear once, ordered by move time, with their state; the running one shows a stop icon (not an x) that cancels exactly that task through the same request the tool row uses; tapping a task shows tool, times, status and the result when finished; a finished task stays; the list updates when an event arrives; the same projection comes from a reloaded history and on a second device.
- [ ] **Implement:** the projection and the tab, registered in plan 308's registry.
- [ ] **Green:** the projection unit test and the tab widget test.
- [ ] **Commit:** `feat(742): list background tasks with their details`.

### G2 - Entry points and capability
- [ ] **Red:** the panel's own tab entry opens Background tasks when the Agent advertises the capability; the tool row of a background task opens it; the row keeps its x; a device without the capability shows no tab and no entry.
- [ ] **Implement:** the two entry points, one of them in the tool row.
- [ ] **Green:** the widget test.
- [ ] **Commit:** `feat(742): open background tasks from the panel and the tool row`.

### G3 - Localization, RTL and the phone sheet
- [ ] **Red:** en and ar labels resolve; the 360-wide Arabic RTL sheet shows the tab, the list and the details mirrored, with the task id and result text LTR.
- [ ] **Implement:** the strings and the direction-safe layout.
- [ ] **Green:** the RTL phone widget test.
- [ ] **Commit:** `feat(742): localize the background tasks tab`.

### G4 - Verification and archive
- [ ] `fvm flutter analyze`, the focused tests and the guards; record that no new Agent request was needed.
- [ ] **Commit:** `docs(742): archive the task`.

## Acceptance criteria

- [ ] Every background task of the conversation is in one place, once, ordered, with its state.
- [ ] A running task is stoppable from the tab with a stop icon that cancels exactly that task; the tool row keeps its x.
- [ ] Tapping a task shows tool, times, status and the result when finished; a finished task stays until the session ends.
- [ ] The list is live and identical after a reload, a reconnect and on a second device.
- [ ] en and ar, RTL, and a 360-wide phone sheet.
- [ ] An Agent without the capability shows no tab.
- [ ] No second controller, host, sheet or registry.

## Definition of Done

- [ ] `fvm flutter analyze` in `client/` is clean.
- [ ] Focused widget and unit tests pass through `sanad-dev test`.
- [ ] `client/test/guards` passes.
- [ ] No new Agent request was added; the reason for any would be recorded here first.
- [ ] Task plan moved to `docs/plans/tasks/done/` and `docs/llms.txt` checked.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---|---|---|---|

Estimate vs actual: time -; lines -; weight -; review rounds -
