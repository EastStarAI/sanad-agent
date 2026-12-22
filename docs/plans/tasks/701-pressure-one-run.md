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
- Card 247: level 2 -> one run; level 4 and unknown refuse as today; level 1 unchanged. Rule lives in `decideTestAdmission`, shared by `sanad-dev test` and the local queue.
- "No other run" = the ledger's existing reservations under the same admission lock: `TestAdmissionLedgerDocument.outstanding` charged as `TestAdmissionReservation` by `developer_test_runner_holder.dart` and `developer_test_queue_lane_runners.dart`, one durable reservation per running run; no second counter, no new file, no new setting; a wait names the rule.

## Round 2 (coordinator decisions)
- Queue-off blocker: rejected; that switch is an explicit machine setting that already skips admission on main, and this task does not change it.
- Live-worker lane exception: not in this task; follow-up: release or reclaim a lane-exception lease on verified workload exit, not worker death.
- Killed owner: accepted; a group-less entry whose owner process is gone and whose existing marker scan finds no workload is freed at once, every other case keeps the 30-minute rule.
- Tests: a killed owner frees the next level-2 waiter in the same wait; a surviving workload keeps the charge; one cross-process level-2 race admits one then the original waiter.

## Gates
- [x] G0: task file committed.
- [x] G1 tests first, injected readings: level 2 idle admits one; a second waits then starts after the first ends; two at one instant admit one; level 2 without enough memory refuses; level 4 refuses; level 1 unchanged.
- [x] G2: shared decision caps level 2 to one run from ledger reservations.
- [x] G3: QA doc level-2 text and `docs/llms.txt` updated; changed test files and package analyzer pass with durations.
- [x] G4: round-2 killed-owner reclaim and its three tests; changed test files plus analyzer rerun with durations.

## Definition of Done
- [x] Latest main merged, tests rerun, gates ticked, file moved to `docs/plans/tasks/done/`; production diff at most 30 lines.
## Timing
| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---|---|---|---|
Estimate vs actual: time -; lines -; weight -; review rounds -
