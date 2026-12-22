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
- Queue-off blocker rejected (explicit machine setting, unchanged here); live-worker lane exception out of scope: follow-up reclaims on verified workload exit.
- Killed owner: accepted; a dead group-less owner frees its slot at once.
- Tests: a killed owner frees the next level-2 waiter; one cross-process level-2 race.

## Round 3 (critic decision)
- Decision 255: without a recorded process group, reclaim immediately on confirmed owner exit; a live or unverifiable owner keeps its reservation. No workload scan or 30-minute delay; brief orphan overlap is accepted. Reclaim for recorded process groups is unchanged.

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
|---|---|---:|---:|---|---|
| writer | 411a17e1-393e-4c59-b1fa-88575db044ed/subq-savant-1.4-free (terminal) | 22.5 | 31.2 | seat wait, rework round | 3 attempts; route terminal-only; seat wait 5.8m; rework round 25.4m |
| reviewer r1 [review-246-pressure-one-run] | a51b285d-c36d-403f-b7f1-9b8acdbd420f/gpt-6.2-sol (terminal) | 2.9 | 9.2 | seat wait | route terminal-only |
| reviewer r2 [review-246-pressure-one-run] | a51b285d-c36d-403f-b7f1-9b8acdbd420f/gpt-6.2-sol (terminal) | 3.8 | 10.5 | seat wait, rework round | route terminal-only; seat wait 0.9m; rework round 9.6m |
| reviewer r3 [review-246-pressure-one-run] | a51b285d-c36d-403f-b7f1-9b8acdbd420f/gpt-6.2-sol (terminal) | 2.7 | 28.3 | seat wait, rework round | route terminal-only; seat wait 14.3m; rework round 14m |
| critic | gemini-helium-high (terminal) | 1.7 | 5.1 | seat wait | route terminal-only |

Estimate vs actual: time 45m vs 71.2m wall; lines 30 vs 431; weight 2 vs -; review rounds 3
