---
title: "Task 142 T30b — Cross-role skills fixes: failure paths, one source and memory rules"
description: "Close audit findings F-12 to F-27: failure paths with an owner and a recovery step, the single owner queue, multi-machine rules, one vocabulary and one source, and workflow rules that live only in memory, under owner decisions D52, D54, D55, O-5, O-6 and O-10."
status: active
remaining_estimate: "G7 checked; delivery: move to done/, update docs/llms.txt, back up to gitlab"
current_gate: "delivery"
base_branch: plan/142-agentic-workflow
merge_into: plan/142-agentic-workflow
size: M
weight: 5
estimate_lines: 150
estimate_time: 2h 30m
estimate_rationale: "M by eight skills touched with small rule additions; weight 5 by cross-checks against AUDIT.md and the memory table, and five owner-decision gates."
---

# Task 142 T30b — Cross-role skills fixes: failure paths, one source and memory rules

## Goal

Close the findings F-12 to F-27 of `AUDIT.md`: failure paths, the owner queue, multi-machine rules,
one vocabulary and one source, and the workflow rules that currently live only in memory.
Documentation-only changes to `.agents/skills/`; no product code. Runs after 667 on the same
branch family and touches lines 667 changes.

## Locked decisions and scope

- `AUDIT.md` §4 is the memory checklist: every row with an action ID must end in a skill, not in memory (D50).
- Keep the owner's changeable operating choices in the checklist (Decisions in force); move only permanent generic rules into skills (D54).
- **D52 (binding):** the coordinator tag identifies the coordinator first and the machine second, and every coordinator always applies its own tag, in both modes and on a local or remote machine (F-17).
- **O-5 (recorded):** owner touchpoints are Decision cards in tracker mode and the checklist's waiting section in local mode; the status form mirrors them (F-16).
- **O-6 (recorded):** `Ops` is the existing Ops row; `browser` and `issue writer` stay roles; `user-facing` is not a role (F-19).
- **O-10 (recorded):** the Timing table gets a row for every role that takes a seat; the others are stated out of scope (F-27).
- **D55 / T35 (binding boundary):** do not trim a skill for size in this task; T35 owns that. F-26 here writes only the minimum re-read set and records the load.
- Documentation-only; no product code.

## Gates

### G0 — Load the audit and the memory table (15 min)
- [x] Read `AUDIT.md` §1 (F-12..F-27) and §4 completely.
- [x] Read the owning memory notes for the rows with an action; do not act on rows marked none. (The coordinator's separate memory notes are not present in this Home; `~/.sanad/memories/MEMORY.md` was read, and the audit's quoted rule text is the record.)
- [x] Confirm the files in scope: `sanad-orchestrator` (+ `references/`), `sanad-delegate`, `delegate-task-supervisor`, `sanad-agentic-developer`, `sanad-planner`, `sanad-contribution-triage`, `sanad-repository-maintainer`.

### G1 — Repeated review rejection and red test queue (25 min)
- [x] F-12: add the rework/escalation step and its owner to `sanad-orchestrator` §4 (historical; now `SKILL.md` §4 and `references/review-acceptance-merge.md`) (after two rejected rounds: critic decides re-scope or owner decision; card goes `Decision`).
- [x] F-13: add the red-queue owner and next step to `sanad-agentic-developer` §4.1 (return to the writer with the failing lane and log path; the Coordinator re-enqueues after the fix).
- [x] Check the two rules do not assign the same step to two roles. (Review rejection → critic decides, owner decides; red queue → writer fixes, Coordinator re-enqueues.)

### G2 — Tracker outage and unanswered questions (20 min)
- [x] F-14: add the D40 outage behavior to `sanad-orchestrator` §7 (historical; now `references/setup-modes-machines.md`) (last snapshot marked stale; the owner chooses continue or wait), or point to the one place that already states it.
- [x] F-15: add the no-answer rule to `delegate-task-supervisor` (repeat in the status report after N minutes; the task stays parked; the owner may cancel).

### G3 — Owner queue and multi-machine (25 min)
- [x] F-16: declare the status form's `Decisions needed` the mirror of the single owner queue and make the other surfaces pointers (O-5): Decision cards in tracker mode, the checklist waiting section in local mode.
- [x] F-17: state the tag rule (D52), and what is per machine versus shared (worktrees and test queue per clone/machine, environments per machine, tracker and plan branch shared). The "remote agents in local mode" policy is delegated to the owner's existing `Remote devices` checklist line; the orchestrator says a Remote Agent is an execution location, not a second work state.

### G4 — One vocabulary and one source (25 min)
- [x] F-19: one role list with aliases and badge role codes per O-6; update the template and the badge sections.
- [x] F-20: keep the recovery policy in `sanad-delegate` §7.4 and replace the other two copies with pointers.
- [x] F-25: delete the duplicated session-pin paragraph in `delegate-task-supervisor` and renumber §4 (4.1, 4.2, 4.3, 4.4).

### G5 — Memory-only workflow rules (20 min)
- [x] F-21: worktree/branch removal only after the task's merge is confirmed and the plan-branch push is green.
- [x] F-22: add the plan-branch rules (no per-task PRs, no plan ruleset or CI trigger, CI never gates task starts, one task per push, a red run goes back to the same executor) to §5.6 (historical; now `references/review-acceptance-merge.md` "Task versus plan").
- [x] F-23: add the Arabic-title-first reference rule to §3.2 (title first, then the number, never a bare number). The memory note's stale §1.1 pointer lives outside this repository and is history after D50; it was not edited.
- [x] F-24: add the owner-choices sentence to §7 (historical; now `references/setup-modes-machines.md`) (changeable operating choices live in Decisions in force; permanent generic rules in the skill) and cap the Decisions table cell at one line plus a pointer.

### G6 — Reading load, measurability, portability (25 min)
- [x] F-26: define the minimum re-read set after compaction (`sanad-orchestrator` §1–§7 (historical; now the full short `sanad-orchestrator/SKILL.md`) + the checklist + the task file) and record the recomputed Coordinator load. Do not split a skill (D55 assigns trimming to T35). Coordinator SKILL.md load: 160,827 chars after this task (158,291 at the task base); the minimum re-read set is about 45k (brief + `sanad-orchestrator` §1–§7 + checklist 8,689 + task file).
- [x] F-27: add the missing Timing rows for every role that takes a seat and state the others out of scope (O-10), and add one role → output → done table.
- [x] F-18: replace hardcoded Sanad paths in generic skills with artifact names plus the Sanad path as an example.

### G7 — Verify and close (15 min)
- [x] Recompute the Coordinator load from `agent/skill_roles.json` and record the new number in this task file. (160,827 chars across the 7 Coordinator SKILL.md files.)
- [x] Grep the removed sentences to prove no copy is left. (No match for the removed model rule, 20-line repair rule, merge-commit line or §4.5 heading; the session-pin paragraph appears once.)
- [x] `AUDIT.md` finding IDs F-12..F-27 each closed, blocked with a reason, or moved to an owner decision. (All closed; O-6, O-10 and D52 applied, and F-23's stale memory pointer is history outside the repository.)
- [x] Task file gates ticked and committed after each gate.

## Acceptance Criteria

- [x] Given each failure path in `AUDIT.md` §3.1, when the skills are read, then an owner and a recovery step are named (or the gap is an owner decision). (Provider limit and crash: `sanad-delegate` §7.4 + supervisor follow; review rejection F-12; red queue F-13; tracker outage F-14; compaction §1 re-read set.)
- [x] Given a workflow rule in the memory table with an action ID, when the change lands, then the rule is in its owning skill and the memory note is only history. (O-8's Arabic reply is recorded as an owner preference in the checklist user section per D54.)
- [x] Given the role vocabulary, when the manifest, the template and the skills are compared, then the same roles and codes appear everywhere or an alias is stated, per O-6.
- [x] Given the Coordinator role, when its manifest skills are summed, then the new load is recorded and the re-read set is smaller than the full role load. (160,827 vs ~45k.)

## Definition of Done

- [x] Analyzer/tests: not applicable (documentation-only); the repository markdown/doc checks that exist on the plan branch were run or their absence stated. (Ran: governance validation, plan-number check, `git diff --check`, supervisor tests, bundled-skills generator check and test.)
- [-] One source per fact: every duplicated rule removed except the owning copy; no new duplicate.
- [x] Task plan moved to `docs/plans/tasks/done/` and `docs/llms.txt` updated.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---|---|---|---|

Estimate vs actual: time -; lines -; weight -; review rounds -

> Archived before the closed-gates guard. Items marked `[-]` were not ticked when this file was
> archived; the mark records that, not that they were done.
