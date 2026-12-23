---
title: "765: right panel keeps scroll position and tabs"
status: "completed"
current_gate: "done"
remaining_estimate: "live verification"
priority: "normal"
parent_plan: "../../done/308-right-panel.md"
base_branch: "main"
merge_into: "main"
size: S
weight: 3
estimate_time: "1h"
estimate_lines: 120
estimate_rationale: "S by two narrow defects in right panel scroll and controller ownership; weight 3 for red-first widget/router tests across dock and phone sheet."
---

# 765 - Right panel keeps its place and its tabs

## Goal

Fix the two product defects from `live-308-panel-desktop-final` (card 405,
parent 308):

1. A code file scrolled sideways loses its horizontal offset when switching to
   another tab and back; keep it with Flutter's own `PageStorageKey` (no custom
   store).
2. Coming back from Settings after a language change closed the panel and
   dropped its file tabs. Determine with a red test whether any trip to Settings
   and back drops it or only a language change, and repair at the owner of the
   controller so rebuilds, route changes, and switching between conversations
   and back each keep their own in-memory tabs until app restart.

## Scope

- Do not edit `right_panel_registry.dart` or `right_panel_tab_strip.dart`
  (`feat/742-background-tab` is changing them).
- Keep the diff small; reuse Flutter's own `PageStorageKey` for horizontal
  scroll preservation and keep existing driver keys intact.
- Panel state stays per conversation and in memory only; only an app restart
  resets it.
- No runtime launch; live-only checks go into the report.

## Gates

### G0 - Task plan
- [x] Write `docs/plans/tasks/765-panel-keeps-place.md` and commit.

### G1 - Red tests
- [x] Defect 1 red test: horizontal scroll offset of a long-line code file
  survives tab switch away and back (dock and phone sheet; Arabic once).
- [x] Defect 2 red test: Settings round trip with and without a language change
  to prove exact cause.
- [x] Conversation switch red test: switching from conversation A to B and back
  keeps each conversation's own tabs (and open state).

### G2 - Implementation
- [x] Preserve horizontal scroll position with Flutter's `PageStorageKey` while
  keeping `Key('right_panel_file_code_horizontal')` intact.
- [x] Repair panel controller/store ownership and per-conversation retention so
  rebuilds, route changes, and conversation switches keep each conversation's
  panel state and tabs in memory.

### G3 - Verification and landing
- [x] Run `fvm flutter pub get`, `fvm flutter gen-l10n`, and `fvm flutter analyze`
  in `client/` (0 issues, 8.9s).
- [x] Focused tests (`test/unit/right_panel/` + `test/widget/right_panel/`: 94/94
  passed in 24.7s, wait 49.9s) and `client/test/guards` +
  `right_panel_keeps_place_test.dart` (37/37 passed in 16.3s, wait 68ms).
- [x] Merge latest `main` (`b13343a86`, already ancestor of `HEAD`), archive
  this task file to `docs/plans/tasks/done/`, update `docs/llms.txt`.
- [x] Run `LC_ALL=en_US.UTF-8 ruby scripts/ci/check_plan_numbers.rb` and
  `LC_ALL=en_US.UTF-8 ruby scripts/ci/check_done_gates.rb main`.
- [x] Write `REPORT.md` (<= 12 lines) with cause of defect 2, head commit,
  loaded skills, and live-test list.

## Acceptance Criteria

- [x] A long-line code file scrolled sideways keeps its horizontal offset after
  switching tabs and back on both dock and phone sheet (plain list horizontal
  scroller covered too if affected).
- [x] Navigating to Settings and back (both with and without changing language)
  keeps the right panel open with its tabs.
- [x] Switching to another conversation and back keeps each conversation's own
  tabs in memory; a fresh controller (app restart) starts closed with no tabs.
- [x] Arabic RTL test passes.
- [x] `right_panel_registry.dart` and `right_panel_tab_strip.dart` are untouched.

## Definition of Done

- [x] `fvm flutter analyze` clean in `client/`.
- [x] Focused tests and `client/test/guards` pass.
- [x] Plan-number and done-gate checks pass.
- [x] No runtime started; live-only checks listed in report.
- [x] Task plan moved to `docs/plans/tasks/done/765-panel-keeps-place.md` and
  `docs/llms.txt` updated.

## Defect 2 Findings

- Pushing Settings (`router.push('/settings?section=general')`) and returning
  via `context.go('/home')` kept `home-router-page` alive in widget tests both
  with and without changing `LocaleCubit` to Arabic.
- Two ownership bugs caused loss on route replacement and conversation change:
  1. `RightPanelController` was owned by `_HomeScreenContentState` instead of
     `AppProviders`, so any route replacement leaving `home-router-page` (e.g.
     `go('/settings')` -> `go('/home')`) disposed and reset it.
  2. `RightPanelController.bind` cleared `_tabs`, `_activeTab`, and `_isOpen`
     whenever `(deviceId, sessionId)` changed — including switching A -> B -> A
     or a transient `null` session during a route reload.
- Note for live check: `ConversationAppBar` wraps the desktop header in
  `DragToMoveArea` (with `onDoubleTap`), delaying `IconButton.onTap` by
  `kDoubleTapTimeout` (~300 ms); left out of scope for this task.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | gemini-helium-high (terminal) | 17.6 | 0.0 | - | route terminal-only |
| reviewer r1 [review-765-panel-keeps-place] | 6982859f-48cb-4025-9821-1326b7d332bf/deepseek-v4.1-flash (terminal) | 5.1 | 0.0 | - | route terminal-only |

Estimate vs actual: time 60m vs 23.1m wall; lines 120 vs 862; weight 3 vs -; review rounds 1
