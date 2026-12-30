---
title: "Client Conversation Cache Schema"
description: "Ownership, persistence schema, pagination rules, draft correlation, and stable consumer APIs for the Flutter conversation cache."
---

# Client Conversation Cache Schema

> **Parent contract:** `sanad-agent/client/lib/features/AGENTS.md`
> **Owning task:** `docs/plans/tasks/32b-client-conversation-cache-and-drafts.md`
> **Scope:** Flutter client conversation cache, drafts, and per-device state ownership.

## 1. Ownership Model

`ConversationCacheStore` (`lib/features/conversations/domain/stores/conversation_cache_store.dart`) is the single in-memory owner of:

- Active device context.
- Cached workspace list per device. Ready, refreshing, or stale-error workspace snapshots project immediately into both the sidebar and composer selector; a create/update mutation must not wait for the selector popup to open.
- Unscoped conversation page per device.
- Per-workspace conversation pages per `deviceId + workspaceId`.
- Cursors, `hasMore`, loading/error state, and last-refresh time per resource.
- Last typed `ConversationDestination` per device for restart routing.
- Last selected session per device as context inheritance only; it is not a restart-routing source.
- Workspace expansion preference per `deviceId + workspaceId`.
- Draft per session (`deviceId + sessionId`) and New Conversation draft per device.
- Last manually viewed event per `deviceId + sessionId` for conversation viewport restoration.

The daemon remains authoritative. This cache is a display/recovery layer, not a competing source of truth. Widgets and cubits never touch persistence, serialization, or cursor merging directly.

## 2. Snapshot Hierarchy

```
DeviceConversationCacheSnapshot
├── activeDeviceId
├── contexts: Map<deviceId, DeviceConversationContext>
│   ├── lastDestination: ConversationDestination?
│   ├── lastSelectedSessionId (context inheritance only)
│   ├── workspaces: CachedWorkspaceSection
│   ├── unscopedConversations: ConversationSectionPage
│   ├── workspaceConversationPages: Map<workspaceId, ConversationSectionPage>
│   ├── workspaceExpansion: Map<workspaceId, bool>
│   └── newConversationDraft* fields
├── sessionDrafts: Map<"deviceId|sessionId", ConversationDraft>
└── sessionViewportAnchors: Map<"deviceId|sessionId", eventId>
```

## 2.1 Device Selection & Cold-Start Restore Invariants

These two invariants keep the restored device/session coherent across a cold
start and across device switches:

- **Persisted-device-first cold start.** `DeviceCubit` distinguishes "no
  device id persisted" from "a device id is persisted but its config has not
  loaded yet" via `IDeviceRepository.getActiveAgentId()`. When an id IS
  persisted but absent from the still-empty inventory (before the cloud
  device list arrives), the cubit waits with `DeviceNoActive` instead of
  falling back to a default (e.g. the local device). Falling back would
  switch `activeDeviceId` to the wrong device and make the client fetch the
  previously open conversation's history from the local device. Only when no
  id is persisted at all does it fall back to a default device. A successful
  cloud inventory response is authoritative for cloud membership: if the
  persisted cloud id is absent, `DeviceManager` clears it before publishing
  the merged inventory so the cubit can select a valid fallback. This
  reconciliation excludes the local-device id because temporary local-daemon
  unreachability is not authoritative deletion. Waiting applies only while a
  cloud inventory can still arrive (`IDeviceRepository.isCloudInventoryPending`:
  cloud gateway enabled, access token present, cloud socket connecting,
  authenticating, reconnecting, or ready before its first authoritative
  response). When none can arrive (cloud disabled, signed out, `error` or
  `authFailed`), the cubit selects the default device as a fallback but keeps
  the persisted id. While that fallback is active, the remembered device is
  restored as soon as it reappears in inventory; an explicit selection
  (`switchAgent`, or `setActiveAgent` from a device-scoped route) ends the
  fallback and the route applies its own device. A route Home navigates to on
  its own (for example the cold-start restore of the fallback device's last
  conversation) does not call `setActiveAgent`, so it cannot overwrite the
  remembered id. With no available device the
  cubit stays `DeviceNoActive` and invents no selection.
- **Cross-device selection invalidation.** `SessionCubit` treats a
  `selectedSession` whose `deviceId` differs from the snapshot's
  `activeDeviceId` as no selection for the new device. It then restores the
  new device's own `lastDestination` session so the sidebar highlights the
  conversation that is actually open. A foreign-device selection must never
  survive a device switch. Sidebar rows compare both device and session
  identity.
- **Disconnect continuity.** A temporary state with known inventory but no
  resolved active device does not replace the cache's active device with null
  or clear the presented timeline. Same-hardware cloud and local inventory
  entries recognize the Cloud id represented by the canonical hardware-keyed
  local row before deciding that a persisted device was deleted. The local
  conversation cache refreshes only while the local transport is reachable; a
  stale Cloud-online flag during daemon restart must not replace its cached
  sections with empty Cloud responses.

## 3. Resource Lifecycle States

Each resource (workspace section, conversation page) carries a `ConversationResourceState`:

| State | Meaning |
|---|---|
| `notLoaded` | No data ever loaded. |
| `loading` | First load in flight; no snapshot yet. |
| `refreshing` | Snapshot exists; background refresh running. |
| `ready` | Snapshot available; no refresh running. |
| `staleError` | Last refresh failed; a stale snapshot remains. |

A `staleError` resource recovers without a user tap. `ConversationCacheRepository.refreshStaleResources` refreshes, once each, only the resources still in `staleError` (workspace list first, then sections) when the device is known to answer again: after any successful sidebar fetch for that device (workspace list, section first page, or next page), after a default session-list publication (for example the reconnect re-sync), and when `SessionCubit` sees the active device come back Online. A proven-ready resynchronization also recovers stale workspace resources independently of the default publication. A resource that is not stale or is already refreshing issues no request, and only successes trigger recovery, so a failing device never loops. This publication/recovery path is error-only; a `ready` section is never refreshed by it.

The unscoped section additionally has its own resume/reconnect revalidation, independent of the corpus-wide publication. `ConversationResynchronizationSource.resynchronizations` (implemented by `ConversationClientRegistryImpl` and exposed through `SocketConversationRepository`) emits for every proven-ready device resynchronization trigger: the transport becoming ready for that device, and the device re-announcing Online while transport is ready. List success never suppresses a later Online re-announce; cross-trigger coalescing within one connection episode is deferred. After a device has been admitted to the unscoped section (the cold-start fan-out or any earlier unscoped first-page request), each event revalidates that section only with one bounded, scoped first-page query (`unscoped_only: true`, limit 6, no cursor). A pre-admission event is ignored so cold start still issues exactly one unscoped request. The mobile/web resume path after 30 seconds targets only the shown device's session list and open tail and does not emit this sidebar resynchronization event, so an admitted unscoped section adds no request on resume. An in-flight unscoped request coalesces a second resynchronization into zero extra requests. A failed revalidation keeps its cached rows, ends in `staleError` with the existing retry surface, and the next resynchronization retries and recovers. Workspace sections keep their existing admission, expand, and error-only stale recovery. This cache revalidation is independent of the conversation client's concurrent open-conversation tail refresh; both are triggered by the same resynchronization, and the default session-list request remains for legacy/no-cache hydration and client store side effects. A scoped section refresh invalidates only its own query identity, so it never discards the default session-list snapshot or another in-flight query; reconnect and local mutations keep full snapshot invalidation and supersession.

This implements stale-while-revalidate: the UI renders the memory/persistent snapshot immediately, then the store refreshes in the background. A resource containing cached rows is always treated as `refreshing`, even if an older lifecycle marker says `notLoaded`; loading indicators must never replace non-empty cached rows.

## 4. Pagination Merge Rules

- Item identity is `deviceId + sessionId`.
- The stale first-page snapshot remains visible while refresh is running, then the first authoritative response replaces it. Rows absent from that response are removed.
- Appended pages deduplicate by session id.
- Server ordering is preserved; the store re-sorts by `lastMessageAt` desc → `updatedAt` desc → `id` asc.
- A response carrying a stale `RequestGeneration` is rejected and does not clobber a newer snapshot.
- Canonical create/update/delete/user-message mutations received while the current section request is in flight are replayed over that response before it becomes visible. This prevents an older first-page or load-more payload from undoing a newer live event.
- Workspace-list and conversation-section generations are independent, and duplicate load-more requests for one section are coalesced by the in-flight guard.
- A successful workspace creation advances the workspace-list generation before inserting the returned workspace, so a list request started earlier cannot remove the created row when it completes.
- The unscoped section always queries with `unscoped_only`; a null workspace id alone is not treated as an unscoped filter.
- A device sidebar refresh always refreshes the unscoped section, but it skips the first conversation-page request for collapsed workspaces. Previously loaded collapsed pages may still revalidate while keeping their cached rows.

### 4.1. Transport Correlation

Sidebar refreshes intentionally request the unscoped section and eligible workspace sections concurrently. Every client-originated conversation command therefore carries a UUID-backed `request_id` that is independent of wall-clock precision. `ConversationCommandGateway` correlates each response to exactly one pending request and rejects a duplicate pending identifier rather than replacing an earlier waiter. Responses may arrive in any order without changing section ownership.

## 5. Drafts

- Existing session draft key: `deviceId + sessionId`.
- New Conversation draft: standalone per-device fields on `DeviceConversationContext`.
- Draft text is preserved through a failed send and cleared only after the daemon emits authoritative acceptance whose `request_id` matches the draft's persisted pending request id. A normal turn is accepted by canonical `user_message`; an auto-delivered steer is accepted by `session.pending_steer_changed` in `pending`, `delivering`, or `delivered` state. Cancelled/recovered steer lifecycles and unrelated request ids never clear the draft.
- A send whose turn is refused before it starts never reaches that acceptance: the daemon answers with a typed `final_answer.error_code` (`turn_failed`, a thinking-selection rejection) or holds the session with a `blocked` runtime notice. Both release the pending request marker of the matching draft and keep its text, workspace and route, so the composer stays editable for an immediate retry instead of waiting for an acceptance that will never arrive. A refusal that names a different request never releases the wait; an unidentified refusal is accepted only in session scope (the composer admits one acceptance wait per session) and never touches the per-device New Conversation draft, while an unidentified `blocked` notice releases nothing because an already accepted turn can block while a newer send waits.
- A Stop draft-recovery outcome is applied only to the matching
  `deviceId + sessionId` draft and only once for its `stop_request_id`. Recovered inputs are
  prepended in daemon order before any text already present, joined by one
  newline only when both sides are non-empty.
- The cache write completes before the client acknowledges the Stop recovery
  outcome. A transport replay before acknowledgement must produce the same
  draft, not duplicate the recovered prefix.
- Creating a session transfers the New Conversation draft binding to the new session id, then clears the new draft. Session creation is always eager and client-initiated: the first send calls `createSession` (with or without a Workspace) before dispatching the message, so the draft binding moves to the new session immediately rather than waiting for a daemon-side `session_created` correlation.
- Deleting a session clears its draft.
- Composer edits flush before dispatch and before changing device/session ownership. A device switch saves against the previously bound device rather than reading the already-selected replacement device.
- Workspace, provider, model, and thinking mode are persisted with the per-device New Conversation draft and restored with its text. Permission mode is not draft-owned; restoration reloads the selected Workspace policy and never writes a permission mutation.
- Provider, model, and thinking mode form one draft route (`ConversationDraft.isCompleteRoute`): they are written, inherited, and restored only when both provider and model are present. Restore ignores a partial or empty draft route so the device route or readiness default stays in effect, and decoding heals an already-persisted half route (for example a model without a provider) by dropping all three route fields while keeping the draft text and workspace.
- Route source for `startNewChat` (Task 122):
  - **Leaving an open conversation on the same device** (a user-initiated New chat): the draft takes that conversation's full route — provider, model and its own stored thinking (null when the conversation stores none) — replacing any earlier draft route.
  - **Nothing open** (Client startup restore, a New Conversation route entry, a device switch): a persisted draft with a complete route is the user's own and is kept with its thinking; only the workspace follows the resolved destination. The last-selected session seeds the route only when the draft has no complete route, and a half session route still clears all three.
  - "Copied and never changed" and "changed by the user" are not distinguished: without a separate marker the persisted complete draft always wins, which yields the same route when it was copied unchanged.
- The draft's thinking mode is only ever an explicit value: a user pick, a value carried with the user's pick from another model, or the source conversation's own stored selection. A route default the thinking control admits for display and the next send (`ConversationInputCubit.explicitNextMessageThinkingMode` excludes it) is never written to the draft or to the device thinking preference; a draft holding null shows the same route default again.
- Editing after dispatch clears the pending request marker before writing newer text, so acceptance of the older request cannot clear a newer draft.
- Snapshot consumers detect canonical cleanup from the immutable snapshot event itself; an unrelated cache emission while a debounce is pending never clears the editor.

## 6. Timeline History Pagination

Sidebar pagination remains owned by `ConversationCacheStore`; transcript pages
are a separate transient resource owned by the per-device
`DeviceConversationStore` behind `ConversationClient`. An anchored slice owns
independent opaque older/newer cursors and exhaustion state. Widgets receive
only typed load intents and booleans; they never read or construct cursors.

The initial tail replaces the returned range atomically while retaining live
rows that are provably outside that range. Older and newer pages use the same
kind-aware canonical reducer rather than a separate event-id deduplicator. User
and steer rows prefer `message_id`, then `request_id`, then `turn_id`; assistant
rows prefer `message_id`, then `run_id`, then `turn_id`; tools prefer
`tool_call_id` with compatible phase folding; lifecycle rows use their request,
turn, and run identity. `event_id` is only a same-kind fallback. Hydration folds
repeated history identities first, then merges complementary persisted and live
fields so one logical row survives without losing richer streaming content.
Newer pages apply in chronological order so a terminal tool row can enrich its
matching running tool even when the pair crosses a page boundary. The same rule
preserves a tool-use input when its terminal result arrived first. Presentation
reprojects the complete loaded slice after every reconcile; hidden reasoning
rows do not split a visible tool run, while visible events and `system_ask_user`
remain grouping boundaries. Each direction coalesces its matching in-flight
cursor and advances only when the returned cursor differs from the requested
one. Session/device switches and newer hydration generations reject late
results. Failure leaves the visible timeline and runtime projections unchanged.

The one timeline row that no history swap can own is a typed refusal: a turn
that fails before it starts persists neither the user root nor an answer, so the
authoritative history of the session cannot contain it. The live
`final_answer.error_code` is therefore retained per session and re-appended to
every replacement of the current session's tail until the conversation moves on
with an accepted `user_message` for that session. Without that retention the
refusal disappeared on the next hydration, leaving the user with an empty
conversation and no record that the send was refused.

At most two recently visited timelines that are exhausted in both directions
may remain in memory. Reopening one reconciles the authoritative tail by event
identity instead of discarding pages the user explicitly loaded. Partial slices
remain replaceable and do not become cache authority. Cursor and loaded
transcript pages are never persisted; only an Agent-issued
`history:<session>:...` event id may survive restart and trigger an anchored
request. Live, steer-lifecycle, model-step, and tool-group display identities are
not queryable history anchors and are never persisted; legacy values migrate to
the nearest loaded history event. Flutter page-storage offsets are not
authoritative, so conversation scrolling disables the framework offset cache and
restores through the saved event id.

Presentation renders no pagination/retry controls. Short slices alternate older
and newer auto-fill with a three-page budget per direction; longer slices
prefetch before a physical scroll reaches either loaded edge. Errors stop
automatic fill. Fresh edge intent or overscroll can retry at most three
consecutive failures per direction; successful or authoritative recovery resets
that direction, and session activation resets both.

## 7. Persistence

- Backend: `SharedPreferencesConversationCachePersistence` (cross-platform, no secrets).
- Codec: `ConversationCacheCodec` — single namespaced JSON blob under the stable key `sanad_conversation_cache`. Schema compatibility and safe invalidation are owned by the payload codec.
- Schema version: `4`. `lastDestination` is encoded as a typed object containing `kind` plus the valid identity field (`sessionId` or nullable `workspaceId`). Unknown or malformed destination objects decode as absent and therefore default to New Conversation at routing time; `lastSelectedSessionId` is never promoted into a destination.
- `sessionViewportAnchors` stores only Agent-issued `history:<session>:...` event ids rather than display ids or pixel offsets. It is written only after manual scrolling settles, ignored while a session has authoritative active work, migrated away from legacy transient ids on read, cleared by a newly accepted user message, and removed with session/device cleanup.
- Unknown future versions and corrupt payloads invalidate safely.
- Debounced writes via `ConversationCachePersistor` (default 500ms); `flush()` on lifecycle pause/close.
- Bootstrap awaits hydration before `runApp`, and serialized persistence writes prevent an older delayed save from overwriting a newer snapshot.
- At most 50 session summaries per section are persisted. If an in-memory section exceeds that limit, its cursor is discarded so restart cannot skip omitted rows; the next refresh restores authoritative pagination.
- Persisted session summaries include the confirmed provider (under the canonical wire key
  `provider_instance_id`, decoded by `Session.fromJson`), exact model id, thinking mode, and
  `route_revision`. Caches written before Task 122 stored the provider as `model_provider`; the
  codec migrates that legacy key on decode so already-persisted rows keep their provider. `thinking_mode` is the only persisted key and no alternate-key fallback is
  supported. A cached route is only a reconnect projection: live/list/history confirmations still
  pass through the session route reducer before replacing it.
- Execution snapshots, runtime notices, pending permission requests, and
  pending-steer timeline projections are not
  persisted in this cache. They remain per-session state in the active device
  conversation store and are rehydrated from daemon list/history snapshots.
- The durable draft may record applied Stop request ids needed for idempotent
  recovery acknowledgement. It does not persist pending-steer text as draft
  content before an authoritative Stop recovery outcome.
- Session drafts persist `stopRecoveryClaimIds`, keyed by Stop request id, so a
  client that claimed daemon-restart recovery can recognize its own
  `claimed_by` response after a client restart. Claim ids are metadata, not
  recovered user text, and are removed after successful apply/acknowledgement.
- No tokens, credentials, or raw transport payloads are stored.

## 8. Logout / Cleanup Boundary

- `clearCloudUserScope(Set<String> cloudDeviceIds)` removes cloud-device cache and drafts while preserving local desktop inventory.
- `clearDevice(deviceId)` removes all keys for one device.

## 9. Consumer API

`ConversationCacheRepository` (`lib/features/conversations/data/repositories/conversation_cache_repository.dart`) is the intent-based facade. Widgets/cubits call:

- `selectDevice`, `snapshotStream`, `sidebarSnapshotFor`
- `refreshWorkspaces`, `refreshUnscopedConversations`, `refreshWorkspaceConversations`, `refreshDeviceSidebar`
- `loadMore`
- `createWorkspace`
- `setWorkspaceExpansion`
- `recordLastDestination(ConversationDestination)`, `lastDestination(deviceId)`, and `restartDestination(deviceId)`; the restart resolver defaults missing destinations to New Conversation and drops only workspaces authoritatively known to be removed
- `lastSelectedSession(deviceId)` only for inheriting New Conversation context
- `sessionDraft`, `setSessionDraft`, `clearSessionDraft`
- `sessionViewportAnchor`, `recordSessionViewportAnchor`
- `newConversationDraft`, `setNewConversationDraft`, `clearNewConversationDraft`
- `transferNewConversationDraftToSession`
- `applySessionCreated`, `applySessionUpdated`, `applySessionDeleted`, `applyUserMessageAccepted`
- `markSessionDraftAwaitingAcceptance`, `markNewConversationDraftAwaitingAcceptance`
- `prependRecoveredSessionDraft` and Stop-recovery acknowledgement correlation
  keyed by `deviceId + sessionId + stopRequestId`

## 10. Pending input projection boundary (Task 36)

`DeviceConversationStore` owns the live per-session projections for queued
messages and pending steers. Pending steers are keyed by the daemon's raw
`request_id` and accept only increasing lifecycle revisions. The timeline
renders `pending` as one temporary user bubble and keeps it after the latest
live activity while delivery is unresolved. A delivered lifecycle replaces the
same projection by raw request id, applies its durable message/turn identity and
history revision, and moves it immediately after the daemon-provided message or
tool-call anchor. Multiple delivered steers sharing one anchor remain ordered by
the daemon-owned receive time, so processing their lifecycle events cannot
reverse them. Missing legacy anchors preserve the current order until history
hydration. When history contains the durable steer, the temporary
display id is removed and lifecycle metadata enriches that one durable event.
This reconciliation runs after initial history replacement, cache restoration,
older/newer page merges, navigation, and live delivery without duplicates or
cross-session movement.

Pending-steer records preserve the daemon's additive ordered public
`attachments` descriptors. The pending bubble renders them with the ordinary
user attachment grid before acceptance, equal-revision hydration refreshes and
reconciles that projection, and delivery deduplicates into the durable root
row's own attachment grid. Lifecycle-first `delivery_mode: user_row` delivery
keeps the existing transient row, delivered metadata, and attachment grid visible
until the canonical root row replaces it by raw request identity, with no
blank frame and no duplicate after canonical arrival. Those pending-steer
descriptors never enter an editable draft. Delete/Stop/claimed-restart recovery
restores the recovered text to the persisted draft and returns its staged files
to the composer draft scope from the Agent's existing attachment media route as
transient bytes (not cached in the draft snapshot, like any other draft
attachment): they append after attached files, content-deduplicate, and a file
whose bytes can no longer be read stays named in the rail as unavailable.

History hydration is authoritative for the session's pending set: every
hydration replaces the session's local pending-steer records, dropping any
record absent from the daemon's `pending_steers` payload from both the map and
the timeline in whatever lifecycle state it was last seen, so a later reconcile
cannot resurrect a stale row after a conversation switch or missed delivery. A
local transient row exists only between pressing send and the daemon's first
pending-steer event; records still listed by the snapshot keep increasing
lifecycle-revision ordering, and an equal revision adopts the latest payload.

This projection is deliberately separate from `ConversationCacheStore` draft
ownership. A pending steer is not editable draft text and cannot be copied into
a draft because of navigation, reconnect, or queue clearance. Only a Stop or
pending-delete recovery outcome transfers still-unexecuted text into the draft;
recovery attachment metadata is never re-admitted into a draft or composer.

## 10. Stop recovery ownership (Task 36)

The client that initiated Stop applies the outcome correlated to its Stop
request id. It updates the cache even when that session is not currently open;
the visible composer synchronizes only if it is bound to the same device and
session. Another session's composer is never overwritten. Local and cloud
delivery of the same outcome share one idempotency identity, and acknowledgement
is emitted only after the cache persistor has durably accepted the new draft.

For `recovery_reason = daemon_restart`, the first hydrated payload has
`claim_required = true` and no recovered text. The client generates and flushes
a draft-scoped claim id before sending `session.stop_recovery_claim`. It may
apply the returned items only when `claim_required = false` and `claimed_by`
matches either its live claim map or the draft's persisted
`stopRecoveryClaimIds` entry. A losing client never sees or applies the text.
The winning client clears its claim metadata only after draft persistence and
recovery acknowledgement succeed.

The same claim-required `daemon_restart` payload is produced by a stop
initiated outside the Client (CLI stop, Retry, Edit, runtime stop); an open
Client claims it immediately and a closed Client on its next history
hydration, through the same apply/acknowledge path.

## 11. Compaction lifecycle projection (Plan 53)

Compaction lifecycle is a typed per-session timeline projection rather than a
user or assistant message. Live and history transitions fold under the logical
`compaction_id`; started may advance once to completed or failed, but one
terminal status cannot replace the other. History ordering follows the
daemon-provided retained-tail causal position, so cache hydration must preserve
list order instead of sorting these events by timestamps.

## 12. DI Composition

Registered in `lib/core/di/injection.dart`:

- `ConversationCacheStore` — lazy singleton.
- `ConversationCachePersistence` — lazy singleton (SharedPreferences-backed).
- `ConversationCacheRepository` — lazy singleton used by production conversation consumers.
- `ConversationCachePersistor` — lazy singleton hydrated by `AppBootstrap` before the widget tree is created.

`SessionCubit` subscribes to cache snapshots and exposes its legacy flat `agentSessions` field only as a derived compatibility projection until the grouped sidebar migration lands in 32c. It no longer owns a competing session cache in production.
