---
title: "868: a closed-app Allow or Deny press reaches its own Agent ask"
status: blocked
current_gate: G0
remaining_estimate: "blocked"
priority: "normal"
base_branch: "main"
merge_into: "main"
size: "M"
weight: 3
estimate_time: "2h"
estimate_lines: 230
estimate_rationale: "M across the notification action router, mobile push service, one small preference store and existing suites; weight 3 for four behaviors proven by red tests first."
---

# 868 - A closed-app Allow or Deny press reaches its own Agent ask

## Goal

Allow, Allow for this session, or Deny pressed on an Android or iOS notification
while the app is closed reaches the Agent for exactly the ask that notification
named, waits boundedly from the press's real arrival for the Agent's replayed
ask, keeps the decision durable until the Agent confirms it, opens the
conversation instead of losing it when the wait ends without the ask, and never
answers another ask.

## Design (smallest, no protocol field and no database schema change)

1. `NotificationAskRegistry` already owns the Agent's returned asks and
   resolutions; it gains change listeners and an exact lookup by session plus
   request id that also returns the ask's own device scope.
2. `NotificationActionRouter` decides a decision from that ask, not the device
   inventory: exact pending request answers through it; proven resolved or
   expired stays stale; no ask by the bound opens the conversation.
3. The bound (15 s) is anchored at the interaction's real arrival, so cold-start
   queue and bootstrap time are inside it; Android and iOS drained and live
   interactions share this one `MobilePushService` decision path.
4. A pressed decision is written to a bounded app-private preferences store
   (presentation payload JSON, action id, account user id) before waiting or
   sending, and is kept until the Agent confirms the ask ended.
5. Every run sends a stored decision at most once when its exact request is
   pending; restore does that at the next start, and sign-out, account switch,
   expiry, replay resolution or an authoritative answered snapshot drops it.
6. A stored decision is matched only by its exact session and request id, and the
   response is routed through the ask's own device identity, never another ask.

## Blocker

The smallest design above needs no new protocol field and no database schema
change, but its product diff is about 655 added lines (562 non-comment) across
the store, registry, router, push service, and bridge — clearly over the 250-line
budget. Work stopped for a BLOCKED decision instead of completing delivery.

## Gates

### G0 - Design and red tests

- [ ] Design recorded above (10 lines or fewer).
- [ ] Red tests for the four required points with a fake transport and fake clock.

### G1 - Implementation

- [ ] Registry exact ask lookup and change listeners.
- [ ] Router bounded wait anchored at arrival, exact ask decision, timeout opens
      the conversation.
- [ ] Shared mobile decision path without the device-list gate; response routed
      to the ask's own device.
- [ ] Durable pending decision store wired for mobile start, restore, confirm
      drop, sign-out and account switch.

### G2 - Verify and deliver

- [ ] Focused suites green with durations; `client/test/guards`; analyzer clean.
- [ ] Owning docs and contracts updated.
- [ ] Landing checks pass; task plan moved to `done/` and `docs/llms.txt` updated.
- [ ] Commit only; report written with live rows owed.

## Acceptance Criteria

- [ ] A pending ask answers a decision on both mobile platforms through the same
      path even when the payload's device metadata does not match the device
      inventory; a pending ask with another request id is never answered.
- [ ] An ask that arrives more than 8 s after a cold-start press is answered
      within a bound counted from the press's arrival; when the bound ends
      without the ask, the ask's conversation opens.
- [ ] A decision pressed before the Agent confirms survives the app closing and
      is delivered once at the next start when the ask is still pending; it is
      dropped once the ask ended or belongs to a signed-out account and never
      runs twice in one run.

## Definition of Done

- [ ] Red-before/green-after evidence for each of the four points.
- [ ] `fvm flutter analyze` clean in `client/`.
- [ ] Affected suites and `client/test/guards` pass; landing scripts pass.
- [ ] Task plan moved to `docs/plans/tasks/done/` and `docs/llms.txt` updated.
- [ ] Local commit only; no push, no runtime or simulator started.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---|---:|---|---|

Estimate vs actual: time -; lines -; weight -; review rounds -
