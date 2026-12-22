---
base_branch: main
merge_into: main
size: M
weight: 5
estimate_lines: 120
estimate_time: 4h
estimate_rationale: "M by files touched (supervisor, context, follower, scheduler, requests, watch, tests); weight 5 by the double-run risk and one owner decision (relay boundary). Sanad-only handover keeps it below 8. The critic's honest split is ~120 production lines (~180 with tests); the brief's ceiling is 140 production lines."
---

# 704 - Reattach a new supervisor to a running run (card 197)

## Goal

A coordinator can hand a running run over and start a new supervisor on the same
run directory while Sanad tasks are in flight: every in-flight Sanad turn is
followed to its durable outcome by the new supervisor, and each task's result and
timing is journaled exactly once, under the same task id and attempt.

## Locked Decisions

- **Scope is Sanad tasks only.** A relay task (`opencode`, `agy`, `claude`) owns
  its turn inside its local child process (`scripts/supervisor-worker/launcher.mjs:331-347`),
  and a remote `sanad-client` task is a relay over a remote transport, not a
  local-child turn. Neither is handed over: the request is refused at once,
  naming the task and pid, while a relay child is alive, and the caller cancels
  it or waits for it first. There is no `--wait`.
- **A handover is not a new run and not a new attempt.** Same run directory,
  same task ids, same attempt numbers, same journal. `start` refuses any run
  directory that already holds a manifest or journal
  (`scripts/supervisor.mjs:277-285`); that refusal is skipped only for
  `start --take-over` on a run whose manifest carries `handover` and whose seat
  pid is dead.
- **The follow record already in `manifest.json` is the handover record.**
  `beginFollow` persists `active`, `confirmed`, `turnBaseline`, `deadlineAt`,
  poll/backoff and the worker exit (`scripts/supervisor-worker/follower.mjs:686-750`),
  and `confirmFollow` persists the baseline (`follower.mjs:596-611`). A handover
  adds only `handover: { at, fromPid }`; no new side file, no reset of a
  confirmed baseline.
- **The journal (`events.jsonl`) is the exactly-once record; the manifest is its
  projection.** A transition appends the journal record before it rewrites the
  manifest (`scripts/supervisor-worker/context.mjs:261-263`). Sequence numbers
  never restart inside a run directory: the worker currently starts at `seq: 0`
  (`context.mjs:115`), which makes a watcher cursor
  (`scripts/supervisor-watch.mjs:597`) skip every new event. `ctx.transition`
  also omits `attempt` from its record (`context.mjs:251-260`), so a terminal
  event cannot be keyed to its attempt; it must carry `attempt`.
- **Never re-dispatch a task that has a session pin and a daemon-owned turn.**
  Read `sanad session show` first; a busy session refuses a dispatch with
  `turn_in_flight` (exit 3, `references/task-specs.md:209`).
- **Handover never stops the daemon session - and SIGTERM does.** `sanad run`
  treats SIGTERM/SIGINT as a stop request: `handleSignal` completes with the
  signal code and calls `requestStop()`
  (`agent/lib/cli/oneshot/oneshot_runner.dart:445-455,469-483`), which sends the
  daemon `command: 'stop'`
  (`agent/lib/cli/client/local_gateway_cli_client.dart:525-555`). Only those two
  signals are subscribed (`oneshot_runner.dart:486-497`), and SIGKILL cannot be
  handled at all, so a SIGKILLed Sanad group sends no stop request and the
  daemon keeps the turn. The handover therefore SIGKILLs the Sanad groups, and
  only after the follow record is persisted. `requestSessionStop` stays with
  `cancel` (`scripts/supervisor-worker/requests.mjs:176-205`,
  `scripts/supervisor-worker/session.mjs:73-140`).
- **`reconcileRun` must not turn a handed-over follow into `follow_abandoned`.**
  Today the first `status`/`watch` read after a supervisor dies does exactly that
  (`scripts/supervisor-watch.mjs:229-258`).
- **No change to the daemon or to the Sanad CLI.** The handover is supervisor
  state plus `sanad session show`.
- **One coordinator sends one command at a time: simultaneous take-overs are
  out of scope.** `supervisor-seat.json` is a record, not a lock (it is checked
  before the spawn and written after it), so it cannot arbitrate two starts at
  once; under the coordinator's order, the new worker's first persist clears
  `handover` before any launch, so a sequential second `start --take-over` is
  refused for want of a handover, and nothing starts twice.
- **An ended turn with no completion evidence is `incomplete`, not `failed`.**
  A missing session summary is absent evidence, not proof that the turn was
  interrupted: `followOutcome` reports `incomplete` with cause
  `turn_outcome_unknown`. A readable summary that shows no final reply for a
  user turn remains `failed`.

## Gates

### G0 - Discovery and failing tests

- [x] Record what a stop does today: `shutdown` sends SIGTERM to every live task
  group (`scripts/supervisor-worker/scheduler.mjs:121-153`), and SIGTERM makes
  `sanad run` request a daemon stop (`oneshot_runner.dart:469-483` ->
  `local_gateway_cli_client.dart:525-555`), so the turn dies. A Sanad transport
  dies while its daemon turn would survive; a relay child *is* the turn. The exit
  handler already follows signal exits (`interrupted`) - it just dies with the
  supervisor (`launcher.mjs:331-347`).
- [x] Prove from the code that SIGKILL leaves the daemon turn running: SIGKILL is
  uncatchable and the only stop path is the SIGINT/SIGTERM subscription
  (`oneshot_runner.dart:486-497`). The live proof is a tester step, not this
  task (see Follow-ups).
- [x] Add a failing fixture test: a followed Sanad task, supervisor handed over,
  a new supervisor started on the same run directory, mock session finishes, and
  assert one terminal event, one attempt entry, and the original `startedAt`.
- [x] Add a failing fixture test: a relay child alive, handover requested, and
  assert a refusal that names the task and pid with no signal sent.
- [x] Add a failing test: `createWorkerContext` on a handed-over run re-queues a
  terminal task (`context.mjs:176-180`) and restarts `seq` (`context.mjs:115`).

### G1 - Handover request and stop path

- [x] Add one `handover` control request beside `close` in the dispatcher
  (`requests.mjs:858-889`) and `supervisor.mjs handover --run <dir> [--json]` in
  `scripts/supervisor-control.mjs`. No `--wait`.
- [x] On receipt, refuse at once (no bounded wait) when any relay child is alive
  or any Sanad task has a live transport without a recorded `sessionId`; the
  refusal names the task and the reason.
- [x] Set `ctx.handingOver` and check it in `launchAvailable()`
  (`launcher.mjs:529-543`) and in every other request type, so a settlement in
  flight cannot spawn a queued task twice.
- [x] Persist the follow record for every non-terminal Sanad task with a
  `sessionId`: `beginFollow(..., { probe: false })` when it was not following
  (so no async probe races the exit); an existing record is kept and its timer
  cleared, never reset. (Reopened and re-closed in Round 2: a second handover
  also carries follows with no worker left.)
- [x] Write `handover: { at, fromPid }` into the manifest, acknowledge the
  request, then SIGKILL the Sanad groups (never SIGTERM) and exit. The exit
  handler ignores the resulting child exits. (Reopened and re-closed in Round 2:
  the mark and the follow records are one manifest write.)
- [x] The command waits (bounded) for the old supervisor pid to exit before
  returning, so the next `start` finds the seat stale instead of live
  (`scripts/supervisor-seat.mjs:30-35`).

### G2 - Take over on start

- [x] `start --run-dir <same> --take-over` (with `--spec` optional): skip the
  existing-state refusal only when the seat pid is dead and the manifest carries
  `handover`; record the new seat and replay the recorded run configuration to
  the worker. (Reopened and re-closed in Round 2: an exclusive claim and a
  refusal while a recorded task process is alive. Round 3 deleted both - see
  Round 3.)
- [x] In `createWorkerContext` (`context.mjs:141-181`), restore instead of
  rebuilding: copy the previous manifest and override `supervisorPid`,
  `status: 'running'`, `handover: null` (and clear the reconcile fields) rather
  than hand-listing fields. Restore every task status - terminal, `queued`,
  `held`, `blocked`, `waiting`, `retrying`, `needs_input`, `needs_permission`,
  `resuming`, and `running` (as `following`) - and keep `ctx.active = 0`.
- [x] Export `resumeFollow` from `scripts/supervisor-worker/follower.mjs` and
  re-arm each restored follow at the end of `runWorker` before `launchAvailable`
  (`scheduler.mjs:155-180`), keeping `confirmed` and `turnBaseline`;
  `confirmFollow` confirms a restored follow in place instead of bouncing it
  through `following` into `needs_input`/`blocked`.
- [x] `reconcileRun` returns before its stale rewrite while `handover` is
  pending (`supervisor-watch.mjs:140-160, 229`). (Round 3: the `(handover
  pending)` status line was deleted with the indicator.)

### G3 - Exactly-once settlement

- [x] On startup set `ctx.seq = Math.max(previousManifest.seq, max journal seq)`
  so a reused sequence can never be skipped by the watcher cursor.
- [x] Scan `events.jsonl` once for terminal task events; mark each
  `(taskId, attempt)` settled and adopt its status/result when the manifest
  write was lost, so a crash between the journal append and the manifest write
  cannot settle twice.
- [x] `settleFollow` keeps its `ctx.settled` guard (`follower.mjs:101-103`) and
  writes the attempt entry keyed by attempt number (`follower.mjs:148-167`); a
  second settlement for the same attempt is refused, not merged.
- [x] Keep `startedAt` of the restored attempt and write `finishedAt` once, so
  the timing of one attempt spans both supervisors.
- [x] A session that ended while no supervisor ran: a restored *confirmed*
  follow applies the snapshot and settles from `followOutcome`
  (`scripts/supervisor-follow.mjs:213-268`); a restored *unconfirmed* follow
  reports the worker verdict through `settleWorkerVerdict`
  (`follower.mjs:565-575,629-652`) and never invents `completed`. (Reopened by
  Round 2: an unconfirmed follow written by a handover now reads the durable
  counts instead, and a session it cannot read is `follow_lost`.)
- [x] A `queued` task at handover is launched exactly once by the new supervisor
  (assert the mock implementer invocation count).

### G4 - Relay boundary, docs, delivery

- [x] The relay refusal message says why: the turn is the child process, there is
  no durable session to read, and an orphaned child cannot be observed (no exit
  code, no stream). The caller cancels it or waits for it first; there is no
  `--wait`.
- [x] Update `references/follow-and-observability.md`, the handover section of
  `SKILL.md`, and `references/scripts.md` if a module is added. Regenerate
  `agent/bundled_skills.json` and run its `--check` if the skill is listed there.
- [x] Run the skill's own test files once with the duration.
- [x] Merge the latest local `main`, move this plan to `docs/plans/tasks/done/`,
  and update `docs/llms.txt`.

## Round 2 - review repairs

Two reviews asked for changes after G0-G4 were closed (`review-197-supervisor-reattach`
and `agy-197-supervisor-reattach` under the batch run directory). The reviewer
commit `19e0b3a9` is kept (tasks added after start, a cancel in flight). Each
repair below reopens a gate item, carries one test, and is closed again with it;
every new test was first run against the pre-repair scripts and failed there.

- [x] R1 - a follow written by a handover no longer settles `failed` only
  because the turn ended before the new supervisor's first poll: it carries
  `lastLive: live` and `handover: true`, so an ended snapshot goes through
  `applyFollowSnapshot` (durable counts: `completed` only with a final reply for
  every user turn) and a session it cannot read reaches `follow_lost`, never
  `settleWorkerVerdict`. Tests: `handover_test.mjs` "a handed-over follow reads
  the ended turn instead of failing it, and an unreadable one is lost"; the
  `2026-12-22/handover-unconfirmed` incident scenario now asserts the durable
  outcome instead of the old always-failed contract.
- [x] R2 - the handover mark and the follow states are published in one
  manifest write: the mark is set first and `beginFollow` runs with
  `persist: false`, so a crash leaves neither of them, never one without the
  other. Test: "handover publishes the follow state and the handover mark in one
  manifest write".
- [x] R3 - `start --take-over` claims the run exclusively (an `O_EXCL`
  `take-over.claim` in the run directory, replaced only when its owner is dead)
  and refuses, naming them, while a recorded task process of the old supervisor
  is still alive. Tests: "a take-over claim is exclusive while its owner lives
  and is replaced once it is dead", "a take-over refuses while a recorded child
  of the old supervisor is still alive". (Round 3 deleted the claim and the
  refusal - see Round 3.)
- [x] R4 - a second handover carries tasks that are only followed (a follow the
  previous handover left running): the handover set is every non-terminal task
  with a child or an active follow, their polling is stopped first, and a task
  with no live child is never signalled through its recorded pid. Test: "a
  second handover carries a followed task and stops its polling".
- [x] R5 - `observeTaskState` treats `held` and `retrying` as settled, so a
  start without `--verify-ms 0` does not wait out the 15s verify window on them,
  and a `running` task is mapped to `following` only when a follow record
  actually observes it. Test: "a held task is already settled, so a take-over
  does not wait out the verify window".

Not needed, one line each:

- Attempts lost by a crash between the journal record and the manifest write
  are not repaired further on take-over: an ordinary start today has the same
  window.
- Manifests written by older versions without the follow policy fields are not
  upgraded on take-over: a handover can only be sent by this version running.
- The 10-second wait for the old supervisor pid stays: a reused pid can make it
  wait the full window, which is bounded and harmless.

Round 2 is 17 net production lines (the branch is 163 including `19e0b3a9`;
ceiling 165). Tests after Round 2: 256 tests, 255 pass, 1 pre-existing bootstrap
failure (`/var` vs `/private/var` realpath on this host), 115813 ms.

## Round 3 - critic re-scope

The critic (`critic-197-take-over/REVIEW.md`) re-scoped the take-over: one
coordinator sends one command at a time, so simultaneous take-overs are out of
scope, and a followed turn that ended with no completion evidence is
`incomplete`, not `failed`. Its line numbers were read against `9af6f846`; the
edits below were made there first, then main was merged and the suite re-run.

- [x] R3 (Round 2) reopened and deleted: the per-run take-over claim
  (`claimTakeOver`/`claimHeld`), its call and import, the survivors refusal and
  its imports, and `processStartedAtMs`/`taskProcessAlive`. The seat is a
  record, not a lock, and after a completed take-over a second
  `start --take-over` is refused because the manifest no longer carries
  `handover` (`scripts/supervisor.mjs:296`). Tests deleted: claim-exclusive,
  claim-pid-reused, live-child refusal, reused-pid task process.
  `handover-reattaches` now asserts that sequential refusal and that the queued
  mock implementer ran once.
- [x] R1 (Round 2) refined: `followOutcome` returns `incomplete` with cause
  `turn_outcome_unknown` when a turn ended with no completion evidence; a
  readable summary with no final reply for a user turn is still `failed`. Test:
  `follow_classification_test.mjs` "a turn that ended with no completion evidence
  is incomplete, not failed".
- [x] The restored-follow shortcut in `confirmFollow` is deleted (a duplicate
  `following` journal line is harmless), and the `(handover pending)` status
  indicator is deleted. Test: "a restored running task with a live follow is
  following and launches nothing".
- [x] `SKILL.md` and `references/follow-and-observability.md` drop the
  exclusive-claim/live-child clauses and the pending-handover status line.

Round 3 leaves the branch at 149 net production lines against `main` (ceiling
165). Tests after Round 3: 257 tests, 256 pass, 1 pre-existing bootstrap
failure, 126159 ms (the suite grew by a net one test; no new test is slow).

## Acceptance Criteria

- [x] Given a followed Sanad task, when the supervisor hands the run over and a
  new one starts on the same run directory, then the new supervisor polls the
  same session, settles the task once, and the attempt keeps its original
  `startedAt`.
- [x] Given a relay task in flight, when handover is requested, then it is
  refused with the task id and pid, and the child is not signalled.
- [x] Given a Sanad task with a live transport and no session id, when handover
  is requested, then it is refused at once naming the task.
- [x] Given a Sanad transport, when the handover signals it, then the signal is
  SIGKILL and no `session stop` is sent (the mock records none).
- [x] Given a crash after the terminal journal record and before the manifest
  write, when the new supervisor starts, then it adopts the recorded outcome and
  writes no second terminal event.
- [x] Given a queued task at handover, when the new supervisor starts, then the
  implementer is invoked exactly once.
- [x] Given a session that finished while no supervisor ran, when a confirmed
  follow is restored, then the durable outcome is reported (completed only with
  a final reply); an unconfirmed follow reports the worker verdict.
- [x] Given a run with a handover record, when `status` or `watch` reads it
  before the new supervisor starts, then the follow is not rewritten to
  `follow_abandoned`.
- [x] Automated coverage: the named incident-regression scenario fails on the
  old code and passes with the change.

## Definition of Done

- [x] The skill's own tests pass (`node --test test/*_test.mjs` from the skill
  directory); the new incident-regression scenario is named in
  `test/incident_regression_test.mjs`.
- [x] Only the supervisor skill, its tests, and its references change.
- [x] This plan is moved to `docs/plans/tasks/done/` and `docs/llms.txt` is
  updated.

## Follow-ups (not this task)

- Live proof, on a designated environment, that a SIGKILL to a Sanad group leaves
  the daemon turn running and that the handed-over follow settles it. Tester
  step: no runtime is started or stopped by this task.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | 6982859f-48cb-4025-9821-1326b7d332bf/subq-savant-1.4-free (terminal) | 86.1 | 65.1 | seat wait, rework round | 3 attempts; route terminal-only; seat wait 8.5m; rework round 56.6m |
| reviewer r1 [review-197-supervisor-reattach] | 411a17e1-393e-4c59-b1fa-88575db044ed/deepseek-v4.1-flash (terminal) | 9.8 | 3.2 | seat wait | route terminal-only |
| reviewer r2 [review-197-supervisor-reattach] | 411a17e1-393e-4c59-b1fa-88575db044ed/deepseek-v4.1-flash (terminal) | 19.5 | 37.6 | seat wait, rework round | route terminal-only; seat wait 2.1m; rework round 35.5m |
| critic | 411a17e1-393e-4c59-b1fa-88575db044ed/deepseek-v4.1-flash (terminal) | 7.1 | 12.8 | seat wait | route terminal-only |
| reviewer r1 [review-197-r3] | 411a17e1-393e-4c59-b1fa-88575db044ed/deepseek-v4.1-flash (terminal) | 11.0 | 0.3 | unclassified | route terminal-only |
| live | 6982859f-48cb-4025-9821-1326b7d332bf/subq-savant-1.4-free (terminal) | 18.3 | 0.0 | - | route terminal-only |

Estimate vs actual: time 240m vs 194.3m wall; lines 120 vs 1292; weight 5 vs -; review rounds 3
