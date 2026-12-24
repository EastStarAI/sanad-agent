---
title: "827: an opened notification beats the restore of the last conversation"
status: completed
current_gate: done
remaining_estimate: none
priority: "normal"
base_branch: "main"
merge_into: "main"
size: S
weight: 3
estimate_time: "45m"
estimate_lines: 90
estimate_rationale: "S by one production file plus one widget suite; weight 3 for the router race that must be proven red first and covered in both arrival orders."
---

# 827 - An opened notification beats the restore of the last conversation

## Goal

A destination opened during the start (notification tap, link, tray) is never
replaced by a route Home chooses on its own, in either arrival order, while a
plain start still restores the last conversation with no phantom back entry.

## Locked decisions and scope

- **One check.** `_goAutomatically` is the single place every automatic Home
  route passes. It re-reads the router's current path and navigates only while
  that path is still the destination the decision was made for (`from`; null
  means the destination-less Home route). No flag, no delay, no second path in
  the notification code.
- **History follows the route.** The startup restore reconciles the history only
  after Home actually presents the restored destination, so a conversation that
  was never shown never enters the back stack.
- **Scope.** `client/lib/features/notifications` is owned by
  `fix/785-phone-notification-states` and is not touched. Only affected suites
  run; no runtime, no Test Home, never `~/.sanad`.

## Gates

### G0 - Prove the cause

- [x] Red widget test with the real router: a session opened between the
  redirect to /home and the restore stays current. Before the fix the URL fell
  back to the restored session (`session-a` instead of `session-tapped`).

### G1 - Fix

- [x] `_goAutomatically` re-reads the current route and yields to a destination
  opened meanwhile.
- [x] The startup restore reconciles the history only after the automatic route
  was applied.
- [x] Every other automatic call site passes the destination it decided from.

### G2 - Verify and deliver

- [x] Reverse order covered: the restore lands first and a later session open
  still wins.
- [x] Normal start restores the last conversation with an empty back stack.
- [x] Affected suites green with durations; `fvm flutter analyze` clean;
  `client/test/guards` green.
- [x] Task file archived to `docs/plans/tasks/done/`.

## Acceptance Criteria

- [x] Given a notification tap between the redirect to /home and the restore,
  when the restore runs, then the tapped session stays current and the restored
  one is not in the back stack.
- [x] Given a plain start at /home, when the restore runs, then the last
  conversation is current and the back stack is empty.
- [x] Given the restore already applied, when the tapped session opens, then it
  stays current.
- [x] Automated coverage: `client/test/widget/conversation_navigation_back_forward_test.dart`
  group `an opened destination beats the automatic restore (827)`.

## Definition of Done

- [x] `fvm flutter analyze` clean in `client/`.
- [x] Affected widget/unit suites and `client/test/guards` pass through the
  shared runner.
- [x] No documentation sentence became wrong; docs untouched.
- [x] Local commit only; no push, no PR, no tracker.
- [x] Task plan moved to `docs/plans/tasks/done/`.

## Live Verification (not run here)

A live iPhone-simulator start from a closed app with a real push tap, in both
orders, and Back after the tap showing no phantom restored entry. No runtime was
started in this task.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---|---|---|---|

Estimate vs actual: time -; lines -; weight -; review rounds -
