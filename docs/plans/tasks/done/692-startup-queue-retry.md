---
base_branch: main
merge_into: main
size: S
weight: 3
estimate_lines: 60
estimate_time: 45m
estimate_rationale: "S by one re-drive in the restorer plus one focused startup test; weight 3 because a stranded queue head is invisible until the user acts."
---

# Task 692 — Re-drive the startup queue head claim

## Goal

When the first durable claim of a restored queue head fails transiently at
startup, the Agent re-drives it with the same bounded retry the running queue
uses, so the waiting message starts with no user action; a persistent failure
leaves the message in its FIFO place for recovery.

## Locked decisions and scope

- **Recorded defect (card 202).** `SessionRecoveryRestorer` claims the queue
  head once during restore and only logs a failure; the row then waits for the
  next Send or restart.
- **One retry owner.** The bounded policy stays
  `SessionQueueCoordinator.claimMaxAttempts` / `claimRetryDelay`; the startup
  path reuses it instead of adding a flag, table, or second policy.
- **Never dequeue unclaimed.** A failed claim keeps the accepted head in the
  in-memory FIFO and in `session_work_items`, preserving order.
- **Bounded.** After the last attempt the existing retained-for-recovery
  warning is logged; there is no unbounded loop.
- **Scope.** The queue-only bootstrap path in `SessionRecoveryRestorer` only;
  no change to notice or active-work recovery and no provider behavior.

## Gates

### G0 — Discovery
- [x] Locate the current startup claim and the running-path retry, and confirm
      the defect on current `main` (080f3189).

### G1 — Red-first test
- [x] A startup test whose claim fails once and then succeeds fails on `main`:
      no turn runs after restore (`no terminal response for req-startup-claim`,
      suite 10.7 s red).

### G2 — Fix and verification
- [x] The startup claim re-drives with the shared bounded policy and dispatches
      exactly once (owning file 6 tests, 3.5 s green; 3.96 s after the merge).
      Reopened in review round 1: the retried claim had no restart-drain/busy
      guard, so it could start a turn during a controlled restart drain and
      burn attempts beside a running turn. The one shared `_canDrainQueue`
      check now gates both the running drain and the startup bootstrap.
- [x] A pending retry does nothing after dispose (guard reads the closed
      response controller); red-then-green with the drain test in the owning
      file, 8 tests in 4.5 s after the merge.
- [x] A persistent failure keeps the head queued with the recovery warning
      (covered by the retained-head assertions and the exhausted-policy path).
- [x] The focused test file and the analyzer pass, with durations recorded
      (`fvm dart analyze`: no issues, 9.2 s; 4.7 s after the merge; gates
      43 tests in 14.2 s, queue-only restore test 2.0 s).

### G3 — Delivery
- [x] Latest local `main` merged (584cab27) and the focused tests rerun.
- [x] This file moved to `docs/plans/tasks/done/`, and `docs/llms.txt` plus
      `docs/technical/agent_interface_runtime.md` updated.
- [x] `LC_ALL=en_US.UTF-8 ruby scripts/ci/check_done_gates.rb main` passes and
      `REPORT.md` is written.

## Acceptance Criteria
- [x] Given a restored queue head whose claim fails once, when startup recovery
      runs, then the message executes exactly once with no user action.
- [x] Given a claim that keeps failing, when startup recovery runs, then the
      head stays queued in place and no turn runs.
- [x] No fixed delay is added to the test; it awaits the terminal event.

## Definition of Done
- [x] Analyzer clean in `agent/`; focused test green with durations recorded.
- [x] The owning runtime document states the startup re-drive; no other doc
      became stale.
- [x] No secrets, absolute paths, attribution lines, or runtime start/stop.
- [x] Task plan moved to `docs/plans/tasks/done/` and `docs/llms.txt` updated.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | 411a17e1-393e-4c59-b1fa-88575db044ed/subq-savant-1.4-free (terminal) | 31.6 | 11.1 | rework round, unclassified | 2 attempts; route terminal-only; rework round 10.8m; unclassified 0.3m |
| reviewer r1 [review-202-startup-queue-retry] | 411a17e1-393e-4c59-b1fa-88575db044ed/deepseek-v4.1-flash (terminal) | 4.9 | 0.3 | unclassified | route terminal-only |
| reviewer r2 [review-202-startup-queue-retry] | 411a17e1-393e-4c59-b1fa-88575db044ed/deepseek-v4.1-flash (terminal) | 1.2 | 19.5 | rework round | route terminal-only |

Estimate vs actual: time 45m vs 48.9m wall; lines 60 vs 330; weight 3 vs -; review rounds 2
