---
base_branch: main
merge_into: main
size: S
weight: 2
estimate_lines: 60
estimate_time: 30m
estimate_rationale: "S by files touched (two scripts, one test file); weight 2 by one reproduction and one regression test."
---
# Follow Rescan: a Dropped Watch Event Must Not Freeze the View

## Goal
`timeline --follow`, `logs --follow`, and the worker's timeline observer keep printing new lines when no filesystem notification arrives, by rescanning beside the watcher.

## Gates
- [x] G0: fix `followFiles` (`supervisor-views.mjs`) and `observeTimeline` (`supervisor-worker/timeline.mjs`) with the existing `WAIT_RESCAN_MS` rescan; clear the timer at every exit.
- [x] G1: extend `test/supervisor_test.mjs`: with the watcher stubbed to deliver no event, new lines appear within a second, once and in order.
- [x] G2: regenerate the bundled skill, merge main, rerun the test, tick gates, move to `done/`, index in `docs/llms.txt`.

## Acceptance
- [x] No event: appended lines are consumed, never duplicated or lost, including after multibyte text.
- [x] Rescan timers do not keep a process alive on their own.
- [x] Production change stays within the 25-line ceiling.

## Timing
| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---|---|---|---|
Estimate vs actual: time -; lines -; weight -; review rounds -
