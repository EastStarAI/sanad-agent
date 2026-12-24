---
title: "841: a notification tap while the app was closed opens its conversation"
status: done
current_gate: G3
remaining_estimate: "0h"
priority: "normal"
base_branch: "main"
merge_into: "main"
size: "L"
weight: 5
estimate_time: "3h"
estimate_lines: 420
estimate_rationale: "L across the navigation owner, the notification bridge, and two suites; weight 5 for a reproduced live fault that needs a red test first. The second half, Allow/Deny with the app closed, is card 526-or-later."
---

# 841 - A notification tap while the app was closed opens its conversation

## Goal

A tap on a notification that cold-started the app reaches the destination it
named: the opened conversation stays current instead of being replaced by the
automatic start restore.

This is the first half of a split task. The second half, **Allow/Deny with the
app closed** (a decision answered once against the named request after a bounded
wait for the origin device's authoritative state), is tracked as card
**526-or-later** and is not part of this branch. Its full state is kept on
`fix/846-closed-app-actions`.

## Locked decisions and scope

- **One owner of the destination the user asked for.** A user-opened
  notification destination is recorded on
  `ConversationHistoryController` (`requestDestination`) until the router
  presents a route, and every automatic start decision
  (`SplashScreen._bootstrapGateway`, Home's restore) yields to it. No flag, no
  delay, no timer.
- **The request never outlives its reason.** A request for the already presented
  destination is settled at once (nothing will move, so nothing would settle it
  later), a newer manual navigation supersedes it, and both auth boundaries
  (sign-out and direct account switch) clear it with the rest of the history.
- **Fault writer.** In the reproduced order the automatic `context.go(route)` of
  the splash covers the tap and
  `_HomeScreenContentState._applyInitialSessionSelection` then writes the
  restored last conversation (A) over the requested one (B).
- **Out of scope.** Runtime, simulator, and Test Home verification: no runtime
  is started in this task.

## Gates

### G0 - Reproduce the fault

- [x] Red widget test with the real router, real splash, Home, device and
  session restore: a session opened as the splash bootstrap lands stays
  current. Before the repair the URL and selection fell back to the restored
  `session-a`.

### G1 - Repair

- [x] `ConversationHistoryController` owns the requested destination until the
  router presents it.
- [x] The notification opener records the destination it opens.
- [x] The splash bootstrap and Home's restore yield to a pending request.
- [x] A presented route settles the request.
- [x] A request for the already-current destination is settled at once, and a
  manual navigation supersedes a pending one.
- [x] `clear()` drops a pending request, so sign-out and a direct account switch
  both clear it through the existing auth-boundary listener.

### G2 - Verify and deliver

- [x] Affected client suites green with durations; `fvm flutter analyze`
  clean; `client/test/guards` green.
- [x] `ruby scripts/ci/check_plan_numbers.rb` and
  `ruby scripts/ci/check_done_gates.rb main` pass.
- [x] Task plan moved to `docs/plans/tasks/done/` and its entry added to
  `docs/llms.txt`.

## Acceptance Criteria

- [x] Given a notification tap that arrives while the splash bootstrap is
  landing, when the bootstrap route is applied, then the tapped session stays
  current and the restored last conversation is not presented.
- [x] Given a plain start with no request, when Home restores, then the last
  conversation is presented exactly as before.
- [x] Given a tap on the conversation already presented, when the user later
  returns to Home, then the restore presents the last conversation and does not
  replay the tap.
- [x] Given a pending request, when the user navigates elsewhere by hand, then
  the request is settled and never replayed.
- [x] Given a pending request, when the account changes or signs out, then the
  request is gone.
- [x] Automated coverage in
  `client/test/widget/conversation_navigation_back_forward_test.dart` and
  `client/test/unit/core/navigation/navigation_history_controller_test.dart`.

## Definition of Done

- [x] `fvm flutter analyze` clean in `client/`.
- [x] Affected suites and `client/test/guards` pass through the shared runner.
- [x] File-size ratchet respected (the guards suite passed); every new unit has
  one responsibility.
- [x] Owned documentation updated where a statement became wrong.
- [x] Local commit only; no push, no tracker.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | subq-savant-1.4 (terminal) | - | 0.0 | - | Continuous session, no seat wait; active time was not instrumented, measured command durations are in the report. |

Estimate vs actual: time -; lines -; weight 5; review rounds 1

## Delivery Record

- Red widget test: real `AppRouter`, real splash, Home, device and session
  restore; B tapped while the splash bootstrap lands; before the repair the
  path became `/conversations/device-a/session-a` (A covering B). Exact writers:
  `_SplashScreenState._bootstrapGateway`'s `context.go(route)` covers the tap,
  then `_HomeScreenContentState._applyInitialSessionSelection`'s restore branch
  writes A.
- Review round 1 (CHANGES REQUIRED, weight 8) split the task: the Allow/Deny
  half moved to `fix/846-closed-app-actions`, and its navigation finding was
  fixed here with red tests first (already-current tap, manual supersession,
  auth-boundary clear).
- `client/test/widget/conversation_navigation_back_forward_test.dart`: 33 tests,
  14954 ms.
- `client/test/unit/core/navigation/navigation_history_controller_test.dart`:
  37 tests, 4005 ms.
- `client/test/guards`: 39 tests.
- `fvm flutter analyze` in `client/`: no issues found.
