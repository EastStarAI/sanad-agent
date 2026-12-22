---
title: "Task 142 T22d — macOS available memory for test admission"
description: "Make the T22b1 capacity model use the macOS kernel's reclaimable-aware available-memory figure instead of a free+inactive-only probe, keep the pressure level as a separate veto, document the proportional reserve, and reproduce queue jobs 38/40 with recorded fixtures."
status: done
base_branch: plan/142-agentic-workflow
merge_into: plan/142-agentic-workflow
size: M
weight: 3
estimate_lines: 140
estimate_time: "1h"
estimate_rationale: "M by one probe change plus its documented source and four focused tests; weight 3 because an over-admitted Mac swaps under the suite, while the pressure veto and the proportional reserve keep the blast radius bounded."
---

# Task 142 T22d — macOS available memory for test admission

## Goal

On macOS, test admission reads the memory the OS actually considers reclaimable instead of only
`Pages free` + `Pages inactive`, so a normally loaded 16 GiB Mac is not refused with
`no-capacity:agent` while the OS reports roughly 40 % of memory free. The memory-pressure level
stays a separate veto, and the reserve keeps its proportional formula.

## Locked decisions and scope

- **Recorded defect.** Queue jobs 38 and 40 were refused at admission on a 16 GiB Mac
  (`.git/sanad-test-queue/logs/38.log`, `40.log`). Job 38:
  `admission waiting cpu=7 memory=34714419 memory_reserve=3435973837 ... wait="capacity-unavailable: memory-pressure-2"`.
  Job 40: `admission waiting cpu=6 memory=792048435 memory_reserve=3435973837 ... wait="no-capacity:agent"`.
  Job 39 was granted one Agent run at `memory=1701933875`.
- **The reserve is not a fixed 3.4 GB.** `memory_reserve=3435973837` is exactly
  `ceil(0.20 × 16 GiB)` from `max(2 GiB, 20 % of total)`: the formula is already proportional. It is
  documented as such rather than changed, and the refusal is not explained by it alone once the
  available figure is the kernel's.
- **Exact cause.** The macOS probe reports `(Pages free + Pages inactive) × page size` only. The
  kernel's reclaimable-aware available figure, behind `kern.memorystatus_level` (what
  `memory_pressure` prints), is `active + inactive + free + speculative` pages
  (XNU `osfmk/vm/vm_page.h` `AVAILABLE_NON_COMPRESSED_MEMORY`, applied by
  `osfmk/vm/vm_pageout.c` `vm_pressure_response`). The probe therefore discarded active and
  speculative pages and the kernel's own figure.
- **Fix shape.** macOS available memory is
  `max(validated free + inactive floor, kern.memorystatus_level % × hw.memsize)`. The level is an
  integer percentage refreshed by pageout activity, so the byte-precise floor is kept; a missing or
  malformed level falls back to the floor, never to zero or a guess.
- **Pressure stays a guard.** `kern.memorystatus_vm_pressure_level` 2 or 4 still vetoes admission
  with its own `memory-pressure-<level>` reason; it is not folded into the available figure.
- **No other model change.** Cost table, tester concurrency, the decision formula, reservations and
  the wait/retry policy are unchanged.
- Local mode: never run `gh`, never push to `origin`; back up this branch to `gitlab` after each
  gate.

## Gates

### G0 — Task record
- [x] Confirm `docs/plans/tasks/670-t22d-macos-available-memory.md` is free with `ruby scripts/ci/check_plan_numbers.rb`.
- [x] Write and commit this task file.

### G1 — Cause, fix and tests
- [x] `developer_test_admission.dart` documents the macOS source of the available figure with file:line and combines the kernel level with the validated floor: `macOsAvailableMemoryBytes` cites XNU `osfmk/vm/vm_page.h` `AVAILABLE_NON_COMPRESSED_MEMORY` and `osfmk/vm/vm_pageout.c` `vm_pressure_response`.
- [x] `readTestQueueSystemCapacity` reads `kern.memorystatus_level`; a missing level is not a capacity problem because the floor remains a valid reading.
- [x] Focused tests reproduce job 40 (free+inactive refused, kernel figure admits an Agent run) and job 38 (pressure veto remains the only reason at the recorded level), with the recorded vm_stat/memory_pressure values documented in the fixture.
- [x] A test pins the proportional reserve: 16 GiB → 3,435,973,837 bytes, 8 GiB → the 2 GiB floor.
- [x] Red-before evidence: the new tests failed analysis with eight undefined-function errors before the probe existed; the recorded floor-only assertion also reproduces `no-capacity:agent`.

### G2 — Documentation and verification
- [x] `scripts/sanad_dev/AGENTS.md` capacity law states the new macOS figure and its source.
- [x] `docs/qa_maintenance/local_test_queue_qa.md` records the cause, the fixtures and the reserve arithmetic.
- [x] Focused tests pass through `sanad-dev test` (41 tests); `fvm dart analyze` is clean; `ruby scripts/ci/check_plan_numbers.rb` and `git diff --check` pass.
- [x] Merge the latest `plan/142-agentic-workflow`, move this file to `docs/plans/tasks/done/`, update `docs/llms.txt`, and back up the branch to `gitlab`.

## Acceptance Criteria
- [-] Given the recorded job 40 reading (`memory=792048435`, `memory_reserve=3435973837`, `memory_pressure` 38 %), when admission samples, then one Agent run is granted.
- [-] Given the recorded job 38 pressure level 2, when admission samples, then it is denied with `memory-pressure-2` and not with a memory-exhausted reason.
- [-] Given a malformed or absent `kern.memorystatus_level`, when the probe runs, then the validated free+inactive floor is used.
- [-] Given 16 GiB total, when the reserve is computed, then it is 3,435,973,837 bytes (the log's 3.4 GB), and 8 GiB total keeps the 2 GiB floor.

## Definition of Done
- [x] Analyzer and focused tests pass; no new warning.
- [x] Owning contracts updated in the same change.
- [x] Task plan moved to `docs/plans/tasks/done/` and `docs/llms.txt` updated.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---|---|---|---|

Estimate vs actual: time -; lines -; weight -; review rounds -

> Archived before the closed-gates guard. Items marked `[-]` were not ticked when this file was
> archived; the mark records that, not that they were done.
