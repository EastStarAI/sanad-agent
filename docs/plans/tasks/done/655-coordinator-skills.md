---
title: Move generic coordinator and delegation procedures into skills; enforce the done/ move; bundle coordinator skills
issue: 655
status: done
---

# Task 655 — Coordinator skills, done/ move, bundled coordinator skills

## Goal

Move generic coordinator and delegation procedures from one coordinator's private notes into the public skills (`sanad-orchestrator`, `delegate-task-supervisor`, `sanad-delegate`, and the owning project skills), make the `done/` move a mandatory delivery and merge step, clean up the 12 merged-but-unmoved task plans, and bundle the three coordinator skills into the Agent.

## Locked decisions and scope

- Docs and skills only. The one allowed code change is the bundled-skill generator skipping a skill's `test/` and `evals/` folders, with test coverage.
- Ported rules are generic English: no provider ids, no home paths, no test-environment names or ports, no user names, no private repository details.
- The checklist template in `sanad-orchestrator` carries structure only (sections, placement table, no-growth rules, size caps, archive-before-edit), never private content.
- The task-plan template (`sanad-agentic-developer` §2) gains a mandatory last delivery item: `git mv` the task file to `docs/plans/tasks/done/` (plans to `docs/plans/done/`) and update `docs/llms.txt`.
- `sanad-pull-request-lifecycle` and `sanad-repository-maintainer` state that move as a merge precondition.
- `agent/bundled_skills.json` gains `sanad-delegate`, `delegate-task-supervisor` (without `test/` and `evals/`), and `sanad-orchestrator`; first-party entries use this repository as upstream and the repository license.
- No duplicate rule text across skills; cross-reference instead.
- No attribution lines.
- Out of scope: supervisor code that strips route flags on `continue`.

## Gates

### G0 — Task file and draft PR
- [x] Task file written in the §2 format with all gates
- [x] Branch `docs/655-coordinator-skills`, first commit, Draft PR opened with `Closes #655` and mandatory labels

### G1 — `sanad-orchestrator` generic coordinator SOP and checklist template
- [x] Stage order and acceptance rules (completed ≠ accepted; implement → review → coordinator verification → live or test-provable → exact-head CI → merge)
- [x] Situation check, communication and evidence rules, study-worthiness with the coordinator-closable / owner-only decision split
- [x] Seat utilization, review triggers, flaky-test and safety rules, one worktree per task, task-versus-plan branch model
- [x] Checklist template: sections, "where information goes" table, no-growth rules, size caps, archive-before-edit
- [x] Pointers to `delegate-task-supervisor` and `sanad-delegate` for command detail
- [x] "In another project, use that project's developer skill instead" next to every `sanad-agentic-developer` mention

### G2 — `delegate-task-supervisor` and `sanad-delegate` additions
- [x] Supervisor: outage recovery pinned to the same session with a one-word continue brief, `turn_in_flight` follow, one daemon session per task, watcher discipline, incident-regression rule
- [x] Delegate: `session retry --provider --model` only while blocked or waiting, healthy running turn cannot switch silently, context-share measurement, `session compact`, route-flag semantics

### G3 — Delivery `done/` move and migrated project-skill rules
- [x] `sanad-agentic-developer` §2 template gains the last delivery item (`git mv` to `done/` + `docs/llms.txt`)
- [x] Merge precondition in `sanad-pull-request-lifecycle` and `sanad-repository-maintainer`
- [x] Migrated project rules placed in their owning project skill without duplication (merge order, protected labels, releases, performance-first, live-tester, environment/verification, no migration for unshipped features)

### G4 — Move the 12 merged task files to `done/`
- [x] Confirm each PR is merged, then `git mv` 416, 442, 613, 614, 615, 616, 622, 633, 635, 636, 644, 649 to `docs/plans/tasks/done/`
- [x] `docs/llms.txt` paths updated for moved files

### G5 — Bundle the three coordinator skills
- [x] Bundled-skill generator excludes a skill's `test/` and `evals/` folders (manifest option) with test coverage
- [x] `agent/bundled_skills.json` gains `sanad-delegate`, `delegate-task-supervisor`, `sanad-orchestrator` as first-party skills
- [x] `generated_bundled_skills.dart` regenerated
- [x] `agent/test/tool/generate_bundled_skills_test.dart` and bundled-skill tests pass, one test process per run

### G6 — Final hygiene and delivery
- [x] No duplicate rule text across skills (cross-references only)
- [x] Grep of the diff for private terms (coordinator home paths, test-environment names, provider ids, user names) is empty
- [x] This task file moved to `docs/plans/tasks/done/`
- [x] Latest `origin/main` merged, pushed, PR marked ready

## Acceptance Criteria

- [-] Each listed procedure exists once in its owning skill and other skills cross-reference it.
- [-] The task template, PR lifecycle, and maintainer skill require the `done/` move; the 12 files are moved and `docs/llms.txt` updated.
- [-] The bundled-skill generator test passes with the three skills and does not bundle the supervisor's `test/` or `evals/`.
- [-] The diff contains no private or machine-specific information.

## Definition of Done

- [-] Focused analyzer and bundled-skill tests pass with bounded output.
- [-] `docs/llms.txt` reflects moved task files.
- [-] Graphify index updated after code/skill edits when the graph exists.
- [-] Draft PR marked ready after CI and review evidence.

> Archived before the closed-gates guard. Items marked `[-]` were not ticked when this file was
> archived; the mark records that, not that they were done.
