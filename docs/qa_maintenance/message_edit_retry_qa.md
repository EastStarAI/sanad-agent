---
title: "Message Edit and Retry QA Matrix"
description: "Quality Assurance matrix and test cases for the message edit and retry flow."
---

# Message Edit and Retry QA Matrix

## Inline presentation

- Every eligible durable **root** user bubble — latest, earlier, and before a
  completed compaction — exposes Edit and Retry immediately after commit,
  without navigation or reconnect.
- Typed, queued, steered, Send now promoted, and batch sibling root rows expose
  the same controls with no origin-specific behavior.
- Pending, legacy, and embedded steer bubbles do not expose Edit or Retry.
- Edit replaces the root bubble with one multiline input in place.
- Send and Cancel render below the input at the leading edge.
- Desktop Enter submits, desktop Shift+Enter inserts a newline, and Android/iOS
  software-keyboard Enter inserts a newline without submitting.
- Cancel restores the original message without a protocol command.
- Session, device, and New Conversation navigation discard the inline draft.
- Pending confirmation/dispatch disables duplicate Edit, Retry, Send, and Cancel
  actions.

## Boundary validation

- Any active root user turn with `message_id`, `turn_id`, raw request
  identity, `input_kind=root_turn`, and `replay_eligible=true` can be retried,
  whether it is the latest or an earlier turn and whether it precedes or falls
  inside a completed compaction's retained tail.
- Missing/false daemon eligibility fails closed even when all three identities
  are present; a legacy user event without those identities has no controls.
- A steer target is rejected before Stop or history mutation.
- An earlier root target is accepted; that target and every active row after it
  become superseded while earlier rows, including earlier batch siblings that
  share its `turn_id`, remain active.
- Replaying a target at or before a terminal compaction marks every terminal
  compaction operation whose retained-tail end is at or after the target row
  superseded without deleting it: its completed/failed status, summary, and
  diagnostics stay retrievable by diagnostics lookup and the record stays
  stored, while active projection, lifecycle hydration, and fork cloning ignore
  it and earlier active rows are projected verbatim again. A terminal
  compaction whose retained-tail end precedes the target stays intact and
  continues to project.
- Target identity mismatch (`message_id`, `turn_id`, or `request_id`), stale
  revision, superseded target, or missing target does not mutate history.
- Accepted replay keeps the original records stored as inactive and shows only
  the replacement turn and rows before the target in the timeline.

## Authoritative idle transition

- Running, queued, waiting, blocked, resuming, and stopping sessions stop
  before replacement dispatch.
- Stopping never admits the replacement turn until the daemon reports `idle`.
- Queued and pending work owned by the same session cannot mix with the
  replacement turn.
- Stopping session A does not alter execution or history in session B.
- Rapid creation of session A and B yields distinct UUID identities, so replay
  isolation cannot collapse through a millisecond timestamp collision.
- Repeated replay commands produce at most one accepted replacement turn.

## Parked provider failures

- A terminal provider failure (auth, billing, rate limit, invalid request,
  timeout, content policy, unknown) shows the runtime notice with Retry and
  keeps the request resumable; no failed-turn card is committed.
- Retry without a new message resumes the parked request exactly once.
- Sending a new message while parked cancels the parked request once and starts
  the new turn carrying the failed prompt and the new message in role order;
  the notice disappears and nothing remains queued.
- The same replacement and Retry behavior holds after a daemon restart.
- A rapid Retry plus new message never runs one failed provider request twice.
- Deterministic local failures (image capability, history projection,
  thinking-wire rejection, storage full) still close as a failed-turn card with
  no blocked notice.

## Tool replay safety

- No-tool and fully replay-safe turns proceed without a side-effect warning.
- Any explicitly unsafe tool produces the side-effect warning, including an
  unsafe tool that occurred before a later steer in the same root turn.
- Missing safety metadata produces the unknown-safety warning.
- A turn that contains steers also requires confirmation that those steers will
  not be re-injected, even when tool safety is `safe`.
- Canceling either warning sends no confirmed replay, Stop, or history mutation.
- Continuing sends the required confirmation flags and then crosses the idle
  boundary.

## Route selection

- Retry and Edit Send carry the provider instance, model, and thinking mode
  currently selected in the composer.
- A selection changed while the warning is open is read again for the confirmed
  request.
- The daemon does not restore the original turn route implicitly when current
  route fields are supplied.

## Recovery

- Transport timeout leaves the original timeline visible.
- Reopening the session after acceptance hydrates only active history plus the
  replacement turn; superseded rows remain in the database and stay hidden.
  Superseded terminal compaction operations are excluded from hydrated history
  while remaining stored and retrievable for diagnostics, and forks exclude
  them from cloned operations.
- Reconnect and a second attached client cannot resurrect a superseded target
  or dropped compaction from a stale live projection; the second client hides
  the accepted tail. Known live limitation: compaction lifecycle events carry
  a stable compaction id but no turn/run identity, so the session replay
  barrier can also block a genuinely new compaction tile after replay until
  authoritative history hydration.
- A compaction marked superseded by the accepted rewind never reappears in
  model projection, lifecycle hydration, or fork clones on later reloads.
