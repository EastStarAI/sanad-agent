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

- One owner for the default: `HomeRouteSelection` in `agent/lib/core/provider_runtime/`.
  It reads the Home's saved selection (`ACTIVE_PROVIDER` plus the provider's model key or
  `LLM_MODEL`) through the existing `ProviderSelector` mapping, then the default instance's
  selected model, and otherwise reports an error. The CLI keeps no default rule of its own.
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
- [x] Add `HomeRouteSelection` (saved Home selection, then default instance's selected
      model, else a plain error) and reuse `ProviderSelector` for instance mapping.
- [x] Replace the CLI resolver's `instances.first` and first-cached-model fallbacks with it;
      `_getFirstAvailableModel` is deleted.
- [x] Share the model rule with the app owner through
      `ProviderReadinessService.selectedModelOf`, and keep the injected-client/E2E
      pass-through without guessing a row.

### G2 — Verification and documentation
- [x] `fvm dart analyze` in `agent/`: No issues found. Focused resolver suite: 18/18 passed
      (2.6 s). Affected CLI and readiness suites: only the pre-existing
      `run_command_test.dart` daemon-attach timing failure, reproduced on the clean tree.
      `agent/test/guards`: 43/43 passed (11.8 s).
- [x] Update `docs/technical/provider_protocol.md` (fail-closed routing) and the CLI route
      note; record the task in `docs/llms.txt` when moved to `done/`.

## Acceptance Criteria

- [x] Given a Home whose saved selection is provider P / model M and a default instance with a
      different or missing stored model, when `sanad run "<prompt>"` runs without route flags,
      then the dispatched turn carries P and M.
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

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---|---|---|---|
| writer | subq-savant-1.4 | | | | one writer session |

Estimate vs actual: time -; lines -; weight -; review rounds -
