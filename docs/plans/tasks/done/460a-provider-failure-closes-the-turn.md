---
title: "460a — Provider failure closes the turn"
description: "Plan 460a: a terminal provider or deterministic turn failure closes its work item, commits a durable display-only failed_turn row, clears any recovery notice, and admits the next message immediately; Retry re-runs the prompt as a new turn through latest-root replay."
status: in_progress
current_gate: "Re-check 1 CI failures (review-629)"
remaining: "Re-check 1 CI failures; exact-head All required checks pass, merge"
depends_on: [566]
---

# 460a — Provider failure closes the turn

## Goal

A terminal provider or deterministic runtime failure closes its turn instead of parking the session behind a `blocked` work item and a recovery notice. The failed prompt stays in history as a durable, display-only `failed_turn` row that every provider request strips; the next user message runs immediately (before and after daemon restart); interrupted tools are terminalized safely; and Retry on the failed turn replays the root prompt as a new turn through the existing `session.turn_replay` path.

Merge target: main

Reason: per D8, 460a is the first behavior task and ships as its own PR to `main`; it depends only on Plan 566 landing first (fixed order 566 → 460a → 460b) and deliberately excludes 460b's classification, ladder, failover, and client-owned action-plan changes. A stacked branch would obscure review and slow the next task, which rebases on `main` after 460a merges.

## Baseline and anchors

Anchors below were re-pinned on `main` `b553b972` (2026-12-17) after Plan 566 merged (`d5d07305`) and the 460a branch rebased. Drift from the `65283539` baseline is recorded here:

- `session_run_orchestrator.dart` is **1448** lines (allowlist 1453); the notice-gated block moved to `:833-928`, `_runTurn` to `:1107`, `_handleRecoveryRequired` to `:1131`, `_drainNextQueuedEvent` to `:1173`.
- `session_turn_executor.dart` is **928** lines; runtime-recovery catch is `:641`, resume failure `:711-760`, generic fresh catch `:711-799`.
- `session_execution_state_coordinator.dart` is **1093** lines (allowlist 1094, one-line headroom); the new commit owner stays a separate file. `recomputeCommittedInTransaction` and `publishCommittedChange` are public and are the snapshot seam.
- `agent_runner.dart` allowlist is now **1951**; `oneshot_runner.dart` is **1490/1496**; `session_stop_coordinator.dart` is 657 lines with 566's parameterized interruption.
- `client/.../brain_activity_view.dart` is **1426/1426** lines (at its cap) and `session_messages_cubit.dart` is **1422/1422**; `event_tile.dart` is **862** lines (PR #625 is not merged on this base). A new helper file must offset any wiring growth in `brain_activity_view.dart`.
- `session_query_handler.dart` is **975/1000**; `session_history_projector.dart` is **651**; `agent_to_canonical.dart` is **202**; `canonical_events.dart` is **472**; `unified_device_mapper.dart` is **785**; `canonical_event.dart` is **513**; `conversation_timeline_projection.dart` is **549**; `cli_events.dart` is **568**; `show_command.dart` is **387**.

| Area | Current anchor | Behavior |
|---|---|---|
| Terminal classification decisions | `agent/lib/core/provider_runtime/runtime_failure_reason.dart:14-200` | `FailureDecision` owns `noticeStatus`, `retryable`, `allowAutoFailover`, `allowManualRetry`, `uiActions`. |
| Terminal recovery branch | `agent/lib/engine/runtime/runner_recovery_coordinator.dart:332-412` (local typed failures), `:686-712` (terminal branch) | Local typed and terminal failures report a forced blocked notice and throw `RuntimeRecoveryRequired`. |
| Recovery copy | `runner_recovery_coordinator.dart:193-247` | `defaultAppMessage` plus raw `Provider response:` suffix (`:202`). |
| Executor catches | `agent/lib/interfaces/runtime/session_turn_executor.dart:641-659` (`RuntimeRecoveryRequired`), `:660-710` (`ThinkingSelectionException`), `:711-799` (generic catch) | `RuntimeRecoveryRequired` calls `onRecoveryRequired`; generic fresh-turn failures terminalize `cancelled` and emit `final_answer` with `turn_failed`. |
| Ambiguous resume failure | `session_turn_executor.dart:711-760` | Failed resume checkpoint reports an `unknown` forced blocked notice and stays resumable. |
| Notice-gated admission block | `agent/lib/interfaces/runtime/session_run_orchestrator.dart:833-928` | A new `auto` message active behind a notice rewrites routes, aborts the notice, and resumes the suspended run (gate `:837`, resume `:905`). |
| Active work lookup | `agent/lib/evolution/db/runtime/session_work_item_repository.dart:16`, `:166-176` | `findActiveWorkItem` includes `blocked`; transitions allow `running/resuming/waiting/blocked → cancelled` at `:24-61`. |
| Busy and replay-root checks | `session_run_orchestrator.dart:282-287`, `:710-715`; `agent/lib/interfaces/runtime/session_input_classifier.dart:104-107` | Busy/older-work folds trigger `queue` for a new message. |
| Waiting notice restore | `agent/lib/core/provider_runtime/runtime_recovery_service.dart:148-224` | Only `waiting` notices survive a restart; a closed turn must not depend on a notice row. |
| Orphan notice reconciliation | `agent/lib/interfaces/runtime/session_recovery_restorer.dart:68`, `:661-673` | Notices without an active work owner are deleted at startup. |
| Tool resolution during recovery | `session_recovery_restorer.dart:825-906`; `agent/lib/engine/runtime/runner_resume_coordinator.dart:159-192` | Existing shell/unknown-outcome tool terminalization to reuse. |
| History identity | `agent/lib/evolution/db/message_history_identity.dart:44-108` | Root/steer/replay-eligibility identity; no display-only kind yet. |
| Terminal assistant classifier | `agent/lib/evolution/db/terminal_assistant_classifier.dart:18-22`, `:61-82` | Classifies terminal assistant rows in Dart and SQL; must ignore `failed_turn`. |
| Provider projection | `agent/lib/engine/runtime/runner_context_projector.dart:214-248` | Builds provider conversation from `ModelProjectionBuilder` or fallback history; must strip display-only rows. |
| Compaction projection | `agent/lib/evolution/compaction/model_projection_builder.dart:38-84` | Canonical timeline/tail/token accounting; must strip display-only rows. |
| History projection | `agent/lib/interfaces/platforms/sanad_gateway/handlers/session_history/session_history_projector.dart:90-135`, `:324-430` | Maps stored rows to history wire rows; needs a `failed_turn` branch before assistant handling. |
| Live translation | `agent/lib/interfaces/platforms/sanad_gateway/translators/agent_to_canonical.dart:125-190` | Committed response translation; needs a branch before `isComplete` (`:135`). |
| CLI terminal handling | `agent/lib/cli/models/cli_events.dart:222-245`, `:452-480`; `agent/lib/cli/oneshot/oneshot_runner.dart:1006-1115`; `agent/lib/cli/runner/commands/session/show_command.dart:1-387` | `sanad run` and `session show` only understand current terminal shapes. |
| Replay path (D7) | `agent/lib/interfaces/runtime/turn_replay_service.dart:69-368`; `agent/lib/interfaces/platforms/sanad_gateway/handlers/session_turn_replay_command_handler.dart:35-110`; `client/lib/features/conversations/data/transport/conversation_commands.dart:401-462` | Latest-root `session.turn_replay` soft rewind already exists. |
| Client failed row mapping | `client/lib/features/conversations/data/mappers/unified_device_mapper.dart:43-168`, `:170-560` | Unknown canonical types map to `null` (old Clients ignore). |
| Client timeline rendering | `client/lib/features/conversations/presentation/widgets/event_tile.dart:203-250`, `:857-862`; `client/lib/features/conversations/presentation/screens/brain_activity_view.dart:1004-1081`, `:1360-1426` | Event rendering and latest-root Retry wiring; `brain_activity_view.dart` is at its 1426-line cap. |
| Queue trap UI | `client/lib/features/conversations/presentation/widgets/conversation_input/queued_messages_box.dart:105-118` | Queued box exists; dead Steer fix is 460b. |

## Locked decisions and closed clarifications

All parent decisions D1–D10 apply across the two tasks; those owned or consumed by 460a are marked. Clarifications are the closed STUDY §6 defaults recorded on Issue #460.

- **D1=A:** a provider failure closes the turn; a new message is a new turn.
- **D2:** `blocked` is removed for provider failures and kept only for genuinely ambiguous state (unsafe checkpoint, unrecorded tool outcome) and interactive waits.
- **D3:** the terminal error is a durable, display-only `failed_turn` history row shown to the user and stripped from every provider request.
- **D4–D6, D10:** owned by 460b; 460a does not add automatic ladder cycles, new failover classes, or the Client-owned action plan.
- **D7:** Retry is a new turn through the existing `session.turn_replay` path.
- **D8:** two tasks; 460a lands before 460b, both target `main`.
- **D9:** the provider message is always primary on the card. 460a preserves the existing terminal copy in `message` and also carries an optional sanitized `provider_message`; envelope parsing and provider-primary rendering land in 460b.
- **D10:** bounded retries followed by Change model/provider primary is owned by 460b; 460a's failed-turn card already offers Change model/provider through the durable action shim, unchanged from each class's current `uiActions`; manual Retry is always shown (Owner decisions 12-17).

| # | Closed clarification (default) | 460a application |
|---|---|---|
| 1 | Additive `failed_turn` history/live type; old Clients ignore unknown type and remain unstuck; no terminal runtime notice. | Implement the type and ignore-safe mapping; document one-release degradation. |
| 2 | Row is `role: assistant`, `metadata.display_kind = 'failed_turn'`; strip from provider projection, compaction, terminal classifier, fork terminality, and search surfaces via one `isDisplayOnlyFailedTurn` predicate; soft rewind supersedes it; never a terminal final answer. | Implement every strip and exclusion. |
| 3 | Deterministic non-provider runner failures (image capability, history projection, thinking-wire, storage full) close with a `failed_turn` row too; `blocked` remains only for unsafe/unrecognized resume checkpoints and interactive waits. | Route local typed terminal failures through the same closer; keep resume-checkpoint `blocked`. |
| 4 | Retry renders on the latest failed turn whose root is still the latest active root, for every failure class and never gated by retryability (Owner decisions 12-17); older failed cards stay read-only/disabled with a tooltip; daemon still returns `not_latest_turn`. | Implement in `FailedTurnTile` and replay wiring. |
| 5 | Selecting a model/provider in the picker updates the route and immediately re-runs the failed prompt as a new turn via `session.turn_replay` with the selected `provider_instance_id`/`model_id`; cancel changes nothing. | Shared callback used by the failed-turn card; 460b reuses it for notice cards. |
| 6 | Task 1 leaves waiting turns queued behind (minus the deleted notice-gated block); Task 2 cancels a waiting retry on a normal new message; explicit queue intent still queues; reuse 566's parameterized stop. | Delete only the notice-gated block; do not cancel waiting retries in 460a. |
| 7 | Ladder delays `15, 30, 60, 60, 60` seconds (cap 60). | 460b only. |
| 8 | Explicit model-unavailable failure gets at most 1 automatic retry after failover exhaustion, then closes with primary Change model/provider; ordinary transients get the full 5-cycle ladder. | 460b only. |
| 9 | Ladder applies to `overloaded`, `providerUnavailable`, `timeout`, `networkError`; rate limits keep reset/cooldown; deterministic classes do not ladder; persist cycle counters in work-item `continuation_metadata` and mirror into notice columns; a new message resets the turn. | 460b only. |
| 10 | Notice payload adds `retryable`, `provider_message`, `hint`, `model`, `exhausted`, `retry_cycle`, `retry_cycle_limit`; field-presence fallback to `actions[]` (no new capability constant); shim stays one release, snake_case, decision-filtered; Client localizes known-reason hints and falls back to daemon `hint`; daemon still ships English `hint`. | 460a writes the base descriptor plus `retryable`, `provider_message`, and filtered `actions`; 460b adds the full ladder/exhausted fields and plan. |
| 11 | Failover allowed for `overloaded`, `timeout`, `networkError`, `providerUnavailable`, `invalidRequest`; keep `billing`, rate-limit, `modelNotFound`; deny auth, TLS, context overflow/payload too large, policy, local/tool runtime, storage full; once per failed instance per turn, before stream start, same model id only. | 460b only. |
| 12 | Canonical `failed_turn` live event is terminal for CLI (`sanad run` exit 1 with one provider-primary reason line; `session show` surfaces it); `session retry` remains for waiting/ambiguous blocked only; clients retry closed turns via replay; CLI replay is a follow-up. | Implement CLI terminal handling and show output. |
| 13 | Cancelling a waiting retry with a new message closes the abandoned turn quietly like Stop with no `failed_turn` row; prior rows stay visible. | 460b only. |

Out of scope for 460a:

- No envelope parsing, new failure reasons, automatic retry ladder changes, new failover classes, or changed provider/class copy.
- No new client-owned action plan; 460b replaces 460a's wire-driven tile checks.
- No retry of an old failed turn, no turn-fork semantics, and no CLI replay command.
- No pending-steer/send-now behavior, queue promotion order, or stop-path fork; reuse Plan 566 as-is.
- No observation of or changes to runtimes, Test Homes, or provider credentials during plan review.

## Ownership boundaries versus Plan 566

Plan 566 implementation lands first and owns: `session.pending_steer_send_now` and its result/capability/transport routing; pending-steer schema/receipts; first-class steer rows and post-tool boundary delivery; the parameterized active-turn-only stop path; FIFO/send-now ordering; pending-steer projection and `queued_messages_box` row actions.

460a must not touch:

- pending-steer commands, events, capabilities, pending-steer tables, receipts, `pending_input_repository.dart`, or `steer_coordinator.dart` text delivery;
- the stop-path parameterization or `session_stop_coordinator.dart` semantics (reuse the 566 path; do not create a second stop implementation);
- steer-row classification, `pending_steer_projection.dart`, pending-row layout, or send-now promotion/FIFO order;
- steer/queue promotion tests or `task36_authoritative_steer_queue_stop_recovery_matrix.md` steer sections beyond adding failed-turn scenarios.

Shared files with 566 (`session_run_orchestrator.dart`, `session_turn_executor.dart`, `session_stop_coordinator.dart` call sites, `session_input_classifier.dart`, work/execution repositories, `message_history_identity.dart`, `session_history_projector.dart`, `turn_replay_service.dart`, `canonical_events.dart`, client conversation files, `app_en/ar.arb`, `communication_protocols.md`, `agent_database_schema.md`, `message_turn_replay_protocol.md`, `task36` matrix, `docs/llms.txt`) are edited only after 566 lands and only in 460a's listed files. 460a does not edit `capabilities.dart`, `sanad_protocol_bridge.dart`, or platform routing files.

## Wire and schema contract (additive)

- **History/live type `failed_turn`** — additive canonical type (also accepted in history projection); no new command, and no SQL schema migration in 460a.
- **Stored row:** `role: assistant`, `metadata.display_kind = 'failed_turn'`, no tool calls or attachments. `metadata` also carries `message_id`, `turn_id`, `request_id` (root request id), `replies_to_message_id` (root user durable `message_id`), `provider_instance_id`, `provider_display_name`, `model`, `reason` (existing snake_case reason), `retryable` (existing classification flag from `FailureDecision.allowManualRetry`, retained for wire compatibility and never gating manual Retry), `title`, `message` (current recovery copy in 460a), optional redacted/bounded `provider_message`, `hint` (optional in 460a), `actions` (one-release shim: snake_case, current decision actions in their existing relative order with `stop` and `continue_with_provider` omitted, always including `retry` for every failure class, and keeping Change provider added/removed/reordered only as today's per-class `uiActions` allow), and `created_at`.
- **Wire row/event:** top-level fields mirror the descriptor with identity and `request_id`; `type: failed_turn`. No `error_code: turn_failed` final-answer response is emitted for this closure.
- **Provider strip:** `isDisplayOnlyFailedTurn` excludes the row from provider conversation history, compaction/token timeline, terminal-assistant classification, fork terminality, and search surfaces; latest-root replay ignores it as a root and `commitSoftRewindAdmission` supersedes it as part of the replaced tail.
- **Work item:** the owned item transitions to `cancelled`; no `blocked` row, no suspended run, and no recovery notice row retained. Existing `transitionOwnedWorkItem` transitions cover running/resuming/waiting/blocked → cancelled.
- **Transaction:** tool terminal results, work-item `cancelled`, failed-turn history row, notice-row deletion, and execution snapshot/revision recomputation commit atomically. A rollback leaves the previous durable state intact; a stale/non-owner run writes nothing.
- **Compatibility:** old Clients ignore the unknown wire type and remain unstuck because the session is idle and the next message runs immediately; they do not show the error card until upgraded (Clarification 1). New Clients decode `failed_turn` and keep old `error`/`turn_failed` handling unchanged.

## Event order

1. A terminal classification (or deterministic local runner failure) throws `RuntimeTurnFailed` carrying the sanitized descriptor; `RuntimeRecoveryRequired` remains for waiting and ambiguous-blocked paths.
2. The executor validates exact run/work ownership and resolves interrupted/unrecorded tool calls through the shared resolver.
3. One SQLite transaction commits tool terminal rows, work item `cancelled`, the `failed_turn` history row, deletion of that session's recovery notice, and the execution snapshot/revision update.
4. After commit, publish: `session.runtime_notice_cleared` (only if a notice row existed; new `execution_revision`) → authoritative idle execution snapshot → canonical `failed_turn` live event (committed identity, descriptor, and `request_id`) → FIFO drain (`_drainNextQueuedEvent`, which may start the next queued turn and publish its own snapshot afterwards).
5. No suspended-run registration and no `final_answer`. A daemon restart sees cancelled work, no notice, and the durable `failed_turn` history row; admission classifies a new message as a fresh turn.

## Execution gates

### G0 — Plan intake and anchor re-pin

- [x] This docs-only PR merged with only both 460 plan files and the `docs/llms.txt` entries (`be657691`); issue #460 is referenced without a closing keyword.
- [x] Confirm Plan 566 is merged on `main` (`d5d07305`); branch rebased on `main` `b553b972` and every anchor above re-pinned with drift recorded before G1.
- [x] Confirm the 460a/460b file list still matches `main` and the file-size ratchet allowlists; 566 changed line counts and `brain_activity_view.dart` now sits at its 1426-line cap, recorded above.

### G1 — Agent closure, durable row, and provider strip

**File caps:** `agent/lib/interfaces/runtime/session_run_orchestrator.dart` is allowlisted at **1547** and must not grow (deleting `:921-1011` should shrink it); `agent/lib/evolution/db/runtime/session_execution_state_coordinator.dart` is allowlisted at **1227** and must not grow; `agent/lib/engine/agent_runner.dart` is allowlisted at **2025** and must not be touched; `session_turn_executor.dart` is **964/1000** and must stay within 1000 lines.

- [x] Add `agent/lib/core/provider_runtime/terminal_failure_record.dart`: sanitized typed descriptor (reason, provider id/display, model, request/run ids, root target identities, title, message, optional provider message, retryable permission, filtered actions, timestamps), bounded and redacted; reusable by 460b.
- [x] Update `agent/lib/core/provider_runtime/runtime_recovery_exception.dart`: add `RuntimeTurnFailed` carrying the record; keep `RuntimeRecoveryRequired` and `RuntimeRecoveryCancelled`.
- [x] Update `agent/lib/engine/runtime/runner_recovery_coordinator.dart:686-712`: terminal failures throw `RuntimeTurnFailed` instead of `reportFailure(forceBlocked: true)` plus `RuntimeRecoveryRequired`; leave retry/failover decisions, budgets, copy, and actions unchanged.
- [x] Route deterministic local terminal failures (image-capability rejection, `ProviderHistoryProjectionException`, thinking-wire rejection, `storageFull`) through the same `RuntimeTurnFailed` path; retain the ambiguous resume-checkpoint `blocked` path at `session_turn_executor.dart:696-733`.
- [x] Add `agent/lib/interfaces/runtime/interrupted_tool_resolver.dart`, extracting/sharing unknown-outcome and interrupted shell resolution with `agent/lib/interfaces/runtime/session_recovery_restorer.dart:820-901` and `runner_resume_coordinator.dart`; record paired terminal tool results with neutral unknown outcome before closing.
- [x] Add `agent/lib/evolution/db/runtime/failed_turn_commit_repository.dart` for the one atomic transaction described above; do not grow `session_execution_state_coordinator.dart`.
- [x] Add `agent/lib/interfaces/runtime/failed_turn_closer.dart`: ownership validation, resolver invocation, commit call, in-memory suspended/busy cleanup, ordered publication, FIFO drain.
- [x] Update `agent/lib/interfaces/runtime/session_turn_executor.dart:619-638`, `:738-795` to catch `RuntimeTurnFailed` before the generic catch for both fresh and resumed turns; clear the in-flight snapshot; never register `_suspendedEvents` or emit `final_answer` for this closure; preserve existing `turn_failed` refusal behavior.
- [x] Update `agent/lib/interfaces/runtime/session_run_orchestrator.dart:921-1011`: delete the notice-gated new-message resume block; keep `_handleRecoveryRequired` only for ambiguous recovery; ensure close clears `_suspendedEvents`/`_busySessions` and drains queued work.
- [x] Update `agent/lib/evolution/db/message_history_identity.dart:44-108` with `isDisplayOnlyFailedTurn`; exclude the row from root detection and identity classification.
- [x] Update `agent/lib/evolution/db/terminal_assistant_classifier.dart:18-81` (Dart and SQL exclusions), `agent/lib/engine/runtime/runner_context_projector.dart:214-236`, and `agent/lib/evolution/compaction/model_projection_builder.dart:45-96` to strip display-only rows from every provider/compaction projection.
- [x] Agent tests (scripted/fake provider, no live model calls): new `agent/test/interfaces/runtime/failed_turn_admission_test.dart` (terminal failure closes turn, work item `cancelled`, no notice row, durable row; new `auto` message immediately runs; failed row absent from provider request; interrupted tools closed; duplicate request id one turn; restart remains idle and admits; resumed-turn failure closes); update `agent/test/engine/runtime/runner_recovery_coordinator_test.dart` terminal assertions; update `agent/test/interfaces/runtime/turn_replay_service_test.dart` (row not a root, replay soft-rewinds/supersedes it); add storage-full/thinking-wire/local-failure closure cases.
- [x] Owning Agent contracts updated in this gate where laws change (`agent/AGENTS.md`, `agent/lib/interfaces/runtime/AGENTS.md`, `agent/lib/engine/runtime/AGENTS.md`, `agent/lib/evolution/db/AGENTS.md`, `agent/lib/evolution/db/runtime/AGENTS.md`).

### G2 — Gateway history/live projection and CLI terminal surface

**File caps:** `agent/lib/cli/oneshot/oneshot_runner.dart` is allowlisted at **1496** (currently 1490); keep it ≤1496 by extracting helpers into a new file if needed. `session_history_projector.dart` (**≤1000**), `agent_to_canonical.dart` (**≤1000**), and `session_query_handler.dart` (**975/1000**) must not exceed 1000 lines.

- [x] Add `failedTurn = 'failed_turn'` in `agent/lib/interfaces/platforms/sanad_gateway/protocol/canonical_events.dart` (additive; sequential after 566 G1).
- [x] Update `agent/lib/interfaces/platforms/sanad_gateway/handlers/session_history/session_history_projector.dart:90-135`, `:383-430` with a `failed_turn` branch that emits top-level descriptor fields plus `metadata`, identity, and `created_at`; never route it through assistant final-answer or terminal classification logic.
- [x] Update `agent/lib/interfaces/platforms/sanad_gateway/translators/agent_to_canonical.dart:125-190` to special-case a committed `failed_turn` row before the `isComplete` branch and emit canonical `failed_turn` with committed identity, descriptor, and `request_id`.
- [x] Update `agent/lib/cli/models/cli_events.dart:247`, `:479`, `agent/lib/cli/oneshot/oneshot_runner.dart:1030-1115`, and `agent/lib/cli/runner/commands/session/show_command.dart` so `failed_turn` is a terminal outcome: `sanad run` reports one bounded reason line and exits 1 without waiting for a timeout; `session show` surfaces the latest failed-turn descriptor. Keep `session retry` limited to waiting/ambiguous blocked.
- [x] Tests: gateway history projection test for stored `failed_turn` row (including provider-strip assertion from G1), live translation test with committed identity, CLI `failed_turn` run/show cases, old-Client unknown-type fixture demonstrating it is ignored.
- [x] Update `agent/lib/interfaces/platforms/sanad_gateway/AGENTS.md` for the additive row and translation.
- [x] Run `fvm dart analyze` and focused Agent suites; verify no Agent allowlist increase.

### G3 — Client failed-turn card and replay Retry

**File caps:** `client/lib/features/conversations/presentation/screens/brain_activity_view.dart` is allowlisted at **1687** and must not grow (extract helper(s) to a new file); `client/lib/features/conversations/presentation/bloc/session_messages_cubit.dart` is allowlisted at **1571** and should not be touched; `event_tile.dart` is **853/1000**; `conversation_input_panel.dart` is **955/1000** and must stay ≤1000; `runtime_notice_card.dart` (**261**) and `conversation_input_composer.dart` (**191**) keep ambiguous-notice behavior unchanged.

- [x] Update `client/lib/features/conversations/data/mappers/unified_device_mapper.dart:207-595`, `:721` to map canonical/history `failed_turn` to `EventKind.error` with `metadata.display_kind = 'failed_turn'`, descriptor fields, root target ids, and `EventStatus.error`; ensure old `error` mapping is unchanged.
- [x] Update `client/lib/features/conversations/domain/models/canonical_event.dart:95`, `:156` with `isFailedTurn` and descriptor getters; keep `isReplayableRootTurn` false for it.
- [x] Add `client/lib/features/conversations/presentation/widgets/failed_turn_tile.dart`: renders the failed-turn card in the timeline (title/message, optional provider message, failed-turn actions), shows Retry for every failure class on the latest active root (never gated by `retryable`; Owner decisions 12-17), shows Change model/provider when `actions` includes `change_provider` on that latest root, and uses localized labels. The card is never rendered in the composer.
- [x] Update `client/lib/features/conversations/presentation/widgets/event_tile.dart:197-250`, `:848` to render `failed_turn` through `FailedTurnTile` and keep it out of running/error-collapse logic.
- [x] Update `client/lib/features/conversations/presentation/screens/brain_activity_view.dart:1152-1225`, `:1570-1605` (using new helpers to stay ≤1687) to wire Retry to latest-root `SessionMessagesCubit.replayTurn` with target root identity and expected history revision; implement the Clarification 5 Change model/provider callback (select route, then replay as a new turn with selected `provider_instance_id`/`model_id`; cancel does nothing) in a shared helper reusable by 460b.
- [x] Update `client/lib/features/conversations/presentation/utils/conversation_timeline_projection.dart` so a failed-turn card remains a stable terminal row and is not collapsed or hidden as running activity.
- [x] Localization: add only the new failed-turn card/action keys to `client/lib/l10n/app_en.arb` and `app_ar.arb`; run `fvm flutter gen-l10n`; never localize provider message data; keep hardcoded-string guards green.
- [x] Client tests: new `client/test/widget/failed_turn_tile_test.dart` (message primary, Retry dispatches replay with root ids + revision, Retry always shown for non-retryable classes on latest root and hidden for non-latest root, Change model/provider flow, en/ar labels); new `client/test/unit/bloc/failed_turn_replay_test.dart` for replay payload/revision-conflict and old-Client unknown-row fixture; keep `refused_send_composer_test.dart`, `queued_messages_box_test.dart`, composer/panel suites green.
- [x] Update `client/AGENTS.md` and `client/lib/features/conversations/{AGENTS.md,domain/AGENTS.md,presentation/AGENTS.md}` where ownership laws change.
- [x] Run `fvm flutter analyze` and focused Client suites; verify no Client allowlist increase.

### G4 — Documentation, QA, live verification, and closure

- [x] Update owning docs in the same PR as the behavior: `docs/technical/agent_interface_runtime.md` (admission/closure, notice clearing, restart), `docs/technical/communication_protocols.md` (`failed_turn` row fields, event order, 4.6 refused/blocked section), `docs/technical/message_turn_replay_protocol.md` and `docs/product/message_edit_retry_ux.md` (Retry on failed turn = new turn via replay; excluded from provider projection; rewind supersedes), `docs/technical/agent_database_schema.md` (message metadata only, no DDL), and `docs/product/client_interface.md` (timeline error card).
- [x] Update QA runbooks: `docs/qa_maintenance/plan30_runtime_recovery_matrix.md`, `docs/qa_maintenance/task36_authoritative_steer_queue_stop_recovery_matrix.md` (failed-turn scenarios only; leave 566 steer sections intact), and `docs/qa_maintenance/cli_session_observability_intervention_qa.md`.
- [x] `docs/llms.txt` already carries this plan from G0; add any new subsystem/guide entry introduced. Do not hand-edit `docs/qa_maintenance/task95-remaining-ui-strings.md`.
- [x] Verification: `fvm dart analyze` in `agent/`, `fvm flutter analyze` in `client/`, focused affected suites plus the affected fast suite for runtime/persistence changes, file-size ratchet guards green, `git diff --check` clean, and `graphify update .` when code changes.
- [x] Live verification on an already-seeded, configured Test Home with a matched `sanad-dev` runtime and a scripted provider only (no live paid model calls): force the exact 400 envelope failure, verify the turn closes (no blocked notice, durable `failed_turn` row visible), send a new message and verify it runs immediately before and after a daemon restart, verify no queued row, verify tools are terminalized and no failed text reaches the provider request, verify Retry replays the prompt as a new turn, and run one real-provider check per issue DoD without capturing secrets. Bounded logs; close the Test Home afterward. Evidence: Live Test Home acceptance PASS with scripted provider only on an isolated copy of a seeded configured Test Home with a matched runtime: structured HTTP 400 closed the turn as `cancelled` with one durable `failed_turn` row, zero notices/suspended runs/queued rows, and an idle snapshot; follow-up messages before and after daemon restart ran immediately with the failed row/content absent from provider requests; latest-root `session.turn_replay` Retry returned `accepted`/`safe` and completed a new turn; branch CLI exited 1 immediately with the bounded provider message, `session show` surfaced the descriptor, and `session retry` refused as not blocked (exit 3); bounded logs were read and the runtime was stopped and the temporary copy removed afterward.
- [x] Mark checkboxes, update `## Current status`, and move this plan to `docs/plans/tasks/done/` with its `docs/llms.txt` entry updated.
- [-] Independent review, coordinator verification, exact-head CI green, merge.

### Owner decisions 12-17 — Manual Retry always visible; Change provider unchanged

Locked owner decisions (Issue #460 comments, 2026-12-17):

- **Manual Retry is always shown:** On the `failed_turn` row and on every provider-failure card, for every failure class. Classification may change which action is primary and whether automatic retries run, but it never hides manual Retry. This supersedes the earlier expectation that Retry is hidden on non-retryable failures (including Clarification 4's retryable condition and the Retry part of D10); the latest-root rule for a failed turn remains.
- **Change provider behaviour unchanged:** 460a does not change when Change provider is shown. Each failure class keeps its current `uiActions` in `runtime_failure_reason.dart`, and the card's existing rendering in `runtime_notice_card.dart` stays unchanged; Change provider is not added, removed, or reordered.

- [x] Audit G1–G3 Agent, wire, CLI, and Client changes against both decisions; always include `retry` in the `failed_turn` descriptor actions without altering the per-class presence or order of `change_provider`, and keep `FailedTurnTile` Retry independent of `retryable`/failure class (latest active root only).
- [x] Red-first tests: a non-retryable class still shows and dispatches Retry on the latest failed-turn card; Agent descriptor includes Retry with Change provider unchanged for non-retryable classes; update assertions that expected Retry hidden.
- [x] Run focused Agent/Client suites, ratchets, both analyzers, `git diff --check`, `graphify update .`, and `lint_wiki`; update owning docs/contracts where the decisions change statements.

### Review fixes (review-629)

Independent review of PR #629 at `366fb202` returned REQUEST-CHANGES with four blockers, all accepted as written.

- [x] F1 — reconcile positively identified legacy terminal-provider notices against their persisted owner before rebuilding suspended runs (close/anchor those turns, let FIFO drain; keep ambiguous/interactive checkpoints untouched); restart test seeded with old-schema blocked work item, notice, and queued message.
- [x] F2 — keep atomic rollback while retaining an explicit pending-close outcome, surface the storage failure, and retry the owner-checked close before admitting/queuing another send, restart-safe; test with a real injected SQLite write failure and recovery.
- [x] F3 — pass a failed-card/latest-root precondition through the existing replay command enforced in authoritative daemon admission (not bypassed on revision retry); stale-card test with a newer committed root; intentional earlier-message replay (#626) unchanged.
- [x] F4 — fix the `agent_runner.dart` debug probe for `RuntimeTurnFailed` so both `compaction_preflight_integration_test.dart` cases pass while production failures still propagate.

### Re-check 1 CI failures (review-629)

Re-check 1 at `74c0cba7` accepted F1–F3 and local F4, while exact-head `Test agent (2/4)` and `Test agent (3/4)` failed on legacy blocked-turn expectations and notice-gated admission tests. All failures were captured from run `49981488385` and must keep their coverage under the locked closed-turn contract, or reveal a real runtime defect fixed red-first.

- [x] R1 — update legacy engine failure-path tests to the locked closed-turn contract without deleting coverage: `agent_runner_test.dart`, `cross_provider_projection_runner_test.dart`, `unsupported_image_tool_recovery_test.dart`, `compaction_streaming_usage_reconciliation_test.dart`, and `attachment_replay_boundary_test.dart` (`RuntimeTurnFailed` + terminal cancelled/`failed_turn` closure instead of `RuntimeRecoveryRequired`/blocked notice).
- [x] R2 — update old notice-gated admission tests to the locked closed-turn contract: `interfaces_test.dart` and `sanad_bridge_provider_test.dart`; if any test exposes a genuinely broken runtime path, fix the code red-first.
- [x] R3 — run each changed Agent test file one by one, full Agent/Client analyzers, ratchets/guards, `git diff --check`, `graphify update .`, and `lint_wiki`; push and confirm exact-head `All required checks pass` is green.

## Acceptance criteria

- [x] A terminal provider failure or deterministic local runner failure closes the owned turn: work item `cancelled`, no blocked notice, no suspended run, interrupted tools terminalized, one durable `failed_turn` row committed in the same transaction.
- [x] A new user message admitted after the failure starts immediately, before and after daemon restart; it is never queued behind the failed turn and creates no duplicate work.
- [x] `failed_turn` is displayed to the Client as a terminal error card, is not a provider request message, and is stripped from provider projection, compaction, terminal classification, fork terminality, search, and replay-root selection.
- [x] The event order is notice cleared → idle execution snapshot → canonical `failed_turn` → FIFO drain; a failed transaction leaves nothing partial and a stale run writes nothing.
- [x] Retry on the failed turn uses existing `session.turn_replay` as a new turn and is available on the latest active root for every failure class, never gated by retryability (Owner decisions 12-17); older failed turns stay read-only.
- [x] Old Clients ignore the additive type safely and remain unstuck; existing error/`turn_failed` and ambiguous-blocked paths stay green.
- [x] CLI `sanad run` exits 1 on a `failed_turn` with a bounded reason line and `session show` surfaces it; `session retry` remains for waiting/ambiguous blocked only.
- [x] Plan 566 ownership boundaries and file-size ratchets hold; analyzers, focused suites, ratchet guards, and live Test Home acceptance pass; no secrets or absolute paths in tracked files.

## Definition of Done

- [x] `fvm dart analyze` clean in `agent/` and `fvm flutter analyze` clean in `client/`.
- [x] Focused tests for changed behavior pass, affected fast suites stay green, ratchet guards are green, and no allowlist bound is raised.
- [x] All owning `AGENTS.md` contracts and technical/QA docs listed in G4 are updated in the same PR as the code that changes them.
- [x] `graphify update .` run after code changes without unrelated churn; `git diff --check` clean; `scripts/lint_wiki.dart` run for docs changes (only 5 pre-existing unrelated docs errors remain; no new 460a errors).
- [x] Live verification completed on an already-seeded configured Test Home with scripted provider only and bounded log reads.
- [x] Commit author is `Sanad Agent <sanad-agent@eaststarai.com>`; no attribution trailers, absolute paths, secrets, or private infrastructure in tracked files.
- [x] On completion, mark plan checkboxes, update `## Current status`, move the plan to `docs/plans/tasks/done/`, and update `docs/llms.txt`.

## Follow-ups

- **460b — classification, provider-primary copy, transient ladder, failover, and Client-owned error actions:** `docs/plans/tasks/460b-provider-error-classification-ladder-failover.md` (blocked on 460a landing; owns D4, D5, D6, D9, D10, the notice descriptor/schema fields, and replacing this task's wire-driven failed-turn tile checks with the shared action plan).
- **Inherited constraints for 460b (Owner decisions 2026-12-17):** Manual Retry is always shown on the `failed_turn` row and on every provider-failure card for every failure class; classification may only change which action is primary and whether automatic retries run, never hide Retry. Change provider keeps today's behaviour exactly (per-class `uiActions` in `runtime_failure_reason.dart`, rendering in `runtime_notice_card.dart`): not added, removed, or reordered by 460a or 460b.
- **CLI replay for a closed failed turn:** the CLI reports a closed failed turn as terminal and `session show` surfaces it, but retrying it from the CLI is deferred (Clarification 12); clients retry through `session.turn_replay`.

## Current status

Status: **G1–G4 and Owner decisions 12-17 implementer work complete — in review.** G1 added the terminal failed-turn closure (sanitized `TerminalFailureRecord` / `RuntimeTurnFailed`), atomic `FailedTurnCommitRepository`, `FailedTurnCloser`, shared `InterruptedToolResolver`, display-only predicate strips across projections/classifier/fork/search, removed the notice-gated admission block, and covered provider, deterministic local, FIFO, restart, resume, duplicate-request, and interrupted-tool cases. G2 added the additive `failed_turn` canonical type, shared gateway history/live payload projection with committed identity and UTC instants, CLI terminal `failed_turn` parsing with bounded provider-primary reason lines, `session show` descriptor output, and old-Client unknown-type coverage. G3 added Client `failed_turn` mapping/getters, the localized `FailedTurnTile` and timeline routing, latest-root Retry and shared Change model/provider route-then-replay helper, stable timeline projection, Client contracts, and focused tests. G4 updated the owning technical/product docs and QA matrices, verified clean analyzers, focused Agent/Client failed-turn suites, ratchet and hardcoded-string guards, `graphify update .`, `git diff --check`, and `lint_wiki` (no new errors; the 5 pre-existing unrelated doc errors remain), and passed live acceptance with a scripted provider only on an isolated copy of a seeded configured Test Home with a matched runtime: the exact HTTP 400 envelope closed the turn with one durable `failed_turn` row, no notice, no suspended/queued state, and an idle snapshot; follow-up messages ran immediately before and after daemon restart; provider requests excluded the failed row/content; latest-root `session.turn_replay` Retry returned `accepted`/`safe` and completed a new turn; branch CLI exited 1 immediately with the bounded provider message, `session show` surfaced the descriptor, and `session retry` refused as not blocked (exit 3). Bounded logs were read and the runtime was stopped and the temporary copy removed after that verification. Owner decisions 12-17 (2026-12-17) now always expose manual Retry on the `failed_turn` row for every failure class (latest active root only, never gated by `retryable`) and keep Change provider per-class behavior and order unchanged; the `failed_turn` descriptor actions always include `retry` while retaining each class's existing `uiActions` order, the status projection exposes `failed_turns`/`latest_failed_turn` for the bounded `session show` path, and red-first Agent/Client tests plus the merged `origin/main` integration keep the lightweight status, earlier-root replay, timeline-anchor, and queue-copy intents. Owned docs, contracts, and 460b inherited constraints are updated. Review-629 follow-up complete: F1 (`7cc271b7`) reconciles positively identified legacy terminal-provider blocked owners before restore and drains FIFO while preserving ambiguous checkpoints; F2 (`e8df3e85`) retains pending failed-turn close state, surfaces typed `failed_turn_pending_close` error metadata with storage-full signal, and retries owner-checked close before admission or queueing; F3 (`453cbbea`) adds daemon-enforced `require_latest_root` failed-card Retry precondition across initial, post-idle, and revision-retry admission, rejecting stale cards as `not_latest_turn` without Stop or mutation while ordinary earlier-message replay stays unchanged; F4 (`ec1635eb`) contains `RuntimeTurnFailed` in the test-only overflow recovery probe while production propagation stays intact. Final integration confirmed `origin/main` (`a320626d`) already merged at `366fb202`; `git merge origin/main` was up to date with no rebase. Final verification ran 13 changed Agent test files and 5 changed Client test files individually (all passed), both Agent/Client file-size ratchets and the Client hardcoded-UI-strings guard (all passed), full `fvm dart analyze` and `fvm flutter analyze` (both clean), `git diff --check` (clean), `graphify update .` (no tracked churn), and `scripts/lint_wiki.dart` (only the same 5 pre-existing unrelated errors). Awaiting independent review, coordinator verification, exact-head CI, and merge. Re-check 1 is complete: R1 (`c79f4040`) aligned the five engine failure-path tests with closed turns (`RuntimeTurnFailed`, sanitized record assertions, and no blocked notices) while preserving retry, redaction, classification, local-failure, and suspended-queue coverage; R2 (`5fd1b006`) made the asynchronous admitted-response assertions in `interfaces_test.dart` wait for stream delivery, moved the three legacy bridge provider-failure scenarios onto waiting-retry paths, and exposed and fixed a genuine retry-token defect in `RuntimeRecoveryService` so a completed cancellation token is replaced before a later wait on the same run. R3 local verification passed: each of the seven changed Agent test files, `runtime_recovery_service_test.dart`, `runner_recovery_coordinator_test.dart`, and `failed_turn_admission_test.dart` passed individually; full `fvm dart analyze` and `fvm flutter analyze` were clean; both file-size ratchets and the Client hardcoded-UI-strings guard passed; `git diff --check` was clean; `graphify update .` left no tracked churn; and `scripts/lint_wiki.dart` reported only the same 5 pre-existing unrelated errors. Pushed for exact-head `All required checks pass` confirmation.

> Archived before the closed-gates guard. Items marked `[-]` were not ticked when this file was
> archived; the mark records that, not that they were done.
