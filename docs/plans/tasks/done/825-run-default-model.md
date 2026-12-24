---
title: "CLI one-shot honors the Home's selected route"
description: "Stop `sanad run` from guessing a provider or model: when no --provider/--model is passed it uses the Home's saved selection, then the same fail-closed default the app's new conversation reads, and errors plainly when neither exists."
status: in_progress
base_branch: main
merge_into: main
size: M
weight: 3
estimate_lines: 200
estimate_time: "2h"
estimate_rationale: "M: one core selection owner, one CLI resolver call site, focused resolver tests and two documentation pages. Weight 3 because a wrong implicit route silently bills another model, but there is no concurrency, migration or destructive-data surface."
---

# 825 — CLI one-shot honors the Home's selected route (card 504)

## Goal

`sanad run` without `--provider`/`--model` dispatches the route a new conversation in the app
would use: the Home's saved provider/model selection, else the default provider instance's
selected model. It never falls back to the first provider row or the first cached model. With
no selection and no safe default it fails with a plain error instead of guessing. Explicit
`--provider`/`--model` still win per dimension.

## Current-State Triage

- Seen 2026-12-24 in a separate Sanad Home: `sanad run` without a model option dispatched
  `deepseek-v4-flash-vision-exp`, not the model selected in that Home; the provider answered
  HTTP 400.
- The choice is made by the CLI: `ModelProviderResolver.resolve`
  (`agent/lib/cli/models/model_provider_resolver.dart`) selects
  `instances.firstWhere(isDefault, orElse: instances.first)` and then
  `targetProvider.defaultModel ?? _getFirstAvailableModel(...)`. When the instance has no
  stored default model it takes the **first entry of the cached model list**.
- The Agent's session creation (`AgentRuntimeService.resolveSignature`) and the app's new
  conversation (`ProviderReadinessService` via `provider_readiness_result`) both use the
  default instance only and its selected model, and fail closed otherwise. The CLI is the
  only surface with the extra guess.

## Locked Decisions and Scope

- One owner for the default: `ProviderReadinessService.routeFor` (reached through
  `newConversationRoute`) in `agent/lib/core/provider_runtime/` returns the default
  instance, its selected model, and the route-default thinking level; app-facing
  `setupStatus` and the CLI both read it. `.env` is not a default source (round 2 removed
  the first selector that preferred it). The CLI keeps no default rule of its own.
- An explicit `--provider`/`--model` keeps today's validation and wins per dimension.
- No silent switch: a saved selection naming an unconfigured provider is an error naming it.
- Thinking mode is unchanged: no CLI flag keeps the route's own default descriptor, the same
  one an untouched app conversation reads; an explicit `--thinking-mode` still wins.
- Out of scope: client-side last-used preferences, readiness credential gating, provider
  failover, and any live runtime or Home action.

## Gates

### G0 — Discovery and failing test
- [x] Locate the current rule and name it in one line (CLI resolver, first cached entry).
- [x] Add resolver tests: Home selection wins over instance default and cached list; no
      selection and no default model errors; no default instance errors; explicit flags win.
      Pre-fix run: 5 failed, 13 passed (the two named in the bounded output were the Home
      selection and the missing-default-model cases).

### G1 — One owner
- [x] One owner: `ProviderReadinessService.routeFor` returns the default instance, its
      selected model, and the route-default thinking level; `setupStatus` reads the same
      function for the app's provider/model answer, and the CLI reads it with the thinking
      resolver so the dispatched turn carries that level. The first selector
      (`HomeRouteSelection`) was removed in round 2 because it preferred `.env` over the
      database readiness uses.
- [x] Replace the CLI resolver's `instances.first` and first-cached-model fallbacks with it;
      `_getFirstAvailableModel` is deleted.
- [x] Resolve `--provider` and `--model` independently (a lone flag wins, the other
      dimension comes from the owner), and keep the `default/default` pass-through only
      for injected test paths.

### G2 — Verification and documentation
- [x] `fvm dart analyze` in `agent/`: No issues found. Round 3: resolver + readiness
      29/29 (2.6 s); affected suites 60/60 across models_command, repl_session and the
      readiness phase baseline (5.6 s); full `run_command_test` 44 passed with only the
      known exit-78 daemon-attach case failing (17.9 s); `agent/test/guards` 43/43
      (11.5 s); both ruby checks exit 0.
- [x] Update `docs/technical/provider_protocol.md` (fail-closed routing) and the CLI route
      note; record the task in `docs/llms.txt` when moved to `done/`.

## Acceptance Criteria

- [x] Given a Home whose `.env` names provider A / model X and whose default instance is B / Y,
      when `sanad run "<prompt>"` runs without route flags, then the dispatched turn carries B
      and Y (and the route-default thinking), matching what app-facing readiness reports for
      provider and model, never A or X.
- [x] Given no saved selection and no selected model on the default instance, then the run
      exits non-zero with a plain message and no turn is dispatched.
- [x] Given no default instance, then the run never dispatches the first configured instance.
- [x] Given `--model` or `--provider`, then the explicit value wins for that dimension.
- [x] Automated coverage proves each bullet; analyzer and guards are clean.

## Definition of Done

- [x] Focused tests through `sanad-dev test` with `TMPDIR=/Volumes/Storage/development/.tmp-tests`.
- [x] `fvm dart analyze` clean; `agent/test/guards` green.
- [x] Owning documentation updated in the same commit.
- [x] Plan numbers and done gates checks pass; task moved to `docs/plans/tasks/done/`.
- [x] Commit locally only: no push, no PR, no tracker, no attribution lines.
- [x] 837 follow-up: attached-run fixtures seed one configured provider/model through `agent/tool/configured_route_home.dart`, so an empty Home no longer fails them for the wrong reason.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | 411a17e1-393e-4c59-b1fa-88575db044ed/subq-savant-1.4 (terminal) | 36.7 | 9.2 | rework round | 3 attempts; route terminal-only; rework round 9.2m |
| reviewer r1 [review-825-run-default-model] | 72a58d55-61e8-427d-b780-bb1a6d9fbf11/gpt-6.2-sol (terminal) | 3.5 | 0.0 | - | route terminal-only |
| reviewer r1 [review-825-run-default-model-r2] | 72a58d55-61e8-427d-b780-bb1a6d9fbf11/gpt-6.2-sol (terminal) | 3.2 | 0.0 | - | route terminal-only |
| reviewer r1 [review-825-run-default-model-r3] | 72a58d55-61e8-427d-b780-bb1a6d9fbf11/gpt-6.2-sol (terminal) | 4.2 | 0.0 | - | route terminal-only |

Estimate vs actual: time 120m vs 51.1m wall; lines 200 vs 749; weight 3 vs -; review rounds 3
