---
title: "Task 682 — One supervisor event for a long provider wait, per-attempt model"
description: "Cards 198 and 199: journal exactly one actionable provider_wait event when a task waits out a provider usage window, and read each attempt's stored route in the timing report instead of the shared result.json."
status: done
base_branch: main
merge_into: main
size: M
weight: 3
estimate_lines: 320
estimate_time: "2h"
estimate_rationale: "M by one policy function, one reconciler hook, one report reader, and their tests across three files; weight 3 because the wait event decides when a coordinator is woken and the route reader decides the timing table's accuracy."
---

# Task 682 — One supervisor event for a long provider wait, per-attempt model

Cards 198 and 199. On 2026-12-22 two review tasks waited 33 and 24 minutes out a
provider usage window with no coordinator event, and the timing table credits
every round of a task with the last attempt's model.

## Goal

A task that waits more than three minutes for a provider usage window journals
exactly one actionable `provider_wait` event (task, provider, and the stated
return time when known), and a timing report shows each attempt's own provider
and model.

## Gate 1 evidence (read-only)

The running task's own output **does** carry the wait, so the gate passes:

- `~/.sanad-delegate/runs/live-tooling/batch-p1-run.20261221232457/attempts/review-189-roles-table/attempt-5/events.jsonl:2`
  is a `retrying` record with `cause: rate_limit` whose message holds the
  provider envelope (`usage_limit_reached`, `resets_at`, `resets_in_seconds`),
  and `retry_attempt: 1`, `retry_budget: 3`.
- `.../attempts/review-188-test-wait/attempt-4/events.jsonl:2` is the same
  record shape with the message "Waiting for the ChatGPT usage window to reset."
  and no reset time.
- The supervisor journal records it as `retrying` with `daemonRetry` and no
  resume time (`batch-p1-run.20261221232457/events.jsonl:298` for 189,
  `:303` for 188), then nothing until the operator cancelled both at `:305` and
  `:307` (33m48s and 24m39s later).
- The daemon can state the deadline structurally: `runtime_notice.dart:137-138`
  writes `retry_after_ms`/`resume_at`, `run_artifacts.dart:515-536` puts them on
  the `retrying` event, and `supervisor-follow.mjs` already reads both.

The wait is not parsed from provider prose: only the structured
`resume_at`/`retry_after_ms` fields are used, so the return time is reported
"when known" and omitted otherwise.

## Locked decisions and scope

- **Why no event today:** `retrying` and `waiting` are deliberately absent from
  `ACTIONABLE_KINDS`/`ACTIONABLE_STATUSES` (`supervisor-events.mjs:61-80`), and a
  stated retry deadline suppresses the progress stall
  (`supervisor-stalls.mjs:121-156`). A long wait is therefore indistinguishable
  from normal progress.
- **One event per wait episode:** the episode starts when a task enters
  `retrying`/`waiting` and ends when it leaves for any other state; repeated
  retry attempts inside one episode do not re-arm it. A later separate wait is
  a new episode and gets its own event.
- **Long means:** a structured deadline more than three minutes away, or three
  minutes already elapsed with no deadline. A short automatic retry ends
  before that and stays quiet. `DEFAULT_PROVIDER_WAIT_NOTICE_MS = 180_000`.
- **Who emits it:** the monitor tick in the worker, through the existing
  `ctx.notice` writer, so the journal stays the single source and the watch
  cursor sees it. No new timer, channel, or daemon poll.
- **Event payload:** `provider` and `model` from the task's recorded route
  (`route` then `routeFlags`), `cause`, `waitedMs`, `retryAttempt`/`retryBudget`,
  and `resumeAt` only when the daemon stated one.
- **Watch:** `provider_watch` joins the actionable set, so `watch` and
  `watch-once` wake on it like on `route_changed`; its line names the provider
  and the resume time when present.
- **Part 2:** `timing-report.mjs` re-reads the live `result.json` path for every
  attempt, and all attempts of a task share that path, so every round shows the
  last model. The attempt record already stores the settlement digest
  (`launcher.mjs:400-412`, `follower.mjs` settlement) with provider/model; the
  report must read it first and only fall back to the file when absent.
- Local mode: no `gh`, no tracker writes, push only to `gitlab`.

## Gates

### G0 - Discovery and task record

- [x] Read the owning contracts: root `AGENTS.md`, the supervisor skill and its
      references, `supervisor-follow.mjs`, `supervisor-stalls.mjs`,
      `supervisor-retry.mjs`, `timeline.mjs`, `reconcile.mjs`,
      `supervisor-events.mjs`, `supervisor-watch.mjs`, `timing-report.mjs`.
- [x] Gate 1: the running task's output carries the wait, with file:line above.
- [x] Confirm task-plan number 682 is free.
- [x] Write this task file.

### G1 - Part 1 (card 198): one event per long provider wait

- [x] `planProviderWait` in `supervisor-retry.mjs` decides from status, episode
      start, structured deadline, threshold, and an injected `now`
      (`retry_policy_test.mjs`: "a provider wait is reported once, and only
      after it is long", "a stated provider deadline beyond the window is
      reported at once", "only a daemon wait state is a provider wait").
- [x] A wait episode is kept across retry attempts and cleared when the task
      leaves `retrying`/`waiting` (`progress_stall_scheduled_retry_test.mjs`:
      "one wait keeps its start across attempts and a later wait is a new
      episode").
- [x] The monitor tick journals at most one `provider_wait` notice per episode,
      with provider/model, cause, waited time, and `resumeAt` when known
      (`progress_stall_scheduled_retry_test.mjs`: "a long provider wait is
      journaled once and wakes a watcher").
- [x] `provider_wait` is actionable in `supervisor-events.mjs`, and `watch`
      prints it with provider and resume time (`supervisor_test.mjs`: "a long
      provider wait is journaled once and wakes the watcher", 1.3 s).
- [x] Red-first tests with a fake clock: a wait over three minutes wakes once;
      a few seconds wakes not at all; a second separate wait wakes again; a
      stated long deadline wakes without waiting for the clock (red run: the
      base code fails with `flagProviderWait is not a function` and the missing
      `planProviderWait` export).

### G2 - Part 2 (card 199): each attempt's own model

- [x] Red-first test: two rounds on two providers that share one `result.json`
      path show each round's own model (`timing_report_test.mjs`: "each round
      keeps its own model when every attempt shares one result file"; red run
      printed `provider-last/model-last` for both rounds).
- [x] `attemptRoute` reads the stored provider/model from the attempt record;
      an attempt without them keeps today's file read. The write half already
      exists: the worker stores the settlement digest on `attempts[].result`
      (`supervisor-worker/launcher.mjs:400-412`, `follower.mjs` settlement), and
      the report ignored it. `timing_report_test.mjs` 16/16 in 0.73 s.

### G3 - Documentation and delivery

- [x] The skill's own references state both behaviours in a few lines
      (`references/follow-and-observability.md`, `references/scripts.md`).
- [x] Focused suites green with durations (`retry_policy_test.mjs` +
      `progress_stall_scheduled_retry_test.mjs` 28/28 in 0.07 s,
      `timing_report_test.mjs` 16/16 in 0.73 s, the provider-wait integration
      test 1.3 s), then the complete supervisor suite: `node --test
      test/*_test.mjs` 235/235 in 170.8 s.
- [x] Latest local `main` merged (already at its tip, `dded01ba`), tests rerun.
- [x] This file moved to `docs/plans/tasks/done/` with its `docs/llms.txt` line.
- [x] Branch pushed to `gitlab`; `REPORT.md` written outside the worktree.

## Acceptance Criteria

- [x] Given a task that waits more than three minutes for a usage window, when
      the monitor evaluates it, then exactly one `provider_wait` event is
      journaled and it carries the task, the provider, and `resumeAt` when the
      daemon stated one.
- [x] Given a wait of a few seconds, then no `provider_wait` event is journaled.
- [x] Given a second separate wait of the same task, then it gives its own
      event.
- [x] Given `watch` on the run, then the `provider_wait` record wakes it.
- [x] Given a task of two rounds on two providers sharing one `result.json`
      path, then the timing table shows each round's own provider/model.
- [x] Given an attempt record without stored provider/model, then the timing
      report behaves as it does today.

## Definition of Done

- [x] Every focused test above is red before the change and green after.
- [x] `node --test test/*_test.mjs` passes once at the end, with its duration.
- [x] The skill references are updated in the same change.
- [x] No supervisor, runtime, or landing queue was started, stopped, or
      signalled; no tracker write; no secret or environment dump.
- [x] Task file moved to `docs/plans/tasks/done/` and `docs/llms.txt` updated.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | 6982859f-48cb-4025-9821-1326b7d332bf/subq-savant-1.4-free (terminal) | 21.2 | 0.0 | - | route terminal-only |
| reviewer r1 [review-198-wait-event] | 411a17e1-393e-4c59-b1fa-88575db044ed/deepseek-v4.1-flash (terminal) | 10.7 | 0.0 | - | route terminal-only |

Estimate vs actual: time 120m vs 32.2m wall; lines 320 vs 716; weight 3 vs -; review rounds 1
