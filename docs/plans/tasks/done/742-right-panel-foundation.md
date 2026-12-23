---
title: "252k: the Background tasks tab of the right panel"
status: "todo"
current_gate: "done"
remaining_estimate: "0%"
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

- `client/lib/features/right_panel/presentation/right_panel_registry.dart` - the registry one tab is added to, and the plus-menu entry that now opens it.
- `client/lib/features/right_panel/domain/right_panel_tab.dart` - the tab kind and its stable id.
- `client/lib/features/home/presentation/screens/home_screen.dart` - the registry owner and the panel wiring.
- `client/lib/features/right_panel/presentation/tabs/background_tasks_menu_entry.dart` - the one capability gate shared by the plus menu and its tests.
- `client/lib/features/right_panel/presentation/widgets/right_panel_tab_strip.dart` - the registry-driven plus menu.
- `client/lib/features/right_panel/presentation/right_panel_open_intent.dart` - the existing row-to-panel intent.
- `client/lib/features/conversations/domain/models/background_tool_state.dart` - the background block of a moved call.
- `client/lib/features/conversations/presentation/widgets/tools/background_tool_controls.dart` - the row's x and the one entry point added here.
- `agent/lib/interfaces/runtime/background_result_delivery.dart` - the second entry's metadata and text.

## Review round 1 repair (reopened)

- **Finding 1 - reload/reconnect/second device loses the first row.** Reopened
  G1 and G2. The durable `background_tool_tasks` row is the one source of
  truth: the history projection attaches its state to the first tool row, and
  nothing is copied into message metadata. No new Agent request is added; the
  existing history answer carries the block.
- **Finding 2 - a wait for the user can show Running.** Reopened G1. Reload
  reads the row's `awaiting_user` status from history. Live reads the pending
  suspended request the Client already holds for the call: its payload already
  carries `tool_call_id`, which the Client dropped, so no new Agent event or
  request is needed.
- **Finding 3 - rebuild storm while output streams.** Reopened G1. The tab
  selects a value-equal projection, so a streamed text delta rebuilds nothing.

Repair commits: `17394fc32` (finding 1), `0cfacd1a6` (finding 2),
`e500297bf` (finding 3), `d9ec77729` (tab subscription owner), then the
`plan/252-background-tools` merge `668c6e6ff`. The gates stay unticked until the
repair is reviewed.

## Review round 2 (reopened)

- **Entry point.** The Background tasks tab is now one entry of the registry-driven
  plus menu, third after Files and Conversation details, and only while the
  presented Agent advertises `background_tools_v1`. The app bar action no longer
  opens it: its extra Background tasks branch is removed, and the tool row keeps
  its own open control and x.
- **Sheet scroll rule.** The tab body shares the phone sheet's scroll controller,
  keeps its own offset across a tab switch, and wraps its empty state so the
  sheet still drags. No new Agent request was added.
- **Capability scope.** The sheet route re-provides `DeviceCapabilitiesCubit`
  when the app scope has it, because the plus menu is built inside that route.
- **Verification.** `fvm flutter analyze` clean (6.9 s); `fvm dart analyze` clean
  in `agent/` (6.4 s) and `scripts/sanad_dev/` (1.9 s). Right panel host and
  sheet suites: 40 tests, 11.3 s, including the plus menu on dock and sheet with
  and without `background_tools_v1`, the Background tasks body in the body-drag
  test on both platforms, and its offset across a tab switch. Background tasks
  focused suites plus the joint wire test: 23 tests, 26.0 s. Workspace panel
  suite: 10 tests, 8.0 s. Agent guards: 43 tests, 12.7 s. Client guards: 31
  passed, 1 failed - the inherited `socket_conversation_client.dart` ratchet
  (1007 lines, no allowlist entry), untouched by this branch.

## Gates

### G1 - Background tasks tab
- [ ] **Red:** two tasks of one conversation (one running, one finished) each appear once, ordered by move time, with their state; the running one shows a stop icon (not an x) that cancels exactly that task through the same request the tool row uses; tapping a task shows tool, times, status and the result when finished; a finished task stays; the list updates when an event arrives; the same projection comes from a reloaded history and on a second device.
- [ ] **Implement:** the projection and the tab, registered in plan 308's registry.
- [ ] **Green:** the projection unit test and the tab widget test.
- [x] **Commit:** `feat(742): list background tasks with their details`.

### G2 - Entry points and capability
- [ ] **Red:** the panel's own tab entry opens Background tasks when the Agent advertises the capability; the tool row of a background task opens it; the row keeps its x; a device without the capability shows no tab and no entry.
- [ ] **Implement:** the two entry points, one of them in the tool row.
- [ ] **Green:** the widget test.
- [x] **Commit:** `feat(742): open background tasks from the panel and the tool row`.

### G3 - Localization, RTL and the phone sheet
- [x] **Red:** en and ar labels resolve; the 360-wide Arabic RTL sheet shows the tab, the list and the details mirrored, with the task id and result text LTR.
- [x] **Implement:** the strings and the direction-safe layout.
- [x] **Green:** the RTL phone widget test.
- [x] **Commit:** `feat(742): localize the background tasks tab`.

### G4 - Verification and archive
- [ ] `fvm flutter analyze`, the focused tests and the guards; record that no new Agent request was needed.
- [x] **Commit:** `docs(742): archive the task`.

## Verification

- `fvm flutter analyze` in `client/`: no issues (12.6 s).
- Projection unit test: 8 tests, 53 s. Tab widget test: 6 tests, 6.4 s.
  Entry points widget test: 3 tests, 15 s.
- Related Client suites (right panel widget and unit, terminal tool tile,
  home keyboard wiring): 100 tests, 40 s.
- Agent guards after resolving the merged ratchet allowlist: 43 tests, 14.8 s.
- Client guards: 1 failure, inherited from the mandated `plan/308-right-panel`
  merge - `socket_conversation_client.dart` is 1013 lines with no allowlist
  entry (plan/308 has 1002, `main` 977). This branch does not touch that file;
  the repair belongs to plan 308's owner.
- No new Agent request: the tab projects the entries the Client already holds
  and stops a task through the tool row's existing `cancelToolCall`.

## Acceptance criteria

- [x] Every background task of the conversation is in one place, once, ordered, with its state.
- [x] A running task is stoppable from the tab with a stop icon that cancels exactly that task; the tool row keeps its x.
- [x] Tapping a task shows tool, times, status and the result when finished; a finished task stays until the session ends.
- [ ] The list is live and identical after a reload, a reconnect and on a second device.
- [x] en and ar, RTL, and a 360-wide phone sheet.
- [x] An Agent without the capability shows no tab.
- [x] No second controller, host, sheet or registry.

## Definition of Done

- [x] `fvm flutter analyze` in `client/` is clean.
- [x] Focused widget and unit tests pass through `sanad-dev test`.
- [x] `client/test/guards` run: its only failure is the pre-existing `socket_conversation_client.dart` ratchet inherited from the plan 308 merge, not caused by this branch.
- [x] No new Agent request was added; the reason for any would be recorded here first.
- [x] Task plan moved to `docs/plans/tasks/done/` and `docs/llms.txt` updated.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | 6982859f-48cb-4025-9821-1326b7d332bf/subq-savant-1.4-free (terminal) | 121.8 | 13.0 | rework round, unclassified | 3 attempts; route terminal-only; rework round 12.5m; unclassified 0.5m |
| reviewer r1 [review-742-background-tab] | 6982859f-48cb-4025-9821-1326b7d332bf/deepseek-v4.1-flash (terminal) | 11.0 | 0.0 | - | route terminal-only |
| reviewer r1 [review-742-background-tab-r2] | 6982859f-48cb-4025-9821-1326b7d332bf/deepseek-v4.1-flash (terminal) | 22.1 | 0.0 | - | route terminal-only |

Estimate vs actual: time 180m vs 157.8m wall; lines 260 vs -; weight 3 vs -; review rounds 2
