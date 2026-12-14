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

## Recent-Conversation Surfaces

Two surfaces read one merged projection, owned by `RecentConversationsCubit`:
the sidebar's `All conversations` mode for the active device, and the
cross-device switcher. The projection seeds from `ConversationCacheRepository`
(`sessionsForDevice`) and is enriched by one `get_sessions` query per online
device — `limit: 20` for the sidebar mode, `limit: 10` per device for the
switcher. It paints from cache before any request resolves, merges by session id
with `compareSessionsByRecency`/`mergeSessionsByRecency`, and never queries an
offline device, whose cached conversations remain visible and unopenable.

The store, not a device answer, is what the projection cannot do without. The
cubit subscribes to the cache snapshot stream and re-projects on every change
(skipping an identical projection), so a conversation the sidebar loaded while
the window was closed is a row in the window too. Each device the registry has
ever reported is remembered, and a device the store still holds sessions for
keeps contributing its rows through that memory even when the registry reports no
agents at all — the startup, reconnect, and inventory-loading frames. A
remembered device is dropped once neither the registry nor the store knows it,
and a device the registry no longer names renders with its last known name and
reachability. A registry gap therefore cannot empty the rows of a device the
registry has already reported, which is the state that reads as "no
conversations" while the daemon holds several; a device the client has never
seen has no name or reachability to render, so the projection waits for the
registry instead of inventing an identity.

An empty or failed projection is never answered by the cheap read. `refreshAll`
(what opening the window does) uses `refreshSessions` — the authoritative read
that bypasses the transport's session-query cache — whenever the projection is
empty or any device's last refresh failed; with rows on screen and no failure it
keeps using `getSessions`. This is the difference between a window that heals on
the next open and one that replays the empty answer that produced it, with no
request in the device log. A press of the chord while fewer than two rows are
known asks the devices again instead of returning silently. An empty projection
the device failed to refresh renders `conversationsUnavailable`
(`recent_switcher_unavailable`) rather than `noRecentConversations`
(`recent_switcher_empty`), so a stale answer is never dressed as an empty list.

Each refresh carries a monotonic generation and its in-flight key includes that
generation, so a newer open supersedes an older request instead of joining it,
and a late answer from an older open is discarded. A per-device failure marks
only that device (`ConversationResourceState.staleError`) and leaves the other
devices' rows intact.

`SidebarViewModeCubit` owns the list shape and persists it through
`SidebarPreferences` (application-level, like the sidebar width). The switcher's
keyboard contract lives in `RecentSwitcherMachine`: the first `Ctrl+Tab`
highlights the neighbour for an immediate jump, a second press or a hold past
`220 ms` reveals the window, releasing `Ctrl` commits, and `Enter` confirms.
`RecentSwitcherHost` claims every one of those keys in its global
`HardwareKeyboard` handler, which runs before the focus system dispatches the
event, so the window opens whatever holds focus — a composer field, a focused
permission card, a dialog, or a shell where the widget that held focus was just
removed (an answered permission card leaves exactly that state). A
focus-scoped `Shortcuts` binding would only work while a focused widget inside
the host subtree had this widget as an ancestor; that gap is what made `Ctrl+Tab`
dead until the user clicked something focusable. The chord is claimed only while
the shell's own route is current, `Enter` only while the window is open, and
`Esc` while the switcher holds an open window or a pending press, so typing in
the composer, plain `Tab` traversal, and any surface pushed above the shell keep
their keys. Auto-repeat arrives as `KeyRepeatEvent`, is not a `KeyDownEvent`, and
is therefore not a second press.
The host watches the modifier key-up and renders an in-app `Stack` overlay: a
top-anchored panel at `96 px` (at most `560 × 420`) on desktop, and a
bottom-anchored sheet capped at 70 % of the window on compact layouts. The quick
tap navigates without clearing the pending press, so the hold that started it can
still reveal the window and a second press cycles instead of navigating again.

A release that never arrives cannot strand the overlay. Any non-`resumed` app
lifecycle state (window blur or minimize) and focus leaving the host subtree
dismiss it on the same frame, and a `900 ms` deadline while `Ctrl` is still held
is the fallback for a platform that reports neither; none of them commits the
highlight. `Esc` cancels whatever the switcher is holding — open window or pending
press — without consulting the modifier, because a desktop that grabs the chord
(such as `Ctrl+Esc` on XFCE or Windows) can swallow the key-up entirely. Only a
window a chord press opened answers to the modifier: the pointer control arms no
deadline, and a stray `Ctrl` press and release leaves that window open, so `Esc`,
a row, or the barrier is its whole dismissal set.

Both surfaces are navigation-only; rename and delete remain in the workspace
tree.

**Row anatomy.** A recent-conversation row names the owning device with the same
identity the sidebar header uses, never with a bare string: `DeviceIdentity`
(`client/lib/features/devices/presentation/widgets/device_identity.dart`) renders
the operating-system glyph the device reported, the device name, and a
reachability dot that is green while the device is online and
`Color(0xFF9E9E9E)` while it is offline. The sidebar header, its device menu, the
conversation context line and the window's metadata line all render that one
widget, so a device cannot look reachable in one surface and unreachable in
another. The window uses a dense variant that only shrinks the glyph and the dot;
the composition and the colours are the same code.

The row's leading slot is the conversation-state vocabulary, not a static chat
glyph. `ConversationStateIndicator`
(`client/lib/features/conversations/presentation/widgets/conversation_state_indicator.dart`)
maps `SessionAttentionState` through `conversationVisualStateOf` to exactly one
visual: `running` is the 8 px activity dot (pulsing where
`ActivityAnimationPolicy` allows continuous motion, static `0xFF22C55E`
otherwise), `question` is `help_outline` in `primary`, `permission` is
`pending_actions_outlined` in `tertiary`, `blocked` is `error_outline` in
`error`, `waiting` is `schedule_outlined` in `tertiary`, `stopping` is
`stop_circle_outlined` in `error`, `queued` is `queue_outlined` in `secondary`,
and a normal session renders nothing. Sidebar rows and both recent-conversation
surfaces read that widget at the same `16 px` slot and `14 px` icon, so the two
lists cannot drift; the sidebar keeps its historical keys
(`sidebar_session_busy_indicator`, `sidebar_busy_dot_static`,
`sidebar_busy_dot_animated`) while the window uses `conversation_state_*`.

`RecentConversationAttentionRow` is the binding both surfaces use: it selects
`SessionState.attentionStateFor(deviceId, sessionId)` and passes the snapshot to
the row, so neither surface decides which state to show and the window and the
sidebar list always agree for the same session.

Two absences are deliberate. A conversation whose device is offline may still
carry the Client's last attention snapshot — nothing newer can arrive — so the
row states reachability instead: the grey dot, the `Offline` label and an inert
tap target make the staleness unambiguous, and the cached rows are exactly what
the window exists to reach. A session with no attention snapshot and one whose
snapshot reports `normal` both render nothing, because the slot claims attention
only when the Agent reports some and never invents an unknown state.

**Workspace labels.** A workspace identity is never shown to a user. A session's `workspace_name` can
arrive carrying the opaque id of a workspace the Agent knows only by key, and a
Client-side workspace is synthesized for sessions whose workspace is not
registered. Every label is resolved through
`lib/features/conversations/domain/utils/workspace_display_name.dart` in one fixed
order: the registered workspace's inventory name, then the reported name when it
is human, then the workspace folder's name (including the folder an
`exec_root:<path>` identity names). When none of the three exists the label is
empty and the surface omits the segment. `Session.fromJson` and
`Session.withOwnedSessionUpdate` apply the same resolution at ingestion, so a
cached session, a search hit, the switcher row, the sidebar list row, the
workspace group header, the conversation context line, the composer workspace
chip and the New Task title all agree.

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
no separate desktop resume hook. Both paths request history with
`HistoryHydrationIntent.reconcileTail`, while a real conversation switch, an
anchored open, and replay hydration keep `HistoryHydrationIntent.navigate` and
therefore keep their replace semantics.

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
transition. When active tail follow was already set, the viewport also follows
that structural event with one latest-generation 280ms `easeOutCubic` scroll,
then directly corrects any final extent drift. Eligible-but-inactive activation
and every non-structural placement remain direct.
The opacity and transform subtree exists only during that interval; completion
returns the row to its raw child under a non-composited layout measurement box.
History rows, user rows, and repeated updates to the same event id do not replay
that transition, and events do not retain per-row repaint boundaries. Updating an existing thinking, reasoning, or final-answer row
preserves the exact viewport while follow is disabled. While active follow is
set, growth moves only by the minimum direct delta needed when the row bottom
crosses behind the composer; fully visible growth does not move. Any manual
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
New Conversation entry is replaced in place rather than pushed.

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
`SessionCubit.deleteSession` or on the session refresh it performs. The dialog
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
- `ConversationCacheRepository._runRefreshDeviceSidebar` refreshes conversations only for expanded workspaces (`context.workspaceExpansion[workspace.id] ?? true`), so a collapsed section issues no conversation query at startup and startup never duplicates a request burst. Collapsing is a preference change only; a collapse→expand transition is a fetch intent that revalidates that section's first page through `SessionSidebarCubit.loadWorkspaceConversationsIfNeeded`. A section restored from the persisted cache counts as stale no matter how recent its `lastRefreshedAt` is, so the expand always asks the daemon and lets `applySectionRefreshed` replace the cached page, resetting cursor and `hasMore` to the new page. The cached rows keep rendering until that authoritative page arrives, and a failed expand falls back to the existing `staleError` retry row. Repeated toggles stay bounded by the section in-flight dedupe plus the repository debounce. Rebuilding or resizing the sidebar must never issue a fetch.

