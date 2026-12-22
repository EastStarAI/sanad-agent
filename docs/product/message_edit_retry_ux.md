---
title: "Message Edit and Retry UX"
description: "Specification for inline edit, attachment restoration, and retry of any durable root user turn, including earlier and pre-compaction turns, without deleting original history."
---

# Message Edit and Retry UX

## Scope

Sanad exposes Edit and Retry for every active durable **root user turn** whose
canonical event carries stable `message_id`, `turn_id`, and raw
`request_id`, plus daemon-authored `input_kind=root_turn` and
`replay_eligible=true`. Missing or false eligibility fails closed in the UI. The
controls appear and are usable as soon as the root message commits durably,
including while its run is active; the daemon owns the safe Stop, idle boundary,
and rewind. Live and hydrated projections expose the same identity and
eligibility. An anchored history slice with a known newer suffix remains
read-only until the authoritative tail is loaded.

Earlier root turns are editable and retryable like the latest one. A user
message is a user message regardless of origin: typed, queued, steered, Send
now promoted, or part of a multi-message batch all get the same controls and
behavior. Editing or retrying an earlier message drops everything after that
message — including later user turns and any context compaction — using the
existing soft rewind and confirmation flow, with no extra dialog, count, or
fork picker. A completed compaction is not a read-only cutoff; a target before
or inside a compaction drops that compaction and restores the earlier original
messages to the model projection.

Steer bubbles are never editable or retryable when they are pending steers,
legacy embedded steer rows, or steers reconstructed from tool-result metadata.
Those events keep their existing Cancel/Delete or read-only presentation; new
steered and Send now rows are first-class root turns and follow the root-turn
rule above.

## Inline edit

- Edit replaces the root user message body with an inline multiline input in
  the same timeline position.
- `Send` and `Cancel` appear below the input, aligned to its leading edge.
- Desktop hardware Enter submits the edit and Shift+Enter inserts a line break.
  Android/iOS software-keyboard Enter inserts a line break; the visible Send
  button submits the edit.
- Cancel restores the original bubble without contacting the daemon.
- Navigating to another session, device, or New Conversation cancels the
  transient edit draft.
- The edit controls are disabled while replay confirmation or dispatch is
  pending.

## Attachments during edit

- An editable user turn restores its ordered image thumbnails and file cards above the multiline input. Existing attachments are ready references and are not uploaded again.
- Existing image attachments show their real thumbnail in the edit rail, loaded asynchronously through the same media loader and session as the message bubble. Only an available canonical reference is requested; an unavailable one keeps the generic image icon without a request. While loading, an inline progress indicator fills the thumbnail slot. A failed load falls back to the generic image icon without breaking the rail or disabling actions, and tapping that icon retries. Rebuilding the conversation does not refetch an unchanged thumbnail, and closing the edit cancels in-flight loads. New attachments keep their local preview.
- The user may remove an existing attachment or add a new one through paste, drag/drop, or the `+` File Picker beside Permission Mode.
- Every new file follows the 5 MiB per-file, four-file, and 20 MiB aggregate limits. Save remains disabled while validation or upload is pending.
- A failed new attachment keeps the inline edit and original canonical bubble intact, with Retry and Remove actions. Cancel discards attachment edits and restores the original message without cleanup of files it still references.
- Save & Retry changes the turn only after every new attachment is admitted and the daemon accepts replay. A removed attachment is cleaned only when no canonical message owns it.

## Retry

Retry reuses the selected root user turn text. Edit Send uses the edited text.
Both use the provider instance, model, and thinking selection currently
displayed when the final replay request is submitted.

## Failed turns

A terminal provider failure parks the request as a blocked recovery notice,
not a `failed_turn` card: the notice offers Retry (alongside the class's other
actions such as Change provider) and the parked request stays resumable.
Sending a new message while it is parked replaces the failed request and starts
the new turn carrying both prompts; Retry without a new message resumes the
parked request instead, on the provider instance and model currently shown in
the composer.

A deterministic local failure (image capability, history projection,
thinking-wire rejection, storage full) closes the turn as a durable
`failed_turn` card. The daemon's message is the
primary card text; an optional provider message appears as secondary labeled
text and is never translated. Retry appears on the latest active root for
every failure class and is never gated by the descriptor's retryable flag; it
replays the prompt as a new turn through `session.turn_replay` instead of
resuming a suspended run. Change model/provider appears only when the
descriptor actions include `change_provider`, preserving each failure class's
existing `uiActions` behavior; it updates the session route and then
replays with the selected provider instance and model, while cancelling
changes nothing. Older failed cards stay read-only with the localized
unavailable label/tooltip. Retry carries the daemon-enforced latest-root
precondition through the history-revision retry: if another client commits a
newer turn while the card or picker is open, the daemon rejects the stale card
as `not_latest_turn` without rewinding the newer history; ordinary
earlier-message edit/retry remains unchanged. Accepted replay soft-rewinds the
failed card with the replaced tail.

## Tool side-effect confirmation

The daemon classifies the target root turn as `safe`, `unsafe`, or `unknown`
from durable tool-call and replay-safety metadata across the whole turn.

- `safe` proceeds without a side-effect warning.
- `unsafe` warns that file or external-system changes may repeat.
- `unknown` warns that Sanad cannot verify replay safety.
- Canceling the warning performs no Stop and no history mutation.
- Continuing submits an explicit confirmation and then enters the authoritative
  idle boundary.

If the original turn contains one or more steers, the confirmation also warns
that those steering messages will not be sent again. When tool safety and steer
dropping both require approval, Sanad combines both warnings in one dialog and
one Continue action submits both explicit confirmation flags. Canceling that
single prompt performs no Stop and no history mutation.

## Original history

Successful Edit or Retry does not delete the original turn. The previous root
message and everything after it — later turns, reasoning, tool calls, and
dependent steers — become inactive, while any dropped compaction operation is
marked superseded and hidden from active history and projection while its
record stays stored for diagnostics. Messages before the target remain active
and stored. The timeline remains unchanged until the daemon accepts replay; it then
removes the old visible tail immediately and shows the durable replacement
without allowing delayed tool or stream events to restore the old attempt. If
the visible page does not contain the target boundary, Sanad refreshes the
authoritative tail instead of guessing. Reopening the session after success
shows the same active history; the original attempt does not reappear.

## User-visible failure behavior

Sanad keeps the original timeline unchanged when the turn boundary is missing,
the target is a steer, the target is no longer active, confirmation is declined,
history revision is stale, or the daemon cannot reach idle. Legacy messages
without durable identity are not guessed or replayed. A stale failed-card
Retry rejected as `not_latest_turn` (or an older daemon's general
`not_latest_turn` / `target_precedes_compaction` outcome) leaves newer history
untouched; clients show the compatible failure copy without mutating history.
