---
title: "Card 254 — A new message cancels a waiting retry"
description: "A normal new message sent while a turn waits for its automatic retry countdown cancels that wait durably and starts at once, through the existing blocked-request replacement coordinator."
base_branch: main
merge_into: main
size: M
weight: 5
estimate_lines: 180
estimate_time: "4h"
estimate_rationale: "M because it extends one existing replacement path and reuses the stop interruption; weight 5 because a timer, a message and a Stop can meet in the same instant and must still run exactly one turn."
---

# Card 254 — A new message cancels a waiting retry

## Design (10 lines)

1. Today a Send during the countdown wakes the waiting request and runs the old
   request first; the new message must instead cancel the wait and start.
2. The existing `BlockedRequestReplacementCoordinator` is the only path: no
   second coordinator and no new classifier disposition.
3. `canSettle` accepts a waiting owner when its active notice is waiting with a
   ladder-owned retry (`TransientRetryLadder.budgetFor`), no resume in flight,
   and any live run is the notice's own run.
4. Usage-window and rate-limit waits (`waitKind == usage_reset`) keep today's
   wake-and-resume behavior.
5. `settle` accepts a waiting owner in the same single transaction that cancels
   it, deletes the notice and checkpoints, and enqueues the new row.
6. After the commit it aborts recovery and clears with reason `stopped`, then
   stops the live waiting run and awaits it, so a late wake exits instead of
   parking.
7. A refused settlement (the timer won) falls through to ordinary enqueue, so
   the message is never lost and exactly one runner starts.
8. Stop keeps owning interruption; the replacement reuses its bounded run-stop
   helper instead of duplicating cleanup.
9. Tests use a fake clock and `_RecordingTimer`: message first, countdown first,
   Stop at the same instant, daemon stop between the steps, usage wait unchanged.
10. No schema change and no protocol change; product code stays under 250 lines.

## Goal

A new message sent while the turn waits for its automatic retry starts at once,
the old request never answers after it, and neither a racing timer nor a
concurrent Stop can run two turns or lose the message.

## Gates

### G0 — Task file

- Note: this task file was committed together with the first code (34d446152),
  not before it.

### G1 — Red tests

- [x] Message during the countdown: the wait is cancelled, the new message runs,
      and the old request never runs.
- [x] Countdown first: the old request runs, then the message, with no old
      answer after the new turn started.
- [x] Stop at the same instant stops both; usage-window and rate-limit waits are
      unchanged.
- [x] A rollback (notice delete trigger) keeps the wait and loses nothing; a
      crash image after the commit reopens and runs the queued message once.

### G2 — Implementation

- [x] Extend `canSettle`/`settle` for a ladder-owned waiting owner, reuse the
      bounded run stop, and fall through to enqueue when settlement is refused.
- [x] Every replacement-specific gate in G1 passes on the new code and fails on
      the old code; the Stop-race and countdown-first gates guard shared
      behavior and stay green on both.

### G3 — Documentation, verification and delivery

- [x] Update the owning docs (`agent/lib/interfaces/runtime/AGENTS.md`,
      `docs/technical/agent_runtime.md` as needed).
- [x] Focused suites, `agent/test/guards`, `fvm dart analyze` and the plan and
      done-gate checks with durations.
- [x] Commit locally as `Sanad Agent <sanad-agent@eaststarai.com>`; no push.

Evidence: `blocked_request_replacement_test.dart` 26 passed / 3.1s;
`background_result_delivery_test.dart` + `background_card_stop_restart_test.dart`
20 passed / 4.1s; `test/guards` 43 passed / 12.1s; `fvm dart analyze` clean;
`check_plan_numbers.rb` and `check_done_gates.rb main` exit 0; red-before on HEAD
code: the countdown, rollback and crash-image tests failed. Delivery is one local
commit for plan, code, tests and docs (card brief), so G0's separate pre-code
commit did not happen; the plan file was written before any code.

## Round 2 (review 873)

- [x] Only an ordinary `auto` message settles a waiting retry; an explicit
      `queue` intent or scheduled dispatch keeps queue-behind-the-wait. Test:
      `a scheduled or explicitly queued message keeps the countdown` (red on
      round-1 code, green now).
- [x] The replacement is admitted at the FIFO head, ahead of messages queued
      before the failure, which follow in their order; a parked blocked
      replacement keeps O2a. Test: `the replacement starts ahead of messages
      queued before it` (red on round-1 code, green now).
- [x] Waiting-case refusal copy, plus direct usage-window and attachment tests.
- Dropped: pending-steer draft recovery on the replacement (superseded by
      Round 3: the earlier message stays visible with Send now). The same owner
      (`StopDraftRecoveryCapture` / `PendingInputRepository.saveStopOutcome`)
      can recover the row and its files, but the Client applies a `user_stop`
      recovery only when it retained the `recovery_owner_token` from its own
      Stop, and only `daemon_restart` outcomes are claim-based. A Send-triggered
      recovery would be ignored (and the Client store drops the queued-message
      projection on any recovery event), so a real fix needs a Client-consumable
      reason/path - the second path the brief says to stop on. No schema change
      is needed.

## Round 3 (cards 278 and 495 merged)

- [x] Merged main (card 278 outside-stop pending steer, card 495 kept request
      ids) keeping both behaviors; a waiting replacement still head-inserts.
- [x] Owner decision on the Round 2 blocked item: no draft recovery and no
      second path. After the waiting replacement the earlier pending steer stays
      where it is, visible with Send now and Delete, exactly as after an outside
      stop.
- [x] It survives the replacement: the row is still pending with its text and
      the last live `session.pending_steer_changed` payload is pending. Test:
      `a pending steer survives the replacement and Send now runs it once`.
- [x] Send now on it promotes exactly one turn while the replacement turn runs,
      and again after it ended. Tests: the same test plus `Send now after the
      replacement turn ended sends the steer once`.
- [x] Delete after the replacement turn ended cancels it: `Delete cancels the
      pending steer after the replacement turn ended`.
- Note: the unit harness builds `PersistedRuntimeStateRepository.fromState`
      without an `AttachmentStore`, so Send now of a file-bearing steer cannot be
      exercised there (the claim reports `store_unavailable`); the proofs use a
      text steer.

Evidence: `blocked_request_replacement_test.dart` 34 passed / 2.5s;
`pending_steer_send_now_test.dart` + `background_result_delivery_test.dart` +
`session_queue_coordinator_test.dart` + `steer_only_admission_test.dart`
80 passed / 3.7s; `test/guards` 43 passed / 11.8s; `fvm dart analyze` clean.

## Acceptance criteria
- [x] Cancelling the waiting request and saving the new message happen together
      or not at all, crash-safe (rollback and crash-image tests of G1).
- [x] If the countdown ends exactly when the message arrives, exactly one runs
      and no old answer appears after the new one started.
- [x] A Stop at the same moment stops both.
- [x] Usage-limit and too-many-requests waits stay as today.
- [x] The existing replacement path is used, with no second path.

## Definition of Done

- [x] `fvm dart analyze` clean in `agent/`.
- [x] Focused suites and guards green; no allowlist increase.
- [x] Documentation updated; no secrets, absolute paths or attribution lines.
- [x] Local commit only, no remote push.
