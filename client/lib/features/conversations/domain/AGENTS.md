# Conversations Domain Contract

## Scope
This contract applies to `client/lib/features/conversations/domain/`.

## Store Ownership
- `ConversationCacheStore` is the sole in-memory facade for conversation cache, drafts, workspace expansion, pagination state, and per-device destinations. Internally, responsibilities are decomposed across cohesive owners behind this facade:
  - `CacheGenerationGuard` owns device, workspace, and section generations, and staleness rejection.
  - `WorkspaceCacheProjection` owns workspace lifecycle mutations (creation, update, removal, refresh, error) and expansion projection.
  - `SessionSectionCache` owns conversation sections, session collections, selection, loading and error flags, and viewport anchors.
  - `ConversationDraftCache` owns draft read, write, recovery, and clear operations for existing sessions and New Conversation. Its device-context callbacks (`getContext`, `updateContext`, `ensureDeviceContext`) are required, so a New Conversation draft write can never be silently skipped.
  Owners receive dependencies through explicit constructor parameters or typed callbacks and never reach into another owner's private state; per-device context slices stay owned by `SessionSectionCache` and the other owners read or write them only through its context accessors.
- `DeviceConversationStore` owns canonical timeline state; `ProcessingStore` and attention/execution registries own their respective authoritative projections. It owns independent older/newer history cursors for an anchored slice and may retain at most two recently visited timelines exhausted in both directions so same-runtime navigation does not discard pages the user explicitly loaded; this retention is not persisted cache authority.
- `PendingSteerProjection` owns the pending-steer lifecycle map, the request ids a stop already recovered, and the pending/delivered/cancelled/recovered projection of those rows onto the canonical timeline. It receives the store's timeline state, its selected session id, and its message-emit callback, so a lifecycle row can only project into, re-anchor in, or disappear from the owning conversation timeline.
- Cubits and widgets must not create parallel cache maps, cursors, drafts, processing sets, or recovery stores.
- `SessionCubit.agentSessions` is a compatibility projection from the cache store, not a second owner.

## Device Context and Destinations
- Keep cache contexts and last destinations isolated per device.
- A selected session from another device cannot remain selected after the active cache device changes.
- Persist typed session and New Conversation destinations; conversation-list routes are not restart destinations.
- While New Conversation is active, retain `lastSelectedSessionId` only as context reference and do not reselect it.

## Draft Invariants
- Key existing-session drafts by device plus session and New Conversation drafts by device.
- Preserve drafts after dispatch failure, cancellation, unrelated acceptance, or recovered steer outcomes.
- Clear a draft only when its persisted pending request id matches canonical normal-message acceptance or accepted non-terminal steer lifecycle.
- A newer edit clears the previous pending marker so an older acceptance cannot discard new text.
- Session deletion removes that session's draft; transfer the first New Conversation draft atomically when the runtime session is created.

## Local Send Bubble and Composer Outbox
- `OptimisticUserRow` (`domain/models/optimistic_user_row.dart`) owns the projected row: only `optimistic`, raw `request_id`, `local_send_state`, and the stable slot key `local_send_slot`. It is built only for idle+connected ordinary text `auto` sends in the active session; no message/turn id is ever fabricated and edit/retry/replay/fork stay unavailable.
- `ComposerOutbox` (`domain/stores/composer_outbox.dart`) owns entries (`sending`, `sent`, `failed`), a synchronous in-memory journal, an ordered durable write queue (`flush`), tolerant startup `hydrate`, global cap (`globalCap`) and per-session bound, draft-marker callback (`onDraftPendingMarker`), and a change stream. No TTL and no auto-resend. `pending_composer_visibility.dart` owns the single visible surface rule.
- Exact identity only: a projected row matches solely by raw `request_id` (and session when both name one). `CanonicalTimelineReconciler.matches`, generic state matching, and the legacy optimistic fallback never resolve a projected row. An ordinary-root echo for the same request upgrades the row in place and keeps the slot key; a same-request non-root user event (steer/queued) withdraws it and leaves the daemon-owned surface.
- Pre-fold exclusion: local projected rows never enter durable folds, `setHistory`, retained histories, snapshots, or persisted history. `ConversationState.durableEvents` feeds folds; `restoreLocalRows` carries still-pending rows across history loads unless the page carries the durable row for the same request id.
- Settlement is fail-closed and scoped by device plus session: a proven pre-dispatch refusal (the real `final_answer` carrying an `error_code`, or a terminal `error`, without `failure_answer: true`/`origin_message_id`), an attributed `blocked` notice, a same-request queued row, a pending-steer record naming the request, or Stop recovery `inputs[].requestId` withdraws the row. An unattributed refusal settles only when exactly one `sending` entry exists for that device and session. A post-accept failure answer, ambiguous error, unattributed notice with several entries, disconnect, partial/failed history read, or session switch keeps the entry `sending`.
- History pages settle the outbox: an authoritative page naming the request retires the entry (ordinary root upgrades in place; non-root withdraws), and only an exhausted page (`hasMore == false && hasNewer == false`) whose oldest durable row predates `shownAt - ComposerOutbox.completenessSkewMargin` proves absence (entry fails, row withdraws, draft restores through `releaseRefusedDraft`). Partial, newer-only, failed, superseded, or non-predating reads fail closed. Refusal/draft policy stays in `SessionCubit`/`AcceptanceWaitRelease`.
- Hydrated `sending` entries restore their projected rows through `LocalSendRowRestore` when a session becomes active and after each history page, skipping any request id already represented by a durable or projected row.
- Startup: `AppBootstrap` hydrates the outbox beside the cache persistor before widget consumers decide pending-draft visibility; lifecycle flushes sit beside the cache flush. Authoritative `applySessionDeleted` retires only that session's entries; partial session lists never evict.
- Mapper copies `failure_answer` and `origin_message_id` for both live and history rows.

## Queue, Steer, and Recovery
- Project queue and pending-steer state only from daemon lifecycle/mutation outcomes.
- Scope pending steers by session, raw request id, and monotonic revision, in the dedicated `PendingSteerProjection` owner.
- Pending renders one projection at the live activity tail with its daemon-provided ordered public attachment descriptors in the ordinary user attachment grid; equal-revision hydration refreshes the record, delivered reuses and deduplicates it at the daemon-provided causal anchor, and cancelled or recovered removes it.
- Reconcile `session.pending_steer_send_now_result` only in `PendingSteerProjection`: promotion settles pending metadata (removing only a transient row not already replaced by its durable root row) while preserving durable root-row metadata (including a root row sharing the live `user_<requestId>` id), no-op outcomes settle their target, and `error`/malformed events mutate nothing so the row stays retryable.
- `delivery_mode: user_row` delivered lifecycle rows keep an existing transient projection's row and attachment descriptors, updating delivered metadata, until the canonical user-row event replaces it by request identity; they never synthesize a row without an existing transient projection and never overwrite a durable root row. Every promoted or normal-steer delivery is followed by its canonical user-row event (preserving `request_id`, `message_id`, `turn_id`, `root_turn`, `replay_eligible`, and `history_revision`), which renders as a normal replayable tile without a history reload.
- Background-session outcomes must not mutate the active timeline.
- Stop-draft recovery removes matching pending-steer projections before offering recovered text to the draft owner, and the recovered request ids are retained by `PendingSteerProjection` so a late lifecycle replay cannot resurrect them. Recovery restores text only to the target persisted draft; pending or recovery attachment descriptors never enter an editable draft, and restoring recovered files to the composer is unsupported and remains a separate tracked follow-up.
- Stop-draft recovery clears the session queued-messages projection atomically for user Stop (mirroring the daemon's queue cleanup), except `pending_delete` recovery, which preserves queued messages.
- User-stop and pending-delete recovery require the separately persisted owner token and acknowledgment only after draft persistence succeeds; the pending-delete marker is flushed before sending cancel and cleared on rejection/disconnect. An owned already-applied outcome flushes the persisted draft successfully before acknowledgement (no second prepend), and a failed flush never acknowledges; the owner token remains persisted until a fresh authoritative history snapshot reports no outstanding outcome (history exposes only the newest unacknowledged outcome, so a non-empty snapshot never clears other retained tokens), every redelivery while retained re-sends the idempotent ack, and local dispatch never clears the token.
- Pending-delete recovery applies its deleted text once to the target session's persisted draft (request-id dedupe across restart), even while another conversation or no conversation is selected, without mutating the current composer; non-owning clients ignore it.
- Restart recovery requires an atomic claim; apply text only when `claimed_by` matches this client's claim id.
- A generic stopped event must not discard recoverable text.

## Canonical Identity
- Use `model_step_id` for thinking/final segments and `tool_call_id` for tool pairs; use `run_id` only for execution correlation.
- Never infer tool-call identity from the tool name. Merge a tool terminal only through its canonical call identity, preserve terminal generation/revision metadata, and reject stale or conflicting terminal observations.
- `tool_use` closes only its matching model-step thought.
- `final_answer` and `stopped` remove only the matching running model-step projection and preserve completed prior thoughts.
- A stop without active model-step identity clears runtime controls only.
- Unresolved pending steers follow the latest live activity and remain visible across session navigation. Once delivered, preserve steer ordering after its daemon-provided tool/message anchor and before the post-steer final answer; multiple delivered steers sharing one anchor retain daemon receive order, canonical reconciliation folds lifecycle and durable copies by domain identity even when event ids differ, and later tool-result merges must not move them.
- A live row whose `turn_id` already has a visible root user row stays in that root's turn block ahead of any later root, so a pre-published promoted or steered root never leaves an earlier turn's answer after a later root and live order matches hydrated history order. Rows without an identified visible root keep arrival order.
- Accepted replay removes only the superseded tail from the matched exact root row identity (`request_id`/`message_id`; null session id allowed) and never widens by shared batch `turn_id`; earlier retained rows sharing that turn remain visible and exempt from turn/run tombstones while message tombstones block late events against removed rows. Matching considers only root user rows and prefers the supplied `message_id` over `request_id`; an absent or ambiguous boundary adds only a message tombstone and requests authoritative hydration based solely on the exact boundary application result, and identity-incomplete legacy events remain blocked until authoritative reconciliation.
- Fold compaction transitions by logical `compaction_id`; terminal status is immutable, so hydration or retry may enrich the same terminal status but cannot switch `completed` and `failed`.

## Stream Ordering

- `DeviceConversationStore` owns the single `StreamDeltaOrderGate` of its device. Every live assistant delta passes the gate before it can touch the timeline; no cubit, widget, or transport owner may order, hold, or drop a delta itself.
- The gate keys ordering by `(stream kind, model_step_id ?? run_id)` inside one session, applies a contiguous ordinal immediately, drops a duplicate or stale ordinal, and holds a delta that is ahead of its predecessor in one bounded window.
- Bounded means bounded: a stream key holds at most 32 deltas and 64 KiB for at most 500 ms, one session tracks at most 8 streams, and tracked sessions are capped too. Exceeding any bound drops the buffered text rather than growing.
- A gap that the window cannot close asks the Agent for `session.stream_state` once, never more than once per 2 s per session and never while a request is in flight. An `absent` answer keeps the last good text and waits for the terminal event; the Client never invents text and never reloads history to repair one stream.
- A repair answer belongs to the stream that asked for it. A session switch or reset, a turn terminal, or disposal retires it completely: it is neither applied nor allowed to mutate the current ordering state, so it can never inject text into another conversation or reopen a closed step.
- A snapshot replaces the visible running text exactly and adopts its watermark; every later delta at or below that watermark is stale.
- A terminal event seals its step's keys, so a late delta can never reopen a closed stream or append after the final answer. Session switch, reset, and disposal release every buffer, timer, and request entry.
- A delta without an ordinal keeps plain arrival order for the whole life of that stream; ordering never assumes a version.

## Streamed Text Accumulation

- Running `thinking`, `reasoning`, and `finalAnswer` rows keep an immutable `StreamTextView` (`domain/models/stream_text_accumulator.dart`) with a fixed end offset inside a shared append-only `StreamTextBuffer`. Appending at the newest view's end adds one segment in O(delta) without rebuilding the accumulated string; appending from an older view, a snapshot, or a cumulative `auto` replacement starts a fresh buffer. `CanonicalEvent.text` materializes lazily, folds the latest view's segments into one flat segment on read, and caches the result; a published event, including a metadata-only `copyWith`, always returns exactly its own fixed text.
- `ConversationState` merges never read or materialize the accumulated text while appending: the `auto` equality and cumulative-prefix checks compare stored segments against the incoming delta directly, and plain string concatenation of running stream text is forbidden. A changed frame's first read after a new delta is still O(L) join work; removing per-frame render/materialization cost belongs to the incremental/block-cached renderer, not this accumulator.
- The `delta`, `snapshot`, and `auto` merge rules, explicit `isSnapshot` adoption (including an empty snapshot clearing the row at the reducer), and terminal finalize replacement/retention stay byte-identical to the historical string behavior.

## Snapshot and Attention Safety
- Apply execution, attention, suspension, route, queue, and runtime-notice updates only to their matching session.
- Equal revisions are idempotent only when authoritative payloads agree; a newer elapsed-time observation may refresh the same execution revision without becoming competing execution state. Reject stale or otherwise conflicting snapshots.
- Runtime notices carry the authoritative execution revision. Reject a notice older than the accepted execution snapshot, remove an older notice when a newer snapshot arrives, and reject a stale clear that targets a newer notice.
- Provider/model route confirmation changes only from the daemon-rebroadcast authoritative session preference.
- Context usage is a latest typed snapshot, not an accumulated total; preserve cached-input reporting and never synthesize cache-write usage.

## Latency Diagnostics
- `ConversationLatencyTrace` owns bounded perceived-latency markers and execution-apply disposition logging for the conversations feature. It is opt-in and off by default (`--dart-define=SANAD_LATENCY_TRACE=true`, cached in one flag); disabled calls return before any clock read, map work, or logging. Streamed chunks only update bounded per-session tracking attached to the accepted active execution/run and retired on idle or run ownership change; they never log per event. The submit stamp is captured at the accepted send gesture and passed as optional diagnostic context through the invocation's async path to its `think` dispatch; no text-length matching or global pending slot exists. Completion attribution uses the completing execution snapshot's own request/turn identity (`unattributed` when unknown), never the latest dispatch, and the idle arrival timestamp is captured before apply/publication work. Completion paint is recorded only from a post-frame scheduled when the matching idle revision is applied to the view and is consumed only for the matching session, composer owner, idle revision, and absent activity bar. Execution apply dispositions are observed centrally with source metadata (`live` vs `reconciliation`); hydration/seed/restore stay quiet while seeding the accepted running baseline, and reconciliation outcomes use the prior accepted execution for attribution.
- Diagnostic lines carry bounded correlation tokens (raw ids are hashed, never emitted or retained unbounded), revisions, states, counts, and monotonic durations only, sanitized to a single printable ASCII line capped at 240 characters. Message content, attachment payloads, user file paths, and credentials never enter this owner, and its tracked maps stay capped.
