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
on one `fs.watch` event (plus a single initial rescan); a missing usable watcher notification stranded it
until the deadline. The load run did not trace whether that notification was coalesced or dropped. `waitForRunCompletion` had the same event-only wait with a 60 s deadline.

This is a product defect a user meets, not a test that waits on a clock: the worker's own request
inbox already states the contract ("a missed filesystem event must not strand a cancelled or
closed run until its deadline") and keeps a 500 ms bounded rescan; the requester side did not.

## Locked decisions and scope

- Keep the watcher as the fast path and add the same 500 ms bounded rescan as the contract on both
  requester-side waits (`sendControlRequest`, `waitForRunCompletion`). Read once more at each
  deadline before reporting a timeout; a failed PID probe does not prove that the process died.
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
- [x] Full supervisor suite green 3 times in a row with durations (see Current status).
- [x] Merge the latest local `main`, rerun the affected tests (`single_instance_test.mjs` 5 passed, 2.9 s).
- [x] Move this file to `docs/plans/tasks/done/` and update `docs/llms.txt`.

## Acceptance Criteria
- [x] The deterministic reproduction fails before and passes after the fix.
- [x] The writer's full supervisor suite passes 3 times in a row.
- [ ] No growth in full-suite wall time: not established by the load-sensitive runs below.
- [x] No deadline, retry, skip, or assertion is weakened.

## Definition of Done
- [x] Focused tests pass; no unrelated files changed.
- [x] Task plan moved to `docs/plans/tasks/done/` and `docs/llms.txt` updated.

## Current status

Functional gates closed on `fix/156-stale-record-test`; full-suite wall-time comparison remains unverified.

- Deterministic reproduction: fails before (15.2 s acknowledgement deadline), passes after (1.9 s);
  with only the completion rescan removed it fails at 60.9 s.
- Bounded load reproduction: 3 of 40 iterations timed out before, 0 of 60 after.
- Independent review: removing both rescans reproduced the 15.38 s acknowledgement failure.
  With a rescan delayed beyond each deadline in isolated fixtures, both waits failed before the
  final-read repair and passed after. Unmodified focused runs: 5 single-instance tests in 2.95 s;
  20 control tests in 32.65 s.
- Full supervisor suite (15 files, `--test-concurrency=1`), all green: baseline before the change
  281.8 s / 236 tests and 331.7 s (paired, under the landing-queue load); after the change 308.1 s,
  419.1 s, 393.9 s, and 299.1 s / 237 tests. Concurrent landing-queue activity (load average 4–5)
  prevents attributing that spread. The new test took 1.9 s; the focused file took 0.8 s before and
  2.9 s after.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---|---|---|---|

Estimate vs actual: time -; lines -; weight -; review rounds -
