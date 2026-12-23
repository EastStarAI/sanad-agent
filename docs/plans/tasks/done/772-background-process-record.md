---
title: "772: background process fingerprint and honest restart"
status: "completed"
current_gate: "G10"
remaining_estimate: "0%"
priority: "normal"
parent_plan: "../252-background-tools.md"
base_branch: "plan/252-background-tools"
merge_into: "plan/252-background-tools"
size: S
weight: 3
estimate_time: "45m"
estimate_lines: 120
estimate_rationale: "S by three small Agent fixes across existing owners; weight 3 because restart cleanup and preserved card answers must stay honest and single-outcome."
---

# 772 - Background process fingerprint and honest restart

## Goal

Ensure every background command records its process fingerprint as soon as the
process exists (however late it starts), that a restart terminates it from that
fingerprint without claiming a termination that did not happen, and that a
waiting permission, question or secret card stays pending across a restart and
answers once with one true outcome.

## Root cause (file:line)

1. **Late-starting command loses its process fingerprint (live A11, defect 2):**
   - `agent/lib/engine/runtime/tool_background_registry.dart:426-432`:
     `runOrMove`'s `onProgress` writes `task.lastProgress = progress;` and
     returns immediately when `task.isMoved`, never persisting
     `progress['process']` to `background_tool_tasks.process_fingerprint`.
   - `agent/lib/engine/runtime/tool_background_registry.dart:527-529`:
     `recordProgress` also updates only in-memory `lastProgress`.
   - `agent/lib/engine/runtime/tool_background_registry.dart:541-555`:
     `move()` writes `processFingerprint: task.processFingerprint`, which is
     `null` when permission is still pending or `background: true` moves
     before `Process.start()` completes.
   - `agent/lib/capabilities/execution/direct_execution_backend.dart:230`:
     `persistProgress(force: true)` emits the fingerprint as soon as
     `ProcessTreeController.attach()` runs, but the moved callback drops the
     durable write.
   - `agent/lib/engine/runtime/tool_background_registry.dart:656-659`:
     `_persistTerminal` writes the fingerprint only when the task settles, so a
     running task keeps `process_fingerprint = NULL` across a restart.
2. **Restart claims termination for an already-exited tree:**
   - `agent/lib/capabilities/tools/system/process_tree_controller.dart:293-299`:
     `terminatePersisted` returns `ToolProcessCleanupOutcome.exited` with
     `diagnostics: 'already_exited_after_restart'` when the tree is already
     gone.
   - `agent/lib/interfaces/runtime/background_task_restart_reconciler.dart:156-168,365-372`:
     discards `report.diagnostics`, logs `Terminated...`, and reports
     `'Its process tree was terminated.'` for every `'exited'` outcome.
3. **Why the live run closed waiting cards (live A10, A11, defect 1):**
   - Client side (owned in parallel by `write-771-background-card-answer`, not
     edited here):
     `client/lib/features/conversations/data/transport/conversation_event_handler.dart:385-391`
     clears every pending card in the session on `final_answer` when
     `explicitRequestId` is `null` and records a live clear in
     `client/lib/features/conversations/domain/stores/pending_suspended_request_registry.dart:49-53`;
     `client/lib/features/conversations/domain/stores/device_conversation_store.dart:806-830`
     reconciles only the singleton `pending_permission_request` and
     `pending_permission_request_ids`.
   - Agent side preserves waiting checkpoints on restart:
     `agent/lib/interfaces/runtime/daemon_restart_coordinator.dart:240-303`,
     `agent/lib/interfaces/runtime/background_task_restart_reconciler.dart:117-128`,
     `agent/lib/evolution/db/suspended_checkpoint_repository.dart:137-146`,
     `agent/lib/interfaces/platforms/sanad_gateway/handlers/support/session_runtime_projection.dart:93-104`.
   - Agent-side card-outcome bug found:
     `agent/lib/interfaces/runtime/suspended_resume_service.dart:309-311`
     stamps `ToolResultErrorCode.permissionDenied` on a skipped or failed
     `system_request_secret` resume because it checks only `!isAskUser && decision['allowed'] != true`.

## Locked decisions and scope

- Least code, extend the existing owners only (`ToolBackgroundRegistry`,
  `BackgroundTaskRestartReconciler`, `SuspendedResumeService`).
- Do not edit `client/` files (`write-771-background-card-answer` owns them in
  parallel).
- Persist a moved task's fingerprint only when it is non-null and changes, so
  stdout/stderr progress chunks do not trigger extra SQLite writes.
- Do not start any runtime or Home during this task; live proof items go in
  the handover report.

## Gates

### G0 - Task file and root cause
- [x] Record root causes as `file:line`, scope, estimate, and ordered gates.
- [x] Commit: `docs(772): record root cause and plan gates`.

### G1 - Durable process fingerprint for late starts
- [x] **Red:** progress arriving after `move()` (and via `recordProgress`)
  persists `process_fingerprint` once; before a process exists it stays `null`.
- [x] **Implement:** persist changed fingerprints in `ToolBackgroundRegistry`.
- [x] **Green:** focused test in
  `agent/test/engine/runtime/tool_background_registry_test.dart` (20 passed, 10159ms).
- [x] Commit: `fix(772): persist late background process fingerprints`.

### G2 - Honest restart outcome and secret card resume outcome
- [x] **Red:** `already_exited_after_restart` is not reported as terminated; a
  skipped secret card answered after restart does not carry `permission_denied`;
  permission, question and secret cards stay preserved across restart.
- [x] **Implement:** thread `cleanupDiagnostics` in
  `BackgroundTaskRestartReconciler`; exclude `isSecretRequest` from the
  permission-denial `forcedErrorCode` in `SuspendedResumeService`.
- [x] **Green:** focused tests in
  `agent/test/interfaces/runtime/background_task_restart_reconciler_test.dart`,
  `agent/test/interfaces/suspended_resume_restart_test.dart`,
  `agent/test/interfaces/runtime/background_card_answer_restart_test.dart`, and
  `agent/test/interfaces/runtime/background_card_stop_restart_test.dart`
  (28 passed, 3217ms).
- [x] Commit: `fix(772): report honest restart cleanup and secret outcome`.

### G3 - Docs, archive, and plan branch sync
- [x] Update `docs/technical/background_tools_runtime.md` for late fingerprint
  persistence and honest already-exited wording.
- [x] Archive this task file under `docs/plans/tasks/done/` and add its
  `docs/llms.txt` line.
- [x] Merge the latest `plan/252-background-tools` into this branch (already up
  to date at `72131c3a5`, 0 commits behind).
- [x] Commit: `docs(772): archive task and update runtime doc`.

### G4 - Verification and report
- [x] Analyzer, `agent/test/guards` (43 passed, 15568ms), focused tests (20 + 28 passed, 10159ms + 3217ms), and root landing checks (`check_plan_numbers.rb`, `check_done_gates.rb main`) passed.
- [x] Write compact report (<= 10 lines) listing live-only checks.

## Acceptance Criteria

- [x] A command whose process starts after `move()` (or after a restored
  background approval) writes its fingerprint to `background_tool_tasks`
  immediately; before that the column is `NULL`.
- [x] A restart attempts cleanup of a live fingerprinted tree and declines to
  signal on an initial identity mismatch. The entry reports non-detection,
  an unconfirmed stop, or a missing fingerprint, not confirmed termination.
- [x] A waiting permission, question or secret card stays preserved across
  restart and answers once with its true outcome (including no
  `permission_denied` on a skipped secret), and a crash after `decision_ready`
  reclaims the saved decision once via the background owner or settles from
  history when a real result is already committed.
- [x] The Client-side card closure cause is documented with `file:line` and
  left untouched for `write-771-background-card-answer`.

## Round 2 Gates (review CHANGES REQUIRED)

### G5 - Restored background approval ownership (Finding 1)
- [x] **Red:** approving a moved `shell_execute` after restart 1 routes spawn
  identity and cancellation to the claimed background task id; restarting again
  mid-command kills the process tree, emits one interrupted entry, and never
  replays `executing_tool`.
- [x] **Implement:** attach/detach claimed task in `ToolBackgroundRegistry`,
  adopt it via `runOrMoveWhenPossible` from `ToolExecutionCoordinator` and
  `RunnerStreamCoordinator`, and attach before `executing_tool` / tool
  execution in `SuspendedResumeService`.
- [x] **Green:** focused test passed; committed (`e263a320`).

### G6 - Safe process-tree termination (Finding 2) - repaired in G10
- [x] **Red:** identity change between TERM and KILL refuses KILL, failed
  probe is `unknown` (not `absent`), failed kill result or unconfirmed exit is
  not claimed as terminated.
- [x] **Implement:** tri-state probe, re-check identity right before KILL, and
  checked signal results in `ProcessTreeController` / `ProcessTreeHandle`.
- [x] **Green:** focused tests passed; committed (`6a901576`).
- [x] **Repair (G10):** the owner rejected this hardening because it weakened
  the ordinary foreground Stop (a transient group-probe failure could give up
  before signalling) and asked for main's process stop tool back. The controller
  and its test now match `plan/252-background-tools` again.

### G7 - Crash after `decision_ready` before execution (Finding 3)
- [x] **Red:** crash after `decision_ready` claim reclaims the saved decision
  once via the background owner; when a real result is already in history, the
  task settles from history without reclaim.
- [x] **Implement:** check `_outcomeAlreadyInHistory` before
  `_preservesInteractiveWait` in `BackgroundTaskRestartReconciler`, and reclaim
  background `decision_ready` checkpoints in `SessionStartupRecoveryCoordinator`
  via `resumePersistedBackgroundDecision` (wired in `di.dart`, guarded in
  `SuspendedResumeService`).
- [x] **Green:** focused tests passed; committed (`7d924a49`).

### G8 - Bound failed fingerprint write retries
- [x] **Red:** repeated failures for the same fingerprint stop retrying after
  the bound while keeping the live task active.
- [x] **Implement:** bound consecutive failed fingerprint writes per task (3
  attempts) in `ToolBackgroundRegistry` (reset on change, success, release,
  detach, settle).
- [x] **Green:** focused test passed; committed (`317034f0`).

### G9 - Docs, archive, and landing verification
- [x] Update `docs/technical/background_tools_runtime.md` (and keep `docs/llms.txt` pointing to `done/772-background-process-record.md`).
- [x] Move task file back to `docs/plans/tasks/done/772-background-process-record.md`.
- [x] Analyzer (0 issues), `agent/test/guards` (43 passed, 11998ms), focused
  tests (51 + 10 passed, 3 Linux-only skipped, 7711ms + 1958ms), and root
  landing scripts pass.

### G10 - Round 3 named repair: restore main's process stop tool
- [x] Restore `agent/lib/capabilities/tools/system/process_tree_controller.dart`
  and `agent/test/capabilities/process_tree_controller_test.dart` to their
  `plan/252-background-tools` content, per the owner's decision.
- [x] Keep round 1 claimed-task ownership (`e263a320`), the saved decision taken
  once (`7d924a49`), the bounded fingerprint write (`317034f0`), and the file
  moves (`c358c2d9`). No kept code referenced the removed probe or signal types,
  so nothing needed adapting.
- [x] Restart wording reports what cleanup detected: no running process was
  detected before or after cleanup, a stop could not be confirmed, or no
  fingerprint was available. Non-detection does not prove exit.
- [x] Merge the latest `plan/252-background-tools` (already up to date at
  `72131c3a5`, 0 commits behind).
- [x] Analyzer, guards, the focused tests of rounds 1 and 2, the process tree
  tests, and the root landing checks pass.
- [x] Commit: `fix(772): restore main process stop tool`.

## Known limits

Deferred follow-up, not fixed in this repair:

- The restored controller's evidence is weaker than a confirmed termination:
  a failed probe is read as absence and signal results are not checked, so a
  process that exits after a failed signal is indistinguishable from one the
  cleanup stopped.
- The recorded start identity is checked once before the signal, so process id
  reuse between the identity check and the signal is not detected; macOS
  `lstart` also has only second precision.
- The platform probes (`ps`, `/proc`, `taskkill`, the Windows job object) are
  not verified against real processes on macOS, Linux, and Windows; that
  real-platform probe check is deferred.
- A crash between process start and the fingerprint write leaves the durable
  record without a fingerprint, so a restart cannot clean up that tree.
- A permanently failing fingerprint write leaves the record without a
  fingerprint; the live task keeps running and writes stop after 3 attempts.

## Definition of Done

- [x] Analyzer, focused tests, `agent/test/guards`, and landing checks pass.
- [x] `docs/technical/background_tools_runtime.md` and `docs/llms.txt` updated.
- [x] Task file moved to `docs/plans/tasks/done/772-background-process-record.md`.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | gemini-helium-high (terminal) | 7.0 | 0.0 | - | route terminal-only |
| writer | gemini-helium-high (terminal) | 9.1 | 0.0 | - | route terminal-only |
| writer | 411a17e1-393e-4c59-b1fa-88575db044ed/subq-savant-1.4-free (terminal) | 10.2 | 1.9 | rework round | 2 attempts; route terminal-only |
| reviewer r1 [review-772-background-process-record] | 72a58d55-61e8-427d-b780-bb1a6d9fbf11/gpt-6.2-sol (terminal) | 3.2 | 0.0 | - | route terminal-only |
| reviewer r1 [review-772-background-process-record-r2] | 72a58d55-61e8-427d-b780-bb1a6d9fbf11/gpt-6.2-sol (terminal) | 2.3 | 0.0 | - | route terminal-only |
| reviewer r1 [review-772-background-process-record-r3] | 72a58d55-61e8-427d-b780-bb1a6d9fbf11/gpt-6.2-sol (terminal) | 0.9 | 0.0 | - | route terminal-only |
| reviewer r1 [review-772-background-process-record-r4] | 72a58d55-61e8-427d-b780-bb1a6d9fbf11/gpt-6.2-sol (terminal) | 3.0 | 0.0 | - | route terminal-only |

Estimate vs actual: time 45m vs 61.2m wall; lines 120 vs 1741; weight 3 vs -; review rounds 4
