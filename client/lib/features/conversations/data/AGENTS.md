# Conversations Data Contract

## Scope
This contract applies to `client/lib/features/conversations/data/`.

## Repository and Client Ownership
- `ConversationCacheRepository` is the intent-based cache facade for presentation consumers; do not expose store merge internals or generation tokens.
- `ManagedConversationClientRegistry` preserves one conversation client per device.
- Commands must use explicit device and session identities through the owning gateway.
- Duplicate request identity must never replace an existing pending gateway waiter.
- Reverse tool results and suspension responses use the conversation device-command transport with raw request identity.

## Persistence
- Delegate cache persistence to `ConversationCachePersistence`; persist no secrets.
- Keep the schema versioned. Unknown future versions or corrupt payloads must invalidate safely to an empty snapshot.
- Hydrate the persistor before `runApp` and serialize writes so an older delayed save cannot overwrite a newer flush.
- Lifecycle pause, hidden, and detached transitions must flush pending writes.
- Cached session rows round-trip through the canonical `Session.fromJson` wire keys (provider as `provider_instance_id`); decoding migrates the legacy `model_provider` key. Decoding drops a persisted half draft route (provider or model missing) as a whole so it can never be restored.

## Fetch, Pagination, and Generations
- Keep workspace and conversation request generations independent.
- Reject stale responses after a newer generation, navigation request, deletion, or cache invalidation supersedes them.
- Unscoped reads must send `unscoped_only`.
- An authoritative first page replaces stale first-page data; appended pages merge by session identity.
- Key session query caches by full query identity: workspace, unscoped flag, limit, and cursor.
- Request-scoped session-list responses must not overwrite the shared default snapshot unless they represent the default unfiltered query.
- Keep the legacy default page and explicit paginated queries as distinct cache identities. Identical concurrent query identities may share one transport request.
- A scoped `refreshSessions` invalidates only its own query identity: it supersedes that key's in-flight request and cached result by per-query generation without touching the default snapshot, its in-flight slot, hydration state, or other query identities. The section refresh start slot remains keyed by device and workspace and coalesces concurrent starts while in flight. Reconnect and local mutations keep full snapshot invalidation and supersession.
- New consumers must use explicit pagination rather than depend on compatibility get-all behavior.
- `ConversationCacheRepository.applyUserMessageAccepted` is the only resumed-session revalidation trigger. It applies the local bump/draft/anchor clear first and fires only for a missing session on a qualifying live `user_message`: local acceptance ownership captured before draft clearing, a live `background_result` (bump only, never a revalidation), accepted `session.pending_steer_changed`, known-session rows, execution-state-only events, and local create/delete/send/rename/preference changes stay zero-fetch. It is scoped to the originating device and its loaded, expanded, visible sections (`state.hasUsableSnapshot`, workspace visibility and expansion, active device, and device readiness re-checked at dispatch and drain through a read-only lookup of the existing registry client without creating it or mutating its config/socket). Per section it admits at most one in-flight first-page refresh plus one pending trailing bit cleared at admission; it bypasses the debounce only for this trigger, serializes behind an existing refresh or explicit Load more without introducing a cursor fetch, retains pending intent across disconnect for one proven-ready reconnect drain without arming new intent or duplicating an already-admitted read, and when a pending unscoped intent meets an in-flight unscoped Load more the reconnect defers its own unscoped first page until the cursor slot releases and admits one trailing first page (no-pending reconnect counts are unchanged), and it retires intent on collapse, hidden device, clear, or dispose. It reuses the existing section admission, generation guard, and `staleError` surface; its success must not call stale-resource recovery or otherwise fetch hidden/collapsed sections.

## Hydration and Event Parity
- History repositories return canonical events directly; never round-trip them through legacy integer-id chat models.
- Preserve opaque string event ids and log only redacted correlation when hydration fails.
- History `tool_use` rows carry the daemon's `running|done` status and the mapper must honor it; an absent status keeps the `running` fallback for older daemons. A terminal `tool_result` still enriches an already-terminal `tool_use` (status precedence stays monotonic, output merges), so a reopened conversation never loses a completed tool's output.
- Reconnect and re-announce invalidate the session snapshot first, then dispatch the session-list refresh and the open conversation's `reconcileTail` history refresh concurrently with independent error isolation and a per-re-sync generation token, so events emitted while disconnected become visible without waiting for any list reply. Every proven-ready trigger runs this recovery kernel; earlier list success never suppresses a later Online re-announce, and cross-trigger coalescing within one connection episode is deferred. A superseded default-list reply does not publish. A session resolved by a list/query/create response, a successful `loadSessionHistory` hydration, or explicit activation refreshes history concurrently; only an unresolved identity-placeholder stays list-first. An authoritative list reply marks its sessions resolved even when a concurrent snapshot invalidation moved the cache generation, and each resync emits one bounded content-free `conv_resync` decision line. A transport transition to `ready` is sufficient to trigger this reconciliation; never gate it on the stale `DeviceConfig.isOnline` value captured while the daemon was absent. Desktop reconnect and mobile resume share this one path; do not add a desktop resume hook.
- `ConversationOpenHistoryRefreshClient` / `ConversationOpenHistoryRefreshSource` are optional capabilities that let presentation await the open conversation's resume refresh outcome and retry its `reconcileTail` history only, without issuing a session-list request or replacing the loaded window.
- That reconciliation hydrates with `HistoryHydrationIntent.reconcileTail`; a real conversation switch, an anchored open, and replay hydration stay on `HistoryHydrationIntent.navigate` and keep replace semantics. Decide on the response, never on `activateSession`'s same-session return.
- A tail reconcile merges into the loaded window only with proof: a tail-anchored window, an ordered identity overlap with the returned page, live-only rows allowed behind the last proven durable row, and no compaction lifecycle row the window never saw. Every unproven case — a mid-slice window, a genuine gap, a newer compaction row, an empty window — adopts the authoritative page. Never splice retained rows into a gap and never keep a row that cannot be vouched for.
- A merged window takes its newer edge from the authoritative page and keeps the retained older cursor and `has_more` only while the retained oldest row is not covered by the page. Cursors stay opaque and boundary-validated; a rewritten boundary is still rejected rather than reused.
- The daemon's `displayed_history_generation` is the rewrite proof for that merge: merge only when both sides report the same generation. A different generation proves the retained rows stale and replaces the window. A missing generation is never upgraded by the ordered overlap alone: the window is proven only by a bounded authoritative range read from its oldest displayed row whose every page reports the page's generation and reaches the merge boundary, and that range's rows become the displayed prefix. Every unproven case — no provenance at all, no Agent-issued anchor, a refused or timed-out read, another generation, insufficient coverage, or a boundary row whose content changed — adopts the coherent authoritative page, and a range read still in flight leaves the previously displayed window untagged until it resolves. Repair an unproven gap with at most four consecutive page requests before adopting the page, and drop a response superseded by a newer hydrate, session switch, or reconnect before it reaches the store.
- Ignore a history response when navigation has moved to another requested session.
- Reconcile live and hydrated rows with one kind-aware canonical reducer that prefers durable message/request/turn, run/model-step, or tool-call identity as appropriate; use event id only as a same-kind fallback, while legacy user rows may use bounded same-session text/timestamp matching.
- A merged row follows one terminal rule shared by tool and compaction rows: a late `running` never revives a terminal, a running row accepts any terminal, and a terminal row accepts only an equal-or-higher terminal (same-terminal enrichment merges metadata in place, preserving position), never a regression. Compaction rows carry no lifecycle rank of their own; the shared `EventStatus` is their only status.
- When navigation restores a retained timeline, treat only the returned history range as authoritative: merge canonical matches, remove stale duplicates in that range, and preserve live rows provably outside it. Initial load, pagination, cache restore, and replay fallback must not implement separate deduplication policies.
- Anchored hydration owns independent older and newer opaque cursors. Coalesce each direction separately, prepend older pages, append newer pages, and reject stale generation/cursor results in either direction.
- Do not terminal-deduplicate running thinking events needed by later stream chunks.
- Hydrate runtime notice and queued messages together for the selected session, and retain lightweight recovery markers in session-list metadata.
- Preserve `execution_revision` on live notice and notice-clear events; hydration without an explicit notice revision binds the notice to the accepted execution snapshot in the same envelope.
- Merge compaction lifecycle rows at the durable retained-tail boundary, before the first later canonical message; never derive their history position by comparing real lifecycle time with synthetic message timestamps.
- Apply live compaction lifecycle rows only when their explicit `session_id` matches the active conversation; background-session compaction must never mutate the visible timeline.
- Treat a completed compaction as a context-usage checkpoint for the composer: replace input usage with confirmed-after or estimated-after, discard stale cached-input usage, and retain the latest same-model provider window/model identity when it is more authoritative than legacy compaction metadata.
- The mapper is the only owner that turns `stream_seq` and `snapshot` into the canonical ordering fields. A payload without them maps to "no ordinal, not a snapshot" and keeps arrival order.
- A live `session.stream_state_result` is the ordering owner's repair reply, not a timeline row; an in-flight history snapshot maps like a live snapshot and replaces the store's arrival-order watermark instead of extending it.
- `stream_sequence_v1` is advisory: it enables the repair query only. The ordinal on a delta decides ordering, so an undeclared peer never loses an event.
- The transport never reorders events itself and no second ordering layer may exist above the store's gate.

## Wire Instants
- Wire timestamps are absolute UTC ISO-8601 instants with a `Z` suffix. `UnifiedDeviceMapper` reads a zone-less legacy string as UTC through `WireInstant.tryParse` (appending `Z`), never as the Client's local time; explicit `Z` and numeric offsets preserve their instant, and epoch numbers remain UTC.
- The mapper parses canonical event timestamps and `started_at`/`terminal_at` through that parser and normalizes metadata copies (`received_at`, `started_at`, `terminal_at`) to UTC `Z` before presentation; display formatting still converts the parsed instant with `.toLocal()`.

## Thin-Client Dispatch
- Treat workspace UUID as identity; path, display name, and availability are authoritative mutable daemon projections.
- Send workspace identity and per-message preferences only; do not rebuild workspace bootstrap or system context in the client.
- Source slash commands, workspace trees, folder mutations, skills, web capabilities, and MCP catalogs from daemon query surfaces.
- Preserve the daemon's closed slash-entry type through the domain mapper. `runtime_action` and `skill` are behavioral identities, while `source` remains provenance and must not become the primary UI behavior switch.
- Folder-mutation requests accept only their exact operation-specific canonical acknowledgment; timeout, error, or unrelated events remain failures.
- Workspace removal accepts only `workspace.removed` for the requested stable
  workspace id, then removes the workspace projection without deleting cached
  or daemon-owned conversation records.
- Workspace metadata mutations preserve correlated daemon failure reasons through the cache facade so presentation can render actionable feedback; never collapse them to `null` or a generic error.
- Client tool registration may advertise platform-provided tools only; do not rebroadcast daemon-owned workspace, skill, web, or MCP catalogs.

## Authoritative Responses
- Draft acceptance, queue mutation, pending-steer lifecycle, deletion, replay, stop, retry, and provider-route changes apply only from their matching authoritative response/event.
- Queue lifecycle events consume their typed field: `state` belongs to `session.queued_message_changed`, while command acknowledgements such as `session.queued_message_delete_result` use `outcome`. A successful delete removes the matching raw request projection.
- Reply to suspension requests through `tool_permission_response` with explicit device/session ids, raw request id, optional denial comment, and text answer when required. A secret request reply carries `secret_values` exactly as typed (never trimmed, never as `answer`) and nothing else; the transport logs field counts only. An elicitation reply carries `elicitation_action` (`accept`, `decline`, or `cancel`) and, only for an explicit accept, `elicitation_content` (omitted for a zero-field confirmation); dismissed actions never include submitted values, and no answer value is logged or cached.
- Retain a pending suspension until authoritative resolution, complete `pending_permission_request_ids` reconciliation, or terminal lifecycle delivery clears it; a legacy singleton `pending_permission_request` is never exhaustive, and snapshot reconciliation (`PendingSuspendedRequestRegistry.reconcileSnapshot`) ignores older replies that would drop live arrivals or revive live clears (including terminal clears) newer than the read. Before any `tool_permission_resolved` arrives, a `tool_result` triggers one coalesced refresh without clearing cards itself, keeping at most one bounded retry when another `tool_result` arrives during an inconclusive refresh; reset the observed resolution support and pending retry intent on socket disconnect or Agent re-announcement.
- Latest-turn edit/retry transport uses daemon-authoritative replay intent keyed by the raw user request id. Failed-card Retry includes additive `require_latest_root: true` while ordinary earlier-message replay omits it.
