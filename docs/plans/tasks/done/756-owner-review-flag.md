---
base_branch: main
merge_into: main
size: S
weight: 1
estimate_lines: 40
estimate_time: 20m
estimate_rationale: "S: two short skill-text edits, one regenerated bundled file, and the standard checks; weight 1, no new logic or runtime surface."
---

## Goal

Say in the owning skill text who sets the Owner Review flag and when, so a card whose result the owner can see or try reaches the owner instead of being closed unseen.

## Locked Decisions and Scope

1. Only skill text changes: `.agents/skills/sanad-orchestrator/SKILL.md` §2 (pickup step and "Review, then verify") and `.agents/skills/sanad-planner/SKILL.md` (the "Owner Review" flag line).
2. Generic wording only: no tracker product name, no command, no person, no card number.
3. Both skills are bundled, so `agent/lib/capabilities/skills/generated_bundled_skills.dart` is regenerated; nothing else changes.
4. Out of scope: push, pull request, tracker writes, attribution lines.

## Gates

### G0 — Task plan
- [x] Confirm 756 is free: nothing names it on `main`, and no local or remote branch carries it (the hosting API was unreachable, so open pull requests were checked through `origin`'s heads); create `docs/plans/tasks/756-owner-review-flag.md` and its line in `docs/llms.txt`.

### G1 — Orchestrator skill text
- [x] In §2 "Pick from your own tag", add: set the Owner Review flag when the owner created the card or its result is something the owner can see or try; such a card is not closed before the owner has seen it; the closing rule below governs.
- [x] In §2 "Review, then verify", add: the description of a card entering `Owner Review` ends with one short line telling the owner what to try and where.

### G2 — Planner skill text
- [x] Replace the "Owner Review" flag line with the same rule in one line, pointing to `sanad-orchestrator` §2 instead of repeating it.

### G3 — Bundled copy and landing checks
- [x] Regenerate the bundled skills from `agent/` and pass `fvm dart run tool/generate_bundled_skills.dart --check`.
- [x] Run `sanad-dev test -- test/guards` in every changed package (`agent/` only; `client/` is untouched).
- [x] From the root with `LC_ALL=en_US.UTF-8`, run `ruby scripts/ci/check_plan_numbers.rb` and `ruby scripts/ci/check_done_gates.rb main`.
- [x] Archive this file under `docs/plans/tasks/done/`, update its `docs/llms.txt` line, write the report, and commit locally without pushing.

## Acceptance Criteria

- [x] The orchestrator text states who sets the flag (an owner-created card, or a result the owner can see or try) and that such a card is not closed before the owner has seen it, deferring to the closing rule below.
- [x] The orchestrator text requires the description of an Owner Review card to end with one short line naming what to try and where.
- [x] The planner text carries the same rule in one line and points to the owning section.
- [x] `generate_bundled_skills.dart --check` passes, the package guards pass, and both CI scripts exit 0.

## Definition of Done

- [x] All gates ticked, bundled copy regenerated, checks green, report written, task archived.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | 411a17e1-393e-4c59-b1fa-88575db044ed/subq-savant-1.4-free (terminal) | 7.2 | 0.0 | - | route terminal-only |
| reviewer r1 [review-756-owner-review] | 6982859f-48cb-4025-9821-1326b7d332bf/deepseek-v4.1-flash (terminal) | 3.0 | 0.0 | - | route terminal-only |
| reviewer r1 [review-756-owner-review-r2] | 6982859f-48cb-4025-9821-1326b7d332bf/deepseek-v4.1-flash (terminal) | 2.0 | 0.3 | provider limit or slowness, unclassified | cause retrying; route terminal-only; provider limit or slowness 0.3m; unclassified 0.1m |

Estimate vs actual: time 20m vs 14.5m wall; lines 40 vs 75; weight 1 vs -; review rounds 2
