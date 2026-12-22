---
title: "Task 680 — Reject an archived task file with an open gate"
description: "Add one docs governance check that fails when a file the branch added or moved into docs/plans/tasks/done/ still has an open gate, so a writer can no longer archive an unfinished task."
status: done
base_branch: main
merge_into: main
size: S
weight: 3
estimate_lines: 200
estimate_time: "45m"
estimate_rationale: "S by one small Ruby checker plus its fixture test and two list entries; weight 3 because the check decides whether an unfinished task is archived, and a wrong base ref would either skip the moved file or flag historical done files."
---

# Task 680 — Reject an archived task file with an open gate

## Goal

A file a branch adds or moves into `docs/plans/tasks/done/` cannot keep an open
gate (`- [ ]`); the docs governance lane fails and names the file and every open
line. Older done files stay unchecked history.

## Locked decisions and scope

- **Recorded defect (card 191).** A writer moved `docs/plans/tasks/674…` into
  `docs/plans/tasks/done/` with every gate unticked and the live proof not done.
  The orchestrator skill asks writers to tick each gate; nothing verified it.
- **Only the branch's own archive entries.** Files are selected with
  `git diff --name-status --find-renames --diff-filter=AR` against the merge
  base with `main`, so a modified old done file (status `M`) is history, and a
  move back out of `done/` is not checked.
- **Base ref reuses the existing sources.** Locally the queue candidate and a
  developer checkout have `main` (fallback `origin/main`); CI passes the same
  `BASE_SHA` from the pull-request/merge-group payload that `classify` and
  `history` already use, and the docs job checkout gets `fetch-depth: 0` like
  those jobs. No new base-ref mechanism.
- **Fenced code is not a gate.** A `- [ ]` inside a ```` ``` ````/`~~~` block is
  an example and is ignored.
- **No new tool or dependency.** Ruby and bash, beside
  `scripts/ci/check_plan_numbers.rb`.
- Local mode: no `gh`, no tracker writes, push only to `gitlab`.

## Gates

### G0 — Discovery
- [x] Read the docs governance checks (`scripts/ci/check_plan_numbers.rb`, `scripts/ci/test_plan_numbers.sh`), the queue docs lane (`scripts/sanad_dev/lib/src/developer/developer_test_queue_docs_commands.dart`, `developer_test_queue_lane_runners.dart`), the `docs-governance` job in `.github/workflows/ci.yml`, and every existing base-ref source (`BASE_SHA` in `ci.yml`, `job.base` in the queue, local `main`).
- [x] Confirm plan number 680 is free.
- [x] Write this task file.

### G1 — Check and its test
- [x] Write `scripts/ci/test_done_gates.sh` first and record it failing with no checker (`done-gate test: the current archive should pass`, exit 1).
- [x] Implement `scripts/ci/check_done_gates.rb`.
- [x] The test proves: a moved file with an open gate fails naming the file and line; ticking the gate passes; moving the file back passes; modifying an old done file with open gates passes; an item inside a fenced block is not a gate; a newly added done file with an open gate fails.

### G2 — Registration and documentation
- [x] Register the checker and its test in `testQueueDocsGovernanceCommands()`.
- [x] Add the step to the `docs-governance` CI job with `BASE_SHA` and `fetch-depth: 0`.
- [x] Document the guard in `docs/operations/continuous_integration.md`.
- [x] Run the docs governance commands locally.

### G3 — Delivery
- [x] Merge the latest local `main`, rerun the focused tests.
- [x] Move this file to `docs/plans/tasks/done/` and add its `docs/llms.txt` line.
- [x] Push the branch to `gitlab`.

## Acceptance Criteria
- [x] Given a branch that moves a task file with an open gate into `done/`, when the check runs, then it fails and names the file and the open line.
- [x] Given that gate is ticked, when the check runs, then it passes.
- [x] Given the file is moved back out of `done/`, when the check runs, then it passes.
- [x] Given an old done file with open gates is modified, when the check runs, then it passes.
- [x] Given `- [ ]` inside a fenced code block, when the check runs, then it is not a gate.
- [x] `scripts/ci/test_done_gates.sh` proves every case above.

## Definition of Done
- [x] `scripts/ci/test_done_gates.sh` and the registered docs governance commands pass.
- [x] The owning doc is updated and no new dependency is added.
- [x] Task plan moved to `docs/plans/tasks/done/` and `docs/llms.txt` updated.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | 6982859f-48cb-4025-9821-1326b7d332bf/subq-savant-1.4-free (terminal) | 12.3 | 0.0 | - | route terminal-only |
| reviewer r1 | 411a17e1-393e-4c59-b1fa-88575db044ed/deepseek-v4.1-flash (terminal) | 3.1 | 0.0 | - | route terminal-only |

Estimate vs actual: time 45m vs 15.7m wall; lines 200 vs 364; weight 3 vs -; review rounds 1
