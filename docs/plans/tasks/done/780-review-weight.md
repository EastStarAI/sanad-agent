---
base_branch: main
merge_into: main
size: S
weight: 2
estimate_lines: 90
estimate_time: 40m
estimate_rationale: "Docs-only rule move across two skills and one reference under a hard 9000-character cap, plus bundled-skill regeneration; weight 2 for one short edit with a size constraint and no code."
---

# Task 780 — Review rounds decided by the weight left (card 446)

## Goal

One rule decides review rounds by the weight left: the reviewer repairs a weight-1/2 blocking set itself, otherwise states `Weight left: <n>`, and the coordinator continues or stops from that number.

## Locked Decisions and Scope

- Owner decision of 2026-12-24. The weight scale stays 1, 2, 3, 5, 8, 13 (D44); it makes D56's "may" a MUST for a weight-1/2 blocking set and replaces the fixed two-round cap.
- When all blocking findings together weigh 1 or 2, need no design or owner decision, and the reviewer can test them: the reviewer MUST repair them itself in the same round with a `review:` commit (and a failing-then-passing test where code changes), then approve.
- Otherwise the rejecting report carries one fixed line, `Weight left: <n>`: the weight of all blocking repairs together, judged by the reviewer, never by the coordinator.
- After a rejected second round: 3 or less = a third round runs without asking, limited to those repairs, and is only reported to the owner; 5 or more, or no weight stated = the card stops and the owner is asked through a Decision card. After a third rejected round the owner is always asked.
- Rule placement: the reviewer's part in `sanad-pull-request-review`; the coordinator's trigger in `sanad-orchestrator` §4 with detail in `references/review-acceptance-merge.md`; the reviewer row of `references/checklist-template.md` stays consistent. No second version.
- Out of scope: `.agents/skills/delegate-task-supervisor/` (task 778), code, runtime, push, pull request.

## Gates

### G0 — Task file
- [x] Task file written with the rule, placement, and checks.

### G1 — Rule
- [x] Review skill states the MUST repair and the `Weight left` line.
- [x] Orchestrator §4 trigger and `references/review-acceptance-merge.md` detail replace the two-round cap.
- [x] Checklist reviewer row matches.
- [x] `sanad-orchestrator/SKILL.md` is at most 9000 characters.

### G2 — Bundle and tests
- [x] `fvm dart run tool/generate_bundled_skills.dart` regenerated.
- [x] `fvm dart run tool/generate_bundled_skills.dart --check` clean.
- [x] Skill tests pass with their durations recorded.

### G3 — Landing checks and archive
- [x] `test/guards` of `agent/`.
- [x] `ruby scripts/community/validate_governance.rb`.
- [x] `ruby scripts/ci/check_plan_numbers.rb`.
- [x] `ruby scripts/ci/check_done_gates.rb main`.
- [x] Task file moved to `docs/plans/tasks/done/` and `docs/llms.txt` updated.
- [x] Report written.

## Acceptance Criteria

- [x] The reviewer part appears once, in `sanad-pull-request-review`, and the coordinator part once, in `sanad-orchestrator` §4 plus its reference.
- [x] No old two-round-cap or optional-repair wording remains in the edited skills.
- [x] `sanad-orchestrator/SKILL.md` stays at most 9000 characters and the bundle `--check` is clean.
- [x] The governance, plan-number and done-gate checks pass.

## Definition of Done

- [x] Focused skill tests (14 passed, 3,171 ms; 15 passed, 962 ms) and `agent/test/guards` (43 passed, 13,014 ms, queue wait 46,134 ms) pass with `TMPDIR=/Volumes/Storage/development/.tmp-tests`.
- [x] Local commits only: no push, no pull request, no attribution lines, no runtime started.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | 411a17e1-393e-4c59-b1fa-88575db044ed/subq-savant-1.4-free (terminal) | 9.3 | 0.0 | - | route terminal-only |
| reviewer r1 [review-780-review-weight] | 72a58d55-61e8-427d-b780-bb1a6d9fbf11/gpt-6.2-sol (terminal) | 2.7 | 0.0 | - | route terminal-only |

Estimate vs actual: time 40m vs 12.7m wall; lines 90 vs 105; weight 2 vs -; review rounds 1
