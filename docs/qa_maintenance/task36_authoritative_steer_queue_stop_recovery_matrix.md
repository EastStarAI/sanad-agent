---
title: "Task 36 Authoritative Steer, Queue, and Stop Recovery QA Matrix"
description: "Regression coverage for daemon-owned delivery classification, pending-steer cancellation, queue mutations, lossless Stop draft recovery, and first-writer restart claims."
---

# Task 36 Authoritative Steer, Queue, and Stop Recovery QA Matrix

## Scope

This matrix verifies that the daemon, not the Flutter processing projection,
classifies delivery; that queue and pending-steer mutations are durable and
idempotent; and that Stop returns unexecuted input to the initiating client's
draft without loss or duplication.

## Delivery classification and identity

| Scenario | Expected result |
|---|---|
| Send `auto` while one owned run is `running` or `resuming` | The daemon classifies the request as pending steer on that exact `ActiveRun.agentRunner`; no second active work item is created. |
| The active run completes while `auto` is in transit | The same request starts once as a normal turn; its text and raw request id are preserved. |
| Send `auto` while the durable state is waiting, blocked, queued, or stopping | No absent or stale runner receives it; the ordinary admission/recovery owner returns the authoritative classification. |
| Send explicit `queue` behind older non-terminal work | One FIFO work item is created and its queued confirmation uses the raw request id. |
| Older work ends before explicit `queue` reaches admission | The request starts normally instead of becoming a queue with no predecessor. |
| A legacy client omits delivery intent | The daemon treats it as `auto`. |
| The UI event id is `user_R` while metadata contains request id `R` | Every promote, delete, cancel, history, and recovery command uses `R`; `user_R` remains display-only. |

## Pending-steer persistence and delivery

| Scenario | Expected result |
|---|---|
| Admit a new steer | The durable `pending` record is saved before confirmation and carries session, raw request, run, generation, receipt time, and revision. |
| Repeat the same admission | No second record, buffer entry, or timeline bubble is created and revision does not advance. |
| Receive duplicate or older lifecycle events | The client retains the highest revision and never resurrects cancelled input. |
| A long tool is executing | One `Pending` user bubble appears, but the text is absent from model context until a safe delivery boundary. |
| An admitted steer carries attachments while a tool batch is executing | After the complete batch it is delivered as one standalone owned user row whose attachments are claimed in the same transaction; nothing injects its files or text as marker content. |
| A text-only steer precedes an attachment steer in the buffer | The text-only prefix keeps the marker channel; the attachment steer and everything behind it wait for the row path and follow the tool message in send order. |
| The next model request boundary is reached while an attachment steer is pending | The pre-API drain neither injects it as marker text nor overtakes a row already delivered; it stays pending for its row boundary. |
| A text-only steer arrives after an attachment row was delivered | It waits for the continuation point after the next answer instead of being injected before that row; nothing is lost. |
| An attachment claim disagrees with the delivered row | The transaction rolls back, the attachment stays staged, and no delivery is reported. |
| The process dies immediately after an attachment steer row commits | The durable resume checkpoint already covers the row, so resume includes it and restart reconciliation marks it delivered instead of returning it to a draft. |
| Restart recovery returns an undelivered attachment steer | Its text and ordered file metadata are recoverable under the same admission; the Client restores text plus grant-aware rows, is reported as not restored until a grant arrives, and is never auto-sent or discarded. |
| Delivery reserves the input and history save succeeds | State advances `pending -> delivering -> delivered`; the same bubble loses its badge and delete action without duplication. |
| History save fails after reservation | No false delivered event is published; the text remains recoverable. |
| Reconnect with delivered history and a pending snapshot | The client merges by raw request id and shows exactly one bubble in the latest state. |
| Daemon restart occurs before delivery | The text is not lost or injected into an unrelated generation; it is restored for its owner or converted to explicit recovery. |

## Cancellation race

| Scenario | Expected result |
|---|---|
| Delete a `pending` steer before reservation | The row and engine buffer become cancelled consistently; the bubble disappears only after confirmation and the text never enters the next model request. |
| Delivery reservation and cancel race | Exactly one compare-and-set transition wins. Cancel returns `cancelled`, or delivery returns `delivery_in_progress`/`already_delivered`; no false deletion occurs. |
| Repeat cancellation after success | `already_cancelled` removes any stale projection without changing revision or another request. |
| Cancel with a stale run/generation | `stale_owner` does not remove or deliver a record owned by a newer run. |
| Cancel an unknown request | `not_found` triggers authoritative hydration and does not mutate another steer. |

## Queue row actions

| Scenario | Expected result |
|---|---|
| Promote queued request R while a steerable run remains | R is removed from FIFO and admitted once as pending steer on the owning runner; the timeline and queue reuse identity R. |
| The run ends during promotion | R becomes a normal turn once rather than being dropped. |
| Stop owns the session during promotion | Promotion is rejected temporarily and R remains available for Stop recovery. |
| Delete a still-queued row | The work item is cancelled and the execution snapshot is recomputed in the same transaction; the UI removes the row after confirmation. |
| Delete a row that became running or processed | The daemon returns the explicit current outcome; the client does not claim deletion of running work. |
| Promote/delete commands are duplicated | Text is never injected or executed twice, and each row maintains action-local progress. |
| Queue-to-steer succeeds | The command carries the original text, stable target request id, and distinct command id; `session.queued_message_steer_result=promoted` removes Queue once and the pending projection appears once. |
| Queue-to-steer is rejected or stale | A typed terminal result ends loading and leaves the authoritative Queue row retryable; navigation is not required to clear progress. |

## Stop barrier and draft recovery

| Scenario | Expected result |
|---|---|
| Pending A/B, queued C/D, and current draft E exist before Stop | The initiating client persists exactly `A\nB\nC\nD\nE`; nothing is auto-sent. |
| Stop recovery contains a `pending_steer` item already visible in the timeline | The same recovery event removes that bubble immediately, restores its text only for the owning composer, and a delayed duplicate pending lifecycle cannot resurrect it. |
| A new request arrives after the Stop barrier | It is excluded from the old recovery outcome and survives for the next generation. |
| A steer is already `delivering` when Stop captures inputs | It follows its proven reservation result and is not falsely recovered as undelivered. |
| The active UI is displaying another session when recovery arrives | Only the stopped session's cached draft changes; the other composer remains untouched. |
| The same outcome arrives through local and cloud routes | `stop_request_id` deduplicates it and the prefix is applied once. |
| Transport disconnects after Stop but before draft acknowledgement | Reconnect retrieves the unacknowledged outcome; acknowledgement occurs only after the draft is persisted. |
| Another client observes queue clearance | It updates shared authoritative projections but does not prepend text to its unrelated local draft. |
| Another client reuses the broadcast `stop_request_id` to acknowledge a user Stop | The daemon rejects the acknowledgement because its private `recovery_owner_token` does not match; the outcome and text remain durable. |
| Daemon restarts with pending or unproven delivering steer | History/startup advertises `recovery_reason = daemon_restart`, `claim_required = true`, an item count, and no recovered text. |
| Two clients claim restart recovery with different command request ids | The first compare-and-set winner alone receives items with `claim_required = false` and matching `claimed_by`; the loser receives no text. |
| A losing restart claimant attempts to acknowledge the outcome | The daemon rejects the acknowledgement because `claimant_id` does not match durable `claimed_by`. |
| The winning client restarts between claim and recovered payload | Its draft-persisted claim id still matches `claimed_by`, so it applies the outcome once and acknowledges it. |
| A delivering steer is already present in durable history at daemon restart | Reconciliation marks it delivered instead of returning the same text to a draft. |
| Recovery acknowledgement succeeds | The daemon timestamps the outcome and clears stored item text; repeating the acknowledgement is harmless. |
| A captured pending steer or queued message has staged files | Its recovery item carries the ordered attachment metadata through the same admission link; no bytes, paths, or second download identity enter the payload. |
| A recovered admission already has an `attached` row | Only still-staged rows are restored; delivered history is never returned to a draft. |
| Restart recovery is claimed and acknowledged | Text and file metadata are revealed once to the claim winner and cleared with the acknowledged outcome. |
| A new daemon meets an old client, or an old daemon meets a new client | Text-only restore is unchanged and neither side invents a missing `attachments` field. |

## Client file-aware recovery (Task 513 G5)

| Scenario | Expected result |
|---|---|
| A correlated `session.stop_recovery_ack_result` arrives for the draft that recorded that stop | The composer links each granted id to its surviving surfaced row, binds the authenticated actor, and retires the pending/owner/claim fields atomically; a repeated result is idempotent and a result for another stop or session is ignored. |
| Only some surfaced ids are granted, or a granted id was never surfaced | Every surviving surfaced row still binds its grant; an id that never surfaced, or whose row was removed while the answer was in flight, is ignored and never revived. A surfaced row left without a grant stays visible as not restored. |
| `acknowledged: false` or no ack result ever arrives (old daemon) | The text and rows stay in the draft and are reported as not restored; nothing is sent automatically. |
| A restored file is removed from the composer | Only that row leaves the draft; the text and every other row stay, and the change is persisted before the next send. |
| A draft mixes an owner row with a claim row, or two actors | Send is refused locally with a typed error instead of admitting under one actor; text and rows stay. |
| Admission succeeds but the transport drops before the turn command is emitted | The daemon refuses with `attachment_turn_not_sent`; no acceptance is awaited, the whole draft stays, and the composer shows the ordinary localized send failure. |
| A `think` is refused or lost after a successful recovery admission | The grant is only reserved, so the same grant is re-admitted on retry without `recovery_grant_invalid`; the rows follow the new request id. |
| The turn becomes durable after a reserved admission | The pending-steer or committed-message transaction consumes the grant; a later admission with that grant is refused and the delivered rows stay attached. |
| Two recovery entries plus byte entries exceed the message limit | The whole admission is refused with `recovery_limit_exceeded`, the reservation rolls back, and a retry with one entry succeeds. |
| A stop outcome is captured after its files were re-admitted | The old source snapshot resolves text only; moved rows are never re-listed or duplicated. |
| A Stop is durable in the daemon but this Client has not projected it, and the draft still holds the admitted preview | The resubmission is paused before admission with localized `recoveryProjectionPending` feedback; no second admission or identity is created, the text and files stay, and the delayed projection collapses the row into the recovered one with its retained thumbnail. |
| A Stop or restart claim command never leaves the Client | The pending or claim marker is cleared, so the paused draft becomes sendable instead of waiting for a recovery that cannot arrive. |
| The paused draft also holds a file this Client never admitted | Only already-admitted rows are paused; a fresh-only send is admitted normally while the recovery is unprojected. |
| The Client restarts with a persisted pending marker | Admission identity is process memory only, so the pause is not inherited across a restart; the daemon-owned recovery is still replayed from session history. |
| A hosted connection sends restored files | The metadata-only entry rides the authenticated command envelope; no relay upload is attempted and the same actor proof is required. |
| A hosted command targets another cloud device | The ingress refuses it as `wrong_device` before any handler work; no grant, row, or session registration changes. |
| A recovery grant passes its 24-hour expiry before any durable turn | The daemon refuses `recovery_grant_expired` with no ids, no row movement, and no consumption; the file is never silently accepted. No production sweep currently reclaims that reserved row set. |
| A hosted input mixes restored files with new bytes | Refused as `recovery_hosted_mixed_unsupported`; nothing is uploaded or dropped and the draft is kept. |
| A repeated acknowledgement after a reserved admission | It replays the identical grant ids, so a lost response is recoverable. |
| The user switches sessions while a removal and an ack are in flight | Each session's projection and draft are independent; no row moves between sessions. |

## Explicit steer refusal (Issue 513 acceptance)

| Scenario | Expected result |
|---|---|
| `steer`, `session.steer`, or `think` with `mode: steer` carries `attachment_ids` on the local WebSocket | Exactly one correlated canonical `error` with `code = steer_attachments_unsupported`; no GatewayEvent is dispatched and no pending-steer, queue, or ownership state changes. |
| The same attachment-bearing steer arrives on the hosted authenticated socket | The same single refusal, preserving the command's `session_id` and `request_id`. |
| The same command targets another cloud device | The existing `wrong_device` guard answers first with one `wrong_device` reply; the steer refusal is not emitted. |
| A text-only steer of any accepted shape | Not intercepted: it keeps its normal admission, queue, or marker delivery and produces no refusal. |

Verified focused coverage (2026-12-07). Client (`fvm flutter test`):
`stop_recovery_ack_result_test` 4, `recovered_draft_attachment_codec_test` 3,
`conversation_cache_store_test` 34, `session_messages_cubit_stop_recovery_test` 9,
`device_conversation_commands_test` 74, `conversation_input_cubit_test` 76,
`recovered_attachment_rail_test` 2, size ratchet 3. Agent (`fvm dart test`):
`attachment_recovery_grant_test` 10, `attachment_admission_recovery_handler_test` 9,
`pending_input_repository_test` 8, `session_execution_state_coordinator_test` 3 +
`steer_coordinator_test` 8, `agent_runner_test --name attachment` 3,
`sanad_bridge_test --name "attachment-bearing steer refusal"` 3,
`server_sanad_gateway_platform_security_test --name "cloud attachment admission ingress"` 2 +
`--name "cloud explicit steer ingress"` 4,
`local_gateway_transport_test --name "attachment-bearing steer"` 1,
agent size ratchet 3. Analyzers clean in both packages; the client ratchet keeps
`session_messages_cubit.dart` at 1563 (allowlist 1571, unchanged).

## Presentation and accessibility

| Scenario | Expected result |
|---|---|
| Press Enter or click Send during running/resuming | Both send `auto`; the tooltip reads `Press Enter to steer`. After the matching pending-steer lifecycle accepts the request, the sent text is cleared from the composer while any newer edit remains intact. |
| Press Control+Enter or Command+Enter | The composer sends `queue`; no newline is inserted. |
| Render pending steer | `Pending` and `Delete pending message` are exposed in English semantics, and cancellation progress disables only that action. New tool activity stays above the unresolved projection. |
| Deliver a steer after later live activity | The delivered identity/revision replaces the temporary row once and moves it directly after its causal tool/message anchor; duplicate lifecycle and reconnect history preserve that order. |
| A pending steer changes state after the user opens another session | Its session-scoped lifecycle is retained, but neither the lifecycle nor its cancellation outcome inserts a bubble into the currently visible session. |
| Render a queued row | Steer and Delete are independently focusable and keep the row visible while awaiting daemon confirmation. |

## Required regression boundaries

- Terminal commit and active-work uniqueness from Tasks 31 and 35 remain
  unchanged: pending steer never becomes a second active work item.
- Waiting/blocked recovery controls remain operable and an explicit queue intent
  does not accidentally inject text into an absent runner.
- Tool-result steering markers remain model-only; neither logs nor visible tool
  output reveal marker internals or pending user text.
- Attachment steer delivery is one row channel: FIFO order is preserved across
  text-only and attachment steers, marker text never carries attachment ids,
  and a pre-API drain cannot overtake a delivered row.
- Live events, history hydration, navigation, reconnect, and restart converge on
  one queue/pending projection per raw request id.

## Automated coverage ownership

- Agent persistence coverage owns lifecycle transitions, revision ordering,
  stale owners, queue mutation transactions, Stop outcome retention, and
  first-writer restart claims plus acknowledgement idempotency.
- Agent orchestration and engine coverage owns active-run selection, safe tool
  boundaries, history-save ordering, cancellation races, Stop barriers, and
  restart recovery.
- Protocol coverage owns typed intents, confirmations, lifecycle/mutation
  outcomes, raw request-id parity, origin routing, and history hydration.
- Client store/model coverage owns revision reducers, per-session isolation,
  history/live deduplication, and Stop draft correlation.
- Client widget coverage owns keyboard intent, tooltips, queue actions, pending
  presentation, progress, and English accessibility labels.
- Composer ownership coverage owns submitted-preview retention: the rail keeps
  the submitted rows through a delayed acceptance, a refused or failed send, and
  the New-conversation remount, clears only when the owning draft leaves the
  cache, and never duplicates a row across a scope change.
- Restored preview coverage owns the exact staged id: one logical row per
  recovered file, the retained thumbnail and Restored marker for the same
  running Client, graceful chip fallback on a cold Client, another device, a
  decode failure, or an eviction, and no pixels in the persisted draft.
- Composer ingress coverage owns the early hosted refusal: a hosted draft with
  restored rows never opens the picker, a pasted image is refused while its text
  still lands in the editor, a drop is refused, and the same draft on a local
  connection still accepts the pick. A recovered draft with an unreplayable row
  is refused before dispatch instead of sending text alone.
- Daemon-backed integration coverage owns long-tool cancel/delivery, restart,
  reconnect, and the complete A-through-E Stop recovery scenario.
