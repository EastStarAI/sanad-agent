---
base_branch: "plan/252-background-tools"
merge_into: "plan/252-background-tools"
size: M
weight: 5
estimate_time: "3h"
estimate_lines: 320
estimate_rationale: "M by files; weight 5 because it moves cancellation ownership of a live process from the run scope to a task scope while the model keeps running, and a wrong hand-off kills or orphans a process."
---

# 252ab - Record, registry, detach, first entry

## Goal

One background state for any long tool: a session-scoped durable record, a
daemon registry that owns the live work, and a detach that returns the call's
first entry to the model so the same turn continues. Fixed default move at 30
seconds in this task; agent-chosen durations are 252e.

## Locked decisions and scope

- `background_tool_tasks` (new table in `runtime_work_schema.dart`): `task_id`
  (UUID, primary key, globally unique), `session_id`, `tool_call_id`,
  `tool_name`, `run_id`, `generation`, `status` (reuses `ToolTerminalStatus`
  plus `awaiting_user` and `delivered`), `moved_at`, `deadline_at`,
  `process_fingerprint` (JSON, the shape `ProcessFingerprint.toJson` already
  writes), `result_message_id`, `created_at`, `updated_at`. No result column:
  the second entry is the message row.
- One repository owns every read and write of that table, registered behind
  `PersistedRuntimeStateRepository`.
- `ToolBackgroundRegistry` (in memory, daemon-wide, per session) owns the live
  future, the per-task `RunCancellationScope` (registered through
  `RunCancellationScope.register`), and the task's entry in the session busy set
  so `isSessionBusy`, the snapshot and Stop already see it. No new busy flag.
- The execution backend's process cancellation moves from the run scope to the
  task scope. A run-scope registration cancels the task while it is still
  foreground and is released when the task moves. If Stop has closed the run
  or the task record cannot be written, the call stays on the foreground path.
- On the move the coordinator returns the synthetic first result ("running in
  background as task X"), which is appended to live history; the runner
  recurses and the model continues.
- The live tool event carries the additive `background` block (state, task id,
  moved and deadline times). No new event type, no new tool status.
- A foreground call behaves exactly as today.

## Reference map at head (repository-relative)

- `agent/lib/evolution/db/schema/runtime_work_schema.dart` - schema owner.
- `agent/lib/evolution/db/persisted_runtime_state_repository.dart` - repository facade.
- `agent/lib/engine/runtime/run_cancellation_scope.dart:4,145` - scope and register.
- `agent/lib/engine/runtime/tool_terminal_record.dart:5-11` - the status enum to reuse.
- `agent/lib/engine/runtime/tool_execution_coordinator.dart:85-92,377,741-766` - batch, progress, single call.
- `agent/lib/capabilities/execution/direct_execution_backend.dart:113,133,234-240,409,424,432` - execute, progress, run-scope registration, wait, timeout, cancellation.
- `agent/lib/capabilities/tools/system/process_tree_controller.dart:12-58,111` - fingerprint and terminate.
- `agent/lib/engine/agent_runner.dart:561-565,1314-1322` - history save and the tool batch.

## Gates

Each gate is one commit. Write the named tests first and confirm they fail for
the expected reason before implementing.

### G1 - Table, repository, schema snapshot
- [x] **Red:** repository round-trip, unique task id, status transitions, and the schema snapshot test extended on purpose.
- [x] **Implement:** the table in `runtime_work_schema.dart`, the repository, its registration.
- [x] **Green:** the new repository test and `agent/test/evolution/agent_state_schema_snapshot_test.dart`.
- [x] **Commit:** `feat(252ab): add the background tool task record`.

### G2 - Registry and task scope
- [x] **Red:** a task can be registered, moved, completed and cancelled; its scope cancel runs the registered cleanup; releasing the handle skips it; the session busy set contains the task while it runs. Review finding 1 reopened this item: a turn, Stop or Send now release erased the task's busy entry, so a newer turn could be admitted or drained beside it and the task's later release erased that turn's entry. `SessionBusyProjection` now gives every holder its own hold and re-drives the queue when the last one ends; the hold-ownership and re-drive tests cover it, including that releasing the same task twice does not release a sibling's hold.
- [x] **Implement:** `ToolBackgroundRegistry` and `BackgroundToolTask`. Review finding 2 reopened this item: a failed terminal UPDATE escaped the unawaited listener after the in-memory status turned terminal, leaving the durable row running, the hold unreleased and a cancel waiter hanging. The write now has one bounded retry and never throws; the hold release and the settled waiter proceed regardless. Proven against a failing UPDATE trigger and a counting failing repository. Reopened again in round 3: after both writes failed the registry evicted the only known terminal status, so nothing retried it when storage recovered. The record now stays pending independently of busy ownership (the hold is released at once and never reacquired), the next registry write or settle, managed exit, and graceful signal exit retry it, and it is written exactly once; a daemon exit before that leaves the row to startup reconciliation.
- [x] **Green:** the registry test file.
- [x] **Commit:** `feat(252ab): own background tool tasks in a registry`.

### G3 - Detach and continue
- [x] **Red:** a shell call moved at T1 keeps its process alive, the runner's next request contains the first entry, the turn can end while the task runs, and a foreground call is byte-identical to today.
- [x] **Implement:** the detach in the coordinator, the task-scope hand-off in the backend, the runner continuation.
- [x] **Green:** the coordinator and backend test files plus the runner continuation test.
- [x] **Commit:** `feat(252ab): detach a backgrounded tool and continue the turn`.

### G4 - Event metadata
- [x] **Red:** the tool call event carries the `background` block, and an old parser ignores it.
- [x] **Implement:** the projection in the event translator.
- [x] **Green:** the translator test and the protocol-skew test.
- [x] **Commit:** `feat(252ab): project the background state on the tool event`.

### G5 - Verification and archive
- [x] `dart analyze` on the touched libraries passes.
- [x] Every focused file above runs through `sanad-dev test`.
- [x] Archive this file and add its entry to the plan index.
- [x] **Commit:** `docs(252ab): archive the task`.

## Acceptance criteria

- [x] A call moved at T1 returns its first entry and the turn continues.
- [x] The process is alive after the move and dies when the task is cancelled.
- [x] Stop leaves the task running; the x cancels it.
- [x] The tool never runs twice.
- [x] A foreground call is unchanged.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | 6982859f-48cb-4025-9821-1326b7d332bf/subq-savant-1.4-free (terminal) | 78.4 | 49.8 | provider limit or slowness, seat wait, rework round, unclassified | 3 attempts; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; route terminal-only; cause retrying; cause retrying; cause retrying; cause retrying; route terminal-only; cause retrying; route terminal-only; provider limit or slowness 5.6m; seat wait 1.2m; rework round 38.1m; unclassified 4.9m |
| reviewer r1 [review-736-background-record] | 72a58d55-61e8-427d-b780-bb1a6d9fbf11/gpt-6.2-sol (terminal) | 5.8 | 2.3 | seat wait | route terminal-only |
| reviewer r1 [review-736-background-record-r2] | 72a58d55-61e8-427d-b780-bb1a6d9fbf11/gpt-6.2-sol (terminal) | 3.7 | 0.0 | - | route terminal-only |
| reviewer r1 [review-736-background-record-r3] | 72a58d55-61e8-427d-b780-bb1a6d9fbf11/gpt-6.2-sol (terminal) | 4.0 | 0.4 | provider limit or slowness, unclassified | cause retrying; route terminal-only; provider limit or slowness 0.3m; unclassified 0.1m |

Estimate vs actual: time 180m vs 133.3m wall; lines 320 vs 2922; weight 5 vs -; review rounds 3
