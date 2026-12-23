---
base_branch: main
merge_into: main
size: S
weight: 2
estimate_lines: 70
estimate_time: 45m
estimate_rationale: "One scoped check in the existing rebuild, two migration tests, one doc page."
---

# 781 - Compaction migration survives orphan rows

## Goal
A legacy database whose compaction status CHECK predates `cancelled` opens again even when it holds old orphan rows, and the rebuild verifies only the table it can break instead of the whole database (card 449).

## Locked decisions and scope
- Measured read-only on a real database: 171 message rows point at deleted sessions, the whole-database `PRAGMA foreign_key_check` refused the upgrade at every start, and it cost 5 s on a 5 GB database while the one-table check cost 0 s.
- The rebuild verifies only what it can break: `PRAGMA foreign_key_check(session_compaction_operations)`. No table in the schema references it today, so no dependent-table check is added.
- A row already orphaned inside the rebuilt table is an old defect: it is copied unchanged, and only a violation the rebuild added fails the start (before/after comparison keyed by `compaction_id`).
- No other migration in `agent/lib/evolution/db` runs a whole-database check; `foreign_key_check` appears only in `compaction_schema.dart`.
- Scope: `agent/lib/evolution/db/schema/compaction_schema.dart`, its migration tests in `agent/test/evolution/compaction_boundary_repository_test.dart`, and `docs/technical/context_compaction.md`. No Client change, no Home access.

## Gates

### G0 - Red, fix, verify
- [x] Red first: a legacy compaction table plus one orphan message failed the open at `compaction_schema.dart:274` (`Bad state: session_compaction_operations rebuild violates a foreign key`); with the fix the same test opens, widens the CHECK, keeps every operation row and leaves the orphan message untouched.
- [x] An operation row orphaned before the upgrade still opens and is kept; the scoped check sees it before and after.
- [x] Focused `cancelled status CHECK migration` group passes with durations (6 tests, 2.1 s wall); the full owning file passes (49 tests, 5.1 s); `fvm dart analyze` reports no issues; `test/guards` passes (43 tests, 13 s).
- [x] `docs/technical/context_compaction.md` and `docs/llms.txt` updated; this file moved to `docs/plans/tasks/done/`.

## Definition of Done
- [x] One local commit; no push, no PR, no tracker, no attribution line.
- [x] Landing guards from the root: `ruby scripts/ci/check_plan_numbers.rb` and `ruby scripts/ci/check_done_gates.rb main`.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|

Estimate vs actual: time -; lines -; weight -; review rounds -
