---
base_branch: main
merge_into: main
size: S
weight: 2
estimate_lines: 120
estimate_time: 45m
estimate_rationale: "S: one supervisor validation module, its focused tests, and one reference; weight 2: one spec boundary and no live runtime."
---

# AGY Role Skills

Card 215. A supervisor run with `--roles-file` refused an `agy` task that named
its role and cards: `agy task has no readable brief: role skills cannot be
checked`. The brief path was recorded only for Sanad's `--brief-file` and for
Claude's `--brief`, so the relay's own `--brief` was invisible; and the role's
user skills were resolved only in the task's `home`, which an `agy` task could
not declare.

## Goal

A relay task (`agy`, `opencode`, `claude`) with a role and cards is admitted
when its `--brief` ends with the role's load-first block, refused with one
actionable line otherwise, and its card hook fires at attempt start exactly as
for a Sanad task.

## Locked decisions

- **Relay brief:** for `agy` and `opencode`, an absolute `--brief` is recorded as
  the task's brief (Claude already required and recorded it). The relays also
  read stdin, so `--brief` stays optional for a role-less task; a role task
  without one keeps the existing refusal that names the missing brief.
- **User-skill location (smallest rule):** the task's declared `home` stays the
  only user-skills location, and the relay implementers may now declare it for
  the role check only. Reason: `supervisor-role-skills.mjs` states that the
  caller's environment is never a hidden search path, so the Home that owns
  `skills/` must be declared in the spec, never inferred from `HOME`,
  `SANAD_HOME`, or a scan of `--add-dir`; a relay has no managed Home of its
  own, so the declaration is never injected as `--home` and never exported as
  `SANAD_HOME`.
- **Not weakened:** the same exact final block, the same manifest parity, and
  the same one-line refusals (missing brief, missing skill with the searched
  locations, missing block with the text to add).
- **Cards:** no card-hook change; admission was the only blocker for an `agy`
  role task's card event.

## Gates

### G0 - Discovery and task record

- [x] Read the supervisor skill, its reference, the role-skills and card-hook tests, and the real `agy` spec.
- [x] Confirm 686 is free in `docs/plans/tasks/` and `docs/plans/tasks/done/`.
- [x] Keep this task file tracked.

### G1 - Red tests

- [x] `role_skills_test.mjs`: an `agy` task with `--brief`, `role`, and `cards` is admitted with `home`; refused when the block is missing or a skill is not installed; refused without `--brief` (`a relay task reads its --brief for the role check, and its Home only locates skills`, red).
- [x] `role_skills_test.mjs`: `opencode` reads `--brief` too, and a relay `home` never adds `--home` to the effective args (same test, red).
- [x] `card_hook_test.mjs`: the card hook fires at the attempt start of an admitted `agy` role task (`an agy task with a role and a card fires the hook at its attempt start`, red).
- [x] Sanad behavior is unchanged (existing role and home tests; the Claude Home assertion now expects acceptance without `--home`).

### G2 - Implementation

- [x] `supervisor-spec.mjs` records `--brief` for `agy`/`opencode` and accepts `home` for the relay implementers (`a relay task reads its --brief for the role check, and its Home only locates skills`).
- [x] The relay `home` stays out of `--home` injection and `SANAD_HOME` export (same test plus `an agy task with a role and a card fires the hook at its attempt start`; the `SANAD_HOME` assertion fails without the worker scoping).
- [x] G1 tests pass (`role_skills_test`, `claude_implementer_test`, `card_hook_test`: 29 passed, 5.9s).

### G3 - Docs and bundle

- [x] `references/task-specs.md` owns the relay brief and Home rule (Role skills, the `home` paragraph, and the Claude paragraph).
- [x] Bundled skills regenerated with `fvm dart run tool/generate_bundled_skills.dart`; `bundled_skill_manager_test.dart` passes (11 passed, 3.4s).

### G4 - Verification and delivery

- [x] Focused supervisor suites green with durations; full supervisor suite green (focused 29 passed, 5.9s; full 238 passed, 230.5s).
- [x] Latest local `main` merged into the branch; tests rerun (already up to date; full suite 238 passed).
- [x] This file moved to `docs/plans/tasks/done/` with its `docs/llms.txt` line.
- [x] Branch pushed to `gitlab`; `REPORT.md` written outside the worktree.

## Acceptance Criteria

- [x] Given a run with `--roles-file` and an `agy` task with `role: writer`, `cards: [5]`, and `--brief`, when the brief ends with the writer block, then the spec is admitted and the card hook receives `--event started --task <id> --role writer --card 5`. Proven by `an agy task with a role and a card fires the hook at its attempt start`.
- [x] Given the same task with a brief missing the block, then it is refused with the block as one JSON-escaped string and the brief is unchanged. Proven by `a relay task reads its --brief for the role check, and its Home only locates skills`.
- [x] Given the same task with a role skill installed nowhere the task can see, then it is refused naming the role, the skill, and the searched locations. Proven by `a relay task reads its --brief for the role check, and its Home only locates skills`.
- [x] Given no `--brief` on a role task, then the refusal still says the brief is not readable. Proven by `a relay task reads its --brief for the role check, and its Home only locates skills`.
- [x] Given a Sanad task with `home`, then `--home` is still injected and `SANAD_HOME` still exported. Proven by the Sanad Home and continuation cases in `supervisor_test.mjs`, rerun by the reviewer.

## Definition of Done

- [x] `node --test test/*_test.mjs` from the supervisor skill directory passes. Proven by the writer's full run (238 passed) and the landing queue's supervisor lane.
- [x] Bundle tests pass after regeneration. Proven by `bundled_skill_manager_test.dart` and `generate_bundled_skills_test.dart` after the review regeneration.
- [x] Every changed reference is updated in the same change. Proven by the diff of `references/task-specs.md` in the same branch.
- [x] No live supervisor, queue, or runtime was started, stopped, or signalled. Proven by the writer's and the reviewer's reports.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | 411a17e1-393e-4c59-b1fa-88575db044ed/subq-savant-1.4-free (terminal) | 32.3 | 0.0 | - | route terminal-only |
| reviewer r1 [review-215-agy-role-skills] | a51b285d-c36d-403f-b7f1-9b8acdbd420f/gpt-6.2-sol (terminal) | 5.7 | 0.0 | - | route terminal-only |

Estimate vs actual: time 45m vs 38.5m wall; lines 120 vs 394; weight 2 vs -; review rounds 1
