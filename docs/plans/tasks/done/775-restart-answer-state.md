---
title: "775: A card answered after a restart ends its task row"
status: "completed"
current_gate: "G6"
remaining_estimate: "0%"
priority: "normal"
parent_plan: "../252-background-tools.md"
base_branch: "fix/771-background-card-answer"
merge_into: "main"
size: S
weight: 3
estimate_time: "45m"
estimate_lines: 100
estimate_rationale: "S by one Agent owner plus one focused resume test; weight 3 because the terminal state must ride the real result without a second history entry or model message, and an allowed command must report its own end."
---

# 775 - A card answered after a restart ends its task row

## Goal

When the Agent restarted while a moved question, secret or permission card
waited and the user answers, the terminal task state reaches the Client with
the call's real result, so the Background tasks row ends instead of staying
"Running" or "Waiting for you" until the conversation is opened again.

Found by the review of card 424 (card 425).

## Root cause (file:line)

1. **The resume emits a plain tool result.**
   `agent/lib/interfaces/runtime/suspended_resume_service.dart:348-390` builds
   the tool event and forwards only the coordinator's `background` block.
   In the adopted-claim path
   `agent/lib/engine/runtime/tool_background_registry.dart:919-927` runs the
   claimed call directly and returns `moved: null`, so
   `agent/lib/engine/runtime/tool_execution_coordinator.dart:923` sends no
   `background` block.
2. **A non-allow answer has no live task at all.**
   `agent/lib/interfaces/runtime/suspended_resume_service.dart:313-330`
   attaches the claimed task only when `decision['allowed'] == true`; answer,
   skip and deny only know their `backgroundTaskId` from the claim
   (`agent/lib/evolution/db/runtime/suspended_decision_claims.dart:224-230`).
3. **The record is deleted, so no later read can end the row.**
   `agent/lib/interfaces/runtime/background_card_answer_coordinator.dart:52-54`
   deletes it, called by
   `agent/lib/interfaces/runtime/platform_runtime_bridge.dart:862-865`.
4. **The Client can only end the row from an event.**
   `client/lib/features/right_panel/presentation/tabs/background_tasks_projection.dart:152-170`
   changes a task's state only from a `background` block or a
   `background_result` entry, so a plain tool result leaves the first entry's
   `background` state (running or awaiting the user) in place.
5. **An allowed command that starts running now is never reported as ended.**
   `agent/lib/engine/runtime/tool_background_registry.dart:217-258`
   transitions the claimed record to running, and
   `agent/lib/interfaces/runtime/suspended_resume_service.dart:507-509`
   detaches it without a terminal write or event.

## Locked decisions and scope

- Agent only. No Client file: the Client already reads a terminal `background`
  block on a tool event, so no Client change is needed for this fix. (Round 2:
  the review found the moved placeholder did not accept its own task's terminal
  state after `fix/774-waiting-row-reveal`, so one Client file was reopened and
  fixed - see G5.)
- The terminal state rides the call's one real tool result event. Never a
  second history entry, never a second message to the model, never a
  `background_result` machine entry.
- The ordinary path without a restart stays unchanged: the block is added only
  when the resume was claimed through a durable background record.
- An allowed command reports the state of its own end (done, error, timed out,
  cancelled), derived after it ends, never at the answer.
- The durable record stays superseded (deleted) exactly as today; it is not
  marked terminal, which would give it a synthetic second entry at startup.
- No runtime and no environment is started here; live proof goes in the
  report.

## Gates

### G0 - Task file and root cause
- [x] Record the root cause as `file:line`, the scope, the estimate and the
  ordered gates.

### G1 - Red test
- [x] A focused test proves that a background-owned resume of a question,
  secret skip, allow and deny emits its real tool result with a terminal
  `background` block naming the task id, and that an allowed call cancelled for
  its deadline reports `timedOut`.
- [x] The test is red before the fix for the right reason (no block), and the
  ordinary resume without a background record still emits none. Red run
  `suspended_resume_restart_test.dart` failed at `task-question` with
  `background` null (5927ms); green after the fix (9 passed, 2232ms).

### G2 - Implementation
- [x] `SuspendedResumeService` attaches the terminal block to the resumed
  call's result event only (matching tool call id, not a later call, not the
  start event), from the claimed task when one exists and from the durable
  record otherwise.
- [x] State is derived from the real outcome: timeout reason or timed-out
  error is `timedOut`, another cancellation reason is `cancelled`, an error is
  `error`, otherwise `done`.
- [x] No delivery, no history append, no wake, no model message is added by
  this block.

### G3 - Documentation and archive
- [x] `docs/technical/background_tools_runtime.md` states the terminal block
  on the real result.
- [x] This file is archived under `docs/plans/tasks/done/` with its
  `docs/llms.txt` line.

### G4 - Verification
- [x] Agent analyzer clean; `agent/test/guards` 43 passed (11759ms);
  `suspended_resume_restart_test.dart` 12 passed (2714ms);
  `background_task_restart_reconciler_test.dart` 17 passed (2052ms); the related
  resume files 15 passed (5650ms); `tool_execution_result_test.dart` 7 passed
  (1370ms).
- [x] Client analyzer clean after `fvm flutter gen-l10n`; `client/test/guards`
  32 passed (8788ms); `conversation_state_streaming_test.dart` 5 passed
  (3504ms).
- [x] `ruby scripts/ci/check_plan_numbers.rb` and
  `ruby scripts/ci/check_done_gates.rb main` exit 0.
- [x] Report names what only a live run can prove.

### G5 - Review repair (round 2, card 425)
The review at `review-775-restart-answer-state/review.md` found four blocking
items. Each was reopened here, fixed at its owner with a red-first test, and
committed locally on its own.
- [x] **Client moved placeholder.** After merging `fix/774-waiting-row-reveal`,
  `CanonicalEvent.endsMatchingBackgroundTask` accepts a terminal `background`
  state only for the same task id whose row was running; ordinary tool
  precedence is untouched. Red test
  `conversation_state_streaming_test.dart` "a moved placeholder accepts its
  matching task terminal background state" failed
  `Expected 'done' Actual 'awaiting_user'`; green 5 passed (3504ms). Commit
  `302538842`.
- [x] **Adopted call ends once.** `ToolExecutionCoordinator` no longer returns
  before append/emit when the claimed task's scope closed; it ends the call
  once with `claimedCancellationOutcome` (authoritative `cancelled`/`timedOut`)
  and never publishes the tool's late output. Red real-executor test "a claimed
  call cancelled while it runs ends once with its cancelled state instead of
  its late output" had no tool result; green 1 passed (2037ms). Commit
  `759090e5`.
- [x] **Restored approval arms its budget.**
  `ToolBackgroundRegistry.armClaimedDeadline` re-arms the reserved `timeout_ms`
  when the claimed call runs (the pre-restart running time is not durable, so
  the full timeout is armed again - never shorter - and the approval wait is not
  counted). Red real test timed out waiting for the deadline; green 1 passed
  (2483ms). Commit `50a3985c`.
- [x] **Terminal block committed before publish.** The result row carries the
  block in its metadata (`buildToolResultMessage` / typed callbacks) and is
  appended before the event. Red test "a terminal background block is committed
  on its history row before it is published" failed
  `Expected ['append','event'] Actual ['event','append']`; green 1 passed
  (2368ms). A crash after the append settles the record from history with no
  second entry, delivery or wake (reconciler test 17 passed, 2052ms); a crash
  before it recovers exactly one interrupted entry (existing test). File-size
  ratchet kept by moving the outcome to the registry owner. Commit `815ee4cc5`.

### G6 - Review repair (round 3, card 425 / decision 444)
The second review found three blocking items. Each was reopened, fixed at its
owner with a red-first test, and committed locally on its own.
- [x] **Client task identity.** `ConversationState._mergedToolMetadata` keeps the
  row's own `background` task id when ordinary precedence accepts an event that
  carries a foreign task's block. Test "a foreign task terminal state never
  replaces a live moved task" failed `Expected 'task-1' Actual 'task-2'`; green
  6 passed (4131ms). Commit `b3589b50`.
- [x] **Late throw.** The closed claimed-task check runs after the run for a late
  return and a late throw alike: one authoritative terminal result, no late
  payload. Test "a late throw after the deadline ends the claimed call once with
  the authoritative result" failed `['event', 'append']`; green (8416ms). Commit
  `dfecfb18`.
- [x] **One block path for every ending.** The coordinator derives the block once
  for every background-owned resume and commits it on the real result row before
  the event; the service claims the task for every answer kind, not only an
  allowed one. The ten-ending table (question answer, secret skip, secret save,
  denied permission, command success, command failure, stop, deadline, late
  return, late throw) failed for all ten with `['event', 'append']`; green 10
  passed (1974ms). A non-cancelled result committed before the crash settles
  from history with no second entry, delivery or wake (17 passed, 7151ms).
  Commit `94fe1935`.

## Acceptance Criteria

- [x] Given a moved card answered after a restart, when the user answers with a
  question answer, a secret skip, an allow or a deny, then the real tool result
  event carries a terminal `background` block with the task id and no second
  history entry or model message is produced.
- [x] Given an allowed command that only starts running now, then its reported
  state is the state of its end (done, error, timedOut or cancelled), never a
  terminal state written at the answer.
- [x] Given an ordinary card without a background record, then its resume event
  carries no added `background` block.

## Definition of Done

- [x] Analyzer, guards and focused tests pass with durations.
- [x] Owning documentation is updated and the task file is archived.
- [x] Local commits only; no push, no PR.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | 6982859f-48cb-4025-9821-1326b7d332bf/subq-savant-1.4-free (terminal) | 79.5 | 14.1 | rework round | 3 attempts; route terminal-only; rework round 14.1m |
| reviewer r1 [review-775-restart-answer-state] | 72a58d55-61e8-427d-b780-bb1a6d9fbf11/gpt-6.2-sol (terminal) | 4.1 | 0.0 | - | route terminal-only |
| reviewer r1 [review-775-restart-answer-state-r2] | 72a58d55-61e8-427d-b780-bb1a6d9fbf11/gpt-6.2-sol (terminal) | 2.7 | 0.0 | - | route terminal-only |
| reviewer r1 [review-775-restart-answer-state-r3] | 72a58d55-61e8-427d-b780-bb1a6d9fbf11/gpt-6.2-sol (terminal) | 3.8 | 0.0 | - | route terminal-only |

Estimate vs actual: time 45m vs 97.7m wall; lines 100 vs 42280; weight 3 vs -; review rounds 3
