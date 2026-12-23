# Background Tools Runtime

A long tool call can move to the background: the turn receives a first tool
result that names the task id and continues, and the real outcome arrives later
as a second, machine-origin entry. The design record is
[Plan 252](../plans/252-background-tools.md); this page states the runtime
contract as it is now, with the restart rules in one place.

## Owners

- `background_tool_tasks` (SQLite) is the session-scoped durable record of one
  moved call: identity, run and generation, status, move and deadline times,
  the process fingerprint a restart terminates from, and the delivered message
  id. `BackgroundToolTaskRepository` is its only writer.
- `ToolBackgroundRegistry` is the daemon-wide owner of the live tasks: each
  moved call's still-running future, its own `RunCancellationScope`, and its
  hold on the session's busy projection. A call that stays in the foreground
  writes no record.
- `BackgroundResultDeliveryService` is the one owner of the second entry. It
  appends the machine-origin row inside the per-session decision chain, only
  then moves the record to `delivered`, and wakes an idle session once per
  round. The entry's message id is `background:<taskId>`.

## Restart

The registry is empty after a restart; the durable records are the only truth.
`BackgroundTaskRestartReconciler` runs in two phases around session recovery:

1. Before recovery it settles every unsettled record:
   - a card owned by a preserved suspended checkpoint keeps its record so
     the wait stays answerable. Its stored deadline is neither re-armed nor
     extended: a waiting card has no automatic end, and waiting for approval
     is never counted in `timeout_ms`, so the stored deadline is not a live
     timer a restart may adopt; the registry rewrites `deadline_at` from the
     monotonic budget on every approval pause and resume, so it never reads a
     pre-approval instant;
   - a call still executing in a restored work item is left to that recovery
     path - replay for a replay-safe tool, interrupted terminalization for a
     shell - and its record is removed rather than delivered twice;
   - every other unfinished record is marked `interrupted`; a still-running
     command is first terminated from its stored fingerprint through
     `ProcessTreeController.terminatePersisted`, which refuses a reused PID.
   - a record whose second entry is already in history is never delivered
     again: the real row is kept as it is and the record is marked `delivered`
     with that message id. The delivery owner would rewrite the row from a
     synthetic text, so the entry that reached history before the crash is the
     one the model keeps.
2. After the gateway starts it hands the settled records to the delivery
   owner. A record that is already terminal but undelivered is retried under
   the same deterministic message id, so a crash between the append and the
   `delivered` update produces one entry, not two. The delivery round and the
   wake are started without being awaited: startup never waits for a provider.
   A session whose existing entry was never processed (no later assistant
   message) is woken once, and only while it is idle with no queued events.

Nothing is adopted or reattached: no PID is revived, no command is re-run from
a record, and no process is signalled without the fingerprint's start
identity.

## Answering a preserved card

After a restart the Client card is projected from its checkpoint. The answer
is claimed by `SessionExecutionStateCoordinator.claimBackgroundSuspendedDecision`
when a non-terminal `background_tool_tasks` record owns the checkpoint's call
(matched by session and tool-call id), and consumed by
`SuspendedResumeService.resumeBackgroundDecision`; every foreground card keeps
the work-item route. The claim is atomic, so two devices answering produce one
resume and the other gets `already_resolved`. The resumed call executes the
tool once, appends its real tool row, and continues the turn; after that the
record is superseded by `BackgroundCardAnswerCoordinator`, which is the same
settlement startup reconciliation applies to a record whose outcome is already
in history (marking it terminal instead would give it a synthetic second entry
at the next startup). No card and no checkpoint remain.

## Client card lifecycle

The Client keeps a waiting card for as long as the task it belongs to waits. A
card whose call has a live `background` row (running or awaiting the user)
survives every implicit clear: a `session_history` reconciliation whose
complete pending list omits it, a turn-terminal `final_answer`/`error`, and a
Stop without kept ids. Only an explicit `tool_permission_resolved` for that
request, or the task's durable settled entry, ends it. The rule lives once in
`PendingCardLifecycle`: it projects the live tool calls from the timeline and
hands them to `PendingSuspendedRequestRegistry.reconcileSnapshot` as protected
ids, and it decides every clear request for a session.

The Background tasks tab rows of a waiting task lead back to that card: the
row asks `PendingCardRevealController` (owned by the Home screen) to reveal the
card's tool call, the conversation scrolls to its trailing card and highlights
it, and on the phone sheet the tab dismisses the sheet first. A row whose card
the Client does not hold still expands its details instead.

A tool row's x cancels only live work: it renders while the call runs or its
background task still waits (running or awaiting the user), and never on a
settled task even when the Background tasks entry icon remains.

## Stop

Stop ends the session's interactive waits but not a call the background still
owns. `SessionStopCoordinator` keeps the checkpoint of every card whose call
has a non-terminal background record, deletes the rest, and the `stopped`
payload carries the kept request ids as `kept_request_ids` (omitted when
empty, so an ordinary stop is unchanged). The Client clears every pending card
of the session except the named ones; without the field it clears all, as
before. A restart after such a Stop finds the record still `awaiting_user`
with its checkpoint, so the card remains answerable.
