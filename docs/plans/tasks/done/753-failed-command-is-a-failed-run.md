---
title: "A command the Agent could not process ends as a failed run"
status: completed
base_branch: main
merge_into: main
size: M
weight: 5
estimate_lines: 260
estimate_time: 2h
estimate_rationale: "M for three owners (agent runtime, CLI contract test, supervisor skill); weight 5 for one protocol decision, one supervisor policy, and one unknown root cause only partly provable from the available log."
---

## Goal

A command that fails unexpectedly inside the Agent must reach the protocol as a
failed terminal run, never as a success-shaped assistant answer: `sanad run` and
its result file report `status: failed`, a non-zero exit code, and a
machine-readable reason that states whether the turn was admitted. The
delegate supervisor then retries only a turn that was never admitted, bounded by
its existing launch-retry owner, instead of recording the task completed.

## Evidence and root cause

- Defect (12-23 08:31:21 local, ~10 s before the Agent's own restart finished):
  `sanad run` returned in 0.6 s with `Error: The command could not be processed.`,
  status `completed`, exit 0. The supervisor recorded a finished task that never
  started.
- Text owner: `agent/lib/interfaces/gateway_manager.dart` `_handleEventFailure`
  builds an ordinary final assistant message (`isComplete: true`, no
  `error_code`), so `agent_to_canonical.dart` publishes a plain `final_answer`
  and the CLI settles it as a completed turn.
- Only readable log: `~/.sanad/logs/agent-supervisor.log` (read-only). It shows
  the managed child exiting 0 at `2026-12-23T06:31:27.718751Z` (= 08:31:27
  local) and being respawned 500 ms later. The failing request at 08:31:21 is
  therefore ~6 s inside a controlled daemon restart window.
- Which call threw: **not provable from that log**. It records supervisor
  lifecycle only; the daemon stack trace is not written there and no other file
  exists in `~/.sanad/logs`. The exception escaped
  `SessionRunOrchestrator.handleEvent` (the only awaited call in `_handleEvent`
  besides origin registration) while the restart drain was closing admission,
  so it is a shutdown-window race, not a provider failure. Naming the exact
  call needs a daemon log/stack that this environment does not have: **this
  needs more than the log evidence**, but the protocol fix below removes the
  silent success and makes a not-admitted retry safe regardless of which call
  threw.

## Locked decisions

- Reuse the existing typed refusal contract: one terminal `final_answer`
  carrying `error_code` (`agent_to_canonical.dart`), no new event type and no
  second failure path. Old Clients keep seeing a normal final answer and end
  the turn; the CLI already exits 1 on any `error_code`.
- `error_code` vocabulary stays in `SessionTurnExecutor`:
  `turn_failed` (existing) when the session still owns live or durable work,
  `turn_not_admitted` when it owns none. A not-admitted turn never started, so
  a relaunch cannot duplicate work; an admitted one may have, so it is never
  auto-retried.
- The delegate supervisor treats `cause: turn_not_admitted` of a failed
  `result.json` as retryable through `planLaunchRetry` (the existing bounded
  launch-retry owner), not through a new retry mechanism.
- The failure answer keeps the originating `request_id` when the event carries
  one, so a waiting Client can release its own send.

## Gates

### G1 - Task file
- [x] Write this task file with the next free number (753).
- [x] Commit it.

### G2 - Failing tests first
- [x] Agent: extend `agent/test/interfaces/gateway_manager_error_containment_test.dart`
      - an event failure answers one terminal response with a non-null
        `error_code` (`turn_not_admitted` when the session owns nothing,
        `turn_failed` when it is busy);
      - the answer is a normal final answer (`isComplete`, not a
        `failed_turn` display row), so old Clients still end the turn.
      - Round 2 (review finding 1; unticked because the busy projection
        excluded durable `queued` work, then reticked): a real queued
        `SessionWorkItem` for `req-queued` yields `turn_failed` (2494 ms
        containment run), an unidentifiable failure is never retryable, and
        the same two events are reused for the containment case.
- [x] CLI: extend `agent/test/cli/run_command_test.dart` - a `final_answer`
      with `error_code: turn_not_admitted` exits 1 and writes a result file
      with `status: failed`, `exit_code: 1`, `cause: turn_not_admitted`.
- [x] Supervisor: extend `.agents/skills/delegate-task-supervisor/test/retry_policy_test.mjs`
      - a failed result whose cause is `turn_not_admitted` plans one relaunch,
      then reports `attempts_exhausted`; `turn_failed` never relaunches.
- [x] Red evidence: agent test fails to load with
      `Member not found: 'turnNotAdmittedErrorCode'`; supervisor test fails
      `'none' !== 'retry'`. The CLI test is green from the start by design: the
      CLI already turns any non-empty `final_answer.error_code` into exit 1,
      `status: failed` and `cause: <code>`, so no CLI production change is
      needed; the test locks that contract for the supervisor.
- [x] Commit the tests.

### G3 - Implementation
- [x] `agent/lib/interfaces/runtime/session_turn_executor.dart`: add the
      `turn_not_admitted` code beside `turnFailedErrorCode` with its meaning.
- [x] `agent/lib/interfaces/gateway_manager.dart`: `_handleEventFailure`
      answers one terminal typed refusal instead of a success-shaped message;
      admission is read from the orchestrator's existing busy projection
      (unreadable state is never reported retryable) and the event's
      `request_id` is preserved.
      - Round 2 (review finding 1; unticked because the projection reported an
        accepted queued request as not admitted, then reticked): admission is
        the request-scoped durable answer
        (`PersistedRuntimeStateRepository.workItems.findByRequestId`, any
        state) with the in-memory busy projection only as fallback; a missing
        request id or unreadable state defaults to admitted.
- [x] `.agents/skills/delegate-task-supervisor/scripts/supervisor-retry.mjs`:
      `planLaunchRetry` accepts a result cause and retries
      `turn_not_admitted` within the existing attempt budget.
- [x] `.agents/skills/delegate-task-supervisor/scripts/supervisor-worker/launcher.mjs`:
      feed the failed result cause into that plan and record the not-admitted
      cause on the relaunch attempt.
      - Round 2 (review finding 3): any `result.json` present at spawn is
        quarantined into `stale-results/`, so a relaunched worker that dies
        before writing its own artifact cannot inherit the old
        `turn_not_admitted` verdict. The new launcher test times out at 5 s
        without the quarantine and passes in 54 ms with it; the not-admitted
        test now publishes its verdict on every attempt (107 ms).
- [x] Focused tests green (`gateway_manager_error_containment_test.dart` 3
      passed; `retry_policy_test.mjs` 17 passed; the new
      `supervisor_test.mjs` launcher case passed); `fvm dart analyze` in
      `agent/`: no issues.

### G4 - Documentation
- [x] `docs/technical/communication_protocols.md` §4.6: the admission
      distinction of the typed refusal (`turn_not_admitted` vs `turn_failed`).
- [x] `docs/technical/sanad_cli_architecture.md`: the typed-refusal sentence
      names both codes and the retryability rule.
- [x] `.agents/skills/delegate-task-supervisor/SKILL.md` and
      `references/scripts.md`: not-admitted results are relaunched, admitted
      failures are not.
- [x] Bundled skills regenerated in `agent/` and `--check` passes
      (`8 skills, 76 files`).

### G5 - Verification and delivery
- [x] Focused tests and analyzers rerun on the final tree: containment
      2489 ms, CLI contract 1393 ms, supervisor retry policy 49 ms, new
      launcher case 107 ms; `fvm dart analyze` clean.
- [x] Landing checks: `test/guards` in `agent/` (43 tests, 14614 ms) passed,
      and from the root `LC_ALL=en_US.UTF-8 ruby scripts/ci/check_plan_numbers.rb`
      and `LC_ALL=en_US.UTF-8 ruby scripts/ci/check_done_gates.rb main` both
      exited 0.
      - Round 2 rerun on the repaired tree: containment 2494 ms, CLI contract
        7393 ms, retry policy 17 tests 40 ms, launcher cases 107 ms and 54 ms,
        guards 43 tests 12305 ms, `fvm dart analyze` clean, bundled skills
        valid (8 skills, 76 files), both landing checks exit 0.
- [x] Merge `main` into the branch (already up to date), archive this file to
      `docs/plans/tasks/done/`, update `docs/llms.txt`, commit, leave a clean
      worktree.
- [x] Write the run report with test durations.

## Acceptance Criteria

- [x] Given an exception escaping the orchestrator for a request that owns no
      work, when the gateway answers, then the response is one terminal
      `final_answer` with `error_code: turn_not_admitted` and the request id.
- [x] Given the same exception while the session still owns work, then the
      code is the existing `turn_failed`.
- [x] Given that answer, `sanad run` exits non-zero with status `failed` and a
      result file whose `cause` is the code; a Client that does not know the
      code still receives a complete final answer and ends the turn.
- [x] Given a failed result with `cause: turn_not_admitted`, the supervisor
      relaunches the attempt within its existing budget; with the budget spent
      it settles failed; a `turn_failed` result is never relaunched.
- [x] No new event type, no second failure path, no change to `failed_turn`
      closure.

## Definition of Done

- [x] Analyzer clean for `agent/` and the supervisor skill's JS tests pass.
- [x] Owning documentation updated in the same change.
- [x] No push, no tracker call, no runtime start/stop/restart, no primary
      checkout change.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | 411a17e1-393e-4c59-b1fa-88575db044ed/subq-savant-1.4-free (terminal) | 37.2 | 18.0 | provider limit or slowness, rework round, unclassified | 2 attempts; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; route terminal-only; cause retrying; cause retrying; cause retrying; route terminal-only; provider limit or slowness 2.9m; rework round 13m; unclassified 2.2m |
| reviewer r1 [review-753-failed-command] | 6982859f-48cb-4025-9821-1326b7d332bf/deepseek-v4.1-flash (terminal) | 12.8 | 0.9 | provider limit or slowness, unclassified | cause retrying; cause retrying; cause retrying; route terminal-only; provider limit or slowness 0.8m; unclassified 0.2m |
| reviewer r1 [review-753-failed-command-r2] | 6982859f-48cb-4025-9821-1326b7d332bf/deepseek-v4.1-flash (terminal) | 10.4 | 0.3 | provider limit or slowness, unclassified | cause retrying; route terminal-only; provider limit or slowness 0.3m; unclassified 0.1m |

Estimate vs actual: time 120m vs 66.2m wall; lines 260 vs 747; weight 5 vs -; review rounds 2

## Follow-ups

- Review finding 2 (out of scope this round): a remote worker's `--json`
  envelope carries `error_code` but no `status`/`cause`, so a remote
  not-admitted failure cannot be classified for relaunch.
