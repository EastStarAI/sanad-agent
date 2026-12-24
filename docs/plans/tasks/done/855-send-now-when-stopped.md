---
title: "855: A waiting message stays after an outside Stop and keeps working actions"
status: "completed"
current_gate: "G3"
remaining_estimate: "0%"
priority: "normal"
parent_plan: "../252-background-tools.md"
base_branch: "plan/252-background-tools"
merge_into: "plan/252-background-tools"
size: S
weight: 3
estimate_time: "90m"
estimate_lines: 70
estimate_rationale: "S by one Stop branch, one delete owner fallback, and one queue park; weight 3 because both waiting-message kinds, both actions, and the unchanged UI Stop must agree."
---

# 855 - A waiting message stays after an outside Stop and keeps working actions

## Goal

When a Stop that is not the app's Stop button (CLI stop, Retry, Edit,
`session.runtime_stop`) ends the running turn, every waiting message keeps its
place - pending steer and queued message, text and files - nothing moves to the
composer, and nothing is sent by itself. Send now and Delete then work on that
stopped session. The app's Stop button keeps today's draft-recovery behavior.

## Locked decisions and scope

- Owner decision (card 531): the waiting message stays where it is. The user
  sends it with Send now or deletes it. The previous solution that returned it
  to the composer was rejected.
- A queued message kept by an outside Stop is parked: no drain runs it until the
  user's next input for that session. A message the user queued behind a running
  turn still starts as today when that turn ends normally.
- Delete of a pending steer no longer needs a live run: the row's own
  run/generation owns the cancel when no run is active.
- The UI Stop (owner token) and daemon shutdown are unchanged: they still
  recover drafts and clear the queue.
- No schema change and no new protocol field.

## Gates

### G0 - Characterization
- [x] Tests for Send now and Delete after an outside stop for a pending steer
  and a queued message, with text only, files only and both.
- [x] Recorded results: pending Send now promotes one turn; pending Delete is
  `not_found`; a queued message is cancelled by the Stop.

### G1 - Implementation
- [x] `SessionPendingSteerCommandCoordinator` cancels a pending steer with the
  row's own owner identity when no run is active.
- [x] `SessionStopCoordinator` preserves waiting messages for outside Stops:
  queued runs are held aside, queued durable work is not cancelled, and no
  drain runs at the end.
- [x] The next Send resumes the held queue in FIFO order.

### G2 - Verification
- [x] `pending_steer_send_now_test.dart`: 54 tests pass, including the 12-case
  outside-stop group; 7 of those cases were red on the base code
  (`not_found` delete, cancelled queued message, never-resumed queue).
- [x] Affected suites pass: attachment replay boundary, pending-steer send-now
  command handler, turn replay command handler, task36 protocol, background
  card stop/restart, session queue coordinator (104 tests with the send-now
  suite).
- [x] `test/guards` passes in `agent/`; `fvm dart analyze` in `agent/` and
  `fvm flutter analyze` in `client/` report no issues.

### G3 - Documentation and delivery
- [x] Owning technical docs and contracts updated (`docs/technical/agent_runtime.md`,
  `agent/AGENTS.md`).
- [x] Task moved to `docs/plans/tasks/done/` and `docs/llms.txt` updated.
- [x] Commit in the worktree; no push.

## Acceptance Criteria
- [x] After an outside Stop, a pending steer with text, files or both is still
  pending and Send now runs exactly one turn that carries its files.
- [x] After an outside Stop, Delete cancels the pending steer and nothing runs.
- [x] After an outside Stop, a queued message is still queued, does not run by
  itself, and Delete removes it.
- [x] The UI Stop still captures its drafts into the composer and clears the
  queue.
- [x] Normal turn end still drains a queued message.

## Definition of Done
- [x] Analyzers and focused/affected tests above.
- [x] Owning documentation updated where behavior changed.
- [x] Commit in the worktree; no push, no PR.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|

Estimate vs actual: time -; lines -; weight -; review rounds -
