# Background Tools Runtime

A long tool call can move to the background: the turn receives a first tool
result that names the task id and continues, and the real outcome arrives later
as a second, machine-origin entry. The design record is
[Plan 252](../plans/done/252-background-tools.md); this page states the runtime
contract as it is now, with the restart rules in one place.

## Owners

- `background_tool_tasks` (SQLite) is the session-scoped durable record of one
  moved call: identity, run and generation, status, move and deadline times,
  the process fingerprint a restart terminates from, and the delivered message
  id. `BackgroundToolTaskRepository` is its only writer.
- `ToolBackgroundRegistry` is the daemon-wide owner of the live tasks: each
  moved call's still-running future, its own `RunCancellationScope`, and its
  hold on the session's busy projection. The hold belongs to a call while it
  is still its turn's foreground work: a call started with `background: true`
  never takes it, and a move releases it (an approval resume never retakes it
  for a moved task), so a moved command leaves the session as free as a
  background start and a message steers the running turn or starts one at once
  when the session is idle. A call that stays in the foreground
  writes no record. When a moved task's process starts later (for example after
  a late permission answer or `background: true`), the registry persists the
  fingerprint to `background_tool_tasks` as soon as it arrives and skips
  unchanged repeats (consecutive failed writes for the same fingerprint stop
  retrying after 3 attempts without abandoning the live task); before a process
  exists the column stays `NULL`. A restored background approval reattaches to
  its claimed durable task id (`attachClaimed` / `detachClaimed`) before
  execution starts so spawn identity and cancellation belong to that task.
  When the claimed call actually runs, the timeout reserved by the original
  call is re-armed as its budget (`armClaimedDeadline`); the pre-restart running
  time is not durable, so the whole reserved timeout is armed again - never
  shorter than what really remained - and the approval wait is not counted.
- `BackgroundResultDeliveryService` is the one owner of the second entry. It
  appends the machine-origin row inside the per-session decision chain, only
  then moves the record to `delivered`, and wakes an idle session once per
  round. The entry's message id is `background:<taskId>`. One exception: a
  task the user stopped (`cancel_reason = 'userStop'`, written with the
  terminal record and known in memory from the settlement's cancellation
  scope) is appended exactly like every other entry but earns no wake — the
  model reads it with the next request, whatever starts that request, and a
  message already queued is still drained. A model stop of its own task, a
  self finish, a failure and a timeout keep their wake, and a round mixing a
  user stop with any of those still wakes once. The winner between a natural
  end and a stop is decided where the execution ends, not from the scope
  reason read at settlement: a shell command that already exited on its own
  keeps its result, its label and its wake even when Stop is pressed while
  its output still drains (`background_terminal_status.dart`). A daemon
  restart in the short moment between the press and the terminal record
  still settles the row as interrupted and wakes, as before; the durable
  cause only covers a restart after that record. When an active turn
  settles a task after the runner's last flush check, the turn's close hook
  (`SessionTurnExecutor` releases the run before the orchestrator's
  `onTurnComplete`/`onTurnClosed`) retries the kept delivery once after the
  runner leaves ownership, so the entry is appended idle and wakes the session
  once when nothing parked owns it. A parked blocked or waiting run is not
  idle: its suspended runner is the runner the resumed turn reuses, so the
  entry queues on that runner instead and flushes at its existing pre-request
  safe point before the resumed request; the runner's checkpoint save can
  therefore never erase a row after the task was marked delivered. The close
  hook stays non-awaiting. Stop and Send now keep their existing post-release
  retry; replacing a parked request or completing a restored interactive
  decision also retries any entries left on the discarded runner. The retry
  waits for an in-flight round and runs one fresh round for anything it left;
  a new settlement arriving while that round or
  its wake runs arms exactly one follow-up round, while unchanged deferred
  entries never arm one, so no result settles stranded and deferred work never
  loops. A settlement racing the close still yields one entry per result, one
  live event per entry, and a wake only for an idle round; a second flush
  delivers nothing. When both immediate
  terminal-record writes fail, the registry keeps the settled call with the
  pending record and hands it to this owner as soon as a later registry write
  persists it; the daemon-exit flush only persists, so startup reconciliation
  still delivers what an exit leaves behind.
- `suspended_checkpoints` holds a waiting card's durable answer path until the
  card is answered or its task ends. Deletes by tool call id that preserve a
  live task's wait - the first-entry promotion, the rich terminal commit and
  Stop - go through `SuspendedCheckpointRepository.deleteByToolCallId`, which
  skips a row a live `background_tool_tasks` record (`running` or
  `awaiting_user`) owns *in the checkpoint's own session* (a provider call id
  is unique only there), so a permission wait survives a restart exactly like a
  question wait. When a real tool result commits for an answered call, its
  history save and answered-checkpoint deletion are one transaction through
  `deleteAnsweredByToolCallId`, even while a background task row is still live;
  an unresolved `awaiting_permission` wait is preserved. Startup also removes
  any checkpoint whose own result is already in history before reconciliation
  or recovery. A terminal transition or task deletion releases the task-owned
  checkpoint in the same transaction, unless the session's active work item
  still lists the call in `currently_executing_tools`: session recovery owns it
  then.

## The Client's task source

Task 927 makes the Agent the Client's source of background tasks, so the panel
and the sidebar never depend on the loaded history window. Everything is
additive and announced by the `task_source` member of `background_tools_v1`;
the wire shapes live in §4.7 of
[communication_protocols.md](communication_protocols.md).

- `BackgroundTaskQueryHandler`
  (`interfaces/platforms/sanad_gateway/handlers/`) owns the two reads.
  `get_background_tasks` answers the session's live tasks (`running` and
  `awaiting_user`) from the durable rows plus the registry, and one keyset page
  of finished command tasks, newest finish first (10 by default, 50 at most,
  opaque session-bound cursor). A finished question or secret request is
  filtered out by the page query (`commandsOnly`), so the page still has its
  full size and the cursor is right with them in between; those tools appear
  only in `live` while they wait, and the model's own `findListForSession` view
  is unchanged. `get_background_task_output` answers a running task's
  latest partial output from the registry (bounded to the last 8000
  characters) and a finished task's delivered result from its stored second
  entry: the pinned `Output:` section, or the entry text itself for a card
  answer. A finished shell result carried as one JSON result envelope keeps the
  whole envelope and applies the 8000-character tail bound only to its `output`
  field, so the Client can still parse it; plain delivered text keeps the
  ordinary whole-text bound. Another session's task is `task_not_found`.
  Neither read reads the
  loaded history page. While a finished task's second entry is still owed
  (delivery waits for an active turn or a compaction), both reads take the
  projection from the owning `BackgroundResultDeliveryService`
  (`pendingSecondEntry`): the state, arguments and runtime that entry will
  carry, and its rendered output bounded the same way, so a
  read during the wait and after delivery agree.
- A finished task's outcome, arguments and runtime are found after a restart
  from the two durable rows that survive it: the `background_tool_tasks` row
  (`delivered`, its `result_message_id` = `background:<taskId>`, and the
  move/finish instants) and the second-entry message row, whose metadata
  carries `background_task_status`, `background_tool_arguments` (the same
  display projection the ordinary row uses, names only for a secret request)
  and `background_runtime_ms`. A restored terminal record with no pending
  delivery answers from the record and claims no runtime.
- `BackgroundTaskSummaryPublisher` (`interfaces/runtime/`) publishes a
  session's current summary
  (`{running, awaiting, awaiting_tool_call_ids?}`) on the family channel as
  `session.background_tasks_changed` whenever a committed
  `background_tool_tasks` write changes its counts or awaiting identities; the
  repository reports each committed write, and an unchanged summary (a deadline
  or fingerprint rewrite, the `delivered` transition) publishes nothing. Ending
  the last task publishes zeros, so the Client can clear its indicator. A
  successful count is remembered for deduplication only after the family event
  hand-over returns; a failed hand-over propagates instead of being swallowed
  and the next session change publishes again, with no timer or polling.
- `sessions_list` rows carry the same summary, read by one grouped query for
  the whole page, and omit it when both counts are zero. A tail
  `session_history` runtime-state reply also carries the same summary for its
  one session with both counts always present, including zeros; an older Agent
  omits it, which leaves the Client summary unchanged.

## Restart

The registry is empty after a restart; the durable records are the only truth.
`BackgroundTaskRestartReconciler` runs in two phases around session recovery:

1. Before recovery it settles every unsettled record:
   - a record whose outcome (or second entry) is already in history is settled
     from history first: the real row is kept as it is and the record is either
     removed (when the real tool row already committed, even if a stale
     `decision_ready` checkpoint remains) or marked `delivered` with that
     message id;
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
     command with a stored fingerprint gets a cleanup attempt through
     `ProcessTreeController.terminatePersisted`, which declines to signal if
     the initial start identity differs from the recorded one. The entry says
     the restart check did not detect a running process before or after
     cleanup, that it could not confirm a stop, or that no fingerprint was
     available. The interrupted result states that the daemon restarted before
     or during execution; non-detection does not prove exit or termination.
2. After the gateway starts it hands the settled records to the delivery
   owner. A record that is already terminal but undelivered is retried under
   the same deterministic message id, so a crash between the append and the
   `delivered` update produces one entry, not two. The delivery round and the
   wake are started without being awaited: startup never waits for a provider.
   A session whose existing entry was never processed (no later assistant
   message) is woken once, and only while it is idle with no queued events.

When a controlled restart freeze expires with a command still running, the
daemon stops it before the process exits (`RunCancellationReason.restart`). The
command's result reports `agent_interrupted`: the command was interrupted
because the agent restarted after the restart freeze expired, its outcome is
unknown, and it must be checked before it is run again. That result is recorded
like any other interrupted result and the command is never re-run automatically;
the background task settlement above is unchanged. A tool call the freeze held
and never started is not a background task: it becomes a plain "did not run"
result on the turn's tool-result checkpoint instead.

Nothing is adopted or reattached: no PID is revived, no command is re-run from
a record, and no process is signalled without the fingerprint's start
identity.

Known limits of that cleanup, deferred follow-up and not fixed here: the
restored controller reads a failed probe as absence and does not check signal
results, so an exit after a failed signal is indistinguishable from a
termination it caused; the start identity is checked once before signalling, so
process id reuse between that check and the signal is not detected (macOS
`lstart` also has only second precision); the platform probes (`ps`, `/proc`,
`taskkill`, the Windows job object) are not verified against real processes on
macOS, Linux, and Windows; a crash between process start and the fingerprint
write, or a fingerprint write that keeps failing, leaves the record without a
fingerprint.

## Answering a preserved card

After a restart the Client card is projected from its checkpoint. The answer
is claimed by `SessionExecutionStateCoordinator.claimBackgroundSuspendedDecision`
when a non-terminal `background_tool_tasks` record owns the checkpoint's call
(matched by session and tool-call id), and consumed by
`SuspendedResumeService.resumeBackgroundDecision`; every foreground card keeps
the work-item route. The claim is atomic, so two devices answering produce one
resume and the other gets `already_resolved`. Every live or restored claim
stores the sanitized `resolved_decision` in the same conditional
`awaiting_permission` to `decision_ready` write; a legacy `approved` or `denied`
row is retired at startup before this point.
 The resumed call executes the
tool once, appends its real tool row, and continues the turn; that same result
event carries the task's terminal `background` block (state and task id) for
every answer kind - question answer, secret skip, allow and deny - so the
Client ends the row from the event that carries the result. No second history
entry and no second model message is produced, and an allowed command reports
the state of its own end (`done`, `error`, `timedOut` or `cancelled`), never a
terminal state written at the answer. One path derives that block for every
background-owned resume: the service claims the task for every answer kind, and
the coordinator states the call's real end once - a scope that closed while it
ran (Stop or its re-armed deadline) reports its own cancellation for a late
return and a late throw alike, never their payload. The row is committed with
the block before the event is published, so a crash between the two leaves the
outcome in history instead of a Client-shown state no row holds; saving that
real tool result and deleting its answered checkpoint are one transaction, even
while the task row is still live. The row carries
the block in its own metadata, so a reopened conversation keeps the terminal
task identity after the record is gone. After that the
record is superseded by `BackgroundCardAnswerCoordinator`, which is the same
settlement startup reconciliation applies to a record whose outcome is already
in history (marking it terminal instead would give it a synthetic second entry
at the next startup). No card and no checkpoint remain. If the daemon crashes
after the durable `decision_ready` claim and before execution,
`SessionStartupRecoveryCoordinator` reclaims the saved decision once through
`resumePersistedBackgroundDecision` (unless the reconciler already settled the
task from history). An allowed command enters `executing_tool` under its claimed task id before its
side effect and is never replayed on a subsequent restart.

## Ending a wait without a live task

The registry is empty after a restart, so list Cancel cannot find a live task
for a restored wait. `ToolBackgroundRegistry.cancelToolCall` then asks
`BackgroundToolTaskRepository.cancelWaitingTaskWithRequest` for the unfinished
record of that session and call id: one transaction writes the terminal
`cancelled` state, removes the checkpoint, and reports the removed request id,
and the registry hands the record's carrier to the delivery owner, which writes
exactly one second entry. That entry is the answer owner's typed `cancelled`
result - the same text the live path gives, with the permission refusal typed -
so the model reads one user-cancelled sentence before and after a restart. A
second Cancel finds nothing and delivers nothing.
The wait has no expiry and its execution budget stays paused; only an explicit
answer, Cancel or Stop ends it.

The checkpoint row is the one mutex between that Cancel and an answer, live or
restored. A claim moves it out of `awaiting_permission` with a status-checked
update that persists the decision; the Cancel removes it with a status-checked
delete that only matches an unresolved wait. Exactly one wins: a persisted
decision (allow, deny, answer or skip) keeps the wait, so a later Cancel writes
no terminal record and no entry, and startup reclaim can still resume the saved
decision; a Cancel that ends the wait first makes every later claim a no-op.
An allowed command that already runs is past the wait: Cancel stops it as an
ordinary running task through its live cancellation scope.

A live wait uses the same row. `ToolBackgroundRegistry.cancelToolCall` calls
`BackgroundToolTaskRepository.cancelUnresolvedWait` and only ends the live
scope when that status-checked delete won; a claimed answer makes it return
false and write nothing. The bridge answer path claims the row before consuming
its pending waiter, writing a secret to the vault, or completing the tool, so a
Cancel that made a late answer lose cannot resume the card or reach a vault
write. The registry remembers the request id a Cancel ended; a late answer for
it gets the ordinary `already_resolved` failure (and no second resolution),
while an unknown id remains `request_not_found`. `background_task` `stop` for a
live task goes through the same registry admission; a stop for a task with no
live process keeps its existing "not running in this daemon" answer.

Session deletion is the other end without a live task: `suspended_checkpoints`
has no foreign key to `sessions`, so both delete paths
(`SessionRepository.deleteSession` and `AttachmentStore.deleteSessionSync`)
delete every checkpoint of the session right after the session row, in the
same savepoint or transaction. A failed delete rolls both back, and a sibling
session's checkpoints are untouched.

## Client card lifecycle

The Client keeps a waiting card for as long as the task it belongs to waits, and
renders it as an ordinary timeline row at its own tool call (joined by
`toolCallId`); only a request whose call is not in the loaded window falls back
to the tail run. A
card whose call has a live `background` row (running or awaiting the user)
survives every implicit clear: a `session_history` reconciliation whose
complete pending list omits it, a turn-terminal `final_answer`/`error`, and a
Stop without kept ids. Only an explicit `tool_permission_resolved` for that
request, or the task's durable settled entry, ends it. The rule lives once in
`PendingCardLifecycle`: it projects the live tool calls from the timeline and
hands them to `PendingSuspendedRequestRegistry.reconcileSnapshot` as protected
ids, and it decides every clear request for a session. A history page is
fresher authority than the retained timeline: for every call it describes, its
row alone decides protection, so a page showing the settled task ends the card
in the same pass, while a call the page omits keeps the retained verdict. When
the read carries the complete payload list, that list alone decides which cards
stay (plus cards that arrived after the read): a retained row cannot protect a
card the list does not name, so a task settled while offline ends its card even
when its moved row is outside the fetched page, and a sibling the list names
stays answerable. A live background result ends its task's card immediately,
without a follow-up snapshot.

Timeline reveal requests stay owned by `PendingCardRevealController` (owned by
the Home screen): a reveal names the session and request id of the card, the
conversation seeks by timeline item index
(`StreamRevealTimelineController.seekToItemIndex`) - bisecting the known
scroll extent by item index, guided by the view's built index range, until the
card's row is built and mounted however far above the open anchor it sits - and
the mounted row highlights that card once per reveal request and reveals it
through `StreamRevealTimelineController` from its laid-out position and the
timeline's known composer inset, so a card that fits shows completely above the
composer and a card taller than the visible band aligns to its top; bounded
post-frame recomputation keeps that target correct while a seek lays out newly
built rows or a kept-alive card, and the reveal ends tail follow and queued
frames like a user scroll away. The intent stays in the controller until a
destination mounts and consumes it, so a request made while the tail is
offscreen is not lost, and a stale intent never fires in another conversation.
The Background tasks tab no longer asks for a reveal: it renders the same
answerable card inline in its Waiting section, and a waiting task whose card
the Client does not hold still expands its compact details row instead. When an explicit
`tool_permission_resolved` ends a waiting card, `PendingCardLifecycle` asks
`ConversationState.resumeAwaitingBackgroundRow` to move that call's
`awaiting_user` row back to `running` immediately (mirroring
`ToolBackgroundRegistry._resumeAfterApproval`) so the row stops saying "Waiting
for you" live before the terminal `background_result` arrives. A moved call's
placeholder row accepts a later terminal `background` state only for its own
task id - never another task's, even when ordinary precedence accepts the event
- so the row that first said running or waiting ends from its real result, while
ordinary tool-call precedence is unchanged. The tab projects
through `BackgroundTasksProjection`, which gates the per-task work on a cheap
change signal: the background-relevant events compared by identity plus the
session's waiting list compared by value, so a streamed text delta re-projects
nothing while both live transitions update the row immediately. When the Agent
advertises `background_tools_v1.task_source`, an on-screen tab reads the Agent
list through `BackgroundTaskSourceCubit` (`get_background_tasks`, keyset page
of 10): on opening, on a live counts event for the shown conversation, and on
a re-established connection while open. A closed tab reads nothing on a
conversation change, live event or reconnect. The history-only projection is
only the fallback for an older Agent. A list-change refresh keeps every page
already loaded: it re-reads enough rows to cover what the list currently shows
(capped at the Agent's 50-row page), follows the cursor only while more loaded
finished rows remain, and on a failed refresh leaves the loaded pages and
`Load more` usable instead of clearing the list or disabling paging.

The tab renders one list in three sections. "Waiting for you" holds every
effective pending request - question, permission, or secret - whether or not
its task moved to the background, plus a durable `awaiting_user` task whose
card this Client does not hold (a compact row with details); a task with a
waiting card appears only there. Each waiting request renders inline as the
same `ConversationPermissionCard` answerable in place (card keyed
`waiting_request_card_<id>` inside the request-keyed list item
`waiting_request_item_<id>`, shared `WaitingCardFrame`, reveal target keyed
`waiting_request_<id>`); tapping the item header closes the sheet first and
reveals the timeline card through `PendingCardRevealController`. The summary
under the sheet title states the running and waiting counts from the tab's
`BackgroundTasksView`, as two icon-and-text parts
(`background_tasks_summary_running` with the layers icon,
`background_tasks_summary_waiting` with the raised-hand icon) separated only
by a gap and wrapping on a narrow panel in the text direction's order; a part
appears only while its count is above zero, and with both counts at zero the
summary and its padding are absent. The running section title is
the localized `Running (N)` title with the bulk Stop action directly
after it; the finished section title is the localized `Finished`.
"Running" holds live background tasks that have no waiting card. A terminal
command (running or finished) uses the conversation's ordinary terminal row
parts: the ordinary status mark and state word, the model's description
(command fallback), the chevron that turns when opened, Stop directly after the
chevron, the duration at the end, and the same colours, typography, time format
and side inset, without row dividers or a layers mark. Non-terminal running
kinds keep their compact previous row. A running row shows the same
`Running (N)` header; opening a running row shows its command and partial
output, polled through `get_background_task_output` about every two seconds
only while the row stays open and the task still runs; polling stops when the
row closes, the task ends, the panel is hidden or the app goes to the
background, with one final read when the task ends while open. Empty output
reads `No output yet`; the opened body uses the same `ToolRowExpandedBox`
terminal wrapper as the conversation row. "Finished" holds the 10 newest finished terminal commands,
newest finish first, with failed, cancelled, timed out and interrupted rows
keeping their ordinary state words; an opened finished row shows the command
and result through the reused `TerminalToolTile`. A `Load more` button appears
only while the Agent reports `has_more`, and extends the same page by its opaque
cursor. Finished questions and secrets never appear here: the Agent's finished
page is commands only, and questions or secrets exist only in `live` while they
wait. Waiting section headers keep the complete localized title (wrapped when
narrow, never ellipsized) with the plain waiting count and the small-text Skip
all action directly after it; the running header carries its count in the
title and Stop all directly after it, never pushed to the far edge or
overlapping. Bulk Stop is disabled while the Agent is offline. Skip all sends
`allowed: false` with
`decision: 'skip'` through the same suspended-request path as a single skip and
never runs a skipped permission's command; for a question request it sends
`allowed: true` with one `user skipped this questions` entry per question. A
skipped connector elicitation carries the `decline` action the Agent requires
instead of none. Stop all cancels every running task that names a tool call.
Both ask for confirmation only when their count is above one, counted by
requests or tasks, not by the ids they can address. An
answer or cancel that never left the Client (the Agent is unreachable) removes
nothing and shows one "not sent" message, so the pending request stays in
sight. A finished task leaves both sections and stays in the conversation.

The same `BackgroundTasksView` feeds the tab and its summary. The status
indicator the activity bar shows beside the elapsed timer does not read the
tab's list: it takes its running and awaiting counts from the one summary
store (`sessions_list` rows and `session.background_tasks_changed`), and joins
them with the waiting cards the Client holds. A held card matches an awaiting
task by the Agent's `awaiting_tool_call_ids` tool-call identity, so a card whose
background row is outside the loaded history still counts once; a loaded
background task also matches its held card by request id or tool-call id. A
card without an Agent identity falls back to counting held cards that do not
belong to a loaded background task plus the summary's awaiting count. The
indicator renders one compact pill of
non-zero icon-plus-count pairs (layers icon + running count, raised-hand icon +
waiting count), carries the full localized sentence ("N running in the
background", "M waiting for you") in semantics and tooltip instead of visible
text, keeps the bar visible
while the Agent is idle, and opens this tab. When the Agent is idle and the
waiting count is positive, the bar shows the leading raised-hand icon and
localized \"Waiting for you\" label beside the pill; a background-only idle bar
shows the pill alone, and an idle bar with nothing to show is hidden. The pill sits in the
bar's natural height with vertical padding instead of inside a fixed-height
clipping box, so a narrow bar or large text size never cuts it; section and
activity rows never ellipsize its counts. There is one waiting list and one
store for the tab, the indicator, and the timeline cards. On an older Agent
without `background_tools_v1.task_source` the tab keeps the history-only
projection with the same ordinary terminal row look, no Finished section, and
the sidebar shows no background pulse.

The sidebar row of a stopped conversation whose Agent reports a running
background task (`sessions_list` row or `session.background_tasks_changed`)
shows the same working pulse as a running turn; a waiting question or
permission keeps its own indicator first, a running conversation stays as
today, and a session from an older Agent never pulses. Each Agent-reported
session summary is stored per session beside the execution snapshot so the
pulse and the list stay in step. Both the correlated `get_sessions` reply
(`ConversationCommands.getSessions`) and an uncorrelated `sessions_list` event
apply the row's summary, including an omitted summary as zero, so a reconnect
or cold start clears a count whose live zero event was missed. Within one
connection epoch, an answer older than a live summary received meanwhile is
discarded through the store's version guard; changing epoch clears the version
map and the epoch guard rejects every earlier-epoch answer.

A count or running execution state learned over a lost connection stays visible
marked stale for its old connection epoch instead of being reset or emitting an
idle frame. Connection loss, replacement, transport-scope change, Agent
re-announcement, and resume advance the device's connection epoch. Current-epoch
`get_sessions` rows and uncorrelated `sessions_list` rows settle non-open
sessions, even at a lower revision than the old-epoch snapshot; the open
conversation keeps its running line and Stop and is settled by its own tail
reply rather than a list row. That tail reply carries the session's current
`background_tasks` summary with zero counts included, so an open conversation
outside the first page clears its old count (2 to 0) without a third request;
an older Agent omits the field and changes nothing, and a live count newer than
the tail request wins over the reply. After a full unfiltered list reply (no workspace
filter, unscoped flag, or cursor), old-epoch state for sessions that are
neither listed nor open is cleared with no extra request. An old-epoch live
bool, list reply, or tail can never overwrite current-epoch state, and there is
no `get_background_tasks` fallback or timer/polling on reconnect or on opening a
conversation.

On mobile and web, a return from real background (`paused`, `detached`, or
`hidden` observed once by `SocketAuthRecoveryCoordinator.onLifecycleState`,
which absorbs the former resume gate) after at least 30 seconds
(`SocketAuthRecoveryCoordinator.backgroundResumeThreshold`) checks the socket
as usual through `reconnect()`. When that reuses the live connection, the
registry resolves the shown device and runs only that conversation client's
existing two-request re-sync - the session list and the open conversation's
tail, nothing else - after marking its epoch stale; an admitted sidebar section
and a visible tasks tab add no request. An unanswered list never treats the
transport as dead and never disconnects or connects: the socket ping timeout
owns a dead transport. A reconnect that opens a new connection itself does not
also run the resume re-sync, so only that connection's two requests are issued.
Desktop lifecycle returns report no background interval and keep their existing
behavior; there is no repeating timer or polling.

A moved call's timeline row presents its state from that same structured
`background` block, never from the first entry's model-directed text. An
awaiting question renders its question with the localized waiting line and keeps
the ordinary header, so it shows the same background mark and the same Stop
while it waits, with its waiting card unchanged and its own row collapsed until
the reader taps it; an
awaiting secret or permission row renders its localized waiting line outside
an opened terminal body; and a cancelled, timed out or interrupted task renders its
localized outcome. A moved terminal command's opened body replaces the
empty-output placeholder with that background state line - `Waiting for you`
while the command awaits permission, running or finished
in the background, or the cancelled, timed out or interrupted outcome - keeping
any earlier output above it and placing the underlined `Open background tasks`
link on the same line when the panel is reachable and the tool is advertised
(text only otherwise, never a button or a separate line). A parsed answer always wins over the state, so the row shows
the real answer live and after a reload, and an older row without the block
keeps the neutral fallback instead of a new guess. A finished background terminal
command joins the ordinary contiguous tool run at the place where its result
arrived. Non-terminal and unnamed results stay standalone. The completed terminal
title reads `Finished in the background`
instead of `Ran`, while failed, cancelled and timed out keep their words: the
Client pairs the machine-origin `background_result` entry with its call
by task id and draws the entry through the ordinary tile (same icon, name,
arguments, duration and expandable output; a question with its answer; secret
names and outcome, never values), with the ordinary terminal states for failed,
cancelled, timed out and interrupted tasks - a cancelled, timed out or
interrupted question shows that outcome, never the wait's text as an answer. The
duration is the call's whole run, carried on the entry from its settlement
(`background_runtime_ms`), never a completion interval or the time to the move;
a call row still in the window contributes its own recorded runtime instead.
The first row keeps its place,
settled and without controls, and never repeats the result. While the task still
runs or waits, its row's duration ticks from the call start on the conversation
clock (the Background tasks list ticks from the same start in its own pane);
once it ends the row shows its recorded runtime. When the call is
outside the loaded history window the entry's own additive
`background_tool_name` and `background_tool_arguments` metadata supplies the
identity the row names - the same display projection the ordinary row uses, and
names only for a secret request; an entry without them keeps a plain readable
row, and the divider summary row is never drawn for a tool the Client can
name.
Structured output on that entry remains a future Agent field; until then the
Client reads the pinned `Output:` section (and the entry text itself for a card
answer).

The pending cards share the composer's material through `ComposerSurface`
behind one `WaitingCardFrame`, which owns the small title icon, title, optional
title trailing slot, body and end-aligned action row for permission, question
and secret cards in the timeline, the composer and the Background tasks list.
The frame takes the translucent fill without the backdrop filter everywhere: a
filtered layer inside a scrolling list captures its backdrop on every frame it
repaints. A revealed card blends its highlight over that fill and keeps the
primary outline. When the composer's blur is off, `BrainActivityView` uses the
same `showComposerBlur` state for both the composer and the waiting cards so both
surfaces stay solid, and a revealed card blends its highlight over that solid
fill. Permission cards put Decline, the Allow always menu (Allow in this
conversation / Allow in this workspace) that opens below the action row and
Allow once at the reading-direction end, put command and directory details
directly on the card without a tinted inner box, keep the optional deny comment
out of the layout until Decline asks for it, and never render a close X.
Question cards show progress beside the title, start-align options within
bounded wrapping constraints, give the custom-answer control a dashed outline
(compact for short options, full width for long options), share the last row
with Skip beside the custom answer (and beside Submit in custom-answer mode)
dropping Skip to its own row only when the width cannot fit it, and keep the
small-text Skip all action (`dismiss_all_clarifying_questions_btn`) that sends
one `user skipped this questions` entry per question with `allowed: true`.
Secret cards show reason, fields, a plain vault notice with no extra glyph, and
Skip / Save to vault in that order, with Save emphasised.

A tool row stays one line at its content height, the height the tool header had
before the unified cards: `ToolRowLayout` gives the title the remaining
width, puts the start-side controls (Send to background, the background mark,
Stop) directly after the title and its chevron so the name keeps its place while
a long name ellipsizes, and puts the duration last, taking only its own text
width plus the 6 px gap to the title, so every duration ends on the row's end
edge and the title gets the rest; a row without a duration reserves nothing.
A ticking duration is end-aligned and keeps, with tabular figures, the width
of the widest tick in its current units (minutes and seconds at two digits),
so gaining a digit never changes the title width; the one step where a new
unit appears (`59s` to `1m 0s`, `59m` to `1h`) may change it. A settled
duration keeps exactly its own width, and no duration is ever clipped. Controls keep their wide horizontal targets
(48 px action and 44 px interactive mark on phones, 28 px action and 26 px mark
on desktop) and fill the row's content height, never more: a row with Send,
Stop or the mark is no taller than a plain row, and no control reaches into the
neighbouring rows. The controls stay visible but disabled while
the Agent is offline, and Send appears only for a still-running call with no
background state. A moved call shows the
layers mark (`Icons.layers`) instead of a clock, word, timestamp or task id;
when the Background tasks panel is reachable and the scope advertises that tool,
the mark is a tappable control keyed `tool_open_background_tasks_<callId>` that
opens the panel, otherwise it is a quiet tooltip. The start controls are icon-only
and only for live work: a foreground running call gets Send to background
(`Icons.layers_outlined`, key `tool_send_to_background_<callId>`) unless its
event carries `background_move: false`, a call whose
background task is running gets Stop (`Icons.stop_rounded`, key
`tool_cancel_call_<callId>`) in the same muted action colour as Send, never the
error or primary colour, and a settled call gets nothing. The Background tasks
list reuses the conversation row's shared parts in `tool_row.dart` - the
`ToolRowHeader` shell, `ToolRowRunningMark`/`ToolRowFileMark` status marks,
`ToolRowTitle`/`ToolRowTitleText` title styling with chevron and error
adornments, `ToolRowSettledDuration`, and the `ToolRowExpandedBox`
terminal wrapper - so both rows keep the same heights and appearance; the
panel passes no background mark. No phone row wraps the task id. While
the Agent is offline the Background tasks list disables its stop icon with a
localized offline tooltip, live and in the phone sheet, instead of dropping a
cancel request on a closed connection. The plus-menu availability check
(`agentAdvertisesBackgroundTools`) reads `SessionCubit` and
`DeviceCapabilitiesCubit` non-nullably so a missing scope fails loudly instead
of presenting as an unsupported Agent.

## Stop

A `background_task` `stop` is the model ending its own task: the registry
cancels the task scope with `RunCancellationReason.assistantStop`, so the
command result says `Command stopped by the assistant.` with terminal reason
`stopped_by_assistant` and the second entry says `cancelled by the assistant`.
The durable task state stays `cancelled`. The user's own Stop (tool-row x,
panel stop icon, list Cancel), a timeout, session deletion and a restart keep
their exact wording and state. A claimed call whose scope closes while it runs
reports `Error: Command stopped by the assistant.` for that stop alone.
A question or secret wait, including one restored after restart, instead says
that the task was cancelled by the assistant and the request was not answered.

The `list` action is bounded: every live task (running or awaiting the user),
then the 5 most recently finished tasks, then one line with the count of older
finished tasks when there are any. `BackgroundToolTaskRepository.findListForSession`
builds that view from the same `findUnfinishedTasksForSession` live rows and the
first `findFinishedPage` page (`updated_at`, `task_id` finish order) plus the
finished count, so it never reads the whole table and the list action and the
Client's paged source cannot disagree. `output` and
`stop` still resolve any task id of the conversation, including an unlisted
finished one.

Stop ends the session's interactive waits but not a call the background still
owns. `SessionStopCoordinator` keeps the checkpoint of every card whose call
has a non-terminal background record, deletes the rest, and the `stopped`
payload carries the kept request ids as `kept_request_ids` (omitted when
empty, so an ordinary stop is unchanged). Replacing a parked request with a new
message runs the same checkpoint deletion and publishes the same
`kept_request_ids`, so a background card that still waits stays on screen. The
Client clears every pending card
of the session except the named ones; without the field it clears all, as
before. A restart after such a Stop finds the record still `awaiting_user`
with its checkpoint, so the card remains answerable. Its notification is not
withdrawn by that Stop or the turn end: the durable `awaiting_permission`
checkpoint keeps it alive (and keeps the 90-second escalation timer armed once)
until the request is answered, cancelled, times out, or its conversation is
deleted; a restored request's answer or cancel still withdraws it after an
Agent restart.

## Model-facing arguments

`BackgroundCallArguments` is the one owner of the three reserved model-facing
arguments (`background`, `background_after_ms`, `timeout_ms`) and of the
wrapper that adds them to every background-capable tool's spec. Each capable
tool supplies only its wording (`BaseTool.backgroundWording`): `shell_execute`
speaks of the command and alone carries the sentence about `&`, `nohup` and
repeated checks; `system_ask_user` speaks of the question card and its answer;
the `request` action of `system_secrets` speaks of the secret form and its result; `save`, `delete` and `list` behave as non-background tools and never move.
`system_ask_user` returns an answer received in the foreground to the same
turn. With `background: true` the card shows and the turn continues at once;
after `background_after_ms` a still-waiting card moves to the background.
In either background case the answer arrives separately.

`background` defaults to false. `background_after_ms` defaults to 60000 ms (one
minute) and clamps to `1000..600000`; its description states that default and
range, built from the same constants. `timeout_ms` has no default and bounds
the whole call, in the background too. Both durations are in milliseconds.

## Background tools group

`ToolGroups.backgroundTasks` is one all-together group holding `background_task`
and the background arguments of every capable tool. Switching it off in the
global baseline or a workspace makes `LocalRuntimeCatalog.buildTools` apply
`turnAllowsBackgroundTools(request.metadata) && toolGroupPolicy.isGroupEnabled(ToolGroups.backgroundTasks)`
to `ToolsRegistry.applyBackgroundToolsAllowed`. The model then sees neither
`background_task` nor `background`/`background_after_ms` (description sentence
included), `timeout_ms` stays, and the executor passes `allowMove: false` so
arguments, the move timer, and manual move requests cannot move a call. Tasks
already running keep running, deliver, and remain stoppable from the Background
tasks panel. `background_tools_v1` stays advertised because it is device-level
and also gates the panel list and Stop controls. Instead, a background-capable
call's `tool_use` start event carries the additive `background_move: false` flag
when the effective policy disallows moving (global or workspace group off, or a
foreground-only turn); absent means allowed, so older peers keep their behavior.
The Client hides only Send to background when the flag is false; Stop, the mark,
the panel, its menu entry and the inline link stay. A still-running call rebuilt
from history receives the same flag from the checkpoint's `tool_background_move`
metadata.

## Delegated runs

`sanad run` and `delegate_task` finish on their first terminal answer. Neither
starts background work. A `sanad run --session` turn can still receive the
result of an already-running task started by an earlier turn in that session.

- `sanad run` reuses its existing per-turn `run_command` metadata marker
  (`runCommandTurnMetadataKey`). `LocalRuntimeOrchestrator.buildSessionMetadata`
  strips it so it never persists as session metadata; a later owner turn in the
  same conversation keeps the full feature.
- `LocalRuntimeCatalog.buildTools` applies
  `turnAllowsBackgroundTools(request.metadata) && toolGroupPolicy.isGroupEnabled(ToolGroups.backgroundTasks)`
  to `ToolsRegistry.applyBackgroundToolsAllowed`; `DelegateTaskTool` sets it to
  `false` on its sub-runner's registry and attaches a `RunCancellationScope`
  around `subAgent.sendMessage`, so the production sub-turn arms `timeout_ms`
  deadlines and prepends ignored-argument notes.
- `ToolsRegistry.backgroundToolsAllowed` is the single decision shared by tool
  projection (`payloadSpecs`, `payloadSchemas`, `getSpec`, `background_task`
  visibility) and execution (`ToolExecutionCoordinator` passes it to
  `BackgroundCallArguments.split` and `runOrMoveWhenPossible`).
- Every provider request and compaction measurement transmits
  `ToolsRegistry.payloadSchemas`, the resolved spec projection: an ordinary
  turn sends every non-background-capable tool byte-identical to its raw
  `ToolSchema` in `payloadTools` order, and carries the shared wrapper's
  `background`, `background_after_ms`, and `timeout_ms` on every
  background-capable tool.
- In a delegated turn, schemas omit `background`, `background_after_ms`, the
  background description sentence, and `background_task`, while keeping
  `timeout_ms`. Calls never move by argument, timer, or move request; if the
  model sends `background` or `background_after_ms`, they are stripped and
  ignored with a note while `timeout_ms` keeps enforcing its deadline.
- `SessionQueueCoordinator` preserves the marker on in-memory queued turns,
  `SessionRecoveryRestorer._reconstructTurnRequest` restores it from durable
  `payload.session_metadata` for queued and suspended turns across a restart,
  and `SuspendedResumeService` reads the same durable event metadata
  (`runCommandMarkerInEventMetadata`) when an answered card rebuilds its
  resumed turn request.
- A pending steer stores its own request's marker in
  `session_pending_steers.run_command` (including queue-to-steer promotion),
  and a Send now promotion rebuilds durable event metadata and the fresh turn's
  request metadata from the promoted rows' own stored markers (a batch is
  foreground when any row is marked); an unmarked request never inherits the
  previous or active turn's marker.
- An older CLI that does not send `run_command` is treated as an ordinary turn
  and keeps background moves enabled until updated.
