---
title: "797 (card 65) — Unavailable model: one retry, then Change model/provider first"
description: "Additive model_unavailable reason token with one automatic retry after failover and Change model/provider first (Retry kept), change_provider on overloaded, locked real bodies from study 794, Client en/ar card and compatibility tests, and superseded 460b note."
status: done
base_branch: main
merge_into: main
size: M
weight: 5
estimate_lines: 180
estimate_time: "2h"
estimate_rationale: "M across Agent classifier/ladder/copy and Client card/l10n plus tests and docs; weight 5 because both Agent and Client share the new wire reason token and compatibility matters in both directions."
---

# 797 (card 65) — Unavailable model: one retry, then Change model/provider first

## Goal

Classify `"Model is unavailable"` responses as their own additive reason token
`model_unavailable` (no new wire field, no schema change) so that after
existing failover is tried, the daemon makes one automatic retry and then parks
with the provider's words as the main text, Change model/provider first and
Retry still present. Add `change_provider` to `overloaded`, lock the four real
bodies from study 794, and reconcile `460b` and owning docs.

## Locked decisions and scope

- Additive wire token `model_unavailable` (from `RuntimeFailureReason.modelUnavailable`); no new field, no DB migration.
- Precedence: `auth`, `billing`, `content_policy_blocked`, and `context_overflow` stay ahead of `model_unavailable`; `model_not_found` stays unchanged.
- Budget: `TransientRetryLadder.budgetFor(modelUnavailable) == 1` (`modelUnavailableRetries`); failover runs first, and waking a restored wait spends the same single retry.
- `overloaded` decision includes `RuntimeNoticeAction.changeProvider`.
- Do not touch `agent/lib/engine/runtime/runner_recovery_coordinator.dart:513-514` (changed concurrently by task 796).
- Client: localized title (`Model unavailable` / Arabic), existing `runtimeHintModelUnavailable` hint, countdown `Attempt 1 of 1 (last)`, `Change model or provider` first and `Retry` kept; test unknown-token (older Client) and old-token (newer Client) compatibility.
- Docs: mark `460b` superseded (landed in 693, 694, 695, 674, card 63, and 797; waiting countdown cancel is card 254), update `docs/technical/provider_protocol.md` and `docs/llms.txt`.

## Gates

### G0 — Agent classifier, ladder, and copy
- [x] Detect `model_unavailable` in `ProviderErrorEnvelope` (`isModelUnavailable`) and `RuntimeFailureReason.classify` after auth/billing/policy/context overflow; keep `model_not_found` unchanged.
- [x] Add `modelUnavailable` decision (`waiting`, `warning`, failover, manual retry, `[stop, changeProvider, retry]`) and add `changeProvider` to `overloaded`.
- [x] Cap `modelUnavailable` at 1 retry in `TransientRetryLadder.budgetFor`; add title/message in `RecoveryNoticeCopy` and `defaultAppMessage` in `RunnerRecoveryCoordinator` (without touching lines 513-514).

### G1 — Client card and localization
- [x] Add `runtimeTitleModelUnavailable` to `client/lib/l10n/app_en.arb` and `client/lib/l10n/app_ar.arb` and run `fvm flutter gen-l10n`.
- [x] Map `model_unavailable` to title, `runtimeHintModelUnavailable`, and `providerChangeFirst` in `runtime_notice_card.dart`.

### G2 — Focused tests
- [x] Lock the four real bodies from study 794, precedence, `overloaded` `changeProvider`, `model_unavailable` wire token, and failover-then-1-retry-then-park in Agent tests.
- [x] Test Client en/ar title, hint, `Attempt 1 of 1 (last)`, button order, `overloaded` Change Provider, unknown token (older Client), and old token (newer Client).

### G3 — Documentation and landing checks
- [x] Mark `docs/plans/tasks/460b-provider-error-classification-ladder-failover.md` superseded and update `docs/technical/provider_protocol.md` and `docs/llms.txt`.
- [x] Pass analyzers, focused tests with durations, and guards in both `agent/` and `client/`.
- [x] Move this task file to `docs/plans/tasks/done/797-model-unavailable.md`, update `docs/llms.txt`, and pass `check_plan_numbers.rb` and `check_done_gates.rb main`.

## Acceptance Criteria
- [x] Given the OpenCode Go 400 `server_error` / `"Model is unavailable."` body, when classified and handled with no failover candidate, then reason is `model_unavailable`, it retries once (`retry_attempt: 1, retry_budget: 1`), then parks `blocked` with provider text primary, `change_provider` first in Client button order, and `retry` still present.
- [x] Given a failover candidate for `model_unavailable`, then failover runs before any retry wait.
- [x] Given `auth`, `billing`, `content_policy_blocked`, or `context_overflow` alongside `model_unavailable`, then those classes keep precedence; `model_not_found` stays unchanged.
- [x] Given `overloaded`, then its decision and waiting notice include `change_provider`.
- [x] Given an older Client receiving an unknown token or a newer Client receiving `provider_unavailable` for a model-unavailable body, then both render a sensible card without crashing.

## Definition of Done
- [x] `fvm dart analyze` in `agent/` and `fvm flutter analyze` in `client/` pass cleanly.
- [x] Focused tests (with durations) and `test/guards` pass in both packages.
- [x] Owning docs updated and `460b` marked superseded.
- [x] Task plan moved to `docs/plans/tasks/done/797-model-unavailable.md` and `docs/llms.txt` updated.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | gemini-helium-high (terminal) | 6.8 | 0.0 | - | route terminal-only |
| reviewer r1 [review-797-model-unavailable] | 72a58d55-61e8-427d-b780-bb1a6d9fbf11/gpt-6.2-sol (terminal) | 9.4 | 0.0 | - | route terminal-only |

Estimate vs actual: time 120m vs 17.2m wall; lines 180 vs 813; weight 5 vs -; review rounds 1
