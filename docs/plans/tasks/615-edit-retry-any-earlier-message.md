---
title: "Task 615: Edit and Retry Any Earlier User Message"
description: "Lift the latest-root-only and pre-compaction replay restrictions so every eligible durable root user row exposes Edit and Retry, with the existing warning and soft rewind unchanged."
status: "complete"
current_gate: "Closed"
review_remaining: "0%"
priority: "high"
scope: "Agent turn replay admission/rewind, Client replay controls, protocol/contract docs, QA matrix"
depends_on: "PR #570 merged (exact-row replay boundary and first-class steer/send-now root rows)"
---

# Task 615: Edit and Retry Any Earlier User Message

## Goal

Let the user edit or retry **any** earlier user message in a conversation, not
only the latest one (Issue #615). Editing or retrying an earlier message uses
exactly the existing flow: the existing replay-safety warning appears, and on
confirmation the existing soft rewind drops everything from that message
through the active tail and dispatches the replacement turn. The only behavior
change is lifting the latest-root-only restriction (Agent admission and Client
controls). A user message is a user message: typed, queue, steer, Send now,
and batch origins behave identically.

## Locked decisions and scope

Owner decisions from Issue #615 are binding:

1. **No behavior change beyond lifting latest-only.**
   - The existing warning (`unsafe`/`unknown` tool safety, steer-drop
     confirmation) and the existing soft rewind run unchanged from the chosen
     message. No new dialog, no new count, no new tool-side-effect warning, no
     fork.
   - Agent: `TurnReplayService.inspect` no longer rejects an earlier root with
     `targetIsNotLatestTurn` or a pre-compaction target with
     `targetPrecedesCompaction`.
   - Agent: `commitSoftRewindAdmission` still compare-and-swaps
     `history_revision`, revalidates the exact target row
     (`message_id`/`turn_id`/`request_id`) as active and replay-eligible in the
     transaction, and supersedes from that exact row through the active tail;
     it never widens the boundary by shared batch `turn_id` (PR #570).
   - Client: `BrainActivityView` sets `canReplay` from the event's own
     replayable-root eligibility on every user row, not only the latest
     replayable root index; anchored pages with `hasNewerHistory` remain
     read-only.
2. **Controls on every user message, including messages older than a context
   compaction.** Editing or retrying such a message drops everything after it,
   the compaction included. The completed compaction projection boundary and
   its history lifecycle row leave active history, while the durable operation
   record stays stored with a separate `superseded_by_turn_id` marker that
   keeps completed/failed status, summary, and diagnostics retrievable; marked
   rows are excluded from active boundary reads, lifecycle hydration, and fork
   cloning. Older compactions that precede the chosen message remain intact.
3. **No special cases by origin.** Typed, queue, steer, Send now, and batch
   rows are ordinary replay targets once they carry durable root identity.
   Legacy embedded steer rows and pending steers remain non-replayable.
4. Keep history-revision CAS, exact-row replay boundaries (PR #570), and
   multi-client reconciliation from authoritative events intact.

### Study: pre-compaction rows and the rewind

Compaction is a non-destructive model-context projection, not a history
mutation:

- `CompactionBoundaryRepository.completeStarted` only completes a
  `session_compaction_operations` row; message rows are never rewritten or
  deleted.
- `ModelProjectionBuilder.buildForSession` computes the model context per
  request from active history: summary projection + retained tail + rows after
  the boundary. History hydration returns every active message row; the
  compaction boundary does not hide or remove pre-compaction rows.
- Pre-compaction rows therefore remain `history_status = active` in the
  `messages` table (original rows before the retained tail were never
  superseded), so the rewind can restore them without inventing storage.
- Soft rewind supersedes every active row from the target through the tail and
  inserts the replacement as active. Rows before the target stay active. To
  drop the compaction itself, the same rewind transaction marks terminal
  (`completed`/`failed`) `session_compaction_operations` rows whose
  `tail_end_message_id` is at or after the target row id with
  `superseded_by_turn_id`: marked rows no longer drive model projection,
  lifecycle hydration, or fork cloning, while their operation id, status,
  summary, and diagnostics remain stored and retrievable through diagnostics
  lookup. Older boundaries whose retained-tail end precedes the target stay.
- Edge covered by this rule: a target inside the retained tail
  (`tail_start < target <= tail_end`) previously left `tail_start` present
  and only `tail_end` superseded, which the existing
  "rewritten retained-tail end projects the replacement suffix" validity path
  would keep applying. Marking the dropped operation row superseded closes that
  gap without changing the structural-rewrite projection behavior.

Limits kept from existing contracts:

- Legacy/migrated rows without complete `message_id`, `turn_id`, or raw
  `request_id` stay non-replayable (`identity_incomplete` /
  `turn_boundary_not_found`); never match by text or timestamp.
- Confirmation declines perform no Stop and no history mutation.
- The replacement user record is the durable accepted input; provider failure
  after acceptance does not restore superseded rows.
- Superseded message rows remain stored in SQLite for audit and recovery and
  are not resurrected by reconnect, cache hydration, or late live events.
- Daemon authorization remains authoritative for direct commands.

Out of scope: new dialogs/counts, fork-on-edit, history rewrite/backfill of
legacy steer rows, markdown/event-tile rendering files owned by another
writer, and live QA on a Test Home (tracked as a follow-up).

## Gates

### G0 — Task plan and draft PR
- [x] Write this task file with goal, locked decisions, ordered gates,
  acceptance criteria, DoD, and follow-ups.
- [x] Commit the task file and push the branch.
- [x] Open a Draft PR with `Closes #615` and labels `type/feature`,
  `comp/agent`, `comp/client`, `comp/protocol`, `size/*`.
- [x] Fix the `size/*` label once the final diff is known.

### G1 — Red-first tests
- [x] Agent replay service tests prove the new admission: an older root turn
  replays and supersedes the newer tail; a pre-compaction target replays and
  drops the compaction (including a target inside the retained tail); a
  compaction preceding the target stays; exact-row/CAS boundaries remain.
- [x] Agent replay command handler tests prove older and pre-compaction targets
  are accepted after authoritative idle with no `not_latest_turn` /
  `target_precedes_compaction` outcomes.
- [x] Client tests prove Edit/Retry controls render on every eligible root
  row, including rows before a completed compaction, and stay hidden for
  pending/legacy steer rows, superseded rows, and anchored pages with
  `hasNewerHistory`.
- [x] Client projection test proves accepted replay from an earlier root hides
  the exact tail (including later roots and the compaction event) while
  keeping earlier rows.
- [x] Run each focused test file before implementation and record the red
  evidence: Agent service 4 failing (older root, pre-compaction tail,
  pre-compaction restore, first batch root), handler 2 failing (compacted
  target, older root), Client widget 2 failing (multi-root controls, compaction
  controls); projection test green (existing exact-tail reconciliation).

### G2 — Agent implementation
- [x] `TurnReplayService.inspect` admits any active replay-eligible root row
  and removes the latest-only and compaction failure paths.
- [x] `TurnReplayService.admitReplacement` /
  `SessionForkCommitRepository.commitSoftRewindAdmission` revalidate the exact
  active replayable target row under the history-revision CAS and supersede
  from that row through the tail.
- [x] `CompactionBoundaryRepository` marks terminal compaction operations at
  or after the target row superseded inside the soft-rewind transaction
  (retaining the record for diagnostics; review-626 replaced the initial
  deletion).
- [x] `SessionTurnReplayCommandHandler` outcome mapping matches the reduced
  failure set.
- [x] Focused agent tests pass (`turn_replay_service_test.dart` 24,
  `session_turn_replay_command_handler_test.dart` 26,
  `attachment_replay_boundary_test.dart` 5; `fvm dart analyze` clean).

### G3 — Client implementation
- [x] `BrainActivityView` exposes Edit/Retry on every replayable root user row
  (`event.isReplayableRootTurn`) when the authoritative tail is loaded.
- [x] Remove the latest-replayable-root and completed-compaction cutoff logic.
- [x] Keep exact-row tail reconciliation and confirmation flows unchanged.
- [x] Focused client tests pass (`brain_activity_inline_edit_test.dart` 23,
  `brain_activity_view_scroll_test.dart` 37,
  `turn_replay_projection_test.dart` 12; `fvm flutter analyze` clean).

### G4 — Docs, contracts, and QA matrix
- [x] Update `docs/technical/message_turn_replay_protocol.md` for any-root
  replay, compaction drop, and surviving outcomes.
- [x] Update `docs/product/message_edit_retry_ux.md` and
  `docs/qa_maintenance/message_edit_retry_qa.md` (QA matrix incl. earlier
  messages, compaction, origin-neutral cases, multi-client reconciliation).
- [x] Update owning contracts: `agent/lib/interfaces/runtime/AGENTS.md`,
  `agent/lib/evolution/db/AGENTS.md`,
  `agent/lib/interfaces/platforms/sanad_gateway/AGENTS.md`,
  `client/lib/features/conversations/AGENTS.md`, and
  `client/lib/features/conversations/presentation/AGENTS.md`.
- [x] Keep client error-message compatibility mappings for older daemons
  (`not_latest_turn`, `target_precedes_compaction`).

### G5 — Verification and close-out
- [x] Run focused analyzer checks in `agent/` and `client/`.
- [x] Run each focused test file to green and record bounded results: Agent
  `fvm dart analyze` clean; `turn_replay_service_test.dart` 24,
  `session_turn_replay_command_handler_test.dart` 26,
  `attachment_replay_boundary_test.dart` 5; Client `fvm flutter analyze`
  clean; `brain_activity_inline_edit_test.dart` 23,
  `brain_activity_view_scroll_test.dart` 37,
  `turn_replay_projection_test.dart` 12; both File Size Ratchet guards pass
  (Agent compaction repo 1172/1173, Client `brain_activity_view` 1415/1426).
- [x] Review the full diff for secrets, generated output, scope creep, and
  File Size Ratchet compliance (no schema migration, no markdown/event-tile
  rendering edits, no runtime processes or Test Homes touched).
- [x] Run `graphify update .` after code changes.
- [x] Tick every gate, update current status/remaining estimate, and commit +
  push.

### Review fixes (review-626)
- [x] Finding 1: instead of deleting affected terminal
  `session_compaction_operations` rows, mark them superseded in the same CAS
  transaction with a separate marker while keeping completed/failed meaning;
  exclude marked rows from active boundary, lifecycle hydration, and fork
  cloning; diagnostics lookup still finds them; same cutoff; additive schema
  column and regenerated snapshots only if needed. Added
  `superseded_by_turn_id` and regenerated all four schema snapshots.
- [x] Red-first test proves the compaction record stays stored while neither
  projection nor hydration uses it (and fork cloning/diagnostics lookup
  behave accordingly): replay service tests 2 failing and handler test 1
  failing before the fix; repository and fork tests now cover retention,
  completed/failed preservation, diagnostics lookup, active-read/hydration
  hiding, and fork exclusion.
- [x] Finding 2 (document, do not implement): record the actual live
  limitation (a second client may miss a genuinely new compaction tile until
  hydration after replay) in the replay protocol doc and Follow-ups; correct
  wording that says these events are unconditionally live-reconciled.
- [x] Update protocol/UX/QA/contracts and schema snapshots as needed; focused
  Agent tests and analyzer, Client tests and analyzer, ratchet guards, and
  `graphify update .` green; commit and push. Final runs: Agent analyze clean
  (schema 11, repository 40, restart 2, projection 23, replay 24, fork 18,
  handler 26, attachment 5, ratchet 3); Client analyze clean (inline 23,
  scroll 37, projection 12, ratchet 3).
- [x] Ratchet re-check: moved the cohesive rewind/supersede-marking
  responsibility for terminal compaction operations out of
  `CompactionBoundaryRepository` into new small owner
  `CompactionRewindSupersessionRepository`
  (`agent/lib/evolution/db/compaction_rewind_supersession_repository.dart`);
  lowered the `compaction_boundary_repository.dart` allowlist cap from 1173 to
  1146 after `fvm dart format`; moved its focused marking coverage to
  `agent/test/evolution/compaction_rewind_supersession_repository_test.dart`;
  formatted touched files, ran changed test files one by one, ratchet guard,
  and analyzer green.

## Acceptance Criteria

- [x] Given an older active root user turn with complete durable identity,
  when inspected and admitted by the daemon, then it is accepted, every active
  row from that exact row through the tail becomes superseded, and the
  replacement row is active.
- [x] Given a replay target at or before a completed context compaction, when
  admitted, then the dropped terminal compaction operation is marked
  superseded and retained, its summary is not projected, its lifecycle row is
  absent from hydrated history, fork cloning excludes it, diagnostics lookup
  still finds it with completed/failed status intact, and the original
  pre-compaction message rows before the target remain active and projected.
- [x] Given a completed compaction that precedes the replay target, when an
  older pre-compaction row after it is replayed, then that compaction operation
  and its projection boundary remain.
- [x] Given two roots sharing a batch `turn_id`, when the earlier root is
  replayed, then the exact-row boundary still supersedes from the chosen row
  through the tail and no shared-`turn_id` widening occurs in client
  reconciliation.
- [x] Given a stale `history_revision`, wrong target identity, missing target,
  steer target, or declined confirmation, then no history mutation occurs.
- [x] In the Client, every replayable root user row (latest, older, or before
  a completed compaction) renders Edit and Retry, while pending/legacy steer
  rows, superseded rows, identity-incomplete rows, and anchored pages with
  `hasNewerHistory` render none.
- [x] Automated focused tests in Agent and Client prove all of the above.

## Definition of Done

- [x] Agent and Client focused tests green; analyzers pass for changed code.
- [x] Protocol, product UX, QA matrix, and owning `AGENTS.md` contracts updated
  in the same change.
- [x] Additive `superseded_by_turn_id` compaction column with regenerated
  schema snapshots and no destructive migration; no markdown/event-tile
  rendering files touched; no runtime processes or Test Homes started or
  stopped.
- [x] Graphify updated (`graphify update .`) after code changes.
- [x] Task checkboxes/status reflect the completed gates.
- [x] Draft PR carries `Closes #615`, required labels, and no attribution
  lines.

## Follow-ups

- Live QA verification of earlier-message edit/retry, including a
  pre-compaction target, on a disposable Test Home.
- Historical task plans (`460a`, `460b`) still mention latest-only failed-turn
  retry semantics; consolidate when the failed-turn card work is reconciled.
- Known live limitation (review-626 Finding 2, not implemented): compaction
  lifecycle events carry a stable `compaction_id` but no turn/run identity, so
  the existing Client session replay barrier blocks all identity-less late
  events after accepted replay. A second client may correctly hide the old
  tail yet miss a genuinely new compaction tile until authoritative history
  hydration after the replay, and it does not distinguish retired compaction
  ids. Filtering compaction lifecycle events by retired `compaction_id` is
  deferred.

## Current Status

All gates G0–G5, the review-626 fixes, and the ratchet re-check are closed;
remaining work 0%. Compaction records are retained with a separate superseded
marker, rewind marking lives in `CompactionRewindSupersessionRepository`, the
`CompactionBoundaryRepository` allowlist cap is lowered to 1146, focused Agent
and Client tests and analyzers are green, both size-ratchet guards pass,
contracts and docs are updated, the graph is refreshed, and the task is ready
for protected review.
