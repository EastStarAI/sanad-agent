---
title: "809: A waiting card opens whole, and its row shows the answer"
description: "Fix the long-conversation waiting-card reveal from live D6, show a moved question's answer from its paired background_result entry once live and after reload, and keep the waiting card solid when composer blur is off."
status: "completed"
current_gate: "G4"
remaining_estimate: "0%"
priority: "normal"
parent_plan: "../252-background-tools.md"
base_branch: "plan/252-background-tools"
merge_into: "plan/252-background-tools"
size: S
weight: 3
estimate_time: "75m"
estimate_lines: 230
estimate_rationale: "Three focused Client fixes in owned presentation files (timeline reveal geometry, completion-row projection, and shared composer/card surface state) plus widget tests and one small owner extraction to stay inside the size ratchet; no Agent, protocol, or runtime change."
---

# 809 - A waiting card opens whole, and its row shows the answer

Card 494.

## Goal

1. Tapping a waiting task's Background tasks row reveals the whole waiting card
   above the composer at any conversation length, including when the trailing
   tail was never built at tap time; a card taller than the room shows its
   beginning. No guessed timers.
2. A moved question's live or restored answer arriving in the second
   machine-origin `background_result` entry appears in the question row once,
   paired by task id, without a second visible result row.
3. When composer blur is off, the waiting cards stay solid like the composer.

## Locked decisions and scope

- Client only; no Agent/payload change needed today. Structured output on the
  second entry remains a future Agent follow-up; the Client reads the pinned
  `Output:` section for now.
- Non-question background result rows (for example `shell_execute`) stay
  visible; only a moved question hides its paired result row.
- Reveal uses the card's laid-out position, the viewport, and the composer
  inset the timeline already knows, with bounded post-frame recomputation.
  There are no delay timers.
- One shared surface/material owner remains `ComposerSurface`;
  `BrainActivityView.showComposerBlur` drives both the composer and pending
  cards.
- Out of scope: new card design (card 443).
- Size-ratchet compliance: timeline group/child/standalone expansion state moved
  from `_BrainActivityViewState` to `presentation/utils/timeline_expansion_state.dart`
  (`TimelineExpansionState`), owned by the timeline view; behavior is unchanged.

## Root causes

1. `StreamRevealTimelineController.revealCardInView` revealed via
   `viewport.getOffsetToReveal` against a center-anchored `CustomScrollView`,
   did not retry after layout, and did not handle a kept-alive row whose layout
   was not finite. `revealPendingCard` jumped to the tail only once, so a never-
   built tail whose `maxScrollExtent` was stale left the card unmounted and
   unrevealed. In a long timeline the clamped target left the card under the
   composer.
2. `projectConversationTimeline` projected the paired `background_result`
   entry as its own visible row while `AskUserToolTile` only read the first
   entry's output. A live moved question therefore showed only its finished/
   state row and the answer landed in a second entry; after reload the first
   entry's output could be stale.
3. `ComposerSurface.fill` always used the translucent fill and ignored the
   `translucent` flag, and pending cards did not inherit the composer's
   `showBlur: false` state.

## Gates

### G0 - Task file and root causes
- [x] Record the three defects, ownership boundaries, scope and size-ratchet
  extraction in this task file.

### G1 - Reveal whole card at any length
- [x] `revealCardInView` measures the card's laid-out rect against the
  viewport and known composer inset, aligns a tall card to its top, handles
  non-finite kept-alive transforms, and recomputes across bounded frames.
- [x] `revealPendingCard` retries jumping to the bottom across bounded frames
  until the lazy tail is built.
- [x] Failing-before-fix test coverage in
  `client/test/widget/conversations/pending_interactive_cards_test.dart` for a
  240-item timeline in wide/narrow LTR/RTL plus a waiting card that arrives at
  an unbuilt tail; all five failed against the baseline reveal controller.

### G2 - Moved question answer from paired result
- [x] `conversation_timeline_projection.dart` pairs a moved `system_ask_user`
  event with a `background_result` by `background_task_id`, hides only that
  paired question result row, and carries `backgroundResultOutput` on the
  question item.
- [x] `EventTile`/`AskUserToolTile` show the paired output once when the first
  entry has no answer; non-question background result rows remain visible.
- [x] Live and restored widget tests in
  `client/test/widget/clarifying_question_rtl_test.dart` prove the answer is
  shown once with no duplicate result row and no move notice.

### G3 - Card follows composer blur
- [x] `BrainActivityView.showComposerBlur` drives `ConversationInputPanel.showBlur`
  and `PendingCardsTail`/`PendingInteractiveCards.translucent`;
  `ComposerSurface.fill` honors `translucent` and blends the highlight over the
  solid base when blur is off.
- [x] One widget test proves both composer and waiting card surfaces are solid
  when blur is off.

### G4 - Verification, docs and archive
- [x] `fvm flutter analyze` clean (7.0s).
- [x] Focused tests with durations: 14 related conversation, card, composer,
  background-task, projection and expansion suites passed, 208 tests (33.7s,
  queue wait 425.4s).
- [x] `client/test/guards`: 32 passed (11.3s) after moving expansion state into
  `TimelineExpansionState` (`brain_activity_view.dart` 1376 lines).
- [x] Owning docs updated: `client/lib/features/conversations/presentation/AGENTS.md`
  and `docs/technical/background_tools_runtime.md`.
- [x] Task archived under `docs/plans/tasks/done/` and `docs/llms.txt` updated.
- [x] Root checks from repository root with `LC_ALL=en_US.UTF-8`:
  `ruby scripts/ci/check_plan_numbers.rb` and
  `ruby scripts/ci/check_done_gates.rb main` exit 0.
- [x] Local commit only (identity `sanad-agent@eaststarai.com`, no attribution
  lines, no push, no PR, no tracker).

## Acceptance Criteria

- [x] Given a long conversation in wide/narrow LTR/RTL, when a waiting card is
  revealed while scrolled away, then the whole card sits above the composer and
  a taller card aligns to its top.
- [x] Given a waiting card that arrives while its trailing tail is not built,
  when revealed, then the tail mounts and the card is shown whole above the
  composer.
- [x] Given a moved question whose answer arrives in the paired second
  `background_result` entry, when rendered live or after reload, then the
  question row shows the answer once and the duplicate result row is hidden.
- [x] Given composer blur off, then both composer and waiting-card surfaces are
  solid.

## Definition of Done

- [x] Code, focused tests, analyzer and guards pass with recorded durations.
- [x] Owning docs, archived task file and `docs/llms.txt` updated.
- [x] Root checks pass; local commit only.
- [x] Report names the loaded skills and lists what only a live run can prove.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | 6982859f-48cb-4025-9821-1326b7d332bf/deepseek-v4.1-flash (terminal) | 102.4 | 0.0 | - | route terminal-only |
| reviewer r1 [review-809-waiting-card-reveal] | 411a17e1-393e-4c59-b1fa-88575db044ed/deepseek-v4.1-flash (terminal) | 11.9 | 0.0 | - | route terminal-only |

Estimate vs actual: time 75m vs 114.9m wall; lines 230 vs 773; weight 3 vs -; review rounds 1
