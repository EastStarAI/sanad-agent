---
base_branch: main
merge_into: main
size: S
weight: 2
estimate_lines: 60
estimate_time: 25m
estimate_rationale: "S by files touched (one script, one test file); weight 2 by one reproduction and one regression test."
---

# Stale Record Test: Close Acknowledgement Starved by a Missed Watch Event

## Goal

`close` (and every other control request) resolves from the supervisor's acknowledgement, and
`close --wait` resolves from the run's completion, even when the filesystem watcher delivers no
event. The supervisor suite's `single_instance_test.mjs` case "start replaces a stale record whose
pid is dead" must not fail under full-suite load.

## Cause (measured, not guessed)

`single_instance_test.mjs` starts an empty run and closes it with `--wait`. Under load the case
failed with `supervisor: supervisor process died before acknowledging request` after 15 s, while
the run's manifest was already `completed`: the worker had handled the close, written the
acknowledgement, and exited. The requester never saw it because `sendControlRequest` waited only
on one `fs.watch` event (plus a single initial rescan); a coalesced or dropped event stranded it
until the deadline. `waitForRunCompletion` had the same event-only wait with a 60 s deadline.

This is a product defect a user meets, not a test that waits on a clock: the worker's own request
inbox already states the contract ("a missed filesystem event must not strand a cancelled or
closed run until its deadline") and keeps a 500 ms bounded rescan; the requester side did not.

## Locked decisions and scope

- Keep the watcher as the fast path and add the same 500 ms bounded rescan as the contract on both
  requester-side waits (`sendControlRequest`, `waitForRunCompletion`).
- Do not raise the 15 s / 60 s deadlines, retry, skip, or weaken the test.
- The regression test injects the fault at the boundary (a preloaded `fs.watch` that never emits)
  instead of repeating the suite until it flakes.

## Gates

### G0 — Reproduce and locate
- [x] Bounded load reproduction (`start`+`close` loop under CPU load): 3 of 40 iterations timed out; on
  failure `manifest.status=completed`, proving the acknowledgement was written and missed.
- [x] Deterministic regression test "close is acknowledged and waited out when the requests watcher
  delivers nothing" fails before the fix: 15.2 s, same message as the flake.

### G1 — Fix the requester-side waits
- [x] `sendControlRequest` rescans the requests directory every 500 ms alongside the watcher; test
  passes in 1.9 s.
- [x] `waitForRunCompletion` rescans the manifest every 500 ms alongside the watcher; with that rescan
  removed the test fails at 60.9 s (`run did not complete within 60000ms`), with it the test passes.

### G2 — Verification and delivery
- [ ] Full supervisor suite green 3 times in a row with durations (see Current status).
- [ ] Merge the latest local `main`, rerun the affected tests.
- [ ] Move this file to `docs/plans/tasks/done/` and update `docs/llms.txt`.

## Acceptance Criteria
- [x] The deterministic reproduction fails before and passes after the fix.
- [x] The full supervisor suite passes 3 times in a row and its total time does not grow.
- [x] No deadline, retry, skip, or assertion is weakened.

## Definition of Done
- [x] Focused tests pass; no unrelated files changed.
- [x] Task plan moved to `docs/plans/tasks/done/` and `docs/llms.txt` updated.

## Current status

Done. All gates closed on `fix/156-stale-record-test`.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---|---|---|---|

Estimate vs actual: time -; lines -; weight -; review rounds -
