---
title: "Task 142-T9: Task-file template"
status: "in_progress"
current_gate: "G0"
base_branch: "plan/142-agentic-workflow"
merge_into: "plan/142-agentic-workflow"
estimate_lines: 60
estimate_time: "30m"
---

# Task 142-T9: Task-file template

## Goal

Update `sanad-agentic-developer` §2 (Task Plan Contract) to record merge-target keys, a
size estimate, an optional OS-testing flag, and a UI screenshot requirement (D13, D14, D8,
D22).

## Gates

### G0 — Template contract
- [ ] §2 states required `base_branch` and `merge_into`, optional `sync_to`, with meaning
- [ ] §2 records a lines-and-time size estimate as a signal, never a cap
- [ ] §2 adds the optional "needs testing on <OS>" field that requests the full CI run
- [ ] §2 adds the UI screenshot requirement attached to the tracker card before owner review

### G1 — Verification and delivery
- [ ] Skill evals covering §2 pass, if any, and `git diff --check` is clean
- [ ] Task plan moved to `docs/plans/tasks/done/` and `docs/llms.txt` updated

## Acceptance Criteria
- [ ] A task file can state `base_branch`, `merge_into`, and optional `sync_to` (including a `main`-owned task found inside a plan) and the skill explains each.
- [ ] A task file can estimate lines and time; the writer continues past it and reports a large deviation.
- [ ] A task file can request "needs testing on <OS>" to trigger the full CI run for that OS.
- [ ] A UI-affecting task attaches a screenshot to the tracker card before owner review.

## Definition of Done
- [ ] `git diff --check` clean
- [ ] Task plan moved to `docs/plans/tasks/done/` and `docs/llms.txt` updated
