---
title: "Task 142 T33 — Tracker Capability Reference"
description: "What a tracker must or should offer for the agentic workflow, with a fallback per missing capability and a yes/no checklist for choosing one (D48)."
status: active
base_branch: plan/142-agentic-workflow
merge_into: plan/142-agentic-workflow
size: S
weight: 2
estimate_lines: 140
estimate_time: "45m"
estimate_rationale: "S because it is one reference file, two pointer sentences, and a task record; weight 2 because the capability list must stay neutral (D1) and consistent with eleven required and seven preferred workflow decisions while naming no product."
---

# Task 142 T33 — Tracker Capability Reference

## Goal

The coordinator skill ships an on-demand reference of what a tracker must or should offer for this workflow, every capability naming the decision it serves and the fallback when it is missing, ending with a short yes/no checklist the coordinator walks through with the user when a tracker is chosen; the coordinator and Planner skills point to it where they first talk about the tracker.

## Locked Decisions and Scope

- D48 is settled and is not reopened: two sections, Required then Preferred, one row per capability with the decision it serves and the fallback when missing, then the yes/no checklist. The mapping of each capability to the tracker actually used stays in the machine-local onboarding document (T5).
- D1: the repository text names no tracker product, identifier, endpoint, command, or private value. The reference says "the tracker" and points to the machine-local onboarding document.
- D33: the reference is agent-facing detail, so it is English only; the owner's language appears only as the right-to-left display capability. No Arabic literal.
- Cite the owning decision (`D2`, `D9`, and so on) instead of restating its rule text; the owning skills keep the full rules.
- Exactly ONE pointer line in each of `.agents/skills/sanad-orchestrator/SKILL.md` and `.agents/skills/sanad-planner/SKILL.md`, at the paragraph where each first talks about the tracker; no other skill text changes.
- `sanad-orchestrator` is bundled, so regenerate the bundled output from `agent/` and run its test in the same change.
- Out of scope: the onboarding document itself (T5), the tracker CLI (T25), the board setup, and any change to the D2/D9 workflow rules.
- Local mode: never run `gh`, never push to `origin`; back up this branch to `gitlab` after each gate.

## Gates

### G0 — Task record (10 min)
- [x] Read D1, D33, D48 and the T33 row in `docs/plans/142-agentic-workflow.md`.
- [x] Confirm `docs/plans/tasks/142-t33-tracker-reference.md` is free, then write and commit it; back up to `gitlab`.

### G1 — Capability reference (25 min)
- [x] Create `.agents/skills/sanad-orchestrator/references/tracker-capabilities.md`: a short intro, the Required table (API with per-user limited-scope keys, signed webhooks, custom statuses with free transitions, Decision card type, field types, case-insensitive tags, subtasks and blocking, authored comments, attachments, saved queries, import/export/backup), the Preferred table (manual order, board view, phone notifications, right-to-left display, custom task numbers, event aggregation, self-hosting or data ownership), then the yes/no checklist.
- [x] Every row names the capability, the decision it serves, and the fallback; the intro and the checklist say the mapping to the tracker in use lives in the machine-local onboarding document.
- [x] Scan the file: no product name, endpoint, command, private value, absolute path, or Arabic literal.

### G2 — Pointer lines (10 min)
- [x] Add one pointer line in `sanad-orchestrator/SKILL.md` and one in `sanad-planner/SKILL.md`, where each first talks about the tracker, to read the reference on demand when a tracker is chosen or onboarded.
- [x] Review the two diffs: no other tracker text changed.

### G3 — Verification and delivery (15 min)
- [x] From `agent/`: `fvm dart run tool/generate_bundled_skills.dart`, then `set -o pipefail; TMPDIR=/Volumes/Storage/development/.tmp-tests fvm dart test test/tool/generate_bundled_skills_test.dart 2>&1 | tail -5`.
  Evidence: the generator wrote 8 skills and 65 files; the test printed `12` tests passed (`All tests passed!`) and exit 0.
- [x] `LANG=en_US.UTF-8 ruby scripts/community/validate_governance.rb` passes; neutrality grep over the changed files is clean; `git diff --check` is clean.
  Evidence: `Governance artifacts valid: 43 labels, 27 YAML files, 3 contribution skills, 1 repository maintainer skill, 17 skill role records.`; no product name, endpoint, absolute path, or non-ASCII literal in the new reference or the two pointer lines; `git diff --check` silent.
- [x] Merge the latest `plan/142-agentic-workflow`, rerun the checks, move this file to `docs/plans/tasks/done/`, update `docs/llms.txt`, commit, and push the branch to `gitlab`.

### G4 — Review round 2 (15 min)
- [x] The Decision-card checklist asks only for a dedicated Decision card type, so a `no` leads to the tag-and-link fallback row or `local` mode.
- [x] The import/export/backup fallback is split: missing import → an owner-approved manual import path or `local` mode; missing native backup → the inbox event log plus a one-time export when export exists; no usable baseline export → `local` mode. T6 is cited beside D28.
- [x] The Planner pointer is one source line.
  Evidence: reviewer findings 1–3 fixed in `.agents/skills/sanad-orchestrator/references/tracker-capabilities.md` and `.agents/skills/sanad-planner/SKILL.md`.
- [x] From `agent/`: the bundled generator `--check` matches and `test/tool/generate_bundled_skills_test.dart` passes; the governance validator and `git diff --check` pass; the branch is merged with the latest plan branch and backed up to `gitlab`.
  Evidence: the generator reported `8 skills, 65 files` valid; the test printed `12` tests passed (`All tests passed!`), exit 0.

## Acceptance Criteria

- [x] Given the reference file, when read, then it has exactly two capability sections (Required, Preferred), and every row names the capability, the decision it serves, and the fallback when it is missing.
- [x] Given a user choosing a tracker, when the checklist is walked, then every item is answerable yes or no, a `no` on a Required item leads to its fallback or `local` mode, and a `no` on a Preferred item leads only to its fallback.
- [x] Given any changed repository file, when scanned, then it contains no tracker product name, identifier, endpoint, command, or private value, and the mapping pointer names the machine-local onboarding document.
- [x] Given the coordinator and Planner skills, when read, then each has exactly one pointer line and no other tracker text changed.
- [x] Given the bundled skill output, when regenerated, then it matches the committed file and the generator test passes; the governance validator passes.

## Definition of Done

- [x] Capability reference, the two pointer lines, the regenerated bundled skill, and this task record are committed.
- [x] Bundled generator test, governance validator, neutrality grep, and `git diff --check` are green.
- [x] Task file moved to `docs/plans/tasks/done/`, `docs/llms.txt` updated, and the branch backed up to `gitlab`.
