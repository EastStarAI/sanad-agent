---
base_branch: main
merge_into: main
size: S
weight: 3
estimate_lines: 40
estimate_time: 60m
estimate_rationale: "S by one decision point in one file; weight 3 by two affected suites and three doc owners."
---

# 705 — Smooth Following for Tool Rows and Every Other Tail Event (card 262)

## Goal

Every row that appears or grows at the bottom while the timeline follows the tail moves
through the same bounded pixel follower as streamed text, instead of a one-frame jump.

## Cause

`BrainActivityView._applyMessages` routed only *paced assistant text* into the continuous
follower and sent every other event to a different scroll writer:

- `client/lib/.../screens/brain_activity_view.dart:626` in-place growth of a non-paced row
  (tool result, notice text, compaction row) called `_revealFollowedEvent`, a direct
  `jumpTo` in `_scheduleEventReveal` (`:961`), gated on
  `usesContinuousAssistantFollow || completedAssistantInPlace` (`:621`).
- `client/lib/.../screens/brain_activity_view.dart:642` a new non-assistant agent event
  (tool start, group open/close, notice, compaction) called
  `animateToBottomForNewAgentEvent`, because `newPacedAssistant` (`:637`) is true only for
  an appended running assistant row.
- `client/lib/.../screens/brain_activity_view.dart:598` a new user row called
  `_revealUserMessage`, the same direct reveal, and cleared `_isFollowingTail`.
- `client/lib/.../utils/stream_reveal_timeline_controller.dart:233` started that competing
  writer: `animateTo` (`:252`) with an `easeOutCubic`, distance-scaled `120–900 ms`
  duration (`client/lib/.../utils/conversation_tail_follow.dart:279-298`). Its first frame
  covers roughly a third of the distance, so the owner sees a jump rather than the
  follower's 12 px cap.

The follower already converges to the tail extent for any row, so nothing about it needed
to change: the events simply were not sent to it.

## Smallest repair

When the view was already following, `_applyMessages` now always calls the existing
`_reveal.scheduleFollowAfterFrame()` for appended rows, in-place growth, and user rows
(keeping `_isFollowingTail` set for the user row). The competing fixed-duration follow
animation and its takeover bookkeeping were removed because they became unreachable.
Text speeds, limits, and thresholds (`maxFollowStepPx`, smoothing constants, tolerance)
are untouched.

Net production lines: 12 added, 114 removed (-102).

## Test

One table test in `client/test/widget/conversation_follow_continuous_test.dart`
(`rows that appear or grow at the tail follow in bounded steps`) covers tool start, tool
result, in-place growth, notice, compaction, user message, and the finished answer: each
row is added to a followed timeline and the per-frame offset step must stay within
`maxFollowStepPx`. Red before: the in-place growth moved 289 px in one frame. A collapsed
tool row is only ~48 px tall, so its old animation step stayed under the cap (10.3 px).

Kept: manual upward scroll still releases follow, opening still lands at the tail without
animation, reduced motion still pins directly, and the follower schedules no frame when the
residual is zero.

## Definition of Done

- [x] Analyzer clean: `fvm flutter analyze` in `client/`, no issues.
- [x] `conversation_follow_continuous_test.dart` 16/16 and `brain_activity_view_scroll_test.dart` 40/40.
- [x] Owning docs corrected: `client/lib/features/conversations/presentation/AGENTS.md`,
      `docs/technical/client_conversation_navigation.md`,
      `docs/qa_maintenance/conversation_navigation_recovery_matrix.md`.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---|---|---|---|

Estimate vs actual: time -; lines -; weight -; review rounds -
