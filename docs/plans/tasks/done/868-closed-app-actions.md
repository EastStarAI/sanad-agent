---
title: "868: a closed-app Allow or Deny press reaches its own Agent ask"
status: completed
current_gate: G3
remaining_estimate: "0%"
priority: "normal"
base_branch: "main"
merge_into: "main"
size: "M"
weight: 3
estimate_time: "2h"
estimate_lines: 230
estimate_rationale: "M across the notification ask registry, action router, mobile push service and bridge plus existing suites; weight 3 for the kept behaviors, acknowledgement rule, and account/sign-out drops proven by red tests first."
---

# 868 - A closed-app Allow or Deny press reaches its own Agent ask

## Goal

Allow, Allow for this session, or Deny pressed on an Android or iOS notification
while the app is closed reaches the Agent for exactly the ask that notification
named, waits boundedly from the moment the app takes the press for the Agent's
replayed ask, opens the conversation through the verified opener instead of
losing the decision when the wait ends without a sent answer, never answers
another ask, and never answers the same ask twice in one run.

Per the owner decision, cross-close persistence (point 3 of the first attempt)
is removed: if the app closes between the press and the answer, the ask stays
pending on the Agent and the user answers it in the conversation.

## Design (smallest, no protocol field and no database schema change)

1. `NotificationAskRegistry` owns the Agent's returned asks and resolutions
   (live events plus the cold-start `session_history` reply's pending ask list
   and legacy singleton) and exposes change listeners plus an exact lookup by
   session, request id, and the ask's own device scope; while a mobile decision
   waits, its own session is read once the connection is ready through the
   non-activating `get_session_history` query (smallest page), leaving the open
   conversation and store untouched.
2. `NotificationActionRouter` decides a decision from that ask, not the device
   inventory: an exact pending request answers through the ask's own device;
   proven resolved or expired stays stale; no ask by the bound opens the
   conversation.
3. The bound (15 s) starts when the app takes the press (native queue drain at
   start or live interaction receipt), not from a native press timestamp;
   Android and iOS drained and live interactions share this one
   `MobilePushService` decision path. Offline or unknown-device presses retry
   inside the bound, then open through `openVerifiedPushSession`, never the
   active-device fallback; desktop and browser keep their zero-wait behaviour.
4. `MobilePushService` remembers answered decision keys for the current run only,
   so a repeated press sends no second decision. The native queue acknowledges a
   press only after its decision was answered or its conversation was opened; a
   dropped, stale, expired, signed-out, or account-switched press is not
   acknowledged, and a sign-out or account switch during the wait drops it.

## Gates

### G0 - Design and red tests

- [x] Design recorded above (10 lines or fewer).
- [x] Red tests for the kept behaviors with a fake transport and fake clock.

### G1 - Implementation

- [x] Registry exact ask lookup and change listeners.
- [x] Router bounded wait anchored at arrival, exact ask decision, timeout opens
      the conversation.
- [x] Shared mobile decision path without the device-list gate; response routed
      to the ask's own device.
- [x] Same-run repeated-press dedupe, acknowledgement only after answered or
      opened, and sign-out or account-switch drop during the wait.

### G2 - Verify and deliver

- [x] Focused suites green with durations; `client/test/guards`; analyzer clean.
- [x] Owning docs and contracts updated.
- [x] Landing checks pass; task plan moved to `done/` and `docs/llms.txt` updated.
- [x] Commit only; report written with live rows owed.

## Acceptance Criteria

- [x] A pending ask answers a decision on both mobile platforms through the same
      path even when the payload's device metadata does not match the device
      inventory; a pending ask with another request id is never answered and a
      decision for an ended or newer ask is dropped or opens the conversation.
- [x] An ask that arrives more than 8 s after a cold-start press is answered
      within a bound counted from the moment the app takes the press; when the
      bound ends without a sent answer, the ask's conversation opens through
      the verified opener, and if even that cannot open the press stays
      unacknowledged.
- [x] A repeated press for the same ask sends no second decision in the same
      run; nothing is persisted across a process close, so an ask left open on
      the Agent is answered in the conversation; a sign-out or account switch
      during the wait drops the press without answering or opening.
- [x] The native queue acknowledges a press only after its decision was answered
      or its conversation was opened; a dropped, stale, expired, signed-out, or
      account-switched press is not acknowledged.

## Definition of Done

- [x] Red-before/green-after evidence for each kept behavior, the acknowledgement
      rule, and the sign-out/account-switch drop.
- [x] `fvm flutter gen-l10n` clean and `fvm flutter analyze` clean in `client/`.
- [x] Affected suites and `client/test/guards` pass; landing scripts pass.
- [x] Task plan moved to `docs/plans/tasks/done/` and `docs/llms.txt` updated.
- [x] Local commit only; no push, no runtime or simulator started.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---|---:|---|---|

Estimate vs actual: time -; lines -; weight -; review rounds -
