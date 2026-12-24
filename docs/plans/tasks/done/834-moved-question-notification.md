---
title: "834: A moved question notification lives while its request is open"
status: "completed"
current_gate: "G3"
remaining_estimate: "0%"
priority: "normal"
parent_plan: "../252-background-tools.md"
base_branch: "merge/832-main-into-252"
merge_into: "merge/832-main-into-252"
size: M
weight: 4
estimate_time: "60m"
estimate_lines: 180
estimate_rationale: "M by one durable request-openness owner, one dispatcher rule, one Client kept-id rule, and restored-cancel wiring; weight 4 because the bug crosses Agent turn-end snapshots and Client terminal handling and must hold across a restart."
---

# 834 - A moved question notification lives while its request is open

## Goal

An Agent-raised notification for a question, permission, or secret lives as long
as its request is open, wherever the request waits: a move to the background,
the turn end, Stop of that turn, or a new turn never withdraws it. It withdraws
exactly once at the answer, the cancel of that request, a timeout, or deletion
of the conversation. A moved request still receives its 90-second escalation
step once. After an Agent restart, a restored background request can still
withdraw its notification by its answer or cancel. Desktop and phone obey the
same Agent rule; the Client keeps no second withdrawal rule.

Card 489 evidence: the question notification was shown at 05:37:43, the request
moved to the background after about 30 seconds, the turn ended at 05:38:17, and
the notification was withdrawn at 05:38:17 while the question was still waiting
in durable state.

## Root cause (file:line)

`agent/lib/interfaces/gateway_manager.dart:207` `_onExecutionStateChanged`
called `_withdrawNotificationsOnTerminalState` (line 221) for every `idle` or
`stopping` execution snapshot. That called
`NotificationDispatcher.onSessionTerminal` (`notification_dispatcher.dart:213`),
which called `_withdrawSession` (line 222) and `_publishWithdraw` for every
pending ask of the session without asking whether the request was still open.
Moving a waiting question released the turn's busy hold, so the turn ended and
its terminal snapshot withdrew the still-open question's notification. The
exact caller chain is
`GatewayManager._withdrawNotificationsOnTerminalState` ->
`NotificationDispatcher.onSessionTerminal` -> `_withdrawSession` ->
`_publishWithdraw`.

The red test `agent/test/interfaces/notifications/moved_question_notification_test.dart`
on the real dispatcher, real `InteractiveUserInput` question tool, real
`ToolBackgroundRegistry` move and real gateway execution-state snapshot failed
at the turn-end assertion (`withdrawals()`, expected empty, actual one
withdrawal) before the fix.

## Locked decisions and scope

- One owner of "is this request still open":
  `SuspendedCheckpointRepository.isRequestOpen` reads the durable
  `suspended_checkpoints` row (`status = 'awaiting_permission'`) that the plan's
  background state already preserves. No new list or cache is introduced.
- `NotificationDispatcher.onSessionTerminal` keeps open requests, leaving their
  entry and escalation timer intact; `onNotificationsDisabled` and `dispose`
  stay unconditional. `onAskResolved` stays the single authoritative withdrawal
  for a resolved, cancelled, timed-out, or already-resolved request.
- Ending a restored wait through `ToolBackgroundRegistry.cancelToolCall` has no
  live bridge entry, so an optional `onRequestEnded` callback wired in DI calls
  `dispatcher.onAskResolved`, matching the answer path.
- The Client's own second rule was repaired: `NotificationAskRegistry` and
  `NotificationService` honor `kept_request_ids` on `stopped`. A kept ask stays
  pending and the session is never marked terminal; a non-kept ask withdraws by
  its request id only. Stopped without the field keeps the previous clear-all.
- No runtime, Test Home, or environment is started here; only live proof is
  listed for the live test.

## Gates

### G0 - Cause and task file
- [x] Reproduce the withdrawal at turn end with the named integration test on
  the real dispatcher, question tool, background registry and gateway snapshot.
- [x] Record the exact withdrawal caller, scope, and estimate.

### G1 - Agent request-openness owner and withdrawal
- [x] `SuspendedCheckpointRepository.isRequestOpen(sessionId, requestId)` and
  `SessionManager.isRequestOpen` expose the single durable owner.
- [x] `NotificationDispatcher` takes the open-request query, keeps open asks on
  terminal snapshots with their timer armed, and withdraws them once when
  closed; DI wires `SessionManager.isRequestOpen`.
- [x] Restored cancel notifies the dispatcher through `onRequestEnded`; DI
  wires it to `onAskResolved(reason: resolved)`.

### G2 - Client second rule repair
- [x] `NotificationAskRegistry.observe` honors non-empty `kept_request_ids` and
  never marks the session terminal for them.
- [x] `NotificationService.handleEvent` withdraws a non-kept ask by request id
  and never whole-session withdraws when kept ids are present.

### G3 - Verification, docs and delivery
- [x] Focused Agent and Client suites pass with recorded durations.
- [x] `fvm dart analyze` in `agent/` and `fvm flutter analyze` in `client/`
  report no issues.
- [x] `agent/test/guards` passes; `client/test/guards` reports only the
  pre-existing three-file size-ratchet baseline failures
  (`device_conversation_store`, `session_messages_cubit`, `session_cubit`) with
  no new or grown failure.
- [x] Owning docs updated: communication protocol §7.5/§7.9, mobile push
  delivery, background tools runtime, Agent and notifications AGENTS contracts,
  and `docs/llms.txt`.
- [x] Task file archived to `docs/plans/tasks/done/`; local commit only.

## Acceptance Criteria
- [x] A moved question keeps its notification and escalation timer through the
  turn end, Stop, and a new turn; the 90-second escalation arrives once.
- [x] The notification withdraws exactly once at the answer, cancel, timeout,
  or conversation deletion, and a restored request withdraws on answer or
  cancel after an Agent restart.
- [x] Desktop and phone receive the same Agent rule; the Client stops handling
  honors `kept_request_ids` and keeps the named asks pending.
- [x] Both analyzers, focused tests, both guard suites, plan-number and
  done-gate checks pass (with the recorded Client ratchet baseline).

## Definition of Done
- [x] Analyzer and focused tests above.
- [x] Owning documentation updated where behavior changed.
- [x] Commit in the worktree; no push, no PR.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | 411a17e1-393e-4c59-b1fa-88575db044ed/deepseek-v4.1-flash (terminal) | 47.1 | 0.0 | - | route terminal-only |
| reviewer r1 [review-834-moved-question-notification] | 411a17e1-393e-4c59-b1fa-88575db044ed/deepseek-v4.1-flash (terminal) | 13.6 | 0.0 | - | route terminal-only |

Estimate vs actual: time 60m vs 61.6m wall; lines 180 vs 1021; weight 4 vs -; review rounds 1
