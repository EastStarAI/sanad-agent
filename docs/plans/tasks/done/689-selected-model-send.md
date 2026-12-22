---
title: "Card 213 - the model selected after a failure reaches the next message"
description: "With a runtime notice active, a provider/model picked in the composer is written to the same next-message route the send reads (instead of a display-only pending copy), so the next message runs on the picked model while the notice's session route stays untouched."
base_branch: main
merge_into: main
status: done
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

- [x] The notice branch of `setNextMessagePreferences` is deleted (`client/lib/features/conversations/presentation/bloc/session_messages_cubit.dart`): the shared path writes the next-message maps and `_emitCurrentState` emits them, so the branch was not needed. Net production -26 lines against the parent branch, a pure deletion.

### G2 - Acceptance and neighbours

- [x] `a model and thinking level picked during a blocked notice reach the next message` and `... during a waiting notice ...` (table) in `client/test/unit/bloc/conversation_input_cubit_test.dart` (red before, green after).
- [x] `the notice Retry carries the route shown after a pick` (finding 1 contract).
- [x] `clearing the thinking level during a notice clears the shown level` (finding 3; red with the branch, green after deletion).
- [x] `a model picked without a runtime notice still reaches the next message` (control: unchanged without a failure).
- [x] Neighbours read and covered: the full owning test file (64 tests), the runtime notice card suite, session selection sync, conversation flow integration, composer rebuild, thinking carried selection, compact dispatch, image upload feedback and failed-turn replay (164 tests together).
- [x] Live check on a Test Home (2026-12-22, commit `1a3dded8`): with a blocked notice and with a waiting notice, the next provider request named the picked model; Retry used the shown model; another conversation kept its own.

### G3 - Review rework (round 2)

- [x] Finding 1 accepted as designed: Retry sends the route shown in the composer; the contract is fixed by `the notice Retry carries the route shown after a pick` and one sentence in `docs/product/message_edit_retry_ux.md`.
- [x] Finding 2 no change: a pick without a notice also stores the last model at once, so both paths behave the same.
- [x] Finding 3 fixed by deleting the branch: `_emitCurrentState` sets the missing thinking clear flag and keeps the notice from authoritative attention (proved by the Retry test, which needs the notice after the pick).
- [x] Finding 5: the acceptance case is a table over the blocked and waiting states with the thinking level, not copies.
- [x] Latest `fix/63-failed-turn-behaviour` merged.

## Acceptance Criteria

- [x] Given a blocked or waiting runtime notice is active, when a model and thinking level are picked in the composer and a message is sent, then the outgoing request carries all three - the blocked/waiting table cases.
- [x] Given a notice is active, when another model is picked and Retry is pressed, then the retry request carries the route shown in the composer - `the notice Retry carries the route shown after a pick`.
- [x] Given a notice is active and a thinking level is shown, when the level is cleared, then the shown level is cleared too - `clearing the thinking level during a notice clears the shown level`.
- [x] Given no runtime notice, when a model is picked and a message is sent, then the outgoing request carries it as before - `a model picked without a runtime notice still reaches the next message`.
- [x] Given the live app, when the pick is made during a failure notice, then the next message runs on the new model and no other conversation's model changes - coordinator live check.

## Definition of Done

- [x] `fvm flutter analyze` clean in `client/` (22.7 s round 1; 7.5 s round 2, run together with the guards).
- [x] Focused suites green (durations in the report: owning file 9.6 s; neighbours 10.1 s + 16.9 s; guards with the analyzer 13.8 s).
- [x] Documentation updated: this task file, the stale obstacle in `docs/qa_maintenance/secrets_screen_acceptance.md`, and the notice Retry route in `docs/product/message_edit_retry_ux.md`.
- [x] Live verification (coordinator).
- [x] Task moved to `docs/plans/tasks/done/` and `docs/llms.txt` updated by the coordinator.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | 6982859f-48cb-4025-9821-1326b7d332bf/subq-savant-1.4-free (terminal) | 85.7 | 5.8 | rework round | 2 attempts; route terminal-only |
| agy | gemini-helium-medium (terminal) | 0.9 | 0.0 | - | route terminal-only |
| agy | gemini-helium-medium (terminal) | 0.4 | 0.0 | - | route terminal-only |

Estimate vs actual: time 120m vs 93.1m wall; lines 40 vs 300; weight 3 vs -; review rounds 0
