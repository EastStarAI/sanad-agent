---
title: "Atomic send-now and first-class steer user rows"
status: in-progress
current_gate: G4
remaining: "G1–G3 implemented; review findings B1–B3 addressed; G4 docs/QA/focused verification complete; live Test Home verification, final re-review/CI, and merge closure pending"
---

# 566 — Atomic send-now and first-class steer user rows

## Goal

The pending-steer waiting row becomes an explicit `Send now` intent that the daemon executes as one atomic transition: interrupt only the active turn, terminalize open tool calls as cancelled, and promote every pending steer into its own first-class `role: user` root message in receipt order, while ordinary steers are appended at a valid post-tool boundary as separate editable/retryable user-role rows and legacy embedded steers stay read-only compatible.

## Baseline at `main` `4876507c`

- Pending steers live in `session_pending_steers` (`agent/lib/evolution/db/schema/runtime_work_schema.dart`, `agent/lib/evolution/db/runtime/pending_input_repository.dart`) and are delivered by injecting text into a tool result (`agent/lib/engine/runtime/steer_coordinator.dart`, `SteerCoordinator.deliverPendingSteersToToolMessage`), not as an independent user-role row.
- History projection reconstructs embedded steer markers out of tool-result content and marks those rows non-replayable (`agent/lib/interfaces/platforms/sanad_gateway/handlers/session_history/session_history_projector.dart`); `agent/lib/evolution/db/message_history_identity.dart` stamps `input_kind: steer`; `agent/lib/interfaces/runtime/turn_replay_service.dart` rejects steer rows and the Client excludes them from edit/retry.
- The existing command family is `session.pending_steer_changed`, `session.pending_steer_cancel`, and `session.pending_steer_cancel_result` in `agent/lib/interfaces/platforms/sanad_gateway/protocol/canonical_events.dart`.
- Stop acknowledgement and open-tool terminalization already exist (`agent/lib/interfaces/runtime/session_stop_coordinator.dart`, `agent/lib/engine/runtime/tool_terminalization_service.dart`, `agent/lib/engine/runtime/tool_terminal_record.dart`: `cancelled` with default reason `user_stop`).
- Steer support shipped since the initial open-source commit; all changes here are additive migrations and additive protocol/capability surfaces.

## Locked decisions and scope

Owner-approved decisions (all recommended defaults accepted):

1. **Promotion scope:** `session.pending_steer_send_now` promotes **all** currently pending steers of the session in receipt order (`received_at ASC, request_id ASC`); the target `message_id` validates the request and does not discard sibling pending rows.
2. **Already-terminal target:** a target in `delivering`/`delivered` returns `already_delivered`; `cancelled`/`recovered` returns `already_cancelled`; both are idempotent no-ops with no cancellation, no re-send, and no duplicate row.
3. **Interruption boundary:** cancel the active turn only; keep ordinary FIFO queued messages intact; composer draft untouched; no stop-draft recovery.
4. **Pending-row UI:** keep the pending row layout and delete-pending control (`deletePendingMessage`); replace the waiting label with a pressable `sendNow` action (`Send now` / `أرسل الآن`); disable the action while in flight; reconcile in-flight state only on the authoritative result/change events; remove `pendingLabel` only when unused under locale-key rules.
5. **Tool closure:** open tool calls terminalize as `cancelled` with reason `user_stop`; optional additive metadata only if needed; never inject steer text into a tool result.
6. **Promoted row route:** use the current session route snapshot, text-only; no attachments, model, provider, or thinking override.
7. **Edit/retry:** promoted/steered user rows are ordinary root user rows and are editable/retryable via the existing latest-root `session.turn_replay` soft-rewind semantics (not fork, no re-injection of dropped later rows); legacy steer restrictions apply to legacy rows only.
8. **Normal steer:** stays non-interrupting (no aborting tools); appends separate user-role rows at a valid post-tool boundary; send-now is the explicit interrupt path.
9. **Acknowledgement shape:** reuse the existing `stopped` acknowledgement (with cancelled tool terminals already visible) plus the new `session.pending_steer_send_now_result` event; publication order is `stopped` → `session.pending_steer_changed` → promoted user rows → result event → next turn.
10. **Names:** command `session.pending_steer_send_now`, result event `session.pending_steer_send_now_result`, agent capability `pending_steer_send_now_v1`.
11. **Legacy embedded steers:** remain read-only compatible; no history rewrite; only new writes use first-class user rows.
12. **Multi-client:** authoritative events plus DB CAS; a second client receives no-op/conflict; receipts are retained with session state; client locks are never authoritative.
13. **Compatibility:** new client against an old daemon sees no capability → renders the previous non-interactive pending label and never composes a client-side fallback command; an old client safely ignores the additive result event.
14. **Tracked plan:** this plan is required; implementation follows in ordered gates G1–G4.

Out of scope:

- No client-side stop-first → stop-draft-recovery → resend composition; never call `stop`, draft recovery, `steer`, or send-message to emulate send-now.
- No rewrite or backfill of legacy embedded steers in `state.db`; legacy rows stay read-only and non-replayable.
- No UI redesign beyond the pending label/action; no new pending-row dialog, banner, or layout.
- No attachment steer scope; promoted rows remain text-only; steer attachment rejection stays as today.
- No new interrupt event name beyond the reused `stopped` acknowledgement and the result event.
- No provider-native steering channel injection, no queue coalescing/summarization/dropping, and no turn-fork semantics for edit/retry.
- This docs-only plan PR changes no code, tests, or products.

## Reference grounding

The design was derived from a completed read-only study and keeps only source-neutral behavior in tracked files. Adopted patterns: a steer as a first-class user-role row, appended at a valid post-tool boundary; ticketed/durable admission and receipt; interrupt that cancels the current turn only while queued FIFO work continues; explicit cancelled tool terminal results so transcript pairing stays valid; idempotent exact retry with an explicit conflict outcome; latest-root replacement guarded by revision/CAS. Adapted patterns: one dedicated session-scoped command with a durable receipt/CAS and distinct result event; promotion of all pending rows in receipt order (not newest-only); promoted rows are ordinary replayable root rows, not restricted to a target run. Rejected patterns: provider-native steer injection into tool output as storage identity; stop-draft-recovery/resend composition; client-held locks as authority; service-wide close/suspend concepts; non-interrupting steer as the answer to send-now.

External reference identities, paths, and revisions remain in the ignored local evidence store. No shared `.sanad-evidence` TSV row was added, modified, or replaced by this plan.

## Execution gates

### G0 — Plan intake

- [ ] This docs-only PR merges with only `docs/plans/tasks/566-atomic-send-now-and-steer-user-rows.md` and `docs/llms.txt`; plan number 566 is confirmed free on `main` and open PRs.
- [ ] Reconfirm the baseline anchors on then-current `main` before G1; record any drift.

### G1 — Protocol, capability, and command routing

- [x] Add `session.pending_steer_send_now` and `session.pending_steer_send_now_result` constants in `agent/lib/interfaces/platforms/sanad_gateway/protocol/canonical_events.dart` and classify the command as session-scoped in `agent/lib/interfaces/platforms/sanad_gateway/protocol/canonical_command_translator.dart`.
- [x] Add capability `pending_steer_send_now_v1` to `AgentCapabilities` wire JSON (`agent/lib/interfaces/platforms/sanad_gateway/capabilities.dart`) and parse it in `client/lib/features/devices/domain/models/capability.dart`; existing capability loading/negotiation in `agent/lib/interfaces/platforms/sanad_gateway/capabilities_loader.dart` already round-trips additive capability names and needed no production change (covered by `agent/test/interfaces/capabilities_loader_test.dart`).
- [x] Define payloads: command `{type, request_id, session_id, message_id}` with no text, attachments, stop, draft-recovery, or resend fields; result `{type, request_id, session_id, target_message_id, outcome, interrupted_turn_id, stopped_tool_call_ids, promoted[], error}` where `outcome` is `promoted | already_delivered | already_cancelled | not_found | error`, each `promoted` entry carries `message_id`, `turn_id`, `request_id`, `role: user`, `input_kind: root_turn`, `replay_eligible: true`, and errors use codes `pending_steer_not_found`, `pending_steer_unsupported`, `session_not_found`, `invalid_request`, `storage_unavailable`, `request_conflict` without leaking text or secrets.
- [x] Route local and cloud paths through `sanad_protocol_bridge.dart`, `local_daemon_server_platform.dart`, and `server_sanad_gateway_platform.dart` to a thin handler (new handler under `agent/lib/interfaces/platforms/sanad_gateway/handlers/` or an extension of the session control handler) that validates, invokes the runtime entry point, and publishes the result.
- [x] Tests/fixtures: command/result round-trip and protocol fixtures, session-scoped classification, capability negotiation for old/new Client × daemon combinations, error code mapping, local and cloud bridge routing, old Client safely ignoring the additive result event, new Client issuing no command when the capability is absent.
- [x] Owning gateway contract updated where laws change (`agent/lib/interfaces/platforms/sanad_gateway/AGENTS.md`).

### G2 — Agent runtime, atomic transition, separate steer user rows, tool cancellation, persistence

- [x] Add the `sendPendingSteerNow` runtime entry point in `agent/lib/interfaces/runtime/session_run_orchestrator.dart`, serialized on `SessionStopCoordinator`'s per-session operation chain shared with pending-steer cancel and full stop; validate session, target row, and receipt; return the no-op outcomes of decision 2 without stopping or mutating anything.
- [x] Parameterize the stop path in `agent/lib/interfaces/runtime/session_stop_coordinator.dart` and orchestration helpers (`session_send_now_coordinator.dart`, `session_run_orchestrator.dart`, `session_turn_executor.dart`) so send-now interrupts only the active turn/request (or clears suspended recovery without a live run): preserve ordinary queued events and messages, leave the composer draft alone, and perform no stop-draft recovery; existing `session_input_classifier.dart` classification needed no production change.
- [x] Terminalize every executing tool call through `agent/lib/engine/runtime/tool_terminalization_service.dart` / `commitToolTerminals` with `status: cancelled`, reason `user_stop`, persisting paired cancelled tool results; reuse `agent/lib/engine/runtime/tool_terminal_record.dart`; add optional additive metadata only if needed; never inject steer text into tool output.
- [x] Replace new-write tool-result injection in `agent/lib/engine/runtime/steer_coordinator.dart` (`deliverPendingSteersToToolMessage`) with separate user-role rows: each drained steer is appended as its own `role: user`, `input_kind: root_turn`, `replay_eligible: true` row at the next valid post-tool boundary; normal steer remains non-interrupting; late steers append as separate user rows; retain legacy marker parsing read-only. Update `agent/lib/engine/agent_runner.dart` (steer APIs, idempotent `commitUserMessage` by `request_id`, drain/commit hooks, steer channel note), `agent/lib/engine/runtime/runner_steer_callbacks.dart`, and `agent/lib/engine/runtime/steer_coordinator.dart`; the existing `runner_stream_coordinator.dart` root commit boundary and `message_history_identity.dart` legacy `isSteer` handling already satisfied this without further production diff.
- [x] Promote all currently pending rows in receipt order (`received_at ASC, request_id ASC`), reusing each pending canonical `message_id` (allocate if absent) and giving each its own root `request_id` and `turn_id`; use the current session route snapshot, text-only; dispatch the first promoted message as the next turn and queue the rest ahead of older queued normal work in order.
- [x] Additive persistence migration: extend `agent/lib/evolution/db/schema/runtime_work_schema.dart` with pending-steer promotion columns/delivery mode and a durable send-now receipt keyed `(session_id, request_id)`; update schema snapshots/fixtures. Extend `agent/lib/evolution/db/runtime/pending_input_repository.dart` with atomic promote/CAS and receipt lookup, exact-retry idempotency, and `request_conflict` for reused `request_id` with a different target; add the transaction-aware promotion in `agent/lib/evolution/db/runtime/pending_steer_send_now_coordinator.dart` composing `session_execution_state_coordinator.dart` primitives to commit tool terminals, root user history rows/identities, pending terminal state, execution state/recovery snapshot, and receipt in one SQLite transaction; rollback leaves all pending rows retryable; restart reconciliation never re-sends promoted/delivered/unknown rows.
- [x] Publish authoritative events only after commit, in order: existing `stopped` acknowledgement with cancelled tool terminals visible (reason remains `user_stop`, optional additive `interrupted_for`), `session.pending_steer_changed` removals/state updates, normal canonical user rows for each promoted root in receipt order, `session.pending_steer_send_now_result`, then normal next-turn dispatch through `_drainNextQueuedEvent` / `_runTurn`.
- [x] History and replay boundaries: the existing `agent/lib/interfaces/platforms/sanad_gateway/handlers/session_history/session_history_projector.dart` emits normal user wire fields for new rows while the legacy embedded split stays read-compatible; the existing `agent/lib/interfaces/runtime/turn_replay_service.dart` and `agent/lib/interfaces/platforms/sanad_gateway/handlers/session_turn_replay_command_handler.dart` root-row admission accepts new root rows while rejecting legacy steer rows only; update `agent/lib/evolution/models/pending_steer_record.dart` and migration registration as required.
- [x] Agent tests with a scripted/fake provider (no live model calls): atomic interrupt + tool cancellation + promotion order with per-turn provider prompt association, normal steer non-interrupting append and canonical user-row publication at post-tool boundary, late steer row, already-delivered/already-cancelled no-ops, concurrent delivery CAS and reserve-vs-promote CAS, idempotent exact retry, `request_conflict`, transaction rollback finalization and retry, suspended waiting/blocked recovery send-now, cancel/stop race serialization, legacy null-`message_id` pending rows, restart reconciliation, legacy read compatibility, replay eligibility new vs legacy, cancelled terminal shape, schema snapshot/migration fixtures across the named focused suites.
- [x] Owning Agent contracts updated where laws change (`agent/lib/interfaces/runtime/AGENTS.md`, `agent/lib/engine/runtime/AGENTS.md`, `agent/lib/evolution/db/AGENTS.md`, `agent/lib/evolution/db/runtime/AGENTS.md`).

### G3 — Client intent, UI, localization, projections, edit/retry eligibility

- [x] Add `ConversationCommands.sendPendingSteerNow({sessionId, messageId, requestId})` in `client/lib/features/conversations/data/transport/conversation_commands.dart`; it sends only `session.pending_steer_send_now`.
- [x] Update `client/lib/features/conversations/presentation/bloc/session_messages_cubit.dart` and `session_intervention_coordinator.dart` to be intent-only: one command per press, in-flight state per target, no optimistic stop/resend, no call to stop, steer, draft recovery, or message send; reconcile solely from `session.pending_steer_send_now_result`, `session.pending_steer_changed`, and `stopped` events.
- [x] Update `client/lib/features/conversations/domain/stores/pending_steer_projection.dart` and `client/lib/features/conversations/domain/models/pending_steer_record.dart` for promotion removal and no-op/error result outcomes; in-flight state clears only on the authoritative result/change event.
- [x] Update `client/lib/features/conversations/presentation/widgets/user_message_tile.dart` and `event_tile.dart`: preserve pending layout and delete-pending control; pending waiting label becomes a pressable `sendNow` action (`Send now` / `أرسل الآن`), disabled in flight; when the capability is absent render the previous non-interactive `pendingLabel` with no action; promoted rows render as normal user tiles with existing edit/retry controls. Add `sendNow` to `client/lib/l10n/app_en.arb` and `app_ar.arb`; remove `pendingLabel` only if no other reference remains and locale-key tests permit; keep `deletePendingMessage`.
- [x] Edit/retry eligibility: `client/lib/features/conversations/domain/models/canonical_event.dart` and `client/lib/features/conversations/data/transport/conversation_event_handler.dart` treat promoted/steer new root rows as replayable root turns via existing latest-root `session.turn_replay` soft rewind, keeping legacy steer rows excluded and `confirmed_drop_steers` legacy-only; `brain_activity_view.dart` latest-root selection includes the new rows without changing fork or re-injection behavior.
- [x] Client tests: unit/bloc/widget coverage for command payload, disabled in-flight action and authoritative reconciliation, capability-absent fallback and old-daemon no-fallback composition, pending row action/delete/layout, composer draft untouched, no-op/error result handling, multi-client reconciliation from events, promoted row normal tile and edit/retry eligibility, legacy steer non-replayable, en/ar locale parity.
- [x] Owning Client contracts updated where laws change (`client/lib/features/conversations/AGENTS.md`, `domain/AGENTS.md`, `presentation/AGENTS.md`).

### G4 — Documentation, QA, live verification, and closure

- [x] Update `docs/technical/communication_protocols.md` (command, result, capability, errors, ordering, separate steer rows, legacy compatibility), `docs/technical/agent_database_schema.md` (additive columns, receipt table, migration, history identity), `docs/technical/message_turn_replay_protocol.md` (replayable new root rows vs legacy steer rows, latest-root soft rewind), and `docs/technical/agent_runtime.md` (atomic send-now sequence, tool cancellation, queue preservation, separate steer rows).
- [x] Update QA matrices: `docs/qa_maintenance/task36_authoritative_steer_queue_stop_recovery_matrix.md`, `docs/qa_maintenance/cli_session_observability_intervention_qa.md`, and `docs/qa_maintenance/conversation_tool_groups_and_compact_window_qa.md`; `docs/llms.txt` already carries this plan from G0 and gains any new subsystem/guide entry introduced.
- [ ] Live verification on an already-seeded, configured Test Home with a matched `sanad-dev` workspace runtime and a deterministic/scripted provider only (no live paid model calls): run a slow scripted tool turn, queue two pending steers, press `Send now`/`أرسل الآن` from Client A, and verify one atomic transition, `stopped` plus cancelled tool terminal (`cancelled`, `user_stop`), two separate `role: user` root rows in receipt order, pending rows removed, next turn started, composer draft untouched, Client B reconciling from events, duplicate/parallel intent returning a no-op, edit/retry enabled on the latest promoted root row running latest-root soft rewind (earlier promoted rows stay ordinary readable rows without controls once a later root exists), a legacy embedded steer still readable, no-capability daemon rendering the non-interactive label with no command sent, and restart/recovery not re-sending promoted rows; keep bounded logs and DB inspection clean.
- [x] Verification: `fvm dart analyze` in `agent/`, `fvm flutter analyze` in `client/`, focused affected suites plus the affected fast suite, no file-size ratchet bound raised (allowlisted entries only lowered where files shrank), and `graphify update .` if code changed; bounded output preserving exit status.
- [ ] Independent review, coordinator verification, exact-head CI green, merge; then mark this plan done and move it to `docs/plans/tasks/done/` per the PR lifecycle.

## Shared invariants

Every gate must leave all of these true:

- **Atomic single command:** one session-scoped daemon command owns classification, interruption, tool closure, promotion ordering, persistence, and receipts; no multi-command client choreography can produce it.
- **Intent-only Client:** the Client sends only target `message_id` and `request_id`; it never sends text, stop, steer, draft recovery, or resend payloads and never optimistically mutates authoritative state.
- **No re-delivery or rollback of model-facing content:** pending steer text is never rolled back into a model recovery/resend, never re-sent by restart, and never injected into tool-result content for new writes.
- **Separate user-role rows:** every promoted or steered message becomes its own `role: user`, `input_kind: root_turn`, `replay_eligible: true` row in receipt order; tool results contain only genuine tool output.
- **Editable and retryable:** a new promoted/steered row uses existing latest-root `session.turn_replay` soft-rewind with replacement while it is the session's latest replayable root; earlier roots remain ordinary readable rows without edit/retry controls, no fork and no re-injection of dropped later rows, and legacy steer rows remain read-only compatible and excluded.
- **Idempotency:** receipts keyed `(session_id, request_id)` make exact retries safe; terminal targets return no-op outcomes; reused `request_id` with another target returns `request_conflict`; CAS prevents double promotion.
- **Forward/backward compatibility:** additive protocol, capability, schema migration, and event; old Clients ignore the result event safely; new Clients gate the action on `pending_steer_send_now_v1` and never compose a fallback.

## Verification protocol

- **Deterministic daemon tests:** scripted/fake provider drives a slow tool turn, pending steer drains, active-turn interruption, tool terminalization, promotion ordering, CAS/idempotency/conflict, and restart reconciliation without network or paid model calls.
- **Client unit/bloc/widget tests:** synchronous command captures prove single-command intent and absence of stop/steer/resend commands; widget tests prove action label, disabled-in-flight state, delete preservation, capability-hidden fallback, and promoted-row edit/retry; projection tests prove reconciliation only from authoritative events.
- **Protocol fixtures:** canonical command/result JSON fixtures and capability negotiation matrices for old/new Client × daemon.
- **Live Test Home acceptance:** already-seeded configured Test Home (never an empty Home) with matched `sanad-dev` runtime and scripted provider; the full G4 scenario above with bounded agent/client log windows and DB row checks; close the Test Home afterward.

## Acceptance criteria

- [ ] Pressing `Send now`/`أرسل الآن` on a pending steer row emits exactly one `session.pending_steer_send_now` carrying only `request_id`, `session_id`, and `message_id`; no stop, steer, draft-recovery, or resend command is emitted.
- [ ] The daemon executes one atomic transition: active turn cancelled only, FIFO queued normal messages preserved, open tools terminalized `cancelled`/`user_stop`, one `role: user` `root_turn` `replay_eligible: true` row per pending steer in `received_at ASC, request_id ASC` order, pending rows terminal/promoted, receipt stored; a failed transaction leaves all pending rows retryable.
- [ ] Authoritative event order is `stopped` (cancelled tool terminals visible) → `session.pending_steer_changed` → promoted user rows → `session.pending_steer_send_now_result` → next turn.
- [ ] Exact retry with the same `(session_id, request_id)` returns the stored outcome with no second interruption or promotion; same `request_id` for a different target returns `request_conflict`; `delivering`/`delivered` returns `already_delivered`; `cancelled`/`recovered` returns `already_cancelled`; unknown or other-session target returns `pending_steer_not_found`; no-op/error outcomes mutate nothing.
- [ ] Normal steer remains non-interrupting and appends separate user-role rows at a valid post-tool boundary; new writes emit no steer text in tool results; legacy embedded steers stay readable, non-replayable, and unmodified.
- [ ] A promoted or steered new row is editable/retryable through latest-root `session.turn_replay` soft rewind when it is the latest replayable root; earlier root rows stay ordinary readable rows without those controls, and legacy steer rows remain excluded.
- [ ] Pending-row UI preserves layout and delete control, shows the pressable localized `sendNow` action, disables it in flight, reconciles only on authoritative events, and leaves the composer draft untouched.
- [ ] Capability gating holds: old daemon renders the non-interactive pending label and receives no command; old Client ignores the additive result event safely.
- [ ] Multi-client: parallel or second intent receives no-op/conflict and every client reconciles to the same authoritative rows from events.
- [ ] Restart/recovery never re-sends promoted/delivered rows and the additive migration preserves existing `state.db` history.
- [ ] Analyzers and focused suites are green with red-before/green-after evidence where behavior changes; live Test Home acceptance passes with scripted provider only.

## Definition of Done

- [ ] `fvm dart analyze` clean in `agent/` and `fvm flutter analyze` clean in `client/` for each gate PR.
- [ ] Focused tests for changed behavior pass, existing focused suites stay green, and no file-size ratchet bound is raised.
- [ ] Owning documentation and contracts are updated in the same PR as each code change: relevant `AGENTS.md` sections plus `docs/technical/communication_protocols.md`, `docs/technical/agent_database_schema.md`, `docs/technical/message_turn_replay_protocol.md`, `docs/technical/agent_runtime.md`, the named QA matrices, and the `docs/llms.txt` entry.
- [ ] Graph maintenance: run `graphify update .` when code changes and the repository graph exists, without unrelated churn.
- [ ] Live verification on an already-seeded configured Test Home with scripted provider only, with bounded log reads and clean shutdown.
- [ ] Commits and PR text carry no AI attribution lines; author identity is `Sanad Agent <sanad-agent@eaststarai.com>`; no absolute paths, secrets, or private infrastructure in tracked files.
- [ ] This plan's gate checkboxes and `Current status` update as each gate closes; on completion move the plan to `docs/plans/tasks/done/` and update `docs/llms.txt` accordingly.

## Current status

Current gate: **G4** — implementation, documentation, QA matrices, and focused verification for G1–G3 and the code/doc portions of G4 are complete in the single `feat/566-atomic-send-now-steer-rows` branch. Agent and Client analyzers are clean; focused Agent/Client suites, schema snapshot fixtures, localization/UI-string guards, and file-size ratchet guards pass (allowlisted ratchet entries were only lowered, never raised). Independent review findings B1–B2, W1–W3, and S1–S3 were addressed with focused regression tests and documentation updates; the follow-up re-review confirmed them and found the B3 orphaned `root_precommitted` marker regression, which is now fixed by clearing the marker on every work-item cancellation/deletion/cleanup path, reconciling stale markers on later turn commits, and hardening unexpected cleanup-failure recovery with focused stop/delete/restart/race tests. Remaining before closure: live Test Home acceptance with a matched `sanad-dev` runtime and scripted provider, final independent re-review, exact-head CI, and merge; the plan stays in `docs/plans/tasks/` until closure.
