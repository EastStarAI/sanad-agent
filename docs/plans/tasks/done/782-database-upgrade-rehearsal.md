---
base_branch: main
merge_into: main
size: M
weight: 3
estimate_lines: 700
estimate_time: 90m
estimate_rationale: "One new agent tool plus its CLI test suite, one damaged legacy fixture helper and open test, three skill rules, bundled-skill regeneration, and database-schema documentation; weight 3 for the read-only copy and the exit-code contract."
---

# Task 782 — Rehearse every database upgrade on a copy (card 450)

## Goal

One command in `agent/tool/` rehearses every agent-state database upgrade on a private read-only copy of an old real database: it copies the database in one step, opens the copy twice through `AgentStateDatabase.externalFile`, and prints whether each open was opened or refused, both open durations, and every table's before/after row counts with differences marked, exiting non-zero when an open is refused or rows were lost.

## Locked Decisions and Scope

1. **Command:** `fvm dart run tool/database_upgrade_rehearsal.dart <database-path> [--target <copy-path>] [--keep]` from `agent/`. The database path is positional and required; a missing path is refused (exit 2).
2. **Read-only copy:** the source is opened with SQLite `OpenMode.readOnly` (no `PRAGMA query_only`, because SQLite refuses `VACUUM INTO` from a `query_only` connection with `SQLITE_READONLY`) and copied in one step with `VACUUM INTO`. The source is never written: no schema change, no WAL switch, no pragma that writes.
3. **Target safety:** the default copy path is a private folder under `TMPDIR` (mode 0700) with a random name and `state.db` inside it. An explicit `--target` must not already exist; the command refuses an existing target before copying. The copy (file and SQLite sidecars) and its private folder are deleted after the report unless `--keep` is passed.
4. **Two real opens:** the copy is opened twice through `AgentStateDatabase.externalFile`, exactly the migration harness production upgrades use. The first open runs the migrations; the second proves the migrated copy reopens. Both runs are reported with their own duration and result, even when the first one refuses.
5. **Refusal cause:** printed with no row content and no bound statement parameters: a `SqliteException` is reported as `SqliteException(<code>): <message>`, other known errors by their safe message, and unknown errors by type only. Single line, bounded length.
6. **Table counts:** before counts are read from the freshly copied, not-yet-migrated copy (the same snapshot the upgrade starts from, immune to writes on a live source); after counts are read from the copy after both opens. The report lists every table in the union with its before/after count and marks changes (`+N`, `-N`), new tables (`new`) and missing tables (`missing`). Any table whose count decreases, or disappears with rows, is reported as `ROWS LOST`.
7. **Exit codes:** `0` both opens succeeded and no rows were lost; `1` an open was refused or rows were lost; `2` usage/input refusal (missing path, unknown option, missing source, existing target, copy failure).
8. **Tests first:** a CLI test suite creates a clean old fixture copy, a refused old fixture copy, and checks source bytes are unchanged (SHA-256 before/after), missing-path refusal, existing-target refusal, private folder mode 0700, cleanup and `--keep`.
9. **Damaged legacy fixture:** a helper adds an orphan message and an orphan attachment to the existing `legacy_pre_attachments_v2` fixture, with one test that opens it. Migrations are not changed. If the open exposes a refusal, the test is skipped with that exact reason and the reason is listed in the report.
10. **Out of scope:** changing any migration or production schema code, starting any runtime/environment/app copy, reading or opening `~/.sanad` or any real/Test Home, push, pull request, tracker update, attribution lines.
11. **Skill rules (1-2 lines each):** `sanad-pull-request-review` blocks a diff touching database schema or a migration under `agent/lib/evolution/db` until the rehearsal ran on a real old database or the report says it is still owed; `sanad-tester` names how to run the command and that owner data is private and no row content may appear in reports; `sanad-agentic-developer` requires the writer to name the rehearsal as owed in the report when it did not run.

## Gates

### G0 — Task plan
- [x] Confirm plan number 782 is free (`check_plan_numbers.rb` exit 0); write `docs/plans/tasks/782-database-upgrade-rehearsal.md`.

### G1 — Red tests first
- [x] `agent/test/tool/database_upgrade_rehearsal_test.dart`: missing path refuses; clean old fixture opens twice, reports both durations, marks count differences, source bytes unchanged, copies deleted unless `--keep`; existing target refused; private folder is mode 0700 under TMPDIR; refused old fixture prints a sanitized cause and exits non-zero.
- [x] Red run before the tool existed: all six CLI tests failed with `dart compile kernel failed: ".../agent/tool/database_upgrade_rehearsal.dart" file not found`.
- [x] Shared damaged legacy fixture helper (`agent/test/support/damaged_legacy_state_fixture.dart`) and one test that opens it; run unskipped first: `test/evolution/agent_state_schema_snapshot_test.dart` failed with `SqliteException(787): while executing, FOREIGN KEY constraint failed, constraint failed (code 787)` in `AttachmentsSchema._migrateUserAttachmentsV2`; the test is now skipped with that exact reason.

### G2 — Command implementation
- [x] `agent/tool/database_upgrade_rehearsal.dart`: positional path, read-only `VACUUM INTO`, private 0700 folder under `TMPDIR`, existing-target refusal, two `AgentStateDatabase.externalFile` opens with durations, sanitized causes, before/after table counts, row-loss marking, exit codes, `--keep` cleanup.

### G3 — Skills and documentation
- [x] Add the rule to `sanad-pull-request-review`, `sanad-tester`, and `sanad-agentic-developer` skills.
- [x] Regenerate bundled skills and verify `--check` (`8 skills, 83 files, a7db6e98f95fa8219cadba409d6ac4817830b58a287ae312fc8adda7736e2323`, exit 0; no generated diff because these three skills are not in `agent/bundled_skills.json`).
- [x] Update `agent/lib/evolution/db/AGENTS.md`, `docs/technical/agent_database_schema.md` (§11), and `docs/llms.txt`.

### G4 — Verification and delivery
- [x] Focused tests with durations recorded: `test/tool/database_upgrade_rehearsal_test.dart` 6 passed in `39811ms`; `test/evolution/agent_state_schema_snapshot_test.dart` 12 passed, 1 skipped in `4649ms`; `fvm dart analyze` in `agent/` printed `No issues found!`; `test/guards` 43 passed in `14551ms`.
- [x] Landing checks: `LC_ALL=en_US.UTF-8 ruby scripts/ci/check_plan_numbers.rb` exit 0 and `ruby scripts/ci/check_done_gates.rb main` exit 0.
- [x] Move the task file to `docs/plans/tasks/done/` with every checkbox ticked, commit locally (no push, no PR, no attribution lines), and write the bounded report.

## Acceptance Criteria

- [x] Running the command with no path refuses on stderr with a usage line and exit code 2, without creating any file.
- [x] Running the command on a clean old fixture opens the copy twice through `AgentStateDatabase.externalFile`, prints `opened` plus both durations in milliseconds, and exits 0.
- [x] The report lists every table with before and after counts and marks differences; a table that loses rows is marked `ROWS LOST` and the command exits non-zero.
- [x] The source database file's SHA-256 is identical before and after the run, including when the open is refused.
- [x] An existing target file is refused before copying and its bytes are unchanged.
- [x] The private copy folder under `TMPDIR` has mode 0700; the copy is deleted after the run unless `--keep`, and kept with `--keep`.
- [x] A refused open prints `refused` with a short single-line cause that contains no row content and exits non-zero.
- [x] The damaged legacy fixture (orphan message + orphan attachment on the existing `legacy_pre_attachments_v2` fixture) has one open test; it exposed the refusal above, is skipped with that exact reason, and the reason is in the report.
- [x] The three skills carry their 1-2 line rules; bundled skills regenerate cleanly; `agent/lib/evolution/db/AGENTS.md`, `docs/technical/agent_database_schema.md`, and `docs/llms.txt` are updated.
- [x] Focused tests pass with recorded durations, `fvm dart analyze` is clean in `agent/`, `test/guards` passes, and both landing checks exit 0.

## Definition of Done

- [x] All gates ticked and committed in order.
- [x] Focused test durations recorded; analyzer clean; guards and landing checks green.
- [x] Skill docs updated and bundled skills regenerated and checked.
- [x] Task archived under `docs/plans/tasks/done/`, `docs/llms.txt` updated, local commit only (no push, no PR, no tracker, no attribution lines).
- [x] Report written at the coordinator's report path with loaded skills, commands, durations, skipped-test reason, and what only a live run can prove.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | 6982859f-48cb-4025-9821-1326b7d332bf/subq-savant-1.5 (terminal) | 33.4 | 0.0 | - | route terminal-only |
| reviewer r1 [review-782-database-upgrade-rehearsal-r1b] | 6982859f-48cb-4025-9821-1326b7d332bf/deepseek-v4.1-flash (terminal) | 16.6 | 0.3 | unclassified | route terminal-only |

Estimate vs actual: time 90m vs 73.4m wall; lines 700 vs 1232; weight 3 vs -; review rounds 1
