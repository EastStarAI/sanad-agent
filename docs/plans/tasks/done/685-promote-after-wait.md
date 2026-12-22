---
title: "Task 685 — Promote tool results after an automatic provider wait"
description: "Card 212: a turn that waited out a provider usage window resumed in-process, ran its tools, then failed with 'Cannot atomically promote tool result' because the durable work item was left in waiting."
status: "done"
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

## Rework 2 locked decisions

1. The caller supplies the owner it already holds (work item, run,
   generation) through `TurnRouteState`. The park accepts only that exact
   owner in `running` or `resuming`, in one transaction, before anything is
   published. The wake accepts only the same owner in `waiting`. A refusal
   cancels before any provider call.
2. A request without a turn owner (every compaction summary today) still
   waits on the same limiter, but never parks, wakes or claims a turn and
   writes no turn notice. Decided by the owner (2026-12-22, card 226): a
   standalone `/compact` that waits for the provider shows no wait banner
   until plan 619. It stays in one place.
3. Compaction identity belongs to plan 619. Nothing is built for it here.
4. `provider_wait_ownership.dart` and `ParkedWaitOwner` are deleted. The net
   production line count is reported against the present diff.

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

- [x] `RateLimitedLLMAdapter` passes the wait outcome back
      `RuntimeRecoveryService.completeRateLimitWait`, which restores exactly
      that identity to `resuming` through the exact-owner `wakeAdmissionWait`
      compare-and-set (work item/run/generation supplied by the caller, the
      request matched exactly when present); a refused wake throws the
      existing `RateLimitCancelled` before any provider or tool call.
- [x] The wait's end never adopts a newer owner: dispatch tests cover a
      replaced run, a stale generation, a mismatched request, and an already
      parked owner (all refused before publication with no upstream call and
      the winner's row untouched), and a provider change during a second wait
      in one turn is cancelled; a call without a turn owner never parks at
      all.
- [x] One tool and several tools complete; each tool runs exactly once
      (`usage_window_lifecycle_test.dart`, both promote tests; the counting
      tool runs once per call).
- [x] A restart during the wait resumes and promotes
      (`usage_window_lifecycle_test.dart`: "a restart during the wait resumes
      the owner and promotes").
- [x] Stop during the wait still cancels and never resumes
      (`usage_window_lifecycle_test.dart`: "Stop during the admission wait
      cancels it and never resumes"), and a stale owner never claims a
      waiting owner (the refusal table and the wake-CAS keeper).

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
      `usage_window_lifecycle_test.dart`, `agent_runner_test.dart`,
      `provider_backed_compaction_test.dart` and the size ratchet guard: 163
      tests, 16.5 s).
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

- [x] Focused suites and the agent analyzer are green, with durations
      (last edits, after merging card 63): 139 tests in 6.5 s;
      `fvm dart analyze` clean in 5.4 s.
- [x] No runtime, supervisor, or landing queue is started, stopped, or
      signalled; no tracker write; no secret or environment dump.
- [x] `REPORT.md` written outside the worktree.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | 6982859f-48cb-4025-9821-1326b7d332bf/subq-savant-1.4-free (terminal) | 171.8 | 55.6 | rework round, unclassified | 4 attempts; route terminal-only; rework round 55.4m; unclassified 0.3m |
| reviewer r1 [review-212-promote-after-wait] | a51b285d-c36d-403f-b7f1-9b8acdbd420f/gpt-6.2-sol (terminal) | 5.8 | 0.0 | - | route terminal-only |
| reviewer r2 [review-212-promote-after-wait] | a51b285d-c36d-403f-b7f1-9b8acdbd420f/gpt-6.2-sol (terminal) | 2.0 | 65.4 | rework round, unclassified | route terminal-only; rework round 65.1m; unclassified 0.3m |
| reviewer r3 [review-212-promote-after-wait] | a51b285d-c36d-403f-b7f1-9b8acdbd420f (terminal) | 0.3 | 78.6 | provider limit or slowness, rework round | route terminal-only; provider limit or slowness 4m; rework round 74.7m |
| reviewer r4 [review-212-promote-after-wait] | 6982859f-48cb-4025-9821-1326b7d332bf/deepseek-v4.1-flash (terminal) | 6.3 | 0.1 | rework round | route changed from a51b285d-c36d-403f-b7f1-9b8acdbd420f to 6982859f-48cb-4025-9821-1326b7d332bf/deepseek-v4.1-flash; route terminal-only |
| reviewer r5 [review-212-promote-after-wait] | 6982859f-48cb-4025-9821-1326b7d332bf/deepseek-v4.1-flash (terminal) | 1.7 | 25.5 | rework round | route terminal-only |
| agy | gemini-helium-medium (terminal) | 1.2 | 0.0 | - | route terminal-only |
| critic | a51b285d-c36d-403f-b7f1-9b8acdbd420f/gpt-6.2-sol (terminal) | 4.0 | 0.0 | - | route terminal-only |
| agy | gemini-helium-medium (terminal) | 1.3 | 0.0 | - | route terminal-only |
| live | 6982859f-48cb-4025-9821-1326b7d332bf/subq-savant-1.4-free (terminal) | 86.9 | 250.5 | rework round | 3 attempts; route terminal-only; rework round 250.5m |

Estimate vs actual: time 90m vs 337.3m wall; lines 140 vs 1385; weight 3 vs -; review rounds 5
