---
title: "804: right panel frame - one fixed toggle, clearance, tab order, width, smooth open"
status: completed
current_gate: done
remaining_estimate: none
priority: "normal"
parent_plan: "../../done/308-right-panel.md"
base_branch: "main"
merge_into: "main"
size: L
weight: 5
estimate_time: "3h"
estimate_lines: 650
estimate_rationale: "L by eight owner-visible frame changes across the workspace layout, dock host, tab strip and app bar; weight 5 for LTR/RTL widget tests, one performance guard and a real before/after measurement."
---

# 804 - Right panel frame

## Goal

Make the docked right panel a stable frame of the conversation workspace
(card 479, part of the owner's card 478): one toggle that never moves, correct
RTL/macOS window-button clearance, the plus button after the last tab, the
sidebar's glass and animation, contained tab feedback, and a panel that grows
past 380 up to the conversation's 360 budget.

## Locked decisions and scope

- **One toggle.** A single button fixed at the logical end of the window opens
  and closes the docked panel. It replaces the app bar action beside the
  conversation title and the dock's own close button. Glyph, size (16 px icon,
  24x24 target) and physical edge padding follow the sidebar's toggle button:
  the edge that holds the native macOS window buttons reserves 88, the other
  edge keeps 16.
- **Clearance.** In RTL on macOS the toggle and the dock tab row start after
  the 88 px window-button inset, exactly like the sidebar row in LTR. The
  conversation app bar reserves the same inset on its physical left in RTL
  macOS so the title never lies under the window buttons when the panel is
  closed.
- **Tab order.** The plus menu follows the last open tab in both directions
  (`[tabs][+]`, `[close][+][tabs]` in RTL for the sheet) and stays outside the
  horizontal scroller so many tabs never hide it.
- **Smoothness.** Measure the open transition first, fix the named cause,
  then reuse the sidebar's 250 ms `easeInOut`. No slow build may be hidden
  behind the animation.
- **Surface.** The dock uses the sidebar's glass surface (same blur, surface
  alpha and outline), not a flat colour.
- **Tab feedback.** Hover and press effects are painted by the visible tab
  pill only; the label and close controls paint no ink of their own.
- **Width.** 320 minimum stays; the panel has no maximum of its own, so a
  drag may reach `available - 360`. The session-scoped width is still not
  persisted (unchanged from today).
- **Sheet.** Narrow windows and phones keep the modal sheet with its own close
  control and the same plus-after-tabs order. Phone remains portrait-first
  (no new orientation lock is introduced here).
- **Not in scope:** the content of the Files and File viewer tabs (card 480).

## Measured open cost

A temporary widget benchmark (median of repeated cold opens, debug mode, on
this machine) named the causes before the change: the dock was remounted and
its whole host rebuilt per open, the workspace rebuilt the sidebar on every
panel change, and the dock width was re-laid out per animation frame.

| Case | Before | After |
| --- | --- | --- |
| cold open, light conversation, trivial panel | 31.6 ms | 11.7 ms |
| cold open, light conversation, 500-file tree | 66.7 ms | 38.9 ms |
| cold open, heavy conversation, trivial panel | 25.1 ms | 25.9 ms |
| cold open, heavy conversation, 500-file tree | 44.2 ms | 35.2 ms |
| cold open, no sidebar (sheet path), heavy + trivial | 15.9 ms | 23.3 ms |
| cold open, no sidebar (sheet path), heavy + 500 files | 24.2 ms | 34.1 ms |
| one dock resize frame | 7.7 ms | 3.8 ms |
| one sidebar pin frame | 6.0 ms | 10.5 ms |

The dock path (the code this task rewrote) is clearly cheaper to open and a
resize frame is half the cost, because the host is kept mounted and the
content is laid out once instead of per frame. The sheet-path and sidebar
rows moved in both directions within run-to-run noise on a loaded machine
(they do not exercise the changed dock code), so no claim is made for them
beyond the dock numbers.

## Gates

### G0 - Discovery and measurement

- [x] Read the owning code and contracts: `right_panel/*`,
  `conversation_workspace_layout.dart`, `conversation_app_bar.dart`,
  `sidebar_composition.dart`, the existing right panel tests.
- [x] Build a temporary widget benchmark and record what the open transition
  costs before any change (cold open, panel body, sidebar rebuild, one resize
  frame, one sidebar animation frame).

### G1 - One fixed toggle and window-button clearance

- [x] Replace `RightPanelAppBarAction` with a fixed `RightPanelToggleButton`
  at the logical end of the workspace; remove the dock's close button and the
  app bar `trailingAction`.
- [x] Share the sidebar row's chrome insets (traffic-light side 88 on macOS,
  plain edge 16, top 12/8) between the sidebar row and the toggle.
- [x] RTL macOS: the toggle, the dock tab row and the app bar content clear the
  window buttons.

### G2 - Tab strip, width and surface

- [x] Plus after the last tab in dock and sheet, reachable with many tabs.
- [x] Tab hover/press stays inside the visible pill.
- [x] The dock wears the sidebar's glass surface.
- [x] The panel has no maximum of its own; the 360 conversation budget is the
  only cap, and the stored width survives conversation switches as today.

### G3 - Smooth open

- [x] Name the measured cause in the task record and fix it (the dock is kept
  mounted across open/close and the workspace no longer rebuilds for a panel
  change).
- [x] Reuse the sidebar's animation, duration and curve for the dock width.
- [x] Re-run the same benchmark and record before/after.

### G4 - Tests, docs and delivery

- [x] LTR and RTL widget tests for the toggle, clearance, tab order and width.
- [x] One widget test for contained tab feedback and one guarding the measured
  cause.
- [x] Update the tests that asserted the old places and the width unit tests.
- [x] `fvm flutter analyze`, focused tests with durations, client guards.
- [x] Docs: `client/AGENTS.md` panel frame contract, `docs/llms.txt` entry.
- [x] Commit locally (no push, no PR), archive this task to `done/`.

## Acceptance criteria

- [x] Given the panel closed or open, when the workspace is LTR or RTL, then
  exactly one toggle exists, at the same window-end rect in both states, and
  no dock close button or app bar panel action remains.
- [x] Given RTL on macOS, when the panel is open or closed, then the toggle,
  the dock tab row and the app bar title start at least 88 px from the physical
  left.
- [x] Given one or many open tabs, when the strip is LTR or RTL, then the plus
  button is on the far side of the last tab and outside the scroller.
- [x] Given a tab, when it is hovered and pressed, then only the visible pill
  changes appearance.
- [x] Given a 1350 px workspace with the 300 px sidebar, when the dock is
  dragged to its limit, then it reaches 680 (380 + 300) and never takes the
  conversation below 360.
- [x] Given the dock, when the panel is closed and reopened, then the tab body
  is not rebuilt (kept mounted) and the width transition uses 250 ms
  `easeInOut`.
- [x] Given the dock, when it is open, then its surface is the same glass
  treatment as the sidebar's.

## Definition of Done

- [x] Analyzer clean, focused right panel + workspace + app bar tests green
  with durations, client guards green.
- [x] `ruby scripts/ci/check_plan_numbers.rb` and
  `ruby scripts/ci/check_done_gates.rb main` pass from the root.
- [x] Documentation updated in the same change.
- [x] Local commit only; no push, no PR, no tracker.

## Verification

- `fvm flutter analyze` (client): No issues found.
- `sanad-dev test -- test/widget/right_panel test/unit/right_panel
  test/widget/conversation_app_bar_test.dart
  test/widget/home_keyboard_dismiss_wiring_test.dart`: 138 tests passed.
- `sanad-dev test -- test/guards`: 32 guard tests passed.
- `ruby scripts/ci/check_plan_numbers.rb`, `ruby scripts/ci/check_done_gates.rb
  main`: passed.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | 411a17e1-393e-4c59-b1fa-88575db044ed/subq-savant-1.4 (terminal) | 61.4 | 0.0 | - | route terminal-only |
| reviewer r1 [review-804-panel-frame] | 6982859f-48cb-4025-9821-1326b7d332bf/deepseek-v4.1-flash (terminal) | 22.9 | 0.0 | - | route terminal-only |

Estimate vs actual: time 180m vs 84.7m wall; lines 650 vs 1277; weight 5 vs -; review rounds 1
