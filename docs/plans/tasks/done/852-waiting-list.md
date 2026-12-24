---
title: "852: The waiting list and background indicator"
description: "Show one indicator beside the timer for what runs in the background and what waits for the user, turn the existing Background tasks list into the two sections Waiting for you then Running in the background with skip-all and stop-all, make every waiting row lead to its card however far up it is, and drop finished tasks from the list."
status: "done"
current_gate: "G4"
remaining_estimate: "0%"
priority: "normal"
parent_plan: "../252-background-tools.md"
base_branch: "plan/252-background-tools"
merge_into: "plan/252-background-tools"
size: "L"
weight: 5
estimate_time: "240m"
estimate_lines: 900
estimate_rationale: "L by one cross-feature projection extension, the status bar slot, the two-section tab and a timeline seek; weight 5 by the number of owned suites and the ratcheted timeline view that may only shrink."
card: "442"
card_decision: "430"
---

# 852 - The waiting list and background indicator

Card 442, decision 430 (all recommendations approved): one indicator beside the
timer says what runs in the background and what waits for the user, a click
opens the existing Background tasks list in two sections, every waiting row
leads to its card, and finished tasks leave the list while staying in the
conversation. It builds on 847, which placed each waiting card at its own tool
call.

## Goal

From the conversation status bar, the user sees how many calls run in the
background and how many requests wait for an answer, even while the Agent is
idle; one click opens the two-section list, where every waiting question,
permission and secret request leads to its card, and skip-all or stop-all clear
the list with one confirmation.

## Locked decisions and scope

- One status bar for phone and desktop: the indicator lives in the existing
  `ConversationActivityBar` slot, beside the elapsed timer. The bar shows when
  the activity is eligible or a count is above zero; with no counts it keeps its
  current visibility. While the Agent is idle only the indicator shows.
- Reuse one projection: `BackgroundTasksView` carries the waiting requests next
  to the tasks, and `BackgroundTasksProjection` stays its only owner. The tab
  host and the indicator share the Home screen's projection instance; there is
  no second list and no second store.
- Waiting entries are the conversation's pending requests from the existing
  `effectivePendingSuspendedRequests`; a moved call with a waiting card is
  listed under Waiting for you, never twice under Running.
- A waiting row is a compact link, not a second card instance: the card, its
  draft and its keys stay owned by the timeline's `PendingCardsTimeline`.
- Skip sends exactly `allowed: false` with `decision: 'skip'` for every kind
  (the Agent half is 849, in review; an older Agent treats it as a refusal and
  never runs the command). Stop-all sends the same cancel request as the row's
  stop icon.
- Confirmation appears only when the section's count is above one.
- Finished tasks leave the list; they stay in the conversation.
- The card look is 443: only the existing compact row style is reused.
- Out of scope: card redesign, a second waiting store, live runtime proof (the
  report lists what only a live run can prove).

## Gates

### G0 - Contract, locked decisions and red tests
- [x] Record card 442, decision 430 and the locked design in this task file.
- [x] Red tests: view counts and waiting entries; two sections in order; each
  waiting kind listed; waiting row opens its card; skip-all and stop-all with
  and without confirmation; `decision: 'skip'` payload with `allowed: false`;
  finished task absent; indicator text, idle appearance and tap; Arabic RTL;
  reveal of a far-up unbuilt card.

### G1 - One projection, two sections and the actions
- [x] `BackgroundTasksView` carries the session's waiting requests and derives
  `runningTasks`, `runningCount`, `waitingCount` and `hasCounts`; the projection
  cache keys on the session too.
- [x] `BackgroundTasksTab` renders Waiting for you then Running in the
  background, each with its count and action, and keeps the empty state.
- [x] Waiting rows show the existing card titles and lead to their card through
  the existing reveal intent; the phone sheet dismisses first.
- [x] Skip all and Stop all confirm above one and act through the existing
  conversation cubit and cancel request.
- [x] `respondToSuspendedRequest` carries an optional `decision`, and the
  suspended-answers owner gains the skip.

### G2 - The indicator beside the timer
- [x] `BackgroundTasksStatusIndicator` renders the localized counts, only the
  non-zero phrases, and one tap target.
- [x] `ConversationActivityBar` takes a trailing indicator and a
  `showActivity` flag; `BrainActivityView` shows the bar when activity is
  eligible or the indicator exists, and the idle bar renders the indicator
  alone.
- [x] Home builds the indicator from the shared projection and opens the
  existing tab (the sheet on phone) through the existing panel controller.

### G3 - A waiting row leads to a far-up card
- [x] The reveal seeks the timeline by item index when the target row is not
  built, instead of jumping to the tail, and leaves built rows on the current
  bounded reveal path.
- [x] The seek is bounded, monotonic and stops once the row mounts; a queued
  intent still applies after history or pending updates.
- [x] `brain_activity_view.dart` stays inside its ratchet by extracting the
  status bar slot.

### G4 - Verification, docs and archive
- [x] Focused suites one at a time with durations, client analyzer clean,
  `client/test/guards` green.
- [x] Owning docs updated where the contract changed:
  `client/lib/features/conversations/presentation/AGENTS.md` and
  `docs/technical/background_tools_runtime.md`.
- [x] Root checks with `LC_ALL=en_US.UTF-8`: `check_plan_numbers.rb` and
  `check_done_gates.rb main`.
- [x] Task moved to `docs/plans/tasks/done/`, `docs/llms.txt` updated, local
  commit only.

## Acceptance Criteria

- [x] Given two running tasks and three waiting requests, when the status bar
  shows, then it reads "2 running in the background, 3 waiting for you" beside
  the timer, and only the non-zero phrases when one count is zero.
- [x] Given counts above zero and an idle Agent, when the conversation shows,
  then the bar stays visible with the indicator alone.
- [x] Given the indicator is tapped, when the panel is reachable, then the
  existing Background tasks tab opens (the sheet on phone).
- [x] Given waiting question, permission and secret requests, when the tab
  opens, then all of them are under Waiting for you before Running in the
  background, and a finished task is absent.
- [x] Given a waiting row whose card is far above and not built, when it is
  tapped, then the card is mounted, highlighted and scrolled above the
  composer.
- [x] Given more than one waiting request, when Skip all is chosen, then a
  confirmation appears and every request is sent `allowed: false` with
  `decision: 'skip'`; with one request no confirmation appears.
- [x] Given more than one running task, when Stop all is chosen, then a
  confirmation appears and every live call is cancelled; with one no
  confirmation appears.
- [x] Given Arabic, when the tab and indicator render, then every string comes
  from `app_ar.arb` in RTL and the layout does not overflow.

## Definition of Done

- [x] Code, focused tests, analyzer and guards pass with recorded durations.
- [x] Owning docs, archived task file and `docs/llms.txt` updated.
- [x] Root checks pass; local commit only, no push.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---|---|---|

Estimate vs actual: time -; lines 2229 (1649 added, 580 deleted); weight 5; review rounds -
