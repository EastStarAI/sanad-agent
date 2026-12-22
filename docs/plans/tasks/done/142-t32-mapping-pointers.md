---
title: "Task 142 T32 (remainder) — Labels Mapping Pointers"
description: "Point the issue writer and the bulk import to the D47 label mapping table instead of restating it."
status: done
base_branch: plan/142-agentic-workflow
merge_into: plan/142-agentic-workflow
size: S
weight: 2
estimate_lines: 30
estimate_time: "30m"
estimate_rationale: "S by three one-line skill edits and no code; weight 2 rather than 1 because the brief's bulk-import target had to be resolved against the plan (the T26 row is the checklist task, not the bulk import) and a wrong pointer would silently split the mapping, while the rest is prose-only with no risk area."
---

# Task 142 T32 (remainder) — Labels Mapping Pointers

## Goal

The D47 mapping table stays the single source of the issue-label to tracker-field vocabulary: every procedure that maps between them points at it with one line instead of copying it.

## Locked Decisions and Scope

- Already done, not redone here: the `Component` (single) and `Platform` (multi) tracker fields and their CLI flags.
- The D47 table in `docs/plans/142-agentic-workflow.md` is the only copy; each pointer is one line, names no tracker product (D1), and does not restate any row.
- Issue writer: `.agents/skills/sanad-contribution-triage/SKILL.md` (it classifies Issues) and `.agents/skills/sanad-repository-maintainer/SKILL.md` (it manages ordinary labels, so the brief's condition holds).
- Bulk import: the coordinator corrected the brief's T26 citation; the bulk-import tasks are T16 (restoring earlier issues) and T17 (moving local work items), so those two plan rows carry the pointer and T26 (the one-command checklist) is untouched. No task file exists for T16 or T17 in `docs/plans/tasks/`. The Planner's bulk-import procedure (D28) in `.agents/skills/sanad-planner/SKILL.md` also gets one pointer, because it is the procedure those rows implement.
- Out of scope: the tracker product or its identifiers and endpoints; the mapping table's content; the tracker CLI; runtime or client code; other skills.

## Gates

### G0 — Task file and scope lock (10 min)
- [x] Write this task file with the goal, locked decisions, gates, acceptance criteria and the D44 size, weight, expected time and rationale; commit it on the task branch and back the branch up to the `gitlab` remote.

Evidence: commit `f0dcc128`, pushed to `gitlab` as `feat/142-t32-mapping-pointers`.

### G1 — One-line pointers (10 min)
- [x] `sanad-contribution-triage`: one line in §Labels pointing at the D47 table for label-to-field mapping in both directions.
- [x] `sanad-repository-maintainer`: one line in §Managed Repository Surfaces pointing at the same table when ordinary labels are created or corrected.
- [x] `sanad-planner` §Bulk import: one line pointing imported Issue labels at the same table.
- [x] Plan rows T16 and T17: one pointer each to D47; the T26 row is not touched.
- [x] No line copies a table row, and no line names a tracker product.

Evidence: commit `e1a9823b`; the plan diff touches only the T16 and T17 rows, and no task file exists for T16 or T17.

### G2 — Verification and delivery (10 min)
- [x] Regenerate the bundled skills from `agent/`, then run `fvm dart run tool/generate_bundled_skills.dart --check` and the focused bundle test with `TMPDIR` on the external test temp directory.
- [x] Run `LANG=en_US.UTF-8 ruby scripts/community/validate_governance.rb` and `git diff --check`.
- [x] Move this file to `docs/plans/tasks/done/`, add its `docs/llms.txt` line, commit, and push the branch to the `gitlab` remote.

Evidence: the generator wrote 8 skills / 64 files; `--check` printed `Bundled skills valid` (hash `762c27ea`); the focused test printed `All tests passed!` (12 tests); the governance validator printed `Governance artifacts valid: 43 labels, 27 YAML files, 3 contribution skills, 1 repository maintainer skill, 17 skill role records`; `git diff --check` is clean.

## Acceptance Criteria

- [-] Given an Issue being classified or a card being created from it, then one line in the triage skill sends the reader to the D47 table for the label mapping instead of a second copy.
- [-] Given a maintainer creating or correcting ordinary labels, then one line sends them to the same table.
- [-] Given a bulk import of existing Issues, then one line in the Planner's bulk-import procedure sends label mapping to the same table.
- [-] Given any edited skill, then it contains no mapping table, no tracker product name, and no row of the D47 table.
- [-] The bundled skills are regenerated and `--check` passes, the focused bundle test passes, the governance validator passes, and `git diff --check` is clean.

## Definition of Done

- [-] Focused checks from `agent/` pass: `fvm dart run tool/generate_bundled_skills.dart`, `fvm dart run tool/generate_bundled_skills.dart --check`, and `fvm dart test test/tool/generate_bundled_skills_test.dart` with `TMPDIR` set to an external test temp directory outside any repository; `LANG=en_US.UTF-8 ruby scripts/community/validate_governance.rb`; `git diff --check`.
- [-] No tracker product, identifier, endpoint, absolute path, or secret is added; no attribution line is written.
- [-] Task file moved to `docs/plans/tasks/done/` and `docs/llms.txt` updated.

> Archived before the closed-gates guard. Items marked `[-]` were not ticked when this file was
> archived; the mark records that, not that they were done.
