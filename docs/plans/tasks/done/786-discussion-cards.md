---
base_branch: main
merge_into: main
size: S
weight: 1
estimate_lines: 120
estimate_time: 25m
estimate_rationale: "S docs-only change across the planner and orchestrator skills, one orchestrator reference table, one role table, and the regenerated bundled skills; weight 1 for review-only verification."
---

# Task 786 — Discussion cards beside Decision

## Goal

Add the owner-approved Discussion card type beside Decision as a second card type standing in the `Decision` status column, with its template, linkage, exemption, local-mode mapping, Coordinator closure, and owner-created protection, keeping both skill files inside their size guards and regenerating bundled skills.

## Locked Decisions and Scope

- Decision: there are choices and the card waits for the owner's pick.
- Discussion: an open topic from the owner or the Coordinator; it may hold several questions, and it ends in a decision, a task, or only an answer.
- A Discussion stands in the same status column (`Decision`), carries no Size/Points/Component (or Platform) like a Decision, uses the same link to the card it belongs to when there is one, and is never nested.
- A Discussion is closed by the Coordinator after the owner's reply once the result is recorded on it; a decision or a task that comes out of it gets its own card, linked.
- A Discussion the owner created without a coordinator tag is the owner's: no agent tags or closes it.
- The status rule "Decision holds Decision cards only" becomes "Decision and Discussion cards only".
- In `local` mode a Discussion is an entry in the owner's waits (`W<n>`) like a Decision.
- Places: `.agents/skills/sanad-planner/SKILL.md` (types, template, status, exemption, local mapping), `.agents/skills/sanad-orchestrator/SKILL.md` (Decision column, exemption, owner queue, templates index), `.agents/skills/sanad-orchestrator/references/tracker-capabilities.md` (missing-type fallback), `.agents/skills/sanad-orchestrator/references/delegation-and-briefs.md` (Planner output), and regenerated bundled skills.
- Out of scope: tracker product names or ids, new sections, runtime start, push, pull request, tracker updates, attribution lines.

## Gates

### G0 — Discovery
- [x] Read the owning planner and orchestrator skills, `references/tracker-capabilities.md`, and grep every `Decision` sentence in `.agents/skills`; confirm the 9000-character guard in `agent/test/tool/generate_bundled_skills_test.dart`.

### G1 — Skill updates
- [x] Update `.agents/skills/sanad-planner/SKILL.md`: description and intro card types, local owner-waits row, estimation exemption, Decision and Discussion template, status rule and Planner/Coordinator ownership.
- [x] Update `.agents/skills/sanad-orchestrator/SKILL.md`: Decision column rule, estimation exemption, owner queue pointer, templates index; keep `SKILL.md` at 8993 characters (<= 9000).
- [x] Update `.agents/skills/sanad-orchestrator/references/tracker-capabilities.md`: required-card-type row and choosing checklist cover Decision and Discussion.
- [x] Update `.agents/skills/sanad-orchestrator/references/delegation-and-briefs.md`: Planner output names linked Decision and Discussion cards.

### G2 — Bundle and skill checks
- [x] Regenerate with `fvm dart run tool/generate_bundled_skills.dart`: "Generated lib/capabilities/skills/generated_bundled_skills.dart: 8 skills, 83 files."; `--check`: "Bundled skills valid: 8 skills, 83 files, 7f0e88193f6be07800f7234cd6b889df1b4397f33b5c78d737497d8a1c40052b" (exit 0, duration_s=1).
- [x] `TMPDIR=/Volumes/Storage/development/.tmp-tests sanad-dev test -- test/tool/generate_bundled_skills_test.dart`: 14 passed, exit 0, duration=3076ms, queue wait=70ms.
- [x] `TMPDIR=/Volumes/Storage/development/.tmp-tests sanad-dev test -- test/capabilities/skills/bundled_skill_manager_test.dart`: 15 passed, exit 0, duration=1138ms, queue wait=85ms.
- [x] `ruby scripts/community/validate_governance.rb`: "Governance artifacts valid: 43 labels, 27 YAML files, 3 contribution skills, 1 repository maintainer skill, 17 skill role records." (exit 0).
- [x] `fvm dart analyze lib/capabilities/skills/generated_bundled_skills.dart`: "No issues found!" (exit 0, duration_s=1).

### G3 — Landing checks and delivery
- [x] `TMPDIR=/Volumes/Storage/development/.tmp-tests sanad-dev test -- test/guards`: 43 passed, exit 0, duration=13152ms, queue wait=75ms.
- [x] From root with `LC_ALL=en_US.UTF-8`: `ruby scripts/ci/check_plan_numbers.rb` (exit 0, duration_s=0) and `ruby scripts/ci/check_done_gates.rb main` (exit 0, duration_s=0).
- [x] Archive this file via `git mv` to `docs/plans/tasks/done/786-discussion-cards.md`, update `docs/llms.txt`, commit locally without push, PR, tracker, or attribution lines, and write `REPORT.md`.

## Acceptance Criteria

- [x] Planner states Decision and Discussion definitions, the shared `Decision` status column, the Size/Points/Component/Platform exemption, the same linkage when a parent card exists, Coordinator closure after the owner's reply once the result is recorded, the linked own card for a resulting decision or task, and owner-created Discussion protection.
- [x] Planner states the `local` mode Discussion mapping as an entry in the owner's waits like a Decision.
- [x] Planner and orchestrator status rules read "Decision and Discussion cards only"; no stale Decision-only sentence remains in `.agents/skills`.
- [x] `tracker-capabilities.md` fallback covers a missing Decision or Discussion card type, with no tracker product name or id.
- [x] No new section is added; `sanad-orchestrator/SKILL.md` stays at most 9000 characters.
- [x] Bundled skills are regenerated and `--check` is clean; skill tests, governance, guards, plan-number and done-gate checks pass with recorded durations.
- [x] Task file is archived, `docs/llms.txt` is updated, and the commit is local only.

## Definition of Done

- [x] All gates ticked with evidence.
- [x] Bundled generated output committed with the skill edits.
- [x] Task file moved to `docs/plans/tasks/done/786-discussion-cards.md` and `docs/llms.txt` updated.
- [x] `REPORT.md` written at the requested run path, at most 8 lines, with the changed sentences quoted.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | 6982859f-48cb-4025-9821-1326b7d332bf/subq-savant-1.5 (terminal) | 13.9 | 1.3 | unclassified | route terminal-only |
| reviewer r1 [review-786-discussion-cards] | 6982859f-48cb-4025-9821-1326b7d332bf/deepseek-v4.1-flash (terminal) | 5.4 | 0.0 | - | route terminal-only |

Estimate vs actual: time 25m vs 22.4m wall; lines 120 vs 171; weight 1 vs -; review rounds 1
