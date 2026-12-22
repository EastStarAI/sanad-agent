---
title: "Task 142-T29: Estimation and timing"
status: "done"
current_gate: "complete"
remaining_estimate: "0%"
base_branch: "plan/142-agentic-workflow"
merge_into: "plan/142-agentic-workflow"
size: L
weight: 8
estimate_time: 4h30m
estimate_lines: 650
estimate_rationale: "L: one new supervisor-skill script plus its Node test suite, three skill documents (agentic developer, Planner, a one-line landing pointer in the Coordinator), the generated bundled-skill data and a task record. Weight 8: real uncertainty in the run-record schema (attempts, continuations, routes vary across run versions) and in test-queue association, risk of mis-reporting timing figures that later drive estimation, roles needed writer plus independent reviewer, and fixtures as the main test cost. The 8 triggers the split-or-plan rule; this task is already one task of plan 142, so the plan branch is its container."
---

# Task 142-T29: Estimation and timing

## Goal

A developer can read one task's per-role timing table (model, active and waiting
minutes, mapped wait reason) from records that already exist on the machine, and a
calibration report turns finished task files into per-weight medians and spread. The
task-file template, the Planner's estimation step and the anchor tasks make the same
fields part of every new task, so size, weight and duration become predictable from a
task description alone.

## Locked decisions and scope

- Plan 142: D22 (a size estimate is a signal, never a cap), D33 (owner language for
  owner-facing text; agent-facing detail English; no fixed language in skills), D42
  (both roles follow the mode line; local-mode equivalents), D43 (per-role timing
  table with a fixed wait-reason list, filled by the coordinator at landing from
  supervisor run records and test-queue job records), D44 (size class, weight on
  1/2/3/5/8/13, expected time and rationale before work, frozen first estimate,
  separate re-estimate, anchor tasks, weight 8+ splits or becomes a plan, weight is
  not priority, periodic calibration report; tracker fields `Size` and `Points`).
- The T29 row of `docs/plans/142-agentic-workflow.md` is settled by the owner; this
  file does not re-decide it.
- In scope: one read-only timing command with a calibration mode, the task-file
  template fields, the Planner estimation step with the anchors, and the calibration
  report.
- Out of scope: a tracker integration for the timing table (tracker mode only maps
  fields through the existing intents), a live dashboard, and changing the supervisor
  or the test queue themselves. Any extra becomes a "Follow-ups" line.

### Command home

The command lives at `.agents/skills/delegate-task-supervisor/scripts/timing-report.mjs`
with its test at `test/timing_report_test.mjs`, not in the `sanad-dev` Dart CLI:

- The run-record schema it reads (`manifest.json` task attempts and routes,
  `events.jsonl` transitions, `tasks.json` specs, per-attempt `result.json`) is owned
  and documented by the `delegate-task-supervisor` skill, so the reader sits beside
  the schema owner and moves with it.
- The skill already ships a CI-run Node test suite (`node --test test/*_test.mjs`,
  the `Supervisor skill tests` job), so synthetic-record fixtures and regression
  tests need no new harness or rebuilt CLI binary.
- The test-queue records are plain read-only JSON under
  `<git-common-dir>/sanad-test-queue/`, so the script reads them without the
  `sanad-dev` runtime; `sanad-dev` stays focused on runtime control.
- It is a coordinator/developer reporting tool for delegation runs, used where the
  timing table is recorded, and it adds no public product CLI surface.

### Timing-table format (D43)

One Markdown table per task file, in a `## Timing` section:

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---|---|---|---|

- One row per role: study, critic, writer, each review round, test queue. Other
  role prefixes found in a run keep their own row.
- Active minutes are attempt windows (running to terminal); waiting minutes are the
  gaps outside them.
- Wait reason comes only from the fixed list: provider limit or slowness, seat wait,
  test-queue wait, owner decision, resources or environment, rework round; a gap that
  cannot be mapped is `unclassified`, never guessed.
- After the table one line: `Estimate vs actual: time <est> vs <actual>; lines <est>
  vs <actual>; weight <est> vs <actual>; review rounds <n>`.

### Estimation fields (D44)

Frontmatter of every task file: `size` (`S`, `M`, `L`), `weight` (1, 2, 3, 5, 8, 13),
`estimate_time`, `estimate_lines`, `estimate_rationale`; the first estimate is frozen
and a later change is `reestimate_time` plus `reestimate_reason`. A weight of 8 or
more splits the task or makes it a plan. Weight is effort, complexity, uncertainty
and risk, never priority or rank. In tracker mode the same values live in the card's
`Size` and `Points` fields; in local mode in the task file (D42 mapping).

## Gates

### G0 — Discovery and contract (20m)

- [-] Read D22, D33, D42, D43, D44 and the T29 row; they are settled, so re-decide nothing.
- [-] Read the supervisor run-record schema (manifest, tasks, events, attempts,
      result) and the test-queue job schema; record the command home above.
- [-] Record the timing-table format and the wait-reason mapping in this file.
- [-] Commit this task file and back up the branch to `gitlab`.

### G1 — Timing command for one task (30m)

- [x] `timing-report.mjs task --run <run-dir> --task <id> [--task <id>...]` reads only
      existing records and prints the D43 Markdown table.
- [x] Role rows from task ids (writer, each review round, study, critic, test queue),
      model from the recorded route or result, active from attempt windows, waiting
      from seat waits, rework gaps, retry/limit gaps and attention waits.
      - R2: model now comes only from attempt-scoped evidence (in-attempt `route_changed` notices and the attempt's own result); the task-level snapshot and args are never read as actual, terminal-only evidence is labelled, and an attempt with no evidence is `unknown`.
      - R3: route identity normalises the producer's `providerInstanceId`/`provider_instance_id` (legacy `provider` stays a fallback), so a same-model provider-instance switch stays two labels; a review round whose route differs from the previous round is named in Markdown and flagged as `routeChanged`/`routeChange` in JSON, while an evidence-label difference alone (`terminal` vs observed) is never a route change.
- [x] Unknown gaps are `unclassified`; a task with no records is reported, not invented.
      - R2: an unknown wait is never relabeled by the next event, `resuming` closes a wait, generic `timeout` is not a provider cause, a seat wait needs this attempt's own queue entry, and an unexplained inter-attempt gap is reported as `unclassified`, not dropped.
      - R3: a queued launch retry (`daemon_unavailable`/`launchRetryAt`/`launch_retry`) is not seat evidence and is kept as `unclassified`; the journal `running` record and the manifest `startedAt` are correlated with a tolerance instead of exact equality; a rejected initial queued interval still becomes an `unclassified` wait.
- [x] Estimate versus actual (time, lines, weight) from an optional task file and the
      review-round count.
- [x] Focused tests from synthetic run records.

### G2 — Test queue and calibration (25m)

- [x] Test-queue job records are matched by the task branch when resolvable, else by
      time overlap, and shown as a `test queue` row with its wait.
      - R2: when the task branch is known it is the identity and the job must overlap the task run window (a concurrent other-branch job and a stale same-branch job are excluded); time-only matching is labelled as branch-unknown.
      - R3: coordinator verification and landing run after the final review, so the first same-branch job enqueued after the run window is matched as `branch landing` inside a bounded landing window; stale and unrelated jobs stay excluded and a later post-review job is not absorbed.
- [x] `timing-report.mjs calibrate [--tasks-dir <dir>] [--json]` aggregates the timing
      tables of finished task files: per weight the median actual time per role and
      its spread, plus the areas repeatedly under- or over-estimated.
      - R2: actual/estimate now uses the recorded wall result from the landing line, role totals stay separate, a label needs two comparable pairs, and thresholds apply before display rounding.
- [x] An empty record set prints a clear "no timing tables" result instead of zeros.
- [x] Focused tests for matching and calibration.

#### Verification evidence (G1–G2)

- `cd .agents/skills/delegate-task-supervisor && TMPDIR=<tmp-outside-repo> node --test test/timing_report_test.mjs` → 7 tests passed (wait mapping, unclassified cause, missing task, JSON, queue matching, calibration aggregation, empty calibration).
- Real sample (T28 pair) and the empty calibration output are recorded in `REPORT.md`.
- Inputs are never written: the test snapshots every fixture file before and after the run.
- R2: the same command → 12 tests passed. New regressions: unknown wait followed by a known one (no relabel) plus a later attempt without queue evidence; conflicting requested/latest routes with two observed attempt routes and one attempt without observation; queue branch identity with a concurrent other-branch job and a stale same-branch job; overlapping roles whose wall time equals the estimate; threshold-before-rounding with one comparable pair. The details are in `REPORT-r2.md`.

### G3 — Task-file template fields (20m)

- [x] `sanad-agentic-developer` §2 records `size`, `weight`, `estimate_time`,
      `estimate_lines`, `estimate_rationale`, the frozen-estimate rule, the separate
      re-estimate with reason, and the empty `## Timing` table with the fixed reason
      list and the value source (records, never typed by executors).
      - R2: the rubric detail now lives only in `sanad-planner`; the developer keeps the template fields and the hard rules and points to the Planner for how to estimate.
- [x] The minimal shape shows the new fields and the Timing table.

### G4 — Planner estimation step and anchors (25m)

- [x] `sanad-planner` sets size, weight, expected time and rationale before work,
      compares with the anchor tasks, splits at weight 8+, and states that weight is
      not priority or rank.
      - R2: the local-field paragraph now points to the mapping above it (line 32).
- [x] The anchors live in the machine-local `<delegate-root>/estimation-anchors.md`
      named by symbolic path (three or four finished tasks, for example weight 1, 3,
      8, each with its rationale); tracker mode uses `Size` and `Points`, local mode
      the task file.
- [x] `sanad-planner` points to the calibration report and `sanad-orchestrator`'s
      landing step points to the timing command so the coordinator fills the table.

### G5 — Regeneration and bounded verification (25m)

- [x] From `agent/`: `fvm dart run tool/generate_bundled_skills.dart`, then the
      generator test with bounded output.
- [x] From the supervisor skill directory: `node --test test/*_test.mjs` (or the
      focused timing test first) with bounded output.
- [x] `LANG=en_US.UTF-8 ruby scripts/community/validate_governance.rb`.
- [x] Neutrality scan (no tracker product, identifier, endpoint, command, fixed
      language, Arabic literal, private path) and `git diff --check`.

#### Verification evidence (G5)

- `cd agent && fvm dart run tool/generate_bundled_skills.dart` → `Generated lib/capabilities/skills/generated_bundled_skills.dart: 8 skills, 64 files.`
- `cd agent && TMPDIR=<tmp-outside-repo> fvm dart test test/tool/generate_bundled_skills_test.dart` → 12 tests passed.
- `cd agent && fvm dart analyze` → no issues found.
- `cd .agents/skills/delegate-task-supervisor && TMPDIR=<tmp-outside-repo> node --test test/*_test.mjs` → 183 tests passed (including the 7 new timing tests).
- R2 after the review fixes: generator → 8 skills, 65 files; generator test → 12 passed; `fvm dart analyze` → no issues; focused timing test → 12 passed; full supervisor suite → 188 tests, 187 passed, 1 environment flake (`single_instance_test.mjs` supervisor-close timeout) that passes 4/4 when run alone and moves between files on rerun; governance valid; `git diff --check` clean.
- R3 after review round 2: focused timing test → 15 passed (new: producer-shaped provider-instance route with an unchanged model and a review-round change flagged in Markdown and JSON, a queued launch retry that stays `unclassified`, an independent journal/manifest start timestamp, and a landing job enqueued after the final review); generator `--check` → 8 skills, 65 files; generator test → 12 passed; `fvm dart analyze` → no issues; governance valid; `git diff --check` clean. The details are in `REPORT-r3.md`.
- `LANG=en_US.UTF-8 ruby scripts/community/validate_governance.rb` → `Governance artifacts valid: 43 labels, 27 YAML files, 3 contribution skills, 1 repository maintainer skill, 17 skill role records.`
- Neutrality grep for absolute paths, URLs, emails, tracker product names, and Arabic literals over the docs diff → none; `git diff --check` → clean.

### G6 — Delivery (20m)

- [x] Merge the latest `plan/142-agentic-workflow`, resolve conflicts, rerun G5.
- [x] Fill this file's gate states, move it with `git mv` to `docs/plans/tasks/done/`,
      and update `docs/llms.txt`.
- [x] Commit, push the branch to `gitlab`, and write `REPORT.md` (with the real
      sample table) in the out-dir.

#### Verification evidence (G6)

- Merged `plan/142-agentic-workflow` at `8fe29609` (one generated-file conflict, resolved by regenerating the bundled skills); generator test 12 passed, supervisor suite 183 passed, governance valid, `git diff --check` clean after the merge.

## Acceptance Criteria

- [-] Given a finished supervisor run, when the timing command runs for two tasks of one task pair, then it prints one Markdown table with a row per role, the model, active and waiting minutes, a reason from the fixed list or `unclassified`, and estimate versus actual.
- [-] Given a run with a provider retry, a seat wait, a continuation and a test-queue job, when the command runs, then each wait maps to its reason and no gap is guessed.
- [-] Given finished task files with timing tables, when the calibration mode runs, then it reports per-weight median actual time per role with spread and names the repeatedly under- or over-estimated areas.
- [-] Given a new task file, when the template is followed, then it carries size, weight, expected time, rationale, the frozen-estimate rule, an optional re-estimate with reason, and an empty Timing table.
- [-] Given the Planner shapes a task, when it estimates, then it uses the anchors, splits at weight 8+, and never treats weight as rank.
- [-] Given tracker mode, when the estimate is recorded, then it is written to the `Size` and `Points` fields; in local mode, to the task file.
- [-] Given the changed skills, when the generator and its test run, then the bundled data matches the sources.

## Definition of Done

- [-] Analyzer/tests: supervisor skill Node tests pass, the bundled-skill generator test passes, governance validation passes, `git diff --check` is clean.
- [-] Documentation: this task file updated with evidence, `docs/llms.txt` updated, the owning skill contracts updated in the same change.
- [-] Delivery: branch backed up to `gitlab` after every gate-closing commit, `REPORT.md` with the real sample in the out-dir.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---|---|---|---|

Estimate vs actual: time -; lines -; weight -; review rounds -

> Archived before the closed-gates guard. Items marked `[-]` were not ticked when this file was
> archived; the mark records that, not that they were done.
