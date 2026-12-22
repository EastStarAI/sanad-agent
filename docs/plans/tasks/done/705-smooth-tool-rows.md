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

## Locked decisions (round 2)

- **D1 (coordinator decision, locked)**: `followTailStep` keeps its curve and its 12 px cap
  for the small distances streamed text produces. When the remaining distance is larger,
  the step is at least a fixed share of that distance (about 15 % a frame), so the speed
  falls smoothly into the present curve with no jump between the two. One named constant,
  no second animation, no duration.
- The measured share is `followCatchUpSharePerFrame = 0.18`: at 15 % a 500 px distance
  needed 43 frames (0.69 s) and missed the 0.6 s target, so the share was raised and not
  the text values (`maxFollowStepPx`, smoothing constants, tolerance are unchanged).
- Targets at 60 Hz, asserted by `a large remaining distance catches up within the declared
  bounds`: 500 px in 35 frames, 1500 px in 41, 4000 px in 46 (limits 36/54/72), 90 % of every
  distance in 12 frames (limit 24), each step smaller than the one before once it falls.
- The user's own sent message uses the same path (a followed user row never takes the
  direct reveal).
- Text is unchanged: the stream test keeps its cap and line-height assertions and its
  largest step was 5.74 px before and 6.41 px after.

Net production lines: 11 added, 112 removed (-101) in round 1, plus 6 added and 14 removed
for the catch-up and the unreachable activity handler.

## Test

One table test in `client/test/widget/conversation_follow_continuous_test.dart`
(`rows that appear or grow at the tail follow in bounded steps`) covers tool start, tool
result, in-place growth, notice, compaction, user message, and the finished answer. Each row
is added to a followed timeline, and the test asserts that the view arrives at the bottom and
that no step exceeds the follow curve for the distance moved (`max(12 px, 0.18 × moved)`).
Red before: the in-place growth moved 289 px in one frame. A collapsed tool row is only
~48 px tall, so its old animation step stayed under the cap (10.3 px); an expanded tool row
is capped near 500 px by `ToolGroupTile._maxBodyHeight` and `EventTile._buildEventBody`, so
the really tall row (1500 px or more) is a user message, the tallest real row the timeline can
build.

Kept: manual upward scroll still releases follow, opening still lands at the tail without
animation, reduced motion still pins directly, and the follower schedules no frame when the
residual is zero.

## Definition of Done

- [x] Analyzer clean: `fvm flutter analyze` in `client/`, no issues.
- [x] `conversation_follow_continuous_test.dart` 17/17 and `brain_activity_view_scroll_test.dart` 40/40.
- [x] `client/test/guards`, `ruby scripts/ci/check_plan_numbers.rb`, and
      `ruby scripts/ci/check_done_gates.rb main` pass.
- [x] Owning docs corrected: `client/lib/features/conversations/presentation/AGENTS.md`,
      `docs/technical/client_conversation_navigation.md`,
      `docs/qa_maintenance/conversation_navigation_recovery_matrix.md`.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | 411a17e1-393e-4c59-b1fa-88575db044ed/subq-savant-1.4-free (terminal) | 51.3 | 28.5 | seat wait, rework round | 2 attempts; route terminal-only; seat wait 15.6m; rework round 12.9m |
| reviewer r1 [review-262-smooth-tool-rows] | 411a17e1-393e-4c59-b1fa-88575db044ed/deepseek-v4.1-flash (terminal) | 4.1 | 7.7 | seat wait | route terminal-only |
| reviewer r2 [review-262-smooth-tool-rows] | 411a17e1-393e-4c59-b1fa-88575db044ed/deepseek-v4.1-flash (terminal) | 3.5 | 23.2 | seat wait, rework round | route terminal-only; seat wait 3.2m; rework round 20m |

Estimate vs actual: time 60m vs 86.7m wall; lines 40 vs 612; weight 3 vs -; review rounds 2
