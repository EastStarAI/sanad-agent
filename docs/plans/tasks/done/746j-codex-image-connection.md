---
title: "746j: Codex image connection and generate_image"
parent_plan: docs/plans/746-models-and-providers.md
base_branch: main
merge_into: main
size: M
weight: 3
estimate_time: 5h
estimate_lines: 620
estimate_rationale: "M by one provider binding, one tool and its handler, and one trial switch; weight 3 by the single-POST and secret-header risk boundaries, below 8 because no Client, models page, OpenAI route, editing, relay, or ability declaration is touched."
---

# 746j — Codex image connection and `generate_image` (card 823, card 1)

## Goal

Add the Agent-only Codex image generation connection and the `generate_image`
tool behind an off-by-default trial switch. Without the switch and a signed-in
Codex instance nothing in the catalog changes for any user.

## Locked decisions and scope

- Trial switch `IMAGE_GENERATION_TRIAL` defaults to `false`; the switch and a
  signed-in Codex instance are both required before `generate_image` enters the
  per-turn catalog. Without them the catalog is byte-identical to today.
- Defaults are `quality: low`, `size: square`; one picture per call; no
  editing, no mask, no variations, no multi-image, no OpenAI API route.
- Codex transport posts once to
  `https://chatgpt.com/backend-api/codex/images/generations` with the exact
  Hermes/Codex request fields (`prompt`, `model: gpt-image-2`, `n: 1`,
  `quality`, `size`, `background: opaque`), 300 s read timeout, no retry, no
  redirect following. Sanad's own originator (`sanad-agent`) and user agent
  (`SanadAgent/<version>`) are used; this wire is unproven and reported so.
- `ChatGPT-Account-ID` and `x-openai-internal-codex-residency` are derived from
  the access token JWT at request time and are never stored.
- Permission is `approval: {mode: default, sensitive: true}` through
  `PermissionManager`; `full_access` skips the ask; a refusal or blank prompt
  never sends.
- The picture is stored through the existing `ToolResultMediaStore` and
  returned as a typed text then image block like `view_image`; no second store.
- Post-dispatch timeout, cancel after send, crash/restart recovery, provider
  failover and history resume never send a second POST; the end is "unknown,
  may have been generated". Post-dispatch failures are never retried.
- Not here: Client UI, models page, OpenAI API route, editing an existing
  picture, hosted relay, or declaring image_generation for users.

## Gates

### G0 — Discovery and contract

- [x] Read the image study §1, §4, §5 and the owning capability, registry,
      permission, media, and recovery owners.
- [x] Task file records the gates and locked decisions above.

### G1 — Trial switch and catalog gate

- [x] `Config.imageGenerationTrial` is an off-by-default env setting documented
      as a trial switch; `.env.example` carries it and `env_template.dart` is
      regenerated.
- [x] `generate_image` enters `LocalRuntimeCatalog` only when the trial switch
      is true and a signed-in Codex instance exists; one test proves the
      catalog payload is byte-identical to today with the default/trial off.

### G2 — Codex image binding and transport

- [x] Codex transport posts exactly one `images/generations` request with the
      exact body fields, defaults, timeouts, and one-attempt behaviour.
- [x] Token targets only `https://chatgpt.com` and is never sent after any
      redirect; account/residency identity headers are derived from the token at
      request time and never stored.
- [x] Missing or expired sign-in returns a safe re-sign-in message before any
      HTTP request, even when a refresh token exists. The binding does not
      refresh or write credentials.
- [x] HTTP 401/402/403/429 produce safe messages and no retry; broken base64,
      non-image, oversized, and empty data are rejected with typed safe errors.
- [x] Token, account id, and raw HTTP body never reach logs, errors, events,
      history, or test names.

### G3 — `generate_image` tool and handler

- [x] `generate_image` validates prompt/quality/size before asking permission;
      blank prompt and unknown args send nothing.
- [x] Default mode asks through `PermissionManager` and denial sends nothing;
      `full_access` runs without asking; one picture per call.
- [x] Success stores verified bytes through `ToolResultMediaStore` and returns
      a typed text then image block; failures return text only.
- [x] Timeout and cancel after send return "unknown, may have been generated";
      cancel-before-send and denied/blank calls send nothing.
- [x] Crash/restart recovery marks an interrupted `generate_image` unknown,
      may have been generated; the tool is not restart-replay-safe; resumed or
      failover history never re-dispatches it.

### G4 — Verification, docs, and close

- [x] Failing tests written first, then focused tests run one file at a time
      through `sanad-dev test`; `fvm dart analyze`; `sanad-dev test -- test/guards`.
- [x] Owning docs updated: `docs/technical/image_generation_runtime.md`,
      `docs/agent_engine/capability_runtime.md`,
      `docs/technical/multimodal_tool_results_and_view_image.md`, and relevant
      local contracts.
- [x] Live trial command documented for an owner-run Test Home (not run here):
      what to set, what to type in the app, facts measured (status, size,
      quality, time); wire remains unproven until that trial.
- [x] Task file moved to `docs/plans/tasks/done/` and `docs/llms.txt` updated.

## Definition of Done

- `fvm dart analyze` clean in `agent/`; focused tests and guards green through
  `sanad-dev test`.
- No live request, sign-in, or Home opened in this task; the trial is provided
  as one command for the owner.
- Local commits only, no push, no attribution lines.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---|---:|---:|---|---|

Estimate vs actual: time -; lines -; weight -; review rounds -
