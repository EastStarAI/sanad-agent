---
title: "Task 513: Attachment Steer Delivery and File-Aware Draft Recovery"
description: "Deliver a text-and-file steer as one standalone row after the current tool batch, and restore refused or interrupted input as text plus files without auto-send."
status: "in_progress"
priority: "high"
depends_on: "Task 36 authoritative steer, queue, and Stop recovery"
file_budget: 14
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

## Gate G5 — Client draft restore (open)

- [x] `RecoveredInput` parses the additive `attachments` array and keeps the
      original order.
- [x] The daemon mints a one-use opaque recovery grant inside the
      acknowledgement transaction, before `items_json` is wiped, and admits
      only a server-resolved snapshot scoped to that session and actor.
- [x] The draft cache persists the restored file metadata with the text and
      survives a client restart before send, dropping malformed rows
      individually and restoring older text-only blobs unchanged.
- [ ] The daemon must return the minted grant ids in its acknowledgement
      response; today `session.stop_recovery_ack` emits nothing, so the client
      has no `grant_id` to echo. This is an open contract gap, not something
      the client may infer.
- [ ] The composer presents restored files as ordinary removable attachments
      and never auto-sends.
- [ ] The client re-admits restored files with one zero-byte
      `attachment.admit` recovery entry per input; hosted clients use the same
      entry shape with no chunk envelope.
- [ ] A recovered file that is no longer readable is reported as not restored
      without dropping the text.
- [ ] Every visible string is localized (`en`/`ar`).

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

## Gate G6 — Mixed versions and hosted parity

- [ ] A new daemon with an old client keeps today's text-only restore.
- [ ] An old daemon with a new client never invents file metadata.
- [ ] Local and hosted delivery expose the same recovery payload and the same
      exactly-once claim rules.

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
