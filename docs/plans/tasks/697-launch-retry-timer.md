---
base_branch: main
merge_into: main
size: S
weight: 3
estimate_lines: 70
estimate_time: 45m
estimate_rationale: "S by one timer path in the launcher plus one deterministic launcher test; weight 3 because a forgotten relaunch strands a task silently until a coordinator notices."
---

# Task 697 — Re-arm an early launch-retry timer

## Goal

A spawn that exits 78 before a healthy daemon is always relaunched after its
backoff, even when the timer fires up to a millisecond before the wall-clock
deadline.

## Locked decisions and scope

- **Recorded defect (card 241, PR 663 evidence).** The launch-retry timer is
  armed once. When it fires early, `launchAvailable` still refuses the task
  because `launchRetryAt` is ahead, and nothing arms again: the journal stops at
  running→queued and the task waits forever.
- **One path.** The timer callback re-arms itself for the remaining time; the
  test-clock branch keeps its bounded 20 ms poll on that same callback instead
  of owning a second timer path.
- **No longer timeout, no rerun, no polling loop.** The relaunch happens at the
  deadline; the re-arm waits exactly the remaining backoff.
- **Auto retry is fixed only if it shares the hole.** It is deadline-driven by
  the monitor tick, which re-evaluates `planAutoRetry` every tick; confirm that
  and record the result instead of touching it.
- **Scope.** `supervisor-worker/launcher.mjs` and its tests only; the retry
  policy values do not change.

## Gates

### G0 — Discovery
- [ ] Confirm the early-fire hole by reading `scheduleLaunchRetry` and
      `launchAvailable`, and confirm auto retry is re-evaluated by the monitor
      tick rather than a one-shot timer.

### G1 — Red-first test
- [ ] A deterministic launcher test fires the launch-retry timer early and
      asserts it re-arms and relaunches: red on the unfixed launcher, green with
      the fix.

### G2 — Fix and verification
- [ ] The timer callback re-arms for the remaining time (the test clock keeps
      its 20 ms poll), and the launch-retry test passes 20 consecutive runs plus
      the auto-retry tests.
- [ ] Regenerate the bundled skill if a bundled file changed, and its `--check`
      passes.
- [ ] The focused Node tests pass, with durations recorded.

### G3 — Delivery
- [ ] Latest local `main` merged and the focused tests rerun.
- [ ] This file moved to `docs/plans/tasks/done/`, `docs/llms.txt` and the
      owning supervisor document updated.
- [ ] `LC_ALL=en_US.UTF-8 ruby scripts/ci/check_done_gates.rb main` passes and
      `REPORT.md` is written.

## Acceptance Criteria
- [ ] Given a launch-retry timer that fires before `launchRetryAt`, when it
      fires, then a new timer is armed for the remaining time and the task is
      relaunched at the deadline.
- [ ] Given a cancelled task, when the timer fires, then no relaunch happens.
- [ ] The fix adds no fixed delay to the test and no polling loop in production.

## Definition of Done
- [ ] Focused launch-retry/auto-retry tests green with durations recorded; the
      launch-retry test repeated 20 times.
- [ ] The owning document states the re-arm rule; no other doc became stale.
- [ ] No secrets, absolute paths, attribution lines, or runtime start/stop.
- [ ] Task plan moved to `docs/plans/tasks/done/` and `docs/llms.txt` updated.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|

Estimate vs actual: time -; lines -; weight -; review rounds -
