---
title: "841: a notification acted on while the app was closed"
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
estimate_rationale: "L across the navigation owner, the notification decision router, its bridge wiring, and three suites; weight 5 for two reproduced live faults that each need red tests first."
---

# 841 - A notification acted on while the app was closed

## Goal

A tap or a decision a user makes on a notification that cold-started the app
reaches the destination it named: the opened conversation stays current instead
of being replaced by the automatic start restore, and an approval is answered
once against the named request after a bounded wait for the origin device's
authoritative state, or shown in its conversation when that state cannot be
established.

## Locked decisions and scope

- **One owner of the destination the user asked for.** A user-opened
  notification destination is recorded on
  `ConversationHistoryController` (`requestDestination`) until the router
  presents a route, and every automatic start decision
  (`SplashScreen._bootstrapGateway`, Home's restore) yields to it. No flag, no
  delay, no timer.
- **Fault 1 writer.** In the reproduced order the automatic
  `context.go(route)` of the splash covers the tap and
  `_HomeScreenContentState._applyInitialSessionSelection` then writes the
  restored last conversation (A) over the requested one (B).
- **Fault 2 is a missing wait, not a new answer path.** A cold-start decision
  waits bounded for the origin device's authoritative pending snapshot, then
  answers exactly the request id it names once, through the existing
  `tool_permission_response` path. Proven-resolved stays stale; still-unknown
  at the bound or an offline device opens that conversation; another pending
  request is never answered; account, expiry, and origin-device checks are
  repeated after the wait.
- **Platform scope.** The push decision path is iOS/mobile only; Android and
  desktop keep their current routing.
- **Out of scope.** Runtime, simulator, and Test Home verification: no runtime
  is started in this task.

## Gates

### G0 - Reproduce both faults

- [x] Red widget test with the real router, real splash, Home, device and
  session restore: a session opened as the splash bootstrap lands stays
  current. Before the repair the URL and selection fell back to the restored
  `session-a`.
- [x] Red tests for the decision path: tap, Allow, Deny, ask already answered
  elsewhere, another ask pending in the same session, device offline,
  sign-out during the wait.

### G1 - Repair fault 1

- [x] `ConversationHistoryController` owns the requested destination until the
  router presents it.
- [x] The notification opener records the destination it opens.
- [x] The splash bootstrap and Home's restore yield to a pending request.
- [x] A presented route settles the request, and sign-out clears it.

### G2 - Repair fault 2

- [x] `NotificationActionRouter` waits bounded for the ask's authoritative
  state and re-checks expiry after the wait.
- [x] `NotificationBridge` supplies the waiter (origin device snapshot),
  proven-resolved, and post-wait account/device validity.
- [x] A tap is acknowledged only after its decision is handled, so a killed app
  replays instead of losing or repeating it.

### G3 - Verify and deliver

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
- [x] Given a cold-start decision for request X, when X's authoritative snapshot
  arrives within the bound, then X is answered exactly once and no other
  request is answered.
- [x] Given a decision for X that authoritative state proves resolved, when the
  wait ends, then nothing is answered and nothing is opened.
- [x] Given another ask pending in the same session, when the decision is
  handled, then that ask is never answered.
- [x] Given an offline device or no authoritative state at the bound, when the
  wait ends, then that conversation is opened.
- [x] Given a sign-out during the wait, then no answer is sent.
- [x] Given a decision tap, then its ack follows the handled decision.
- [x] Automated coverage in
  `client/test/widget/conversation_navigation_back_forward_test.dart`,
  `client/test/unit/features/notifications/notification_action_router_test.dart`,
  `client/test/unit/features/notifications/pending_ask_authority_test.dart`, and
  `client/test/unit/features/notifications/mobile_push_service_test.dart`.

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
| writer | subq-savant-1.4 (terminal) | - | 0.0 | - | One continuous session, no seat wait; active time was not instrumented, measured command durations are below. |

Estimate vs actual: time -; lines 838; weight 5; review rounds 0

## Delivery Record

- Fault 1 red test: real `AppRouter`, real splash, Home, device and session
  restore; B tapped while the splash bootstrap lands; before the repair the
  path became `/conversations/device-a/session-a` (A covering B). Exact writers:
  `_SplashScreenState._bootstrapGateway`'s `context.go(route)` covers the tap,
  then `_HomeScreenContentState._applyInitialSessionSelection`'s restore branch
  writes A.
- Fault 2 red proof: the cold-start tests fail when the router has no waiter
  (pre-841 path), then pass with it.
- `client/test/widget/conversation_navigation_back_forward_test.dart`: 32 tests,
  11627 ms.
- `client/test/unit/features/notifications/notification_action_router_test.dart`:
  18 tests, 3237 ms.
- `client/test/unit/features/notifications/pending_ask_authority_test.dart`:
  9 tests, 2515 ms.
- `client/test/unit/features/notifications/mobile_push_service_test.dart`:
  46 tests, 3972 ms.
- `client/test/unit/features/notifications/notification_cold_start_test.dart`:
  6 tests, 2845 ms.
- `client/test/unit/features/notifications/notification_ask_registry_and_opener_test.dart`:
  19 tests, 2859 ms.
- `client/test/guards`: 39 tests, 6087 ms.
- `fvm flutter analyze` in `client/`: no issues found.
