---
title: "Task T13: Supervisor Single-Instance Guard"
description: "One live supervisor per user: start refuses a second instance, prints the live pid and run directory, and replaces a stale record silently."
status: "in_progress"
current_gate: "G0"
priority: "high"
depends_on: "Plan 142 D19"
base_branch: "main"
merge_into: "main"
---

# Task T13: Supervisor Single-Instance Guard

## Goal

`delegate-task-supervisor` `start` refuses to launch while another supervisor
process of the same user is alive, printing the live pid and its run directory
with a non-zero exit. A stale record whose pid is dead is replaced silently.
Commands against an existing run (`add`, `enqueue`, `status`, `steer`, `watch`)
are unaffected.

## Locked decisions and scope

- D19: one supervisor per machine (per user). A machine-wide seat ceiling
  through one shared supervisor stays deferred.
- One small per-user record in the supervisor's existing state location
  (`<configRoot>/delegate-task-supervisor/`, resolved from the existing
  `XDG_CONFIG_HOME`/`APPDATA` mechanism, no new environment variable).
- Only `start` is guarded; run-scoped commands on an existing run are untouched.
- Tests use temporary state directories and fake pids only; never touch a real
  supervisor.

## Gates

### G0 — Red tests
- [ ] Red-first tests with `node --test` in `.agents/skills/delegate-task-supervisor/test/`: live pid refuses `start` and names pid + run directory; stale pid is replaced silently; no record starts normally.
- [ ] Commands on an existing run (`status`, `add`, `enqueue`) ignore the guard.

### G1 — Guard implementation
- [ ] `start` acquires the per-user record before mutating the run directory; refuses a live pid record with pid, run directory, and non-zero exit; silently overwrites a dead pid record.
- [ ] Successful start persists the worker pid and its run directory.
- [ ] `SKILL.md` documents the guard in one or two lines.

## Acceptance Criteria
- [ ] Given a live supervisor record, when `start` runs, then it exits non-zero and stderr names the live pid and its run directory without creating run state.
- [ ] Given a record whose pid is dead, when `start` runs, then it proceeds and replaces the record.
- [ ] Given no record, when `start` runs, then it proceeds unchanged.
- [ ] Given an existing run, `status`, `add`, and `enqueue` behave as before.

## Definition of Done
- [ ] Focused `node --test` suite green for the supervisor tests.
- [ ] `SKILL.md` updated and `docs/llms.txt` updated.
- [ ] Task file moved to `docs/plans/tasks/done/`.
