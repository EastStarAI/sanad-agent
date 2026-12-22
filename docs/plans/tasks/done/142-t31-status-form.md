---
title: "Task 142 T31 — Coordinator Status Form"
description: "One fixed five-section status form for the coordinator, generic and language-neutral (D46)."
status: active
base_branch: plan/142-agentic-workflow
merge_into: plan/142-agentic-workflow
size: S
weight: 1
estimate_lines: 40
estimate_time: "20m"
estimate_rationale: "S by one skill section plus one template line; weight 1 because it is prose-only with no code, unknown or risk area, one agent and a focused check."
---

# Task 142 T31 — Coordinator Status Form

## Goal

The coordinator reports between phases and on every event in one fixed form, so the owner reads the same five sections every time and gets no detail unless something changed or was asked.

## Locked Decisions and Scope

- D46 is settled and is not reopened: the sections are `Running`, `Done since the last report`, `Next`, `Changed from what was agreed` (only when something changed) and `Decisions needed`; one line per item with a short title of four to five words in the owner's language plus the task code; no detail unless the owner asks or something changed; one line when nothing is needed from the owner.
- The form is generic in `.agents/skills/sanad-orchestrator/SKILL.md` §3; the owner's language and wording preferences stay in the machine-local checklist.
- Merge the form with the existing §3 items 2 and 5 instead of repeating them: pending-work reports keep the deferred list (a partial answer leaves the rest as assumptions), and stages stay separate (implemented, reviewed, verified, merged).
- No Arabic text and no owner name in the repository text; `references/checklist-template.md` receives the section names as one owner-preference line only.
- Out of scope: any tracker product, identifier or endpoint; changes to other skills; runtime or client code.

## Gates

### G0 — Task file and scope lock (10 min)
- [x] Write this task file with the goal, locked decisions, gates, acceptance criteria and the D44 size, weight, expected time and rationale; commit it on the task branch and back the branch up to the backup remote.

### G1 — Status form in the coordinator skill (15 min)
- [x] Add the D46 form to `sanad-orchestrator` §3 as one item, merging the existing items 2 and 5 (deferred list and assumptions; separate stages) instead of duplicating them.
- [x] Owner clarification: the fixed closing line is part of the generic form (nothing needed from the owner now, used only when no decision is needed; a needed decision replaces it, and its absence signals a careful read), applied to the skill and the checklist template.
- [x] Add the form's section names as one owner-preference line to `references/checklist-template.md` under `User & machine`.
- [x] Regenerate the bundled skills from `agent/` and run the focused bundle test, the governance validator and `git diff --check`.

Evidence: `fvm dart run tool/generate_bundled_skills.dart` regenerated 8 skills / 64 files; the focused bundle test printed `All tests passed!` (12 tests); `validate_governance.rb` printed `Governance artifacts valid` (43 labels, 27 YAML files, 17 skill role records); `git diff --check` is clean.

Evidence (r2, after the amended D46): the closing line was added to §3 of the skill and the template line names the fixed form; the bundle was regenerated, the focused bundle test printed `All tests passed!` (12 tests), `validate_governance.rb` printed `Governance artifacts valid`, and `git diff --check` is clean.

### G2 — Delivery (10 min)
- [x] Merge the latest `plan/142-agentic-workflow`, resolve conflicts, rerun the checks.
- [x] Move this file to `docs/plans/tasks/done/`, update `docs/llms.txt`, commit, and push the branch to the backup remote.

Evidence: the plan branch was already at `38b1d569` (already up to date, no conflict); after the merge the bundle `--check` printed `Bundled skills valid`, the focused test printed `All tests passed!`, the governance validator passed, and `git diff --check` is clean.

## Acceptance Criteria

- [-] Given a coordinator report between phases or on an event, then it has the sections `Running`, `Done since the last report`, `Next`, `Changed from what was agreed` only when something changed, and `Decisions needed`, and each item is one line with a four-to-five-word title in the owner's language and the task code.
- [-] Given nothing is needed from the owner, then the report says so in one line.
- [-] Given pending work or a partially answered decision set, then the deferred list and the remaining assumptions still appear, and a done item still names its stage instead of a single "done".
- [-] Given the repository text, then it contains no Arabic text and no owner name, and the checklist template names the sections as wording preferences only.
- [-] The bundled skills are regenerated, the focused bundle test and the governance validator pass, and `git diff --check` is clean.

## Definition of Done

- [-] Focused checks from `agent/` pass: `fvm dart run tool/generate_bundled_skills.dart`, then the bundle test with `TMPDIR` set to an external test temp directory outside any repository; `LANG=en_US.UTF-8 ruby scripts/community/validate_governance.rb`; `git diff --check`.
- [-] No tracker product, identifier, endpoint, absolute path, or secret is added.
- [-] Task file moved to `docs/plans/tasks/done/` and `docs/llms.txt` updated.

> Archived before the closed-gates guard. Items marked `[-]` were not ticked when this file was
> archived; the mark records that, not that they were done.
