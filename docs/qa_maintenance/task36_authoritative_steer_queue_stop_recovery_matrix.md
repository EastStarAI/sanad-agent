---
title: "Task 36 Authoritative Steer, Queue, and Stop Recovery QA Matrix"
description: "Regression coverage for daemon-owned delivery classification, pending-steer cancellation, queue mutations, lossless Stop draft recovery, and first-writer restart claims."
---

# Task 36 Authoritative Steer, Queue, and Stop Recovery QA Matrix

## Scope

This matrix verifies that the daemon, not the Flutter processing projection,
classifies delivery; that queue and pending-steer mutations are durable and
idempotent; that attachment-bearing auto-intent steers deliver their files
atomically on first-class root user rows while explicit attachment-bearing
steer commands are refused once; that explicit send-now executes one atomic
promotion into first-class user rows of one batch turn; and that Stop and
pending-row Delete return unexecuted input to the correct persisted target
draft without loss or duplication while recovery preserves staged attachment
metadata.

## Delivery classification and identity

| Scenario | Expected result |
|---|---|
| Send `auto` while one owned run is `running` or `resuming` | The daemon classifies the request as pending steer on that exact `ActiveRun.agentRunner`; no second active work item is created. |
| Send an admitted `auto` `think` with ordered `attachment_ids` (including omitted/empty text) during an owned running turn | The daemon classifies it as pending steer and persists the ordered ids in `session_pending_steers.attachment_ids`; no second active work item is created. |
| Send an explicit `steer`, `session.steer`, or `think` with `mode: steer` carrying non-empty or invalid `attachment_ids` | Both local and hosted ingresses emit exactly one correlated `error` (`code: steer_attachments_unsupported`, `is_fatal: false`) before translation; nothing is admitted, queued, started, or widened into a turn. Text-only steers remain unaffected, and the hosted wrong-device guard still wins first. |
| The active run completes while `auto` is in transit | The same request starts once as a normal turn; its text and raw request id are preserved. |
| Send `auto` while the durable state is waiting, blocked, queued, or stopping | No absent or stale runner receives it; the ordinary admission/recovery owner returns the authoritative classification. |
| Send explicit `queue` behind older non-terminal work | One FIFO work item is created and its queued confirmation uses the raw request id. |
| Older work ends before explicit `queue` reaches admission | The request starts normally instead of becoming a queue with no predecessor. |
| A legacy client omits delivery intent | The daemon treats it as `auto`. |
| The UI event id is `user_R` while metadata contains request id `R` | Every promote, delete, cancel, history, and recovery command uses `R`; `user_R` remains display-only. |

## Pending-steer persistence and delivery

| Scenario | Expected result |
|---|---|
| Admit a new steer | The durable `pending` record is saved before confirmation and carries session, raw request, run, generation, receipt time, revision, and any ordered `attachment_ids`. |
| Receive a pending steer snapshot or lifecycle with staged files | The record carries additive ordered public `attachments` descriptors projected from exact session/admission staged rows with no paths or bytes; the pending bubble renders the same ordered image/file grid as the delivered row before acceptance. |
| Reconnect or hydrate the same pending revision | Equal-revision hydration refreshes and reconciles the pending record and descriptor grid; older revisions do not replace newer state, the temporary row is not duplicated, and delivery deduplicates into the durable root row's attachments once. |
| Repeated admission | No second record, buffer entry, or timeline bubble is created and revision does not advance. |
| Deliver an attachment-bearing steer at the post-tool boundary | `user_attachments` rows become `attached` with the delivered `message_id`, the first-class `role: user`, `input_kind: root_turn`, `replay_eligible: true` row carries the attachments in admitted order, no `staged` row remains for that admission, and history projection returns `attachments`. |
| Claim mismatch for an attachment-bearing steer | The whole delivery transaction rolls back, the steer stays pending with its ids, staged rows stay intact, and the active turn still answers. Text-only steer behavior stays unchanged. |
| Queued message with admitted files promoted to steer | The pending row copies ordered ids from the durable work-item `eventMetadata.payload.attachment_ids`. |
| Receive duplicate or older lifecycle events | The client retains the highest revision and never resurrects cancelled input. |
| A long tool is executing | One `Pending` user bubble appears, but the text is absent from model context until a safe delivery boundary. |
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

## Atomic send-now and first-class steer rows (Plan 566)

| Scenario | Expected result |
|---|---|
| Daemon capabilities include `pending_steer_send_now_v1` | The Client exposes the pressable localized `sendNow` action (`Send now`) on a pending row and keeps Delete pending available. |
| Capability absent (old daemon) | The pending row renders the previous non-interactive `Pending` label; no send-now, stop, steer, draft-recovery, or send command is emitted. |
| Press Send now on pending target M | Exactly one `session.pending_steer_send_now` command carries only `request_id`, `session_id`, and `message_id`; no text, attachments, flags, or resend fields. The button is disabled for that target while in flight. |
| Active turn executes a slow tool when send-now arrives | Only the active turn is interrupted; executing tools terminalize as `cancelled` / `user_stop`, and ordinary FIFO queued messages remain intact. No stop-draft recovery outcome is created and the composer draft is untouched. |
| Two pending steers A/B plus an older queued message exist | All pending rows promote in `received_at ASC, request_id ASC` order as separate `role: user`, `input_kind: root_turn`, `replay_eligible: true` rows reusing their admitted `message_id`s and own raw `request_id`s, sharing one fresh batch `turn_id`; the first receipt-order anchor owns the single promoted work item ahead of the older queued message, sibling rows never dispatch separately, and the batch produces one provider call and one assistant answer. |
| Promote pending rows with staged files | Each row claims its ordered staged `user_attachments` rows into its root message inside the single promotion transaction; the anchor promoted work item's `eventMetadata.payload` carries `attachment_ids`; any claim mismatch rolls the whole transaction back, leaving pending and staged rows intact. |
| Authoritative event order | Cancelled tool terminal(s) publish first, then `stopped` when an active turn existed (omitted when idle), then `session.pending_steer_changed` delivered updates, promoted canonical user rows in receipt order, `session.pending_steer_send_now_result`, execution snapshot, and only then the single anchor-owned promoted batch turn dispatch. |
| Exact retry with the same `(session_id, request_id)` | Returns the stored receipt outcome with no second interruption or promotion. |
| Reuse a receipt `request_id` for another target | Returns `error` / `request_conflict` without mutating anything. |
| Target is `delivering`/`delivered` or `cancelled`/`recovered` | Returns `already_delivered` or `already_cancelled` respectively with no mutation; unknown/other-session target returns `not_found`; no-op/error outcomes store no receipt. |
| Promotion transaction fails mid-commit | Tool terminals, work cancellation, root rows, work items, snapshot, and receipt roll back together; the pending rows remain retryable and the result is `error` / `storage_unavailable` with the same command `request_id`. |
| A second client or second concurrent intent targets the same pending row | Serialization produces one `promoted` outcome; the later intent returns `already_delivered` and every client reconciles to the same authoritative rows from events. |
| New normal steer after a tool batch or at the final boundary | Non-interrupting append of a separate user row after the tool results; tool content is unchanged and contains no steer marker or steer text. |
| Promoted/steered row edit or retry | The row is an ordinary replayable latest-root target; legacy embedded steer rows remain readable, `input_kind: steer`, and excluded from replay. Replaying one promoted row removes the superseded tail by exact row identity (`request_id`/`message_id`, null session allowed), never widens by the shared batch `turn_id`, keeps earlier same-turn siblings visible and exempt from turn/run tombstones, and adds only a message tombstone with authoritative hydration when the boundary is absent or ambiguous. |
| Daemon restarts after promotion | Recovery never re-sends or re-promotes delivered rows; legacy embedded steer history remains readable. |
| Stop after send-now promotion cancels queued promoted rows | The cancelled promoted roots stay visible as ordinary history with their batch `root_precommitted` markers cleared; Stop excludes them from draft-recovery items so they never return to the composer, while the next normal turn includes both roots in provider history and answers correctly. |
| Delete a pending steer with a client `recovery_owner_token` | A winning `cancelled` outcome atomically stores a durable `pending_delete` outcome keyed by the cancel command request id with one `pending_steer` item and publishes `session.stop_draft_recovery` after the cancel result; queued messages stay intact. Non-cancelled outcomes and token-less legacy cancels store no outcome and publish no event. |
| Delete pending outcome ownership and redelivery | The owning Client flushes its persisted owner marker before sending cancel, prepends the deleted text once to the target persisted draft, acknowledges once by matching owner token, and dedupes by request id across restart. An unacknowledged outcome is returned by history until ack; a wrong token or non-owning client is rejected/ignored, and rejection/disconnect clears the local marker. |
| Delete pending while another conversation or no conversation is selected | Only the target session's persisted draft changes (`recovery_reason = pending_delete`); the currently selected composer/timeline stays untouched, and queued messages are not cleared. |
| Delete a promoted queued message | Its queued work item and `root_precommitted` marker clear in the same transaction while the root row stays chronologically visible; the next normal turn includes the root. |
| Restart/recovery cleanup drops queued promoted work | Cleanup clears each surviving promoted root's `root_precommitted` marker and bumps history revision; normal turns include the visible roots. |
| Target becomes `already_delivered` while send-now is interrupting | Non-promoted finalization cancels active work, commits prepared tool terminals, publishes `stopped` and the `already_delivered` result, writes no receipt, and releases guards for the next turn. |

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
| Stop after send-now promotion contains promoted batch roots | Stop excludes already-promoted batch roots from recovered draft items while still cancelling their non-terminal promoted work and clearing `root_precommitted`; roots remain visible ordinary history, and only genuinely pending steers and ordinary queued work return to the initiating composer. |
| Stop, pending-delete, or restart recovery includes an input with staged files | Each recovered item carries additive `attachments` descriptors (`attachment_id`, `media_id`, `sha256`, `safe_name`, `mime_type`, `kind`, `byte_size`) for `staged` rows only, ordered by `created_at` then `attachment_id`; `media_id` and `sha256` are emitted only while the Agent store still finds the staged payload (a payload removed at restart keeps the named descriptor without media identity, so no doomed read is sent), attached rows are never offered, text-only items omit the field, and recovered pending rows keep `attachment_ids`. Recovery never claims staged rows or resends input, the pending bubble disappears, and the owning Client checks attachment policy and descriptor duplicates before reading bytes, restores the text to the target persisted draft and the files to that draft's composer scope from the existing attachment media route (append in order, no duplicates, never replacing attached files, cancelling an in-flight read on draft discard or conversation deletion); a file that is not taken or whose bytes can no longer be read stays named in the rail as unavailable in its scope and is never sent, and Send/Enter say to remove it. |
| Recovery acknowledgement succeeds | The daemon timestamps the outcome and clears stored item text; repeating the acknowledgement is harmless. |

## Presentation and accessibility

| Scenario | Expected result |
|---|---|
| Press Enter or click Send during running/resuming | Both send `auto`; the tooltip reads `Enter: steer the reply`, the platform's `Cmd+Enter` or `Ctrl+Enter: add to queue`, and `Shift+Enter: new line`. After the matching pending-steer lifecycle accepts the request, the sent text is cleared from the composer while any newer edit remains intact. |
| Press Control+Enter or Command+Enter | The composer sends `queue`; no newline is inserted. |
| Render pending steer | Image and file cards appear before text in admitted order through the shared user attachment grid, and authenticated loopback/hosted media lookups resolve exact-session staged rows without exposing paths. `Delete pending message` remains available. With `pending_steer_send_now_v1` the waiting label is the pressable localized `sendNow` action (`Send now`), disabled only while that target is in flight; without the capability the non-interactive `Pending` label remains. Cancellation progress disables only the cancellation action, and new tool activity stays above the unresolved projection. |
| Render an attachment-bearing Arabic or English user row (pending steer or delivered) | Content follows the message's resolved text direction, not the ambient UI direction: Arabic text and the attachment grid align right together, English text and the grid align left together, and Arabic text-only rows keep their existing right alignment. Queued rows remain text-only previews without an attachment grid. |
| Deliver a steer after later live activity | The delivered identity/revision replaces the temporary row once and moves it directly after its causal tool/message anchor; duplicate lifecycle and reconnect history preserve that order. |
| Lifecycle-first delivery arrives before the canonical root row | After `delivered` with `delivery_mode: user_row`, the existing transient row and its attachment image/file grid remain visible (pending controls removed) with no blank frame or lost thumbnail; when the canonical root row arrives by raw request id it replaces the transient row exactly once, leaving one row and one ordered grid. Tests assert state between the two events for normal delivery and Send-now promotion. |
| A pending steer changes state after the user opens another session | Its session-scoped lifecycle is retained, but neither the lifecycle nor its cancellation outcome inserts a bubble into the currently visible session. |
| Render a queued row | Steer and Delete are independently focusable and keep the row visible while awaiting daemon confirmation. Copy sits beside them and writes that row's exact text to the clipboard with the shared toast and check-mark feedback. |

## Required regression boundaries

- Terminal commit and active-work uniqueness from Tasks 31 and 35 remain
  unchanged: pending steer never becomes a second active work item.
- Waiting/blocked recovery controls remain operable and an explicit queue intent
  does not accidentally inject text into an absent runner.
- New steers and promoted send-now rows never mutate tool results or inject
  steer text into tool output. Legacy tool-result steering markers remain
  readable/model-only; neither logs nor visible tool output reveal marker
  internals or pending user text.
- Live events, history hydration, navigation, reconnect, and restart converge on
  one queue/pending projection per raw request id.

## Failed-turn closure alongside steer/queue (460a)

| Scenario | Expected |
|---|---|
| Terminal provider failure or deterministic local failure with queued input waiting | The owned turn closes as `cancelled` without a blocked notice, no suspended run is registered, interrupted tools receive neutral unknown-outcome results, one display-only `failed_turn` row commits atomically with notice deletion, and the next queued FIFO item drains after notice clear → snapshot → `failed_turn`. The failed row never reaches the provider request. |
| New message after failed turn, before and after daemon restart | The new message is admitted as a new turn immediately, never queued behind the closed failure; a duplicate request id produces one turn; the failed card remains durable only in history. |
| Retry or Change model/provider from the failed card | Manual Retry is always exposed on the latest active root for every failure class, never gated by retryability, and targets via `session.turn_replay` with committed root identity, expected revision, and `require_latest_root`; the daemon rejects a stale card with a newer committed root as `not_latest_turn` without Stop or mutation on initial or revision-retry admission, leaving ordinary earlier-message replay unchanged. Change model/provider keeps each class's existing `uiActions` behavior and updates the session route then replays with the selected provider/model; cancelling changes nothing. Older failed cards expose no actions. |
| Pending steer or queued work coexists with a terminal failure | Plan 566 steer and queue ownership is unchanged: the failed turn closes its own owned work only, pending/queued classification remains daemon-authoritative, and no failed accomplishment is reported as a final answer. |

## Automated coverage ownership

- Agent persistence coverage owns lifecycle transitions, revision ordering,
  stale owners, queue mutation transactions, Stop outcome retention,
  first-writer restart claims plus acknowledgement idempotency, pending-delete
  atomic capture, staged attachment recovery metadata, and send-now
  receipt/idempotency/conflict/rollback transactions
  (`pending_input_repository_test.dart`, `pending_steer_send_now_coordinator_test.dart`).
- Plan 622 coverage owns explicit attachment-bearing steer refusal at the
  bridge, hosted ingress, and local WebSocket ingress; attachment root-row
  claim and rollback; Send-now attachment claims; real `BaseOpenAIAdapter`
  outbound HTTP body capture proving that a queued file promoted by the
  text-only Steer action and a Send-now two-root file batch (including an
  attachment-only root) serialize decoded file parts once each, in order, on
  their own wire user rows with one batch request and no earlier disclosure;
  recovery attachment metadata; pending snapshot public descriptors and exact
  staged media resolution; and Client pending attachment grid, lifecycle-first
  delivery gap retention, hydration, duplicate-free canonical replacement,
  per-message RTL/LTR alignment of text and attachment grids on pending and
  delivered rows, text-only Delete draft return with composer file restoration
  explicitly out of scope, and refused-send draft retention with localized
  feedback
  (`attachment_store_test.dart`, `steer_coordinator_test.dart`,
  `pending_steer_send_now_coordinator_test.dart`, `pending_input_repository_test.dart`,
  `sanad_bridge_test.dart`, `server_sanad_gateway_platform_security_test.dart`,
  `local_gateway_transport_test.dart`, `hosted_binary_relay_test.dart`,
  `pending_steer_send_now_test.dart`, `conversation_input_cubit_test.dart`,
  `pending_steer_attachments_test.dart`, `pending_steer_projection_test.dart`).
- Agent orchestration coverage owns send-now command routing and atomic runtime
  behavior (`session_pending_steer_send_now_command_handler_test.dart`,
  `pending_steer_send_now_test.dart`, `task36_protocol_test.dart`,
  `agent_runner_test.dart`) including batch single-turn dispatch, Stop draft
  exclusion, and pending-delete outcome rollback.
- Agent orchestration and engine coverage owns active-run selection, safe tool
  boundaries, history-save ordering, cancellation races, Stop barriers, atomic
  send-now interruption/promotion ordering, separate steer user rows, batch
  precommitted-root release, and restart recovery.
- Protocol coverage owns typed intents, confirmations, lifecycle/mutation
  outcomes, raw request-id parity, additive cancel/recovery ownership,
  origin routing, and history hydration.
- Client store/model coverage owns revision reducers, per-session isolation,
  history/live deduplication, exact-row replay boundaries, and Stop/pending
  delete draft correlation (`turn_replay_projection_test.dart`,
  `device_conversation_event_handler_test.dart`,
  `device_conversation_commands_test.dart`,
  `socket_conversation_repository_test.dart`).
- Client widget and cubit coverage owns keyboard intent, tooltips, queue
  actions, pending presentation, the capability-gated `sendNow` action and
  in-flight disablement, progress, composer draft preservation, localized
  labels, and pending-delete target-draft restoration
  (`pending_steer_event_tile_test.dart`, `pending_steer_send_now_cubit_test.dart`,
  `session_messages_cubit_stop_recovery_test.dart`, `session_cubit_test.dart`).
- Daemon-backed integration coverage owns long-tool cancel/delivery, restart,
  reconnect, and the complete A-through-E Stop recovery scenario.
