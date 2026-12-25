---
title: "847: A waiting request stands at its place in time"
description: "Render every pending question, permission and secret card at the timeline position of its own tool call instead of pinning all of them at the conversation tail, keep the reading position stable when one is answered, and record which existing entry points still lead to an old waiting request."
status: "done"
current_gate: "G3"
remaining_estimate: "0%"
priority: "normal"
parent_plan: "../252-background-tools.md"
base_branch: "plan/252-background-tools"
merge_into: "plan/252-background-tools"
size: "M"
weight: 5
estimate_time: "150m"
estimate_lines: 650
estimate_rationale: "M by one cross-cutting Client projection change plus its reveal join; weight 5 by the long owned test suite and the ratcheted timeline view that may only shrink."
card: "439"
card_decision: "429"
---

# 847 - A waiting request stands at its place in time

Card 439, decision 429: a waiting card belongs where its tool call happened, not
at the end of the conversation. A new request is at the bottom only because it is
the newest one. The owner's condition is that no old request disappears from
sight; the full waiting list is card 442, so this task records what already
leads to an old request and where a kind has no way at all.

## Goal

One pending question, permission or secret request renders in the conversation
at the timeline position of its own tool call. Answering it keeps the reading
position, and a reload or Agent restart reconstructs the same place.

## Locked decisions and scope

- Placement is derived, never stored: the projection joins a pending request to
  its tool call by `toolCallId` (already carried by every suspended payload and
  by `CanonicalEvent.toolCallId`), so a reload and a restart place it the same.
- A request whose call is not in the loaded timeline window (older history, a
  legacy payload without `tool_call_id`, or the Agent's synthesized
  `toolcall-<requestId>`) stays in the tail run: a request is never dropped.
- A pending card is a hard timeline boundary like `system_ask_user`: cards of a
  tool run render after that run's row, so the run stays one group.
- The card widget, its surface, padding, margins and semantics live region keep
  their current look; card 443 owns the redesign.
- The reveal intent (`PendingCardRevealController`) keeps naming a request id.
  It still jumps toward the tail to mount a lazy row; a card whose call is far
  outside the built range is card 442's waiting-list navigation, not this task.
- Out of scope: the waiting-items list (442), card look (443), waiting-list
  navigation for cards outside the built window.

## Gates

### G0 - Contract, placement owner and red tests
- [x] Record the card, the locked decisions and the existing entry points in
  this task file.
- [x] Red widget tests: a permission card between its own call and the next
  row, a question card at its hidden running `system_ask_user` position, two
  cards at two calls, an unmatched request in the tail run, and the same place
  after a reload. The no-jump-on-answer guard is a unit test on the anchor
  boundary (see G3).

### G1 - Placement in the timeline projection
- [x] `projectConversationTimeline` takes the pending requests, emits one
  pending row per call position (after the containing item), and appends the
  unmatched requests as the tail run.
- [x] `ConversationTimelineItem` carries the pending run without touching
  event items.

### G2 - One owner in the conversation view
- [x] `BrainActivityView` projects pending rows on every pending change, keeps
  the open anchor by item identity, and renders a pending row through the
  existing `PendingInteractiveCards` widget.
- [x] The reveal intent joins the card's row key, highlights the named request
  and scrolls it into view through the existing reveal controller.
- [x] The old trailing-sliver pending item is removed (one path, not two):
  `pending_cards_tail.dart` is deleted and `PendingCardsTimeline` owns the
  pending state, projection, anchor keeping and reveal.

### G3 - Verification, docs and archive
- [x] Focused suites with durations (in the report), `client/test/guards`, and
  `fvm flutter analyze` in `client/` (clean, 4.2 s).
- [x] Owning docs updated where the contract changed:
  `client/lib/features/conversations/presentation/AGENTS.md` and
  `docs/technical/background_tools_runtime.md`.
- [x] Root checks with `LC_ALL=en_US.UTF-8`: `check_plan_numbers.rb` and
  `check_done_gates.rb main`.
- [x] Task moved to `docs/plans/tasks/done/`, `docs/llms.txt` updated.
- [x] Local commit only.

## Acceptance Criteria

- [x] Given a timeline with calls A and B and pending requests for both, when
  it renders, then each card sits directly after its own call and before the
  next timeline row.
- [x] Given a running `system_ask_user` with a pending question, when it
  renders, then its hidden row's position holds the card and no ask row appears.
- [x] Given a pending request with no matching call in the window, when it
  renders, then it appears in the tail run and is never lost.
- [x] Given a placed card and a reader scrolled away from the tail, when the
  request is answered, then the anchor row boundary does not move
  (`pending_cards_timeline_test.dart`). A widget-level scroll-offset assertion
  is blocked by a Flutter selectable-region assertion on unmounting a mounted
  card, so the pixel offset stays a live/manual check.
- [x] Given the same messages and pending requests after a reload, then the card
  is at the same place.

## Definition of Done

- [x] Code, focused tests, analyzer and guards pass with recorded durations.
- [x] Owning docs, archived task file and `docs/llms.txt` updated.
- [x] Root checks pass; local commit only, no push.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---|---|
| Writer | subq-savant-1.4 | - | - | - | One writer session; per-command durations are in the report. |

Estimate vs actual: time -; lines 711+/226-; weight 5; review rounds 0
