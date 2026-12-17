---
title: "Conversation Tool Groups and Compact Window QA"
description: "Regression matrix for completed-tool grouping, nested and timeline follow, active-history completion, ask-user presentation, and desktop compact sizing."
---

# Conversation Tool Groups and Compact Window QA

## Automated coverage

| Surface | Scenario | Expected evidence |
| --- | --- | --- |
| Projection | One terminal tool, then a second contiguous terminal tool | One stays standalone; two become one stable group |
| Group identity | Contiguous tools where the first member is replaced or a group splits/joins | Group id remains the canonical first member; flags and summaries match full projection | 
| Incremental apply parity | Same tool-group transitions through the proof-gated apply plan | Items, keys, flags, and summaries equal full projection; ambiguous transitions record a fallback reason | 
| Boundaries | Ask-user, user/assistant, plan, or informational event | No group crosses the event |
| Running batch | Two or more contiguous tools include running calls | Every call enters one group; no running tool remains standalone |
| Activity visibility | Stable reasoning is visible, then the first and second tools of a burst arrive | The prior confirmed row stays visible through the temporary standalone tool; no activity for that tool flashes; the grouped run replaces it only after debounce |
| Activity burst debounce | Six parallel tools arrive inside one second | The last confirmed activity remains visible; intermediate candidates never render; only the sixth/latest stable real detail replaces it directly after one quiet second, with no entrance/text animation |
| Activity boundary | A tool group is followed by ask-user, its answer, then new reasoning | The old group never gains later content; the new activity appears at the timeline tail after the question/answer |
| Activity transparency | A grouped shell/file/web tool is running | The activity row exposes the real command, path/action, query, or URL rather than the raw tool name |
| Activity eligibility | Attention becomes waiting, blocked/fatal, stopping, idle/interrupted, erroneous, or requires user input | The activity and pending timer disappear immediately; only authoritative running/resuming can render it |
| Activity copy | Provider/tool work is active without a reasoning preview | The generic row says `Working…`; explicit reasoning alone retains `Thinking: <preview>` |
| Activity elapsed baseline | Active work has a daemon snapshot baseline below one hour, then crosses one hour | The trailing label uses tabular digits so same-length updates remain stationary, shows seconds below one hour and hours/minutes thereafter, and never restarts from widget mount time |
| Activity reopen/reconnect | Leave an active conversation, return later, then reconnect and hydrate the same execution revision | The current Activity row and timer appear on the first frame without the one-second update debounce; the timer resumes from the cached baseline plus local elapsed time, and the hydrated newer observation refreshes it without an execution-revision conflict |
| Runtime duration recovery | A turn waits, blocks for user input, resumes, or is recovered after daemon restart | Final `runtime_ms` and live elapsed time retain the original accepted-work start instead of measuring only the last execution segment |
| Activity lifecycle | Ordinary thought/final text, stop, or idle historical reopen follows active work | The transient activity row disappears and no blank placeholder remains |
| Group title | Mixed MCP, non-file, read, write, and edit calls | The complete title uses normal font weight; MCP operations aggregate by server as tool counts; no leading icon or `Tool uses:`; skill loads lead before other non-file operations; File Read calls appear as `file explore(s)`; each modified-file metric and its green/red line totals wrap together as one unit; and the chevron is title gray |
| Terminal status copy | A standalone terminal call transitions from running to done | Its header changes from `Running: <command>` to `Ran: <command>`; completed history never retains the active wording |
| Metric animation | Any existing operation/file/line count increases | The changed number animates over 750ms without replaying on expansion or virtualization |
| Expansion | Expand group, one child, and a standalone tool; virtualize and return | The aggregate title appears only in the outer header; each expansion state survives independently; other children stay collapsed; and the group body's internal padding is 4px horizontally and 8px vertically |
| Lazy body/cache | Collapse group, scroll away/back, then update totals | Collapsed body is absent; cached totals do not animate on scroll and animate only on change |
| Aggregation | Repeated reads/edits on the same normalized path | Unique file counts remain one; tool-kind counts retain every call |
| Diff metrics | Write/edit input and patch output | Added/removed totals match changed lines and animate on update |
| Ask user | Running and completed states | Running timeline row is absent; completed Q/A has no generic header |
| History race | Terminal live tool result arrives during stale running history request | Terminal status/output survives and merges with persisted input |
| History result-first race | Terminal result is retained before hydration returns matching tool-use/result rows | One completed tool keeps the persisted input and renders only the unwrapped terminal output |
| Older-page tool boundary | Current page starts with a terminal result and the matching tool-use is fetched from the older page | The fragments merge into one completed tool with input and output; neither fragment is discarded as a duplicate |
| Terminal fallback | A completed `shell_execute` result is temporarily present without input | The terminal renderer unwraps the result envelope; generic `isError`/`output` JSON is never shown |
| Delivered steer hydration | History contains a durable first-class steered root row and `pending_steers` contains the same delivered `request_id`; leave the session and reopen it | One user bubble remains at the durable causal position before the post-steer answer; no duplicate is appended at the tail |
| Legacy steer hydration | History contains an old embedded `steer_messages` tool-result marker | The legacy steer remains readable in chronological order, stays `input_kind: steer`, and exposes no Edit/Retry action; tool output is not duplicated as a separate user row |
| Promoted send-now rows | Two pending steers are promoted via `session.pending_steer_send_now` and delivered as canonical user events | Both transient pending rows disappear; two normal user tiles appear in receipt order sharing one batch turn and producing one assistant answer, with replay identity and Edit/Retry enabled; delete/send-now controls disappear |
| Pending delete restores target draft | Delete a pending steer from the active or another conversation | The Client flushes its owner marker before cancel, the winning `pending_delete` recovery prepends the deleted text once to the target persisted draft (even with another/no conversation selected) without changing the current composer, acknowledges once by owner token, dedupes by request id across restart, and preserves queued messages |
| Batch-turn replay boundary | Replay the latest promoted row in a shared batch turn | The superseded tail hides by exact row identity (`request_id`/`message_id`, null session allowed), never widens by the shared batch `turn_id`; earlier same-turn siblings stay visible and exempt from turn/run tombstones, and an absent/ambiguous boundary adds only a message tombstone and hydrates authoritatively |
| Send-now action presentation | Pending row on a daemon with `pending_steer_send_now_v1`, in flight, and on a daemon without the flag | With capability: localized `sendNow` action (`Send now`) is pressable, disabled while that target is in flight, and Delete pending stays available; without capability: non-interactive `Pending` label only, no command emitted |
| Send-now preserves composer draft | Type text in the composer, then press Send now on a pending steer | Composer draft text is unchanged after the intent and after authoritative result/error reconciliation; no stop, steer, draft-recovery, or resend command is emitted |
| Send-now error stays retryable | `session.pending_steer_send_now_result` carries `outcome: error` or is malformed | The pending row stays visible with its action re-enabled and in-flight state cleared only on the authoritative result/change event |
| Group scroll | Open tall group, scroll away, append tools, return to bottom | Offset is preserved while opted out; follow resumes at bottom |
| Timeline scroll | Send user row, then stream growth and delayed Activity layout; manually scroll away and return | Send restores eligibility; thinking, groups, and post-debounce Activity follow the outer timeline until manual outer-scroll opt-out |
| Scroll isolation | Scroll inside an expanded tool/group while conversation follow is active | Inner controllers and follow state remain independent and never opt the outer conversation timeline in or out |
| Isolation | Scroll the group and the timeline separately | Each controller and follow state changes independently |
| Desktop header | Native desktop vs mobile/web | Compact control appears only on desktop and matches pin geometry; the macOS narrow drawer begins below native traffic lights |
| Window bounds | Compact, restore, then manual minimum resize | Compact uses `450 × 900`, previous expanded bounds restore, and resizing stops at `450 × 600` |
| Window positions | Move expanded and compact modes to different screen coordinates, toggle repeatedly, then relaunch | Each mode restores its own last position; existing legacy `window_x/window_y` values seed the expanded position and the first compact position |
| Compact menu-button hover | In native desktop compact-window mode, move the pointer from content onto the navigation menu button, into the drawer, then back to content | Menu-button entry opens the drawer; crossing between button and drawer does not close it; leaving both closes it after the short handoff delay |
| Hover platform guard | Repeat at a narrow viewport on mobile/web or outside compact-window mode | Hover automation is absent; existing menu click/touch behavior remains authoritative |
| Window state | Enlarge manually from compact mode | Compact state clears and both wide/narrow toggle icons update |
| Composer focus | Open New Conversation, then click blank composer padding | Input starts focused and blank clicks restore focus without stealing button actions |
| Composer file drop | Drop one or more files with a collapsed caret, an active selection, and an invalid selection | Paths insert at the caret, replace the selected range, preserve separator spacing, and fall back to the end only for invalid selection |
| Native runners | macOS, Windows, Linux source contract | Every runner enforces the same logical minimum |

## Focused commands

Run the client analyzer and these focused suites through FVM:

- `agent/test/evolution/authoritative_session_state_repository_test.dart`
- `agent/test/engine/agent_runner_test.dart`
- `agent/test/interfaces/runtime/pending_steer_send_now_test.dart`
- `agent/test/evolution/pending_steer_send_now_coordinator_test.dart`
- `client/test/unit/presentation/conversation_timeline_projection_test.dart`
- `client/test/unit/presentation/composer_text_editing_test.dart`
- `client/test/unit/stores/session_execution_registry_test.dart`
- `client/test/widget/conversation_activity_tile_test.dart`
- `client/test/widget/tool_group_tile_test.dart`
- `client/test/widget/brain_activity_view_scroll_test.dart`
- `client/test/unit/services/device_conversation_commands_test.dart`
- `client/test/unit/services/device_conversation_event_handler_test.dart`
- `client/test/unit/stores/turn_replay_projection_test.dart`
- `client/test/unit/bloc/session_messages_cubit_stop_recovery_test.dart`
- `client/test/widget/pending_steer_event_tile_test.dart`
- `client/test/unit/bloc/pending_steer_send_now_cubit_test.dart`
- `client/test/widget/device_workspace_sidebar_structure_test.dart`
- `client/test/tool/desktop_window_contract_test.dart`

## Live review

1. Open an active conversation with at least two completed contiguous tools.
2. Confirm the collapsed title uses the existing tool title color and component styling.
3. Expand the group, verify the 500px cap, and exercise independent nested follow.
4. Confirm an active ask-user question appears only in the composer and its completed answer has no generic header.
5. Move the expanded window, enter compact mode, move it elsewhere, then toggle twice and relaunch; verify each mode returns to its own saved position and compact remains `450 × 900`.
6. While compact, hover only the navigation menu button, move into the opened drawer, then leave both; verify other app-bar areas do not open it, the drawer stays open during the button-to-drawer handoff, and it closes after exit.
7. On macOS, confirm the narrow header's Menu and restore actions begin after the native traffic lights; open New Conversation and confirm both actions remain available there.
8. Attempt to resize below the minimum on the current desktop platform.
9. Send a new message while not at the full tail; verify only the user row is revealed, then verify subsequent streamed growth follows until manual upward scrolling.
