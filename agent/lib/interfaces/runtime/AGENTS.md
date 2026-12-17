# Interface Runtime Contract

## Scope
This contract applies to `agent/lib/interfaces/runtime/`.

## Active Run Ownership
- Every turn is owned by immutable session id, work-item id, stable run id, and monotonically increasing generation.
- Only the current non-invalidated owner may broadcast callbacks, clear busy state, drain queues, persist execution state, or deliver a terminal result.
- Each `ActiveRun` owns one `RunCancellationScope`; Stop invalidates that scope synchronously before awaiting bounded cleanup.
- Stop invalidates ownership synchronously before awaiting cancellation; input received during that wait belongs to the next generation.
- Visible recovery is session-addressable, but cancellation, retry, stopped reason, and late-notice authority remain run-scoped.

## Admission and FIFO
- Durable active work owns admission; in-memory busy, suspended, and queue maps are projections only.
- A turn's model title starts once on the admitted turn's first stream signal, from the admitted opening message, deferred off stream delivery, and is never awaited by admission, the turn, terminal delivery, cleanup, or queue drain. A resumed turn starts none; any non-resumed admitted user-role turn on a still-pending session — including a drained queued user turn or a schedule dispatch — starts or upgrades one, while a fork child, named schedule, or already-final title starts none.
- Admission classification is a pure decision owned by `SessionInputClassifier`; only the orchestrator may act on it, and every projection, publication, durable reservation, route rewrite, and queue mutation stays in the orchestrator.
- Read active work and insert running-or-queued work atomically.
- Preserve strict FIFO for queued input and immediately drain queue-only sessions restored without a recovery notice.
- Queue promotion, deletion, route rewrite, and execution-snapshot recomputation commit through the execution aggregate owner.
- Steering targets the active run's runner and bypasses ordinary admission only through the dedicated steer lifecycle. A `steer_only` rejection is published even when the command carries no request id (uncorrelated), so a caller that cannot be correlated is never left with silence.
- Atomic pending-steer send-now is one serialized session-scoped runtime intent owned by `SessionRunOrchestrator.sendPendingSteerNow`, sharing `SessionStopCoordinator`'s per-session operation chain with `cancelPendingSteer` and full `requestStop` across interruption, promotion, and finalization; it validates receipt/target preconditions without mutation, interrupts only the active turn (or clears suspended recovery/notice/checkpoints when a recovered waiting/blocked session has no live `ActiveRun`), terminalizes executing tools as `cancelled`/`user_stop`, promotes every pending steer in receipt order into one shared batch turn whose first receipt-order anchor owns the single queued work item and dispatch, finalizes interrupted work when promotion does not commit, and publishes the authoritative result only after commit. No multi-command Client choreography can produce this transition.
- Turn thinking provenance: a turn `thinking_mode` equal to the session preference persisted before that turn (by `create_session`, a previous turn or a preference update) is a carried-over preference, not a fresh explicit choice. Before execution the orchestrator passes it through `ThinkingRouteSessionSync.revalidateCarriedTurnSelection`: an offered value is unchanged, while a value the target route does not offer falls back to provider default with the existing route-scoped correction. A value that differs from the persisted preference stays a fresh explicit request and admission still validates and rejects it.
- Idle manual compaction obtains its provider projection, ordinary tool list, and request settings from a session-scoped `AgentRunner` seed without admitting or inventing a user turn. Before the seed is built, `LocalRuntimeOrchestrator.prepareIdleRequest` registers the same per-turn tool catalog and builds the same runtime context an ordinary request of the session does, so the seed carries exactly what the next ordinary request will transmit.

## Turn Stage Attribution
- One `TurnStageTrace` covers one admitted send or queued turn from `handleEvent` entry before session lookup/classification through terminal emit. `TURN_STAGE_TRACE` is opt-in and defaults to quiet; `session_run_trace.dart` reads the cached `Config.turnStageTrace` resolved at configuration creation or explicit `reload()` (never stat/reload per event) and emits `intake` at entry. `create_session` and `stop` emit no trace, durable `received_at` semantics stay unchanged, and direct construction/turn calls run under `TurnStageTrace.runIfActive` so disabled sends fork no zone. `admission` times session lookup plus classifier, and `enqueue` separately times both durable queue-enqueue branches.
- `SessionQueueCoordinator.QueuedRun` carries the admitted trace and a `restored` flag through FIFO residence. `claimNext` starts its watch immediately before the existing durable SQLite claim and emits one `queued_claim` on the claimed item's own trace with the elapsed claim duration (`restored=false` for live-queued work, `restored=true` only for queue items reconstructed by startup recovery); restored work resolves a fresh trace before the claim only when tracing is enabled. Queue drain and recovery bootstrap execute the claimed constructor/turn inside `TurnStageTrace.runIn`; this isolates any prior turn's zone (and clears it when disabled) so a queued request can never inherit the preceding request's trace, sequence, or budget. Existing claim ordering and microtask scheduling are preserved.
- `turn_executor_trace.dart` owns bounded executor markers (`ownership`, `metadata`, `echo`, `capture_context_usage`, `terminal_commit`, `terminal_emit`, `find_durable_message`, `post_commit_lookup`). One line is emitted per stage or pre-idle save, never per stream delta or tool event; fields are ids/digests, counts, characters, booleans, closed enums/tokens, and durations only. Helpers check active trace and budget before computing fields or lengths; lookup/save helpers report rows only without re-scanning history, and exhausted helpers call `noteOmitted()`.
- Ordinary non-attachment direct order is `intake`, `admission`, `ctor`, `enqueue`, `find_durable_message`, `ownership`, `metadata`, discovery sub-stages (`discovery_workspace`, `discovery_attachments`, `discovery_host`, per-server `mcp_server` capped at 16, `discovery_mcp`), `build_tools`, context sub-stages (`context_instructions`, `context_skills`), `build_runtime_context`, `capability`, `reload_history`, `append_root`, `notify_message`, `echo`, one `save_history` per save, `capture_context_usage`, `terminal_commit`, `post_commit_lookup`, `terminal_emit`. Queued traces already carry `intake`, `admission`, and `enqueue` before the claimed drain emits `ctor` onward. Attachment turns also emit `attachments_admission` for `loadAdmission`, time root persistence including the attachment-store `claimAdmissionAndPersist` call as `append_root` with attachment count (this is the attachment persistence claim, distinct from the FIFO SQLite `queued_claim`), and time the awaited plugin notify. Sub-stages that do not run on a path may be absent; markers never read message content or file paths and never change control flow.
- `reload_history` measures the `SessionManager.getSession` metadata/cache read path and ends before the runner copies `session.messages.toList()`; `save_history` and lookup markers report row counts without a second content scan.
- `buildTurnRequestForEvent` and `defaultModelForProvider` remain stateless request helpers shared with admission and carry no trace state.

## Runtime Collaborators
- `SessionQueueCoordinator` owns queue projection, FIFO drain, and non-terminal route rewrites.
- `SessionInputClassifier` owns the pure admission decision only: reject a `steer_only` command with no live owner, report a stale queue promotion, steer, queue, or admit immediately. It holds no state and performs no mutation, projection, publication, reservation, or queue change; the orchestrator keeps sole admission and active-run authority and performs every one of those. Steerability is decided there from the active run, durable work, and recovery-notice projections plus owner callbacks, and the older-work projection is read only on the paths that need it.
- `SessionCommandOutcomePublisher` owns command-outcome event shape only — `session.message_classified`, `session.pending_steer_changed`, the typed `error` rejection for a refused steer, cancelled tool terminals, reused `stopped`, canonical promoted/steered user rows, `session.pending_steer_send_now_result`, the `*_result` command outcomes, and their wire naming. It publishes through the orchestrator's single response sink and never decides whether an outcome is published.
- `SessionSendNowCoordinator` serializes send-now intents per session on the shared stop operation chain without coalescing distinct request ids, resolves receipt/no-op/conflict prechecks, invokes active-turn/suspended interruption, commits the atomic promotion through `PendingSteerSendNowCoordinator`, finalizes interrupted work when promotion does not commit, publishes only post-commit events in the locked order, and drains the single anchor-owned promoted batch turn ahead of older queued input.
- `SessionPendingSteerCommandCoordinator` owns serialized pending-steer cancel and queued-message delete side effects plus their outcome publication on the shared chain; `SessionSteerAdmissionCoordinator` owns non-interrupting pending-steer admission, queue-to-steer promotion, runner buffer wiring, classification/pending-change projections, and canonical delivered root-row publication after commit.
- `SessionCompactAdmission` owns manual `/compact` admission ordering and the typed outcome. It receives the busy and compaction projections plus the compaction-owner barrier entry/release as typed callbacks, so admission cannot be bypassed and the barrier stays owned by the orchestrator.
- `SessionTurnExecutor` owns active stream subscriptions, turn callbacks, exception routing, the durable pending-steer delivery commit, and suppression of duplicate live echoes for pre-committed promoted roots (`root_precommitted`); `PrecommittedRootDispatch` moves the current batch's flagged roots in receipt order behind dispatched history, clears the batch's markers before context construction so the single batch prompt ends with every batch root, and reconciles orphaned markers against durable non-terminal work when later turns commit. It starts the model title once on the admitted turn's first stream signal (first content chunk or first tool/thought/reasoning event), after publishing that signal, passes the committed canonical root message when available, and never awaits it. `TurnEventPublisher` publishes the turn's live events — tool lifecycle, thought and reasoning deltas, the in-flight snapshot projection, and the completed pre-steer segment — only behind that executor's run-ownership check, so it never admits or owns a run itself. Streamed text is accumulated in growable buffers and never rebuilt per delta, and the in-flight projection stays owned by `SessionManager`, which materializes it only for a reader. `SessionTitleRefresher` owns the admission-time title start, delegates the per-session in-flight guard and charged-only bounded retry budget to the `TitleAttemptGate` owned by `TitleService` and shared with startup recovery, enforces resolved-provider timeout suppression, and owns the compare-and-set publication; it never runs at terminal delivery and catches admission errors with the session id and error type only. Startup recovery of pending titles is owned by `TitleService.recoverPendingTitles`, uses that same shared gate, and skips only work owned by a live turn (`running` or `resuming`), so `waiting` and `blocked` work is recovered while a live attempt is never raced. Normal and resumed tool-completion publication preserves the engine-authored byte-free media descriptor without reconstructing it from text or re-reading paths.
- `PlatformRuntimeBridge` releases a response emitter with the transport channel that registered it. A closed socket never keeps its own emitter alive, and releasing one channel never drops an emitter another live channel or the in-process CLI owns.
- `FailedTurnCloser` owns terminal-failure closure: validate the exact run/work ownership, resolve interrupted or unrecorded tools through `InterruptedToolResolver`, commit through `FailedTurnCommitRepository`, clear the recovery notice, publish the authoritative snapshot, emit the canonical `failed_turn` response, clear suspended/busy state, and drain FIFO. It never registers a suspended run or emits `final_answer`.
- `FailedTurnPendingCloseCoordinator` owns the rolled-back closure lifecycle: when `FailedTurnCommitRepository` returns `persistenceFailed`, it retains the consumed failure record and exact owner in memory, surfaces a complete non-`failed_turn` assistant error (`error_code: failed_turn_pending_close`, `pending_close: true`, and `storage_full: true` when SQLite/OS reports full storage), and never claims the `failed_turn` marker committed. Before admission or queuing any later send, it retries the owner-checked close; if still failing it rejects the new send with the same typed error and queues nothing, and if committed it clears pending state, publishes the closed turn, and lets admission continue. The durable owner and history remain untouched by rollback so restart recovery resumes the intact owner safely.
- `InterruptedToolResolver` is the shared owner for unknown-outcome and interrupted shell tool terminal records used by failed-turn closure and `SessionRecoveryRestorer`; both commit the paired tool result through the checked tool-terminal owner in the same transaction as their closure.
- `SessionRecoveryRestorer` owns startup reconstruction and classification of queued, waiting, blocked, running, and resuming durable work. Recovery queries join live sessions so legacy orphan work is ignored without a startup delete pass; the restorer must not run general `state.db` maintenance or retention deletes.
- `LegacyFailedTurnReconciler` runs during startup before rebuilding suspended runs and closes only positively identified legacy terminal-provider notices against their exact blocked durable owner (matching request, owner run/generation, provider, known non-`unknown` reason, settled checkpoint, and no unresolved/unpaired tools). It commits through `FailedTurnCommitRepository`'s explicit legacy-blocked path so the failed turn is anchored and FIFO drains; ambiguous or interactive checkpoints remain untouched.
- Shared request-id and route helpers remain stateless and must not import the orchestrator.
- `DeviceCommandAdmission` owns device-control admission: correlation against
  the daemon's registered cloud id or local hardware id, cross-transport
  duplicate `request_id`, confirmation tickets, explicit boolean force
  selection, and unbounded-timeout rejection. It also exposes `admitCorrelation` and
  `consumeConfirmation` for managed-remote workspace mutations and cloud-admitted
  MCP save/delete/inspect/complete. It does not inspect capability flags.
  `DeviceControlCommandHandler` executes update check/apply and supervised
  restart after admission.
- Runtime collaborators do not open database connections or duplicate table ownership.
- An in-process CLI owns and tears down its bridge sink, workspace/MCP runtime resources, orchestrator subscriptions, database owner, and state-root lease; it never starts daemon transports or schedulers.

## Secret Request Decisions
- `PlatformRuntimeBridge` resolves a `system_request_secret` response only with stamped `owner` authority and through `SecretAcquisition`: values go to the vault before the waiter completes, and only the value-free decision is retained, claimed into the durable checkpoint, or resumed. A refused response stays pending and logs its code only.
- `SuspendedResumeService` resumes a secret checkpoint with the sanitized result and never re-runs the tool.

## Terminal Commit
- Deliver final assistant output only after an idempotent durable commit validates the exact session, work item, run, generation, and expected running/resuming state.
- Stale, recovery-owned, or persistence-failed terminal outcomes do not deliver content.
- Rejected generated finals produce correlation-safe diagnostics without logging content.
- Terminal commit persists assistant state before transport publication.
- Live user echoes and final-answer publications use the committed history row's message/turn identity and eligibility fields; transport must not publish a pre-persistence copy that requires reconnect before Edit, Retry, or Fork becomes available.

## Stop, Retry, and Route Recovery
- Atomic stop clears notice, cancel token, suspended state, durable work, and queue ownership, then emits one authoritative clear/stop transition.
- Restored blocked work always exposes Stop, Retry, and Change Provider.
- Durable `blocked` work is never left without a recorded suspended run. A fresh turn that fails outside the engine's typed recovery has no resumable checkpoint: its exact durable owner is terminalized `cancelled`, it answers once with typed `error_code: turn_failed` carrying the refused request's `request_id`, only its own notice is cleared, and FIFO drains. A failed resume keeps its checkpoint, stays `blocked`, and records its suspended run so Retry, Change Provider and new-message resume can claim it.
- A terminal provider failure or deterministic local runner failure (image capability, history projection, thinking-wire rejection, storage full) throws `RuntimeTurnFailed` with a sanitized `TerminalFailureRecord`; it never publishes a blocked notice. The owned work item becomes `cancelled`, interrupted tools are terminalized with an unknown outcome, one display-only `failed_turn` row commits atomically with notice-row deletion and snapshot recomputation, and publication order is notice cleared, authoritative snapshot, `failed_turn`, then FIFO drain. The closed turn registers no suspended run. A new message is admitted immediately before and after restart; Retry is a new turn through latest-root `session.turn_replay`, always present in the descriptor actions for every failure class without changing per-class Change provider availability or order.
- The notice-gated new-message resume block is removed: a waiting turn leaves new messages queued behind it, while a closed failed turn never holds the session.
- Retry/resume must atomically claim waiting or blocked ownership before any provider call.
- A second concurrent claimant is an idempotent no-op; the first claimant owns route changes across runner, session, queue, persistence, and client confirmation.
- Provider/model changes rewrite every non-terminal work item, not queued rows only.
- Missing explicit model may use only the target provider's own default; otherwise remain blocked for explicit selection.
- Automatic failover requires the master enablement plus per-instance allowance and an atomic current-owner/current-notice/current-route claim.
- Failover candidates prefer same-template same-model, then another template supporting the exact same model; never fuzzy-match a replacement model.
- Preserve controllable recovery on stale claim or when no exact compatible candidate exists.

## Restart Recovery
- Persist continuation checkpoint kind, completed tool results, executing tools, replay-safety metadata, and owner identity.
- Controlled restart drains every active session in caller-selected observation windows. An ordinary restart keeps waiting across provider-only timeout windows until the in-flight provider request completes and persists a safe checkpoint; it never cancels that request. Only explicit force restart may interrupt the exact still-current work-item/run/generation owner and proceed with an unknown provider outcome. Other ordinary unsafe timeouts never exit.
- Once an active run reaches its first safe checkpoint under restart drain, it is parked there. The safety scan may accept restart only while every next provider admission is closed; an active run must not consume another provider request or invalidate the accepted checkpoint before exit.
- While restart drain owns admission, queue new work durably and do not promote queued, restored, retry, or auto-resume work until cancellation or the next process restores it.
- A pending full database vacuum may run only after a controlled restart is safe and its single response has flushed, immediately before process exit. Its failure is contained and cannot cancel the accepted restart.
- A tool-origin restart may exempt only its exact requester identity before the single response and must await that tool's durable post-response checkpoint before normal exit.
- A requester-bound deferred result is a valid post-response checkpoint only
  when its typed descriptor is durable; recovery must resolve its terminal
  launcher outcome into the same tool call instead of replaying the mutation.
- Permanent stop supersedes any prepared or waiting restart and prevents the cancelled restart from issuing a later normal exit.
- A safe preparation may complete as a permanent supervised stop when an external launcher is taking ownership; this must preserve the checkpoint boundary while preventing the old supervisor from respawning.
- Owned interrupted work with a recognized checkpoint resumes automatically. Every started tool without a durable terminal result becomes one neutral unknown-outcome result visible to the model; recovery never replays that tool, including tools marked replay-safe.
- Ownerless, malformed, or unrecognized interrupted work remains blocked rather than guessed complete.
- A crashed foreground shell with owned persisted progress is terminalized once as `interrupted`, including bounded partial output and verified containment cleanup. Resume restores the original assistant tool call and its matching terminal result into canonical history before invoking the model; recovery itself does not replay the command. Missing or conflicting ownership remains blocked.
- Manual Retry and Change Provider remain available for blocked recovery but are not prerequisites for a recognized owned interrupted-tool continuation.
- An unresolved suspended checkpoint covering every executing tool call is an interactive `waiting` owner, not an ambiguous interrupted-tool failure.
- The same fully covered unresolved interactive checkpoint is a safe ordinary-restart boundary. Restart preserves the unanswered ask/permission and must not require force, synthesize a tool result, or classify the tool as interrupted.
- Repeated startup while an interactive checkpoint is unanswered preserves the same request in `waiting`; it emits neither an interruption result nor a blocked notice.
- Interactive-wait classification applies to every restorable state, not only `running`: a `resuming` owner whose claim was recorded but whose user-input tool never re-ran, and a `blocked` owner covering the same checkpoint, both return to `waiting`. None of them may inherit automatic unknown-outcome tool recovery.
- Permission or clarifying input persists its resolved decision and claims durable `resuming` ownership atomically. A second process interruption reclaims `decision_ready` once without losing the answer; an approved permission marked `executing_tool` is never replayed and follows unknown-outcome recovery.
- Every claimed suspended continuation adopts a real `ActiveRun`; Stop invalidates and cancels it, late output fails publication ownership, and concurrent message input becomes Steer rather than Queue.
- The suspended continuation must commit `completed` before terminal delivery, then reconcile the orchestrator's in-memory suspension/busy projection and drain queued work; durable `idle` cannot coexist with stale admission ownership.
- Startup may hydrate a runtime notice only when active non-terminal work owns it; terminal historical sessions cannot receive fallback recovery notices.
- Restored waiting work recreates a real auto-resume callback and claims suspended ownership before publishing resuming/cleared state.
- A failed resume preserves controllable ownership and cannot silently strand work.
- A crashed running checkpoint with explicit resume intent remains resume work through FIFO; ordinary queued messages remain new turns.
- A turn reconstructed from durable work restores the ingress-stamped `command_authority` from its stored command payload, so a recovered owner turn keeps its owner-only tool set and its provider request matches the predecessor.

## Pending Steer and Draft Recovery
- Reserve pending steer durably before it enters history; delivery publishes only after history, durable steer identity, causal placement anchor, lifecycle state, and history revision commit atomically.
- Resolve delivery/cancellation exactly once by raw request id and owner run/generation.
- Failed history persistence rolls back in-memory mutation without losing text.
- New normal steers are appended as separate `role: user`, `input_kind: root_turn`, `replay_eligible: true` rows at the next valid post-tool boundary (or as a separate late user row); the committed delivery persists `history_revision` and publishes the canonical user-row event with `request_id`, `message_id`, `turn_id`, `root_turn`, `replay_eligible: true`, `history_revision`, and `isComplete: true` without a duplicate model-boundary echo. New writes never mutate tool results or stamp `steer: true`. Legacy embedded markers remain read-only and non-replayable.
- Atomic send-now promotes every pending steer in `received_at ASC, request_id ASC` order in one SQLite transaction with cancelled tool terminals (`cancelled`/`user_stop`), active work cancellation, one shared fresh batch `turn_id` owned by the first receipt-order anchor row that owns the single promoted queued work item ahead of older queued work, execution snapshot, and a durable `(session_id, request_id)` receipt. Every promoted root remains its own `role: user`, `input_kind: root_turn`, `replay_eligible: true` row carrying its own `message_id`/`request_id`, `root_precommitted`, and `history_revision`; sibling rows stay in the shared batch turn and never dispatch separately. Future flagged roots are excluded from model context until the batch dispatches as one provider prompt ending with all batch roots in receipt order (one model call and one assistant answer); legacy promoted roots without a batch turn id keep singleton behavior. Stop/delete/cleanup clears the batch's markers in place once no member request id has non-terminal work so visible roots remain ordinary history and later turns reconcile orphaned markers; legacy null-`message_id` rows are not backfilled, cannot be targeted directly, and receive a fresh UUID when promoted as siblings in the shared batch turn. No-op/error outcomes mutate nothing; exact retries return the receipt, a reused request id for another target returns `request_conflict`, and commit failure rolls back so every pending row remains retryable under `storage_unavailable`.
- Send-now leaves ordinary FIFO queued input and the composer draft untouched and produces no stop-draft recovery. After commit, publishing order is cancelled tool terminal(s), reused `stopped` when an active turn or durable suspended recovery work existed, pending changes, promoted canonical user rows, result, snapshot, then the single promoted batch turn dispatch. When promotion does not commit after an interruption (including `already_delivered` races), finalization commits cancelled terminals, cancels active work, recomputes the snapshot (retrying minimal cancellation after unexpected cleanup failures so guards cannot stick), publishes cancelled terminals/`stopped`/snapshot/result, and releases guards/drains for normal send and retry. Restart never re-sends promoted rows.
- Stop draft recovery excludes already-promoted batch roots from recovered items (durable history) while still cancelling their non-terminal promoted work and releasing the batch's `root_precommitted` markers. Pending-steer Delete sends an additive optional `recovery_owner_token`; `SessionPendingSteerCommandCoordinator` delegates to `StopDraftRecoveryCapture.capturePendingSteerDelete`, which atomically cancels and, only for a winning `cancelled` outcome with a non-empty token, stores a Stop-recovery outcome with `recovery_reason = pending_delete`, `stop_request_id` equal to the cancel command request id, and one `pending_steer` item, then publishes `session.stop_draft_recovery`. Non-cancelled and token-less cancels write no outcome/event; acknowledgement accepts only the matching owner token and history redelivers unacknowledged outcomes.
- A late steer that follows a completed assistant model step publishes that pre-steer segment as a completed thought before resetting terminal accumulation; live and history projections must not discard it.
- Restart never injects a pending steer into a new generation; unresolved pending/delivering rows become durable draft-recovery outcomes unless history proves delivery.
- Recovered text and owner tokens never enter logs or broadcast payloads; pending steer text never appears in send-now result or error payloads.

## Message Turn Replay
- Replay targets any active replay-eligible `root_turn` by `message_id`, `turn_id`, `request_id`, and `expected_history_revision`. Latest-only targeting is not a rule, and origin (typed, queue, steer, Send now, batch) never changes eligibility or behavior.
- Messages with empty text content remain replay-eligible if attachments are present.
- Soft rewind and replacement-user acceptance commit atomically; the CAS
  transaction revalidates the exact active replay-eligible root row and
  supersedes it and every later active row. History is never truncated, and
  rewind without a durable replacement is not admitted. Admitted replacement
  attachments atomically update `user_attachments` to the new message
  ownership, retaining superseded attachments on superseded rows.
- Compaction is a non-destructive model projection over active rows. In the
  same transaction, rewind marks terminal `session_compaction_operations` rows
  whose retained-tail end is at or after the target row superseded via the
  separate `superseded_by_turn_id` marker (status stays completed/failed), so a
  target before or inside a compaction drops it from active boundary reads,
  lifecycle hydration, and fork cloning while the record and diagnostics stay
  stored; earlier active rows resume projection, boundaries whose
  retained-tail end precedes the target stay intact, and in-flight `started`
  operations are left to their lifecycle.
- Legacy `steer` rows are not replay boundaries, including pending, delivered,
  and embedded legacy steers. New promoted/steered rows are `root_turn` and
  replayable targets. Earlier batch siblings sharing the target's `turn_id`
  remain active. Dispatch waits for an authoritative `idle` snapshot after
  scoped stop. Missing snapshot state is not dispatch authority.

## Materialized Session Fork
- `session.fork` copies the active prefix through a durable terminal final answer in one transaction.
- Steer-superseded thoughts, incomplete/failed/cancelled rows, and tool-call asks are not forkable targets.
- The client sends source session and target identities only. The child starts idle with new message/turn identities.

## Workspace Resolution
- Path lookups never register a workspace: resolving an id or path returns the supplied id, the exact stored path, the innermost registered workspace whose root equals or contains that path, and otherwise that path's `exec_root:` identity. Only an explicit create registers a folder.
- The resolution is one rule for every read caller (`describeWorkspace`, workspace policy queries, catalog and runtime-context resolution, session metadata, resume, and CLI lookups), so a session that carries only an execution root can never appear as a registered workspace.

## Workspace Filesystem Mutation
- Resolve stable workspace UUIDs to their current daemon-owned path before filesystem, MCP, skill, or permission access; a missing path remains visible but fails execution until repaired.
- Display-name rename never mutates the filesystem, and Change Path never rewrites session/work-item workspace ids.
- Remote workspace-picker mutations remain daemon-owned and operate on directories only.
- Folder create accepts an existing parent plus one validated child name; never accept a client-assembled create target path. Workspace registration from a remote pick accepts only a selected existing directory, which the daemon revalidates.
- Managed-remote (cloud) paths resolve only inside the runtime Home's `workspaces` root, derived from the injected Home and never from a fixed Home directory name. A managed path must be absolute, NUL-free, free of raw `..` segments, and an existing directory with no symbolic link at any component below the root. Registered workspaces outside the root are not browsable or mutable from the cloud.
- Managed `create_workspace` takes exactly one of `name` or `path`, and never registers the root itself.
- Rename and delete refuse a folder that is, or contains, a registered workspace with `workspace_in_use`; they never rewrite workspace paths.
- Managed listings omit symbolic links and build entry paths lexically. Every mutation, including managed create, revalidates on the serialized mutation queue immediately before the filesystem call.
- Rename and delete reject filesystem roots, symbolic links, non-directories, missing paths, traversal names, and occupied rename destinations.
- Recursive delete requires an explicit client confirmation, but daemon validation remains authoritative regardless of client behavior.
- Workspace-record removal is metadata-only: it deletes the registered
  workspace row and never deletes the directory, files, sessions, or messages.

## Verification Boundary
- Runtime changes require focused tests for FIFO, stale ownership, stop, retry, route rewrite, terminal commit, and restart reconstruction.
- Persistent/restart behavior requires SQLite-backed simulation, and system-boundary changes require daemon-backed restart coverage.
