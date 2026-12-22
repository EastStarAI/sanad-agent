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
- [ ] Locate the current startup claim and the running-path retry, and confirm
      the defect on current `main` (080f3189).

### G1 — Red-first test
- [ ] A startup test whose claim fails once and then succeeds fails on `main`:
      no turn runs after restore.

### G2 — Fix and verification
- [ ] The startup claim re-drives with the shared bounded policy and dispatches
      exactly once.
- [ ] A persistent failure keeps the head queued with the recovery warning.
- [ ] The focused test file and the analyzer pass, with durations recorded.

### G3 — Delivery
- [ ] Latest local `main` merged and the focused tests rerun.
- [ ] This file moved to `docs/plans/tasks/done/`, and `docs/llms.txt` plus
      `docs/technical/agent_interface_runtime.md` updated.
- [ ] `LC_ALL=en_US.UTF-8 ruby scripts/ci/check_done_gates.rb main` passes and
      `REPORT.md` is written.

## Acceptance Criteria
- [ ] Given a restored queue head whose claim fails once, when startup recovery
      runs, then the message executes exactly once with no user action.
- [ ] Given a claim that keeps failing, when startup recovery runs, then the
      head stays queued in place and no turn runs.
- [ ] No fixed delay is added to the test; it awaits the terminal event.

## Definition of Done
- [ ] Analyzer clean in `agent/`; focused test green with durations recorded.
- [ ] The owning runtime document states the startup re-drive; no other doc
      became stale.
- [ ] No secrets, absolute paths, attribution lines, or runtime start/stop.
- [ ] Task plan moved to `docs/plans/tasks/done/` and `docs/llms.txt` updated.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|

Estimate vs actual: time -; lines -; weight -; review rounds -
