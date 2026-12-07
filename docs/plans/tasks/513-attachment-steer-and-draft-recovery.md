---
title: "Task 513: Attachment Steer Delivery and File-Aware Draft Recovery"
description: "Deliver a text-and-file steer as one standalone row after the current tool batch, and restore refused or interrupted input as text plus files without auto-send."
status: "in_progress"
priority: "high"
depends_on: "Task 36 authoritative steer, queue, and Stop recovery"
file_budget: 50
reference_grounding: "recorded in docs/qa_maintenance/task36_authoritative_steer_queue_stop_recovery_matrix.md"
design_contract: "docs/technical/communication_protocols.md"
---

# Task 513: Attachment Steer Delivery and File-Aware Draft Recovery

## Goal

A steer that carries files is one user input with its text and ordered
attachments. While a turn is active it is delivered as one standalone user row
after the current tool batch and before the next model plan. If it cannot be
delivered, or the turn is stopped, or the daemon restarts before delivery, the
same text and files return to the initiating client's composer as an unsent
draft. Nothing auto-sends, auto-retries, or destroys the user's bytes.

## Gate G1 — Delivery and atomic claim

- [x] One FIFO buffer; an attachment-bearing head drains the whole buffer as
      ordered rows after the complete tool batch.
- [x] A text-only prefix keeps the internal marker channel and cannot overtake
      a delivered row.
- [x] The row, steer completion, and ordered attachment claims share one
      transaction; an inconsistent claim rolls the whole commit back.
- [x] The durable resume checkpoint advances over the delivered row.
- [x] A queued message promoted into a steer keeps its admitted ids.

Tests: `steer_coordinator_test` (FIFO barrier, pre-API barrier, identity),
`agent_runner_test` (batch row, image row, checkpoint, final-call
continuation), `attachment_store_test` (ordered claim, retry, foreign owner),
`steer_only_admission_test` (orchestrator carries ids to the row).

## Gate G2 — Rejection is steer-local

- [x] An admission or claim mismatch logs one sanitized lifecycle line, rolls
      back added rows, releases the reservation, and keeps the steer pending.
- [x] The active turn still answers; the answer is not marked superseded.
- [x] The stream continuation no longer recurses when nothing was delivered.

Tests: `steer_coordinator_test` (`attachment load failure keeps the turn
alive`), `agent_runner_test` (`a refused attachment claim keeps the turn
answering and the steer pending`).

## Gate G3 — Provider payload shapes

- [x] Native Anthropic keeps the steer row after the tool-result block.
- [x] OpenAI-compatible shape keeps every tool result and the row after them.
- [x] Gemini's route uses the same OpenAI-compatible serializer; the fixture
      proves the row survives its profile settings.

Tests: `adapters_test` (mid-turn steer shapes).

## Gate G4 — Agent recovery contract

- [x] Stop and restart outcomes carry the staged attachment metadata linked by
      the same admission id; only `staged` rows are restored.
- [x] A restart outcome yields items exactly once and hides text and files
      until the first claim.
- [x] The payload is additive: an older daemon omits `attachments`, an older
      client ignores it, and a stored outcome without it restores text only.
- [x] Queue-worker recovery also restores staged files.

Tests: `pending_input_repository_test` (stop capture, restart claim,
exactly-once).

## Gate G5 — Client draft restore (delivered)

- [x] `RecoveredInput` parses the additive `attachments` array and keeps the
      original order.
- [x] The daemon mints a one-use opaque recovery grant inside the
      acknowledgement transaction, before `items_json` is wiped, and admits
      only a server-resolved snapshot scoped to that session and actor.
- [x] The draft cache persists the restored file metadata with the text and
      survives a client restart before send, dropping malformed rows
      individually and restoring older text-only blobs unchanged.
- [x] The daemon returns the minted grant ids in an additive, correlated
      `session.stop_recovery_ack_result`; a repeated acknowledgement replays the
      same ids, and a different actor receives none.
- [x] The composer presents restored files as ordinary removable attachments
      and never auto-sends.
- [x] The client re-admits restored files with one zero-byte
      `attachment.admit` recovery entry per input; hosted clients use the same
      entry shape with no chunk envelope.
- [x] A recovered file that is no longer readable is reported as not restored
      without dropping the text.
- [x] Every visible string is localized (`en`/`ar`).

Delivered client slice: the spawned client subscribes to the correlated ack
result, links each granted attachment id to its surviving surfaced row, and
retires pending/owner/claim authority in the same atomic draft write that stores
the grant and actor. A granted id whose row never surfaced, or that the user
removed while the reply was in flight, is ignored and never revived. A row
without a grant is projected as *not restored*, blocks the whole send before
dispatch (an incomplete draft is never sent), and stays removable. A draft that
mixes owners (or a claim with an owner row) is refused locally because one
admission carries one authenticated actor. A turn that cannot be emitted after
a successful admission reports `attachment_turn_not_sent` instead of returning a
request id whose acceptance can never arrive, so the text and rows stay in the
draft and the composer shows the ordinary localized send failure. Thumbnails for
restored rows live in a bounded process-wide memory cache and never enter the
persisted draft.

An explicit steer command cannot carry files. `steer`, `session.steer`, and
`think` with `mode: steer` that include `attachment_ids` are refused once on
both ingresses with `steer_attachments_unsupported`; nothing is admitted,
queued, started, or widened into a new turn. A file reaches a steer only as an
ordinary admitted message that the daemon classifies as steer.

Delivered daemon slice: admission **reserves** a grant for the submitting
`request_id` (`reserved_by_request_id`) instead of consuming it, so a refused
turn, a socket that dies before `think`, or a lost reply stays retryable: the
same grant re-reserves the rows from where the previous attempt left them. The
grant is consumed only inside a transaction that durably accepts that turn (the
committed user message, or the persisted pending steer) and the aggregate file
count and byte limit spans every recovery entry plus the byte entries of the
same admission, rolling the reservation back on refusal. The acknowledgement
replay path is unchanged: a repeated ack returns the identical grants.

Tests: `stop_recovery_ack_result_test`, `recovered_draft_attachment_codec_test`,
`conversation_cache_store_test`, `device_conversation_commands_test` (local and
hosted re-admission shapes, refusals, turn-not-sent),
`session_messages_cubit_stop_recovery_test`, `conversation_input_cubit_test`
(removal, refusals, old daemon, scope switch, failed turn),
`recovered_attachment_rail_test`, `attachment_recovery_grant_test`,
`attachment_admission_recovery_handler_test` (refused turn, durably accepted
turn, aggregate limit, old snapshot), `pending_input_repository_test`.

Hosted: a recovery entry is metadata-only, so it rides the existing
authenticated command envelope (`execute_command` → the same
`AttachmentAdmissionCommandHandler`) on hosted exactly as on local, with no
private relay change and the same actor proof the acknowledgement already uses.
The hosted ingress rejects a command whose `device_id` is not this Agent's
registered cloud device (`wrong_device`) before any handler work, and the daemon
still resolves the session and actor from the grant itself. A hosted input that
mixes restored files with new bytes still cannot share one request id between
the chunk relay and the command, so it stays refused
(`recovery_hosted_mixed_unsupported`) with the draft preserved; the composer
states the remedy (remove the restored files or the new attachment).

Expiry: an expired grant is refused as `recovery_grant_expired` before any row
moves, so it never silently succeeds and never consumes. A reservation that
never became durable keeps its rows under that request id after expiry; no
production sweep removes expired reservations or their staged rows today, and
the client is not sent the expiry timestamp, so the daemon refusal is the only
signal. A dedicated sweep is a tracked follow-up, not part of G5.

Gate G5 must not widen the pending-steer lifecycle payload or invent a second
download protocol: restored metadata points at the existing attachment
identity and the existing admission surfaces. Re-admission is a server-owned
move, not a client-named rebind: the client echoes only an opaque `grant_id`
and the kept attachment ids, while the source admission, the snapshot, and
the actor binding are resolved by the daemon. The target admission is the
submitting command's own `request_id`; `admission_id == request_id` is never
relaxed. An entry that mixes `recovery` with bytes is refused as one whole
admission, and an older daemon refuses the unknown shape so the client keeps
its draft. The composer cannot reuse `DraftAttachment` (it requires bytes), so
restored files need their own metadata-only list and removal action.

## Gate G6 — Mixed versions and hosted parity (open)

- [ ] A new daemon with an old client keeps today's text-only restore.
- [ ] An old daemon with a new client never invents file metadata.
- [x] A metadata-only recovery entry dispatches on a hosted connection through
      the existing authenticated command envelope into the same handler, with no
      private relay change and no new public surface. Evidence: the
      `execute_command` → `handleIncomingCommand` → `protocolBridge` source path,
      the hosted ingress `wrong_device` guard (`_isMismatchedCloudDevice`), and
      the mock-ingress tests in `server_sanad_gateway_platform_security_test`
      (another device refused before handler work; the same device reaches the
      shared handler). Not yet exercised on a live hosted runtime.
- [ ] Local and hosted delivery expose the same recovery payload and the same
      exactly-once claim rules.

Remaining hosted gap: the chunk relay admits bytes only, and its upload and the
command admission cannot share one `request_id`, so a hosted input that mixes
restored files with new bytes is refused client-side
(`recovery_hosted_mixed_unsupported`) and keeps the draft. Closing it needs a
relay-side metadata-only entry for already-stored bytes; it is not a client-only
change. Keeping the mixed submit refused for G5 is the accepted scope; widening
it into a composite two-admission submit is a product decision, not a mechanical
follow-through.

## Client composer ownership (delivered)

- [x] A send no longer clears the attachment rail or the pending-file rows.
      `ConversationInputCubit` records the submitted draft scope and ids and
      reconciles them against the conversation cache, so the rail clears only
      when the owning draft disappears (canonical acceptance) or the user removes
      a row. A delayed acceptance, a refused send, and a transport failure all
      keep exactly what was submitted, and a released acceptance wait keeps the
      files editable.
- [x] The New-conversation scope hands its submitted ids to the created session
      before the composer remounts, so the same previews survive the remount and
      the New scope is not duplicated.
- [x] A recovered draft that still holds a row without a replayable grant is
      refused before dispatch (`recoveryNotRestored`), so the text is never sent
      silently without its files; the user removes the row explicitly.
- [x] The hosted mixed-draft rule also runs before admission:
      `ComposerInputRouter.recoveredIngressRefusal` is enforced by the router
      itself and called by the container before any picker dialog, by paste
      before bytes are read (the pasted text still lands in the editor), and by
      the drop path. Transport truth is advisory (`composerIsLocalTransport`,
      unknown -> local) and the send-time guard stays authoritative.
- [x] Evidence: `conversation_input_cubit_test` (submitted draft ownership
      group), `composer_input_router_test` (shared rule), and
      `composer_recovered_guard_test` (hosted picker refusal, hosted paste with
      text retention, local picker allowed).

## Client-retained restored preview (delivered)

- [x] The composer records the daemon's staged id for every file it admits, in
      the same wire order the daemon returns (restored groups first, the
      composer's own byte files last, guarded by the existing count check), and
      keeps it per draft scope. The mapping is recorded before acceptance
      handling so an early Stop still finds it.
- [x] A recovered row whose staged id matches a submitted row takes over that
      row: the fresh duplicate is removed and the row keeps a bounded,
      memory-only thumbnail built from the bytes the user chose. Identity is the
      exact staged id; a distinct file added after the send is preserved, and an
      unmapped row stays a labelled chip. A repeated Stop recovery maps the same
      id (the grant transaction moves the row without re-minting it).
- [x] The thumbnail is keyed by device, session, and staged id in a process-wide
      LRU bounded by count and bytes; it is cleared on account change, released
      when no rail row references it, and never persisted, logged, or placed in
      a message. A decode failure or eviction renders the labelled chip with no
      effect on the send.
- [x] The transport actually forwards restored rows to the admission command;
      the socket client previously dropped `recoveredAttachments`, which would
      have sent text alone.
- [x] Evidence: `conversation_input_cubit_test` (restored preview ownership:
      Stop takeover, early race, distinct file, acceptance, refusal, scope
      switch, repeated projection, cold client, decode failure, persisted-draft
      guard), `composer_restored_preview_test` (bounds, scope prune, account
      eviction, decode), `composer_recovered_guard_test` (thumbnail and chip
      rendering), `device_conversation_commands_test` (wire order and count
      mismatch), `socket_conversation_client_test` (recovery passthrough).

## Known-window resubmission pause (delivered)

- [x] A send that would re-admit an already-admitted draft row is paused while
      the same draft holds a Stop or restart recovery this Client has not
      projected (`pendingStopRecoveryIds`, or a claim id whose recovery has not
      been applied). The composer writes those markers before the command
      leaves, so the daemon may already own the staged bytes; admitting the same
      row again would create a second identity, two rail rows for one file, and
      a later send carrying both. The refusal is typed and localized
      (`DraftAttachmentErrorKind.recoveryProjectionPending`), keeps the text and
      every file, and never dispatches.
- [x] The pause ends at the projection (the recovered row takes over the row it
      already owns, with the retained bounded thumbnail) or at a Stop/claim
      attempt that never left the Client (the pending/claim marker is cleared).
      It covers only rows this Client admitted in the running process, so a
      persisted marker cannot pause a restarted Client, and a send that carries
      only a file this Client never admitted is not paused.
- [x] Evidence: `conversation_input_cubit_test` (known Stop window paused then
      one granted send; restart claim round trip; fresh row during the window),
      `session_messages_cubit_stop_recovery_test` (a thrown Stop clears the
      pending marker; a thrown claim is retried on redelivery).

## Remaining client limits

- Restored rows carry no bytes, path, or hosted media reference, so the rail can
  only show a name/size chip when this Client did not retain the pixels. An
  image preview from the daemon would need a new draft-media read surface with
  its own authorization; the chip is not a preview and this task does not claim
  it is.
- The early hosted guard is proven with the connection resolver as advisory
  truth; no live hosted runtime was exercised in this scope.
- A send issued after the daemon records a Stop/restart recovery but before this
  Client can know about it is not paused. The known window is the one this
  Client opens itself: a Stop it dispatched, or a restart outcome it is
  claiming. The remaining interval is a daemon restart whose recovery has not
  been delivered yet; the Client sees the connection drop but has no protocol
  to ask whether a recovery exists before admitting, so it cannot tell an
  interrupted turn from an ordinary reconnect. That boundary is distinct from
  the observed known-Stop hazard and is not claimed as solved. A Client restart
  cannot carry the pause forward either, but it also retains no chosen bytes,
  so it cannot resubmit an already-admitted row from memory.

## Out of scope

- Attachments-only sends that have no text (they keep the existing queue
  route).
- The explicit `steer_only` CLI command as an attachment transport.
- Queued-message restart reconstruction beyond the staged-file metadata above.
- Changing attachment limits, storage layout, or the hosted relay protocol.

## Definition of Done

- Focused tests for G1–G4 and G6 in the agent package; G5 tests in the client
  package once implemented.
- `fvm dart analyze` / `fvm flutter analyze` clean for owned packages.
- The size ratchet is green with no recorded number raised.
- Protocol, QA matrix, and the owning `AGENTS.md` files describe the delivered
  behavior and the still-open client gate honestly.
