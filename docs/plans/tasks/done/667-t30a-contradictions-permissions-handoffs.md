---
title: "Task 142 T30a — Cross-role skills fixes: contradictions, permissions and handoffs"
description: "Close audit findings F-01 to F-11 in the owning skills under owner decisions D51, D53, D54 and D56, with one owner per rule and no rule left in two places."
status: active
remaining_estimate: "delivery: move to done/, update docs/llms.txt, back up to gitlab"
current_gate: "delivery"
base_branch: plan/142-agentic-workflow
merge_into: plan/142-agentic-workflow
size: M
weight: 5
estimate_lines: 120
estimate_time: 2h
estimate_rationale: "M by six skills touched with wording-only edits; weight 5 by cross-file consistency checks and four owner-decision gates."
---

# Task 142 T30a — Cross-role skills fixes: contradictions, permissions and handoffs

## Goal

Close the findings F-01 to F-11 of `AUDIT.md` in the owning skills, with no rule left in two places.
Documentation-only changes to `.agents/skills/`; no product code.

## Locked decisions and scope

- `AUDIT.md` is the finding source; do not re-run the audit or re-read skills outside the list below.
- Only wording, tables, cross-references and small rules change. No product code, no new skill.
- Fix in the owning skill only; another skill gets a one-line pointer, never a copy.
- **D51 (binding):** any role may run on the same model as another, and a different reviewer model is only a preference. Independence comes from a separate session with fresh context. No skill names which model another role uses. F-02 therefore removes the model rule itself, not only the substitution sentence.
- **D53 (binding):** the Study role writes no tracked file, commit or pull request, and may write the ignored evidence store and the tools root; the roles table records this (F-05).
- **D54 (binding):** rules that can legitimately differ between users (for example the plan merge method) are written as defaults; the machine-local checklist's decisions and user section override them, and the skill says so once. Safety and data-protection rules are never overridden (F-03).
- **D56 (binding):** a reviewer may fix a finding itself only when the fix weighs 1 or 2 on the D44 scale, needs no design or owner decision, and comes with a failing-then-passing test where code changes; anything larger returns to the writer (F-08).
- Files in scope: `sanad-planner`, `sanad-orchestrator`, `sanad-orchestrator/references/checklist-template.md`, `sanad-pull-request-review`, `sanad-reference-grounding`, `graphify`.

## Gates

### G0 — Load the audit and the owner decisions (15 min)
- [-] Read `AUDIT.md` §1 and §5 completely.
- [-] Re-read the binding owner decisions above; no re-ask.
- [-] Confirm the files in scope exist and nothing outside them is needed for F-01 to F-11.

### G1 — Planner ↔ Coordinator (25 min)
- [x] F-01: one owner for restoring a `Decision` card's prior status. Scope the Coordinator's "alone" to execution waits and state that the Planner restores only a shaping wait it set itself (or hand every restore to the Coordinator). The same rule appears once, with a pointer in the other skill.
- [x] F-04: reword the Planner's closure line so it does not contradict "Owner Review closes only by the owner": the Coordinator routes closure, the owner closes.
- [x] Re-read both changed sections together and confirm no sentence now contradicts the other skill.

### G2 — Reviewer identity and repair authority (20 min)
- [x] F-02: remove "never run on the implementer's model" and the implementer-identity substitution. State instead that independence is a separate session with fresh context (D51), and that with no separate reviewer session configured the review fails closed and reports the gap, matching `sanad-orchestrator` §4 (historical; now `SKILL.md` §4 and `references/delegation-and-briefs.md`).
- [x] F-08: the Reviewer row in the roles table grants a repair commit only for a weight-1/2 finding, with no design or owner decision, and a failing-then-passing test where code changes; larger fixes return to the writer (D56).
- [x] Confirm the review skill no longer contains both a model ban and a sentence that runs on that model, and names no model.

### G3 — Plan PR merge and merge ownership (25 min)
- [x] F-03: one merge method stated once (in `sanad-pull-request-lifecycle`, the delivery owner) as "one pull request, squash-merged" as the default; `sanad-orchestrator` §5.6 (historical; now `references/review-acceptance-merge.md` "Task versus plan") points to it and states that a checklist decision overrides the default (D54).
- [x] F-06: one short table naming each merge (task→plan = Coordinator; plan→main = Merge/landing) and one worktree remover; update the template Merge row and §5.6/§5.7 (historical; now `references/review-acceptance-merge.md` "Task versus plan" and "Worktrees").
- [x] Grep for `merge commit`, `squash`, `remove the worktree` and confirm one authoritative statement each.

### G4 — Permission rows (25 min)
- [x] F-05: correct the Study permission in the roles table: repository read-only (no tracked file, commit or PR); may write its out-dir, the ignored evidence store and the tools root (D53), with the `sanad-reference-grounding` and `graphify` lines as evidence.
- [x] F-07: add permission rows (or one default line) for Planner, Coordinator, Critic, Tester, Browser and Issue writer, matching what each skill already does.
- [x] Every role in `agent/skill_roles.json` has a permission entry; list it in this file's evidence. Roles: study, writer, reviewer, merge, planner, coordinator, critic, tester, browser, issue writer; `user-facing` is not a role (O-6), so all 10 have a row.

### G5 — Handoffs (25 min)
- [x] F-09: add "the writer writes its short task file as its first gate" to `sanad-orchestrator` §4 (historical; now `references/delegation-and-briefs.md` "Study and critic").
- [x] F-10: name the study draft path (`<out-dir>/<id>-task.draft.md`) and pass it in the critic brief.
- [x] F-11: name one findings destination and its reader in `sanad-pull-request-review`.

### G6 — Verify and close (15 min)
- [x] `git diff` read line by line; no unrelated edit.
- [x] No removed rule was the only copy; every moved rule has a pointer at the old place. (Repair authority → `sanad-pull-request-review`; plan merge method → `sanad-pull-request-lifecycle`; worktree cleanup → the §5.6 ownership table (historical; now `references/review-acceptance-merge.md` "Task versus plan").)
- [x] Task file gates ticked and committed after each gate; estimate vs actual noted if it deviated. Actual ~50 changed lines against the 120 estimate; the change was smaller because each rule had one owning skill.

## Acceptance Criteria

- [x] Given F-01, when both skills are read, then exactly one role restores a `Decision` card's status for each wait type.
- [x] Given F-02, when no separate reviewer session is configured, then the review fails closed and names the gap; no text forbids or requires a model, and independence is stated as a separate session (D51).
- [x] Given F-03, when the plan PR landing is described, then the merge method is stated once with its default and the checklist override (D54).
- [x] Given F-05/F-07, when the roles table is read, then every role has a permission matching its skill and no role must break its row; the Study row matches D53.
- [x] Given F-09/F-10/F-11, when a card runs Study → Critic → Writer → Reviewer, then each handoff has a named input, output, location and reader.

## Definition of Done

- [x] Analyzer/tests: not applicable (documentation-only); the repository markdown/doc checks that exist on the plan branch were run or their absence stated. (Ran: governance validation, plan-number check, `git diff --check`, supervisor tests, bundled-skills generator check and test.)
- [x] No duplicated rule introduced; `AUDIT.md` finding IDs F-01..F-11 each closed or explicitly blocked with a reason.
- [x] Task plan moved to `docs/plans/tasks/done/` and `docs/llms.txt` updated.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---|---|---|---|

Estimate vs actual: time -; lines -; weight -; review rounds -

> Archived before the closed-gates guard. Items marked `[-]` were not ticked when this file was
> archived; the mark records that, not that they were done.
