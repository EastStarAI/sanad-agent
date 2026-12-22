---
title: "Task 685 — Promote tool results after an automatic provider wait"
description: "Card 212: a turn that waited out a provider usage window resumed in-process, ran its tools, then failed with 'Cannot atomically promote tool result' because the durable work item was left in waiting."
status: done
base_branch: main
merge_into: main
size: S
weight: 3
estimate_lines: 140
estimate_time: "90m"
estimate_rationale: "S by one state-restoring callback through the existing owner CAS plus tests; weight 3 because a wrong resume can replay a tool or resume a stopped turn."
---

# Task 685 — Promote tool results after an automatic provider wait

Card 212. Seen twice on 2026-12-22 07:12:28Z on the primary runtime
(commit 5d11a6a3): a turn waited for the ChatGPT usage window, resumed by
itself, answered with tool calls, the tools ran, and the turn failed in the
same second with
`turn_failed: Bad state: Cannot atomically promote tool result for call_...`.
The work item ended `cancelled`.

## Goal

A turn that waits out an automatic provider wait (usage window or ordinary
throttle) completes by itself: every tool runs once and its result is
promoted, including after a daemon restart during the wait, while a Stop
during the wait and a stale owner are still refused.

## Locked decisions and scope

- **Cause:** `RuntimeRecoveryService.reportRateLimitWait` moves the durable
  work item `running|resuming -> waiting` before the adapter blocks in
  `ProviderRateLimiter.waitForSlot`. The in-process resume after the wait
  never moves it back, so
  `SessionExecutionStateCoordinator.promoteCompletedToolResult` refuses the
  tool result on its state condition (`running`/`resuming` only) and
  `ContinuationCheckpointCoordinator.promoteCompletedToolResult` throws.
  Run id and generation do not change during an in-process wait;
  `continuation_metadata` keeps the same `owner_run_id`/`owner_generation` and
  gains checkpoint fields written while waiting.
- **Not weakened:** the promotion keeps its owner/state check. Accepting
  `waiting` there would let a stopped turn promote a tool result and replay it.
- **One owner:** the wait's end restores the durable owner through the same
  exact owner compare-and-set the retry wake already uses
  (`claimOwnedAutomaticRetry`), inside `RuntimeRecoveryService`; the adapter
  only reports that its wait ended.
- **Restart:** a restart during the wait goes through restored-notice resume,
  which already claims `waiting -> resuming` before the turn reruns; the test
  proves the resumed run promotes.
- No new state, table, or column.

## Gates

### G0 — Diagnosis and red test

- [x] The failing condition is named (state, not run/generation) with the
      transition that causes it: `reportRateLimitWait` moves the owner
      `running|resuming -> waiting` before `waitForSlot`; the in-process resume
      never moves it back, and `promoteCompletedToolResult` accepts only
      `running`/`resuming`. Owner run/generation are unchanged; the metadata
      keeps them and gains checkpoint fields written while waiting.
- [x] A red test drives the real wait and resume path: a real 429 reset
      becomes the durable hold, the turn's adapter waits at admission, resumes
      at the deadline, and its answer runs tools through the real
      `ToolExecutionCoordinator`; red run failed with
      `Expected: SessionWorkState.resuming / Actual: SessionWorkState.waiting`
      and, before the state assertion, the production
      `Bad state: Cannot atomically promote tool result for call-0`
      (`usage_window_lifecycle_test.dart`: "a turn that waited for the usage
      window promotes one tool result", "... promotes several tool results").

### G1 — Fix in the recovery owner

- [x] `RateLimitedLLMAdapter` passes the wait's captured owner to
      `RuntimeRecoveryService.completeRateLimitWait`, which claims exactly
      that identity back to `resuming` through `claimOwnedAutomaticRetry`
      (work item/run/generation/request captured at park,
      `runtime_recovery_service.dart:445,492`; adapter
      `rate_limited_llm_adapter.dart:186`); a refused claim throws the
      existing `RateLimitCancelled` before any provider or tool call; wired
      at `agent_runtime_service.dart:237,255`.
- [x] The wait's end never adopts a newer owner: dispatch tests cover a
      replaced run, a stale generation for a no-runId call, and a provider
      change during a second wait in one turn (all refused or cancelled with
      no upstream call and the winner's row untouched).
- [x] One tool and several tools complete; each tool runs exactly once
      (`usage_window_lifecycle_test.dart`, both promote tests; the counting
      tool runs once per call).
- [x] A restart during the wait resumes and promotes
      (`usage_window_lifecycle_test.dart`: "a restart during the wait resumes
      the owner and promotes").
- [x] Stop during the wait still cancels and never resumes
      (`usage_window_lifecycle_test.dart`: "Stop during the admission wait
      cancels it and never resumes"), and a stale or stopped run never claims
      a waiting owner ("a stale or stopped run never claims a waiting owner").

### G2 — Compatibility and delivery

- [x] `git diff main...fix/63-failed-turn-behaviour` shows the fix holds on
      both; shared files are named in the report; none of card 63's changes are
      copied. Shared: `runtime_recovery_service.dart` (card 63 adds a `persist`
      flag to `clear`/`_emit` and a restored-actions rule; this fix adds an
      independent method) and `session_execution_state_coordinator.dart`
      (card 63 changes exports, tool-terminal commit and queue claim; the
      promotion and the owner CAS are untouched).
- [x] Existing stale-owner tests stay green
      (`session_execution_state_coordinator_test.dart`, plus
      `continuation_checkpoint_coordinator_test.dart`,
      `rate_limited_llm_adapter_test.dart`,
      `runtime_recovery_service_test.dart`, `provider_hold_admission_test.dart`,
      `usage_window_lifecycle_test.dart`, `agent_runner_test.dart` and the
      size ratchet guard: 148 tests, 7.2 s).
- [x] Task file moved to `docs/plans/tasks/done/` and `docs/llms.txt` updated;
      branch pushed to `gitlab`.

## Acceptance Criteria

- [x] Given an admission wait of a turn behind a provider hold, when the wait
      ends at the deadline, then the work item is `resuming` under the same
      owner and each of the answer's tool results is promoted once.
- [x] Given the same turn with one tool call, then it completes.
- [x] Given a daemon restart during the wait, when the restored notice wakes,
      then the turn reruns and promotes.
- [x] Given Stop during the wait, then the adapter throws
      `RateLimitCancelled`, no resume claim happens, and the owner is not
      `resuming`.
- [x] Given a stale run/generation, then promotion is still refused.

## Definition of Done

- [x] Focused suites and the agent analyzer are green, with durations.
- [x] No runtime, supervisor, or landing queue is started, stopped, or
      signalled; no tracker write; no secret or environment dump.
- [x] `REPORT.md` written outside the worktree.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|

Estimate vs actual: time -; lines -; weight -; review rounds -
