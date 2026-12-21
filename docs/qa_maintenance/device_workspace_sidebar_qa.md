---
title: "Device Workspace Sidebar QA"
description: "Focused QA coverage for the Plan 32c device-scoped sidebar, including pagination, cache-first rendering, responsive layout, accessibility, and live ordering."
---

# QA: Device Workspace Sidebar

> **Parent:** `docs/qa_maintenance/`
> **Owning task:** `docs/plans/tasks/32c-device-workspace-sidebar.md`

## Connection and Restore Continuity

- Restarting or temporarily disconnecting the local daemon keeps the current timeline, sidebar rows, selected row, and workspace expansion visible.
- Switching devices restores each device's own last destination and highlights only the row matching both its device id and session id.
- Restarting the Client with a persisted Cloud device never falls back to the hardware-keyed local row before Cloud inventory resolves and never requests that Cloud session through an unrelated device.
- A same-hardware Cloud id represented by the merged hardware-keyed local row remains selected instead of being treated as authoritatively deleted.

## Manual Validation Scenarios

### Device inventory ordering

1. Load at least three account devices with distinct creation times on desktop and mobile/web.
2. **Expected:** Desktop shows its local device first and every remaining device oldest→newest; mobile/web show the full inventory oldest→newest.
3. Create a device while both interfaces remain connected, then toggle an older device Online/Offline.
4. **Expected:** `device_created` inserts by creation time and `device_status_changed` changes only status; neither event disturbs chronological order.
5. On desktop, ensure the local machine also has a matching cloud record.
6. **Expected:** local/Cloud merge produces one hardware-keyed row pinned first with its account id retained separately, followed by all other devices oldest→newest. A local-only row is also pinned first.

### 0. Empty inventory loading lifecycle
1. Sign in with no cached or local devices while the cloud inventory response is delayed.
2. **Expected:** The device header shows `Loading devices…`, not `No devices`.
3. Allow the request to settle with an empty response, timeout, or recoverable failure.
4. **Expected:** The progress indicator stops and the header shows `No devices`.
5. While another empty inventory request is pending, trigger a local connection/inventory event.
6. **Expected:** The header remains loading until the pending request itself settles.
7. Sign out while an inventory request is pending.
8. **Expected:** The stale request cannot restore loading after logout, and logout does not claim that another backend request is active.

### 1. Device-scoped rendering
1. Prepare two devices with different workspaces and conversations.
2. Select device A from the sidebar header.
3. **Expected:** Only device A workspaces/conversations are shown.
4. Switch to device B.
5. **Expected:** Device B cached content appears immediately if available, and device A rows disappear from the rendered list.

### 2. Workspace expansion persistence
1. Expand one workspace and collapse another.
2. Restart the app.
3. **Expected:** The same expansion state is restored for that device.
4. Trigger a refresh or receive a live event.
5. **Expected:** Expansion state does not reset.

### 3. Cache-first refresh behavior
1. Open a device with already cached sidebar data.
2. Restart the app or switch away then back.
3. **Expected:** Cached workspaces/conversations render before the remote refresh completes.
4. **Expected:** Refresh status is visible but non-blocking; the list does not blank.
5. Start another workspace refresh, remove a workspace from Settings before that refresh completes, then allow its older response to arrive.
6. **Expected:** The removed workspace stays absent; the stale response cannot restore it.

### 4. Offline and stale-error behavior
1. Load sidebar data successfully.
2. Disconnect the daemon or mark the active device offline.
3. Trigger a sidebar refresh.
4. **Expected:** Cached rows remain visible.
5. **Expected:** The sidebar shows an offline or stale-error banner with a retry affordance instead of replacing the list with an empty/error page.

### 5. Workspace and unscoped pagination
1. Load a workspace or unscoped section with more than one page.
2. Tap `Load more` in one section.
3. **Expected:** Only the tapped section appends more rows.
4. **Expected:** Other workspace/unscoped sections do not reload or reorder.
5. Collapse a workspace whose first page has never loaded, then refresh the device.
6. **Expected:** The collapsed workspace remains `notLoaded` until it is expanded.

### 6. New Conversation intents
1. Tap `+` next to `Workspaces`.
2. **Expected:** Workspace creation flow opens.
3. Tap `+` next to a specific workspace; Driver inspection identifies it as `sidebar_new_conversation_btn:<workspaceId>` so duplicate workspace controls remain unambiguous.
4. **Expected:** New Conversation opens with the device/workspace preselected.
5. **Expected:** No session is created until the first user message is sent.
6. Tap `+` next to the unscoped `Conversations` heading while a workspace-bound draft exists.
7. **Expected:** New Conversation opens with the workspace selection cleared (`no workspace`); the draft workspace binding is dropped, no session is created, and the route carries no workspace query parameter.

### 7. Live user-message ordering
1. Ensure a session is not currently at the top of its section.
2. Send a canonical user message into that session.
3. **Expected:** The row moves to the top of its own section with a smooth reorder transition.
4. **Expected:** The current selection and scroll position remain intact.
5. Repeat while the section's first-page refresh is still in flight.
6. **Expected:** The canonical bump remains applied after the older response completes.

### 7.1 Off-page resumed session visibility
1. On a Test Home fixture whose workspace holds more than one first page (for example at least 20 sessions), open the signed-in Client with that workspace expanded and its first page loaded; pick an older session below the loaded page.
2. Start a turn for that older session from another writer (the local daemon/CLI) while the Client stays on the sidebar, and emit its live `user_message` plus execution state.
3. **Expected:** The resumed row appears at the top of its section with running attention, without a device switch, manual refresh, or timeline reload, and no row is synthesized before the authoritative reply.
4. **Expected request count:** one bounded first-page `get_sessions` request per loaded, expanded section (`limit 6`, no cursor; `unscoped_only` for the unscoped section), and zero for collapsed, never-loaded, first-load `loading`, or hidden-device sections.
5. Repeat with a burst of unknown-session events while the first request is held.
6. **Expected:** No parallel requests; after the in-flight slot releases, exactly one trailing first-page request per section, and no further request. A second event after completion but inside the production 500 ms debounce window still schedules its bounded request/trailing read; there is no serial chain or polling.
7. Repeat with an explicit Load more in flight.
8. **Expected:** The trigger waits for that slot and then issues one trailing first-page request with no new cursor fetch.
9. Repeat with one local send and one delete, verify reconnect without pending work, disconnect→ready with pending work, and mark the device Offline while its cloud socket remains connected during a held section reply then Online.
10. **Expected:** Local send/delete issue zero session-list requests; reconnect without pending intent keeps existing resume counts; disconnect→ready with pending intent satisfies it once; Offline keeps the pending intent retained without reinstalling a stale Online config and Online drains it once.
11. While an unscoped Load more cursor reply is still held, arm an unknown-session event and trigger a proven-ready reconnect.
12. **Expected:** The reconnect starts no parallel unscoped first page ahead of the cursor slot; after the cursor reply releases, exactly one trailing bounded first page is issued and no further request.
13. For event-triggered success with a separately collapsed stale workspace page and a stale workspace list, inspect the result.
14. **Expected:** The event-triggered section success issues zero requests for the collapsed stale page or stale workspace list; those stale states remain for their own recovery triggers.

### 8. Processing and pending-state indicators
1. Put one session in processing state.
2. Put another session in pending permission or pending clarifying-question state.
3. **Expected:** Each row shows the correct indicator and only the affected rows visually change.

### 9. Responsive layout
1. Validate on wide desktop width.
2. Validate on narrow tablet/mobile width.
3. **Expected desktop:** Fixed/resizable sidebar layout and its toggle, Back, and Forward header controls render without overflow on macOS, Linux, and Windows.
4. Drag the sidebar's visible right boundary to several widths.
5. **Expected:** The resize cursor and drag target are centered on the visible boundary, including the macOS shell margin; the sidebar follows the pointer without a gap.
6. Restart the client.
7. **Expected:** The last desktop sidebar width is restored and remains within the supported bounds.
8. **Expected mobile/drawer:** Sidebar actions have comfortable touch targets and the drawer closes after selecting a conversation.
9. **Expected macOS:** Traffic-light spacing remains visually clear in the fixed sidebar shell.

### 10. Accessibility checks
1. Inspect the sidebar using accessibility tooling or semantics debugging.
2. **Expected:** The sidebar container, device selector, key actions, and conversation rows expose meaningful labels.
3. **Expected:** Primary drawer/mobile actions keep large touch targets suitable for touch interaction.

### 11. Options menu hover-exit click
1. Hover over a conversation row to reveal the options (`more_vert`) button.
2. Click the options button to open the popup menu containing "Rename" and "Delete".
3. Move the mouse cursor off the conversation row onto the popup menu overlay (triggering hover exit on the row).
4. Click on "Rename" or "Delete".
5. **Expected:** The options menu button doesn't disappear from the tree, and the click successfully triggers the rename or delete modal dialog.

## Automated Coverage

| Scenario | Test file |
|---|---|
| Structure, empty-inventory loading presentation, new-conversation/session-selection intents, offline banner, drawer sizing, options menu hover-exits | `client/test/widget/device_workspace_sidebar_structure_test.dart` |
| Pending-fetch success/failure settlement, local-event isolation, and logout invalidation | `client/test/unit/bloc/device_cubit_test.dart` |
| Pagination and visible live-order transition frames | `client/test/widget/device_workspace_sidebar_pagination_ordering_test.dart` |
| Rebuild-scope verification | `client/test/widget/session_sidebar_rebuild_test.dart` |
| Cubit projection and device snapshot clearing | `client/test/unit/bloc/session_sidebar_cubit_test.dart` |
| Lazy collapsed refresh, pagination, canonical-event/create-workspace races | `client/test/unit/bloc/session_sidebar_cubit_pagination_ordering_test.dart` |
| Workspace removal versus an older in-flight workspace-list refresh | `client/test/unit/repositories/conversation_cache_repository_test.dart` |
