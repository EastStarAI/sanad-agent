# Sanad Gateway Protocol Contract

## Scope
This contract applies to `agent/lib/interfaces/platforms/sanad_gateway/`.

## Bridge Ownership
- `SanadProtocolBridge` dispatches and translates only; focused handlers own domain command/query workflows.
- `protocol/canonical_command_translator.dart` owns the accepted command set and the canonical event each accepted command produces, with two exceptions that `SanadGatewayBehavior` routes before the general protocol bridge and the translator never admits: the two background tool commands (`SanadGatewayBehavior.backgroundToolCommands`), and the two `read_aloud.*` commands (`ReadAloudCommandHandler.commands`), because they need the identity of the sending connection. `SanadProtocolBridge.handleCommand` only dispatches the event it returns, after its single pre-translation `buildSteerAttachmentRefusal` check from `protocol/steer_attachment_refusal.dart` for explicit attachment-bearing `steer` / `session.steer` / `think` + `mode: steer` commands (non-empty or invalid `attachment_ids`), which emits one correlated `error` with code `steer_attachments_unsupported` via `SessionCommandOutcomePublisher.steerRefusalPayload` and mutates nothing. `CanonicalToAgent.isAttachmentBearingSteer` owns recognition and `CanonicalToAgent.translate` keeps returning `null` as the fail-closed guard. A new command is added to exactly one translator table or branch, never as another literal case in the bridge, and the translator never renames a command: an accepted command's canonical event type is its own wire name. Response translation belongs to `AgentToCanonical.translateResponse`, which prefers a canonical event the response already carries in metadata and falls back to `AgentToCanonical.translate`; `SanadProtocolBridge.translateResponse` only forwards to it.
- `SessionControlCommandHandler` owns the device-directed pending-steer cancel, queued-message delete, and stop-recovery acknowledgment/claim commands. Pending-steer cancel forwards the additive optional `recovery_owner_token` to the runtime owner, which atomically captures a `pending_delete` Stop-recovery outcome only for a winning `cancelled` outcome with a non-empty token. The bridge routes those four canonical events to it and never mutates the orchestrator for them itself. The replay handler passes its command request id as the scoped stop request id, and the runtime-stop handler passes the payload request id, so those token-less outside stops capture claim-required `daemon_restart` recovery through the runtime owner.
- `SessionPendingSteerSendNowCommandHandler` owns `session.pending_steer_send_now`: it validates only the closed `{request_id, session_id, message_id}` intent, emits typed `invalid_request` / `pending_steer_unsupported` rejections when it cannot delegate, and otherwise calls the runtime owner without emitting a second result. The runtime publishes the authoritative `session.pending_steer_send_now_result` after commit.
- `BackgroundTaskQueryHandler` owns the Client's background task source (Task 927): `get_background_tasks` answers one session's live tasks (durable non-terminal rows plus the live registry) and one keyset page of its finished command tasks newest finish first with an opaque session-bound cursor (a finished question or secret request is never listed there; the query filters those tool names out so the page stays full and the cursor stays right), while `get_background_task_output` still answers such a task by id, and `get_background_task_output` answers a running task's bounded partial output or a finished task's delivered entry from the stored second entry; a finished shell JSON result envelope stays whole while only its `output` field is tail-bounded (plain text keeps the ordinary whole-text bound), so the Client can still parse it; when a finished task's entry is still owed (delivery waits for an active turn or a compaction), both reads take the delivery owner's `pendingSecondEntry` projection instead, so state, arguments, runtime and the bounded output match what delivery will write; a task of another session is `task_not_found`. Both are session-scoped commands admitted by the translator, read neither the loaded history page nor a history projection, and are announced by the additive `task_source` member of `background_tools_v1` that `capabilities_loader.dart` advertises. `SessionQueryHandler.buildThreadsEnvelope` carries the same `background_tasks` summary per session row, read in one grouped query for the page (counts plus awaiting `awaiting_tool_call_ids` task identities) and omitted when both counts are zero. The tail/anchored `session_history` runtime-state payload carries that same summary for its one session with both counts always present, including zeros, so an open conversation outside the list page settles without another request; it is omitted when no persisted runtime state is available, matching an older Agent. The live counts signal is published by `BackgroundTaskSummaryPublisher` on `session.background_tasks_changed`.
- `ReadAloudCommandHandler` owns `read_aloud.speak`, `read_aloud.cancel`, `read_aloud.options`, `read_aloud.voices` and `read_aloud.select` for both transports; speaking delegates to the one `ReadAloudSessionOwner` (`agent/lib/interfaces/runtime/read_aloud_session_owner.dart`), which owns the queue, the sequence, and the single end of every request. Only the connection that asked is answered or may cancel, a connection that ends cancels its own requests, the text never enters logs or durable state, and `read_aloud.audio` logs at FINE only. The voice list and choice commands (task 1384) read local state and the provider runtime; options and the provider page row never ask the network, while voices/select may await an account-provider binding's voice list. Selection refuses an unusable cloud connection before writing and writes only through `ReadAloudSourceStore`. An ordinary reading follows the stored local Egyptian speaker. The provider page's read-aloud task row reads the snapshot built in `di_read_aloud.dart`.
- Local and cloud Sanad platforms share translators, envelopes, handlers, session channels, and canonical behavior.
- Handler dependencies are explicit constructor inputs. Handlers must not resolve runtime owners through `getIt`.
- Optional runtime owners remain nullable composition inputs and are resolved lazily by the bridge.
- Local runtime query handlers remain transport-neutral.

## Canonical Envelope
- Use device-first canonical envelopes with explicit device, hardware, session, request, origin, and typed delivery identity.
- Every wire instant (`timestamp`, `created_at`, `updated_at`, `last_user_message_at`, `route_updated_at`, `started_at`, `terminal_at`, `received_at`) is an absolute UTC instant encoded as ISO-8601 with a `Z` suffix through `WireInstant` (`agent/lib/interfaces/wire_instant.dart`). Translator, session-payload, and history-projection owners never emit a local `toIso8601String()`; parsed metadata instants are normalized to UTC at the boundary. A zone-less legacy string is read by clients as UTC, not local time.
- Do not emit legacy agent type fields or legacy thread identity in new payloads.
- `thought_stream` and `reasoning_stream` payloads carry the optional `stream_seq`: an integer that starts at `1` per stream key (`stream kind` + `model_step_id ?? run_id`) inside one run, increases by exactly `1`, and never wraps. It is allocated once at the stream source, so both transports serialize the identical value; a terminal event and every history row stay sequence-free.
- Preserve opaque event id across transport copies and preserve run/model-step/tool-call distinctions.
- A session-bound Local Gateway response retains the explicit device identity captured for that session. A later unrelated command on the same socket must not replace it with another device or hardware identity; socket identity is fallback-only when no session identity exists.
- A newly accepted Local Gateway socket starts with the initialized Agent `hardware_id`, so platform-family events emitted before its first command still carry the canonical local inventory identity. Do not emit or accept a synthetic local runtime identity.
- `thinking_mode` is the only session/persistence/protocol field name; do not accept or emit aliases.
- Every request-correlated response carries the original request id.
- `model.snapshot_result` is a bounded client projection: it never carries the cached raw provider `model_metadata`, which stays Agent-internal for capability derivation.

## Cross-Transport Delivery Presence
- Platform-family fan-out is Local-first and awaited before Cloud serialization. Local write failures are isolated and remain Cloud-eligible.
- `DeliveryPresenceController` owns bounded in-memory event-local delivery results. The Cloud adapter consumes each result once, intersects it with the fresh Gateway-authored Cloud instance lease, and emits sorted `local_delivery_client_instance_ids` only for instances that received the same canonical `event_id` locally.
- Local delivery results and Local membership never leave Agent memory except for that one event-local exclusion list; missing/expired/ambiguous state preserves Cloud egress.
- Delivery-interest suppression applies only to uncorrelated egress. A reply that carries the `request_id` of a command received on the Cloud socket has a known Cloud requester and is always emitted to Cloud: right after a Client Cloud reconnect the Gateway interest set can still omit that requester, and a suppressed reply is never retried.
- A notification instruction (`notification.dispatch` / `notification.withdraw`) is always eligible for Cloud egress and bypasses the interest gate through `DeliveryPresenceController.claimResponseEgress`, which exempts exactly that event. The account-scoped step exists for the device the live interest set cannot see, so suppressing it strands a run that is waiting on a human. No other event gains that exemption.

## Local Runtime Context
- Rebuild per-turn workspace tools before assembling fresh runtime-owned system context for the runner.
- A workspace context cache may be reused only for identical workspace identity and must invalidate when the workspace changes.
- Persist per-turn route/workspace metadata required for canonical history without persisting the ephemeral system prompt.

## Turn Admission and Echoes
- Translate `think` into a typed runtime request preserving session, message, workspace, provider/model, thinking mode, request id, delivery intent, and ordered opaque attachment ids.
- Initial user attachments use the authenticated private `attachment.admit` command before `think`. Its closed payload accepts name, declared size, SHA-256, and base64 only; the receiver enforces 5 MiB/file, 4 files, 20 MiB/message, verifies bytes before staging, returns only opaque ids after success, and removes every partial/staged item on failure. The same request id owns admission and turn claim.
- Hosted attachment uploads (`HostedBinaryRelay`) never reject a chunk, commit, or cancel because its upload start is still staging: Socket.IO does not await listeners, so those handlers wait for the in-flight start of the same upload id before validating it.
- A pending admission contributes exact Agent-owned paths while per-turn tools are built, so an unscoped attachment turn can expose `view_image` immediately without broad workspace permission. The durable user-message claim remains atomic and restart removes every unclaimed staged payload.
- The orchestrator alone classifies automatic input as immediate, queued, or steer from durable state plus current active run.
- Sanad local and cloud transports consume orchestrator-authored user echoes; clients must not synthesize acceptance or queue rows.
- A queued echo preserves raw request id and queued marker; promoted execution uses the same id without the marker.
- Steering targets the active runner, preserves command/target/run identities, and appends new writes as separate `role: user`, `input_kind: root_turn`, `replay_eligible: true` rows at the valid post-tool boundary; an auto-intent `think` steered by the runtime keeps its ordered admitted attachments on that root row (claimed atomically in the same transaction), tool results are never mutated, and legacy embedded markers remain read-only compatible. Explicit `steer`, `session.steer`, and `think` + `mode: steer` commands never carry `attachment_ids`; they are refused once before translation with `steer_attachments_unsupported`.
- Late steering after the final tool boundary appends a separate user row within the same active run, resets pre-continuation terminal accumulation, and does not stamp `steer: true`.
- `session.pending_steer_send_now` is a session-scoped atomic intent owned by the runtime; `pending_steer_send_now_v1` gates the Client action. Promotion publishes separate root rows sharing one fresh batch `turn_id`, claims each pending row's ordered staged `user_attachments` rows inside its single transaction, carries `attachment_ids` on the anchor work-item payload, and dispatches one anchor-owned batch turn (one provider call and one answer); a claim mismatch rolls the entire promotion back leaving pending/staged rows intact, and legacy promoted roots without a batch turn id keep singleton behavior. Publish authoritative result outcomes only after commit, never log pending text, and keep turned-off-capability Clients on the non-interactive pending label with no fallback composition.

## Session and History
- `create_session` bootstraps without execution and preserves an explicit supplied title.
- `session.stream_state` answers from the in-memory in-flight projection alone: the running stream with its `stream_seq` watermark and `snapshot: true`, or an explicit `absent` (`idle` or `unknown_session`). It never paginates, projects history rows, or rebuilds a timeline, and a request without a whole `session_id` fails typed as `invalid_request`.
- Workspace-associated session events include workspace identity and recoverable display metadata.
- Session lists use keyset ordering by the canonical activity timestamp then session id. Fork creation initializes the child at commit time so it leads the list; afterward only canonical user acceptance advances ordering.
- Reject incompatible filters, malformed cursors, and non-positive limits explicitly.
- History omits absent optional runtime, metadata, and request fields rather than emitting null.
- Hydrate durable pending steer, unacknowledged draft recovery (including `pending_delete`), runtime notice, route transitions, canonical reasoning/tool/final/failed-turn events, and latest context usage.
- A durable display-only failed-turn row (`role: assistant`, `metadata.display_kind = failed_turn`) projects as the additive canonical `failed_turn` history event before final-answer or terminal classification. It carries the committed `message_id`/`turn_id` identity, normalized `metadata`, UTC `created_at`, and top-level sanitized descriptor fields (`request_id`, `replies_to_message_id`, `provider_instance_id`, `provider_display_name`, `model`, `reason`, `retryable`, `title`, `message`, optional `provider_message`, and `actions` — snake_case, always including `retry` for every failure class while `change_provider` keeps each class's existing `uiActions` behavior and order). Live translation of a committed failed-turn `GatewayResponse` emits the same identity and descriptor before `isComplete`. It is display-only: never a provider message, never a terminal final answer, and old Clients ignore the unknown type safely.
- Tool input/output appears once in canonical fields and is not duplicated in content.
- `view_image` tool results expose only deterministic opaque media identity, safe name, verified MIME/dimensions, and availability in live/history projections. The authenticated loopback media route resolves bytes from the exact durable typed result without creating another stored copy; it requires matching hardware device, session, and media identity, permits one valid byte range, and emits private/no-store plus `nosniff` headers. Cross-device/session requests and malformed scopes return no image bytes, and bytes/base64/private paths never enter events or logs. When history pagination splits an oversized tool result from its originating assistant turn, tool context (`tool` name and `view_image` media projection) resolves from the originating tool call within the same session boundary, never returning synthetic or cross-session state.
- User-message attachment live/history projections use `UserAttachmentPolicy.publicProjection` only; active pending-steer snapshots and lifecycle events project the same path-free ordered descriptors from their staged rows. The authenticated loopback attachment route resolves an exact session-owned durable reference or still-staged pending preview through the owning attachment store (relative references are rooted in that store's state-home boundary), revalidates size and SHA-256 before response, emits a generic filename with `private, no-store` and `nosniff`, and returns no payload for wrong device/session/media scope or changed bytes.
- Route-transition history snapshots provider display names and projects automatic failover only, the set the Client renders live. A notice is inserted right after its durable `anchor_message_id` row; a legacy notice without one resolves, at session scope, to its request turn's newest tool result whose real `terminal_at` precedes it (else the turn's root user row). Each notice appears on exactly the one page that holds its anchor; only a notice whose identities resolve to no active row stays tail-only. Synthetic-timestamp comparison is forbidden.
- Session history has two owners behind `SessionQueryHandler`: `handlers/session_history/session_history_projector.dart` projects durable page rows (row shapes, stable event ids, terminal-classification input, latest context usage) from explicit inputs, and `handlers/session_history/history_row_placement.dart` places and builds the compaction-lifecycle, fork-marker, and automatic-failover rows. The handler keeps envelope assembly and every runtime-state input. Payload order, stable event ids, `TerminalAssistantClassifier` classification, and synthetic-row placement are contract-level; do not fold row projection or placement back into the handler. Envelope session/fork identity, title, metadata, and cursor/revision propagation resolve from the metadata-only session record (`getSessionRecord`) plus the bounded page read; the history-envelope path never calls full-history hydration (`getSession`).
- `get_session_status` (session-scoped, accepted by `CanonicalCommandTranslator`) returns the bounded `session_status` projection owned by `SessionStatusHandler` under `handlers/session_status/`: when the session is known, its existing session payload identity/route/timestamps plus `execution_snapshot`, `in_flight`, optional `runtime_notice`, `pending_permission_request`, whole-session `summary`/`message_count`, `failed_turns` count, optional `latest_failed_turn` descriptor, and latest visible `compaction` (`compaction_id`, `status`, `trigger`). It never calls `getPersistedMessagePage`, never invokes `SessionHistoryProjector`, never bulk-decodes or retains active `messages` rows, and never returns a `messages` array; counts come from a narrow streaming SQL classification scan, the optional failed-turn descriptor reads at most the latest active display-only row, and compaction visibility comes from narrow active-row anchor lookups. An unknown session omits `title`/`created_at` so callers keep reporting `session_not_found`; a missing `session_id` returns a typed `invalid_request` error. An explicit `include_persisted_context` request projects the persisted metadata `context_usage` with its `persisted_metadata` source marker instead of a history-row-derived value, and an explicit `include_usage` request resolves the authoritative session route and attaches the allowlisted `provider_usage` projection from `ProviderUsageCliReader`; plain status/history stay free of provider I/O, and a failed usage read never fails the session answer. `provider.usage.read` is the dedicated CLI usage command with the same projection and deadline+cache rule, while `provider.usage.get` stays unchanged for the Client.
- Whole-session projected counts, visible compaction count, and latest-compaction selection are owned by `SessionMessageRepository`/`SessionManager` (`evolution/db/session_history_summary.dart`) and the shared `CompactionHistoryAnchor` owner (`evolution/compaction/compaction_history_anchor.dart`). Counts follow `_summarizeMessages` rules including embedded steered `user_message` rows, reasoning/thought, tool-use/result, and terminal final answers; `message_count` also includes the visible synthetic history rows (compaction lifecycle, fork marker, automatic-failover notices) using the same inclusion rules as history, so whole-session summary parity survives synthetic rows. Latest compaction follows full-history anchor placement. `handlers/support/session_runtime_projection.dart` owns the shared pending-request, execution-snapshot, runtime-notice, and session-payload lookups used by both history and status handlers.

## Recovery Commands
- Retry/continue route changes broadcast authoritative session preference confirmation to the Sanad client family only after runtime ownership succeeds.
- A suspended-resume continuation publishes the same surfaces as a live turn: provider reasoning stays `reasoning_stream`, ordinary text stays `thought_stream`, and every delta keeps its stream key's ordinal rather than restarting the numbering a consumer already advanced.
- Concurrent resume is idempotent; already-resuming never mutates or publishes a competing route.
- Restart draft recovery is text-free until a first-writer claim succeeds; only the winning direct response carries recovered items. Every recovery item may carry additive staged `attachments` descriptors (`attachment_id`, `media_id`, `sha256`, `safe_name`, `mime_type`, `kind`, `byte_size`, staged rows only, ordered `created_at` then `attachment_id`; `media_id` and `sha256` are the staged row's public media identity and digest so the Client restores the file through the existing attachment media route) on Stop, `pending_delete`, and restart outcomes; text-only items omit the field, recovered pending rows keep `attachment_ids`, and recovery never claims or resends input.
- User-stop and pending-delete recovery require their private owner token for acknowledgment. Restart recovery requires the durable winning claimant id.
- History and broadcasts never grant recovery ownership or expose claimed text.
- Turn edit/retry admits any active replay-eligible root row (including earlier and pre-compaction rows), classifies replay safety before cancellation, requires explicit unsafe/unknown confirmation, rejects steer targets before Stop, rejects a `require_latest_root` failed-card target as `not_latest_turn` when a newer active root exists on every inspection and revision retry without Stop or mutation while preserving flagless earlier-message replay, serializes one replay per session, waits for an authoritative `idle` snapshot after scoped stop, then atomically soft-rewinds (marking terminal compaction operations whose retained-tail end is at or after the target row superseded via `superseded_by_turn_id`, retained for diagnostics and excluded from active projection, lifecycle hydration, and fork cloning) and accepts the replacement user record before dispatch. Existing attachment references are cloned inside the Agent into distinct replacement-admission ownership; new bytes are accepted only from the private authenticated replay command after size/hash validation. Failed or stale admissions discard only their unclaimed staged payloads. Messages with empty text remain replay-eligible when attachments are present. Queued turn execution exercises the full `SessionTurnExecutor` -> `AgentRunner` -> serialization adapter pipeline with attached retained files, verifying model identity, outbound media MIME/data bytes, and atomic completion. On the client, inline edit preserves editor draft and attachments across typed known failures and uncertain transport drops with zero automatic resend, permitting manual retry until authoritative acceptance.
- `session.fork` materializes an independent child from a durable terminal final-answer identity. The daemon copies the active prefix server-side in one transaction; the child starts idle and does not inherit runtime work. Child history derives one stable `session.forked` UI event from session lineage without persisting it as a model-visible message. It follows the last active fork-copied row (`origin_message_id` set), so it stays between the copied prefix and post-fork turns and appears only on the page holding that row.

## Runtime Queries and Provider Commands
- Shared handlers own workspace list/create/remove/tree, MCP list/save/delete/replace/inspect, skills, slash commands, device settings, provider setup, models, session queries, recovery, replay, and remote update/restart.
- Provider account usage limits (Task 55) are read-only and instance-first: `provider.usage.get` fetches a `ProviderUsageResult` typed `available | unsupported | unavailable | auth_required | failed`; `provider.usage.support` returns per-instance capability flags so clients never hardcode a catalog. Result snapshots never carry credentials or raw provider payloads. Usage failure is fully contained — it must not change instance status, readiness, or the ability to execute model requests. The CLI usage surface (`provider.usage.read`, Task 662) is additive: one bounded live attempt (~3 s deadline, real cancellation) with an in-memory last-good fallback, answered as `available | unsupported | not_fetched` through one allowlist that carries counts, not credit ids, raw bodies, or exception text. `provider.usage.get` keeps its existing wire contract.
- Separate owners hold the gateway command families: `WorkspaceCommandHandler` owns workspace
  list/create/remove/tree, folder mutations, and workspace security policy, and routes that family's
  canonical events through `buildEnvelope` so the bridge only emits its envelope; `McpCommandHandler`
  owns MCP configuration, import/export, OAuth, and inspection;
  `CapabilityDiscoveryCommandHandler` owns skills and slash discovery;
  `ComputerUseCommandHandler` owns computer-use permissions;
  `ToolGroupsCommandHandler` owns the two-scope tool-control projection and its
  scoped write (`tools.groups`, `tools.set_group`), requires device-owner authority
  to write, and returns the Agent's authoritative projection rather than a locally
  patched one;
  `SecretCommandHandler` owns device-owner user secrets listing, rotation (set), and deletion without exposing or logging values.
  `ScheduleCommandHandler` owns the mutating schedule commands (create, update, pause, resume, run-now,
  delete) and `ScheduleQueryHandler` owns the schedule queries (list, preview, runs); both call
  `CronScheduler` with device-owner authority, never a repository, and project structured rows and runs
  only. `schedule_run_failure_notice.dart` is the family's only publisher of the live, model-invisible
  `schedule.run_failed` notice, injected at the composition root as the scheduler's failure sink rather
  than grown into another handler. Shared managed/cloud admission
  decisions live in exactly one support owner that all four use. `WorkspaceMcpCoordinator`
  remains the single MCP runtime owner, and the MCP confirmation-token salt has exactly one
  owner — the MCP handler; never mint a second salt or duplicate an admission decision.
- Workspace browsing starts from real host roots locally and returns parent metadata; path-only workspace creation derives display name from the folder basename. Cloud-admitted calls always inject `managed_remote` (a client-sent value never downgrades it) and are confined to the runtime Home's `workspaces` root: root-scoped browse, create by name or by a selected nested folder, and preview tokens for recursive delete and relocate.
- Workspace filesystem handlers remain transport-neutral. The cloud adapter
  dispatches remote create, relocate, browse, and folder mutations without
  session registration. Wrong-device still fails closed. Cloud MCP commands
  dispatch the same way with `cloud_admitted`, except `replace_mcp_config`
  which stays rejected as `remote_mcp_management_disabled`. Read-only list,
  inspect of non-STDIO drafts, import/export preview, Advanced read/preview,
  and OAuth status/start/cancel admit by correlation. Save, delete, Advanced
  save, STDIO inspect, and OAuth complete require a revision fingerprint and
  one-time confirmation ticket. Snapshots and logs never carry secret values.
  Cloud-origin turns still execute locally or remotely configured MCP tools
  through `PermissionManager`.
- Device settings expose a whitelist only, never secrets, validate the complete mutation before write, report process-environment overrides as externally managed, and acknowledge restart-requiring mutation before scheduling controlled restart.
- Remote update, restart, workspace, and MCP management do not add capability
  flags. Every Online device may send those commands. `DeviceControlCommandHandler`
  executes update check/apply and supervised restart after
  `DeviceCommandAdmission`. Cloud workspace commands use managed-remote
  admission. Cloud MCP commands use `cloud_admitted` admission; root-document
  `replace_mcp_config` remains rejected.
- Runtime capabilities advertise the running Agent release version as the additive nested `capabilities.agent_version` key, populated from `loadAgentVersion()` and distinct from the `bridge_version` protocol sentinel. Older Agents omit the key; Clients treat absence as unknown and never substitute a Client version.
- Capabilities remain safe with zero configured providers and do not instantiate adapters or perform provider model discovery.
- Provider templates hide unimplemented auth flows.
- Provider auth start requires instance identity; default selection requires ready status.
- Model refresh remains multi-stage under one request id and model snapshots expose authoritative instance readiness with normalized instance-local model ids.

## Remote CLI Relay
- `RemoteCliCommandHandler` runs the Agent's existing command runner in-process with injected standard I/O sinks, event sink, and signal stream: never evaluate a shell and never reimplement a CLI command.
- Reject a duplicate `request_id` while an execution is in flight, and while its completed record is inside the bounded deduplication TTL. Pruning that TTL is also what drops post-terminal late copies.
- Contain caller disconnect by cancelling the active execution, and materialize caller brief content into a managed temporary location that is always cleaned up.
- Command payloads, argv, and standard input never enter logs or durable state.

## Permission and Platform Tools
- Sensitive approval uses canonical permission request/response and persists enough state for restart recovery.
- `think` and `steer` never mutate Workspace permission policy. Only the
  explicit `workspace.set_permission_mode` command may change it, and it
  resolves the daemon-owned root from a registered `workspace_id` rather than
  trusting a client-supplied path.
- Every ingress path stamps `CommandAuthority` by overwriting the reserved
  `command_authority` field. The authenticated loopback transport and the
  authenticated Cloud Gateway transport are both `owner` (a sender may only
  lower it); any other transport is `unverified`. Turn translation strips
  approval-authority keys, a client-supplied `workspace` map, and raw
  filesystem root targets (`execution_root`, `workspace_path`, and path-shaped
  `workspace_id`) from non-owner turns, so an unverified sender can only name a
  registered workspace. Widening workspace
  policy requires `owner`. The remote CLI relay runs under its relay authority.
- A command's `emitEnvelope` reaches only the requester. Family-wide events
  that other clients must see (for example `workspace.policy_changed` and
  `session_deleted`) go through `GatewayManager.publishFamilyEvent`.
- Session deletion is always a family announcement, never only the requester's
  reply: the `delete_session` response stays the correlated `origin`
  acknowledgement of that `request_id`, and the same mutation also publishes
  one `session_deleted` event with `session_id` alone, so every connected
  Sanad client drops the conversation whether the delete came from the CLI,
  another device, or the Client itself. The announcement names no request
  identity, so it can never release another client's in-flight wait, and a
  client applying both copies it already received must stay idempotent.
- Platform-provided tools use canonical platform call/result and remain distinct from daemon-local execution.
- Permission resolution is first-writer-wins and resumed execution reapplies the persisted decision before invoking the gated tool.

## Cloud Device Authentication
- A key-bound `sanad_agent` Device Credential never registers by bearer possession alone. Request a one-use Gateway challenge, then send an ES256 proof over `SOCKET`, the canonical Gateway registration target, nonce, bounded issue time, and fresh JTI.
- Authentication-lock timeout during reconnect registration is transient and contained within the cloud adapter. Retry only while the socket remains connected, coalesce concurrent registration callbacks, and obtain a fresh challenge instead of replaying a nonce observed before or during contention.
- Agent registration preserves the device-runtime `capabilities` object and negotiates transport features separately through `transport_capabilities`; delivery-presence advertisement must never replace or change the runtime capability schema.
- The registration proof uses the same Agent-owned P-256 key approved during Device Authorization. Never send the private key, device code, or proof through logs or durable protocol state.
- One-command pairing is a separate provisioning grant but has the same final possession boundary: request a challenge before claim, send pairing token plus public JWK and proof, and retain the same key/credential for fresh-proof lost-response recovery.
- User `sanad_client` access credentials are not an Agent registration fallback for new key-bound enrollment. Their login or rotation must not start Agent registration, and an Agent registration rejection must never refresh the User credential family.

## Logging and Restart
- Local Gateway binds only to loopback and authenticates every HTTP request and
  WebSocket upgrade before route handling. The credential is owner-only in the
  active Sanad Home and appears only in the dedicated header. Host must match
  the configured loopback authority and port; any supplied Origin must be in
  the explicit allowlist.
- `LocalDaemonServerPlatform` owns the loopback socket lifecycle, that
  authentication gate and its credential-free failure envelopes, response
  fan-out with delivery scopes, and voice.
  `local_daemon/http_control_routes.dart` owns the route bodies for
  `/auth/logout`, `/auth/coupling`, `/health`, `/update`, `/logs`, `/restart`,
  `/shutdown`, `/stop`, `/authentication-exchange`, and `/capabilities`, and
  `local_daemon/local_media_stream_handler.dart` owns the attachment and
  `view_image` media routes. Each owner receives the runtime owners it needs as
  explicit constructor inputs instead of resolving them through the service
  locator, and the platform never re-implements a route body. A new control
  route belongs in the routes owner; a new media projection belongs in the
  media owner.
- Source-development health responses expose the inherited launcher id and
  runtime nonce only as local ownership evidence; neither value is an
  authentication credential, and managed mutation still requires the complete
  launcher lease and client identity to agree.
- After an authenticated Local WebSocket upgrade, a Client may send one bounded `client.hello` with protocol/version, Client instance UUID, allowlisted display metadata, and capabilities. The Agent records that instance only for the lifetime of the authenticated Local socket; hello remains correlation-only, grants no command authorization, carries no Cloud assertion, and never creates cloud-published Local presence.
- Native desktop authentication reconciliation is local-only. Accept exactly `{"type":"authentication_exchange"}` with no additional fields, reload owner-only `auth.json`, and broadcast no credentials. Reject unexpected fields before payload logging; never route this event through the cloud platform. CLI writers retry the authenticated HTTP trigger within a strict bound, require an explicit credential-free acknowledgment, treat an absent daemon as expected, and surface a restart instruction when a reachable daemon does not reconcile.
- Automatic co-located coupling uses the authenticated loopback HTTP surface only. It may return bounded status, expiry, and non-secret enrollment request identity; it must never return or accept User tokens, Device Credentials, private device codes, proofs, or account identity. Authenticated body-free `DELETE` cancels the current pending enrollment through the Agent-owned private device code and proof, invalidates stale redemption completion, and returns only bounded status so the next start owns a fresh request. Query-bearing and unsupported-method requests fail closed.
- Explicit Agent logout is admitted only as an authenticated local Desktop `POST /auth/logout` with no query or body. It delegates to `AuthManager.logout()`, returns bounded credential-free status, disconnects cloud authorization through the normal auth change signal, and never stops the Local Gateway.
- Keep streaming events at fine/debug log level, and keep anonymous ephemeral local probe sockets at FINE end to end: socket accept/register/disconnect, read-only probe commands (`get_session_status`, `get_session_history`, `session.stream_state`, `get_sessions`, `get_background_tasks`, `get_background_task_output`), and `session_status`/`session_history`/`background_tasks_list`/`background_task_output` responses never emit INFO records. Only a socket identified by a valid `client.hello` emits one concise INFO connect and one INFO disconnect line. Mutating commands and terminal events stay concise at INFO, including `tool_permission_response`. Command lifecycle logs use one privacy-safe stable Client reference shared with Sessions & Devices: authenticated instance identity is preferred, account-session identity is a legacy fallback, normalized kind/platform remain bounded prefixes, and raw ids never enter logs. Origin delivery retains the correlated Client tag; multi-recipient delivery uses `[clients]` rather than claiming one recipient. Malformed or absent identity falls back to `[client]`, and free-form metadata, command envelopes, and payloads never enter logs.
- Fine payload dumps use `SecretsRedactor.redactForLog`. Nested `secrets` maps and secret-shaped values must never appear in command, protocol, or device-event logs.
- Daemon restart and permanent stop use the shared restart coordinator so local HTTP and protocol callers preserve acknowledgment delay and supervisor exit semantics.
- Long-running restart safety evaluation must not serialize local HTTP acceptance; health, stop, and unrelated WebSocket upgrades remain responsive while a restart waits.
- Never log secrets, raw recovery text, pending steer text, Client instance ids, event ids, presence assertions, origin projections, command/event content, or full envelopes/tool payloads.
