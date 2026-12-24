---
title: "766: right panel forgets what is gone"
status: "completed"
current_gate: "done"
remaining_estimate: "none"
priority: "normal"
parent_plan: "../../done/308-right-panel.md"
base_branch: "main"
merge_into: "main"
size: M
weight: 3
estimate_time: "1h30m"
estimate_lines: 140
estimate_rationale: "M by three cleanup hooks in existing owners plus one widget key change; weight 3 for red-first controller and widget tests across the panel's state and scroll memory."
---

# 766 - Right panel forgets what is gone

## Goal

Close the two "After the merge" findings of the 765 review (card 409, parent
308):

1. `RightPanelController` keeps one state per device and conversation for the
   whole app run and never drops it. Forget a conversation's state when it is
   deleted, all of a device's states when the device leaves the inventory, and
   everything on sign-out or account switch.
2. The horizontal place of a long line is remembered by file path only, so the
   same path opened in a second conversation starts at the first conversation's
   offset. Make the remembered key belong to the conversation too.

## Locked decisions and scope

- Use signals that already exist: `SessionCubit.deletedSessions`, the
  `DeviceCubit` inventory stream, and the `AuthCubit` identity listener in
  `AppShell`. No new stream, request, timer, or class.
- Do not edit `right_panel_registry.dart` or `right_panel_tab_strip.dart`
  (`feat/742-background-tab` changes them).
- Panel state stays in memory only; the width stays session-scoped and resets
  on sign-out.
- No runtime is started; live-only checks are listed in the report.

## Gates

### G0 - Task plan

- [x] Write `docs/plans/tasks/766-panel-state-cleanup.md` and commit.

### G1 - Red tests

- [x] Controller unit tests: a deleted conversation's state is dropped and
      never restored, a removed device's states are dropped, sign-out drops
      every conversation and the width (red against the base controller: exit
      1, missing API; 31/31 focused tests green after the fix in 16.9s). Round
      2: the retain test proves a stored state is gone after the authoritative
      empty call.
- [x] Widget test: the same file path in a second conversation starts at its
      own horizontal offset (highlighted code and plain branches; red before
      the fix, 12 passed / 1 failed).

### G2 - Implementation

- [x] Add `forgetConversation`, `retainDevices`, and `clear` to
      `RightPanelController`; never store an empty conversation state.
- [x] Wire `SessionCubit.deletedSessions` in `HomeScreen`, the `DeviceCubit`
      inventory in `AppShell`, and sign-out/account switch in `AppShell`.
      Round 2: only an authoritative inventory drops devices; loading and
      error states are skipped while a ready empty list still drops.
- [x] Scope both `PageStorageKey`s in `FileContentView` by the conversation
      from `FileViewerTab`.

### G3 - Verification and landing

- [x] `fvm flutter pub get`, `fvm flutter gen-l10n`, `fvm flutter analyze`
      clean in `client/` (No issues found, 11.2s; round 2: 8.1s).
- [x] Focused tests plus `client/test/guards` pass with durations recorded
      (round 1 focused 31/31 in 16.9s; round 2 device + right panel 124/124 in
      62.2s; guards 32/32 in 15.0s).
- [x] Merge the latest `main` (already up to date).
- [x] Archive this plan to `docs/plans/tasks/done/` and update `docs/llms.txt`.
- [x] Landing checks: guards of every changed package,
      `LC_ALL=en_US.UTF-8 ruby scripts/ci/check_plan_numbers.rb`,
      `LC_ALL=en_US.UTF-8 ruby scripts/ci/check_done_gates.rb main`.
- [x] Write `REPORT.md` (<= 10 lines) with the head commit and live-test list.

## Acceptance Criteria

- [x] Deleting conversation A drops its saved panel state; A reopened later
      starts closed with no tabs while conversation B keeps its own.
- [x] A device removed from the inventory leaves no state keyed by it, and
      every other device keeps its conversations.
- [x] Sign-out (or an account switch) leaves no conversation state and resets
      the docked width to the default.
- [x] The same path scrolled in conversation A starts at offset 0 in
      conversation B, and A keeps its offset on return.
- [x] `right_panel_registry.dart` and `right_panel_tab_strip.dart` are
      untouched, and no new class, stream, request, or timer is added.

## Definition of Done

- [x] `fvm flutter analyze` clean in `client/`.
- [x] Focused tests and `client/test/guards` pass, durations recorded.
- [x] Plan-number and done-gate checks pass.
- [x] Task plan moved to `docs/plans/tasks/done/766-panel-state-cleanup.md` and
      `docs/llms.txt` updated.
- [x] No runtime started; live-only checks listed in the report.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | 411a17e1-393e-4c59-b1fa-88575db044ed/subq-savant-1.4-free (terminal) | 42.1 | 9.0 | rework round, unclassified | 2 attempts; route terminal-only; rework round 8.7m; unclassified 0.3m |
| reviewer r1 [review-766-panel-state-cleanup] | 6982859f-48cb-4025-9821-1326b7d332bf/deepseek-v4.1-flash (terminal) | 7.3 | 0.0 | - | route terminal-only |
| reviewer r1 [review-766-panel-state-cleanup-r2] | 6982859f-48cb-4025-9821-1326b7d332bf/deepseek-v4.1-flash (terminal) | 1.7 | 0.0 | - | route terminal-only |

Estimate vs actual: time 90m vs 53.1m wall; lines 140 vs 329; weight 3 vs -; review rounds 2
