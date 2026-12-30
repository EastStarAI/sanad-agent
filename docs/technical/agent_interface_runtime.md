---
title: "Agent Interface and Runtime Architecture"
description: "Architecture of gateway routing, active-run orchestration, Sanad protocol translation, recovery, and local/cloud platform adapters."
---

# Agent Interface and Runtime Architecture

## Layer Map

The interface domain connects runtime execution to CLI, local daemon, and cloud
gateway transports. Its primary layers are:

1. typed gateway events, responses, origin, and delivery models;
2. `GatewayManager` registration and response routing;
3. `SessionRunOrchestrator` admission and active-run coordination;
4. focused runtime collaborators for queueing, execution, recovery, and durable
   state transitions;
5. platform adapters for CLI, local WebSocket/HTTP, and cloud Socket.IO;
6. the shared Sanad protocol bridge and focused command/query handlers.

## Runtime Orchestration

`SessionRunOrchestrator` is the platform-neutral admission boundary. Each turn
has immutable ownership composed from session, work item, run id, and generation.
In-memory busy, queue, and cancellation maps are projections; durable work state
owns admission and restart recovery.

A provider-admission wait receives its turn owner (work item, run, generation)
from the caller and parks only that exact owner, and only while it is `running`
or `resuming`, in one transaction before anything is published. When the wait
ends, only the same owner in `waiting` is woken, and the resuming notice is
published after that commit; any refusal cancels the request before a provider
call, so a stop, a newer generation, or a replaced run is never adopted by an
older wait. A request without a turn owner (every compaction summary today)
still waits on the same limiter but never parks, wakes, claims a turn, or writes
a turn notice; compaction identity is owned by plan 619. Cancellation is read
per wait rather than captured once, so a later wait in the same turn observes
the provider change that targets it.

`SessionQueueCoordinator` manages FIFO and route rewrites.
`SessionTurnExecutor` binds stream callbacks to an active run and delegates model
execution to `AgentRunner`; its `TurnEventPublisher` publishes that run's live
tool, thought, reasoning, in-flight-snapshot, and pre-steer segment events behind
the executor's own ownership check, and its `SessionTitleRefresher` starts and
owns the admission-time intelligent title on the admitted turn's first stream
signal (deferred off stream delivery; none for a resumed turn or an already-final
title), and that title runs concurrently with the turn and is never awaited by
it. The refresher shares the in-flight guard and attempt budget with
`TitleService.recoverPendingTitles`, which skips only live-owned `running` or
`resuming` work. `SessionRecoveryRestorer` reconstructs queued,
waiting, blocked, and interrupted work after daemon startup. Tools, runtime
context, project instructions, and root skills resolve one execution target
through `ExecutionTargetResolver` (`execution_root`, `exec_root:` identity,
registered workspace, then the session's persisted `execution_root` /
`workspace_path` fallback), so a resumed row without a nested root still gives
the prompt and tools the same root and an explicit execution root is never
replaced by the no-workspace context. Shared request and
route helpers remain stateless so collaborators do not depend back on the
orchestrator.

Normal admission reads the session record once and carries that metadata through
workspace fallback, routing, title ownership, and queue admission. It does not
hydrate message rows for those decisions. An idle Send with a text or attachment
root commits the durable running work item, root user row, and staged
attachment claim in one admission transaction and publishes the canonical user
echo before runner construction and preparation; the runner reuses that stored
row by identity without a second append or history read, and notifies plugins
once at dispatch. The live user echo uses the committed
message/turn/request identity, while retries with the same raw request id reuse
that row without re-notifying plugins when the root already exists. Restart
recovery suppresses a duplicate echo through the admitted running work item's
persisted `eventMetadata` `root_precommitted` marker, stamped only inside the
admission transaction when the root commits; a Send that queues never writes
that marker. Queued and steer paths retain their own ordering and
aggregate-commit ownership.

Final delivery follows a successful idempotent terminal commit for the exact
owner. Automatic failover is bounded to one model invocation: every instance
that fails before streaming is excluded from the remainder of that invocation,
so multi-provider routing advances without revisiting an exhausted route and
falls back to controllable recovery when no qualified candidate remains. Stop
invalidates the active owner before awaiting cancellation, clears runtime
recovery and durable work, then allows later input to enter a new generation. Owned interrupted work resumes automatically from a recognized checkpoint. Every
started tool without a durable result is closed with a neutral unknown-outcome
result and returned to the model; recovery never re-executes that tool. Only
ownerless, malformed, or unrecognized checkpoints remain blocked.

A restart may repair a missing continuation checkpoint only for the narrow
pre-provider window: the exact owned user message is already durable and there
is no provider-in-flight marker, executing tool, completed result, or deferred
result. The repair is persisted as `initial_model_request` with an audit marker.
Every other missing or unknown checkpoint remains ambiguous and controllably
blocked. A failed resume publishes no `final_answer`.

Before rebuilding suspended runs, startup preserves an old-schema `blocked`
work item that persists behind a terminal provider notice instead of
reconciling it into a failed turn: the blocked owner, its notice, and its
queued FIFO messages remain intact, so Retry or a new message decides the
parked request. Ambiguous checkpoints and interactive waits remain untouched.

A terminal provider failure parks the request: it is never treated as a
closed turn. The recovery service publishes the `blocked` or `fatal` notice, the
owned work item becomes `blocked`, and the suspended run stays resumable. No
`failed_turn` row is written. A terminal failure with no owned automatic
attempt is always parked blocked, with no deadline and no `waiting` state. One
Retry rule applies to live events, hydration, and the persisted fallback:
Retry is offered while the request is parked, and absent while an automatic
attempt is scheduled. A new message while parked replaces the failed request:
inside the per-session serialization chain, one SQLite transaction writes the
new message's queued row, cancels exactly the parked work item, commits the
prepared tool terminals, deletes the notice and suspended checkpoints, and
recomputes the execution snapshot. Memory and events (suspended run, notice,
tool terminals, stopped acknowledgement, FIFO entry) change only after that
commit, and the new turn then starts immediately carrying both the failed user
message and the new one. A failed transaction changes nothing and reports the
message as not accepted, exactly like a storage failure. Completed tool results
and the partial streamed answer of the failed turn stay in history as an
interrupted turn keeps them. A crash after the commit leaves only the queued
row, which startup recovery claims and drains; a transient claim failure at
startup re-drives that same head with the bounded claim retry the running queue
uses, keeping the row in its FIFO place, and only an exhausted retry leaves it
for recovery.
A crash before it leaves the parked owner
and notice intact. A waiting request keeps its wake-and-resume semantics
instead of being replaced, and Retry without a new message resumes the parked
request. A daemon restart preserves the parked owner and notice.

A deterministic local runner failure (image capability, history projection,
thinking-wire rejection, storage full) throws `RuntimeTurnFailed` instead and
closes the turn. `FailedTurnCloser` validates the exact work/run ownership,
closes interrupted or unrecorded tools with neutral unknown-outcome terminal
results through the shared `InterruptedToolResolver`, and commits through
`FailedTurnCommitRepository` in one SQLite transaction: transition the work
item to `cancelled`, delete that session's recovery-notice row, persist one
display-only assistant `failed_turn` row
(`metadata.display_kind = failed_turn`), and recompute the execution snapshot.
Publication order is notice cleared, authoritative idle execution snapshot,
canonical `failed_turn`, then FIFO drain. The closed turn registers no
suspended run and emits no `final_answer`. A new message is admitted
immediately before and after daemon restart; manual Retry remains available on
the `failed_turn` row and is a new turn through
latest-root `session.turn_replay` with the `require_latest_root` precondition;
the daemon revalidates latest-root on initial, post-idle, and revision-retry
admission and rejects a stale card as `not_latest_turn` without Stop or
mutation, leaving ordinary earlier-message replay unchanged. Classification changes only the primary
action and whether automatic retries run, never Retry visibility, and Change
provider keeps each class's existing `uiActions` behavior and order. The
display-only row is stripped from
provider history, compaction, terminal classification, fork terminality,
search, and replay-root selection, and soft rewind supersedes it with the
replaced tail.

If the failed-turn closure transaction itself fails, SQLite rolls back every
row (tool terminals, notice deletion, history row, work state, snapshot). The
runtime never pretends the `failed_turn` marker committed: it emits a complete
assistant error response with metadata `error_code = failed_turn_pending_close`,
`pending_close = true`, and `storage_full = true` when the SQLite/OS failure is
a full disk, while retaining the consumed failure and exact owner in memory.
Before admitting or queuing any later send, the orchestrator retries the
owner-checked close against the still-intact durable owner. If storage is still
unavailable it rejects the new send with the same typed error and queues
nothing; once storage recovers the close commits (published in the normal
notice-cleared, snapshot, `failed_turn`, FIFO order), and the new send proceeds.
Because rollback leaves the durable owner and settled checkpoint untouched, a
daemon restart recovers that intact owner through normal startup recovery
instead of inventing a committed failure row.

## Controlled Daemon Restart

Controlled restart establishes a global drain across every active session.
New turns are queued durably, while queued successors, restored work, retries,
and automatic resumes cannot claim execution until the drain is cancelled or
the replacement process restores them. A provider request already in flight is
a restart blocker: the daemon waits for it to complete and persist. The
configured timeout is an observation window, not permission for an ordinary
restart to interrupt a provider request; provider-only windows repeat until
the request reaches a safe checkpoint. At that boundary the active run is
parked: it cannot begin another provider request or tool batch while the drain
owns admission. Provider admission atomically checks the drain and commits the
durable plus in-memory in-flight markers without an asynchronous gap, so the
restart safety scan cannot accept a checkpoint that the same run immediately
invalidates. Only `force=true` may revalidate the
exact work-item, run, and generation owner, cancel that stream, and proceed with
restart. A stale timeout snapshot cannot cancel a request that already
completed. On startup, an interrupted provider request automatically restores
its recognized `checkpoint_before_model_request` and resumes under the same
owned work item; an absent or unknown predecessor remains blocked without
invoking the provider. A definitive live failure such as rate limit restores
the same preceding safe checkpoint and retains its normal recovery policy.
The default safety timeout is 60 seconds and callers may provide
`timeout_seconds` between 1 and 3600. Each provider-only timeout repeats the
ordinary wait described above. Any other timeout fails without exiting unless
`force=true` was explicitly supplied.

The restart endpoint emits one response. For ordinary callers it waits until
all active work is restart-safe, flushes the success response, then exits. If
the response cannot be flushed, the prepared restart is abandoned, the drain
is released, and the daemon remains available. A restart invoked by a daemon
tool carries requester session and tool-call
identity: the pre-response safety scan excludes only that exact tool while all
other sessions must be safe; after the response, the daemon waits for the
requester result to reach an `after_tool_result` checkpoint before exiting.
Restart evaluation runs independently from HTTP acceptance, so health,
permanent stop, and unrelated WebSocket traffic remain available during the
wait. Permanent stop cancels the pending restart and owns the only subsequent
exit.

An unresolved interactive tool is already restart-safe when every unfinished
tool-call id is covered by a durable `awaiting_permission` checkpoint and no
provider request is in flight. Ordinary restart exits from that boundary
without waiting for the user, cancelling the tool, or requiring force. Startup
then changes the preserved running owner to `waiting` and republishes the same
Ask User or permission request identity. Partial coverage never hides another
unresolved tool in the same batch; that batch remains a restart blocker.

Accepting interactive input claims the checkpoint row from `awaiting_permission`
to `decision_ready` and stores the sanitized resolved decision in one
status-checked SQLite write, live or restored. A restored claim also transitions
the exact waiting/blocked work owner to `resuming` in that transaction. The
continuation adopts a normal `ActiveRun`, so Stop cancels execution and blocks
late publication while concurrent message input follows Steer. If the process
exits before consuming the decision, startup reclaims the stored unrun decision
once. One identity rule governs an allowed permission answer: the waiting
call's identity is its session, call, tool, hash of all arguments, canonical
execution root (a known no-root state for a conversation without a project
folder, never equal to a real root), and for a tool with a working directory
its resolved directory found the way that tool resolves it, captured at the
ask and computed again when the answer is used. A different, unknown or
older-request identity (including an unknown, deleted or changed root, a
given root that cannot be resolved, or shell_execute without a root) asks
again and stores no scope. Only an equal identity resolves everything that
needs await first (a policy resolution awaits every binding before reading
any row), then without any await in between reads the applicable session and
workspace denials, stops on a denial, otherwise spends the answer once and
stores any broader workspace or session choice as the live path does; without
a root that choice falls back to the session. A denied
permission or question answer remains `decision_ready` with its stored
decision; before an allowed permission can execute its external tool,
`PermissionManager` marks `executing_tool`, so a later crash records unknown or
interrupted outcome rather than replaying the side effect. Current checkpoints
never write `approved`/`denied`: startup retires legacy `approved` as started
(`executing_tool`) and legacy `denied` as a stored refusal (`decision_ready`
with `allowed:false`) before reconciliation. Only a value-free sanitized secret
decision enters `resolved_decision`: the claim stores it as `not_saved`, and
only a successful vault commit moves it to `stored` with the names on the live
and restored paths; a vault refusal becomes `failed`. A crash or vault failure
in between resumes the honest sanitized result once without replaying the
vault write, tells the model the secret could not be confirmed as saved and
that it can ask the user again, and never persists a secret value.

A forced timeout deliberately preserves ambiguous durable tool state for
startup recovery. Automatic startup remains fail-closed. Any later manual
recovery uses cause-neutral interruption text because the runtime may not be
able to distinguish forced restart, crash, process termination, or power loss.

### Managed Daemon Stop Interactive-Wait Preservation

A managed daemon stop (`DaemonRestartCoordinator.stop()` / `requestStopAll(preserveInteractiveWaits: true)`)
preserves unresolved interactive user-input waits (`system_ask_user` and tool-permission decisions)
with their durable checkpoints intact, mirroring restart safety. When every currently executing
tool in an active work item is covered by an unresolved checkpoint for that session whose status is
not `executing_tool`, the active work item transitions to durable `waiting`, in-memory run projections
are dropped without emitting synthetic cancellation or tool-result events, and the durable checkpoints
survive so subsequent startup recovery restores the pending decision. Explicit user Stop requests
(`requestStop` without `preserveInteractiveWait`) continue to terminalize interactive waits and emit
`stopped`. Checkpoints already in `executing_tool` status (decision allowed, side effect potentially
commenced) are not preserved and follow existing interrupted-tool recovery.

## Gateway Delivery

`GatewayManager` registers independent `BasePlatform` adapters and routes typed
responses according to producer-owned delivery policy:

- origin routes only to the originating platform instance;
- platform-family synchronizes related transports such as local and cloud Sanad
  clients;
- hardware targets a known hardware identity within one family;
- device addresses the local client-to-daemon direction.

Unknown origins and invalid or missing delivery policies fail closed. External
platform families remain isolated from Sanad-client synchronization. A platform
initialization or asynchronous send failure is contained so other adapters and
the daemon event loop remain available.

## Platform Adapters

The cloud Sanad adapter is an outbound Socket.IO client responsible for cloud
registration, credential refresh, reconnect, and cloud-only capability
advertisement. The local daemon adapter is an inbound loopback HTTP/WebSocket
server whose port is runtime configuration. Both use the same protocol bridge
and preserve device, hardware, session, request, run, model-step, tool-call, and
event identities.

The local daemon adapter keeps the socket lifecycle, the authentication gate
that every HTTP request and WebSocket upgrade passes before any route, response
fan-out with delivery scopes, and voice. Its HTTP surface has two owners:
`local_daemon/http_control_routes.dart` renders `/auth/logout`, `/auth/coupling`,
`/health`, `/update`, `/logs`, `/restart`, `/shutdown`, `/stop`,
`/authentication-exchange`, and `/capabilities`, and
`local_daemon/local_media_stream_handler.dart` streams attachment and
`view_image` media. Both receive their runtime owners as explicit constructor
inputs, so a route body never resolves a runtime owner through the service
locator and the platform never duplicates a route body.

In the local daemon server adapter, `DeliveryScope.platformFamily` fan-out broadcasts
gateway responses across connected local client sockets. When an envelope originated
from a specific session client (such as a CLI execution carrying `cli_client`), that
envelope device identity is preserved exclusively on the originating session socket.
All other connected peer client sockets receive the envelope stamped with their own
registered socket device identity (or fallback to the daemon local hardware identity),
preventing peer desktop or mobile clients from inheriting the CLI client device identity.
Local delivery presence tracking (`recordLocalDelivery`), deduplication instances, and
transport authentication remain unaffected.

The CLI adapter is an origin-scoped platform. New adapters implement the common
platform lifecycle, event stream, descriptor, and response delivery boundary
without adding semantic family branches to `GatewayManager`.

## Sanad Protocol Bridge

`SanadProtocolBridge` dispatches and translates; it does not own domain command
workflows. Focused handlers own provider, session query, workspace/MCP, device
settings, recovery, turn-replay, and session-control commands. Command-name
translation is owned by `protocol/canonical_command_translator.dart`: the bridge
only dispatches the canonical event it returns. Dependencies are constructor
inputs, including optional runtime owners resolved by composition rather than by
handlers reaching through a service locator.

The bridge exposes canonical device-first envelopes to both Sanad transports.
Runtime-rich turn requests preserve workspace, provider/model, thinking mode,
request identity, and typed delivery intent. The daemon classifies accepted
input as immediate, queued, or steer from durable state plus the current active
run.

Session list/history, title, route transitions, runtime notices, queued input,
pending steer, draft recovery, provider runtime, workspace browsing, MCP,
skills, device settings, permissions, platform tools, replay, and context usage
share this bridge. Detailed field and event schemas remain in
`docs/technical/communication_protocols.md`,
`docs/technical/provider_protocol.md`, and
`docs/technical/message_turn_replay_protocol.md`.

## Suspension and Resume

`PlatformRuntimeBridge` converts runtime permission/platform-tool suspension
into canonical requests and resolves responses back into pending runtime work.
The first valid permission response claims resolution atomically. The live
claim and the restored claim (including the fallback without persisted state)
both store the sanitized `resolved_decision` in the same checkpoint row write
that moves it to `decision_ready` (a secret starts `not_saved` and is updated to
`stored` only after its vault commit succeeds); startup reclaim resumes that
stored unrun decision once. If in-memory waiters were lost during restart,
persisted suspension state is the fallback owner. The live tool result history
save and deletion of its answered checkpoint commit in one SQLite transaction
on every result-saving path, including while a background task row is live; an
unresolved wait is preserved. Startup removes any checkpoint whose result is
already in history before reconciliation or recovery, so an older crash's
leftover answer is never resumed again. Only a cancelled unanswered wait uses
the status-checked unresolved delete. A wait that ends by its time limit
instead settles through the same status-checked claim the answer uses
(`awaiting_permission` with no stored decision becomes `decision_ready`
carrying the timed-out decision): the result transaction removes that row on
the live path, a stop between the claim and the delivery leaves startup
resume to deliver the timed-out outcome exactly once, and a question or
secret whose durable task deadline passed while the Agent was off is settled
the same way at startup. Whichever of answer or time limit claims the row
first owns it; the loser changes nothing. Recovered timeouts also use the
permission-resolution event to close the card on Clients. A Client that missed
the startup broadcast gets `ALREADY_RESOLVED` and a resolution event when it
tries to answer the same recently settled request.

An unresolved suspended checkpoint that matches every currently executing tool
call is authoritative evidence that the turn is waiting for user input.
Startup restores that work item as `waiting`; it must not classify the
interactive tool as an ambiguous interrupted side effect. The history healer
also preserves those unanswered tool calls until their checkpoint is resolved.
If an older daemon already wrote the false `blocked` state, startup reconciles
the matching unresolved checkpoint back to `waiting` and removes the stale
interruption notice.

This classification is stable across repeated force stops. Until a decision is
received, the same ask-user or permission request remains `waiting`; startup
does not synthesize a tool result, allocate a new request, or invoke the model.

Server-initiated MCP elicitation reuses the same canonical suspension family. `PlatformRuntimeBridge.requestElicitationPermission` validates the normalized form, emits `tool.permission_request` only to the owning session, honors an optional caller-configured timeout (unset by default, matching existing approval waits) and emits a value-free `tool.permission_resolved` (`resolved`, `timed_out` when a configured timeout elapses, or `cancelled` when the owning run is stopped/cancelled), and accepts only same-session, schema-valid decisions. An invalid enum value is refused with a message naming the allowed option values while the request stays pending, and the submitted value is never echoed. A zero-field confirmation accepts with empty content; a form with fields is never accepted empty. Live in-memory pending elicitations are projected through the bridge's pending-permission getters in the pending-permission shape for session history text/JSON and for the `sessions_list` pending indicator, taking precedence over a stale durable awaiting-permission checkpoint. `SessionStopCoordinator` cancels the stopped turn's live pending waits when a session stops, leaving a wait whose tool call already moved to the background pending (the user's answer, the task's own cancel, or its deadline ends it), and `McpRuntimeManager` releases its serialized server tail on cancellation/error/stop without a later connection overwriting the live map, so the next call on the same server can start and complete. `McpRuntimeManager` auto-accepts a zero-field confirmation with empty content without presenting a card only when the active call's effective stored workspace root policy is `fullAccess` (the same `WorkspacePolicyStore.resolveForRoot(WorkspacePolicyScope.toolRoot(...))` policy `PermissionManager` uses); turn-level bypass metadata never triggers it, a full-access form with fields still prompts, and the log is value-free (`MCP elicitation accepted: reason=auto_accepted_full_access`). Interactive terminal surfaces render validated forms, while non-interactive daemon-backed headless/REPL surfaces keep valid requests pending with an answer-path notice. The legacy in-process `CliPlatform` has no daemon/gateway intervention channel and therefore declines unrenderable non-interactive valid forms fail-closed; malformed requests, requests with no active serialized tool/session context or presenter, and requests that hit the declared caller timeout also decline fail-closed. Accepted values reach only the waiting MCP call; the in-memory resolution record retains the action alone, and no answer value enters logs or events. The managed tool-call active work budget (60 s) is suspended while the presenter waits for the human answer, so long approvals are not bounded by it, while an explicit caller timeout still applies; a failure after an elicitation exchange is surfaced without automatic retry and includes the bounded, credential-sanitized cause and runtime type, never a server error `data` payload or submitted answer values.

`SuspendedResumeService` reconstructs runtime context, reapplies the persisted
permission decision, atomically claims `waiting` or `blocked` work as
`resuming`, and resumes the assistant stream through normal canonical
delivery. It restores the original run/generation owner and commits the work
item as `completed` before publishing the terminal response. Resume never uses
an ad-hoc transport side channel. Once the terminal commit succeeds, it also
reconciles the orchestrator projection: the restored suspension and stale busy
ownership are removed and the durable FIFO is allowed to drain. This prevents
an `idle` database snapshot from coexisting with admission that still queues
new messages.

A suspended answer whose execution root or registered workspace folder is gone
is refused before the answer is claimed. `WorkspacePathResolver` and
`LocalRuntimeOrchestrator.buildSessionMetadata` throw one shared typed
`FolderMissingReason`; `SuspendedResumeService` and
`PlatformRuntimeBridge` classify only that typed result and apply the same
check to live permission/question/secret waits and restored checkpoints before
preparing or claiming anything. The answer's existing refusal reply carries
that message, and the request, checkpoint, work item, background record,
queued messages, and any recovery notice stay untouched, so Stop still closes
the request normally and the same answer succeeds once the folder returns.
Other target errors keep the existing resume path. A folder that vanishes
between the target checks or during post-claim tool/context setup is still
answered as typed `folder_missing` instead of `already_resolved`; a post-claim
setup failure closes the owning foreground work item through the durable
failed-turn path (`FailedTurnCloser` / `FailedTurnCommitRepository`), releases
the run, updates suspension/queue state, and emits the closed turn so the
conversation cannot stick.

Startup reconciles runtime notices against active non-terminal work before
hydration. A notice with no active work owner is deleted as orphan state, and a
global restore-failure fallback may block only sessions that still have active
work; terminal historical sessions remain idle.

Runtime notices and clears carry the current authoritative execution revision.
The Client rejects a notice older than its accepted execution snapshot, removes
an older notice when a newer snapshot arrives, and does not let a stale clear
remove a newer notice. History hydration binds legacy unversioned notices to the
execution revision delivered in the same envelope.

## History Pagination

`get_session_history` accepts an optional opaque `before_cursor` and a bounded
`limit`. The response returns canonical chronological messages plus
`next_cursor` and `has_more`. The cursor is a base64url-encoded JSON keyset made
from the oldest row's `(created_at, id)` pair; malformed cursors fail with
`invalid_before_cursor` instead of silently changing the requested page.

The database query orders by `(created_at DESC, id DESC)`, fetches one sentinel
row beyond the requested limit, and reverses the retained page before returning
it. This gives stable boundaries when messages share a timestamp and avoids
offset drift as new tail messages arrive. The initial request uses the same
protocol with no cursor, so the daemon never hydrates an unbounded transcript.

## History Projection

Live and reconstructed history use the same canonical identities and payload
shape. The root user message is persisted before its authoritative live echo;
its durable `turn_id` binds the active run once and is then copied to every
live thought, reasoning, tool-use, tool-result, final, and stopped projection
owned by that execution attempt. Resume recovers the same durable turn identity
rather than minting a replacement. Both Local and Cloud transports consume the
shared canonical translation, so the field is identical across delivery paths.

Reasoning remains distinct from final answer content. Tool use and result pair
by tool-call identity, model output segments by model-step identity, and run id
remains execution ownership rather than display identity. The latest
context-usage projection is restored without accumulating historical model
steps.
