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
- Admission classification is a pure decision owned by `SessionInputClassifier`; only the orchestrator may act on it, and every projection, publication, durable reservation, route rewrite, and queue mutation stays in the orchestrator.
- Read active work and insert running-or-queued work atomically.
- Preserve strict FIFO for queued input and immediately drain queue-only sessions restored without a recovery notice.
- Queue promotion, deletion, route rewrite, and execution-snapshot recomputation commit through the execution aggregate owner.
- Steering targets the active run's runner and bypasses ordinary admission only through the dedicated steer lifecycle. A `steer_only` rejection is published even when the command carries no request id (uncorrelated), so a caller that cannot be correlated is never left with silence.
- Turn thinking provenance: a turn `thinking_mode` equal to the session preference persisted before that turn (by `create_session`, a previous turn or a preference update) is a carried-over preference, not a fresh explicit choice. Before execution the orchestrator passes it through `ThinkingRouteSessionSync.revalidateCarriedTurnSelection`: an offered value is unchanged, while a value the target route does not offer falls back to provider default with the existing route-scoped correction. A value that differs from the persisted preference stays a fresh explicit request and admission still validates and rejects it.
- Idle manual compaction obtains its provider projection, ordinary tool list, and request settings from a session-scoped `AgentRunner` seed without admitting or inventing a user turn. Before the seed is built, `LocalRuntimeOrchestrator.prepareIdleRequest` registers the same per-turn tool catalog and builds the same runtime context an ordinary request of the session does, so the seed carries exactly what the next ordinary request will transmit.

## Runtime Collaborators
- `SessionQueueCoordinator` owns queue projection, FIFO drain, and non-terminal route rewrites.
- `SessionInputClassifier` owns the pure admission decision only: reject a `steer_only` command with no live owner, report a stale queue promotion, steer, queue, or admit immediately. It holds no state and performs no mutation, projection, publication, reservation, or queue change; the orchestrator keeps sole admission and active-run authority and performs every one of those. Steerability is decided there from the active run, durable work, and recovery-notice projections plus owner callbacks, and the older-work projection is read only on the paths that need it.
- `SessionCommandOutcomePublisher` owns command-outcome event shape only — `session.message_classified`, `session.pending_steer_changed`, the typed `error` rejection for a refused steer, the `*_result` command outcomes, and their wire naming. It publishes through the orchestrator's single response sink and never decides whether an outcome is published.
- `SessionCompactAdmission` owns manual `/compact` admission ordering and the typed outcome. It receives the busy and compaction projections plus the compaction-owner barrier entry/release as typed callbacks, so admission cannot be bypassed and the barrier stays owned by the orchestrator.
- `SessionTurnExecutor` owns active stream subscriptions, turn callbacks, exception routing, the durable pending-steer delivery commit, and the per-session in-flight title guard. `TurnEventPublisher` publishes the turn's live events — tool lifecycle, thought and reasoning deltas, the in-flight snapshot projection, and the completed pre-steer segment — only behind that executor's run-ownership check, so it never admits or owns a run itself. Streamed text is accumulated in growable buffers and never rebuilt per delta, and the in-flight projection stays owned by `SessionManager`, which materializes it only for a reader. `SessionTitleRefresher` decides and publishes the post-terminal intelligent title. Normal and resumed tool-completion publication preserves the engine-authored byte-free media descriptor without reconstructing it from text or re-reading paths.
- `PlatformRuntimeBridge` releases a response emitter with the transport channel that registered it. A closed socket never keeps its own emitter alive, and releasing one channel never drops an emitter another live channel or the in-process CLI owns.
- `PlatformRuntimeBridge` exposes live in-memory pending permission/elicitation projections and cancellation hooks: session history and `sessions_list` query paths prefer the live pending entry in the pending-permission shape over a stale durable awaiting checkpoint, union live pending session ids into the list indicator, and `SessionStopCoordinator` cancels live pending waits on stop. Cancellation resolves the waiter with a value-free `cancelled` outcome and preserves unrelated pending waits.
- `WorkspaceMcpCoordinator` serializes MCP configuration mutations and their post-write unreferenced-secret cleanup so concurrent saves cannot prune a reference another save just wrote; cleanup is fail-closed on malformed documents, boundary errors, or an unavailable/opening vault and logs counts or bounded reasons only. It forgets a deleted or revoked connector on the same MCP runtime manager the turn catalog uses, so that connector's tools leave immediately while every other connector's cached offering stays.
- `WorkspaceConnectorCoordinator` owns the connector catalog projection and the connect flow: it lists entries with this Agent's connection state and never a configuration or secret, and it connects one entry by delegating the write and the authorization start to `WorkspaceMcpCoordinator`, so a catalog connector is one ordinary configuration under the Agent Home.
- `SessionRecoveryRestorer` owns startup reconstruction and classification of queued, waiting, blocked, running, and resuming durable work. Recovery queries join live sessions so legacy orphan work is ignored without a startup delete pass; the restorer must not run general `state.db` maintenance or retention deletes.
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

## MCP Elicitation Decisions
- `PlatformRuntimeBridge.requestElicitationPermission` forwards a validated form to the session that owns the active MCP call over the canonical `tool.permission_request` event, honors any caller-configured elicitation timeout (unset by default, matching existing approval waits), and emits a value-free `tool.permission_resolved` with outcome `resolved`, `timed_out`, or `cancelled` so a timed-out or stopped card clears while the caller resolves the server request fail-closed. The bridge never auto-accepts a form; the stored full-access zero-field exception belongs to `McpRuntimeManager` before presentation. The manager's 60 s active tool-call budget is paused while this presenter waits, so bridge wait duration alone never times out a managed call; an explicit elicitation timeout remains the only default-free bound on the presenter wait.
- A live in-memory pending elicitation is projected through the bridge's pending-permission getters in the pending-permission shape for session history and the session list pending indicator, taking precedence over a stale durable checkpoint and clearing after answer, decline, cancel, or stop.
- A response resolves only the pending request of the same session and kind. Cross-session, unknown, wrong-kind, malformed, schema-invalid, or empty answers for a form with fields are refused without consuming the pending request; an invalid enum value is refused with a message naming the allowed option values without echoing the submitted value; a zero-field confirmation accepts empty content. Accepted values complete the waiter; only the action is retained in the in-memory resolution record, and no answer value enters logs, events, or resolution records.
- The in-process CLI (`CliPlatform`) renders validated forms through the shared terminal prompt when stdin is interactive, masks secret-marked fields, re-prompts invalid input, and declines malformed requests or unrenderable non-interactive input fail-closed because it has no daemon/gateway intervention channel to leave an answerable pending request. Headless `sanad run` and the REPL keep valid elicitations pending when they cannot prompt, printing a value-free notice with the `sanad session permission --elicitation-action` answer path.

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
- A late steer that follows a completed assistant model step publishes that pre-steer segment as a completed thought before resetting terminal accumulation; live and history projections must not discard it.
- Restart never injects a pending steer into a new generation; unresolved pending/delivering rows become durable draft-recovery outcomes unless history proves delivery.
- Recovered text and owner tokens never enter logs or broadcast payloads.

## Latest-Root-Turn Replay
- Replay targets the latest active `root_turn` by `message_id`, `turn_id`, `request_id`, and `expected_history_revision`.
- Messages with empty text content remain replay-eligible if attachments are present.
- Soft rewind and replacement-user acceptance commit atomically; the CAS
  transaction revalidates the target as the latest active root. History is
  never truncated, and rewind without a durable replacement is not admitted.
  Admitted replacement attachments atomically update `user_attachments` to
  the new message ownership, retaining superseded attachments on superseded rows.
- Steer is not a replay boundary, including pending, delivered, and
  embedded steers. Dispatch waits for an authoritative `idle` snapshot
  after scoped stop. Missing snapshot state is not dispatch authority.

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
