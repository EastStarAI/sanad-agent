---
title: "238 (card 65) — Client error card: provider text, one hint, attempt count, action order"
description: "The composer runtime-notice card shows the received message as its main text with one localized hint derived from the reason, the retry attempt beside the countdown, Change model/provider first for an unavailable model, hides a dead Steer, and leaves legacy failed_turn rows read-only."
status: in_progress
base_branch: main
merge_into: main
size: M
weight: 3
estimate_lines: 160
estimate_time: "4h"
estimate_rationale: "M by four small Client surfaces (notice model, card, queued box, slice getter) with localization in two locales; weight 3 because a wrong Steer gate or action order misdirects recovery, and the card is the only recovery surface over the composer."
---

# 238 (card 65) — Client error card

Card 238, the Client half of card 65. Rescopes the useful parts of the 65e/65f
studies under the coordinator's decisions after the critic: no action-plan
class, no second owner of actions, no new cubit state.

## Goal

The composer runtime-notice card reads like an explanation of the failure the
user actually got: the message the Agent sent is the main text, one localized
hint interprets the reason, the automatic attempt is visible beside the
countdown, and the action that can actually fix an unavailable model comes
first. A Steer that cannot reach a live owner is not offered, and legacy
`failed_turn` rows stay read-only.

## Locked decisions and scope

From the brief (card 238) and the critic's SHRINK record:

- **D1 (card text):** the card shows `RuntimeNotice.message` as the main text
  and one localized hint line derived from the existing `reason` code. A reason
  with no hint shows none. No new wire field: card 236 makes the Agent send the
  provider's own text and adds the reason `provider_unavailable`; the hint map
  covers it.
- **D2 (attempt):** while waiting, `retry_attempt` and `retry_budget` (already on
  the wire from the Agent) render beside the countdown as `Attempt n of m`.
  They are parsed into `RuntimeNotice`; no new state is added to any cubit.
- **D3 (action order):** for an unavailable model (`reason == model_not_found`)
  the Change model/provider chip is rendered first. Retry stays visible for
  every parked failure (owner decision O3); the Agent stays the only owner of
  which actions exist, so the Client reorders and never adds, removes, or
  invents an action.
- **D4 (Steer):** the Steer action in the queued-messages box is hidden when the
  conversation is parked (`blocked`/`fatal` runtime notice) or the execution
  snapshot is `blocked`, because no live owner can accept it. "Send now" in the
  pending-steer user row is untouched: it stays for a running turn and for
  context compaction exactly as card 224 needs.
- **D5 (legacy rows):** older `failed_turn` rows are read-only and gain no
  action from this card work. The existing latest-root gate is kept and covered
  in Arabic as well as English.
- **Owner boundary:** the parking/blocking projection comes from the existing
  `runtimeNotice` and `executionSnapshot` slice fields; the Client derives only
  the Steer visibility and the chip order.

Not here: an `ErrorActionPlan` class, a second owner of actions, new state in
`ConversationInputCubit`, a provider `hint` wire field, any Agent change.

In flight elsewhere: `fix/213-selected-model-send` edits
`session_messages_cubit.dart`; `fix/619c-compaction-client` edits the tile and
state code. This task keeps its edits out of those files.

## Files

- `client/lib/features/conversations/domain/models/runtime_notice.dart`
- `client/lib/features/conversations/presentation/widgets/conversation_input/runtime_notice_card.dart`
- `client/lib/features/conversations/presentation/widgets/conversation_input/conversation_input_slices.dart`
- `client/lib/features/conversations/presentation/widgets/conversation_input/queued_messages_box.dart`
- `client/lib/features/conversations/presentation/widgets/conversation_input_panel.dart`
- `client/lib/l10n/app_en.arb`, `client/lib/l10n/app_ar.arb`
- Tests, extended in place: `client/test/features/conversations/presentation/widgets/conversation_input/runtime_notice_card_test.dart`,
  `client/test/widget/queued_messages_box_test.dart`,
  `client/test/widget/failed_turn_tile_test.dart`

## Gates

### G0 — Discovery and red tests

- [x] Re-pin the notice model, card, queued box, slice, and panel anchors on `main` (`892e1f94`).
- [x] Red widget tests: message is the main text; hint shown for a mapped reason and absent for `unknown`; `Attempt 2 of 5` beside the countdown; Change model/provider precedes Retry for `model_not_found` while Retry stays; dead Steer hidden; live Steer kept; older failed row has no action.

### G1 — Notice text, hint, and attempt

- [x] `RuntimeNotice` parses `retry_attempt`/`retry_budget` and keeps them in equality.
- [x] The card renders the received message as the main text and one localized hint from the reason map (`provider_unavailable` included); an unmapped reason renders no hint.
- [x] A waiting notice shows the attempt beside the countdown; a notice without counters is unchanged.

### G2 — Action order and owner gates

- [x] For `model_not_found`, Change model/provider renders first; Retry and Stop keep their existing presence.
- [x] `ConversationInputSlice` exposes the live-owner Steer gate from the existing parked notice and blocked snapshot; the queued box hides Steer when it is false and keeps Copy/Delete.
- [x] Older `failed_turn` rows keep no Retry/Change action; "Send now" behaviour is not touched.

### G3 — Verification and documentation

- [x] `fvm flutter analyze` clean in `client/`.
- [x] Focused suites green in English and Arabic (RTL), with durations: notice card, queued box, failed-turn tile.
- [x] Guards green: hardcoded UI strings, file size ratchet; `git diff --check` clean.
- [x] `docs/product/client_interface.md` and `docs/llms.txt` updated.
- [x] Live card check (coordinator-owned; not run by the writer).

## Acceptance Criteria

- [x] Given a notice with a provider message, when it renders, then the message is the main text and exactly one localized hint accompanies it.
- [x] Given reason `unknown`, when it renders, then no hint line appears.
- [x] Given `retry_attempt = 2` and `retry_budget = 5` on a waiting notice, when it renders, then `Attempt 2 of 5` appears beside the countdown in both locales.
- [x] Given a `model_not_found` notice with Stop, Retry, and Change provider, when it renders, then Change model/provider is the first chip and Retry is still present and dispatches.
- [x] Given a parked/blocked conversation, when queued messages render, then Steer is absent while Copy and Delete remain; given a running turn, Steer is present.
- [x] Given an older `failed_turn` row, when it renders, then no Retry or Change model/provider action exists, in Arabic as well as English.
- [x] `RuntimeNotice` remains the only notice model and no cubit gains state.

## Definition of Done

- [x] Analyzer clean and focused tests recorded with durations.
- [x] Only the affected files, the guard suites, and the analyzer were run.
- [x] Client contracts refreshed where an existing statement became stale; product doc updated.
- [x] Commits carry no attribution lines, no Arabic literals in handwritten Dart, and no absolute paths.
- [x] Local commits only; no remote push.
- [x] Gates ticked except the coordinator's live check.

## Status

G0–G2 and the automated half of G3 are complete on `fix/238-error-card`:
`fvm flutter analyze` clean; 44 focused tests green across the notice card,
queued box, slice gate, failed-turn tile and both guards (25 s test time) after
merging local `main`. The live card check passed on 2026-12-22: ten scenarios in English and Arabic. A message sent to a stopped conversation replaces the failed request, as task 674 decided. Card titles and the retry sentences the Agent writes stay English in the Arabic interface; that is a separate card.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | 411a17e1-393e-4c59-b1fa-88575db044ed/subq-savant-1.4-free (terminal) | 22.8 | 0.0 | - | route terminal-only |
| reviewer r1 [review-238-error-card] | 411a17e1-393e-4c59-b1fa-88575db044ed/deepseek-v4.1-flash (terminal) | 10.3 | 0.0 | - | route terminal-only |
| live | 6982859f-48cb-4025-9821-1326b7d332bf/subq-savant-1.4-free (terminal) | 28.5 | 0.0 | - | route terminal-only |

Estimate vs actual: time 240m vs 89.6m wall; lines 160 vs 798; weight 3 vs -; review rounds 1
