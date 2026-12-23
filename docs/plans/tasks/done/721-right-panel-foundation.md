---
title: "721: right panel foundation, phone presentation and Conversation details"
status: "done"
current_gate: "done"
remaining_estimate: "0%"
priority: "normal"
parent_plan: "../308-right-panel.md"
depends_on: "none"
base_branch: "main"
merge_into: "main"
size: M
weight: 5
estimate_time: "6h"
estimate_lines: 480
estimate_rationale: "M by files; weight 5 because it touches the workspace Row, every platform presentation and the phone navigation contract, and must leave the closed layout identical."
---

# 721 - Right panel foundation, phone presentation and Conversation details

## Goal

One right panel with a typed tab controller, one controller above both
presentations, the full phone behavior, and the short Conversation details tab.
This task lands alone on `main`.

## Locked decisions and scope

- Tab model: kind + stable instance id; `open`, `close`, `activate`; several of
  one kind; file tabs key by workspace-relative path (one per path).
- Builder registry `kind -> WidgetBuilder`.
- One host at a time. Docked at the logical end of the workspace Row while the
  conversation keeps >= 360 px after the actual pinned sidebar and divider;
  preferred 380, shrink to 320, otherwise the sheet.
- One controller keyed by device + conversation above both presentations.
  Native Android/iOS (tablets and landscape included) always use the sheet;
  other platforms use it when the width guard fails. On resize/rotation swap
  only the presentation, preserving open intent, tabs and selection; never two
  hosts, never reopen a dismissed sheet.
- The sheet is a modal sheet route only: no separate conversation screen, no
  URL change. Android Back closes the active file tab when another remains,
  otherwise dismisses the sheet without popping the conversation. iOS
  swipe-down dismisses and preserves tabs; the in-sheet chevron closes only the
  active file tab. Keyboard insets respected, controls mirrored, active strip
  item visible, >= 48 px targets. Escape dismisses the desktop sheet or closes
  the active docked file tab, never global navigation.
- Closed panel changes nothing: no host, no reserved space.
- Details shows the short list only: title, state, workspace, device, model,
  context use. Richer fields (lineage, fork, route) are a gate at the end only
  if the estimate still fits.
- RTL: dock at the logical end; controls mirror; paths and code LTR.

## Reference map at head (repository-relative)

- `client/lib/features/home/presentation/widgets/conversation_workspace_layout.dart:296-310` - the Row; `:88-160` - the existing inline sidebar handle (read only here).
- `client/lib/features/home/presentation/screens/home_screen.dart:246,581-600` - strict `maxWidth > 900`; the Row is not built at exactly 900.
- `client/lib/features/conversations/presentation/widgets/conversation_app_bar.dart:28-39` - the open button.
- `client/lib/features/conversations/presentation/widgets/sidebar/sidebar_composition.dart:34-44` - shared sidebar widths.
- `client/lib/utils/app_platform.dart:13-18` - native Android/iOS, not a phone/tablet detector.
- `client/lib/features/home/presentation/widgets/workspace_shortcut_handler.dart:62-76` - Cmd/Ctrl+B.
- `client/lib/features/conversations/domain/models/session.dart:5-26`.
- `client/lib/features/conversations/domain/models/llm_usage_snapshot.dart:2-12,46-52`.
- `client/lib/features/conversations/domain/models/session_execution_snapshot.dart:11-31`.
- `client/lib/features/devices/domain/models/device_config.dart:2-22`.

## Gates

### G1 - Tab model and controller
- [x] **Red:** open two tabs of one kind, activate, close the active one, close the last one; ids stable; file tabs dedupe by path.
- [x] **Implement:** tab model, controller, registry.
- [x] **Green:** controller unit test.
- [x] **Commit:** `feat(721): add the right panel tab controller`.

### G2 - Host, width budget and boundary
- [x] **Red (round 2):** with a 300 px pinned sidebar at 1350 px the panel is 380 and the conversation >= 360; at the boundary it is 380, then 320, then the sheet; 899/900/901 keep one right panel host and never remount the conversation (the layout is always mounted); a closed panel yields exactly today's Row children; RTL puts the dock on the physical left.
- [x] **Implement:** host, width guard, strip, app bar action.
- [x] **Green (round 2):** widget tests at the boundary widths and both directions.
- [x] **Commit:** `feat(721): host the right panel with a width budget`.

### G3 - Phone presentation and navigation
- [x] **Red (round 2):** at 390x844 Arabic RTL the sheet opens with no separate conversation screen or URL change (only the modal sheet route); Android Back closes a file tab if another remains, else the sheet, never the conversation; iOS swipe-down preserves tabs and the chevron closes one; a 300 px keyboard inset is respected; the active strip item is visible; targets >= 48 px; native landscape stays a sheet; a non-native resize crossing the guard keeps one presentation owner and its tabs; Escape dismisses the sheet and closes only an active docked file tab, never global navigation.
- [x] **Implement:** sheet, back handling, gestures, insets, re-parenting.
- [x] **Green (round 2):** phone and boundary widget tests.
- [x] **Commit:** `feat(721): make the right panel work on a phone`.

### G4 - Conversation details
- [x] **Red (round 2):** title, state, workspace, device, model and context use each render once from a fake session; missing values are omitted; the usage fraction is clamped; long paths ellipsize; execution and context use come from the same device+conversation identity and stay hidden while a cold switch hydrates or the same id belongs to another device.
- [x] **Implement:** the details tab.
- [x] **Green (round 2):** tab widget test, Arabic RTL at 390.
- [x] **Commit:** `feat(721): show conversation details`.

### G5 - Richer details only if it fits
- [x] Defer permission mode, provider, thinking mode and timestamps: the first slice exceeded its estimate. Keep the six short details from G4.

### G6 - Verification and archive
- [x] `fvm flutter analyze`, focused tests, archive the task with timing and UI evidence.
- [x] **Commit:** `docs(721): archive the task`.

## Verification

- Elapsed from the first gate commit to archive: 69 min (includes congested test-queue waits).
- `fvm flutter analyze` in client/: no issues.
- Right panel + home wiring suites: 47 tests passed in 25.6 s; client guards: 27 tests passed in 11.0 s.
- UI evidence (widget tests): 390x844 Arabic RTL sheet; 1350/900/899 boundary widths; RTL dock on the physical left; a closed panel keeps the exact previous Row children.
- Round 2 (review fixes): right panel suite 33 tests in 18.5 s; real-Home suite 12 tests in 11.0 s; `fvm flutter analyze` clean; right panel production lines 1,026 vs 1,033 at the review commit.
- Landing checks: `ruby scripts/ci/check_plan_numbers.rb` and `ruby scripts/ci/check_done_gates.rb main` pass with `LC_ALL=en_US.UTF-8`.

## Acceptance criteria

- [x] Several tabs of one kind work.
- [x] Docked only while the conversation keeps 360 px; sheet on native mobile and narrow non-mobile.
- [x] Phone-width test: 390x844 Arabic RTL covers open, Back, swipe, chevron, inset and rotation.
- [x] No change when the panel is closed.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | 6982859f-48cb-4025-9821-1326b7d332bf/subq-savant-1.4-free (terminal) → 6982859f-48cb-4025-9821-1326b7d332bf (terminal) | 162.3 | 37.2 | provider limit or slowness, seat wait, resources or environment, rework round, unclassified | attempt 1: 6982859f-48cb-4025-9821-1326b7d332bf/subq-savant-1.4-free (terminal); attempt 2: 6982859f-48cb-4025-9821-1326b7d332bf (terminal); attempt 3: 6982859f-48cb-4025-9821-1326b7d332bf/subq-savant-1.4-free (terminal); cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; route terminal-only; cause retrying; route terminal-only; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; route terminal-only; provider limit or slowness 5.3m; seat wait 0m; resources or environment 0.8m; rework round 24m; unclassified 7.1m |
| reviewer r1 [review-721-right-panel] | 72a58d55-61e8-427d-b780-bb1a6d9fbf11/gpt-6.2-sol (terminal) | 0.0 | 0.4 | provider limit or slowness | route terminal-only |
| reviewer r2 [review-721-right-panel] | a51b285d-c36d-403f-b7f1-9b8acdbd420f/gpt-6.2-sol (terminal) | 5.7 | 3.8 | provider limit or slowness, seat wait, rework round, unclassified | cause retrying; route changed from 72a58d55-61e8-427d-b780-bb1a6d9fbf11/gpt-6.2-sol to a51b285d-c36d-403f-b7f1-9b8acdbd420f/gpt-6.2-sol; route terminal-only; provider limit or slowness 0.3m; seat wait 2.9m; rework round 0.2m; unclassified 0.4m |
| reviewer r3 [review-721-right-panel] | 6982859f-48cb-4025-9821-1326b7d332bf/deepseek-v4.1-flash (terminal) | 8.6 | 103.5 | provider limit or slowness, rework round, unclassified | cause retrying; cause retrying; cause retrying; route changed from a51b285d-c36d-403f-b7f1-9b8acdbd420f/gpt-6.2-sol to 6982859f-48cb-4025-9821-1326b7d332bf/deepseek-v4.1-flash; route terminal-only; provider limit or slowness 0.8m; rework round 102.5m; unclassified 0.2m |

Estimate vs actual: time 360m vs 209.4m wall; lines 480 vs 5751; weight 5 vs -; review rounds 3
