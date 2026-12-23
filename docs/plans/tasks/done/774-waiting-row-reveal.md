---
title: "774: Reveal the full waiting card and update its row live on answer"
description: "Fix the two B5 defects from live-276-background-cards: reveal the whole highlighted waiting card inside the visible band above the composer (top-aligned when taller), and leave awaiting_user live when tool_permission_resolved arrives."
base_branch: fix/771-background-card-answer
merge_into: plan/252-background-tools
plan: docs/plans/252-background-tools.md
size: S
weight: 2
estimate_lines: 90
estimate_time: 45m
estimate_rationale: "Two small Client fixes extending existing owners (the reveal of 4f893488f and the store/projection path feeding 70b88279d); red tests first, no protocol or Agent change."
---

# 774 - Reveal the full waiting card and update its row live on answer

## Goal

Tapping a "Waiting for you" row in the Background tasks tab reveals the entire
highlighted card above the composer (or shows a card taller than the visible
band from its top), and answering a waiting card updates its row state live
without a reload.

Evidence: `live-276-background-cards/REPORT.md` row B5, `b5-reveal.png`, and
"Product defects" 1 and 2.

## Root causes (file:line)

1. **The highlighted card reveals against the full viewport, not the band above the composer.**
   `client/lib/features/conversations/presentation/widgets/conversation_input/pending_interactive_cards.dart:61-65`
   calls `Scrollable.ensureVisible(cardContext, alignment: 0.5)`. The composer
   lives in a `Positioned(bottom: 0)` overlay over the `CustomScrollView` in
   `client/lib/features/conversations/presentation/screens/brain_activity_view.dart:1110-1200`,
   with `_visibleContentBottomInset` represented only as trailing `SliverPadding`,
   so `alignment: 0.5` neither guarantees the bottom stays above the composer
   nor aligns a card taller than the visible band to its top.
   `client/lib/features/conversations/presentation/utils/stream_reveal_timeline_controller.dart:237-240`
   (`revealPendingCard`) only calls `jumpToBottomNow()` to mount the lazy tail
   and does not perform the visible-band reveal.

2. **The projection gate already sees `background_result`, but answering a waiting card leaves `background.state == 'awaiting_user'` on the moved row.**
   Checked `70b88279d` first:
   `client/lib/features/right_panel/presentation/tabs/background_tasks_projection.dart:240-303`
   includes both `event.metadata?['background'] is Map` and
   `event.metadata?['origin_kind']?.toString().trim() == 'background_result'` in
   `_isBackgroundEvent`, compares events by `identical`, and re-projects when
   `awaitingRequestIdsByToolCallId` changes. A `background_result` settle event
   is therefore not missing from that signal.
   The stale "Waiting for you" row happens because
   `client/lib/features/conversations/data/transport/conversation_event_handler.dart:280-289`
   calls `clearPendingSuspendedRequestForSession` on `tool_permission_resolved`
   (`client/lib/features/conversations/domain/stores/device_conversation_store.dart:743-755`),
   which removes the pending card (so the hand icon disappears, matching row
   `e1e446b0` in `b5-reveal.png`) without transitioning the moved row's
   `metadata.background.state` from `awaiting_user` to `running` (unlike
   `agent/lib/engine/runtime/tool_background_registry.dart:365-376`), and
   `client/lib/features/right_panel/presentation/tabs/background_tasks_projection.dart:155-162`
   intentionally preserves an explicit `awaiting_user` token when no card is
   hydrated (needed on reload before hydration).
   `client/lib/features/conversations/domain/stores/conversation_state.dart:395-417`
   only rewrites the moved row on `isBackgroundResult`, and
   `client/lib/features/conversations/domain/stores/conversation_state.dart:549-570`
   keeps `existing.metadata['background']` when a resumed `tool_result` has no
   `background` key (`agent/lib/interfaces/runtime/suspended_resume_service.dart:315,377`).

## Locked decisions and scope

- Client only; no Agent, protocol, or runtime changes.
- Extend the existing owners: `StreamRevealTimelineController` / `PendingCardsTail` /
  `PendingInteractiveCards` (`4f893488f`) and `ConversationState` /
  `PendingCardLifecycle` / `DeviceConversationStore` feeding
  `BackgroundTasksProjection` (`70b88279d`). No new scroll path beside it.
- Keep the reload contract: a row with `background.state == 'awaiting_user'`
  and no live `tool_permission_resolved` still shows "Waiting for you".
- Do not change `BackgroundTasksProjection`'s gating logic since it already
  tracks both `background` rows and `background_result` events.
- Follow-up (out of scope, Agent side): `BackgroundCardAnswerCoordinator.settleAnswered`
  (`agent/lib/interfaces/runtime/background_card_answer_coordinator.dart:52-54`)
  deletes the durable row without emitting `background_result`, and confirming
  why `e1e446b0` had no `background_result` in `b5-reveal.png` stays a separate
  Agent/live follow-up.

## Gates

### G0 — Task file and root causes
- [x] Record both root causes as `file:line`, plan link, estimate, and ordered gates.

### G1 — Red tests
- [x] Add focused failing widget tests in `client/test/widget/conversations/pending_interactive_cards_test.dart` for full-card reveal above the composer and top-aligned reveal of a card taller than the visible band.
- [x] Add focused failing tests in `client/test/unit/services/device_conversation_event_handler_test.dart` and `client/test/widget/right_panel/background_tasks_selector_test.dart` proving `tool_permission_resolved` transitions an `awaiting_user` row to `running` live and `background_result` settles it through `BackgroundTasksProjection` while streamed text deltas project zero times.

### G2 — Minimal fixes
- [x] Route highlighted card reveal from `PendingInteractiveCards` through `PendingCardsTail` to `StreamRevealTimelineController.revealCardInView` using `visibleContentTopInset` and `visibleContentBottomInset`, firing once per reveal revision. Review round 1 reopened this item: `revealCardInView` now also ends tail follow, its eligibility, and queued frames through `ConversationTailFollow.releaseFollowForScroll` (the same takeover as a user scroll away), proven by a red test during active streaming.
- [x] On explicit `tool_permission_resolved`, transition the matching `awaiting_user` moved row to `running` via `PendingCardLifecycle.toolCallIdFor` and `ConversationState.resumeAwaitingBackgroundRow` (sharing `_replaceBackgroundState` with `_settleMovedBackgroundRow`), and emit messages. Review round 1 reopened this item: `PendingCardLifecycle.clearForSession` now takes one narrow `resumeAwaitingRow` callback instead of `ConversationState`, and the replay barrier admits the task-scoped terminal `background_result` so the answered row settles after an accepted replay.

### G3 — Verification
- [x] Run `fvm flutter analyze` in `client/`.
- [x] Run `sanad-dev test test/guards` and the focused touched tests in `client/` with `TMPDIR=/Volumes/Storage/development/.tmp-tests`.

### G4 — Documentation and archive
- [x] Update `docs/technical/background_tools_runtime.md` for visible-band reveal and live `awaiting_user` -> `running` transition on resolution.
- [x] Move this task file to `docs/plans/tasks/done/774-waiting-row-reveal.md` and add its line to `docs/llms.txt`.
- [x] Run `LC_ALL=en_US.UTF-8 ruby scripts/ci/check_plan_numbers.rb` and `LC_ALL=en_US.UTF-8 ruby scripts/ci/check_done_gates.rb main` from root.
- [x] Local commits only (no push, no PR, no attribution lines).

### G5 — Review repair (round 1)
- [x] Red widget test during active streaming proves an explicit card reveal takes scroll ownership; `ConversationTailFollow.releaseFollowForScroll` is shared with the user-scroll path, so the follow returns the same way after a user scroll.
- [x] Red replay regression test proves the task-scoped terminal `background_result` (no run or turn id) settles the moved row after an accepted replay, while stale turn and legacy events stay blocked.
- [x] `PendingCardLifecycle.clearForSession` takes one narrow row-transition callback; `device_conversation_store.dart` stays at 999 lines.

## Acceptance Criteria
- [x] Given a waiting card shorter than the visible band above the composer and scrolled out of view, when revealed, then its top is at or below `visibleTop` and its bottom is at or above the composer top. Review round 1 reopened this: during active streaming the reveal now also keeps the card there instead of the tail follow pulling it back.
- [x] Given a waiting card taller than the visible band above the composer, when revealed, then its top aligns to `visibleTop` so options start visible from the top. Review round 1 reopened this: the same scroll takeover protects the aligned top from the next streamed layout.
- [x] Given a moved task row with `background.state == 'awaiting_user'` and a pending card, when `tool_permission_resolved` arrives, then the row leaves `awaiting_user` for `running` live without a reload, while a sibling waiting row stays `awaiting_user`.
- [x] Given a streamed text delta on `BackgroundTasksTabHost`, when no background event or pending card changes, then `BackgroundTasksProjection.projectionCount` does not increase; when `awaiting_user` transitions to `running` or `background_result` arrives, it re-projects and updates the row live. Review round 1 reopened this: `background_result` after an accepted replay is admitted again, so the row settles live there too.

## Definition of Done
- [x] Analyzer clean, `client/test/guards` green, focused tests green with recorded durations.
- [x] `docs/technical/background_tools_runtime.md` updated.
- [x] Task plan moved to `docs/plans/tasks/done/774-waiting-row-reveal.md` and `docs/llms.txt` updated.
- [x] `check_plan_numbers.rb` and `check_done_gates.rb main` pass.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | gemini-helium-high (terminal) | 17.5 | 0.0 | - | route terminal-only |
| reviewer r1 [review-774-waiting-row-reveal] | 72a58d55-61e8-427d-b780-bb1a6d9fbf11/gpt-6.2-sol (terminal) | 5.5 | 0.0 | - | route terminal-only |
| writer | 411a17e1-393e-4c59-b1fa-88575db044ed/subq-savant-1.4-free (terminal) | 14.3 | 0.0 | - | route terminal-only |
| reviewer r1 [review-774-waiting-row-reveal-r2] | 72a58d55-61e8-427d-b780-bb1a6d9fbf11/gpt-6.2-sol (terminal) | 2.6 | 0.0 | - | route terminal-only |

Estimate vs actual: time 45m vs 41.8m wall; lines 90 vs 652; weight 2 vs -; review rounds 2
