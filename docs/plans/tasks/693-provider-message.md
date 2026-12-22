---
title: "693 (card 236) — Provider message at a failure"
description: "Envelope-first provider failure classification with the provider's own message as the notice body, the providerUnavailable reason, class-aligned failover before parking, and the snake_case change_provider projection fix."
status: in_progress
current_gate: G0
base_branch: main
merge_into: main
size: M
weight: 5
estimate_lines: 160
estimate_time: "2h"
estimate_rationale: "M by one pure parser plus one classifier decision table and copy; weight 5 because a wrong classification routes auth or billing failures into automatic retries."
---

# 693 (card 236) — Provider message at a failure

Card 236, part of card 65, Agent scope. The old branch
`fix/460b-provider-error-ladder` proved this shape; this task carries only the
classification/copy part onto current `main` and leaves the retry ladder (237)
and the Client (238) to their own cards.

## Goal

A provider failure is classified from the provider's own error body before the
HTTP status code, the notice body is that provider message, and transient
provider-side failures become `providerUnavailable` and stay eligible for
failover before the turn parks.

## Scope

Production files:

- `agent/lib/core/provider_runtime/provider_error_envelope.dart` (new, pure parser)
- `agent/lib/core/provider_runtime/runtime_failure_reason.dart`
- `agent/lib/core/provider_runtime/recovery_notice_copy.dart`
- `agent/lib/engine/runtime/runner_recovery_coordinator.dart` (copy and the failover gate only)
- `agent/lib/interfaces/platforms/sanad_gateway/handlers/support/session_runtime_projection.dart` (one action token, only with a failing test)

Tests: extend `agent/test/core/provider_runtime/runtime_failure_reason_test.dart`
and `agent/test/engine/runtime/runner_recovery_coordinator_test.dart`; a
projection test is added only because no existing test covers that projection.

## Locked decisions

- Retry is always offered while parked; no new `failed_turn` row; no database
  column; no descriptor object; no data-object split; no action plan in the
  Client.
- No hint field on the wire: the Client derives its one hint line from the
  reason (card 238).
- Precedence stays: auth, billing, content policy, context overflow and true
  model-not-found are decided before the transient envelope (`401 + server_error`
  stays `auth`).
- Failover set: `overloaded`, `timeout`, `networkError`, `providerUnavailable`,
  `invalidRequest`. Keep billing, rate limits and `modelNotFound` as today.
  Deny auth, TLS, context overflow/payload too large, policy, local/tool runtime
  and storage full. Bounded once per failed instance per turn, before stream
  start, same model id.
- The envelope parser is pure (no DI, network or platform imports), uses the
  existing secrets redactor, accepts only a nonblank string message as copy,
  never serializes maps or lists, and bounds copy to 2000 characters.
- Coordination: `fix/212-promote-after-wait` is in flight in shared runtime
  files; keep edits small there and merge the latest local `main` before the
  final verification.

## Anchors (re-pinned on main f4b1c70d)

| Area | Anchor | Current behavior |
|---|---|---|
| Failure enum and decisions | `agent/lib/core/provider_runtime/runtime_failure_reason.dart:11`, `:31` | No `providerUnavailable`; `overloaded`, timeout/network and `invalidRequest` deny failover. |
| Classifier | `runtime_failure_reason.dart:202` | Status code first; bare 5xx falls to `unknown`; no envelope. |
| Copy | `agent/lib/core/provider_runtime/recovery_notice_copy.dart` | `title`/`message` per reason; no hint owner. |
| Notice body | `agent/lib/engine/runtime/runner_recovery_coordinator.dart:196`, `:220` | `defaultAppMessage` first, then `Provider response: <raw>`. |
| Failover gate | `runner_recovery_coordinator.dart:607` | `decision.allowAutoFailover`, before retry and park. |
| Projection actions | `agent/lib/interfaces/platforms/sanad_gateway/handlers/support/session_runtime_projection.dart:130` | Emits camelCase `changeProvider` while the Client reads `change_provider`. |

## Gates

### G0 — Discovery and red tests

- [x] Re-pin every anchor on current `main`; record drift (none: the anchors above are on f4b1c70d).
- [ ] Red tests first in the owning test files: the exact 400 body from the card, bare 500/502/503, no-status, an in-stream HTTP 200 structured body, model-unavailable vs model-not-found, `401 + server_error` precedence, and the decision/failover table.
- [ ] Red envelope cases with realistic bodies: OpenAI-compatible, Anthropic and Gemini errors, a non-JSON body, an empty body, and a body containing a key-like secret (assert redacted, bounded copy).

### G1 — Envelope and classifier

- [ ] Add `ProviderErrorEnvelope` (pure; parses `{error:{type,code,message}}`, a string `error`, and a top-level `message`; exposes the redacted bounded message and the transient flavor).
- [ ] Add `providerUnavailable` to the enum and every exhaustive switch: waiting/warning, automatic retry true, auto failover true, manual retry true, actions `stop, retry, change_provider`.
- [ ] Consult the envelope in the 400, 5xx and no-status arms before their generic returns; keep the precedence above; a bare 5xx returns `providerUnavailable` in one arm.
- [ ] Apply the failover set to the decision table (and therefore the coordinator gate at `runner_recovery_coordinator.dart:607`).

### G2 — Provider-primary copy

- [ ] `buildNoticeMessage`: the sanitized provider message is the notice text; the generic app sentence is used only when the provider sent none; no `Provider response:` suffix.
- [ ] Keep the closed-usage-window honest copy for a billing envelope with no trusted reset.
- [ ] Add `providerUnavailable` to the copy switches; no hint field on the wire.

### G3 — Projection action token

- [ ] Show the camelCase `changeProvider` defect with a failing test; if the test fails for the expected reason, change it to the snake_case `change_provider`, else record why it is not a defect and leave the file.

### G4 — Verification and closure

- [ ] `fvm dart analyze` clean in `agent/`; focused suites green; file-size ratchet green; `git diff --check` clean.
- [ ] Update the owning contracts and the provider document (`docs/technical/provider_protocol.md`) for the envelope classification, `provider_unavailable`, provider-primary copy and the failover set.
- [ ] Merge the latest local `main`, rerun the focused tests, tick the gates, move this file to `docs/plans/tasks/done/`, update `docs/llms.txt`, and run `LC_ALL=en_US.UTF-8 ruby scripts/ci/check_done_gates.rb main`.

## Acceptance criteria

- [ ] The card's exact error body classifies as `providerUnavailable`, while auth, billing, policy, overflow and model-not-found keep precedence.
- [ ] The notice body is the bounded, redacted provider message with no generic sentence before it; the generic sentence appears only when the provider sent no message.
- [ ] Failover runs only for the allowed classes, once per failed instance per turn, before stream start, with the same model id.
- [ ] A persisted notice projected to a Client carries `change_provider`, not `changeProvider`.

## Definition of Done

- [ ] `fvm dart analyze` clean in `agent/`.
- [ ] Focused tests pass with recorded durations; ratchet guard green; no allowlist increase.
- [ ] Owning `AGENTS.md` contracts and `docs/technical/provider_protocol.md` updated in the same change.
- [ ] Commit author is `Sanad Agent <sanad-agent@eaststarai.com>`; no attribution trailers, absolute paths or secrets.
- [ ] Plan checkboxes ticked and the plan moved to `docs/plans/tasks/done/` with its `docs/llms.txt` entry.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---|---|---|---|

Estimate vs actual: time -; lines -; weight -; review rounds -
