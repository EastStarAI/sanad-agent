---
title: "Steer attachment delivery and refusal on first-class user rows"
status: in_progress
current_gate: G7
remaining: "G7"
---

# 622 — Steer attachment delivery and refusal on first-class user rows

## Goal

An attachment-bearing input that the daemon classifies as a steer keeps its files: the pending steer records its ordered attachment ids, delivery and atomic Send-now promotion claim the staged `user_attachments` rows into the #566 first-class `role: user` root row in the same transaction, history projection returns those attachments, explicit attachment-bearing steer commands return one correlated typed refusal instead of a silent drop, stop/restart recovery preserves the attachment metadata, and a refused Client send keeps its draft attachments.

## Baseline at `main` `d5d07305`

- Plan 566 is merged: normal and promoted steers are separate `role: user`, `input_kind: root_turn`, `replay_eligible: true` root rows (`agent/lib/engine/runtime/steer_coordinator.dart`, `agent/lib/interfaces/runtime/session_turn_steer_delivery.dart`, `agent/lib/evolution/db/runtime/pending_steer_send_now_coordinator.dart`); legacy embedded `steer_messages` remain read-only; Send now promotes every pending steer in one transaction; Stop/Delete restore text to the persisted draft (`agent/lib/evolution/db/runtime/stop_draft_recovery_capture.dart`).
- The steer admission path still persists text only: `session_pending_steers` has no attachment column (`agent/lib/evolution/db/schema/runtime_work_schema.dart`), `SessionSteerAdmissionCoordinator.admit` calls `insertPending(text: text)` and `agentRunner.steerEvent(text)` without attachment ids, and `SessionInputClassifier.classify` requires non-empty text (`steerActionable`).
- The canonical translator silently returns `null` for explicit attachment-bearing `steer` / `think` + `mode: steer` (`agent/lib/interfaces/platforms/sanad_gateway/translators/canonical_to_agent.dart`).
- `StopRecoveryItem` carries text only (`agent/lib/evolution/models/stop_recovery_outcome.dart`), and pending/queued recovery does not snapshot still-staged attachment metadata.
- The Client composer already keeps `draftAttachments` when a send is refused (`accepted == false`) and shows `DraftAttachmentErrorKind.sendFailed`; explicit steer refusal has no typed wire outcome today.

## Locked decisions and scope

Owner decisions (12-15/16) and the studied recommendation:

1. **Focused PR on Plan 566's row shape:** attachment-bearing steers use #566's ordinary root user row (`role: user`, `input_kind: root_turn`, `replay_eligible: true`) after the tool batch; no marker-channel retention and no legacy `steer: true` / `input_kind=steer` row semantics for new writes.
2. **Salvage PR #538, do not merge it:** port PR #538's attachment claim/store helpers, attachment recovery snapshot, explicit-steer refusal, and client draft-retention checks onto current `main`; PR #538 stays untouched and the coordinator closes it after this lands.
3. **Persistence and atomicity:** extend `session_pending_steers` with an additive nullable `attachment_ids` JSON column and carry the ordered ids on `PendingSteerRecord` / `session.pending_steer_changed`; claim staged `user_attachments` rows inside the existing delivery and Send-now promotion transactions via `AttachmentStore.claimAdmissionRows`, rolling back the whole commit on any claim mismatch.
4. **Queued promotion:** a queued message promoted to a steer keeps its admitted ids from the durable work-item payload (`eventMetadata.payload.attachment_ids`); the Client `steer` promotion command stays text-only because an explicit `steer` command never carries `attachment_ids`.
5. **Explicit steer refusal:** an explicit `steer`, `session.steer`, or `think` with `mode: steer` that includes `attachment_ids` (or an invalid attachment list) is refused once at both gateway ingresses with one correlated typed `error` carrying code `steer_attachments_unsupported`; nothing is admitted, queued, started, or widened into a turn. A file reaches a steer only as an ordinary admitted `think` that the daemon classifies as a steer.
6. **Recovery metadata:** Stop, pending-delete, and restart recovery outcomes carry additive staged-attachment metadata per item (`attachments`), and pending rows keep their `attachment_ids` across `recovered`; text-only clients/outcomes stay valid. One-use recovery grants and composer restored-file re-admission from PR #538 are a tracked follow-up.
7. **No compatibility or migration work for never-shipped behavior:** no backfill of legacy text-only pending rows, no legacy draft-blob migration, no compatibility shims for unshipped attachment-recovery shapes; only additive schema/protocol fields that current shipped clients ignore safely.
8. **Issue #513 text:** the issue's "text-only steer anchoring must not move" clause is superseded by Plan 566's separate user rows; "the queued-panel Steer action sends the attachment ids" is satisfied by server-side resolution from the durable queued work-item payload under decision 5.
9. **Out of scope (Follow-ups):** PR #538's `attachment_recovery_grants` one-use grant lifecycle, `session.stop_recovery_ack_result`, metadata-only recovery re-admission, composer restored-file previews/pause UX, hosted mixed restored+new bytes refusal; orphan staged-row sweep; broader draft attachment ownership beyond refused-send retention.
10. **Tracked plan:** this file is the single source of truth; execute G1-G4 in order, tick each gate's checklist with evidence, and commit/push each closed gate to the Draft PR for Issue #513.

## Gates

### G0 — Task plan and Draft PR

- [x] Confirm plan number `622` is free on `main` and in open pull requests (renumbered from `621` after `main` shipped Plan 621 in PR #623); write this task file with goal, locked decisions, gates, acceptance criteria, Definition of Done, and follow-ups.
- [x] Commit the plan on `fix/513-steer-attachments`, push, and open a Draft PR with `Closes #513` and mandatory `type/*`, `comp/*`, and `size/*` labels.

### G1 — Pending-steer attachment identity and admission

- [x] Red-first tests fail before implementation for: ordered `attachment_ids` round-trip on `insertPending`/`find` and `toPayload`; attachment-only auto-intent input remains steer-actionable; queued promotion copies ids from the work-item payload; schema snapshot reflects the additive column.
  - Red-before (lib stashed, tests kept): `pending_input_repository_test.dart:490 No named parameter with the name 'attachmentIds'`; `steer_coordinator_test.dart:57 No named parameter with the name 'attachmentIds'`; `session_execution_state_coordinator_test.dart:257 Method not found: 'queuedSteerAttachmentIds'`; `pending_steer_send_now_test.dart:2598 The getter 'attachmentIds' isn't defined for the type 'PendingSteerRecord'` (all exit 1).
- [x] Add additive `attachment_ids` column to `session_pending_steers`; add `attachmentIds` to `PendingSteerRecord` (row parse + additive payload); write on `insertPending` and `promoteQueuedToPendingSteer`.
- [x] Resolve steer ids from `turnRequest.metadata['attachment_ids']` for auto-intent steers and from the queued work-item payload for queue promotion (`steerFiles` helper in `session_queue_coordinator.dart`); include attachments in `steerActionable`; pass ids through `SessionSteerAdmissionCoordinator.admit` to `steerEvent`.
- [x] Regenerate the four agent schema snapshot fixtures; focused tests green; tick and commit/push.
  - Green: `fvm dart analyze` clean; `agent_state_schema_snapshot_test.dart` 11 passed; focused tests `pending_input_repository_test.dart` 9, `steer_coordinator_test.dart` 3, `session_execution_state_coordinator_test.dart` 4, `pending_steer_send_now_test.dart` 21 passed; `file_size_ratchet_guard_test.dart` 3 passed.

### G2 — Atomic delivery claim on #566 root rows

- [x] Red-first tests fail before implementation for: an attachment steer delivers a `root_turn` user row carrying the admitted attachments when the tool batch completes; a missing/mismatched claim rolls the whole commit back, keeps the steer pending, and leaves the turn answering; `user_attachments` rows become `attached` with the delivered `message_id` and no `staged` row remains; Send-now promotion claims each pending row's attachments in its single transaction and the anchor dispatch payload carries `attachment_ids`; history projection returns `attachments` on the delivered steer row.
  - Red-before: `attachment_store_test.dart:637 The method 'claimAdmissionRows' isn't defined`; `steer_coordinator_test.dart:5 Error when reading 'lib/evolution/attachments/steer_attachment_claim.dart'`; `pending_steer_send_now_coordinator_test.dart:782 No named parameter with the name 'attachmentStore'`; `pending_steer_send_now_test.dart:292 No named parameter with the name 'attachmentStore'` (all exit 1).
- [x] Port `AttachmentStore.claimAdmissionRows` (used by `claimAdmissionAndPersist` too) and add the root-row claim validator (`steer_attachment_claim.dart`, adapted from PR #538 to `root_turn` identity).
- [x] Carry ordered `attachmentIds` on `SteerCoordinator.PendingSteer`; build root rows with loaded `UserAttachment`s; keep attachment-steer delivery failures steer-local while text-only semantics stay unchanged.
- [x] Extend `commitPendingSteerDeliveryInTransaction` to claim staged rows for root-row placements inside the transaction and add the matching store plumbing; extend Send-now promotion (`PendingSteerSendNowCoordinator`) to build root rows with attachments, claim rows, and include `attachment_ids` in the anchor work-item payload.
- [x] Verify `SessionHistoryProjector` emits `attachments` for the root row via the existing user branch; focused tests green; tick and commit/push.
  - Green: `fvm dart analyze` clean; `attachment_store_test.dart` 12 passed; `steer_coordinator_test.dart` 7 passed; `pending_steer_send_now_coordinator_test.dart` 13 passed; `pending_steer_send_now_test.dart` 24 passed; `file_size_ratchet_guard_test.dart` 3 passed. Extracted `RunnerPendingSteerBridge` and lowered `agent_runner.dart` allowlist bound `1951 -> 1875`.

### G3 — Explicit steer refusal, recovery metadata, and Client retention

- [x] Red-first tests fail before implementation for: explicit `steer`, `session.steer`, and `think` + `mode: steer` with `attachment_ids` each return one correlated `error` with `code: steer_attachments_unsupported` and mutate nothing; stop, pending-delete, and restart recovery items include staged attachment descriptors and recovered pending rows keep `attachment_ids`; a refused Client send with attachments keeps `draftAttachments` and reports the localized failure.
  - Red-before: `pending_input_repository_test.dart:513 The getter 'attachments' isn't defined for the type 'StopRecoveryItem'`; `sanad_bridge_test.dart` explicit attachment-bearing steer refusal (`Expected: true / Actual: <false>`); `server_sanad_gateway_platform_security_test.dart` cloud explicit steer ingress (`Expected: an object with length of <1> / Actual: []`); `local_gateway_transport_test.dart` attachment-bearing steer refused once over local WS (`Expected: an object with length of <1> / Actual: []`) (all exit 1). Client draft-retention assertion is a baseline lock for already-shipped behavior per the plan baseline.
- [x] Add `CanonicalToAgent.isAttachmentBearingSteer` and the single `buildSteerAttachmentRefusal` owner in `protocol/steer_attachment_refusal.dart` invoked before translation at both gateway ingresses; share `SessionCommandOutcomePublisher.steerRefusalPayload` with `steerRejected`; keep `translate` returning `null` as the fail-closed guard.
- [x] Add `StopRecoveryAttachment` and `recoveryAttachmentsForAdmission`; attach additive metadata in `StopDraftRecoveryCapture` (Stop and pending-delete), `PendingInputRepository` recovered-item append, and `reconcileAfterRestart`.
- [x] Add the Client draft-retention regression test for a refused attachment send (existing behavior locked) and surface the localized failure; no unshipped recovery-grant/composer-restore UX.
- [x] Focused tests green; tick and commit/push.
  - Green: `fvm dart analyze` targeted changes clean; `pending_input_repository_test.dart` 13 passed; `sanad_bridge_test.dart` 55 passed; `server_sanad_gateway_platform_security_test.dart` 35 passed; `local_gateway_transport_test.dart` 25 passed; `conversation_input_cubit_test.dart` 50 passed (client).

### G4 — Documentation, contracts, and verification

- [x] Update owning documentation in the same PR: relevant `AGENTS.md` sections, `docs/technical/communication_protocols.md` (`session.pending_steer_changed` additive `attachment_ids`, `steer_attachments_unsupported` refusal, recovery item `attachments`), `docs/technical/agent_database_schema.md` (`session_pending_steers.attachment_ids`), `docs/technical/agent_runtime.md`, the task36 steer/queue/stop-recovery QA matrix, and `docs/plans/tasks/done/77e3-attachment-admission-and-model-projection.md` supersession note.
- [x] Run `fvm dart analyze` in `agent/` and `fvm flutter analyze` in `client/`; run each changed focused test file in its own process; run the schema snapshot test and both file-size ratchet guards; lower any allowlist bound for files that shrank and make no bound larger.
  - Green: analyzers clean in both packages; `agent_state_schema_snapshot_test.dart` 11 passed; agent and client `file_size_ratchet_guard_test.dart` 3 passed each; every changed focused test file green in its own process: `session_execution_state_coordinator_test.dart` 4, `attachment_store_test.dart` 12, `steer_coordinator_test.dart` 7, `pending_steer_send_now_coordinator_test.dart` 13, `pending_input_repository_test.dart` 13, `pending_steer_send_now_test.dart` 24, `sanad_bridge_test.dart` 55, `server_sanad_gateway_platform_security_test.dart` 35, `local_gateway_transport_test.dart` 25, `conversation_input_cubit_test.dart` 50. Ratchet allowlist bounds lowered for `session_execution_state_coordinator.dart` (1094 -> 1033) and `session_run_orchestrator.dart` (1453 -> 1452); no bound raised.
- [x] Graph maintenance: `graphify-out/graph.json` is absent in this worktree (the `graphify` CLI exists, but there is no repository graph to update), so no graph update was applicable and no unrelated graph churn was introduced.
- [x] Final verification sweep of all acceptance criteria, tick, commit and push the closing gate.

### G5 — Review fixes (review-624)

- [x] Finding 1: stage late-steer assistant supersession in the same history transaction as delivery and restore the prior in-memory message on rollback; add a red-first test reading durable history immediately after the delivery commit.
  - Red-before: `steer_coordinator_test.dart:196` late steer stages assistant supersession (`Expected: true / Actual: <false>`); `pending_steer_send_now_test.dart:1614` durable assistant metadata before next provider step (`Expected: true / Actual: <null>`) (both exit 1).
  - Green: `fvm dart analyze` clean; `steer_coordinator_test.dart` 9 passed; `pending_steer_send_now_test.dart` 25 passed; `file_size_ratchet_guard_test.dart` 3 passed; `agent_runner.dart` ratchet bound lowered `1875 -> 1874`.
- [x] Finding 2: isolate ordinary steer delivery failures per steer so a bad attachment steer cannot block valid text or attachment steers behind it; keep each steer transaction atomic and keep Send-now batch all-or-nothing; add red-first coverage for bad attachment steer followed by valid text and valid attachment steers.
  - Red-before: `steer_coordinator_test.dart:262` ordinary steer delivery isolates bad attachment (`Expected: <2> / Actual: <0>`); `pending_steer_send_now_test.dart:1669` timed out waiting for valid steers delivered after bad attachment refusal (both exit 1).
  - Green: `fvm dart analyze` clean; `steer_coordinator_test.dart` 10 passed; `pending_steer_send_now_test.dart` 26 passed; `pending_steer_send_now_coordinator_test.dart` 13 passed (Send-now batch rollback remains all-or-nothing).
- [x] Finding 3: buffer the durable pending record's attachment ids, reject conflicting same-request retries instead of reinterpreting them, and validate the persisted root against the reserved durable list inside the delivery transaction; add red-first reordered-list and short-list retry tests.
  - Red-before: `pending_steer_send_now_test.dart:1785` reordered/short retry timed out waiting for reordered retry rejected; `pending_steer_send_now_test.dart:1926` delivery commit durable mismatch (`Expected: PendingSteerState.pending / Actual: PendingSteerState.delivered`) (both exit 1).
  - Green: `fvm dart analyze` clean; `pending_steer_send_now_test.dart` 28 passed.
- [x] Finding 4: add captured-provider-request tests for a queued file promoted through the text-only Steer action and for a Send-now two-root batch with distinct files including an attachment-only root; assert each file appears once in order on its own user row, with one batch call/answer and no earlier disclosure.
  - Red-before: coverage-only finding; `_ScriptedAdapter` recorded text only, so no provider-request attachment assertion existed. The new captured-request assertions passed against the reviewed implementation with no production defect.
  - Green: `fvm dart analyze` clean; `pending_steer_send_now_test.dart` 30 passed.
- [x] Finding 5: run `agent/test/interfaces/interfaces_test.dart` locally first, fix the real failures (not the expectations unless the contract genuinely changed and is explained here), and require the stable CI aggregate green on the updated head; remove the trailing blank line at `agent/lib/evolution/db/runtime/session_execution_state_coordinator.dart:1032`.
  - Red-before: local `agent/test/interfaces/interfaces_test.dart` run exited 1 with 81 passed and 2 failed: `SessionRunOrchestrator routes steer into the active runner with identity metadata` (`:2057`) and `persisted ask-user answer completes durable work before final delivery` (`:3973`) expected `attachmentIds: null` while the mock invocation carried `attachmentIds: []`.
  - Contract explanation: Plan 622 additively added the optional named `attachmentIds` parameter to `AgentRunner.steerEvent`; generated `MockAgentRunner` records that named argument on every invocation, so mock verifications must match it with `anyNamed('attachmentIds')`. No orchestrator production defect was involved. The companion `verifyNever` at `:2129` was updated as well so it continues to detect steer calls.
  - Additional cleanup: removed the trailing blank line from `agent/lib/evolution/db/runtime/session_execution_state_coordinator.dart` (`1033 -> 1031` lines) and lowered its file-size ratchet bound `1033 -> 1031`; synced `origin/main` (through `cb7eb849`) and extracted the refusal builder to `protocol/steer_attachment_refusal.dart` so the merged bridge stays under the 1000-line limit (`973` lines).
  - Green: `fvm dart analyze` clean; `interfaces_test.dart` 83 passed; `file_size_ratchet_guard_test.dart` 3 passed.
- [x] Finding 4 re-check — capture real adapter outbound HTTP bodies: cover a queued file promoted through the text-only Steer action and a Send-now two-root batch with distinct files including an attachment-only root using a real `BaseOpenAIAdapter` with `MockClient`; assert decoded file parts appear once each, in order, on their own wire user rows, in one batch request, with no earlier disclosure.
  - Coverage: the two provider-wire tests in `pending_steer_send_now_test.dart` capture outbound HTTP bodies through `BaseOpenAIAdapter` + `MockClient`; decoded `image_url` data URLs match each staged PNG file's bytes, each file appears once in row order, only the batch request carries files, and the initial root request discloses none.
  - Mutation-red proof (temporary local mutation in `BaseOpenAIAdapter._messageToWire`, reverted and not committed): dropping the attachment-only user row's image part makes `pending_steer_send_now_test.dart:2151` fail with `Expected: an object with length of <2> / Actual: ... has length of <1>` (exit 1).
  - Green: `fvm dart analyze` clean; `pending_steer_send_now_test.dart` 30 passed.

### G6 — Owner live finding: pending steer row shows its attachments

- [x] Red-first client widget/projection coverage: a pending steer row with an image and a file renders the same ordered attachment grid before acceptance, keeps it through hydration/reconnect, shows it once after delivery, and Delete attachment return behavior stays unchanged; include relative pending-state descriptor coverage if the snapshot lacks them.
  - Red-before: `client/test/widget/pending_steer_attachments_test.dart:51/186` missing `user_attachment_grid`/image cards; `agent/test/evolution/pending_input_repository_test.dart:885` Null `attachments` cast (both exit 1).
- [x] Carry public, path-free staged attachment descriptors on the pending steer snapshot/payload and Client projection, render the pending user row with the shared attachment UI, and keep delivery/hydration deduplicated without an agent-side change unless the snapshot lacks descriptors.
- [x] Focused client/agent tests, analyzers, and file-size ratchet guards green; update owning docs; tick and commit/push.
  - Green: agent `pending_input_repository_test.dart` 14 passed; `pending_steer_send_now_test.dart` 30 passed; `pending_steer_send_now_coordinator_test.dart` 13 passed; `hosted_binary_relay_test.dart` 7 passed; `local_gateway_transport_test.dart` 26 passed; client `pending_steer_attachments_test.dart` 4 passed; `pending_steer_projection_test.dart` 4 passed; `device_conversation_event_handler_test.dart` 45 passed; `fvm dart analyze` and `fvm flutter analyze` clean; schema snapshot test 11 passed; agent and client file-size ratchet guards 4 and 3 passed with no bound raised. No graph is present in this worktree, so graph maintenance was not applicable; all generated pending descriptors are path-free public projections derived at read time, and staged preview media resolves only exact session/media scope.
- [x] Re-check 3 Finding 1: keep the transient pending row and attachment thumbnail visible after a `delivered` `delivery_mode: user_row` lifecycle event until the canonical user row replaces it by request identity; add lifecycle-first widget/projection coverage asserting between lifecycle and canonical events that the row and thumbnail never disappear, then after canonical arrival that exactly one row remains.
  - Red-before: `client/test/widget/pending_steer_attachments_test.dart:112` missing retained row/thumbnail after delivered lifecycle; `client/test/unit/stores/pending_steer_projection_test.dart:144` `Expected: ['user_steer-1'] / Actual: []`; `client/test/unit/services/device_conversation_event_handler_test.dart:1596,1649` `Expected: an object with length of <1> / Actual: []` (all exit 1).
  - Green: `pending_steer_attachments_test.dart` 5 passed; `pending_steer_projection_test.dart` 5 passed; `device_conversation_event_handler_test.dart` 45 passed; `pending_steer_event_tile_test.dart` 6 passed; `user_message_tile_test.dart` 27 passed; `session_messages_cubit_stop_recovery_test.dart` 16 passed; `fvm flutter analyze` clean; client `file_size_ratchet_guard_test.dart` 3 passed with no bound raised. Lifecycle-first delivery now retains the transient row and its attachment grid (updating delivered metadata and preserving thumbnails even if the delivered payload omits descriptors) until the canonical root row replaces it by request identity; no row is synthesized without an existing transient projection.
- [x] Re-check 3 Finding 2 (scope confirmation, no code change): Delete and Stop recovery restore text only to the target persisted draft; returning staged file attachments to the composer remains explicitly out of scope and belongs to the PR #538 one-use recovery follow-up. State this in the task record and QA matrix.
  - Documented in this task record (Acceptance Criteria and Follow-ups), `docs/qa_maintenance/task36_authoritative_steer_queue_stop_recovery_matrix.md`, and owning Client/protocol/cache contracts; production code unchanged for Delete attachment-return scope.

### G7 — Owner live finding: RTL alignment with attachments

- [x] Red-first widget coverage for pending steer and delivered user rows: Arabic text + image right-aligns text and attachment grid together, English text + image left-aligns both, and Arabic text-only remains right-aligned as on main. Queued rows render preview text only and do not expose `UserAttachmentGrid` on main, so there is no queued attachment alignment surface to change.
  - Red-before: `client/test/widget/pending_steer_attachments_test.dart` exited 1 with 9 passed and 2 failed (`pending steer Arabic text with image aligns text and grid right` and `delivered user Arabic text with image aligns text and grid right`): `Expected: a numeric value within <0.5> of <571.0> / Actual: <225.66666666666666> / RTL attachment grid starts at the right edge`.
- [x] Restore main's message-direction alignment rule across attachment presentation: resolve the message's text direction and align the row, text, and `user_attachment_grid` together (Arabic → right, English → left) without changing any other visual behavior, covering pending steer and delivered steer user rows. Text-only rows keep their existing layout direction, and queued rows remain text-only.
- [x] Focused changed tests, file-size ratchet guard, analyzer, owning docs, and final merge/push green.
  - Green: `pending_steer_attachments_test.dart` 11 passed; `user_message_tile_test.dart` 27 passed; `pending_steer_event_tile_test.dart` 6 passed; `client/test/guards/file_size_ratchet_guard_test.dart` 3 passed with no bound raised; `fvm flutter analyze` clean in `client/`.

## Acceptance Criteria

- [x] An `auto`-intent warm `think` with attachments during an owned `running` turn is classified as a steer, and the `session_pending_steers` row carries its ordered attachment ids (`attachment_ids`).
- [x] An attachment-only (`message` empty) auto-intent input during an owned running turn is steer-actionable and keeps its ids.
- [x] Delivery produces one `role: user`, `input_kind: root_turn`, `replay_eligible: true` row carrying the admitted attachments in admitted order, with populated `message_id` on the steer record and matching `user_attachments.message_id`/`status = 'attached'`.
- [x] No `staged` `user_attachments` row keyed by that steer request remains after delivery; a claim mismatch rolls back the entire delivery commit, leaves the steer pending, and the active turn still answers.
- [x] Atomic Send-now promotion promotes every pending steer in receipt order with its attachments claimed in the same transaction; the anchor promoted work item carries `attachment_ids`; a promotion failure leaves pending rows and staged rows intact.
- [x] History projection returns `attachments` for the delivered steer root row; the Client's existing user-message mapping/render path handles them without a steer-specific suppressor.
- [x] A queued message promoted to a steer keeps its files from the durable work-item payload (`eventMetadata.payload.attachment_ids`).
- [x] An explicit attachment-bearing `steer`, `session.steer`, or `think` with `mode: steer` yields exactly one correlated typed refusal (`steer_attachments_unsupported`) on the wire; nothing is admitted, queued, or started.
- [x] A refused Client send with attachments keeps the draft attachments and shows localized feedback (no silent removal).
- [x] Stop, pending-delete, and restart recovery preserve pending-row attachment ids and include additive staged attachment metadata on each recovered item; recovery never resends and restores text only to the target persisted draft. Returning recovered files to the composer is explicitly out of scope for Plan 622 and remains the PR #538 follow-up.
- [x] `fvm dart analyze` in `agent/` and `fvm flutter analyze` in `client/` pass; focused tests, schema snapshots, and file-size ratchet guards pass; no ratchet bound was raised.
- [x] Owning docs and protocol/schema/QA contracts describe the delivered behavior and the follow-up boundary.
- [x] Lifecycle-first delivered `user_row` lifecycle keeps the existing transient row and attachment grid until the canonical root row replaces it by raw request identity, with no blank frame or duplicate; Delete/Stop recovery restores text only, and returning recovered files to the composer remains explicitly out of scope.

## Definition of Done

- [x] Analyzer clean in both packages and every changed focused test file green in its own process; red-before evidence recorded for changed behavior.
- [x] Four agent schema snapshot fixtures regenerated and reviewed; no file-size ratchet bound raised (shrunk files' recorded bounds lowered).
- [x] Owning `AGENTS.md` files and `docs/` contracts updated in the same PR; `docs/llms.txt` updated if the plan's lifecycle state changes it.
- [x] Graph maintenance performed when available (recorded as not applicable when the graph is absent).
- [x] Commits and PR text carry no AI attribution lines; author identity is `Sanad Agent <sanad-agent@eaststarai.com>`; no absolute paths, secrets, or private infrastructure in tracked files.
- [x] Plan status/current gate updated as each gate closes; PR remains Draft for coordinator-owned review, merge, and closing of PR #538.

## Follow-ups

- Restoring attachment files to the composer after Stop or pending-row Delete is explicitly out of scope for Plan 622: Delete restores text only, and recovered attachment metadata is never re-admitted.
- Port PR #538's one-use attachment recovery grants (`attachment_recovery_grants`, `session.stop_recovery_ack_result`, metadata-only recovery admission, composer restored-file previews and pause window, hosted mixed restored+new bytes refusal) as a separate tracked plan.
- Sweep expired recovery reservations / long-lived orphan `staged` `user_attachments` rows (Issue #513 out-of-scope note).
- Consider acceptance-bound Client draft attachment clearing (clear only on canonical acceptance) if review finds the refused-send guard insufficient.

## Current status

Status: **done** — G0–G7 closed on `fix/513-steer-attachments` in draft PR #624. G7 restores per-message text-direction alignment for attachment-bearing pending and delivered user rows: Arabic text and the attachment grid align right together, English align left together, and text-only rows keep their existing layout; queued rows remain text-only. PR #624 remains Draft for coordinator review and merge.
