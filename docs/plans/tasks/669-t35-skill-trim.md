---
title: "Task 142 T35 — Trim the delegation skills to role-focused main files"
description: "Trim delegate-task-supervisor and sanad-delegate per D55 so each main file is about 10–15 KB of role rules and tool usage with details moved into on-demand skill references, no rule lost, and land D57 once in the owning task-plan rules."
status: active
current_gate: delivery
remaining_estimate: "merge the latest plan branch, rerun checks, move to done/, update docs/llms.txt, back up to gitlab"
base_branch: plan/142-agentic-workflow
merge_into: plan/142-agentic-workflow
size: M
weight: 5
estimate_lines: 420
estimate_time: "3h"
estimate_rationale: "M by two large skills rewritten into main files plus references and one rule landed in a third skill; weight 5 because every normative line of 78 KB of originals must be accounted for in a before/after rule inventory, and the bundled generator must be regenerated."
---

# Task 142 T35 — Trim the delegation skills to role-focused main files

## Goal

Each delegation skill's main file is a short, role-focused contract: what the role needs, how to use its tools, and where to read details. `delegate-task-supervisor/SKILL.md` (48 KB) and `sanad-delegate/SKILL.md` (27 KB) each become about 10–15 KB, with their detailed command reference and internal explanations in on-demand reference files inside the same skill. No normative rule is lost. Plan D57 is recorded once in the owning task-plan rules.

## Locked decisions and scope

- **D55 (owner):** a skill tells its role what it needs and how to use its tools; it never explains how a tool works inside. Details move to reference files inside the skill (`references/*.md`, read on demand) or to project docs it points to.
- **D57 (owner):** when one piece of work is split into tasks that share an interface (a wire protocol, a file format, an API), the task files name one contract owner, and a joint contract test runs one side against the real other side before either task is accepted.
- Main-file target for each trimmed skill: 10–15 KB. Reference files live inside the skill directory and are bundled by the generator like every other skill file.
- No rule lost: every MUST/never/always line of both originals is listed with its location after the trim in `RULES-MAP.md`, in the run output directory, together with the KB before/after.
- Keep each skill's frontmatter `name` and `description` (the trigger is its role contract).
- Keep existing cross-references valid: `sanad-delegate` §7.3/§7.4 stay addressable.
- D57 is landed once, in `sanad-agentic-developer` §2 (the task-plan rules both planner and writer follow), and is not repeated in `sanad-planner`.
- `delegate-task-supervisor` and `sanad-delegate` are bundled skills, so regenerate `agent/lib/capabilities/skills/generated_bundled_skills.dart` after the edits.
- Local mode: never run `gh`, never push to `origin`; back up this branch to `gitlab` after each gate.

## Gates

### G0 — Task record
- [x] Confirm `docs/plans/tasks/669-t35-skill-trim.md` is free with `ruby scripts/ci/check_plan_numbers.rb`.
- [x] Write and commit this task file; back up to `gitlab`.

### G1 — Sanad Delegate trim
- [x] `sanad-delegate/SKILL.md` is 10–15 KB: the role, the invocation contract, the targeting rules, the safety rules it must obey, session continuity, and a pointer index.
- [x] `references/cli-reference.md` owns the full parameter table, the artifact formats, the operational-guarantee internals, and the source-development fallback.
- [x] `references/remote-delegation.md` owns the `sanad-client` topology, channel resolution, device/workspace discovery, execution, permissions, Home resolution, and the supervised remote form.
- [x] Cross-references from other skills still resolve.

### G2 — Delegate Task Supervisor trim
- [x] `delegate-task-supervisor/SKILL.md` is 10–15 KB: boundaries, bootstrap, workspace choice, task-preparation rules, run topology, waiting, inspection, review, and a pointer index.
- [x] `references/task-specs.md` owns the per-implementer specification examples and their validation details, plus the restart exit and reason codes.
- [x] `references/follow-and-observability.md` owns the followed-turn details, retry and restart classification, completion evidence, process-group rules, and the observability/stall detail.
- [x] `references/watch-and-events.md` owns the external event source, the linger window, the one-shot watcher rule, and the compact event summary.
- [x] `references/scripts.md` owns the included-scripts list and the test-suite note.

### G3 — D57 in the owning skill
- [x] `sanad-agentic-developer` §2 states the split-task rule once: one named contract owner and one joint contract test running one side against the real other side before either task is accepted.
- [x] No duplicate statement in `sanad-planner` or another skill.

### G4 — Rule inventory
- [x] `RULES-MAP.md` in the run output directory lists every MUST/never/always line from both originals with its location after the trim.
- [x] The same file records KB before/after for both skills.

### G5 — Verification
- [x] From `agent/`: `fvm dart run tool/generate_bundled_skills.dart --check` and `test/tool/generate_bundled_skills_test.dart` pass after regeneration.
- [x] `LANG=en_US.UTF-8 ruby scripts/community/validate_governance.rb` passes.
- [x] `ruby scripts/ci/check_plan_numbers.rb` passes.
- [x] `TMPDIR=/Volumes/Storage/development/.tmp-tests node --test .agents/skills/delegate-task-supervisor/test/*.mjs` passes.
- [x] `git diff --check` is clean.

### G6 — Delivery
- [ ] Merge the latest `plan/142-agentic-workflow`, rerun the checks, move this file to `docs/plans/tasks/done/`, update `docs/llms.txt` when needed, commit, and push the branch to `gitlab`.
- [ ] `REPORT.md` is written in the run output directory.

## Acceptance Criteria

- [ ] Given a trimmed skill, when the role reads its main file, then it finds its boundaries, the commands it uses, and where to read details, and the file is 10–15 KB.
- [ ] Given the original skills, when `RULES-MAP.md` is read, then every MUST/never/always line has an after location and none is dropped.
- [ ] Given a split task sharing an interface, when its task plan is written, then it names one contract owner and one joint contract test before either task is accepted (D57), stated once.
- [ ] The bundled generator `--check` and its test, governance, plan numbers, supervisor tests, and `git diff --check` all pass.

## Definition of Done

- [ ] Analyzer and focused tests pass at the touched boundary (bundled skills generator and its test).
- [ ] Owning documentation updated in the same change.
- [ ] Task file moved to `done/` and `docs/llms.txt` updated.
- [ ] Branch merged with the latest plan branch and backed up to `gitlab`.
- [ ] No attribution lines.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---|---|---|---|

Estimate vs actual: time -; lines -; weight -; review rounds -
