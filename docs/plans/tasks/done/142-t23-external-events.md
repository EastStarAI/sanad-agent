---
title: "Task 142 T23 — Supervisor External Event Source"
description: "One generic `watch --external` source in the delegate-task-supervisor: read one-line events from a command or file, merge them with local agent events under the D49 three-level priority order, and keep local events flowing when the source fails or exits."
status: done
current_gate: "G5 complete"
remaining_estimate: "none"
base_branch: plan/142-agentic-workflow
merge_into: plan/142-agentic-workflow
size: M
weight: 5
estimate_time: "3h"
estimate_lines: 600
estimate_rationale: "M by one CLI option, one new policy module, watch-loop integration, and a fake-source test file; weight 5 because the source is concurrent with the local event stream (restart, batching, ordering) and a reviewer must check the D49 reading."
---

# Task 142 T23 — Supervisor External Event Source

## Goal

The coordinator's `supervisor.mjs watch` can read one-line events from one configured
external source (a command or a file path) and prints them in the same stream as local agent
events, ordered by D49, while the local event stream keeps working when that source fails,
exits, or restarts.

## Locked Decisions and Scope

- **D38** owns the boundary: the tracker watcher is a standalone tool; the supervisor holds
  no tracker code. This task adds exactly one generic option that reads one-line events from
  a configured external command or path. Every external event stays one physical line; the
  supervisor does not parse tracker payloads, call a tracker API, aggregate tracker changes,
  or know any tracker product (D1).
- **D49** owns the ordering, read exactly: level 1 at once = local action-needed events
  (completed, failed, stopped with a question) plus external events touching running work;
  level 2 = the other local events (progress, notes); level 3 = batched new external work,
  handled when a seat is free or local events are quiet, never held longer than 10 minutes.
  Matching a card against running work is the coordinator's: it hands the supervisor the
  running card numbers, and the ordering is deterministic supervisor code, never the
  watcher's.
- **D42 (local mode)**: in local mode nothing watches a tracker, so the external source
  stays off. The supervisor only watches a source the coordinator passes; the skill says
  local mode passes none. No mode switch is added to the supervisor.
- The reference producer's line shape is read for format only: `op: #<number> <title> |
  <segments>` from the machine-local watcher README and its T4a task contract. A line's card
  number is its first `#<digits>` token; a line without one can never touch running work.
- Out of scope: tracker code, a second external source, tracker-specific parsing or
  aggregation, the watcher itself, the coordinator checklist, and any change to worker or
  follow behavior.

## Gates

### G0 — Task file and alignment (15–30 min)
- [x] Place this plan at `docs/plans/tasks/142-t23-external-events.md` with the D38/D49/D1
  scope, the D42 local-mode exclusion, ordered gates, acceptance criteria, DoD, and the D44
  estimate.
- [x] Commit the task file and back the branch up to the `gitlab` remote.

### G1 — External source and D49 policy module (25–30 min)
- [x] Add `.agents/skills/delegate-task-supervisor/scripts/supervisor-external.mjs` as the
  one owner of: source spec parsing (`file:<path>` or a command), one-line intake, first
  `#<digits>` card extraction, running-card file parsing, level classification (1 when the
  card is a running card, 3 otherwise), the level-3 flush decision (seat free, local quiet,
  or the 10-minute maximum wait), and the bounded restart schedule.
- [x] Restart policy: exponential backoff with a cap, a bounded number of consecutive
  restarts, a reset after a stable run, one clear notice per failure, and a final notice when
  retries are exhausted. No tracker-specific text anywhere in the module.
- [x] The source is spawned as a child with line-buffered stdout (partial final line handled at
  exit), or read as an appended file from a persisted offset (missing file and truncation are
  explicit, retried states). Stop kills the source process group and clears restart timers.
- [x] R2 (review round 2): an existing but unreadable file is a failure like any other. Only a
  successful open/read resets the restart streak or clears the exhausted state, so a
  mode-000 file backs off 1s/2s/4s/8s/16s, prints one stop notice, then stays silent while
  local events keep flowing. Regression: `external_source_test.mjs` (fake clock) plus a
  watch-level bounded-notice check.

### G2 — Watch integration and merge ordering (25–30 min)
- [x] `supervisor.mjs watch` accepts `--external <command|file:path>` and
  `--running-cards <path>`; the source is optional alongside `--run` (at least one of them is
  required), and a watch without `--external` behaves exactly as before.
- [x] One cycle merges: external source notices, level-1 local actionable events, level-1
  external events (card in the running-card file), level-2 local events (only with `--all`),
  then level 3 when the flush decision says so. Within level 1, local comes before external;
  each group keeps its own arrival order.
- [x] The running-card file is re-read when it changes. A held level-3 line is flushed on a
  free seat, on a quiet local cycle, at the 10-minute maximum, and before the watcher exits,
  so no line is silently dropped.
- [x] For a file source the cursor persists the settled offset, so a restart resumes without
  replaying settled lines; held lines may be replayed (at-least-once, matching the source
  contract). Text output marks external lines (`EXT1`/`EXT3`) and JSON entries carry
  `source`, `kind`, `level`, `card`, `text`, and `actionable`.

### G3 — Tests with a fake source (25–30 min)
- [x] Add `.agents/skills/delegate-task-supervisor/test/external_source_test.mjs`: policy
  units with fake clocks (card extraction, running-card levels, flush on seat/quiet/max-wait,
  restart backoff and exhaustion) and integration through `supervisor.mjs watch` with a fake
  source script: level-1 external line before a batched level-3 line, a failing source
  producing a notice while a local journal event still prints, and a file source resuming
  from the persisted offset.
- [x] Run the supervisor suite with `node --test test/*_test.mjs`; every new test protects a
  named contract and none is a tautology.

### G4 — Skill documentation in one place (15–30 min)
- [x] Document the option, the running-card file, the D49 levels, the local-mode exclusion,
  and the failure behavior once, in `.agents/skills/delegate-task-supervisor/SKILL.md` §5;
  update the `supervisor.mjs` watch help text beside it and do not duplicate the rules in
  another document.

### G5 — Verification and delivery (15–30 min)
- [x] `node --test test/*_test.mjs` in `.agents/skills/delegate-task-supervisor/` (green; the
  known pre-existing full-suite flake is rerun alone and reported if it reappears).
- [x] `fvm dart run tool/generate_bundled_skills.dart --check` and its focused test from
  `agent/` (regenerate in the same change because this skill is bundled).
- [x] `LANG=en_US.UTF-8 ruby scripts/community/validate_governance.rb` and
  `git diff --check`.
- [x] Merge the latest `plan/142-agentic-workflow`, move this file to
  `docs/plans/tasks/done/`, update `docs/llms.txt` if its entry exists, write `REPORT.md`,
  and push the branch to `gitlab`.

## Acceptance Criteria

- [x] Given a command source printing `op: #7 ...` and `op: #9 ...` while card 7 is marked
  running, when watch merges them, then #7 prints at once as level 1 and #9 is held as new
  external work (level 3), never dropped.
- [x] Given a local action-needed journal event and external lines in one cycle, when watch
  prints, then the local event and running-work external line come before the level-3 batch.
- [x] Given level-3 lines held while local work is busy, when a seat is free, the local cycle
  is quiet, or 10 minutes pass, then the batch prints; a watcher that exits first flushes it.
- [x] Given an external source that exits or cannot start, when watch keeps running, then
  each failure prints one clear notice, restarts are bounded with backoff, and local agent
  events still print unaffected.
- [x] Given a file source, when the watcher restarts, then it resumes at the persisted
  offset instead of replaying settled lines.
- [x] Given no `--external`, then watch output, cursor, and exit behavior are unchanged.
- [x] The supervisor contains no tracker-specific code, product name, identifier, or
  endpoint.

## Definition of Done

- [x] Supervisor tests, bundled-skills generator `--check` plus its test, governance
  validation, and `git diff --check` pass; no absolute path in code or docs.
- [x] The bundled generated skills output is regenerated in the same change.
- [x] Skill documentation updated in one place; no tracker product or identifier named.
- [x] Task file moved to `docs/plans/tasks/done/` and the branch backed up to `gitlab`.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---|---|---|---|

Estimate vs actual: time -; lines -; weight -; review rounds -
