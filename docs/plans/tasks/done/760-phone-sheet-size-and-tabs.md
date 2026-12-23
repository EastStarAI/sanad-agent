---
title: "760: phone sheet size, compact tab row, and plus menu"
status: "in_progress"
current_gate: "G3 (r2)"
remaining_estimate: "live verification"
priority: "normal"
parent_plan: "../308-right-panel.md"
base_branch: "plan/308-right-panel"
merge_into: "plan/308-right-panel"
size: M
weight: 5
estimate_time: "3h"
estimate_lines: 350
estimate_rationale: "M by owner files plus four phone-test defects; weight 5 because DraggableScrollableSheet nesting, touch targets, RTL, and driver scroll behavior interact."
---

# 760 - Phone sheet size, compact tab row, and plus menu

## Goal

Replace the content-sized right-panel sheet and titled double header with a
fixed two-stop `DraggableScrollableSheet` (2/3 and full height below the status
bar) and one compact header row (`+`, scrollable tabs, fixed close button)
shared with the dock, while repairing the four phone-test defects from
`live-308-panel-phone`.

## Locked decisions (owner, 2026-12-23)

1. **Two fixed sheet stops, never derived from content.**
   - Opens at `2/3` of the available height (below the status bar and above the
     keyboard inset).
   - Dragged or flung up: snaps to `1.0` (full height below the status bar).
   - Dragged down from `1.0`: goes to `2/3` first.
   - Dragged down from `2/3`: closes the sheet and keeps its tabs.
   - Switching, opening, or closing tabs never changes the current stop.
   - A short or empty body fills the sheet with the surface color.
   - Implementation: Flutter's own `DraggableScrollableSheet` with `snap: true`
     and `snapSizes` inside the existing `ModalBottomSheetRoute`
     (`enableDrag: false`, `showDragHandle: false` so the sheet owns one
     compact drag handle and the route drag never competes). Handle, tab row,
     and non-scrolling or at-top body drag the sheet; horizontal scrolling of
     the tab row and of long code lines keeps working.
2. **No "Panel" title; one compact top row.**
   - Order from start edge: plus button (`right_panel_add_tab_btn`),
     horizontally scrollable tabs (`right_panel_tab_strip`), fixed panel close
     button (`right_panel_sheet_close_btn` / `right_panel_close_btn`).
   - Phone sheet: visual tab chips are 34 px high (within 32–36) while every
     touch target stays at least 48×48 (`+`, tab select target, tab `x`, sheet
     close). The compact drag handle takes only the space it needs (16 px).
   - Back chevron (`right_panel_chevron_btn`) is removed. What covers its job:
     each tab's own `x` button (`right_panel_tab_close_<id>`) and the file
     viewer header close button cover closing a single file tab; system Back
     (`PopScope` on Android) covers closing the active file tab while another
     file tab remains and dismissing the sheet otherwise; swipe down, the close
     button, and Escape dismiss the sheet. Removing the chevron also eliminates
     its `"Back"` tooltip that caused iOS Back automation to close the last file
     tab instead of dismissing the sheet (defect 6d).
3. **Registry-driven plus menu.**
   - First item at the start edge (right in Arabic RTL).
   - Lists registered menu-addable kinds with their icons (`Files`,
     `Conversation details`); selecting an already open kind activates it.
   - Item keys: `right_panel_add_tab_btn`, `right_panel_add_<kind>`.
   - A kind declares on `RightPanelTabRegistry.register` whether it appears in
     the menu, its icon, its tab, and an optional availability predicate, so a
     later kind (Background tasks, card 275) adds one registration and nothing
     else. File tabs are not in the menu. `Files` stays offered wherever it
     works today (unconditionally where `HomeScreen` registers it, matching
     `RightPanelAppBarAction`).
4. **Dock on wide screens.**
   - Uses the same single row and plus menu, 36 px high, without the title.
   - Width, resize handle, and shortcuts stay unchanged.
5. **Unchanged invariants.**
   - Tabs per conversation, dismissed sheet never reopens by itself, Back closes
     a file tab while another file tab remains, Escape, keyboard inset, closing
     the last tab closes the panel. Portrait only: the iPhone build is
     portrait-only, so landscape has no support or test.
6. **Phone-test defects repaired (red first).**
   - **6a (Load more extent 0.0):** `client/lib/driver/interaction_extensions.dart`
     calls `Scrollable.maybeOf(matchedElement!)` before
     `findScrollable(matchedElement!)`. For `right_panel_file_plain_list`
     (a `ListView.builder` nested inside `right_panel_file_plain_horizontal`),
     `maybeOf` returns the enclosing horizontal scroller, whose
     `maxScrollExtent` stays `0.0` for short lines like `long.txt`. Calling
     `findScrollable(matchedElement!)` first returns the target's own vertical
     `Scrollable`.
   - **6b (Conversation value stuck at "Loading..."):**
     `SessionCubit._onSessionUpdated` returns early when the session is absent
     from the sidebar cache list, dropping title updates for a route-restored
     placeholder `selectedSession`; and `ConversationDetailsConnector` reads
     only `selectedSession` without checking `agentSessions` for a matching
     non-placeholder session (unlike `HomeScreen._resolvePresentedSession`).
   - **6c (Short tab center hits close button):** `right_panel_tab_<id>` wrapped
     the close `IconButton`, so the center of a short tab landed inside the
     48 px close button. Making `right_panel_tab_<id>` and
     `right_panel_tab_close_<id>` sibling targets inside the tab pill fixes hit
     testing.
   - **6d (Last file tab Back leaves sheet):** `right_panel_chevron_btn` carried
     the `"Back"` tooltip and called `closeActiveFileTab()` unconditionally; on
     iOS, Back automation tapped it on the last file tab instead of dismissing
     the sheet. Removing the chevron leaves `PopScope` as the sole Back handler:
     closes a file tab only while another file tab remains, otherwise pops the
     sheet route and preserves tabs.

## Keys & Localization

- Kept keys: `right_panel_sheet`, `right_panel_tab_strip`,
  `right_panel_tab_<id>`, `right_panel_tab_close_<id>`,
  `right_panel_sheet_close_btn`, `right_panel_close_btn`.
- New keys: `right_panel_add_tab_btn`, `right_panel_add_<kind>`.
- Removed unused localization keys: `rightPanelTitle`, `rightPanelBackTooltip`.
- Added localization key (`en` and `ar`): `rightPanelAddTabTooltip`.

## Follow-ups (out of scope)

- Plain-list viewer driver text projection (obstacle noted in
  `live-308-panel-phone/REPORT.md`).
- Driver `scroll --dy` reporting on the Files tree (obstacle noted in
  `live-308-panel-phone/REPORT.md`).

## Gates

### G0 - Task plan and owning docs
- [x] Write `docs/plans/tasks/760-phone-sheet-size-and-tabs.md`.
- [x] Update `docs/plans/308-right-panel.md` to reflect the 2026-12-23 decisions.
- [x] Commit G0.

### G1 - Red tests for defects and locked behavior
- [x] Sheet tests: both stops equal for empty/short/long body; drag up, drag down once (to 2/3) and twice (dismiss), fling; tab switch keeps stop; handle and tab row drag sheet while strip scrolls horizontally; 48 px touch targets and 34 px visual chip; RTL order; 320 wide; large text scale; keyboard open; last file tab Back dismisses sheet. (Full drag/fling/menu/edge-case tests complete in G2 alongside the new widgets.)
- [x] Strip/host tests: single 36 px row without title; plus menu opens closed Files tab and activates open one; sibling tab/close hit targets (center of short tab selects it); RTL order.
- [x] Defect 6a red proof in `client/test/widget/right_panel/file_viewer_tab_test.dart`: `Scrollable.maybeOf(right_panel_file_plain_list)` returns the enclosing horizontal scroller while the vertical `ListView` appends 200 -> 250 lines and grows its `maxScrollExtent`. (`interaction_extensions_test.dart` adds the `resolveScrollableForTarget` test in G2.)
- [x] Defect 6b red tests in `client/test/widget/right_panel/conversation_details_connector_test.dart` and `client/test/unit/bloc/session_cubit_test.dart`.
- [x] Commit G1 (red or confirmed failing before fix).

### G2 - Implementation
- [x] `right_panel_registry.dart`: menu metadata and `menuItems(context)`.
- [x] `right_panel_controller.dart`: kept unchanged (already minimal; handles open/activate/close/dismiss/file-tab Back order).
- [x] `right_panel_tab_strip.dart`: shared compact header row (`+`, scrollable strip, fixed close), visual chip height vs 48 px touch target, sibling select and close targets.
- [x] `right_panel_host.dart`: 36 px single row via shared strip, no title.
- [x] `right_panel_sheet.dart`: `DraggableScrollableSheet` with two fixed stops, compact handle, no title, no back chevron, keyboard inset, `PopScope` Back order. Repaired review round 1 finding by deleting `_handleBodyScroll` and forwarding the sheet's `scrollController` to the active tab's own main vertical scrollable via `PrimaryScrollController` (with `NotificationListener<ScrollNotification>` saving and post-frame `restoreScroll` restoring each tab's offset; `wrapNonScrollable` keeps non-list states attached; `_syncFallbackScroll` covers arbitrary non-scrolling registry bodies; `OverflowBox` prevents `RenderFlex` overflow while dragging shut below header height; `GestureDetector` handles dragging from handle/tab row). Also keyed the code viewer's horizontal scroller (`right_panel_file_code_horizontal`). Note on `right_panel_sheet.dart` line count: 326 -> 352 (+26 for the three shared static helpers `isInSheet`/`restoreScroll`/`wrapNonScrollable`, `_syncFallbackScroll`, and the closing `OverflowBox`).
- [x] `home_screen.dart`: register `menu` metadata on `conversationDetails` and `files` (not `file`).
- [x] Defect 6a fix: `client/lib/driver/interaction_extensions.dart` (`resolveScrollableForTarget` checks descendants before `Scrollable.maybeOf`).
- [x] Defect 6b fix: `session_cubit.dart` (`_onSessionUpdated` updates selected session even when absent from list) and `conversation_details_connector.dart` (prefer matching non-placeholder session).
- [x] Localization: remove `rightPanelTitle` and `rightPanelBackTooltip`, add `rightPanelAddTabTooltip` in `app_en.arb` and `app_ar.arb`, run `fvm flutter gen-l10n`.
- [x] Update existing tests asserting old full-height-on-file-open or `"Panel"`/`"اللوحة"`/`right_panel_chevron_btn`.
- [x] Commit G2 (`639bd1b2`).

### G3 - Verification and landing checks
- [x] `client/test/guards`: 32/32 passed in 11.7s (`wait=135ms`); `test/widget/right_panel/`: 74/74 passed in 22.4s (`wait=93ms`).
- [x] `fvm flutter analyze` clean (12.8s, full `client/`).
- [x] `LC_ALL=en_US.UTF-8 ruby scripts/ci/check_plan_numbers.rb` and `check_done_gates.rb main` green.
- [x] Commit G3.
- [x] Write `REPORT.md` (<= 12 lines) with live-test checklist and loaded skills.

## Acceptance Criteria

- [x] Sheet opens at 2/3 for empty, short, and long bodies; drags/flings to 1.0; drags down to 2/3 first, then closes keeping tabs; tab switches keep the stop.
- [x] Handle and tab row drag the sheet; horizontal scrolling of tabs and code lines works.
- [x] Single compact top row on both sheet (visual chip 32–36 px, touch targets >= 48 px) and dock (36 px), no title, no back chevron.
- [x] Plus button at start edge opens registry-driven menu (`Files`, `Conversation details`); selecting an open tab activates it; file tabs absent.
- [x] Defects 6a, 6b, 6c, 6d each reproduced red first and fixed green.
- [x] All kept and new keys present; unused l10n keys removed; `en` and `ar` updated.
- [x] Works at 320 wide, RTL, large text scale, and keyboard open.

## Definition of Done

- [x] `fvm flutter analyze` clean in `client/`.
- [x] Focused tests pass; 32/32 `client/test/guards` pass.
- [x] Plan-number and done-gate scripts pass.
- [x] `docs/plans/308-right-panel.md` updated.
- [x] No runtime started; live-only checks listed in report.
- [x] Archived with the plan landing. Live proof: every stop, drag, tab and Arabic row passed on the iPhone simulator, and the 36 px dock row on macOS (2026-12-23); the closing-height overflow found there is repaired and tested.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | gemini-helium-high (terminal) | 24.4 | 0.0 | - | route terminal-only |
| writer | gemini-helium-high (terminal) | 15.2 | 0.0 | - | route terminal-only |
| reviewer r1 [review-760-phone-sheet] | 72a58d55-61e8-427d-b780-bb1a6d9fbf11/gpt-6.2-sol (terminal) | 0.1 | 1.2 | unclassified | cause blocked; route terminal-only |
| reviewer r2 [review-760-phone-sheet] | 6982859f-48cb-4025-9821-1326b7d332bf/deepseek-v4.1-flash (terminal) | 22.3 | 0.2 | rework round | route changed from 72a58d55-61e8-427d-b780-bb1a6d9fbf11/gpt-6.2-sol to 6982859f-48cb-4025-9821-1326b7d332bf/deepseek-v4.1-flash; route terminal-only |
| reviewer r1 [review-760-phone-sheet-r2] | 6982859f-48cb-4025-9821-1326b7d332bf/deepseek-v4.1-flash (terminal) | 15.2 | 0.0 | - | route terminal-only |
| live | 411a17e1-393e-4c59-b1fa-88575db044ed/subq-savant-1.4-free (terminal) | 19.2 | 0.0 | - | route terminal-only |
| live | 6982859f-48cb-4025-9821-1326b7d332bf/subq-savant-1.4-free (terminal) | 11.9 | 0.0 | - | route terminal-only |

Estimate vs actual: time 180m vs 81.6m wall; lines 350 vs -; weight 5 vs -; review rounds 3
