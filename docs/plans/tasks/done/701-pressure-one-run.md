---
base_branch: main
merge_into: main
size: S
weight: 2
estimate_lines: 30
estimate_time: 45m
estimate_rationale: "One pure rule in the shared decision plus injected-reading tests."
---

# 701 - Pressure level 2 admits one run at a time

## Goal
At memory pressure level 2, admit exactly one test run at a time when the memory and CPU budget allows it, instead of refusing every run (card 246).

## Locked decisions and scope
- Card 247: level 2 -> one run; level 4 and unknown refuse as today; level 1 unchanged.
- Rule lives in `decideTestAdmission`, shared by `sanad-dev test` and the local queue.
- "No other run" = the ledger's existing reservations under the same admission lock:
  `TestAdmissionLedgerDocument.outstanding` is charged as `TestAdmissionReservation`.
  `developer_test_runner_holder.dart` (test) and `developer_test_queue_lane_runners.dart`
  (queue) both call `TestAdmissionLedger.admit`: a running run is one durable reservation.
  No second counter, no new file, no new setting; a wait names the rule as its reason.
- Out of scope: budgets, reserve formula, cost table, level 1/4 behavior.

## Gates
- [x] G0: task file committed.
- [x] G1 tests first, injected readings: level 2 idle admits one; a second waits then starts after the first ends; two at one instant admit one; level 2 without enough memory refuses; level 4 refuses; level 1 unchanged.
- [x] G2: shared decision caps level 2 to one run from ledger reservations.
- [x] G3: QA doc level-2 text and `docs/llms.txt` updated; changed test files and package analyzer pass with durations.

## Definition of Done
- [x] Latest main merged, tests rerun, gates ticked, file moved to `docs/plans/tasks/done/`.
- [x] Production diff at most 30 lines.

## Timing
| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---|---|---|---|
Estimate vs actual: time -; lines -; weight -; review rounds -
