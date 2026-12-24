---
title: "460b — Provider error classification, transient ladder, failover, and client-owned actions"
description: "Plan 460b: envelope-aware provider error classification with provider-primary copy, a bounded 5-cycle transient retry ladder with visible countdown cancelled by a new message, failover for transient and format classes, additive notice descriptor/schema fields, and Client-owned error actions with dead Steer hidden."
status: superseded
current_gate: superseded
depends_on: [460a]
---

# 460b — Provider error classification, transient ladder, failover, and client-owned actions

> **Superseded.** Do not execute this plan or revive the old `fix/460b-provider-error-ladder` branch. Its scope landed on `main` across smaller tasks: envelope-first classification, provider-primary copy, `provider_unavailable`, and class-aligned failover landed in [693](done/693-provider-message.md); the 5-rung 15/30/60/60/60 retry ladder and restart continuation landed in [694](done/694-retry-ladder.md); the Client error card (provider text primary, one localized hint, attempt counter, button order, dead Steer hidden) landed in [695](done/695-error-card.md); parking provider failures instead of closing them landed in [674](done/674-failed-turn-behaviour.md) (card 63); and the remaining `model_unavailable` one-retry flavor plus `overloaded` Change provider action landed in [797](done/797-model-unavailable.md). The one unshipped item — cancelling an active automatic-retry countdown when a new message arrives — is tracked separately under **card 254**.

## Goal

Provider failures are classified from the structured error envelope rather than status alone; the card body is the provider's message with classification contributing only a short hint; transient failures retry on a bounded 15/30/60/60/60-second ladder with a visible countdown that a new message cancels; transient and format failures may fail over before closing; notice descriptors are durable and additive; and the Client owns the error button plan keyed by `(reason, retryable)` while keeping the daemon `actions[]` compatibility shim for one release.

Merge target: main

Reason: per D8, 460b is the second behavior task and ships as its own PR to `main` after Plan 566 and 460a (fixed order 566 → 460a → 460b). It consumes 460a's `failed_turn` closure and descriptor fields but does not rewrite admission or closure, so a separate PR keeps review and rollback aligned to the two owner-approved tasks. It rebases on `main` after 460a merges.

## Baseline and anchors

Anchors below were verified on `main` `65283539`. Plan 566 implementation is in flight and 460a changes the same runtime files; **G0 must re-pin every anchor on then-current `main` after 460a merges** and record drift in this plan before editing.

| Area | Current anchor | Behavior |
|---|---|---|
| Error classification | `agent/lib/core/provider_runtime/runtime_failure_reason.dart:30-200` (decisions), `:202-231` (400 arm), `:253-305` (5xx arms), `:308-390` (no-status arm), `:441-448` (`_isModelNotFoundBody`) | Envelope-blind classifier; 400 returns `invalidRequest` at `:231`; `_isModelNotFoundBody` does not match "Model is unavailable". |
| Decision fields | `runtime_failure_reason.dart:30-200` | `noticeStatus`, `severity`, `retryable` (automatic), `allowAutoFailover`, `allowManualRetry`, `uiActions`; `overloaded` and timeout/network deny failover; `invalidRequest` non-retryable and no failover. |
| Structured error preservation | `agent/lib/engine/adapters/base_openai_adapter.dart:720-747` | In-stream HTTP 200 `{error:{type,code,message}}` forwarded as `LlmHttpException`; no adapter change needed. |
| Retry budget / copy | `agent/lib/engine/runtime/runner_recovery_coordinator.dart:114-146`, `:141`, `:193-247`, `:517-712` | Per-reason budget table, `buildNoticeMessage` (raw `Provider response:` suffix at `:202`), failover before retry/terminal (`:517`), waiting retry wait (`:601-673`), terminal branch (`:686-712`, replaced by 460a). |
| Notice model and payload | `agent/lib/core/provider_runtime/runtime_notice.dart:30-140` | No `retryable`/provider-message/hint/model/cycle fields; serializes actions snake_case. |
| Recovery service | `agent/lib/core/provider_runtime/runtime_recovery_service.dart:148-249`, `:390-507`, `:661-675`, `:757-848` | Waiting restore, notice persistence, copy defaults, and `_normalizeActions`. |
| Notice schema | `agent/lib/evolution/db/schema/runtime_work_schema.dart:85-115`; `agent/lib/evolution/db/runtime/runtime_notice_repository.dart`; `agent/lib/evolution/db/persisted_runtime_state_repository.dart:751-833` | `session_runtime_notices` has no descriptor columns. |
| Hydrated notice actions | `agent/lib/interfaces/platforms/sanad_gateway/handlers/session_query_handler.dart:933-967` | Widens hydrated actions with camelCase `changeProvider` and unconditional `retry` (`:960-967`). |
| Restorer actions | `agent/lib/interfaces/runtime/session_recovery_restorer.dart:916-936` | Synthesizes blocked notice with `actions: ['stop','retry','changeProvider']` (`:935`). |
| Admission and stop | `agent/lib/interfaces/runtime/session_run_orchestrator.dart` (post-460a, ≤1547); `session_input_classifier.dart:48-108`; `session_stop_coordinator.dart` (566 parameterized path) | New messages behind waiting/blocked work queue or resume via notice logic; 460a deletes the terminal-failure notice-gated block. |
| Failed-turn closure | 460a outputs (`failed_turn_closer.dart`, `terminal_failure_record.dart`, `failed_turn_commit_repository.dart`) | 460b extends descriptor fields/copy and does not alter closure ownership. |
| Client notice model | `client/lib/features/conversations/domain/models/runtime_notice.dart:39-56` | Parses `title`, `message`, `reason`, `actions`, retry attempt/budget; no descriptor fields or defensive token normalization. |
| Client notice card | `client/lib/features/conversations/presentation/widgets/conversation_input/runtime_notice_card.dart:1-261` | Matches snake_case actions at `:185-200`; renders daemon title/message and timers. |
| Client composer wiring | `client/lib/features/conversations/presentation/widgets/conversation_input/conversation_input_composer.dart:94-108`, `:161`, `:190-...` | Matches snake_case at `:161`; opens provider/model actions from notice actions. |
| Queued Steer | `client/lib/features/conversations/presentation/widgets/conversation_input/queued_messages_box.dart:105-118`; `conversation_input_panel.dart:752-775`; `conversation_input_slices.dart:96-158` | Steer button always shown/enabled while parked; must hide/disable without a live owner. |
| Recovery commands | `client/lib/features/conversations/data/transport/conversation_commands.dart:474-512`; `client/lib/features/conversations/presentation/bloc/session_intervention_coordinator.dart:383-430` | `session.runtime_retry` / `session.runtime_continue_with_provider`; keep for waiting/ambiguous blocked only. |
| CLI recovery projection | `agent/lib/interfaces/runtime/session_recovery_restorer.dart:916-936`; CLI notice/retry tests | Copy and `retry_budget`/`retry_attempt` consumers. |
| Docs anchors | `docs/technical/provider_protocol.md:780-786`, `:874-...`, `:897-...`; `docs/technical/communication_protocols.md:507-527`, `:641`, `:913-953`; `docs/technical/agent_database_schema.md:597-624`, `:992`; `docs/technical/agent_interface_runtime.md:206-208`, `:250-258` | Notice schema/actions, error classification, failover, history widening, refused/blocked sends, and DB columns to update. |

## Locked decisions and closed clarifications

All parent decisions D1–D10 apply across the two tasks; those owned or consumed by 460b are marked. Clarifications are the closed STUDY §6 defaults recorded on Issue #460.

- **D1=A and D2–D3:** inherited from 460a — provider failures close the turn; `blocked` only for ambiguous state/interactive waits; durable display-only `failed_turn` row.
- **D4:** bounded transient ladder — 5 cycles at 15/30/60/60/60 seconds, visible countdown, cancelled by a new message.
- **D5:** failover before closing for transient and format classes, bounded once per failed instance per turn.
- **D6:** Client-owned button plan keyed by `(reason, retryable)`; daemon `actions[]` stays one release as a snake_case, decision-filtered compatibility shim.
- **D7 and D8:** Retry is a new turn via replay; 460b lands after 460a, both to `main`.
- **D9:** provider message always primary on the card; classification contributes only a one-line hint.
- **D10:** bounded retries, then a card whose primary action is Change model / Change provider for the model-unavailable case.

| # | Closed clarification (default) | 460b application |
|---|---|---|
| 1 | Additive `failed_turn` history/live type; old Clients ignore unknown type and remain unstuck; no terminal runtime notice. | Reuse 460a's type; upgrade its descriptor fields and copy; never move closed-turn errors into notices. |
| 2 | Failed row is display-only and stripped from provider/compaction/terminal/fork/search surfaces; soft rewind supersedes it. | Keep 460a's predicate; any new descriptor fields preserve the strip. |
| 3 | Deterministic non-provider failures close with `failed_turn`; `blocked` stays only for ambiguous checkpoints/interactive waits. | Ensure new `waiting` ladder notices are interactive waits; terminal classes still close via 460a. |
| 4 | Retry renders only for the latest failed turn whose root is latest; older cards read-only; daemon returns `not_latest_turn`. | Error action plan includes the latest-root condition for failed-turn cards. |
| 5 | Change model/provider selection updates route and immediately re-runs the failed prompt as a new turn via `session.turn_replay` with selected ids; cancel changes nothing. | Reuse 460a's shared helper in the notice card and tile. |
| 6 | Task 1 leaves waiting turns queued behind; Task 2 makes a normal `auto` send cancel the wait/active turn (active-turn-only interrupt, no draft recovery, no `failed_turn` row) and start a new turn immediately; explicit `queue` still queues; reuse 566's parameterized stop. | Implement admission cancellation of waiting retry/ladder turns using 566's stop path. |
| 7 | Ladder delays `15, 30, 60, 60, 60` seconds, cap 60. | Implement in the ladder policy. |
| 8 | Explicit model-unavailable failure gets at most 1 automatic retry (2 total attempts) after failover candidates are exhausted, then closes with primary Change model/provider; ordinary transients get the full 5-cycle ladder; encode a model-unavailable flavor and `exhausted`. | Implement envelope flavor + bounded model-unavailable retry + `exhausted` plan input. |
| 9 | Ladder applies to `overloaded`, `providerUnavailable`, `timeout`, `networkError`; rate limits keep reset/cooldown waits; deterministic classes do not ladder; persist cycle counters in work-item `continuation_metadata` and mirror into additive notice columns; a new message resets the turn. | Implement ladder policy, durable counters, and restart continuation. |
| 10 | Additive payload fields `retryable`, `provider_message`, `hint`, `model`, `exhausted`, `retry_cycle`, `retry_cycle_limit`; field-presence fallback to `actions[]` (no new capability constant); shim remains one release, snake_case, decision-filtered; Client localizes known-reason hints and falls back to daemon `hint`; daemon still ships English `hint` for CLI/old Clients. | Implement fields, hydration, plan, localized hints, and shim filtering. |
| 11 | Failover allowed for `overloaded`, `timeout`, `networkError`, `providerUnavailable`, `invalidRequest`; keep `billing`, rate-limit, `modelNotFound`; deny auth, TLS, context overflow/payload too large, policy, local/tool runtime, storage full; once per failed instance per turn, before stream start, same model id only. | Update decision table/eligibility; preserve bounds and stream-start check. |
| 12 | Canonical `failed_turn` live event is terminal for CLI (exit 1 with provider-primary reason line; `session show` surfaces it); `session retry` only for waiting/ambiguous blocked; clients retry via replay; CLI replay follow-up. | Update CLI/card copy to provider-primary and hint; no new CLI replay command. |
| 13 | Cancelling a waiting retry with a new message closes the abandoned turn quietly like Stop with no `failed_turn` row; prior rows stay visible. | Implement in the new-message cancel path. |

Out of scope for 460b:

- No admission/close-turn rewrite, work-item terminalization changes, `failed_turn` row creation, or steer/queue promotion changes (460a/566 own these).
- No provider-native steering injection, send-now command, receipt, or pending-steer schema work.
- No new capability constant; field presence is the compatibility signal.
- No live model calls in automated tests; no secrets in logs, wire payloads, or docs.
- No observation of or changes to runtimes, Test Homes, or provider credentials during plan review.

## Ownership boundaries versus Plan 566 and 460a

460b must not touch:

- Plan 566's pending-steer commands/events/capabilities/routing, pending-steer tables/receipts, post-tool steer delivery, queue/steer FIFO or send-now promotion, `pending_steer_projection.dart`, or pending-steer row layout; only hide/disable dead Steer in `queued_messages_box.dart` using existing live-owner state.
- Plan 566's stop-path implementation; reuse its active-turn-only parameterized interrupt for cancelling a waiting retry/ladder turn. Do not duplicate stop logic in a new coordinator.
- 460a's `RuntimeTurnFailed` closure ownership, `FailedTurnCloser` transaction sequence, work-item terminalization, `failed_turn` row creation/strip predicate, or replay Retry semantics.
- Capability files (`capabilities.dart`, `capabilities_loader.dart`, bridge/platform routing) to avoid a second conflict with 566 G1; descriptor field presence drives the fallback.
- Admission rules unrelated to cancelling a waiting retry notice; explicit queue and steer-only rules stay as merged from 566/460a.

Shared files with 566/460a (`session_run_orchestrator.dart`, `session_input_classifier.dart`, `session_stop_coordinator.dart` call sites, runtime notice/schema/repositories, client conversation card/composer/queued/panel files, `app_en/ar.arb`, `communication_protocols.md`, `agent_interface_runtime.md`, `agent_database_schema.md`, QA matrices, `docs/llms.txt`) are edited only after those merge and only in 460b's listed files. 460b must not grow the allowlisted Agent/Client files listed in the gates below.

## Wire and schema contract (additive)

- **New reason `providerUnavailable`** (wire `provider_unavailable`): `waiting`/`warning`, automatic retry `true`, `allowAutoFailover: true`, `allowManualRetry: true`, `uiActions: [stop, retry, changeProvider]`. It is added to `RuntimeFailureReason` and every exhaustive switch.
- **Envelope-aware classification:** parse JSON error bodies before status arms; recognize `error.type` values such as `server_error`, `internal_error`, `upstream_error` and provider messages ("upstream request failed", "model is unavailable", "temporarily unavailable", "service unavailable"). In 400/5xx/no-status arms these map to `providerUnavailable`; bare HTTP 500/502/503 map to `providerUnavailable` instead of `unknown`. Auth/billing/content-policy/context-overflow precedence stays intact (e.g., 401 + `server_error` remains `auth`). Mark the model-unavailable flavor in the parsed envelope so Clarification 8 can cap its retries; no adapter change is needed because `base_openai_adapter.dart:720-747` already forwards the structured body.
- **Provider-primary copy (D9):** parse structured `{error:{type,code,message}}` into a bounded, redacted provider message. Card/row body is the provider message (`provider_message` primary); classification adds a one-line localized hint (`hint`); raw unparsable text is trimmed, redacted, bounded, and never shown as JSON when a message field exists. Stop appending the generic `Provider response:` suffix to the primary card body; keep English `hint` in the daemon payload for CLI/old Clients.
- **Additive failure/notice descriptor fields:** `retryable` (wire manual-retry permission from `FailureDecision.allowManualRetry`, so the Client plan never shows Retry when false and TLS/unknown manual retries are preserved), `provider_message` (string, primary), `hint` (string), `model` (string?), `exhausted` (bool?), `retry_cycle` (int?), `retry_cycle_limit` (int?). Keep retry-attempt/budget fields for existing waiting-notice consumers. `actions[]` remains one release: snake_case tokens, filtered by decision (`stop` only while a live/waiting turn can be stopped; `retry` only when `retryable`; `change_provider`/`open_provider_settings` per decision; no unknown token).
- **Schema migration (additive, after 566's migration):** append nullable columns to `session_runtime_notices`: `retryable INTEGER`, `provider_message TEXT`, `hint TEXT`, `model TEXT`, `exhausted INTEGER`, `retry_cycle INTEGER`, `retry_cycle_limit INTEGER`. Update `RuntimeNoticeRepository` and `PersistedRuntimeNotice`/`PersistedRuntimeStateRepository` read/write paths; keep migration statement order deterministic; regenerate all four `agent/test/evolution/fixtures/agent_state/*.schema.txt` snapshots with `SANAD_UPDATE_AGENT_STATE_SCHEMA_SNAPSHOT=1`; update `docs/technical/agent_database_schema.md` §5.3. No backfill: legacy rows read as unknown/legacy and old Clients ignore additive fields.
- **Ladder durability:** authoritative cycle counter lives in the owned work item's `continuation_metadata` (no new table); `retry_cycle`/`retry_cycle_limit` mirror it into the notice row for self-describing restore/UI. Restart reads the work-item counter and reconciles the restored `waiting` notice; a new user message starts a new turn and resets counters.
- **Compatibility:** old Clients render daemon `title`/`message` and ignore additive fields; new Clients detect descriptor capability by field presence (`retryable` present) and fall back to normalized `actions[]` when absent. Hydrated notices return stored snake_case, decision-filtered `actions[]` (never camelCase widening).

## Event order

- **Scheduled retry/ladder:** failure → parse/classify → failover attempt if eligible, before stream start, once per failed instance per turn, same exact model id → if scheduled, publish `session.runtime_notice` `waiting` carrying provider-primary message, hint, countdown (`resume_at`), retry attempt/budget, `retry_cycle`/`retry_cycle_limit`, and filtered actions → timer expiry or abort → `resuming` notice → provider attempt.
- **Exhausted or terminal class:** follow 460a's closure order exactly: atomic commit → `session.runtime_notice_cleared` → idle snapshot → canonical `failed_turn` row (with provider-primary descriptor and `exhausted`) → FIFO drain. No `final_answer` and no retained notice.
- **New message during a waiting retry/ladder:** authoritative active-turn-only interrupt (reusing 566's parameterized stop; `stopped` ack with cancelled `user_stop` tool terminals, no draft recovery) → notice clear → canonical user acceptance/new-turn admission. The abandoned turn leaves no `failed_turn` row; prior rows stay visible. Explicit `queue` intent continues to queue behind.
- **Ambiguous blocked notice:** remains resumable via `session.runtime_retry`/`session.runtime_continue_with_provider`; hydrated actions are snake_case and decision-filtered; Retry is `not_latest_turn`-independent because the root is still the active thread.
- **Startup/hydration:** restored `waiting` notice returns identical descriptor fields; startup orphan-notice reconciliation still deletes notices without an active owner; closed turns never depend on a notice row.

## Execution gates

### G0 — Plan intake and anchor re-pin

- [ ] This docs-only PR merges with both 460 plan files and `docs/llms.txt` entries; issue #460 is referenced without a closing keyword.
- [ ] Confirm Plan 566 and 460a are merged on `main`; rebase and re-pin every anchor above on then-current `main`; record drift before G1.
- [ ] Confirm the 460b file list and ratchet caps still match `main`; update the plan if 460a/566 consolidated or split any listed file.

### G1 — Envelope-aware classification and provider-primary copy

**File caps:** `runtime_failure_reason.dart` (**≤1000**), new envelope parser (**new file**), `runtime_notice.dart` (**≤1000**), `runner_recovery_coordinator.dart` (**≤1000**), `runtime_recovery_service.dart` (**≤1000**). `base_openai_adapter.dart` is allowlisted at 1515 and must not grow; no adapter edit is planned.

- [ ] Add `agent/lib/core/provider_runtime/provider_error_envelope.dart`: pure JSON envelope parser (`error.type`, `error.code`, `error.message`), bounded/readable message extraction, secret redaction, and model-unavailable flavor detection. No DI, network, or platform imports.
- [ ] Update `agent/lib/core/provider_runtime/runtime_failure_reason.dart`: add `providerUnavailable` enum/decision; update 400, 500/502/503, and no-status arms to consult the envelope first and map transient types/messages accordingly; keep auth/billing/policy/overflow/model-not-found precedence; extend `_isModelNotFoundBody` only for true not-found/unknown/invalid model (not "Model is unavailable"); implement Clarification 11 failover set; keep deterministic classes off the ladder.
- [ ] Update `agent/lib/core/provider_runtime/runtime_notice.dart` to serialize additive descriptor fields (`retryable` from `allowManualRetry`, `provider_message`, `hint`, `model`, `exhausted`, `retry_cycle`, `retry_cycle_limit`) while preserving existing retry attempt/budget fields and snake_case `actions`.
- [ ] Update `agent/lib/engine/runtime/runner_recovery_coordinator.dart` provider-primary message/hint construction (`:193-247`), record descriptor composition, and failover/retry/terminal routing without duplicating 460a's closure; implement bounded model-unavailable retry per Clarification 8 and transient ladder eligibility per Clarification 9.
- [ ] Update `agent/lib/core/provider_runtime/runtime_recovery_service.dart` copy defaults (`:757-848`), persistence/restore (`:148-249`, `:390-507`), waiting countdown, and decision-aware `_normalizeActions`; keep existing retry/cancel token behavior.
- [ ] Add `agent/lib/engine/runtime/transient_retry_ladder.dart`: pure policy for 5 cycles at 15/30/60/60/60 s, class eligibility, model-unavailable cap, visible countdown fields, cancellable clock/timer seam, and cold-start cycle continuation from work-item metadata. Keep it out of `agent_runner.dart` (allowlisted at 2025, must not grow).
- [ ] Persist authoritative cycle counters in the owned work item's `continuation_metadata` through existing work-item repository hooks; add a deterministic clock/timer seam for tests; ensure a daemon restart continues the bound and a new user message resets the turn.
- [ ] Tests: update `agent/test/core/provider_runtime/runtime_failure_reason_test.dart` (exact 400 body, 500/502/503, no-status, 200 in-stream structured body, model-unavailable vs model-not-found, 401 precedence, decision/failover table); update `agent/test/core/provider_runtime/runtime_recovery_service_test.dart` (descriptor round-trip, action filtering, provider-primary copy, redaction/bounds, waiting countdown/cycle); new `agent/test/engine/runtime/transient_retry_ladder_test.dart` (delays/count, cap, eligibility, cancel, restart continuation); update `agent/test/engine/runtime/runner_recovery_coordinator_test.dart` (failover before closing for transient+format, once-per-instance and stream-start bounds, provider message primary, no ladder for deterministic classes, model-unavailable cap).
- [ ] Owning core/engine/adapters contracts updated where laws change (`agent/lib/core/AGENTS.md`, `agent/lib/engine/AGENTS.md`, `agent/lib/engine/runtime/AGENTS.md`, `agent/lib/engine/adapters/AGENTS.md`).

### G2 — Notice schema, hydration, admission cancel, and failover/retry completion

**File caps:** `session_run_orchestrator.dart` is allowlisted at **1547** (post-460a should be below; never exceed 1547 and only shrink if touched); `session_execution_state_coordinator.dart` is allowlisted at **1227** and must not grow; `session_turn_executor.dart` is **964/1000** (post-460a must stay ≤1000); `agent_runner.dart` allowlisted at **2025** and must not be touched; `session_query_handler.dart` is **975/1000**.

- [ ] Add the seven nullable notice columns in `agent/lib/evolution/db/schema/runtime_work_schema.dart:85-115` after existing columns, preserving statement order; update `agent/lib/evolution/db/runtime/runtime_notice_repository.dart` and `PersistedRuntimeNotice` in `agent/lib/evolution/db/persisted_runtime_state_repository.dart:751-833` (read/write additive fields without backfill).
- [ ] Regenerate all four `agent/test/evolution/fixtures/agent_state/*.schema.txt` snapshots with the documented update env and update `agent/test/evolution/agent_state_schema_snapshot_test.dart`; verify legacy DBs migrate additively without backfill.
- [ ] Fix hydration in `agent/lib/interfaces/platforms/sanad_gateway/handlers/session_query_handler.dart:933-967`: return stored snake_case actions and descriptor fields; stop widening with camelCase `changeProvider` and unconditional `retry`; filter by decision and run state.
- [ ] Fix synthesized blocked-notice actions in `agent/lib/interfaces/runtime/session_recovery_restorer.dart:916-936`: `stop`, `retry` only when retryable, `change_provider` only when permitted; carry descriptor fields and provider-primary copy.
- [ ] Implement new-message cancellation of a waiting automatic retry/ladder in `session_run_orchestrator.dart` admission plus the minimal disposition in `session_input_classifier.dart` needed to distinguish normal `auto` from explicit `queue`: reuse 566's active-turn-only interrupt through `session_stop_coordinator.dart` (no duplicate stop code), leave draft untouched, clear notice, close abandoned turn quietly (no `failed_turn` row), admit the new turn immediately; explicit `queue` and `steer_only` semantics unchanged.
- [ ] Wire the ladder and model-unavailable cap into runtime recovery publication while preserving 460a's terminal closure order; confirm failover runs before closing and never after stream start; pass descriptor fields through `terminal_failure_record.dart` and `failed_turn_closer.dart` without changing closure ownership.
- [ ] Update CLI/notice projection consumers for provider-primary text and hint where they read daemon copy (`agent/lib/cli/models/cli_events.dart`, CLI session show/retry output); do not add CLI replay.
- [ ] Tests (SQLite-backed and fake/scripted provider): update `agent/test/interfaces/platforms/sanad_gateway/session_runtime_notice_projection_test.dart` (snake_case actions, no retry on non-retryable, new fields round-trip); new `agent/test/interfaces/runtime/waiting_new_message_cancel_test.dart` (new auto message cancels waiting retry/ladder and starts new turn; explicit queue stays queued; no failed_turn row; prior rows visible; restart keeps cycle bound); update schema snapshot tests/fixtures; update recovery-service and history projection tests for provider-primary copy and filtered hardware/CLI-facing payloads.
- [ ] Owning gateway/persistence/runtime contracts updated where laws change (`agent/AGENTS.md`, `agent/lib/interfaces/runtime/AGENTS.md`, `agent/lib/interfaces/platforms/sanad_gateway/AGENTS.md`, `agent/lib/evolution/db/AGENTS.md`, `agent/lib/evolution/db/runtime/AGENTS.md`).
- [ ] Run `fvm dart analyze` and focused Agent suites; verify canonical JSON fixtures and no Agent allowlist increase.

### G3 — Client-owned action plan, provider-primary card, and dead-Steer removal

**File caps:** `client/lib/features/conversations/presentation/screens/brain_activity_view.dart` is allowlisted at **1687** and must not grow (460a already extracted helpers); `client/lib/features/conversations/presentation/bloc/session_messages_cubit.dart` is allowlisted at **1571** and should not be touched; `conversation_input_panel.dart` is **955/1000** (45 lines headroom; extract helpers if needed); `event_tile.dart` is **853/1000**; `runtime_notice_card.dart` (**261**), `conversation_input_composer.dart` (**191**), `queued_messages_box.dart` (**142**), and `session_intervention_coordinator.dart` (**487**) must stay ≤1000 lines.

- [ ] Update `client/lib/features/conversations/domain/models/runtime_notice.dart:39-56` to parse `retryable`, `provider_message`, `hint`, `model`, `exhausted`, `retry_cycle`, `retry_cycle_limit`, and to defensively normalize legacy/camelCase action tokens (`changeProvider`→`change_provider`, `continueWithProvider`→`continue_with_provider`, drop unknown tokens). Treat descriptor capability as field presence (`retryable` present); do not add a capability constant.
- [ ] Add `client/lib/features/conversations/domain/models/error_action_plan.dart`: pure plan keyed by `(reason, retryable)` plus waiting/exhausted/latest-root modifiers. Rules: never Retry when `retryable` is false; terminal `provider_unavailable`/`model_not_found` makes Change model/provider primary (Retry secondary only when allowed); waiting offers Stop/Change provider; explicit fallback to normalized `actions[]` for old daemons; unknown reason falls back to daemon hint only. Reuse for both notice cards and `failed_turn` tiles.
- [ ] Update `client/lib/features/conversations/presentation/widgets/conversation_input/runtime_notice_card.dart:1-261`: provider message as primary body, localized one-line hint for known reasons, neutral title, cycle/countdown text, actions from the plan (fallback to shim); keep existing timer/countdown and no hardcoded labels.
- [ ] Update `client/lib/features/conversations/presentation/widgets/failed_turn_tile.dart` (from 460a) and its tests to use `ErrorActionPlan` and provider-primary copy; preserve latest-root Retry rule and Clarification 5 route-and-replay callback.
- [ ] Update `client/lib/features/conversations/presentation/widgets/conversation_input/conversation_input_composer.dart:94-108`, `:161`, `:190-...` to route plan-driven callbacks (Retry, Change model/provider, Stop, Open settings) to existing commands/flows; Change model/provider selection uses the shared Clarification 5 helper.
- [ ] Update `client/lib/features/conversations/presentation/widgets/conversation_input/queued_messages_box.dart:105-118`, `conversation_input_panel.dart:752-775`, and `conversation_input_slices.dart:96-158` to hide/disable Steer (and never call `steerMessage`) when no live owner exists (snapshot not running/resuming or session parked); keep delete and pending-row layout; derive live-owner state from the existing execution snapshot slice.
- [ ] Keep `client/lib/features/conversations/presentation/bloc/session_intervention_coordinator.dart:383-430` commands for waiting/ambiguous blocked only; failed-turn cards use replay.
- [ ] Localization: add keys for known class hints, Change model/provider label, cycle countdown (ICU plural for Arabic), and any new card label to `client/lib/l10n/app_en.arb`/`app_ar.arb`; run `fvm flutter gen-l10n`; provider message data is never localized; keep hardcoded-string guards green (do not hand-edit generated inventory docs).
- [ ] Client tests: new `client/test/unit/domain/error_action_plan_test.dart` (matrix reason × retryable × exhausted/waiting/latest-root); new `client/test/widget/runtime_notice_card_test.dart` (provider message body, localized hint, descriptor actions, camelCase normalization, non-retryable no Retry, model-unavailable Change model/provider primary, countdown/cycle, old-daemon actions fallback); extend `failed_turn_tile_test.dart`; update `queued_messages_box_test.dart` (dead Steer hidden/disabled, live Steer still works); en/ar parity; keep `refused_send_composer_test.dart` and composer/panel suites green.
- [ ] Owning Client contracts updated where laws change (`client/AGENTS.md`, `client/lib/features/conversations/AGENTS.md`, `domain/AGENTS.md`, `data/AGENTS.md`, `presentation/AGENTS.md`).
- [ ] Run `fvm flutter analyze` and focused Client suites; verify no Client allowlist increase.

### G4 — Documentation, QA, live verification, and closure

- [ ] Update owning docs in the same PR as behavior: `docs/technical/provider_protocol.md` (envelope `error.type` classification, `provider_unavailable`, provider-primary copy, failover class scope, corrected actions shim names), `docs/technical/communication_protocols.md` (notice descriptor fields, actions shim, waiting-ladder cancellation, hydration), `docs/technical/agent_interface_runtime.md` (admission/recovery/cancel behavior), `docs/technical/agent_database_schema.md` §5.3 (new nullable columns + snapshots), `docs/technical/agent_runtime.md` (ladder/failover/error sequence), and `docs/product/client_interface.md` + `docs/product/message_edit_retry_ux.md` (provider-message primacy, button plan, Change model/provider primary).
- [ ] Update QA runbooks: `docs/qa_maintenance/plan30_runtime_recovery_matrix.md` (envelope classes, ladder, failover, waiting cancel, provider copy, no Retry non-retryable), `docs/qa_maintenance/task36_authoritative_steer_queue_stop_recovery_matrix.md` (dead Steer hidden; waiting-retry cancel scenarios), and `docs/qa_maintenance/cli_session_observability_intervention_qa.md` (ladder/copy/budget projections). Leave `docs/qa_maintenance/task95-remaining-ui-strings.md` to its generator only if the scan changes.
- [ ] `docs/llms.txt` already carries this plan from G0; add any new subsystem/guide entry introduced.
- [ ] Verification: `fvm dart analyze` in `agent/`, `fvm flutter analyze` in `client/`, focused affected suites plus affected fast suites (broad provider-runtime/engine/interface blast radius), file-size ratchet guards green, `git diff --check` clean, and `graphify update .` when code changes.
- [ ] Live verification on an already-seeded, configured Test Home with a matched `sanad-dev` runtime and a scripted provider only (no live paid model calls): trigger the exact structured envelope at HTTP 400 and verify provider message is the card/row body with only a class hint; trigger a transient failure and observe the bounded 15/30/60/60/60 countdown; send a new message during a wait and verify the wait cancels and the new turn starts immediately; trigger a transient/format failure with a failover candidate and verify failover runs before closure; trigger model-unavailable and verify bounded retry then Change model/provider primary; verify hydrated notice keeps snake_case actions and hides Retry on non-retryable; verify dead Steer is hidden while parked. Bounded logs; close the Test Home afterward.
- [ ] Independent review, coordinator verification, exact-head CI green, merge; mark checkboxes, update `## Current status`, and move this plan to `docs/plans/tasks/done/` with its `docs/llms.txt` entry updated.

## Acceptance criteria

- [ ] Envelope-aware classification maps the exact 400/500/no-status bodies to `providerUnavailable` (or true model-not-found/invalid-request precedence), adds `provider_unavailable`, and keeps auth/billing/policy/overflow precedence; tests cover the issue's exact body and the new matrix.
- [ ] Card/row body is the provider's sanitized bounded message; classification contributes one localized hint only; raw `Provider response:` suffix no longer duplicates the body.
- [ ] Transient failures retry on the bounded 5-cycle 15/30/60/60/60 ladder with visible countdown; model-unavailable is capped per Clarification 8; restart continues the bound; deterministic classes do not ladder.
- [ ] A normal new message during a waiting retry/ladder cancels the wait/active turn via 566's parameterized stop, starts immediately without draft recovery, leaves no `failed_turn` row, and preserves explicit queue intent; prior rows stay visible.
- [ ] Transient and format classes (`overloaded`, `timeout`, `networkError`, `providerUnavailable`, `invalidRequest`) fail over before closing when eligible, bounded once per failed instance per turn, before stream start, same exact model id; deny classes stay denied.
- [ ] Notice payload, durable row, and hydration carry the additive descriptor fields; actions are snake_case and decision-filtered; old daemon/Client fallback via field presence and `actions[]` works; no new capability constant was added.
- [ ] The Client owns the action plan keyed by `(reason, retryable)`, localizes known hints, falls back to daemon hint only for unknown reasons, makes Change model/provider primary after bounded retries for model-unavailable, and hides/disables dead Steer without a live owner.
- [ ] Schema snapshots regenerate with the additive notice columns; legacy rows migrate/read without backfill; analyzers, focused suites, ratchet guards, and live Test Home acceptance pass; no secrets or absolute paths in tracked files.

## Definition of Done

- [ ] `fvm dart analyze` clean in `agent/` and `fvm flutter analyze` clean in `client/`.
- [ ] Focused tests for changed behavior pass, affected fast suites stay green, schema snapshot tests/fixtures pass, ratchet guards are green, and no allowlist bound is raised.
- [ ] All owning `AGENTS.md` contracts and technical/QA docs listed in G4 are updated in the same PR as the code that changes them.
- [ ] `graphify update .` run after code changes without unrelated churn; `git diff --check` clean; `scripts/lint_wiki.dart` run for docs changes.
- [ ] Live verification completed on an already-seeded configured Test Home with a scripted provider only and bounded log reads.
- [ ] Commit author is `Sanad Agent <sanad-agent@eaststarai.com>`; no attribution trailers, absolute paths, secrets, or private infrastructure in tracked files.
- [ ] On completion, mark plan checkboxes, update `## Current status`, move the plan to `docs/plans/tasks/done/`, and update `docs/llms.txt`.

## Current status

Current gate: **G0** — docs-only plan PR. Implementation gates G1–G4 are not started and depend on Plan 566 and Plan 460a merging first.
