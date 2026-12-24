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
- **Wide layout.** The file pane takes the remaining width and the tree holds
  its own resizable column at the logical end (right in LTR, left in RTL).
  The tree has a search field above it, name-only rows with `FileExtensionIcon`
  and folder glyphs, a resize handle with a 140 px floor and no own ceiling
  (the panel width is the ceiling), a hide/show toggle in the file header,
  and the tree is hidden or shown without losing the open file. The open file
  header title is the file name from the shared icon library and icon; the
  tab strip uses the base name plus the same library icon, and a tree-only
  tab uses the localized Files title.
- **One tab, one file.** A tree tap replaces the active Files tab in place
  (`openFileInActiveTab`) and never adds a tab. Opening a file from a
  conversation adds a new Files tab for it or fronts the existing file tab
  for that exact path (`openFile`).
- **Narrow and phone.** At panel width below 360 px, or inside the sheet, the
  Files tab is one column: the tree first (with the short select-file hint
  when no file is open), and a file opens over the tree; the header back
  button returns to the tree and keeps the file in the tab. The docked and
  sheet tab bodies are keyed by tab kind so changing the file inside one
  Files tab stabilizes the tab state.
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
  at the logical end, resize handle (140 minimum), hide/show toggle, tree-only
  hint, and `AppSearchField` search above tree rows.
- [x] Name-only tree rows with `FileExtensionIcon`; tab strip shows the file
  base name and library icon with the localized Files title for tree-only.
- [x] Thread `WorkspaceFileSource` through tree and viewer, and update
  `FileViewerTab` to accept the leading toggle control.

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

## Acceptance criteria

- [x] Given the Files tab on a wide panel, when it is LTR or RTL, then the
  file and tree share the panel with the tree at the logical end (physical
  right in LTR, physical left in RTL), a search field above the tree, name-only
  rows using `FileExtensionIcon`, and a resize handle that clamps at 140.
- [x] Given a tree-only Files tab, when it opens, then it shows the tree and a
  short localized select-file hint; when a file is tapped, then the same tab
  shows that file beside the tree and the tab title becomes the file base name
  with its library icon.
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

- `fvm flutter gen-l10n` (client): generated localizations for the seven new
  en/ar files tree keys.
- `fvm flutter analyze` (client): No issues found (run in 8.8s).
- `sanad-dev test -- test/unit/right_panel test/widget/right_panel
  test/widget/file_tool_open_panel_test.dart
  test/widget/conversation_app_bar_test.dart
  test/widget/home_keyboard_dismiss_wiring_test.dart
  test/features/provider_setup/widgets/provider_picker_view_test.dart`:
  162 tests passed in 43s (runner wall 52.1s, queue wait 6.3s).
- `sanad-dev test -- test/guards` (client): 32 guard tests passed in 7s
  (runner wall 14.3s, queue wait 0.1s).
- `LC_ALL=en_US.UTF-8 ruby scripts/ci/check_plan_numbers.rb`,
  `ruby scripts/ci/check_done_gates.rb main`: passed from the root.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | deepseek-v4.1-flash (writer) | - | - | - | filled by coordinator at landing |

Estimate vs actual: pending coordinator landing record.
