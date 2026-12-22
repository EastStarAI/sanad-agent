---
title: "Card 237 — Automatic retry ladder for temporary provider failures"
description: "Retry temporary provider failures automatically at most five times after 15/30/60/60/60 seconds with no jitter, cap model-unavailable at one retry, keep the spent retries across a restart, and let a normal new message replace a waiting retry through the existing replacement coordinator."
base_branch: main
merge_into: main
size: M
weight: 5
estimate_lines: 140
estimate_time: "3h"
estimate_rationale: "M by one pure policy plus coordinator and admission wiring; weight 5 because a restart or a racing send/timer/Stop can replay or double-spend a retry."
---

# Card 237 — Automatic retry ladder for temporary provider failures

## Goal

A temporary provider failure retries by itself at most five times, after
15, 30, 60, 60 and 60 seconds, with no jitter; a model that is unavailable
gets one automatic retry and then stops with the existing buttons. The
published attempt count equals the number of automatic retries the provider
really received, a restart keeps the countdown and the spent retries, and a
normal new message during the countdown replaces the waiting request through
the existing replacement coordinator.

## Locked decisions

1. Temporary failures (`overloaded`, `providerUnavailable`, `timeout`,
   `networkError`) retry at most 5 times after 15/30/60/60/60 seconds. No
   jitter. Rate limits and usage windows keep their own waits. Permanent
   failures never retry.
2. A model that is unavailable (`modelNotFound`) gets one automatic retry,
   then stops with the existing buttons. The current classification already
   tells it apart from a provider outage: `modelNotFound` is its own reason,
   matched from model-not-found bodies on any status (including 400/404),
   while a provider outage classifies as `providerUnavailable`/`overloaded`
   from a 5xx or a transient structured envelope. No new reason code is
   needed.
3. The card number equals the number of automatic retries the provider really
   received. The first request is not a retry: 5 retries are 6 requests, and
   the card counts 1 of 5 through 5 of 5 (the retry being waited for is the
   number shown while waiting; the final failure shows 5 of 5).
4. ~~A normal `auto` message during the countdown cancels the wait and the
   active turn and starts at once as a new request, exactly as task 674 does
   for a stopped conversation. An explicit `queue` message still queues.
   Usage-window waits are excluded. The existing replacement coordinator is
   extended; there is no second path.~~ **Moved to card 254 in round 2**: removed
   from this branch; a Send during the wait behaves as on `main`.
5. After a restart the countdown keeps its original time and the spent
   retries; the bound never starts again.
6. Reuse `session_runtime_notices` (`resume_at`, `retry_attempt`,
   `retry_budget`) and the park/wake transition of task 212. No new column,
   no second wait path, no new coordinator, no Client change.
7. Retry stays shown on every stopped failure, and is hidden while a retry is
   scheduled.

## Gates

### G0 — Task file

- [x] Write this task file and commit it before any code.

### G1 — Ladder policy and counts

- [x] Red first: delays and the 5-retry limit, no jitter, permanent failure,
      model-unavailable one retry, and the attempt count matching the retries
      received.
- [x] Add the pure ladder policy and wire it into the existing recovery
      coordinator budgets, delays and wait.

### G2 — Restart continuation

- [x] Red first: a restored waiting notice keeps its `resume_at`, counters and
      remaining bound; the next failure continues the bound instead of
      restarting it.
- [x] Seed the retry loop from the saved count once before the resume notice is
      replaced; successive restarts continue one ladder and never restart it.

### G3 — New message during the countdown (moved to card 254, follow-up)

- Follow-up on card 254: red-first coverage for a normal new message during
      the countdown replacing the waiting request, explicit queue staying
      queued, a usage-window wait not being replaced, and a late timer not
      admitting twice.
- Follow-up on card 254: extend the existing replacement coordinator and its
      admission call, reusing the stop interruption and send-now finalization
      owners.

### G4 — Documentation, verification and delivery

- [x] Update `docs/technical/agent_runtime.md` and `docs/llms.txt`.
- [x] Focused test files, `agent/test/guards` and `fvm dart analyze` with
      durations.
- [x] Merge the latest local `main`, rerun the focused files, move this file
      to `docs/plans/tasks/done/` and commit.

## Acceptance criteria

- [x] A temporary failure retries at 15/30/60/60/60 and stops after the fifth
      retry; a permanent failure schedules nothing.
- [x] A model-unavailable failure retries once and then parks with the
      existing Change provider buttons.
- [x] The published `retry_attempt`/`retry_budget` count retries received,
      never the initial request.
- [x] A restart during a countdown keeps the deadline and the spent retries;
      successive restarts continue the same ladder.
- Follow-up on card 254: a normal new message during the countdown starts
      immediately; explicit queue and usage-window waits keep waiting; a late
      timer never admits a second turn.

## Definition of Done

- [x] `fvm dart analyze` clean in `agent/`.
- [x] Focused suites and guards green; no allowlist increase.
- [x] Documentation updated; no secrets, absolute paths or attribution lines.
- [x] Commit author `Sanad Agent <sanad-agent@eaststarai.com>`; local commits
      only, no remote push.
- [x] Task file moved to `docs/plans/tasks/done/`.

## Round 2 (coordinator decisions, after two reviews)

The reviews are `review-237-retry-ladder/REVIEW.md` and
`agy-237-retry-ladder/REVIEW.md`. These decisions supersede any earlier bullet
they contradict.

1. **Replacement by a new message leaves this task.** It becomes card 254.
   `blocked_request_replacement_coordinator.dart` and
   `session_send_admission_coordinator.dart` return to `main`, with their tests
   and docs. A Send during the wait behaves as on `main`. The draft is kept on
   branch `keep/237-replacement-draft`.
2. **Automatic failover stays before the ladder, as on `main`.** Another
   provider that can answer now is better than waiting, so a transient failure
   first tries failover. The retry count is per provider instance: each
   provider's own sequence is bounded separately.
3. **The ladder owns its delays.** A `Retry-After` on a temporary failure is
   used only when it is longer than the ladder step. The Ollama tools fallback
   is unchanged.
4. **The saved count seeds only the same automatic sequence.** It applies only
   when the same failure class resumes automatically. A usage-window or
   rate-limit wait, a manual Retry, or another class starts from zero.
5. **A runner without a durable owner keeps `main`'s short path.** Delegated
   tool runs have no durable owner, so they never enter a ladder wait; they
   park at once.
6. **A local admission wait between two retries after a restart** is fixed only
   if decision 4 closes it without extra code; otherwise it is a follow-up.
7. **Removed pieces the review named:** the attachment store passed to the
   finalizer (removed with the replacement draft) and the duplicated
   `maxRetries` constant beside the delay list.

### Round 2 gates

- [x] R1 Record these decisions and remove the replacement draft (the copy stays on `keep/237-replacement-draft`).
- [x] R2 Red tests first for decisions 3, 4 and 5; decision 4 goes through restore, wake and the next failure.
- [x] R3 Implement the smallest change; focused test files, guards and analyzer with durations.
- [x] R4 Merge local `main`, rerun, update docs and `docs/llms.txt`, append the report.

## Round 3 (critic decision: saved retry count)

The critic settled the open question in `critic-237-retry-count/REVIEW.md`; it
replaces Round 2's decision 4 and the carry/restore mechanism.

- The saved count is read once at model-call start, before `emitResuming`
  replaces the notice, into a one-shot runner seed. Only an automatic resume of
  a temporary failure (`auto_resume`, waiting, no wait kind, same provider and
  request) sets it.
- The seed enters the attempt map only when the first handled failure is a
  temporary ladder class; any other class, a success or a Stop drops it.
- Without a durable owner no budget applies to any class the ladder covers,
  `modelNotFound` included.
- `CarriedRetryCounters`/`continuedBy`, their use in `emitResuming` and
  `restoredAutomaticRetryAttempt` are deleted; `RuntimeNotice` and
  `emitResuming` return to `main`.
- Production ceiling for the whole branch: 100 net lines (`agent/lib`).

### Round 3 gates

- [x] R5 Revert the notice carry and the restore seed; keep the ladder-owned delays.
- [x] R6 One-shot seed through `resumeSuspended`; commit it on the first temporary failure only.
- [x] R7 Ownerless `modelNotFound` parks at once.
- [x] R8 Tests per the critic (real path through `resumeSuspended`), docs, guards and analyzer with durations.


## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | 411a17e1-393e-4c59-b1fa-88575db044ed/subq-savant-1.4-free (terminal) | 94.8 | 60.7 | seat wait, rework round, unclassified | 4 attempts; route terminal-only; seat wait 5m; rework round 55.3m; unclassified 0.5m |
| reviewer r1 [review-237-retry-ladder] | a51b285d-c36d-403f-b7f1-9b8acdbd420f/gpt-6.2-sol (terminal) | 4.8 | 18.9 | seat wait | route terminal-only |
| reviewer r2 [review-237-retry-ladder] | a51b285d-c36d-403f-b7f1-9b8acdbd420f (terminal) | 3.7 | 30.5 | provider limit or slowness, rework round | route terminal-only; provider limit or slowness 3.8m; rework round 26.6m |
| reviewer r3 [review-237-retry-ladder] | 411a17e1-393e-4c59-b1fa-88575db044ed/deepseek-v4.1-flash (terminal) | 6.0 | 48.3 | seat wait, rework round | route changed from a51b285d-c36d-403f-b7f1-9b8acdbd420f to 411a17e1-393e-4c59-b1fa-88575db044ed/deepseek-v4.1-flash; route terminal-only; seat wait 0.6m; rework round 47.7m |
| agy | gemini-helium-high (terminal) | 3.2 | 19.4 | seat wait | route terminal-only |
| agy | gemini-helium-high (terminal) | 2.0 | 0.0 | - | route terminal-only |
| critic | 411a17e1-393e-4c59-b1fa-88575db044ed/deepseek-v4.1-flash (terminal) | 7.2 | 0.0 | - | route terminal-only |
| agy | gemini-helium-high (terminal) | 2.8 | 8.5 | seat wait | route terminal-only |

Estimate vs actual: time 180m vs 155.8m wall; lines 140 vs 1068; weight 5 vs -; review rounds 3
