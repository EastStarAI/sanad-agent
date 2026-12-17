---
title: "Conversation Cache and Draft Recovery QA"
description: "QA scenarios for persistent conversation snapshots, draft acceptance, pagination recovery, cleanup, and lifecycle flush behavior."
---

# QA: Conversation Cache and Drafts Recovery

> **Parent:** `docs/qa_maintenance/`
> **Owning task:** `docs/plans/tasks/32b-client-conversation-cache-and-drafts.md`

## Recovery Scenarios

### Cold Start

1. Close the app with a populated sidebar (workspaces + conversations cached).
2. Reopen the app.
3. **Expected:** The sidebar renders the persisted snapshot before any remote response arrives. Workspaces, conversation pages, and drafts are visible immediately.
4. A background refresh then updates the data without blanking the list.
5. Verify the first authoritative response removes cached rows no longer returned by the daemon.

### Device Switch

1. Open device A, let its sidebar load.
2. Switch to device B.
3. **Expected:** Device B's cached slice renders instantly (if previously loaded). Device A's data is preserved in the cache but not rendered. No data leaks between devices.

### Refresh Failure

1. With a loaded sidebar, simulate a network failure (e.g. disconnect daemon).
2. Trigger a refresh.
3. **Expected:** The existing data remains visible. The resource state transitions to `staleError`. No blank intermediate state.

### Restart Restoration

1. Expand a workspace, select a session, type a draft.
2. Restart the app.
3. **Expected:** Workspace expansion, last selected session, and draft text are restored.

### Agent-Late Client Restart

1. Keep a local conversation selected, restart Agent then Client, and delay Agent availability until the Client has rendered the route with an offline `DeviceConfig` snapshot.
2. Allow Local Gateway to reconnect and reach `ready`.
3. **Expected:** The retained conversation client hydrates the authoritative session list and then the selected session history without requiring navigation or manual refresh. Stale `isOnline=false` metadata must not suppress reconnect hydration.

### User Message Reordering

1. With multiple sessions listed, send a message in a session that is not at the top.
2. **Expected:** That session moves to the top of its section immediately upon canonical `user_message` acceptance, with updated `lastMessageAt`.

### Session Deletion

1. Delete a session.
2. **Expected:** The session is removed from all pages, its draft is cleared, and if it was the last-selected session, the pointer is cleared.

### Logout Boundary

1. With local and cloud devices cached, log out of the cloud account.
2. **Expected:** Cloud-device cache and drafts are removed. Local desktop inventory cache survives.

### Schema Migration / Invalidation

1. Manually corrupt the persisted JSON blob (or bump the schema version beyond what the client understands).
2. Restart the app.
3. **Expected:** The corrupt/unknown payload is invalidated safely. The app starts with an empty cache and does not crash.

### Debounce Flush

1. Type rapidly in a draft field.
2. Immediately close the app (before the debounce window elapses).
3. **Expected:** The last typed text is flushed on lifecycle close and survives restart.

### Acceptance Correlation

1. Save a draft and mark it pending for request A.
2. Deliver a canonical `user_message` for request B.
3. **Expected:** The draft remains unchanged.
4. Deliver the canonical acceptance for request A.
5. **Expected:** The draft is cleared and the session is reordered.

### Local Send Bubble and Outbox

1. With a slow daemon holding the echo, send a text message from an idle, connected, open session.
2. **Expected:** the user row is painted on the first eligible frame from local state with the raw `request_id`; the composer is empty (single visible copy); when the echo arrives the row upgrades in place exactly once with the same slot key and no second entrance. Repeating after a restart while pending restores the bubble from the hydrated outbox and keeps the composer empty; nothing is auto-resent.

| Case | Expected |
|---|---|
| Busy session, disconnected gateway, queue intent, steer, replay, attachment send, or New Conversation create await | No local row, no outbox entry, composer text stays. |
| Proven pre-dispatch refusal or attributed `blocked` notice naming the request | Bubble removed and draft text returns to the composer. |
| Post-accept failure answer (`failure_answer: true` and/or `origin_message_id`), including a lost/delayed echo | Row is kept and its metadata survives both live mapping and history rows; only authoritative history settles it. |
| Unattributed notice, ambiguous error, or disconnect after projection | Row and `sending` entry stay; composer stays empty; no timer, mark, or auto-resend. |
| Same-request `queued` row or steer echo | Local row withdrawn; only the daemon-owned queued/steer surface remains. |
| History page (`has_more == true`) missing the request, failed/superseded/offline read | Row and `sending` entry stay in the live slot. |
| History page carrying the durable row for the same request | Local row retired in place; durable row remains. |
| History page whose oldest durable row predates `shownAt - 10 min` with `has_more == false && has_newer == false` | Proven absence: bubble withdrawn, outbox entry `failed`, draft text restored to the composer. |
| New Conversation first send | The session is created and activated before projection; the composer hides through the outbox change once the entry exists, and the bubble paints only after the created session is active. |
| Session switch | Local rows never resurrect from history. |
| Authoritative session deletion vs partial/cached session list | Deletion retires that session's entries; a partial list never evicts. |
| Composer visibility on pending draft | Composer shows no text while the local row projects; refusal restores the exact draft; a post-send draft edit is never clobbered. |

### Persistence Size and Ordering

1. Load more than 50 sessions into one section and restart.
2. **Expected:** No more than 50 summaries are restored and no stale cursor can skip the omitted rows before refresh.
3. Trigger two overlapping flushes while the first storage write is delayed.
4. **Expected:** The newest snapshot remains persisted after both writes finish.

## Long-History Pagination Matrix

| Scenario | Expected result |
|---|---|
| Open a 10,000-row session | Initial daemon query returns at most 100 rows and 1 MiB of persisted JSON; Client paints the tail without building remote rows. |
| Scroll upward with mouse, trackpad, or touch | One older request starts near the top; repeated notifications coalesce by cursor. |
| Pagination controls | **Show earlier**, **Show later**, and retry actions are absent; short slices auto-fill before a boundary control could enter view. |
| Older page arrives during an upward gesture | Stable event ids prepend once, the first visible event retains its pixel position, and the viewport never resets to the tail. |
| Driver scroll verification | `conversation_timeline_scroll` is targetable; each action reports offset/min/max and emits user intent so page prefetch and saved-anchor behavior can be checked against ordered database rows. |
| Browse down after anchored hydration | Newer pages append in database order without activating tail-follow; reaching the true newest boundary is explicit. |
| Switch between two long sessions | Each session restores its own saved top-visible event and can continue paging in either direction without borrowing the other session's offset. |
| Live append during older request | The live event remains once at the tail after the older merge. |
| Network/offline failure | Existing messages and viewport remain with no retry control. Auto-fill stops; fresh edge intent/overscroll permits at most three consecutive retries per direction, then emits no further requests until success or session reset. |
| Response repeats its cursor or returns no progress | Pagination becomes exhausted and cannot loop. |
| Switch session/device during request | Late command and Cubit generations are ignored; no foreign timeline mutation appears. |
| Restore an old saved viewport event | Client sends only an Agent-issued `history:<session>:...` `anchor_event_id`; the bounded page begins at that row, includes newer context, and aligns the event near the visible top. An oldest-row anchor must not collapse the timeline to one message. |
| Navigate away after exhausting older history, then return | The Client restores the fully loaded in-memory timeline, reconciles the authoritative tail by event id, and permits scrolling from the first message through the newest message without another anchor/tail race. |
| Reconnect or foreground resume with many loaded pages | The shared reconcile keeps every already-loaded page, keeps the oldest event id, and keeps the older cursor byte-identical; the new tip row appears exactly once and a following scroll-up fetches the next older page from that cursor with no duplicate id. Newer history stays exhausted, and `hasOlderHistory` matches the store. |
| Reconnect whose authoritative tail does not prove the loaded window (mid-slice view, genuine gap, or a compaction row the window never saw) | The Client adopts the authoritative page as before, never splices the retained rows into the gap, and leaves no stale row below the new tip. |
| Reconnect after durable rows were rewritten but the window still overlaps | The Agent reports a changed `displayed_history_generation`, so the Client replaces the window instead of merging rows the rewrite invalidated; no duplicate or resurrected row appears. |
| Mid-history insert keeps every surviving `message_id` (a healed tool result) | The suffix is re-inserted with new row ids, so the generation moves and the Client replaces the window; the older cursor is never reused against a dead boundary. |
| Reconnect where the loaded window and the page share no row | The Client repairs the gap with at most four consecutive page requests; every bridged page must report the tail page's generation, a page that then touches the window merges, a moved generation or an exhausted repair adopts the page, and the older cursor stays valid for a following scroll-up. |
| Reconnect where neither side reports a generation | The Client adopts the authoritative page immediately: with no provenance to compare there is nothing to prove, so no range read is spent and no unverified older row survives. |
| Reconnect where the restored or merged window has no generation but the page does | The Client proves the window with a bounded authoritative range — at most four reads, the anchored one plus three forward — from the oldest displayed row. It keeps the window only when every read reports the page's generation and the range reaches the merge boundary; a refused or timed-out read, another generation, insufficient coverage, or a boundary row whose content changed adopts the coherent authoritative page. A range read still in flight leaves the displayed window untagged. |
| Restored window (no generation after a restart) reconnecting to a current daemon | The proven range read tags the kept window with the daemon's generation, so the following reconnect compares generations and merges without another range read. |
| Rewrite that changes the oldest displayed row in place | The row id survives, so the anchor and the overlap still resolve, but the retained cursor fingerprint no longer matches; the Client adopts the page so paging continues from a valid cursor instead of staying refused. |
| Restart the daemon between a save and the next reconnect | The generation is unchanged by the restart, so an unchanged window still merges and a rewritten one still replaces. |
| Restore an anchor with more than one forward page | Short content auto-fills newer pages; otherwise downward intent prefetches one newer cursor at a time before the loaded edge. Tool uses split from terminal rows only transiently and reconcile when the next bounded page arrives. |
| Transient or legacy display anchor | `user_req_*`, model-step, live-event, and group ids are never sent to history lookup; Client replaces a stored legacy value with the nearest loaded `history:<session>:...` event. |
| Missing/deleted/compacted durable anchor | Agent returns `anchor_not_found`; Client retains the newest tail without repeated requests. |
| Tool-heavy run crosses a newer-page boundary | Reprojection merges every tool call in the same visible run into one group. Hidden historical reasoning cannot leave singleton tools below the group; visible timeline rows and `system_ask_user` still split groups. |
| Compact and large window resize | No geometry jump, stale inline edit, overflow, or unintended tail-follow activation. |

## Automated Test Coverage

| Scenario | Test file |
|---|---|
| Codec round-trip + invalidation | `test/unit/persistence/conversation_cache_codec_test.dart` |
| Store merge/events/drafts/cleanup | `test/unit/stores/conversation_cache_store_test.dart` |
| Persistor hydration/debounce/flush | `test/unit/persistence/conversation_cache_persistor_test.dart` |
| Repository facade integration | `test/unit/repositories/conversation_cache_repository_test.dart` |
| Production `SessionCubit` cache projection | `test/unit/bloc/session_cubit_test.dart` |
| Agent-late reconnect active-history hydration | `test/unit/services/connection_registries_test.dart` |
| Agent keyset/cursor/anchor/10k bounds | `agent/test/evolution/session_history_pagination_test.dart` |
| Canonical fan-out and compaction page placement | `agent/test/interfaces/sanad_bridge_test.dart`, `agent/test/interfaces/compaction_history_parity_test.dart` |
| Client coalescing/merge/failure/stale generation | `client/test/unit/services/device_conversation_commands_test.dart`, `client/test/unit/bloc/session_cubit_test.dart` |
| Resume/reconnect tail reconcile: window, cursor, fallbacks, compaction, live tail row | `client/test/unit/services/conversation_history_reconcile_test.dart` |
| Displayed-history generation law: earlier-row rewrite, append, newest-row-only rewrite, dropped rows, mid-history insert, restart, one-snapshot page read | `agent/test/evolution/displayed_history_generation_test.dart` |
| Pagination mirrors recomputed from a store publication | `client/test/unit/bloc/session_messages_cubit_history_flags_test.dart` |
| Pixel anchoring, auto-fill, manual action, saved anchor | `client/test/widget/brain_activity_view_scroll_test.dart` |
| Spawned-daemon local socket pagination | `client/e2e_test/local_dual_connection_e2e_test.dart` |
