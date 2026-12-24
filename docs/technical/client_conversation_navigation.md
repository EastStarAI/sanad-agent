---
title: "Client Conversation Navigation Runtime"
description: "Technical design for device-scoped sidebar projection, atomic history swaps, deletion fallback, and route synchronization."
---

# Client Conversation Navigation Runtime

## State Owners

- `NavigationHistoryController` owns typed back, current, and forward
  destinations, and is the single stack-reconciliation owner: every external
  route change is applied through `reconcile()`.
- `ConversationCacheStore` owns per-device sessions, last destinations, drafts,
  expansion state, and pagination resources.
- `SessionCubit` projects selected-session identity and coordinates typed
  destination intent.
- `SessionMessagesCubit` owns requested-versus-presented session state and the
  atomic history swap.
- `SessionSidebarCubit` is a read-only projection of the active cache device.
- `SessionSearchCubit` owns transient debounced search presentation, request generations, and search pagination; it never mutates sidebar cache pages.

## Navigation Tracing

Conversation back/forward decisions emit `[NavTrace]` diagnostics through
`navTrace()`, which is silent unless the build opts in with
`--dart-define=SANAD_NAV_TRACE=true`. Navigation decisions are targeted
diagnostics rather than lifecycle events, so a default debug run must keep the
Client console free of them; the guard returns before the logger is touched.

The workspace section header's create affordance uses the outlined
`create_new_folder` icon so it reads as "add a workspace folder"; the
conversations headers keep their plain plus icon.

## Sidebar Composition

The sidebar shell composes a device header, workspace section, workspace group
rows, conversation rows, and an unscoped conversations section. The workspace
section header's create affordance uses the outlined `create_new_folder` icon
so it reads as "add a workspace folder"; the conversations headers keep their
plain plus icon. Conversation
rows are the smallest runtime-state rebuild unit. Unscoped cache changes do not
rebuild workspace groups, and processing or suspension changes rebuild only the
affected row. The legacy `SessionSidebar` remains a forwarding compatibility
surface rather than a second implementation.

Grouping follows `Session.groupWorkspaceId`: a session belongs to a registered
workspace group only when its `workspace_id` is a registered workspace. An
`exec_root:<root>` identity names the folder a run session executes in, not a
workspace, so such a session is grouped with the unscoped conversations — the
sidebar builds groups only for registered workspaces plus the unscoped section,
and an `exec_root:` page would render nowhere. The cache places created and
updated sessions by that same rule and folds any execution-root page found in a
restored cache back into the unscoped section. The execution path stays visible
through the permission picker's tooltip.

## Device-Scoped Selection

Changing the active device switches the cache context before refreshing its
resources. The sidebar body observes device and cache identity together and
keeps rendering the prior matched pair until both have switched, so cached rows
can never dispatch through a stale device object. A selected session belonging
to another device is invalidated, then the target device's typed last
destination is restored. New Conversation and session destinations remain
distinct; `lastSelectedSessionId` is only context inheritance and never decides
the restart route. Background refreshes with usable cached rows are visually
silent; only initial loading and stale errors add sidebar chrome.

A device switch is one typed navigation, never a bare selection change. The
intent switches the cache context and the active agent, awaits the target
device's cache projection, resolves that device's typed last destination through
the same resolver the startup restore uses, and only then records the
destination on `NavigationHistoryController`; the shell then moves GoRouter to
the returned destination. The URL, the history current destination, the sidebar
selection, and the presented conversation therefore always describe one device,
and Back may cross devices deterministically and visibly.

The device chrome also hosts product surfaces beside conversations (Schedules,
Capabilities). The route declares which surface owns the main pane through
`DeviceProductSurfaceScope` (`client/lib/core/navigation/device_product_surface.dart`);
the sidebar selects that product row and suppresses a conversation row's
selection highlight while the surface is active. The selected session itself is
kept, so returning to a conversation restores its highlight without a re-read.

## Authoritative Conversation Search

The Client sends the independent canonical command `search_sessions` with `query`, bounded `limit`, and an opaque `cursor`. The Agent responds with `session_search_results`: one result per session, a normal session summary, `match_kind`, bounded `snippet`, optional `anchor_event_id`, `next_cursor`, and `has_more`. Typed errors use the same correlated result envelope.

`SessionDB` applies trim, whitespace collapse, and ASCII-only case folding while preserving non-ASCII code points and diacritics. It searches session titles and active visible user/assistant text, including visible thoughts while excluding reasoning, tools, superseded rows, and private payloads. Results rank title+content, title-only, then content-only before deterministic activity/session ordering. Cursors include a query fingerprint and ordering tuple, so reuse with another query fails closed.

The Agent answers from a write-time projection of the same surface (see [conversation_search_projection.md](conversation_search_projection.md)); the contract above is unchanged, including snippets taken from the raw surface. The search executes off the Agent's canonical event pump, so a slow query cannot delay session lists or streaming. Two Agent-side outcomes are new and neither changes a successful response: a request the user already replaced is answered with the typed `search_superseded` error and no results, and a worker that cannot serve a request answers with the existing `session_search_failed` code. The Client keeps its 10 s deadline unchanged and its cubit already discards a completion whose query generation moved on.

`SessionSearchCubit` clears prior results as soon as a query/device generation changes, debounces first-page requests, and rejects stale first-page and load-more completions. `ConversationCommands.searchSessions` bypasses the ordinary session-page caches. The wide dialog and compact bottom sheet consume only this transient state.

When a hit carries an Agent-issued history anchor, the search selection registers it with `SessionMessagesCubit` before `SessionCubit` changes selection. The atomic history swap then calls `loadAnchoredSessionHistory` instead of loading the newest page, preserving requested-versus-presented timeline safety while making unloaded matches reachable. The same anchor is recorded as the intended opening viewport event. Route initialization reuses this already-selected typed session, including its title and workspace metadata, even when it is absent from partial sidebar pages; cache absence alone must not replace it with a `Loading...` placeholder or redirect the result to a new conversation.

## Atomic Session Swap

Navigation sets `requestedSessionId` while retaining the currently presented
`activeSessionId`. History loads through one repository operation and every
request receives a generation. Stream projections are gated while a request is
pending or failed, and stale generations cannot replace the retained timeline.

A delayed-loading indicator appears only when loading exceeds 300 milliseconds,
which avoids flashing transient loading chrome during fast cache/history swaps.
The timer is cancelled on success, failure, supersession, New Conversation, or
disposal. A failed request retains the previous presentation and retries with a
new generation.

Fresh sessions created locally for their first outgoing turn swap immediately
without a history round-trip. During an existing-session transition, timeline
ownership remains with the presented session while composer draft ownership
moves immediately to the requested session. Background pagination (`loadOlderHistory`,
`loadNewerHistory`) and viewport anchor restoration (`loadAnchoredHistory`) on the
transitional presentation are suspended while `requestedSessionId` or `isHistoryLoading`
is active, and duplicate session selections for an already-selected target are ignored.
This prevents secondary requests from bumping the request generation or corrupting
the pending session hydration in the transport store.

Client restart may initially restore only the selected session identity while
its authoritative summary and history are still loading. That placeholder does
not own provider/model context and therefore cannot erase the persisted device
route. A complete provider/model pair replaces the route atomically; an
explicit authoritative route revision may also clear or replace it. A repeated
snapshot at the already-confirmed revision may repair only locally missing route
fields; it cannot overwrite non-empty local intent awaiting confirmation. This
keeps the composer sendable across runtime-source handoff while preserving
daemon route authority once hydration completes.

`Session.isIdentityPlaceholder` names that state, and `SessionCubit.adoptSelectedSession`
is the single owner of leaving it: the first authoritative copy of the same id
replaces the placeholder without navigating or re-activating, so the header,
the composer's workspace, and the permission picker read real values. Both
authoritative arrival paths adopt — a loaded session page (through the cache
snapshot refresh) and a conversation-search hit opened while the id is already
selected (including the anchored-history branch). A placeholder that no
authoritative copy ever reaches would otherwise keep the picker hidden, which is
exactly the run-session failure it replaces.

## Incremental History Loading

The initial atomic session swap requests only the newest history page. The
conversation client keeps the daemon's opaque cursor per device and exposes
whether another page exists. `SessionMessagesCubit` serializes older-page
requests, ignores stale completions after session or device changes, prepends
only newly discovered canonical event ids, and retains the current page when an
older-page request fails.

The timeline prefetches automatically when manual motion approaches either
loaded boundary. Short anchored slices alternate bounded older/newer auto-fill
until content fills the viewport, a direction exhausts, or the three-page
per-direction budget is reached. No pagination or retry control is rendered in
the transcript. After an error, automatic fill stops; fresh edge intent or
over-scroll may retry up to three consecutive failures per direction. Success
resets that direction's failure budget, while session navigation resets both.
Because older rows are inserted before the centered anchor sliver, the currently
visible event retains its viewport position rather than jumping when a page
arrives.

## Resume and Reconnect Tail Reconciliation

Desktop transport reconnect and mobile foreground resume share one handler,
`SocketConversationClient.synchronizeAfterReconnect`; the Client deliberately has
no separate desktop resume hook. Its `ConversationResyncCoordinator` invalidates
the session snapshot first, captures the open session while connected, and
dispatches the session-list refresh and the open conversation's tail history
concurrently. Every proven-ready resync trigger runs one kernel: a
transport-ready resync and an Online re-announce while transport is ready each
run recovery, and earlier list success never suppresses a later re-announce
(cross-trigger coalescing within one episode is deferred). A scoped section
refresh invalidates only its own query identity and cannot discard the
default-list snapshot or another in-flight query; concurrent section refresh
starts coalesce by device and workspace key while in flight. Reconnect and local
mutations keep full snapshot invalidation and supersession. The bounded default
unfiltered page remains the legacy/no-cache hydration and session-resolution
request for each kernel, and a superseded default reply does not publish. Each
run owns a generation token, and list/history failures are isolated: an
unanswered, failed, or discarded list never delays, suppresses, or hides
history, and a failed history never cancels or suppresses the list. A session resolved by any
list/query/create response, successful `loadSessionHistory` hydration, or
explicit activation refreshes history immediately; an authoritative list reply
still marks its sessions resolved when a concurrent snapshot invalidation moved
the cache generation. Only an unresolved identity-placeholder stays list-first,
and that path still
adopts the authoritative session for workspace and permission projection. Each
resync emits one bounded, content-free INFO `conv_resync` decision line naming
the path (active/connected/resolved booleans plus decision and gate enums); it
never contains session ids or message content. Both
paths request history with `HistoryHydrationIntent.reconcileTail`, while a real
conversation switch, an anchored open, and replay hydration keep
`HistoryHydrationIntent.navigate` and therefore keep their replace semantics.

The active conversation's resume/reconnect tail refresh is surfaced only through
the existing delayed-loading machinery: `SessionResumeRefreshCoordinator`
listens to the registry resynchronization signal and awaits the client's
optional open-history capability. The existing 300 ms timer,
`showDelayedLoading`, the `_HistoryTransitionOverlay` error row, and
`retry_history_load_button` stay the only visibility surfaces; no new widget,
flag, duration, or second loading state is added. Non-matching devices, no active
session, and in-flight navigation are ignored. On failure the overlay shows
`Could not load this conversation.`, and retry issues only the active session's
`reconcileTail` history with no session-list request and no full-window replace.

The intent is decided on the response, never on
`DeviceConversationStore.activateSession`'s return value, which only reports that
the call switched to a different session with a retained window. A
`reconcileTail` response is merged into the loaded window only when the retained
window proves the authoritative tail is the same durable history:

- the retained window is tail-anchored (`has_newer` false), so it does not
  describe a mid-slice view;
- `CanonicalTimelineReconciler.proveOrderedOverlap` finds an ordered identity
  overlap between the retained rows and the returned page;
- only live (`running`) rows may trail the last proven durable row, and they are
  dropped from the merge so the page — or its in-flight snapshot — re-projects
  them instead of leaving a stale row below the new tip;
- the page introduces no compaction lifecycle row the retained window does not
  already carry, because a compaction rewrites durable rows.

Every other case adopts the authoritative page exactly as before: a mid-slice
window, no overlap at all (a genuine gap), a newer compaction row, and an empty
retained window. A reconcile never splices retained rows into an unproven gap and
never keeps a row it cannot vouch for.

### Displayed-history generation

The daemon publishes `displayed_history_generation` with every `session_history`
payload. It is a per-session counter that moves only when displayed history was
rewritten rather than extended:

- an in-place rewrite of an earlier visible row (content transform, metadata,
  steer stamping, image pruning, provider-state clearing);
- a rewrite that loses displayed rows (structural divergence tail replacement);
- superseding a row, or deleting an active row.

It never moves for an append-only save, for a rewrite confined to the newest
displayed row, or for a projection write, so ordinary turns and streaming stay
free of resets. A structural divergence always moves it even when every
surviving `message_id` reappears (a healed tool result inserted mid-history): the
suffix is deleted and re-inserted, so `messages.id` — the ordering, pagination,
and cursor-boundary key — changed underneath any retained cursor. The value lives
in `sessions.displayed_history_generation`, is
monotonic per session, survives a daemon restart, and is therefore the durable
token the Client compares across a reconnect. The page is assembled inside one
read snapshot, so the rows and the generation always describe the same state.

The Client makes the generation authoritative for the retained window:

- different generations prove the retained rows stale, so the page replaces the
  window without spending a merge attempt;
- equal generations keep the ordered-overlap proof above as the merge condition;
  when the retained window shares no row with the page, the Client repairs the gap
  with at most four consecutive page requests and merges only if a page then
  touches the retained window, otherwise it replaces. Every bridged request must
  report that same generation: a rewrite that lands between two reads otherwise
  folds rows from two states into a window the tail page's generation mislabels;
- a missing generation (an older peer, a window restored from disk, or a merged
  navigation window) is never upgraded by the ordered overlap alone: identity
  proves existence and order, not content. The window is proven only by a bounded
  authoritative range read from its oldest displayed row — up to four pages, each
  reporting the same generation as the reconcile page and each reaching the merge
  boundary — and that range's rows become the displayed prefix, so the kept rows
  are exactly the rows the daemon just served at that generation. Anything that
  cannot prove it (no provenance from either side, no Agent-issued anchor, a
  refused or timed-out read, another generation, insufficient coverage, a
  compaction row the window never saw, or a boundary row whose content changed and
  would invalidate the retained cursor) adopts the coherent authoritative page
  instead of keeping unverified rows. A reconcile whose range read is still in
  flight keeps the previously displayed, still untagged window until the transport
  resolves it.

Finalised orders are never merged twice: a response superseded by a newer
hydrate, session switch, or transport reconnect is dropped before it can touch
the store.

Pagination is recomputed from whichever side still describes the merged window.
The newer edge always comes from the authoritative page; the older cursor and
`has_more` stay with the retained window only while its oldest row is not covered
by the page (it then provably reaches further back), and the page's own cursor
wins otherwise. Surviving cursors remain boundary-row and fingerprint validated by
the daemon, so a cursor a rewrite invalidated is still rejected by the existing
stale-cursor path rather than silently reused.

The presentation layer follows the store: `SessionMessagesCubit` recomputes
`hasOlderHistory` and `hasNewerHistory` from the repository on every message
publication, and `BrainActivityView` releases its older/newer prefetch latch from
the returned future, not only from a loading-state transition. A reconcile that
the cubit short-circuits therefore cannot leave scroll-up permanently disabled.

## Timeline Opening Position

The conversation timeline uses a centered sliver layout so a long history can
open at a selected event without building every older row. An idle session opens
at its saved manual viewport event when valid, then falls back to its latest user
message; that event begins near the visible top. Saved viewport identity is
always the Agent-issued history event id, not the Client's live, steer, model-step,
or grouped display identity; legacy display ids migrate to the nearest loaded
history event before another navigation. A session with authoritative
active work ignores the saved reading position and opens at the live tail: the
latest event ends at the visible bottom boundary immediately above the composer.
The active-tail layout keeps old history in the upward-growing sliver without
eagerly building it, while the latest mutable event stays in the normal
downward-growing sliver. The timeline is not painted against the estimated
composer height; after the first real composer measurement, a hidden layout pass
places the latest event above the composer. If the complete rendered timeline is
shorter than the viewport, the same pass clamps it to the visible top instead of
leaving an empty upper page. Long history retains lazy tail opening.

A newly accepted user message changes the opening anchor only when the prior
timeline is empty: that first message begins near the visible top so the
assistant response can grow below it. If the timeline already contains any
event, the user message appends in canonical order without rebuilding the
anchor. Once its row is laid out, a fully visible message preserves the exact
offset. A row clipped by or below the composer receives only the smallest direct
`jumpTo` delta that places its bottom at the visible composer boundary. If lazy
layout has not built the row yet, bounded direct probes bring it into layout and
the final geometry correction restores the exact minimal offset. This reveal is
not a tail jump, uses no animation, and does not change follow eligibility.

Automatic assistant follow has two separate conditions. Follow eligibility is
granted only by an authoritative active-tail opening or by the user manually
returning to the bottom. Active tail follow remains separate and starts only
when an eligible structurally new event reaches the visible composer boundary.
A new agent event enters visually through a paint-only 220ms fade/slide
transition. When active tail follow was already set, the viewport follows every
row that appears or grows at the tail -- assistant text, tool start and result,
tool-group open/close, notices, compaction rows, user rows, and the
streaming-to-finished transition -- through the same bounded per-frame pixel
follower as streamed text, never a fixed-duration scroll. Streamed text keeps the 12 px
step cap; a larger remaining distance is covered by at least `followCatchUpSharePerFrame`
(0.18) of the distance per frame, meeting the cap continuously at about 67 px, so a tall
row arrives within about a second instead of crawling. The share is a floor at every
residual, so small text residuals also move slightly faster (the stream test's largest
step moved from 5.74 to 6.41 px). Eligible-but-inactive
activation and every non-structural placement remain direct.
The opacity and transform subtree exists only during that interval; completion
returns the row to its raw child under a non-composited layout measurement box.
History rows, user rows, and repeated updates to the same event id do not replay
that transition, and events do not retain per-row repaint boundaries. Updating an existing thinking, reasoning, or final-answer row
preserves the exact viewport while follow is disabled. While active follow is
set, growth converges to the tail extent through the bounded follower; fully
visible growth with no residual does not move. Any manual
movement away clears eligibility and active follow immediately, and later events
cannot restore either state. A manual return to the bottom restores eligibility
and boundary-gated minimal follow.

## Destination Integrity

Every destination a route resolves to is presented as requested. The sidebar
projection is a per-section, first-page-only view that is replaced wholesale on
each section refresh, so absence from it is never evidence that a destination
is invalid: a session route is opened with the matching selected session when it
is already known and with the typed placeholder otherwise, and a session the
daemon genuinely does not have fails its history load and surfaces the existing
retry presentation. Confirmed deletion remains the only automatic New
Conversation fallback.

A requested destination outlives the startup surfaces that run after it.
`ConversationHistoryController` owns that pending request
(`requestDestination`, `requestedDestination`, `settleRequestedDestination`):
the notification bridge records it before routing, the splash bootstrap yields
instead of redirecting when `ConversationRouteOwnership.ownsLocation` shows the
location already moved, and the Home restore branch re-asserts a pending request
instead of restoring the last conversation. The request never outlives its
reason: requesting the destination already presented settles it at once (no
route will move, so no presentation would settle it later), a newer
`navigateTo` or a manual product route (Schedules, Capabilities) supersedes it,
and `clear()` drops it with the rest of the history, so both sign-out and a
direct account switch clear it through the existing auth-boundary listener.

Reconciling an externally applied route is implemented once, on
`ConversationHistoryController.reconcile()`, which compares the parsed
destination against the existing stacks, mutates the controller, and reports the
branch it took (`NavigationReconciliation`). `GoRouterHistorySync.
reconcileFromRoute` delegates to it; route owners must not re-derive the branch.

A New Conversation surface has exactly one route identity. `startNewChat`
returns the destination it resolved — including any restored workspace
preselection — and every caller routes with that returned destination instead of
rebuilding a location. A route that reaches New Conversation without the
workspace the restored draft belongs to is aligned to the resolved destination,
so the visible URL, the history current destination, and the presented surface
never disagree.

The selection listener may not move the route: every selection change that
follows an explicit navigation (sidebar tap, Back/Forward, deep link) already
has a route owner. The only transition it may act on is a New Conversation that
has just materialized into the session created by its first send, whose consumed
New Conversation entry is replaced in place rather than pushed. That promotion
belongs to the typed draft destination the send started from, carried by the
submission; it is never re-read from the current history, so a route reload with
no send (for example `/new?workspace=...`) promotes nothing. The submission
always creates the session and dispatches the message, but selects and shows the
created session only while that carried draft is still the current destination.

Navigation history describes one authenticated identity. Sign-out or a different
account clears it, so the next identity never inherits destinations that are not
its own.

## Deletion and Route Replacement

Confirmed deletion removes cache, draft, and history identity. Non-current
deletion does not change presentation. Current deletion consumes the newest
valid same-device back destination, then the newest valid forward destination,
then New Conversation. Route replacement prevents the deleted URL from
returning through Back. External deletion uses the same fallback path.

The confirmation dialog belongs to the user's intent, not to the round-trip:
confirming closes it before the deletion is dispatched, so the row leaving the
sidebar is the deletion's only success feedback and nothing waits on
`SessionCubit.deleteSession`. The dialog
route's navigator and the app-shell `ScaffoldMessenger` are captured when the
dialog is opened, so a sidebar rebuild during the deletion cannot orphan the
dialog and a refusal still has a mounted surface: a refused deletion is
announced once through `ToastUtils` (the Client's transient-feedback owner)
while the conversation stays in place. Both the mobile action sheet and the
desktop row menu call this one handler
(`client/lib/features/conversations/presentation/widgets/sidebar/sidebar_conversation_row.dart`).

GoRouter synchronization compares typed history state before navigation and
performs presentation-triggered route changes after the current frame. Late
history responses for deleted or superseded sessions are discarded.

## Sidebar and Workspace Session Synchronization Efficiency

Device sidebar synchronization coordinates with `DeviceCubit` lifecycle transitions:
- `SessionCubit` retains `_lastRefreshedDeviceId` and skips re-invoking `refreshDeviceSidebar` when peer device inventories update (such as Cloud Gateway authentication discovering remote devices) without changing the active device identity.
- Explicit user refresh intents (`SessionCubit.refreshSessions`) force a full reload (`force: true`), bypassing debounce guards.
- Every proven-ready device resynchronization — transport reconnect or the device re-announcing Online while transport is ready — emits through `ConversationResynchronizationSource.resynchronizations`; session-list success never suppresses a later Online re-announce, and cross-trigger coalescing within one connection episode is deferred. That same signal triggers the conversation client's snapshot invalidation and concurrent session-list/open-conversation tail refresh described under Resume and Reconnect Tail Reconciliation. Once the device has unscoped admission, `ConversationCacheRepository` revalidates the always-visible no-workspace section with one bounded scoped first page (`unscoped_only`, limit 6, no cursor), coalesced with any in-flight section request. Pre-admission events are ignored so cold start still issues exactly one unscoped request; a failed revalidation uses the existing `staleError` retry row and the next resynchronization recovers. Workspace sections keep their existing admission, collapse, and expand behavior unchanged.
- `ConversationCacheRepository._runRefreshDeviceSidebar` refreshes conversations only for expanded workspaces (`context.workspaceExpansion[workspace.id] ?? true`), so a collapsed section issues no conversation query at startup and startup never duplicates a request burst. Collapsing is a preference change only; a collapse→expand transition is a fetch intent that revalidates that section's first page through `SessionSidebarCubit.loadWorkspaceConversationsIfNeeded`. A section restored from the persisted cache counts as stale no matter how recent its `lastRefreshedAt` is, so the expand always asks the daemon and lets `applySectionRefreshed` replace the cached page, resetting cursor and `hasMore` to the new page. The cached rows keep rendering until that authoritative page arrives, and a failed expand falls back to the existing `staleError` retry row. Repeated toggles stay bounded by the section in-flight dedupe plus the repository debounce. Rebuilding or resizing the sidebar must never issue a fetch.
- An external live `user_message` for a session absent from the local projection is a scoped revalidation trigger for the visible device's already-loaded, expanded sections (including the unscoped section). The Client applies the local bump/draft/anchor clear first, then admits one bounded first page (`limit 6`, no cursor) per eligible section through the same section admission; each section allows one request in flight plus at most one pending trailing bit cleared at admission, so bursts collapse to one trailing read and a held reply lacking the resumed row does not drop pending intent. Collapsed, never-loaded, first-load `loading`, and hidden-device sections issue nothing; no row is synthesized before the authoritative reply; and a qualifying trigger's success does not run stale-resource recovery. A Client-echoed send (local acceptance ownership captured before draft clearing), accepted `session.pending_steer_changed`, execution-state-only updates, and local create/delete/send/rename/preference changes issue zero session-list requests. Disconnect retains pending intent; a proven-ready reconnect satisfies it once without arming new intent or duplicating an already-admitted read, and readiness is checked through a read-only lookup of the existing registry client so a stale config can never be reinstalled. If a pending unscoped intent meets an in-flight unscoped Load more, reconnect defers its own unscoped first page until the cursor slot releases and admits one trailing first page; no-pending reconnect counts are unchanged.

