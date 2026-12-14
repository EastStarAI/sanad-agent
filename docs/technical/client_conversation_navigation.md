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

## Sidebar Composition

The sidebar shell composes a device header, workspace section, workspace group
rows, conversation rows, and an unscoped conversations section. Conversation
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

Each refresh carries a monotonic generation and its in-flight key includes that
generation, so a newer open supersedes an older request instead of joining it,
and a late answer from an older open is discarded. A per-device failure marks
only that device (`ConversationResourceState.staleError`) and leaves the other
devices' rows intact.

`SidebarViewModeCubit` owns the list shape and persists it through
`SidebarPreferences` (application-level, like the sidebar width). The switcher's
keyboard contract lives in `RecentSwitcherMachine`: the first `Ctrl+Tab`
highlights the neighbour for an immediate jump, a second press or a hold past
`220 ms` reveals the window, releasing `Ctrl` commits, `Enter` confirms, and
`Esc` cancels. `RecentSwitcherHost` installs the `Ctrl+Tab` /
`Ctrl+Shift+Tab` shortcuts, watches the modifier key-up, and renders an in-app
`Stack` overlay: a top-anchored panel at `96 px` (at most `560 × 420`) on
desktop, and a bottom-anchored sheet capped at 70 % of the window on compact
layouts. The quick tap navigates without clearing the pending press, so the hold
that started it can still reveal the window and a second press cycles instead of
navigating again. A release that never arrives cannot strand the overlay: any
non-`resumed` app lifecycle state (window blur or minimize), focus leaving the
host subtree, and a `10 s` deadline while `Ctrl` is still held each dismiss it
without committing. Both surfaces are navigation-only; rename and delete remain
in the workspace tree.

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

GoRouter synchronization compares typed history state before navigation and
performs presentation-triggered route changes after the current frame. Late
history responses for deleted or superseded sessions are discarded.

## Sidebar and Workspace Session Synchronization Efficiency

Device sidebar synchronization coordinates with `DeviceCubit` lifecycle transitions:
- `SessionCubit` retains `_lastRefreshedDeviceId` and skips re-invoking `refreshDeviceSidebar` when peer device inventories update (such as Cloud Gateway authentication discovering remote devices) without changing the active device identity.
- Explicit user refresh intents (`SessionCubit.refreshSessions`) force a full reload (`force: true`), bypassing debounce guards.
- `ConversationCacheRepository._runRefreshDeviceSidebar` refreshes conversations only for expanded workspaces (`context.workspaceExpansion[workspace.id] ?? true`). Collapsed workspaces defer conversation queries until explicitly expanded via `SessionSidebarCubit.loadWorkspaceConversationsIfNeeded`, preventing startup duplicate request bursts.

