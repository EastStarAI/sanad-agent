---
base_branch: main
merge_into: main
size: S
weight: 3
estimate_lines: 70
estimate_time: 1h
estimate_rationale: "S by files touched, all presentation; weight 3 by seven small behaviours and their focused tests, with the toggle's rendered height as the one unknown."
---

# 888 - Panel header alignment and right panel polish

## Goal
The right panel's toggle, tab row and plus sit on the sidebar top row's one vertical line, the sheet wears the workspace glass, and tab, reopen, and Escape behaviour keep their state instead of resetting it.

## Locked decisions and scope
- Client only; the docked header, tab strip, Files tab and sheet. The phone sheet keeps its own tab row height and drag behaviour.
- One shared vertical centre in `SidebarBreakpoints.topRowCenter(isMacOS)`; the docked header is twice that tall and the fixed toggle starts at `topRowTopInset`. No second set of numbers.
- The sidebar and panel toggles keep one colour (`onSurface` at 0.6) in both states; only the glyph changes. Other buttons, including the Files tree toggle, are untouched.
- A Files tab with no file always shows its tree and disables its tree toggle; the stored choice applies only while a file is open.
- The plus stands beside the last tab and stays fixed while only the tabs scroll. The sheet close button stays at the logical end.
- The toggle reopens on the kept active tab; only an empty panel gets the default tabs.
- One constant `CallbackShortcuts` wrapper (empty bindings when nothing is closable), so the workspace row is never remounted.
- The sheet reuses `WorkspaceGlassSurface` with its top radius and a transparent Material; no second blur or alpha value, and no tab body paints an opaque background over it.

## Gates

### G0 - Discovery
- [x] Owner screenshot: the docked tab row and toggle sit above the sidebar button row.
- [x] `RightPanelHost.headerHeight` was 36 from the window top while the sidebar row started at `topRowTopInset`; the toggle used its own `(isMacOS ? 6 : 8)`.
- [x] The panel toggle rendered 16 px tall under the explicit compact density while the sidebar's button is 24.
- [x] `_treeVisible` is one session value for every Files tab.
- [x] `Expanded` in `RightPanelTabStrip` pushed the plus to the strip end.
- [x] `RightPanelToggleButton` always fronted Details, and the Escape wrapper appeared and disappeared with the active tab.

### G1 - Implementation
- [x] `SidebarBreakpoints.topRowCenter`; docked header = `2 * topRowCenter`; toggle top = `topRowTopInset`.
- [x] The toggle drops its explicit compact density so its box is the row's 24.
- [x] One toggle colour in both states for the sidebar and panel buttons.
- [x] Empty Files tab shows the tree; a file tab keeps the owner's choice.
- [x] One `Expanded` groups the loosely fitted tab scroller and the plus; the sheet close button follows it.
- [x] `RightPanelController.reopen()` and its use from the toggle.
- [x] Always-present `CallbackShortcuts` with empty bindings when nothing is closable.
- [x] Sheet: `WorkspaceGlassSurface` + transparent Material; the narrow tree pane's opaque surface removed.
- [x] New conversation page: the toggle is absent while no conversation is selected, the panel stays closed, and the app bar reserves no toggle space; the controller and its chain stay mounted.

### G2 - Verification and documentation
- [x] Focused tests for every behaviour, both directions for the centres, and the New Conversation round-trip; red before the fix, green after.
- [x] `fvm flutter analyze`: no issues.
- [x] `client/AGENTS.md` updated for the row centre, the empty Files tab, and the shared glass.
- [x] Live check on the macOS app (test home, Arabic and English) and the narrow-window sheet: one header line, tree on a new Files tab, plus position, reopen, no scroll shift, animated close, sheet drag and scroll. The light sheet was grey over the default black scrim; the light backdrop fixed it.

## Acceptance Criteria
- [x] macOS: the sidebar toggle, panel toggle, a tab and the plus have one vertical centre within 1 px, in LTR and RTL.
- [x] The plus stands beside the last tab and stays visible while many tabs scroll; the sheet close button stays at the opposite edge with few tabs in LTR and RTL.
- [x] Opening an empty Files tab after hiding the tree shows the tree; switching back to a file tab keeps it hidden; a direct file open keeps it hidden.
- [x] Reopening the panel keeps the active tab.
- [x] Details -> file -> Details and closing keep the conversation State; closing on a file tab animates the dock width.
- [x] Escape still closes a docked file tab and is otherwise left to navigation.
- [x] The sheet is a `WorkspaceGlassSurface` with a transparent Material.
- [x] Both toggles keep the same icon colour open and closed.
- [x] With no conversation selected the toggle is absent on the new conversation page, appears when a conversation is selected, and disappears again on returning, without remounting the conversation State.

## Definition of Done
- [x] Analyzer clean; focused and adjacent suites green.
- [x] Owning contract updated in the same change.
- [x] Live check done; lands on local `main` and reaches GitHub with the next batch pull request.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | 6982859f-48cb-4025-9821-1326b7d332bf/subq-savant-1.4 (terminal) | 33.2 | 14.6 | rework round | 2 attempts; route terminal-only |
| reviewer r1 [review-889-panel-header] | 72a58d55-61e8-427d-b780-bb1a6d9fbf11/gpt-6.2-sol (terminal) | 4.6 | 0.0 | - | route terminal-only |
| reviewer r1 [review-892-panel-header-r2] | 72a58d55-61e8-427d-b780-bb1a6d9fbf11/gpt-6.2-sol (terminal) | 4.2 | 0.0 | - | route terminal-only |
| live | 6982859f-48cb-4025-9821-1326b7d332bf/subq-savant-1.5 (terminal) | 65.0 | 0.0 | - | route terminal-only |

Estimate vs actual: time 60m vs 84.6m wall; lines 70 vs 609; weight 3 vs -; review rounds 2
