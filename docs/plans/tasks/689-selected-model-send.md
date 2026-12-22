---
title: "Card 213 - the model selected after a failure reaches the next message"
description: "With a runtime notice active, a provider/model picked in the composer is written to the same next-message route the send reads (instead of a display-only pending copy), so the next message runs on the picked model while the notice's session route stays untouched."
base_branch: fix/63-failed-turn-behaviour
merge_into: main
status: in-progress
depends_on: ["674"]
size: S
weight: 3
estimate_lines: 40
estimate_time: 2h
estimate_rationale: "S by one cubit method and one test file; weight 3 by two acceptance cases and a route-ownership check on four neighbours. The cause is known and the fix location is named on the card."
---

# Card 213 - the model selected after a failure reaches the next message

## Goal

While a failure notice is visible, a provider or model chosen in the composer is the
route of the next message: the outgoing request carries it. No other conversation's
model changes, and the notice's own Retry and Change model/provider keep their
documented meanings.

## Locked decisions and scope

- Single holder: the next-message route maps (`_nextMessageProviderByAgentId`,
  `_nextMessageModelByAgentId`) are the one place the send reads
  (`SessionMessageSubmissionCoordinator` via `_effectiveProviderFor`). The composer
  writes there; no second copy is kept for this path.
- The session route is not persisted while the notice owns the request. The
  daemon updates it from the new message when it is sent
  (`session_recovery_send_router`), so the notice's request and Retry stay attached
  to the same work item.
- Retry resumes the same request; it already sends the current UI route as an
  optional override, so it now names the picked route. Change model/provider
  (`continueWithProvider`) is unchanged: it still stages its own pending selection
  and replays the root as a new turn.
- Out of scope: restoring the pick after switching conversation away and back
  (the device route is rewritten from the selected session), and the real-model
  live check (coordinator).

## Gates

### G0 - Cause verified

- [x] Red test first: with a notice active, picking `provider-new`/`model-new` and sending recorded `old-provider`/`old-model` on the outgoing request. The notice path staged `_pendingRouteProviderBySessionId` only, while the send read `_nextMessageProviderByAgentId` (`session_messages_cubit.dart:1122`/`:1282` before the change).

### G1 - Fix

- [x] The notice branch of `setNextMessagePreferences` writes the picked provider/model to the next-message maps and emits them; the pending staging and the duplicated thinking block are removed there (thinking already wrote the same maps). Net production -5 lines in `client/lib/features/conversations/presentation/bloc/session_messages_cubit.dart`.

### G2 - Acceptance and neighbours

- [x] `a model picked while a runtime notice is active reaches the next message` in `client/test/unit/bloc/conversation_input_cubit_test.dart` (red before, green after).
- [x] `a model picked without a runtime notice still reaches the next message` (control: unchanged without a failure).
- [x] Neighbours read and covered: the full owning test file (61 tests), the runtime notice card suite, session selection sync, conversation flow integration, composer rebuild, thinking carried selection, compact dispatch, image upload feedback and failed-turn replay (161 tests together).
- [ ] Live check on a Test Home: notice active, pick another model in the composer, send; the next provider request names the picked model and the other conversations keep their model. Left for the coordinator.

## Acceptance Criteria

- [x] Given a runtime notice is active, when a model is picked in the composer and a message is sent, then the outgoing request carries the picked provider and model - `a model picked while a runtime notice is active reaches the next message`.
- [x] Given no runtime notice, when a model is picked and a message is sent, then the outgoing request carries it as before - `a model picked without a runtime notice still reaches the next message`.
- [ ] Given the live app, when the pick is made during a failure notice, then the next message runs on the new model and no other conversation's model changes - coordinator live check.

## Definition of Done

- [x] `fvm flutter analyze` clean in `client/` (22.7 s).
- [x] Focused suites green (durations in the report).
- [x] Documentation updated: this task file and the stale obstacle in `docs/qa_maintenance/secrets_screen_acceptance.md`.
- [ ] Live verification (coordinator).
- [ ] Task moved to `docs/plans/tasks/done/` and `docs/llms.txt` updated by the coordinator.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---|---|---|---|

Estimate vs actual: time -; lines -; weight -; review rounds -
