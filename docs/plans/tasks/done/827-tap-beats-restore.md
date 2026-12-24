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

- **One owner of the check.** `ConversationRouteOwnership.owns` compares the router's
  current typed destination with the typed destination a decision was made for
  (null means the destination-less Home route). It is consulted before
  `startNewChat`, before the history is reconciled, before an automatic route is
  written, and again after a device switch inside `startNewChat`.
  `ConversationRouteOwnership.ownsHistory` makes the same typed comparison
  against the navigation history for the submission path, which owns no
  `BuildContext`. No flag, no delay, no second path in the notification code. A
  decision that no longer owns the route writes nothing: no route, no selected
  session, no history entry.
- **History follows the route.** The startup restore and the first-send promotion
  reconcile the history only when the check admits them, so a conversation that
  was never shown never enters the back stack.
- **Typed identity.** Two New Conversation routes with different workspaces are
  different destinations; a path comparison is not enough.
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

### G3 - Review repair (round 2)

- [x] The two reviewer probes are in the suite as red tests first
  (`an opened session leaves no entry for superseded list alignment`, `a late
  device alignment may not clear the newly opened selection`).
- [x] Ownership is checked before `startNewChat` and before history
  reconciliation, and the same check guards the state and history writes after
  the device-switch await in `SessionCubit.startNewChat`.
- [x] Typed destinations are compared, and the first-send promotion replaces its
  history entry only when the check admits it.

### G4 - Review repair (round 3)

- [x] The three round-2 review probes are in the suite as red tests first: a
  fresh workspace New route is not promoted by cache hydration, and the first
  send persists its own turn when I stay, open a session, or open another
  workspace.
- [x] The first-send promotion is driven by the typed draft destination the send
  started from, carried by the submission, never re-read from the current
  history; without a send there is no promotion.
- [x] Session creation and dispatch stay unconditional, while selecting and
  showing the created session happen only while that carried draft is still
  current.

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
- [x] Given a list route superseded by an opened session, when the list alignment
  resumes, then no New Conversation or last-session entry is in the back stack.
- [x] Given a held device switch, when another session is opened and the switch
  completes, then the URL, selection, messages and history stay on that session.
- [x] Given a first send from a New Conversation draft, when another destination
  is opened while the session is created, then the URL, selection, and history
  stay on the opened destination while the message is still dispatched to its
  own session.

## Definition of Done

- [x] `fvm flutter analyze` clean in `client/`.
- [x] Affected widget/unit suites and `client/test/guards` pass through the
  shared runner.
- [x] File-size ratchet respected: the ownership check moved to
  `client/lib/core/navigation/conversation_route_ownership.dart` and the
  `home_screen.dart` automatic-route helper stayed under the limit.
- [x] No documentation sentence became wrong; docs untouched.
- [x] Local commit only; no push, no PR, no tracker.
- [x] Task plan moved to `docs/plans/tasks/done/`.

## Live Verification (not run here)

A live iPhone-simulator start from a closed app with a real push tap, in both
orders, and Back after the tap showing no phantom restored entry. No runtime was
started in this task.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | 411a17e1-393e-4c59-b1fa-88575db044ed/subq-savant-1.4 (terminal) | 87.6 | 16.8 | seat wait, rework round | 3 attempts; route terminal-only; seat wait 1.2m; rework round 15.6m |
| reviewer r1 [review-827-tap-beats-restore] | 72a58d55-61e8-427d-b780-bb1a6d9fbf11/gpt-6.2-sol (terminal) | 7.2 | 1.8 | seat wait | route terminal-only |
| reviewer r1 [review-827-tap-beats-restore-r2] | 72a58d55-61e8-427d-b780-bb1a6d9fbf11/gpt-6.2-sol (terminal) | 5.2 | 0.0 | - | route terminal-only |
| reviewer r1 [review-827-tap-beats-restore-r3] | 72a58d55-61e8-427d-b780-bb1a6d9fbf11 (terminal) | 3.6 | 25.5 | provider limit or slowness | route terminal-only |
| reviewer r2 [review-827-tap-beats-restore-r3] | 411a17e1-393e-4c59-b1fa-88575db044ed/deepseek-v4.1-flash (terminal) | 1.3 | 0.1 | rework round | route changed from 72a58d55-61e8-427d-b780-bb1a6d9fbf11 to 411a17e1-393e-4c59-b1fa-88575db044ed/deepseek-v4.1-flash; route terminal-only |

Estimate vs actual: time 45m vs 135.4m wall; lines 90 vs 513; weight 3 vs -; review rounds 4
