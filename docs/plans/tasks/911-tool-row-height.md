---
title: "911: Tool row height and duration width"
description: "Restore the pre-unified tool row height and let the duration take only its own width at the row end (Card 573)."
status: in_progress
current_gate: "G3"
base_branch: main
merge_into: main
size: S
weight: 2
estimate_lines: 120
estimate_time: 40m
estimate_rationale: "S by one shared row widget and its docs; weight 2 by the two surfaces and the widget tests that pin them."
---

# 911 — Tool row height and duration width

## Goal

A tool row is as tall as it was before the unified cards work, and the duration
takes only its own text width at the row's end so the title gets the rest, in the
conversation and in the Background tasks list alike.

## Locked decisions and scope

- Measured at `508efec5b` (one settled tool row, alone and in a group, desktop and
  mobile platform): 28 px at text scale 1; 29 px at text scale 1.3 with a
  duration, because the 11.5 px duration line is taller than the 20 px chevron.
  `main` before this task: 48 px everywhere.
- The row keeps `main`'s order, icons, texts and keys. The 4 px vertical header
  padding returns; the fixed 48 px box and the oversized hit box are removed.
- Controls keep their wide horizontal targets (48/44 phone, 28/26 desktop) and
  fill the row's content height; no control makes a row taller or reaches into
  the neighbouring rows.
- The duration is last, end-aligned, at its own width plus a 6 px gap; a row
  without a duration reserves nothing; long durations are never clipped.
- Review decision (913): while a time ticks, its text keeps at least the width
  of the same text with two-digit seconds and minutes (tabular figures, text
  unchanged), so `1m 9s` takes the width of `1m 10s`; a settled duration keeps
  exactly its own width; the one step where a new unit appears (`59s` to
  `1m 0s`, `59m` to `1h`) is accepted; never a fixed column again.
- Background tasks list rows use the same shared row and the same heights.

## Gates

### G0 — Measure
- [x] Measure `508efec5b` conversation header (alone/group, desktop/mobile, scale 1/1.3).
- [x] Measure `main` before the change (48 px, 62 px duration column, 7.5/9.9 px inner end gap).

### G1 — Implement
- [x] `ToolRowLayout`: intrinsic height, controls stretched to the content height, no fixed duration column, gap only when a duration exists.
- [x] `EventTile` header: 4 px vertical padding, no fixed box.
- [x] Controls and Background tasks stop/mark: width-only constraints, no overflow.
- [x] Remove `_OverflowHitBox` and the 26/48 metrics.

### G2 — Verify and document
- [x] Widget test pins the row height (28 at scale 1, 29 at 1.3; Send/Stop add none).
- [x] Widget test pins the 440 px phone end gap and the title width the duration does not use.
- [x] Existing tests corrected (touch target heights, duration end alignment, background row taps).
- [x] `fvm flutter analyze` clean; affected suites and client guards pass.
- [x] `docs/technical/background_tools_runtime.md` and the presentation `AGENTS.md` corrected; the 883 task file stays as history.

### G3 — Review repair
- [x] Blocking finding: a tick that gained a digit moved the ellipsis, chevron and controls (360 px, bundled Cairo, EN and AR).
- [x] `RunningDurationText` reserves the two-digit minutes/seconds width while ticking, end-aligned; a settled sub-second row reserves nothing.
- [x] Cairo-font widget test pins `9s` to `10s` and `1m 9s` to `1m 10s` in EN and AR (red before, green after).
- [x] The reviewer's repair `f9827a24` is kept.

## Acceptance Criteria

- [x] Given a settled tool row, when it renders at text scale 1, then its height is 28 px on desktop and mobile, alone and in a group.
- [x] Given a row with Send, Stop or the background mark, then it is no taller than a plain row.
- [x] Given a 440 px wide phone, then the duration's end edge is the row's end edge (12 px from the screen edge) and the title owns every other pixel.
- [x] Given no duration, then nothing is reserved at the row's end.
- [x] Given a ticking duration, when it gains a digit within the same unit, then the title, chevron and controls do not move (EN and AR).
- [x] Given the Background tasks list, then its row is 28 px at scale 1.

## Definition of Done

- [x] Analyzer, focused tests and client guards pass.
- [x] Owning docs updated in the same change.
- [x] Committed locally without attribution lines; no push.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | 6982859f-48cb-4025-9821-1326b7d332bf/subq-savant-1.4 (terminal) | 26.7 | 7.0 | rework round | 2 attempts; route terminal-only |
| reviewer r1 [review-913-tool-row-height] | 72a58d55-61e8-427d-b780-bb1a6d9fbf11/gpt-6.2-sol (terminal) | 6.1 | 0.0 | - | route terminal-only |
| reviewer r1 [review-915-tool-row-height-r2] | 72a58d55-61e8-427d-b780-bb1a6d9fbf11/gpt-6.2-sol (terminal) | 3.6 | 0.0 | - | route terminal-only |
| live | 6982859f-48cb-4025-9821-1326b7d332bf/subq-savant-1.5 (terminal) | 24.7 | 0.0 | - | route terminal-only |

Estimate vs actual: time 40m vs 48.2m wall; lines 120 vs 617; weight 2 vs -; review rounds 2
