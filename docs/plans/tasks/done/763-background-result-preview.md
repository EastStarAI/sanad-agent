---
title: "763: the sidebar follows a background result in a closed conversation"
status: "done"
current_gate: "G4"
remaining_estimate: "0%"
priority: "normal"
parent_plan: "../252-background-tools.md"
base_branch: "plan/252-background-tools"
merge_into: "plan/252-background-tools"
size: S
weight: 2
estimate_time: "45m"
estimate_lines: 60
estimate_rationale: "S by files (one Cubit branch plus one test); weight 2 because the event routing must not disturb the open conversation or the zero-fetch boundary."
---

# 763 - The sidebar follows a background result in a closed conversation

## Goal

A background tool that finishes while its conversation is not open updates that
conversation's sidebar row immediately: its displayed recency and its place in
the section, without a later refresh and without a new event, request, or state.

## Discovery evidence (G0)

- The Agent already publishes the second entry live, but only as
  `background_result`: `BackgroundResultDeliveryService._publishEntry` calls
  `secondEntryEvent` and `publishFamilyEvent`, and the family channel is the
  same canonical channel a conversation's other events use
  (`agent/lib/interfaces/runtime/background_result_delivery.dart`,
  `agent/lib/core/di.dart`).
- The Agent sends **no** `session_updated` after it writes the second entry.
  `session_updated` has only three producers: the title refresher
  (`agent/lib/interfaces/runtime/session_title_refresher.dart`) and the
  session query handler's command projections
  (`agent/lib/interfaces/platforms/sanad_gateway/handlers/session_query_handler.dart`),
  none of which the background delivery calls. The wake turn of an idle session
  (`SessionBackgroundWake.startBackgroundWake`) commits no user root either, so
  it produces no canonical `user_message` acceptance.
- Therefore the Client misses it: `background_result` is listed in
  `_streamingEvents` and dropped by the open-conversation gate
  (`client/lib/features/conversations/data/transport/conversation_event_handler.dart`),
  which is correct for the open timeline, and `SessionCubit` refreshes the
  sidebar only for `user_message` (`session_cubit.dart`).
- The one existing live path that keeps a **closed** conversation current is
  the canonical acceptance bump:
  `ConversationCacheRepository.applyUserMessageAccepted` ->
  `SessionSectionCache.applyUserMessageAccepted` updates `lastMessageAt` /
  `updatedAt` and re-sorts the section (the row's recency text and its place).
  A session absent from the loaded page is additionally revalidated, but only
  for a live `user_message` (plan `session-list-resumed-session`).

## Locked decisions and scope

- **No defect on the Agent side; fix is Client-only.** The missing piece is the
  Client's sidebar routing of the already-published `background_result`.
- **Reuse the existing acceptance bump.** `SessionCubit` routes
  `background_result` through the same `applyUserMessageAccepted` call that a
  new entry of a closed conversation already uses, with the event timestamp and
  without the live-user-message revalidation (`liveUserMessage: false`): no new
  event, no new request, no new state.
- **The open conversation is unchanged.** `ConversationEventHandler` keeps its
  open-conversation gate, so the timeline still receives exactly one row from
  the live event and no duplicate row is introduced.
- **Out of scope:** extending the resumed-session revalidation trigger to
  background results (that would add a request), Agent emission of
  `session_updated` for background entries, and any UI redesign.

## Gates

### G0 - Discovery
- [x] Confirm the Agent publishes no `session_updated` after the second entry
      and that `background_result` is the only live copy.
- [x] Identify the Client's existing closed-conversation path (acceptance bump)
      and the open-conversation gate that must stay.

### G1 - Red test
- [x] One red test proves that a `background_result` for a session that is not
      open bumps its row timestamp and moves it to the top of its sidebar
      section. Evidence: `session_cubit_test.dart` "a background result bumps
      its closed conversation in the sidebar" failed before the fix
      (`Expected: 'session-older' Actual: 'session-newer'`) and passes after.

### G2 - Implementation
- [x] `SessionCubit` routes `background_result` through the existing
      `applyUserMessageAccepted` bump with `liveUserMessage: false` (three
      changed lines in `_handleGlobalSessionEvent`).
- [x] `ConversationEventHandler` is unchanged (open conversation identical, no
      duplicate row).

### G3 - Verification
- [x] The red test is green; the focused session/sidebar suites stay green:
      `session_cubit_test` 68 passed (6.7s), `session_section_cache_test` 10
      passed (9.1s), `session_sidebar_cubit_pagination_ordering_test` 12 passed
      (4.9s), `device_workspace_sidebar_pagination_ordering_test` 3 passed
      (8.4s); durations are Flutter's reported test time after the queue wait.
- [x] `fvm flutter analyze` is clean in `client/` (10.2s).
- [x] `client/test/guards` run with durations (15.2s after a 43s queue wait):
      31 passed, 1 failed - the pre-existing file-size ratchet on
      `device_conversation_store.dart` (1004 lines, untouched by this task;
      983 on `main`, grown by plan-branch commit `e932b9000`).

### G4 - Delivery
- [x] Latest `plan/252-background-tools` merged in (`ebb00a63e`); the owning
      suite stayed green (68 passed, 8.7s), `fvm flutter analyze` stayed clean
      (12.4s), and the guards kept the same pre-existing ratchet failure.
- [x] Task file moved to `docs/plans/tasks/done/` with its `docs/llms.txt` line.
- [x] Commit made; no push, no PR, no tracker update, no attribution lines, no
      runtime started.

## Acceptance criteria

- [x] Automated: a session in the loaded sidebar section that is not open is
  bumped to the top with the event's timestamp when its live
  `background_result` arrives. Evidence: the focused test above.
- [x] A `background_result` for a session absent from the loaded page issues no
  session-list request: `SessionCubit` passes `liveUserMessage: false`, so the
  repository's `user_message`-only revalidation trigger cannot fire.
- [x] `fvm flutter analyze` and the focused suites pass.
- Live test (needs a running pair): the open conversation shows exactly the one
  live background row and no duplicate after reconnect, and its sidebar row is
  bumped once; the closed conversation's row shows the new recency and place
  on both `en` and `ar` layouts.

## Definition of Done

- [x] `fvm flutter analyze` clean in `client/` (12.4s after the merge).
- [x] Focused tests pass with `TMPDIR=/Volumes/Storage/development/.tmp-tests`.
- [x] Owning docs updated in the same change.
- [x] Task file archived with `docs/llms.txt` updated.
- [x] Commit text has no AI attribution lines.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | 411a17e1-393e-4c59-b1fa-88575db044ed/subq-savant-1.4-free (terminal) | 31.9 | 0.0 | - | route terminal-only |
| reviewer r1 [review-763-background-preview] | 72a58d55-61e8-427d-b780-bb1a6d9fbf11/gpt-6.2-sol (terminal) | 0.0 | 0.5 | unclassified | cause blocked; route terminal-only |
| reviewer r2 [review-763-background-preview] | a51b285d-c36d-403f-b7f1-9b8acdbd420f/gpt-6.2-sol (terminal) | 0.0 | 0.6 | provider limit or slowness, rework round | route changed from 72a58d55-61e8-427d-b780-bb1a6d9fbf11/gpt-6.2-sol to a51b285d-c36d-403f-b7f1-9b8acdbd420f/gpt-6.2-sol; route terminal-only; provider limit or slowness 0.4m; rework round 0.2m |
| reviewer r3 [review-763-background-preview] | 6982859f-48cb-4025-9821-1326b7d332bf/deepseek-v4.1-flash (terminal) | 10.2 | 0.2 | rework round | route changed from a51b285d-c36d-403f-b7f1-9b8acdbd420f/gpt-6.2-sol to 6982859f-48cb-4025-9821-1326b7d332bf/deepseek-v4.1-flash; route terminal-only |

Estimate vs actual: time 45m vs 43.8m wall; lines 60 vs -; weight 2 vs -; review rounds 3
