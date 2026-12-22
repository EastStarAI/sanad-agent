---
title: "248 — The error card speaks the interface language"
description: "The Client renders the runtime-notice title and retry sentence from the reason and the published numbers in English and Arabic; the Agent adds the card body without its English retry sentence as an additive field."
base_branch: main
merge_into: main
size: M
weight: 3
estimate_lines: 85
estimate_time: "3h"
estimate_rationale: "M by one additive wire field threaded through the live notice, its durable row and the Client card; weight 3 because a wrong fallback repeats or hides the only recovery sentence."
---

# 248 — The error card speaks the interface language

Card 248, the Client half of parent card 65, on top of the retry ladder
(`docs/plans/tasks/done/694-retry-ladder.md`) and the error card
(`docs/plans/tasks/done/695-error-card.md`), which recorded this as "a separate
card".

## Goal

In the Arabic interface the composer error card is Arabic: its title and its
retry sentence are written by the Client from the wire `reason` and the
published numbers. The provider's own message and name stay exactly as sent.
In the English interface the same text reads as today, once. The terminal, an
old Client and saved conversations keep the Agent's English text.

## Field inventory

| Card input | Wire name | Reaches the Client? |
| --- | --- | --- |
| reason | `reason` | yes — `RuntimeNotice.fromJson` |
| attempt | `retry_attempt` | yes, on a waiting notice and on an exhausted parked one |
| budget | `retry_budget` | yes, same places |
| next time | `resume_at`, `retry_after_ms` | yes, while a resume is scheduled |

None of the four is missing. What is missing is the card **body** without the
Agent's English retry sentence: `runner_recovery_coordinator.dart` appends
`Retrying automatically in Ns (attempt A of B).` or `Automatic retry gave up
after N attempts…` to `message`, and no number can rebuild where that sentence
starts. The Client must not parse it, so the Agent has to say where the body
ends.

## Locked decisions

- The Agent adds one additive field, `provider_message`: the body it already
  built (the provider's message when it sent one, else the generic sentence),
  without the retry sentence. `message` stays byte-identical for the terminal,
  an old Client and saved conversations. When the retry sentence is not
  rebuildable from numbers (`streamStarted`), `provider_message` is the full
  message so nothing is lost.
- The field is persisted with the notice row: a restart restores the same split
  (a restored retry keeps `5 of 5` and its body).
- The Client localizes only the title and the retry sentence. The provider
  message and name are never translated.
- An unmapped or `unknown` reason keeps the Agent's title.
- An old payload has no `provider_message`: the Client renders the Agent's
  title fallback and `message` as-is, and renders no second retry sentence.
- No English sentence is parsed in the Client.
- No new conversation state, no second action owner.

## Gates

### G0 — Plan
- [x] Write and commit this task file before any code.

### G1 — Wire
- [x] Red: a waiting notice payload carries `provider_message` equal to the body while `message` keeps the retry sentence; a restored notice keeps it.
- [x] Add `providerMessage` to `RuntimeNotice`, persist it in `session_runtime_notices`, restore it, and set it in `RunnerRecoveryCoordinator`.

### G2 — Card
- [x] Red: the reason table in `en` and `ar`; an old payload; countdown, last attempt, gave-up and restored `5 of 5` in both locales.
- [x] Localize the title from `reason` + provider name, render `provider_message ?? message`, and build the retry sentence from `retry_attempt`/`retry_budget`/`resume_at` with ICU plurals in the ARB files.

### G3 — Verification and delivery
- [x] Affected tests and `fvm dart analyze` / `fvm flutter analyze` with durations.
- [x] `client/lib/features/conversations/presentation/AGENTS.md` and `docs/technical/agent_runtime.md` corrected; task file kept active for the coordinator's landing; local commit only.

## Acceptance criteria

- [x] Arabic: every card string is Arabic except the provider's message and name.
- [x] English: the retry sentence appears once.
- [x] `unknown`/unmapped reason keeps the Agent's title; an old payload shows its text as-is.
- [x] Countdown, last attempt, gave-up and restored `5 of 5` have en and ar forms with correct Arabic plurals.

## Definition of Done

- [x] Analyzers clean; focused tests recorded with durations.
- [x] Owning document updated.
- [x] Commit author `Sanad Agent <sanad-agent@eaststarai.com>`, no attribution lines, no push.

## Verification

- `fvm dart analyze` (agent): clean, 10.0 s.
- `fvm flutter analyze` (client): clean, 4.5 s.
- Agent: `runtime_recovery_service_test` + `runner_recovery_coordinator_test` 78 tests, 48.3 s; schema snapshot + notice projection 17 tests, 1.9 s; `test/guards` 43 tests, 12.6 s.
- Client: notice card 23 tests, 4.8 s; ARB parity 10 tests, 3.2 s; `test/guards` 24 tests, 3.7 s.
- Net production lines: 84 (ceiling 90), ARB entries excluded.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | 6982859f-48cb-4025-9821-1326b7d332bf/subq-savant-1.4-free (terminal) | 33.6 | 10.3 | seat wait | route terminal-only |
| reviewer r1 [review-248-error-card-arabic] | 411a17e1-393e-4c59-b1fa-88575db044ed/deepseek-v4.1-flash (terminal) | 7.2 | 12.5 | seat wait | route terminal-only |

Estimate vs actual: time 180m vs 63.9m wall; lines 85 vs 749; weight 3 vs -; review rounds 1
