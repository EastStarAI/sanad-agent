---
title: "765: right panel keeps scroll position and tabs"
status: "in_progress"
current_gate: "G0"
remaining_estimate: "1h"
priority: "normal"
parent_plan: "../done/308-right-panel.md"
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
- [ ] Write `docs/plans/tasks/765-panel-keeps-place.md` and commit.

### G1 - Red tests
- [ ] Defect 1 red test: horizontal scroll offset of a long-line code file
  survives tab switch away and back (dock and phone sheet; Arabic once).
- [ ] Defect 2 red test: Settings round trip with and without a language change
  to prove exact cause.
- [ ] Conversation switch red test: switching from conversation A to B and back
  keeps each conversation's own tabs (and open state).

### G2 - Implementation
- [ ] Preserve horizontal scroll position with Flutter's `PageStorageKey` while
  keeping `Key('right_panel_file_code_horizontal')` intact.
- [ ] Repair panel controller/store ownership and per-conversation retention so
  rebuilds, route changes, and conversation switches keep each conversation's
  panel state and tabs in memory.

### G3 - Verification and landing
- [ ] Run `fvm flutter pub get`, `fvm flutter gen-l10n`, and `fvm flutter analyze`
  in `client/`.
- [ ] Focused tests and `client/test/guards` pass with recorded durations.
- [ ] Merge latest `main`, archive this task file to `docs/plans/tasks/done/`,
  update `docs/llms.txt`.
- [ ] Run `LC_ALL=en_US.UTF-8 ruby scripts/ci/check_plan_numbers.rb` and
  `LC_ALL=en_US.UTF-8 ruby scripts/ci/check_done_gates.rb main`.
- [ ] Write `REPORT.md` (<= 12 lines) with cause of defect 2, head commit,
  loaded skills, and live-test list.

## Acceptance Criteria

- [ ] A long-line code file scrolled sideways keeps its horizontal offset after
  switching tabs and back on both dock and phone sheet (plain list horizontal
  scroller covered too if affected).
- [ ] Navigating to Settings and back (both with and without changing language)
  keeps the right panel open with its tabs.
- [ ] Switching to another conversation and back keeps each conversation's own
  tabs in memory; a fresh controller (app restart) starts closed with no tabs.
- [ ] Arabic RTL test passes.
- [ ] `right_panel_registry.dart` and `right_panel_tab_strip.dart` are untouched.

## Definition of Done

- [ ] `fvm flutter analyze` clean in `client/`.
- [ ] Focused tests and `client/test/guards` pass.
- [ ] Plan-number and done-gate checks pass.
- [ ] No runtime started; live-only checks listed in report.
- [ ] Task plan moved to `docs/plans/tasks/done/765-panel-keeps-place.md` and
  `docs/llms.txt` updated.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---|---|---|---|

Estimate vs actual: time -; lines -; weight -; review rounds -
