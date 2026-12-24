---
title: "777: An unanswered permission card survives an Agent restart"
status: "completed"
current_gate: "G7"
remaining_estimate: "0%"
priority: "normal"
parent_plan: "../252-background-tools.md"
base_branch: "fix/775-restart-answer-state"
merge_into: "main"
size: S
weight: 3
estimate_time: "45m"
estimate_lines: 70
estimate_rationale: "S by one Agent owner plus two focused tests; weight 3 because the deletion sits on the live move path and the fix must keep the card answerable without re-running an already started command."
---

# 777 - An unanswered permission card survives an Agent restart

## Goal

A permission card nobody answered stays answerable after a restart exactly like
a question card: allow then runs the command once, deny reaches the model once,
and a command that really started still settles as interrupted by the restart.
Two waiting cards of one turn both survive.

Found live (report `live-276-background-phone` row C5, TH1 record
`background_tool_tasks` 404b9155, session a2055de1).

## Root cause (file:line)

The suspended checkpoint of a moved call is deleted on the live move path:

1. `agent/lib/engine/runtime/tool_execution_coordinator.dart:951`
   `_appendToolMessage` promotes the moved call's first entry.
2. `agent/lib/engine/runtime/continuation_checkpoint_coordinator.dart:298`
   `promoteCompletedToolResult` hands the rich envelope to its owner.
3. `agent/lib/evolution/db/runtime/session_execution_state_coordinator.dart:525`
   deletes every suspended checkpoint of that tool call id with raw SQL and no
   background-task guard.

A permission or question wait writes its checkpoint before it waits
(`agent/lib/capabilities/permissions/permission_manager.dart:185`,
`agent/lib/capabilities/runtime/interactive_user_input.dart:88`), so the
first-entry promotion erases the only durable evidence `_preservesInteractiveWait`
(`agent/lib/interfaces/runtime/background_task_restart_reconciler.dart:301-311`)
reads. The earlier guard (`29621e668`) covered only
`SuspendedCheckpointRepository.deleteSuspendedCheckpointByToolCallId` and
`deleteSuspendedCheckpointsForSession`; the promotion delete kept the hole.
The same raw delete exists at
`agent/lib/evolution/db/runtime/tool_terminal_commit_coordinator.dart:176`.

## Locked decisions and scope

- Agent only.
- The rule "a checkpoint owned by a live background task is not deleted by
  tool-call id" stays owned by `SuspendedCheckpointRepository`; every by-call
  delete reuses it instead of copying the SQL.
- A command that reached `executing_tool` is not preserved: it may have
  started, so it keeps the interrupted-by-restart outcome.
- No runtime and no environment is started here.

## Gates

### G0 - Task file and root cause
- [x] Record the root cause as `file:line`, the scope, the estimate and the
  ordered gates.

### G1 - Red test
- [x] A focused test proves a permission checkpoint owned by a live background
  task survives promotion of the moved call's first entry.
- [x] A focused test proves two waiting checkpoints (permission and question)
  of one work item both survive their promotions.
- [x] Both fail before the fix for the right reason (checkpoint null after
  promotion, 6455ms) and pass after it (12 passed, 3632ms).

### G2 - Implementation
- [x] `SuspendedCheckpointRepository` exposes the guarded by-call delete once.
- [x] The promotion and terminal-commit deletes use it.

### G3 - Documentation and archive
- [x] `docs/technical/background_tools_runtime.md` names the one guarded rule;
  `agent/lib/evolution/db/runtime/AGENTS.md` no longer says promotion always
  removes the checkpoint.
- [x] This file is archived under `docs/plans/tasks/done/` with its
  `docs/llms.txt` line.

### G4 - Verification
- [x] Agent analyzer clean (`fvm dart analyze`: No issues found); guards 43
  passed (13732ms); `session_execution_state_coordinator_test.dart` 12 passed
  (3632ms); related checkpoint/restart files 34 passed (16683ms);
  `suspended_resume_restart_test.dart` 9 passed (2288ms); after formatting the
  three touched files 37 passed (5904ms).
- [x] `ruby scripts/ci/check_plan_numbers.rb` and
  `ruby scripts/ci/check_done_gates.rb main` exit 0.
- [x] Report names what only a live run can prove.

### G5 - Review round 2 (merge blockers)

G4 was reopened by `review-777-permission-survives-restart` round 2; each
finding below was fixed with a red test first and its own local commit.

- [x] A terminal transition or task deletion leaves no task-owned checkpoint:
  `BackgroundToolTaskRepository` releases it in the same transaction and
  keeps it only while the active work item still executes the call; the
  by-call guard is scoped to the checkpoint's own session so a sibling
  session's task cannot falsely protect it.
  `background_tool_task_repository_test.dart` 11 passed (3333ms).
- [x] The foreground promotion test seeds a checkpoint, asserts its deletion,
  and includes the same-call-id/different-session case:
  `session_execution_state_coordinator_test.dart` 13 passed (1574ms).
- [x] List Cancel ends a restored waiting task with no live entry through one
  session-scoped terminal write, removes its checkpoint, delivers one result,
  and a second Cancel is a no-op: `tool_background_registry_test.dart` plus
  the repository test 34 passed (4708ms).
- [x] Session deletion removes all its checkpoints in the same transaction on
  both delete paths, keeps a sibling's, and rolls back on failure:
  `session_lineage_schema_test.dart` and `attachment_store_test.dart` 21
  passed (4120ms).
- [x] Agent analyzer clean; guards 43 passed (11700ms); related checkpoint,
  restart and delivery files 63 passed (5118ms) and 53 passed (2868ms);
  related session-deletion files 79 passed (4834ms);
  `ruby scripts/ci/check_plan_numbers.rb` and
  `ruby scripts/ci/check_done_gates.rb main` exit 0.
- [x] Local commits only; the `fix/775-restart-answer-state` merge is left to
  the user because that round is still open.

### G6 - Review round 3 (claim vs list Cancel)

The checkpoint row is the one mutex. A claim moves it out of
`awaiting_permission` in a status-checked update that persists the decision;
Cancel removes it in a status-checked delete that matches only an unresolved
wait. Exactly one wins and the loser writes nothing.

Precedence:

- A decision already persisted (allow, deny, answer, skip) wins over a later
  Cancel of the wait; startup reclaim can still resume it.
- A Cancel that ends the wait first makes every later claim a no-op.
- When the persisted decision was `allow` and the command already runs, Cancel
  is the ordinary stop of a running task through its live cancellation scope,
  not a second result.

- [x] Red first: both winner orders for allow, deny, answer and skip, plus a
  decision persisted before startup reclaim, in
  `background_tool_task_repository_test.dart`; a claimed card's Cancel in
  `tool_background_registry_test.dart`. Five failed before the repair, all pass
  after it.
- [x] `SuspendedCheckpointRepository.deleteUnresolvedForSessionAndToolCall` is
  the one status-checked removal; `cancelWaitingTask` transitions the task only
  when it won. Four focused files 67 passed (6290ms); resume, card-answer,
  coordinator and repository 47 passed (3395ms).
- [x] Reviewer's after-merge test: a trigger rejecting checkpoint deletion
  proves both session delete paths roll back the session row, its foreign-key
  cascades, the attachment row and its bytes.
- [x] Agent analyzer clean; guards 43 passed (13159ms);
  `ruby scripts/ci/check_plan_numbers.rb` and
  `ruby scripts/ci/check_done_gates.rb main` exit 0.
- [x] Local commit only; no runtime or environment started.

### G7 - Review round 4 (one wait admission for Cancel and answer)

Round 4 is limited to one point: cancelling a waiting request uses the same
single admission as answering it, live and restored (card 433, owner decision
on card 451). The checkpoint row is that admission: the live answer claims
`awaiting_permission` to `decision_ready` before consuming its pending waiter,
writing a secret or completing the tool; live Cancel removes the same row
before cancelling its live scope; restored Cancel removes it in the same
transaction as its terminal task write. First wins: a losing answer returns the
existing `already_resolved` failure, a losing Cancel writes nothing, and the
registry remembers an ended wait so a late restored answer gets
`already_resolved` instead of not-found. A started command is past the wait and
Cancel stops it through its ordinary scope; a `background_task` stop for a task
with no live process keeps the existing "not running in this daemon" answer.
`SuspendedResumeService` marks an allowed restored command running only after
`executing_tool`; every other claimed answer stays settling.

- [x] Red first: new
  `test/interfaces/runtime/background_wait_cancel_answer_race_test.dart` failed
  14 of 16 before the repair (Cancel-first answered `not_found`;
  deny/question/secret answer-first had Cancel return true); the restored
  answer-first test in `suspended_resume_restart_test.dart` failed
  `question: the claimed answer wins over Cancel`.
- [x] `SuspendedCheckpointRepository.cancelUnresolvedForSessionAndToolCall` and
  `BackgroundToolTaskRepository.cancelUnresolvedWait` return the winner and
  request id; `BackgroundToolTaskRepository.cancelWaitingTaskWithRequest`
  returns the restored terminal record and removed request id. Registry
  `BackgroundToolWaitPhase`, `markWaitAnswered`, `markCallRunning` and
  `cancelledWaitSessionFor` own live phases and late-answer memory.
  `LivePermissionAdmission` owns bridge admission; `ResolvedPermissionStore`
  owns bounded resolution memory; `BackgroundToolTask` moved to its own file to
  keep the registry under the 1000-line ratchet.
- [x] Focused race file 16 passed (2802ms): both orders live and restored for
  allow, deny, question, secret skip and secret submit; double Cancel; exactly
  one resolution; cancelled secret writes no vault value; running command
  Cancel unchanged.
- [x] All focused wait/cancel/bridge files 151 passed (34431ms); broad
  interface/resume files 119 passed (5925ms); `fvm dart analyze` No issues
  found.
- [x] Landing checks: `fvm dart test test/guards` 43 passed (11621ms);
  `LC_ALL=en_US.UTF-8 ruby scripts/ci/check_plan_numbers.rb` exit 0;
  `LC_ALL=en_US.UTF-8 ruby scripts/ci/check_done_gates.rb main` exit 0.
- [x] Docs/AGENTS corrected; local commit only; no runtime/environment started.

## G8 - Review round 5 (answered wait survives a crash)

Table is written before any code. Columns: durable write and writer; answer
and placement; state and outcome after a crash immediately after that write
(existing startup recovery on the same database); verdict after the repair.
Before the repair, 21 of the initial 45 parameterised scenarios failed:
liveClaim (all 10), live InteractiveUserInput success (2), restored fallback
claim (3), live PermissionManager executing_tool mark (3), and legacy approved
foreground (1) / legacy denied (2). The repair expanded the matrix to 51
scenarios (successful live InteractiveUserInput foreground/background with
question and secret skip/submit, restored executing moved-running, legacy
approved moved-running) and all 51 pass. Round 6 closed the accepted secret
gap, added the post-vault row, and made result save plus answered-checkpoint
delete one transaction with startup stale-row cleanup.

| Durable write (status; writer) | Answer / placement | Crash right after this write (post-fix) | Verdict |
|---|---|---|---|
| `awaiting_permission`; live `PermissionManager._ensureAuthorized` save | allow or deny; foreground, moved while waiting, background | Card still open, task stays awaiting user, foreground wait preserved; restored answer claims and runs once or denies once; unresolved Cancel wins once; no result yet | correct |
| `awaiting_permission`; live `InteractiveUserInput.request` save (question and secret skip/submit) | question, secret skip, secret submit; foreground, moved while waiting, background | Card still open, task stays awaiting user, foreground wait preserved; restored answer resumes once; unresolved Cancel wins once; no secret value in payload or checkpoint | correct |
| `decision_ready`; live `LivePermissionAdmission.admitLive` claim now stores sanitized `resolved_decision` with status | allow, deny, question, secret skip, secret submit; foreground, moved while waiting, background | The conditional claim writes status and decision atomically; startup reclaim resumes the stored unrun decision once (foreground resume or background decision resume), so no dead card and nothing is left waiting; a later Cancel refuses because the decision already won; allow is not replayed after `executing_tool` | correct (repaired) |
| `decision_ready`; restored `SuspendedDecisionClaims` / `SuspendedResumeService` claim with decision | allow, deny, question, secret skip, secret submit; foreground waiting, moved/background | Foreground `resuming` returns to `waiting` and reclaim resumes the stored decision once; background task stays owned and its decision resumes once; Cancel refuses because the decision already won; one result, no replay for deny/question/skip | correct |
| `decision_ready`; restored fallback `store.claimDecision` when no persisted state | allow, deny, question | `claimDecision` now accepts and stores `resolved_decision` in the same conditional UPDATE as `decision_ready`; recovery resumes the stored decision once; no dead card, no unresolved wait, Cancel refuses | correct (repaired) |
| `decision_ready`; live/restored secret-submit claim stores sanitized `{allowed: true, secret_outcome: not_saved}` (no names) before `PreparedSecretDecision.commit` writes the vault | secret submit; foreground, moved/background | A crash or vault failure after the claim and before the vault commit leaves `not_saved` (or `failed` on a refused write); startup resumes exactly one value-free error result saying the secret could not be confirmed as saved and to ask the user again; no value enters the checkpoint, database, log or result | correct (repaired) |
| `decision_ready`; secret vault commit succeeds and updates the row to `stored` (with names) before the tool result saves | secret submit; foreground, moved/background | Live and restored paths update the claim to `stored` only after `UserSecretVault.store` succeeds; a crash after that point before the result resumes `stored` names once with the vault value present and no replay of the vault write | correct (repaired) |
| result transaction; successful tool result save + answered checkpoint delete in one SQLite transaction (successful live `InteractiveUserInput.request` no longer deletes early; cancelled unanswered waits use status-checked unresolved delete) | question, secret skip/submit, allow, deny; foreground, moved/background | A tool result save and its answered checkpoint deletion commit together, including while a background task row is live; a crash before commit leaves neither result nor deletion, and an older crash's leftover checkpoint with its result already in history is removed at startup before reconciliation or resume and never replayed | correct (repaired) |
| `executing_tool`; restored `SuspendedResumeService` mark before `resumeAfterToolCall` | allow; foreground, moved while waiting, moved while running | Recovery treats the call as started, never replays it, and produces one interrupted/unknown outcome through the existing path; a running background task settles interrupted and delivers one entry | correct |
| `executing_tool`; live `PermissionManager` now marks before the allowed side effect | allow; foreground, moved while waiting, moved while running | The allowed path writes `executing_tool` after its stored decision and before `_persistDecision`/tool execution; a crash after the mark never replays the started command: foreground gets one interrupted/unknown outcome, a running background task is settled interrupted and delivered once; Cancel refuses | correct (repaired) |
| `approved`; legacy live `PermissionManager` row now retired at startup | allow; foreground, moved while waiting, moved while running | Startup retires `approved` to `executing_tool` before reconciliation, so it is conservatively treated as started: no replay, foreground one interrupted/unknown outcome, background task settled and delivered once; the legacy row never stored a usable decision | correct (repaired conservatively; legacy decision not recoverable) |
| `denied`; legacy live `PermissionManager` row now retired at startup | deny; foreground, moved while waiting, background | Startup retires `denied` to `decision_ready` with `resolved_decision {allowed:false}`; recovery resumes once as the stored refusal, foreground completes and background task settles; no tool runs, no dead card | correct (repaired) |

Existing readers/writers checked after the repair: current builds write only
`awaiting_permission`, `decision_ready`, and `executing_tool` (plus the
recoverable claim's existing transition); `PermissionManager` writes no
post-answer status on denial and only marks `executing_tool` on allow;
`InteractiveUserInput` leaves successful answers for the result transaction and
uses status-checked `deleteUnresolvedSuspendedCheckpointByRequestId` only for a
cancelled unanswered wait. Startup calls
`PersistedRuntimeStateRepository.retireLegacySuspendedCheckpointStatuses` and
`deleteSuspendedCheckpointsWithResultInHistory` before both the reconciler and
recovery restorer read statuses, so no recovery branch knows
`approved`/`denied` and no checkpoint whose result is already in history is
resumed. Legacy `approved` becomes `executing_tool` and legacy `denied`
becomes `decision_ready` with `{"allowed":false}`. Secret-submit claims start as
`not_saved` and update to `stored` only after the vault commit succeeds on the
live and restored paths; a crash or vault failure in between resumes
`not_saved`/`failed`, telling the model the secret could not be confirmed as saved and to ask the
user again, and no value ever enters the checkpoint, database, log or result.

Verification after the r6 repair: round-6 tests were red on 317660a63
(liveClaim/restoredClaim foreground and background secret-submit,
liveInteractiveSuccess write probe, stale startup cleanup, 2 secret-bridge,
2 metadata, reconciler wording, atomic runner). After repair:
`answer_survives_crash_test.dart` 3 tests (51 scenarios + stale cleanup + move
notice) passed in the 34-test focused runtime/secret group (4039ms);
`agent_runner_test.dart` 85 passed (19443ms); capability permission/secret/
input group 82 passed (6254ms); evolution checkpoint/runtime-state group 102
passed (8463ms); interface restart/resume/background group 79 passed (7642ms);
interface bridge focused group 48 passed (3554ms); agent guards 43 passed
(13865ms); `fvm dart analyze` clean (6.4s); both root Ruby landing checks
exited 0. Local commit only.

## Acceptance Criteria

- [x] Given a moved call waiting for permission with no answer, when the
  daemon restarts, then its record and checkpoint are kept and the card stays
  answerable. Proven by the two new promotion tests plus the reconciler's
  preserved-card coverage.
- [x] Given such a card, when it is allowed, then the command runs once; when
  it is denied, then the model gets one refusal result. Proven by
  `background_card_answer_restart_test.dart` and
  `suspended_resume_restart_test.dart`, still passing.
- [x] Given a command that reached `executing_tool`, when the daemon restarts,
  then it still settles as interrupted by the restart. Proven by the existing
  second-restart case that does not replay `executing_tool`.
- [x] Given two waiting cards of one turn, then both survive. Proven by the
  second new test.

## Definition of Done

- [x] Analyzer, guards and focused tests pass with durations.
- [x] Owning documentation is updated and the task file is archived.
- [x] Local commits only; no push, no PR.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | 6982859f-48cb-4025-9821-1326b7d332bf/subq-savant-1.4-free (terminal) | 63.9 | 10.7 | rework round | 3 attempts; route terminal-only; rework round 10.7m |
| reviewer r1 [review-777-permission-survives-restart] | 72a58d55-61e8-427d-b780-bb1a6d9fbf11/gpt-6.2-sol (terminal) | 4.3 | 0.0 | - | route terminal-only |
| reviewer r1 [review-777-permission-survives-restart-r2] | 72a58d55-61e8-427d-b780-bb1a6d9fbf11/gpt-6.2-sol (terminal) | 4.4 | 0.0 | - | route terminal-only |
| reviewer r1 [review-777-permission-survives-restart-r3] | 72a58d55-61e8-427d-b780-bb1a6d9fbf11/gpt-6.2-sol (terminal) | 2.5 | 0.0 | - | route terminal-only |
| writer | 411a17e1-393e-4c59-b1fa-88575db044ed/subq-savant-1.5 (terminal) | 85.4 | 1.5 | resources or environment, unclassified | cause retrying; cause retrying; route terminal-only; resources or environment 0.6m; unclassified 0.9m |
| reviewer r1 [review-777-permission-survives-restart-r4] | 6982859f-48cb-4025-9821-1326b7d332bf/deepseek-v4.1-flash (terminal) | 14.9 | 0.0 | - | route terminal-only |
| writer | 6982859f-48cb-4025-9821-1326b7d332bf/deepseek-v4.1-flash (terminal) → 411a17e1-393e-4c59-b1fa-88575db044ed/deepseek-v4.1-flash (terminal) | 143.2 | 23.8 | rework round | attempt 1: 6982859f-48cb-4025-9821-1326b7d332bf/deepseek-v4.1-flash (terminal); attempt 2: 411a17e1-393e-4c59-b1fa-88575db044ed/deepseek-v4.1-flash (terminal); attempt 3: 411a17e1-393e-4c59-b1fa-88575db044ed/deepseek-v4.1-flash (terminal); route terminal-only; rework round 23.8m |
| reviewer r1 [review-777-answer-survives-crash-r5] | 6982859f-48cb-4025-9821-1326b7d332bf/deepseek-v4.1-flash (terminal) | 16.6 | 0.0 | - | route terminal-only |
| reviewer r1 [review-777-answer-survives-crash-r6] | 6982859f-48cb-4025-9821-1326b7d332bf/deepseek-v4.1-flash (terminal) | 21.3 | 0.0 | - | route terminal-only |

Estimate vs actual: time 45m vs 443.1m wall; lines 70 vs 48774; weight 3 vs -; review rounds 6
