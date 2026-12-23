---
title: "762: background limits and approvals details"
status: "in_progress"
current_gate: "G0"
remaining_estimate: "100%"
priority: "normal"
parent_plan: "../252-background-tools.md"
depends_on: "252e"
base_branch: "plan/252-background-tools"
merge_into: "plan/252-background-tools"
size: M
weight: 5
estimate_time: "4h"
estimate_lines: 320
estimate_rationale: "M by six small findings across four owners; weight 5 because a wrong deadline or approval state can stop a command early or hold the queue."
---

# 762 - Background limits and approvals details

## Goal

Close the six "After the merge" findings of the 252e review (card 391): a moved
permission wait is an awaiting_user task, an interactive timeout reaches the
model as a timeout, every background-capable tool is announced, the durable
deadline follows an approval pause, argument notes also reach a foreground
result, and the parallel path shares the sequential wrapper.

## Locked decisions and scope

- Least code: extend the existing owners; no new path, setting or event.
- Card 274's branch (`feat/741-restart`) is read only: its files are not changed.
- A point that is not a defect gets one line and no code.
- One red test per point, extending the owning existing test file.

## Gates

### G1 - A moved permission wait is awaiting_user
- [x] **Red:** a moved call waiting for an approval is `awaiting_user`, holds no queue hold and its durable row says `awaiting_user`; after the answer it runs and holds again.
- [x] **Implement:** mark the wait from the existing approval hooks and restore it when the wait ends.
- [x] **Green:** the registry timer test.
- [x] **Commit:** `fix(252e): mark a waiting approval as awaiting the user`

### G2 - An interactive timeout is a timeout, not an execution error
- [x] **Red:** a question or secret card ended by the task deadline reaches the model with a timeout code, not `execution_failed`.
- [x] **Implement:** the card reports why it was cancelled and the coordinator maps it to the typed result.
- [x] **Green:** the interactive card test.
- [x] **Commit:** `fix(252e): report an interactive timeout as a timeout`

### G3 - Every background-capable tool is announced
- [x] **Red:** the capability block lists `system_ask_user` and `system_request_secret` beside `shell_execute`.
- [x] **Implement:** extend the build-static name list.
- [x] **Green:** the background contract test.
- [x] **Commit:** `fix(252e): announce every background-capable tool`

### G4 - The durable deadline follows the approval pause
- [x] **Red:** after a pause and a resume the stored `deadline_at` is the current deadline, not the pre-approval one; a restart reconciles from it.
- [x] **Implement:** rewrite the row from the monotonic budget on pause and resume.
- [x] **Green:** the injected-clock timer test. The forward clock-step test now asserts the recorded deadline is never shortened instead of the old stale value.
- [x] **Commit:** `fix(252e): keep the stored deadline current across an approval`

### G5 - Argument notes reach a foreground result
- [x] **Red:** a wrong-typed reserved value is noted, and a clamped or wrong value is one short line on a call that finishes in the foreground.
- [x] **Implement:** note an unreadable value and prepend the notes to every foreground result.
- [x] **Green:** the argument test and the registry timer test.
- [x] **Commit:** `fix(252e): tell the model about reserved arguments in front`

### G6 - One wrapper on both execution paths
- [x] **Red:** a background-capable call in a parallel batch moves, emits its background block, and never receives a reserved argument.
- [x] **Implement:** route the parallel path through the sequential wrapper and drop the unused bridge timeout.
- [x] **Green:** the parallel coordinator test.
- [x] **Commit:** `fix(252e): share one wrapper across both execution paths`

### G7 - Verification and landing
- [x] Focused tests, analyzer and package guards pass; landing checks run once.
- [x] The latest `plan/252-background-tools` is merged.
- [ ] **Commit:** `docs(762): record the background details work`

## Acceptance Criteria

- [ ] Each of the six findings has one test that fails before the change and passes after it.
- [ ] No new event, setting or execution path is introduced.
- [ ] Card 274's files are unchanged.

## Definition of Done

- [ ] Analyzer and focused tests pass through `sanad-dev test`; guards pass with their durations.
- [ ] `docs/technical/background_tools_runtime.md` states in one line that the stored deadline is rewritten on an approval pause and resume.
- [ ] The task file stays in `docs/plans/tasks/` until the plan lands it; no push, no PR.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | 6982859f-48cb-4025-9821-1326b7d332bf/subq-savant-1.4-free (terminal) | 28.0 | 0.0 | - | route terminal-only |
| reviewer r1 [review-762-background-details] | 6982859f-48cb-4025-9821-1326b7d332bf/deepseek-v4.1-flash (terminal) | 12.0 | 0.0 | - | route terminal-only |

Estimate vs actual: time 240m vs 40.4m wall; lines 320 vs -; weight 5 vs -; review rounds 1
