---
title: "Issue #649 — image upload progress and immediate sending state after Enter"
status: done
current_gate: G6
remaining: "Complete — implementation, docs, verification, origin/main merge, and PR ready"
---

# Issue #649 — image upload feedback after Enter

## Goal

When a user submits a message that contains an image (new conversation, existing conversation, or a steer), the image stays visible in the composer from the moment Enter is pressed, with upload progress, and the send button enters its sending state immediately. A failed upload keeps the image in place with a manual Retry action, loses nothing, and never auto-resends. An image-only message (no text) sends by Enter and by the Send button.

## Locked decisions and scope

- Images only (`DraftAttachment.isImage`): other attachments are sent as a reference/path (file tokens on the same machine) and keep today's behavior; a mixed message's Retry still re-dispatches the full retained submission.
- From Enter, the image stays visible in the composer rail with upload progress until upload/admission completes; it is not removed at submit.
- The send button enters its sending state (`send_message_acceptance_indicator`) at once, not after the upload.
- A failed upload keeps the image with Retry; no auto-resend and nothing lost (text and attachments remain).
- Same behavior for a new message, a message in an existing conversation, and a steer.
- There is no real freeze; the problem is the missing indicator.
- Minimal design reusing existing upload-progress signals and composer state owners; no new subsystem and no new wire protocol.
- Out of scope: non-image remote-attachment progress UX, inline message-edit attachments (`InlineTurnEditController`), post-dispatch refusal attachment restoration beyond existing refused-draft text recovery, instant user-row paint (#527), the broader local-save/outbox study (#527).

### Owner decisions 12-17

Owner confirmed all five decisions on 12-17 (no longer pending); G3 and G4 implement them exactly.

1. **Local path progress**: indeterminate spinner for the single `attachment.admit` request; no new daemon events.
2. **Retry semantics**: manual re-dispatch of the full retained submission (text + all retained attachments of that message, including non-image attachments in a mixed message) on tap, never automatic; Retry goes through the same save/acceptance path as Send. Enter/Send while an image is `failed` is blocked (only Retry re-dispatches).
3. **Visual design**: thin progress indicator under the thumbnail; percentage text only on the hosted path where real byte progress exists.
4. **Clear timing unchanged**: draft clears only after admission + dispatch (`conversations/AGENTS.md:21`).
5. **Fold in the adjacent defect**: an image-only message (no text) must send by Enter and by the Send button (removing the empty-text early returns in `composer_send_stop_button.dart:70,74` and `conversation_input_panel.dart:300`).

## Problem / root cause

- `DraftAttachmentStatus.uploading` exists (`conversation_input_state.dart:15`) but is unused; `DraftAttachment` has no progress field, and `composer_attachment_rail.dart:41-107` renders only a raw `status.name`.
- Hosted admission (`hosted_media_relay_client.dart:118-183`) already receives per-chunk `attachment_upload_ack` events via `_waitForUpload`/`_emitHostedChunk`, but exposes nothing to callers. Local admission (`conversation_commands.dart:150-170`) is one `attachment.admit` request with no progress events.
- At Enter, `conversation_input_panel.dart:338-340` saves the draft (new-conversation path `clearPendingRequest: true`; session path `pendingRequestId: null`) then sets the acceptance state to `'dispatching'`; the draft snapshot listener (`:567-621`, line 595) and `_loadDraft` (`:544-561`, line 559) immediately overwrite it with the cache's null pending id. The spinner only appears after admission returns and `markSessionDraftAwaitingAcceptance` persists the request id (`session_messages_cubit.dart:957-963`).
- New-conversation sends create the session before admission (`session_messages_cubit.dart:899-922`); the composer then rebinds its draft scope (`conversation_input_cubit.dart:61-73`), and the submitted attachments remain in the old scope (only the refusal path moves them at `:249-260`), so the image leaves the rail during the upload.
- Retry is decorative for admission: `retryDraftAttachment` (`conversation_input_cubit.dart:144-160`) only flips `failed → ready` and dispatches nothing.
- Image-only sends are blocked by empty-text early returns (`composer_send_stop_button.dart:70,74`; `conversation_input_panel.dart:300`) even though the send button is enabled by `hasContent`.

## Gates

### G0 — Discovery
- [x] Read Issue #649, root and Client contracts, `client/lib/features/conversations/{,data/,domain/,presentation/}AGENTS.md`, `docs/llms.txt`, and the attachment UX section of `docs/product/client_interface.md`.
- [x] Traced the image send flow end to end (composer submit → ConversationInputCubit → SessionMessagesCubit → ConversationCommands → HostedMediaRelayClient / local `attachment.admit`) with file:line evidence; critic verified the root causes.
- [x] Identified existing signals to reuse (`DraftAttachmentStatus.uploading`, hosted chunk acks, rail `retry_attachment_<id>`) and the state-race owners.
- [x] Recorded Owner decisions 12-17 (all confirmed): local indeterminate, manual Retry re-dispatch, thin hosted-only percent progress, unchanged clear timing, image-only Enter/Send fix.

### G1 — Commit the task plan
- [x] Commit `docs/plans/tasks/649-image-upload-send-feedback.md` on `fix/649-image-upload-feedback`, push, and open a DRAFT PR (`Closes #649`). (PR #650, commit 8b87657d)

### G2 — Failing-first tests
- [x] Add failing cubit tests in `client/test/unit/bloc/conversation_input_cubit_test.dart`: image stays visible as `uploading` while admission is pending; progress updates; success removes only submitted ids; new-conversation mid-upload scope keeps the image; admission failure marks failed and retains draft without auto-resend; manual Retry; Enter/Send blocked while failed; image-only send dispatches; steer auto-intent image send; post-dispatch refusal settles state (no stuck spinner/`uploading`).
- [x] Add failing widget tests (focused panel/composer test): immediate `send_message_acceptance_indicator` after Enter, retained rail tile with progress, snapshot/rebind during upload keeps indicator and blocks duplicate Enter, failed tile with working Retry preserving original delivery intent, mixed image/non-image Retry payload, and image-only Enter/Send dispatch.
- [x] Add failing relay/service tests in `client/test/unit/services/sanad_socket_service_test.dart` (hosted progress; gateway forwarding covered by the cubit callback capture): chunk-derived progress fractions `(fileIndex, progress)`, terminal completion after acceptance, `chunkCount 0` empty-bytes edge, no progress after error/cancel.
- [x] Run the new tests and record the failing evidence. (red runs: cubit/widget missing `isSubmittingMessage`/`uploadProgress`; service missing `onProgress`; all executed before implementation).

### G3 — Implementation
- [x] **Draft model** (`conversation_input_state.dart`): add transient `double? uploadProgress` to `DraftAttachment` (null = indeterminate) and use existing `uploading`/`failed` statuses; no cache/persistence change. Also add cubit-owned transient `isSubmittingMessage` (see sending-state owner below) and `isSendingMessage`/slice projection.
- [x] **Hosted progress contract**: add `void Function(int fileIndex, double progress)? onProgress` to `HostedMediaRelayClient.admitHostedAttachments` and thread it through `SanadSocketService.admitHostedAttachments` (`sanad_socket_service.dart:215-221`) → `ConversationCommandGateway.admitHostedAttachments` (`conversation_command_gateway.dart:16-21,76-85`) → `ConversationCommands.sendMessageWithAttachments` (`conversation_commands.dart:122-205`) → `AttachmentSendClient`/`AttachmentSendRepository` (`conversation_repository.dart:24-49`) → `SocketConversationClient`/`SocketConversationRepository` → `SessionMessagesCubit.sendMessage` → `ConversationInputCubit.sendMessage`. `fileIndex` indexes the full submitted attachment list (mixed messages included), mapped back to attachment ids from the captured submission order. Progress fires only on real chunk acks (started 0, each chunk ack `(index + 1) / (effectiveChunkCount + 1)` kept below 1, terminal 1 only after the terminal accepted ack), never after error/cancel; use `chunkCount == 0 ? 1 : chunkCount` as denominator. Local admission reports indeterminate (no progress callbacks). Update every fake/implementation signature: `client/test/helpers/fake_conversation_repository.dart`, `client/test/mocks/mock_socket_service.dart`, `client/test/unit/services/stream_delta_contract_test.dart` fake, `client/test/unit/services/socket_service_decomposition_test.dart` fake, `client/test/unit/services/device_conversation_commands_test.dart`, `client/test/unit/services/conversation_latency_wiring_test.dart`.
- [x] **File-size ratchet (B1)**: `session_messages_cubit.dart` is 1422 lines and allowlisted at 1422; extract one cohesive existing responsibility — message submission (the `sendMessage` body: eager session creation, attachment dispatch, thinking-mode apply, mark awaiting acceptance) moves to a new `presentation/bloc/session_message_submission_coordinator.dart` — and lower its allowlist entry to the new shrunken count in `client/test/guards/file_size_ratchet_guard_test.dart`. `conversation_input_panel.dart` is 963 lines; keep it ≤1000 (move acceptance/draft-save coordination into a small owner if the guard pushes it over) and never raise the allowlist.
- [x] **Submitting state owner and release order (W2)**: `ConversationInputCubit` owns transient `isSubmittingMessage` set true synchronously after the existing precondition guards (`pendingSuspendedRequest`, provider/model, workspace) and before the first `await`; `ConversationInputSlice.isAwaitingMessageAcceptance` is OR'd with it (`state.isAwaitingMessageAcceptance || state.isSubmittingMessage`) so the send button shows its sending state from Enter. Panel `_setPendingAcceptance` ignores a null pending id from snapshots/`_loadDraft` while `isSubmittingMessage` is true. Release order: clear on failure/throw, and on success only after the authoritative pending request id is persisted/observed (or immediately when no acceptance wait exists), so the indicator never flickers between upload completion and acceptance persistence. Add the combined test: snapshot/`_loadDraft` during upload keeps the indicator and duplicate Enter is still blocked.
- [x] **Submit flow (W1)**: mark submitted image attachments `uploading` with `uploadProgress: 0` only after the precondition guards and before the first `await`, so early error returns never leave a stuck `uploading` tile. Failed attachments block Enter/Send; `ConversationInputPanel._handleSendAttempt` rejects non-ready attachments (failed) as well as the button's `canSend`. Provide indeterminate state on the local path.
- [x] **New-conversation retention and removal (W3)**: when the session created by an in-flight submitted New scope becomes active, move the submitted in-flight attachments into the created session scope (reuse `_moveDraftAttachments`) before the `setDraftScope` rebind emits, so the image stays visible. On success, remove submitted ids from whichever scope currently owns them (before or after rebind) and emit when that scope is active; on failure, keep them with their scope.
- [x] **Failure and refusal split (B2)**: (a) admission failure or transport error **before `think`** (send returns `false`/throws): mark submitted attachments `failed`, clear submitting state, keep text + all attachments, keep localized `sendFailed` copy, emit **no `think`**, no auto-resend. (b) post-dispatch typed refusal (e.g., `steer_attachments_unsupported`): keep existing refused-send behavior (`releaseRefusedDraft` restores text; already admitted attachments clear under unchanged clear timing); only ensure upload/submitting state settles and never stays stuck; test that state settles without promising a retained image. Remove "typed refusal" from the "no `think`" clause.
- [x] **Retry owner and payload (B3)**: `ComposerAttachmentRail` gets an `onRetry` callback wired from `ComposerContainer` (which already owns `onSendAttempt`, `chatController`, and the cubit via `maybeInputCubit`): on tap it calls `ConversationInputCubit.retryFailedSubmission(id)` (resets only the failed images of the recorded failed submission batch to ready and clears error), then `onSendAttempt(...)` with the original `lastSendIntent` so Retry re-dispatches the full retained submission (current composer text + all retained attachments, mixed messages included) through the same save/acceptance path and delivery intent as Send; isolated `retryDraftAttachment(id)` resets only its requested id. No automatic re-dispatch; guard against duplicate taps while submitting. Keep `conversation_input_panel_rebuild_test.dart` rebuild counts and zero-extra-request expectations intact (W7).
- [x] **Image-only sends (default 5)**: remove the empty-text early returns in `ComposerSendStopButton._send` (`:70,74`) and `ConversationInputPanel._sendAfterDictation` (`:300`) so an image-only draft dispatches; keep text-only empty drafts blocked; ensure pending acceptance persistence works when the text draft is empty (create/settle the pending draft marker so canonical acceptance clears the indicator).
- [x] **Rail UI**: `ComposerAttachmentRail` renders a thin progress indicator under the image thumbnail while `uploading` (determinate from `uploadProgress` when non-null, indeterminate otherwise; percent text only on hosted path with real byte progress) and localized status/failure copy instead of raw `status.name`; failed keeps the image and the existing `retry_attachment_<id>` key wired to the manual retry callback; keep Remove. Add `app_en.arb`/`app_ar.arb` keys and run `fvm flutter gen-l10n`; verify hardcoded-string/l10n guards.
- [x] Keep stop-button precedence, the stable trailing-control slot, and image-only upload behavior scope; leave non-image progress UX and inline edit unchanged.

### G4 — Documentation and contracts
- [x] Replace `client/lib/features/conversations/presentation/AGENTS.md:29-30` (originating-scope cleanup rule) with the in-flight scope move/current-owner removal rule, and amend its attachment-send failure/retry clauses (`:25`).
- [x] Amend `client/AGENTS.md:54` ("send remains unavailable while any retained item is not `ready`") with the in-flight `uploading` sending-state exception and attachment-send Enter behavior.
- [x] Update `client/lib/features/conversations/AGENTS.md` (On Send clause) for retained image progress, hosted chunk-ack reuse, local indeterminate, manual Retry, and no auto-resend; update `docs/product/client_interface.md` attachment section to match (images only, thin progress, percent hosted-only, image-only send, manual Retry).
- [x] Update `docs/qa_maintenance/new_conversation_composer_app_bar_qa.md` with slow-upload and failed-upload/Retry scenarios for new, existing, and steer sends; add `docs/plans/tasks/649-image-upload-send-feedback.md` to `docs/llms.txt`.
- [x] Run `graphify update .`.

### G5 — Verification
- [x] `cd client && fvm flutter analyze` passes.
- [x] Run touched test files one per process (`--concurrency=1` per file where needed): `conversation_input_cubit_test.dart`, failing-first widget test(s), `hosted_media_relay_client_test.dart`, service/command tests touched, `refused_send_composer_test.dart`, `conversation_input_panel_rebuild_test.dart`, `conversation_input_composer_toggle_test.dart`, `composer_input_routing_and_paste_test.dart`.
- [x] `fvm dart test test/guards/file_size_ratchet_guard_test.dart`, `test/guards/no_hardcoded_ui_strings_guard_test.dart`, `test/guards/locale_stable_widget_keys_guard_test.dart` (paths under `client/test/guards/`, W5).
- [x] Review diff scope: images only + image-only fold-in, no new subsystem/protocol, `session_messages_cubit.dart` net ≤1422 (expected lower) with allowlist lowered, `conversation_input_panel.dart` ≤1000.

### G6 — Delivery (last gate)
- [x] Merge (never rebase) the latest `origin/main` into `fix/649-image-upload-feedback`, resolve conflicts keeping the locked decisions.
- [x] Rerun touched files one per process + ratchet/hardcoded-strings guards + analyze after the merge.
- [x] Push and mark the PR ready for review; reference Issue #649 (`Closes #649`).

## Acceptance Criteria

- [x] Given an image attachment and optional text, when the user presses Enter, then the image remains visible in the composer rail with upload progress and the send button immediately shows the sending indicator.
- [x] Given a hosted upload, when chunk acknowledgements arrive, then the image's progress advances from real chunk acks and completes only when admission finishes; no progress fires after error/cancel.
- [x] Given a local upload, when `attachment.admit` is pending, then the image shows indeterminate upload progress until the request settles.
- [x] Given a new conversation, an existing conversation, or an auto-intent steer, when the image is still uploading, then the composer shows the same retained-image progress and immediate sending state in all three cases.
- [x] Given an admission failure or transport error before `think`: images become `failed`, Retry is shown, text and attachments are retained, the sending state clears, **no `think` is emitted**, and no automatic resend occurs.
- [x] Given a post-dispatch typed refusal (e.g., `steer_attachments_unsupported`): existing refused-send behavior applies (`releaseRefusedDraft` restores text; already admitted attachments clear under unchanged clear timing), and the upload/sending state settles promptly with no stuck spinner or `uploading` tile.
- [x] Given a failed image, when the user taps Retry, then exactly one manual re-dispatch of the full retained submission (text + all retained attachments) starts through the same save/acceptance path; no automatic retry follows; Enter/Send while failed is blocked.
- [x] Given an image-only draft (no text), when the user presses Enter or taps Send, then the message dispatches like a text send and clears only after acceptance.
- [x] Non-image progress UX, inline edit attachments, and text-only sends keep their existing behavior.
- [x] Automated coverage in G2 proves each observable outcome above, and documentation/contracts updated in G4 match the implementation.

## Definition of Done

- [x] `fvm flutter analyze` in `client/` passes.
- [x] Focused unit/widget tests and hosted relay/service tests pass; guard tests pass (`test/guards/file_size_ratchet_guard_test.dart`, `no_hardcoded_ui_strings_guard_test.dart`, `locale_stable_widget_keys_guard_test.dart`).
- [x] `client/AGENTS.md`, `client/lib/features/conversations/AGENTS.md`, `client/lib/features/conversations/presentation/AGENTS.md`, `docs/product/client_interface.md`, the QA runbook, and `docs/llms.txt` are updated in the same session as the code.
- [x] `graphify update .` run after code changes.
- [x] Task file gates/checkboxes updated with evidence; allowlist only lowered; commits/PR follow repository identity rules; PR opened as draft, then marked ready after final verification.
- [x] No live runtime, stop/kill, or `scripts/bootstrap.sh` actions; verification stays in focused tests and analyzer.
