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

- **Recorded defect (card 241, PR 663 evidence).** The launch-retry timer was
  armed once. When it fired early, `launchAvailable` still refused the task
  because `launchRetryAt` was ahead, and nothing armed again: the journal stopped
  at running→queued and the task waited forever.
- **One path.** The timer callback re-arms itself for the remaining time; the
  test-clock branch keeps its bounded 20 ms poll on that same callback instead
  of owning a second timer path.
- **No longer timeout, no rerun, no polling loop.** The relaunch happens at the
  deadline; the re-arm waits exactly the remaining backoff (20 ms poll only
  while a fixture clock is frozen).
- **Auto retry does not share the hole.** It is evaluated by `maybeAutoRetry` on
  every monitor tick, which re-runs `planAutoRetry` against the stored deadline
  and re-records `nextRetryAt`; an early tick cannot forget it. The follower
  likewise re-schedules from every probe. Neither was changed.
- **Scope.** `supervisor-worker/launcher.mjs` and its tests; the retry policy
  values did not change.

## Gates

### G0 — Discovery
- [x] Confirmed: `fire()` deleted the timer and `launchAvailable` skipped a task
      whose `launchRetryAt` was still ahead, leaving nothing armed; auto retry is
      deadline-rechecked by the monitor tick (`scheduler.mjs`), not a one-shot
      timer.

### G1 — Red-first test
- [x] Deterministic launcher test with a captured timer and a faked `Date` fires
      the retry 1 ms early: red on the unfixed launcher
      (`AssertionError: an early timer must re-arm ... 1 !== 2`, 1.76 s), green
      with the fix.

### G2 — Fix and verification
- [x] The callback re-arms for `retryAtMs - now` (test clock: bounded 20 ms poll),
      and the launch-retry test passed 20 consecutive runs (75.1 s total) plus
      the grouped launch-retry/auto-retry tests (7 passed, 12.1 s).
- [x] Bundled skill regenerated (`8 skills, 76 files`) and
      `generate_bundled_skills.dart --check` passes.
- [x] Focused Node tests pass; durations recorded above.

### G3 — Delivery
- [x] Latest local `main` merged (`6fb9d91b`) and the focused tests rerun
      (7 passed, 12.55 s).
- [x] This file moved to `docs/plans/tasks/done/`, `docs/llms.txt` and
      `references/scripts.md` updated.
- [x] `LC_ALL=en_US.UTF-8 ruby scripts/ci/check_done_gates.rb main` passes and
      `REPORT.md` is written.

## Acceptance Criteria
- [x] Given a launch-retry timer that fires before `launchRetryAt`, when it
      fires, then a new timer is armed for the remaining time and the task is
      relaunched at the deadline.
- [x] Given a cancelled task, when the timer fires, then no relaunch happens
      (existing cancel test still green).
- [x] The fix adds no fixed delay to the test and no polling loop in production.

## Definition of Done
- [x] Focused launch-retry/auto-retry tests green with durations recorded; the
      launch-retry test repeated 20 times.
- [x] The owning document states the re-arm rule; no other doc became stale.
- [x] No secrets, absolute paths, attribution lines, or runtime start/stop.
- [x] Task plan moved to `docs/plans/tasks/done/` and `docs/llms.txt` updated.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | 6982859f-48cb-4025-9821-1326b7d332bf/subq-savant-1.4-free (terminal) | 10.6 | 0.0 | - | route terminal-only |
| reviewer r1 [review-241-launch-retry-timer] | 6982859f-48cb-4025-9821-1326b7d332bf/deepseek-v4.1-flash (terminal) | 3.9 | 0.0 | - | route terminal-only |

Estimate vs actual: time 45m vs 15m wall; lines 70 vs 236; weight 3 vs -; review rounds 1
