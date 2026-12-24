---
title: "808: Files tab - one tab with the file beside its tree"
status: completed
current_gate: done
remaining_estimate: none
priority: "normal"
parent_plan: "../../done/308-right-panel.md"
base_branch: "main"
merge_into: "main"
size: L
weight: 5
estimate_time: "3h30m"
estimate_lines: 950
estimate_rationale: "L by two owner-visible card pillars (Files tab beside tree and narrow single-pane behavior) plus three review-804 frame repairs across the tab model, controller, Files tab, host, dock, sheet, app bar, tab strip, localization, and widget tests."
---

# 808 - Files tab

## Goal

Make the Files tab one surface with its file beside its workspace tree (cards
480 and 497, parts of the owner's card 478): one Files tab kind, tree and file
together on wide panels, tree-first single column on narrow panels and phones,
and the three follow-up repairs recorded by review 804.

## Locked decisions and scope

- **One tab kind.** `RightPanelTabKind` is `{conversationDetails, files}`.
  `RightPanelTab.files()` is the tree-only tab (`id = files`) and
  `RightPanelTab.file(path)` is the same kind holding that file (`id = path`,
  so reopening the same file fronts its tab). `filePath` resolves the file
  from the kind/id pair. Legacy tree-only and per-file tab identities open as
  the unified kind with their file path preserved.
- **Wide layout (round 2).** One shared header bar sits above both columns:
  the LTR workspace-relative path at the logical start (dim folders, bright
  basename, folders ellipsize first), and at the end copy path (disabled with
  no file), a thin divider, collapse all (disabled with nothing open, keeps
  the search), an active-filled list-icon tree show/hide toggle, and refresh.
  The file pane takes the remaining width and the tree holds its own
  resizable column at the logical end (right in LTR, left in RTL), separated
  by a visible thin resize divider with a 140 px floor and no own ceiling (the
  panel width is the ceiling). The rounded filled `AppSearchField` is the
  first thing in the tree column, with no root-path row; folder rows show only
  a mirrored chevron and name, file rows only `FileExtensionIcon` and name,
  both aligned beside their icon in RTL. The viewer has no header, close X,
  or refresh; the tab strip owns the single close X and the title/icon, and a
  tree-only tab uses the localized Files title.
- **One tab, one file.** A tree tap fronts an existing file tab for that path
  when another Files tab holds it, otherwise replaces the active Files tab in
  place (`openFileInActiveTab`), and never duplicates a tab. Opening a file
  from a conversation adds a new Files tab for it or fronts the existing file
  tab for that exact path (`openFile`).
- **Narrow and phone (round 2).** At panel width below 360 px, or inside the
  sheet, the Files tab is one column: the narrow tree bar carries collapse all
  and refresh above the search and tree rows; a file opens over the tree with
  a narrow file bar carrying back, the LTR path, copy, and refresh; back
  returns to the tree and keeps the file in the tab. The docked and sheet tab
  bodies are keyed by tab kind so changing the file inside one Files tab
  stabilizes the tab state.
- **Session state.** Tree width (default 180, minimum 140), tree visibility
  (default true) and compact file-over-tree state live on the session-scoped
  `RightPanelController` beside panel width: they survive tab and conversation
  switches and reset on restart and `clear()` in the existing panel-state
  way. Nothing is persisted across restart, matching the owning panel state.
- **Review-804 repairs.** (1) `ConversationAppBar.contentPaddingFor` reserves
  the fixed toggle's edge inset, 24 px target and 8 px gap on the physical end
  side on phones and narrow windows (and the traffic-light/toggle side in RTL
  macOS). (2) `RightPanelDock` passes `showBody: _docked` to `RightPanelHost`,
  so a hidden dock (closed, or the 901-989 px band where the sheet presents)
  builds no tab body; the sheet keeps its own body. (3) `RightPanelWidths.dockWidth`
  is removed; a widget test proves an opening animation frame rebuilds neither
  the conversation nor the active tab body.
- **Shared seams.** `WorkspaceFileSource` with `RepositoryWorkspaceFileSource`
  is the one tree/read seam for the Files tab and viewer; the existing compact
  search field is extracted as `AppSearchField` and reused above the tree.
- **Not in scope:** editing, file watching, image preview, cross-restart
  persistence, runtime/Test Home starts, pushing any branch or tracker update.

## Gates

### G0 - Discovery and ownership

- [x] Read the owning contracts (`AGENTS.md`, `client/AGENTS.md`), Plan 308,
  task 804, review-804 notes, and every `right_panel/*` source and test.
- [x] Confirm the tab model, controller, Files viewer, sheet/dock frame, app bar
  and localization surfaces changed; read the existing tests that guarded them.

### G1 - One unified Files tab kind

- [x] Collapse the tab enum/factories so `files()` and `file(path)` share
  `RightPanelTabKind.files` with `filePath`; legacy identities preserve paths.
- [x] Add tree width/visibility/compact state to `RightPanelController` with
  minimum clamp, tab-switch survival, and restart/`clear()` reset.
- [x] Add `openFile` (new/front file tab) and `openFileInActiveTab` (replace
  active Files tab in place); keep Back closing only open-file tabs while
  another file tab remains.

### G2 - Wide Files tab

- [x] Rewrite `FilesTab` as the combined file-pane + tree column with the tree
  at the logical end, shared header bar (round 2), visible thin resize divider
  (140 minimum), active list-icon toggle, hint-only empty pane, and rounded
  filled `AppSearchField` search first above tree rows.
- [x] Name-only tree rows with mirrored chevrons and `FileExtensionIcon`
  aligned beside names in RTL; tab strip shows the file base name and library
  icon with the localized Files title for tree-only.
- [x] Thread `WorkspaceFileSource` through tree and viewer; `FileViewerTab`
  carries no header, toggle, refresh, or close X, and the shared header owns
  copy path, collapse all, tree toggle, refresh, and the narrow back control.

### G3 - Narrow and phone behavior

- [x] Single-column layout below 360 px and in the sheet: tree first, file
  opens over it, back returns to the tree and keeps the file.
- [x] Preserve sheet scroll offsets and tree expansion/scroll across file
  switches, tab switches, dismiss and rotation; avoid fixed-chrome overflow
  at the sheet's short transient height.

### G4 - Review 804 follow-ups

- [x] Reserve fixed toggle clearance in the app bar on phones/narrow windows
  and RTL macOS, with focused unit/widget assertions.
- [x] Hidden dock builds no tab body; opening animation keeps conversation and
  tab body unbuilt after the open frame.
- [x] Remove production-dead `RightPanelWidths.dockWidth` and update its tests.

### G5 - Tests, docs and local delivery

- [x] Widget tests for LTR/RTL wide layout, narrow/phone tree-first file-over-tree
  with back, legacy tab mapping, search filter/clear, hide/show tree, drag
  minimum, tab title/icon, same-tab open, session width/visibility.
- [x] Update all existing right panel, file tool, phone sheet, app bar and
  registry tests; add `AppSearchField` provider-picker regression pass.
- [x] Localize all new visible strings in `app_en.arb` and `app_ar.arb`;
  regenerate `gen-l10n`; analyzer clean; focused tests and client guards pass.
- [x] Update `client/AGENTS.md`, the owner page
  `docs/plans/done/308-right-panel.md`, and `docs/llms.txt`.
- [x] Archive this task to `docs/plans/tasks/done/808-files-tab.md`, run plan
  checks, and commit locally only.

### G6 - Round 2 review 808 repair

- [x] Blocking 1: one shared Files header bar above both wide columns (and
  narrow views), with LTR relative path, dim folders, bright basename, folders
  ellipsized first, and arrow-key/LTR text safety.
- [x] Blocking 2: copy path (feedback + disabled with no file), thin divider,
  collapse all (disabled with nothing open, keeps search), active-filled
  list-icon tree toggle, and refresh in logical order with localized Arabic and
  English tooltips and 48 px phone targets; refresh updates file and tree.
- [x] Blocking 3: tree toggle moved out of the viewer header and empty-pane
  strip into the shared bar end; narrow tree and file bars carry only their
  named controls.
- [x] Blocking 4: viewer header, close X, and refresh removed; only the tab
  strip close X remains.
- [x] Blocking 5: root-path row removed; rounded filled search first in the
  tree column; folder rows chevron+name only; file rows type-icon+name aligned
  beside the icon in RTL; collapsed chevron points left in RTL.
- [x] After-merge repair: a tree tap on a file another Files tab already holds
  fronts that tab instead of duplicating it; review round 2 keeps the search
  hint honest ("Filter files" / "تصفية الملفات") with no `?` shortcut, and
  relies on the chevron icon's own RTL mirroring instead of flipping it twice.
- **Blocked point 6 (workspace-wide search):** searching files inside folders
  never opened remains blocked. The Client exposes only slash-command search
  and the Agent-owned `search_glob` model tool; there is no Client-accessible
  workspace file search gateway command, and adding one or walking the whole
  tree would violate the no-new-command/no-whole-tree-walk constraint. Search
  therefore continues to filter loaded snapshots only and the limitation is
  documented in `client/AGENTS.md` and Plan 308.
- [x] Tests for blocking points 1–5 and the after-merge fixes in LTR and RTL,
  including the RTL icon-to-name gap measurement for tree and search-result
  rows, controller fronting coverage, and fresh-surface tests; proof PNGs
  inspected outside the repository (wide-en, wide-ar, wide-tree-hidden,
  phone-tree, phone-file).

## Acceptance criteria

- [x] Given the Files tab on a wide panel, when it is LTR or RTL, then one
  shared header bar spans both columns with the LTR relative path (dim folders,
  bright basename, folders elided first) and copy, divider, collapse, active
  list-icon tree toggle, and refresh at the end; the file and tree share the
  panel with the tree at the logical end (physical right in LTR, physical left
  in RTL), a visible thin divider between them, rounded filled search first in
  the tree column, chevron+name folder rows and type-icon+name file rows
  aligned beside their icon in RTL, and a resize handle that clamps at 140.
- [x] Given a tree-only Files tab, when it opens wide, then the file pane shows
  only a short localized select-file hint with no toggle strip; when a file is
  tapped, then the same tab shows that file beside the tree, the tab title
  becomes the file base name with its library icon, and the tab strip owns the
  single close X.
- [x] Given a file open in the conversation, when it opens from the
  conversation, then a new Files tab opens for it or an existing tab for the
  same path is fronted; when the tree is tapped, then only the active Files
  tab changes in place and the tab count stays the same.
- [x] Given the tree hide/show button, when toggled, then the tree column
  disappears and reappears while the open file remains; width and visibility
  survive tab switches and conversation switches, and a fresh controller after
  restart returns to 180 and visible.
- [x] Given a narrow docked panel, narrow window or phone sheet, when the Files
  tab is shown, then it is a single tree-first column, a file opens over the
  tree, and the back control returns to the tree with the file still in the
  tab.
- [x] Given legacy tree-only and per-file tab identities, when opened through
  the unified tab model, then both are the one `files` kind and the file tab
  keeps its file path.
- [x] Given phones/narrow windows, when the app bar renders, then its content
  reserves the fixed toggle's edge inset, target and gap; given RTL macOS its
  physical left reserves traffic lights plus toggle.
- [x] Given the dock closed or in the band where the sheet presents, when the
  dock lays out, then it builds no tab body; when the dock opens and animation
  frames run, then neither the conversation nor the tab body rebuilds.
- [x] Given `RightPanelWidths`, when inspected, then no production-dead
  `dockWidth` remains and the width tests cover the budget boundary and file
  tree dimensions.

## Definition of Done

- [x] `fvm flutter analyze` in `client/`: No issues found.
- [x] Focused right panel, file tool, app bar, keyboard and provider tests green
  with durations; client guards green.
- [x] `LC_ALL=en_US.UTF-8 ruby scripts/ci/check_plan_numbers.rb` and
  `ruby scripts/ci/check_done_gates.rb main` pass from the repository root.
- [x] Documentation updated in the same change; task archived in `done/`.
- [x] Local commit only; no push, no PR, no tracker, no runtime or Test Home.

## Verification

- Round 1: `fvm flutter gen-l10n` (client): generated localizations for the
  seven new en/ar files tree keys; `fvm flutter analyze` clean; 162 focused
  tests in 43s; 32 client guard tests in 7s; plan checks passed.
- Round 2 l10n: `fvm flutter gen-l10n` clean after adding
  `rightPanelFilesCopyPathTooltip`, `rightPanelFilesCollapseAllTooltip`, and
  updating refresh/search-hint copy in both locales.
- Round 2 analyzer: `fvm flutter analyze` (client) — No issues found (7.2s).
- Round 2 focused tests:
  `sanad-dev test -- test/widget/right_panel/files_tab_test.dart
  test/widget/right_panel/files_tab_review_test.dart
  test/widget/right_panel/file_viewer_tab_test.dart
  test/widget/right_panel/right_panel_sheet_test.dart
  test/unit/right_panel/right_panel_controller_test.dart
  test/unit/right_panel/right_panel_widths_test.dart
  test/widget/file_tool_open_panel_test.dart test/guards` — 125 tests passed,
  test duration 19.018s (runner wall 254.3s, queue wait 232.6s); LTR+RTL
  regression tests cover all repaired review points, the RTL icon-to-name gap
  for tree and search results, and tree-tap fronting.
- Round 2 proof pictures (outside repository, inspected against s_37):
  `wide-en`, `wide-ar`, `wide-tree-hidden`, `phone-tree`, `phone-file` rendered
  with the dark app theme, bundled Cairo family, Material Symbols, and real
  code; transient proof test and temporary mono font assets were removed from
  the tree before commit. The phone `Files` tab label in the picture came from
  the proof harness registry label, not product copy (production uses the
  localized `rightPanelFilesTabTitle`).
- Round 2 plan checks: `LC_ALL=en_US.UTF-8 ruby
  scripts/ci/check_plan_numbers.rb` and `ruby scripts/ci/check_done_gates.rb
  main` passed from the repository root.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | 6982859f-48cb-4025-9821-1326b7d332bf/deepseek-v4.1-flash (terminal) | 142.3 | 6.6 | resources or environment, rework round, unclassified | 2 attempts; cause retrying; route terminal-only; route terminal-only; resources or environment 0.3m; rework round 6.3m; unclassified 0.1m |
| reviewer r1 [review-808-files-tab] | 411a17e1-393e-4c59-b1fa-88575db044ed/deepseek-v4.1-flash (terminal) | 5.4 | 0.0 | - | route terminal-only |
| reviewer r1 [review-808-files-tab-r2] | 411a17e1-393e-4c59-b1fa-88575db044ed/deepseek-v4.1-flash (terminal) | 8.2 | 0.0 | - | route terminal-only |

Estimate vs actual: time 210m vs 157.8m wall; lines 950 vs 3037; weight 5 vs -; review rounds 2
