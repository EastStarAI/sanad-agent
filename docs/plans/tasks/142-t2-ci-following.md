---
title: "Task 142 T2 — CI-Following Rule and Tool"
description: "Align the bounded PR-checks watcher with Decision D15 (30-second minimum interval) and make the pull-request lifecycle skill the single owner of the CI-following rule."
status: active
current_gate: G0
remaining_estimate: 100%
base_branch: main
merge_into: main
---

# Task 142 T2 — CI-Following Rule and Tool

## Goal

Only the agent landing a change follows its CI through one bounded watch command at an interval of at least 30 seconds, and the repository tool, skill, and docs all enforce that rule once.

## Locked Decisions and Scope

- Decision D15 (Plan 142): default poll interval 30 seconds; reject an interval below 30 seconds; keep the bounded timeout, fail-fast, and preserved exit status.
- `sanad-pull-request-lifecycle` owns the rule once: only the landing agent follows CI, using `pr_checks_watch` (or `gh run watch <id> --interval 30` for a single run); never a shell loop (`for`/`while`/`until`) around `gh` or any hosting CLI; writers and reviewers never poll CI.
- No other skill repeats the rule; no tracker product, identifier, or endpoint is named.

## Gates

### G0 — Task file
- [x] Write this task file and commit it.

### G1 — Watcher and owning docs
- [ ] Default interval is 30 seconds; an interval below 30 seconds is rejected (exit 2).
- [ ] Help text, `scripts/workflow_guards/README.md`, and `docs/operations/developer_guide.md` describe the 30-second minimum.
- [ ] Tests cover the 30-second default and rejection; existing scenarios stay deterministic.

### G2 — Skill rule and delivery
- [ ] `sanad-pull-request-lifecycle` states the CI-following rule once and points to the tool.
- [ ] Repository-wide grep shows no duplicated CI-following instructions in `.agents/skills/`.
- [ ] Focused tests and analyzer pass; task file moved to `done/` and `docs/llms.txt` updated.

## Acceptance Criteria
- [ ] Given `pr_checks_watch.dart <pr> --interval 5`, when it runs, then it exits 2 without polling.
- [ ] Given no `--interval`, when the tool polls, then the interval is 30 seconds.
- [ ] Given a single failing check, when it polls, then it still fails fast with exit 1; timeout remains exit 124.
- [ ] Automated tests prove the default, the rejection, fail-fast, timeout, and preserved exit codes.

## Definition of Done
- [ ] `cd scripts/workflow_guards && TMPDIR=/Volumes/Storage/development/.tmp-tests fvm dart test` passes (one process at a time) and `fvm dart analyze scripts/workflow_guards` is clean.
- [ ] Owning docs and skills updated; no `gh` executed.
- [ ] Task plan moved to `docs/plans/tasks/done/` and `docs/llms.txt` updated.
