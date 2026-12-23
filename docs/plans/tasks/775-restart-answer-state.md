---
title: "775: A card answered after a restart ends its task row"
status: "in-progress"
current_gate: "G3"
remaining_estimate: "35%"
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
  block on a tool event, so no Client change is needed for this fix.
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
- [ ] `docs/technical/background_tools_runtime.md` states the terminal block
  on the real result.
- [ ] This file is archived under `docs/plans/tasks/done/` with its
  `docs/llms.txt` line.

### G4 - Verification
- [ ] Agent analyzer, `agent/test/guards`, and the focused test files with
  durations.
- [ ] `ruby scripts/ci/check_plan_numbers.rb` and
  `ruby scripts/ci/check_done_gates.rb main`.
- [ ] Report names what only a live run can prove.

## Acceptance Criteria

- [ ] Given a moved card answered after a restart, when the user answers with a
  question answer, a secret skip, an allow or a deny, then the real tool result
  event carries a terminal `background` block with the task id and no second
  history entry or model message is produced.
- [ ] Given an allowed command that only starts running now, then its reported
  state is the state of its end (done, error, timedOut or cancelled), never a
  terminal state written at the answer.
- [ ] Given an ordinary card without a background record, then its resume event
  carries no added `background` block.

## Definition of Done

- [ ] Analyzer, guards and focused tests pass with durations.
- [ ] Owning documentation is updated and the task file is archived.
- [ ] Local commits only; no push, no PR.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|

Estimate vs actual: time -; lines -; weight -; review rounds -
