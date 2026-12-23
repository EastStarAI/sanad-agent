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
   - a card owned by a preserved suspended checkpoint keeps its record (and
     its deadline) so the wait stays answerable;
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
