---
title: "724: file tabs and the file viewer"
status: "in_progress"
current_gate: "G6"
remaining_estimate: "G4 device profile"
priority: "normal"
parent_plan: "../308-right-panel.md"
depends_on: "722, 723"
base_branch: "plan/308-right-panel"
merge_into: "plan/308-right-panel"
size: M
weight: 5
estimate_time: "5h"
estimate_lines: 340
estimate_rationale: "M by files; weight 5 because it renders untrusted remote content in several formats, pages it, and must stay usable on a low-end phone near the caps."
---

# 724 - File tabs and the file viewer

## Goal

The real viewer behind the placeholder: one file per tab, rendered safely, paged
without reprocessing, and explicit about everything that is not simple text.

## Locked decisions and scope

- One tab per workspace-relative path; each tab keeps its scroll state across
  activation switches.
- Markdown through the existing renderer in safe mode: no automatic images,
  network or local resource loads. Highlighted code only for small
  known-language inputs; large code/Markdown uses lazy plain rows.
- Load one page at a time, append once without reprocessing earlier pages,
  preserve scroll, drop stale replies, stop at a named cumulative display cap.
- States: loading, empty, binary/image (name + size), truncated with "load
  more", outside workspace, missing, unsupported Agent, error with retry.
- Refresh re-reads from zero.
- The sheet keeps its vertical drag/scroll; code scrolls horizontally and stays
  LTR; paths LTR.
- Header: icon, file name, path, close.

## Reference map at head (repository-relative)

- `client/lib/features/conversations/presentation/widgets/tools/file_tool_tile.dart:261,333-350,367,369,421,485-493`.
- `client/lib/features/conversations/presentation/widgets/app_markdown_renderer.dart:21,77-89`.
- `client/lib/features/conversations/presentation/widgets/tools/code_highlighting.dart:18,38-65,73-108`.
- `client/lib/features/conversations/domain/models/workspace_file_content.dart` (723).
- `client/lib/features/right_panel/right_panel_controller.dart` (721), `tabs/files_tab.dart` (722).

## Gates

### G1 - Shared code view
- [x] **Red:** the tool row and the viewer render the same code block for the same input; line numbers, horizontal scroll and selection.
- [x] **Implement:** extract `CodeContentView`; both call sites use it.
- [x] **Green:** widget test for both call sites.
- [x] **Commit:** `refactor(724): share the code content view`.

### G2 - Viewer states
- [x] **Red:** each state renders its own widget and no state leaks another's actions; a stale reply is ignored; "load more" appends once.
- [x] **Implement:** the viewer tab.
- [x] **Green:** state tests with a fake transport.
- [x] **Commit:** `feat(724): render file contents`.

### G3 - Tabs and refresh
- [x] **Red:** opening the same path twice activates one tab; refresh replaces content; closing the last tab removes the strip.
- [x] **Implement:** tab wiring.
- [x] **Green:** controller + widget test.
- [x] **Commit:** `feat(724): manage file tabs`.

### G4 - Performance profile
- [ ] Profile opening, paging and scrolling near the caps on a low-end phone and a fast host; record frame misses, CPU and peak memory. No smoothness claim before the numbers. (Open: requires a real device.)
- [x] If a cap is too high, lower the display cap or make rows lazier. (Lazy `ListView.builder` rows, 24k highlighted code cap, 32k Markdown cap, 200k cumulative display cap, 200 lines/page in `file_content_view.dart`.)
- [x] **Commit:** `perf(724): profile the viewer near the caps` (docs only: recorded the cap choices; no device measurement was made, G4 stays open).

### G5 - Phone and RTL
- [x] **Red:** at 390x844 the viewer opens full height, a 200-char line scrolls horizontally without overflow, Arabic Markdown is RTL, code and paths are LTR, and tab switching keeps scroll.
- [x] **Implement:** phone sizing.
- [x] **Green:** phone-width test.
- [x] **Commit:** `feat(724): fit the viewer on a phone`.

### G6 - Verification and archive
- [ ] `fvm flutter analyze`, focused tests, archive with timing and UI evidence. (Analyze, focused tests and guards passed; archive waits on G4 real-device profiling and UI evidence.)
- [x] **Commit:** `docs(724): archive the task` (docs only: recorded the open gates; the task stays in docs/plans/tasks until G4 closes).

## Acceptance criteria

- [x] Every non-text case is a visible state, not a crash or a blank tab.
- [x] One renderer per format, shared with the tool row.
- [ ] Paging is measured, not assumed smooth. (Open: requires a real device.)
- [x] Phone-width test at 390x844 passes.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | gemini-helium-high (terminal) | 6.5 | 0.0 | - | route terminal-only |
| reviewer r1 [review-724-file-viewer] | 6982859f-48cb-4025-9821-1326b7d332bf/deepseek-v4.1-flash (terminal) | 6.8 | 2.0 | provider limit or slowness, unclassified | cause retrying; cause retrying; cause retrying; route terminal-only; provider limit or slowness 1m; unclassified 1m |

Estimate vs actual: time 300m vs 18.9m wall; lines 340 vs 1623; weight 5 vs -; review rounds 1
