---
base_branch: main
merge_into: main
size: M
weight: 5
estimate_lines: 220
estimate_time: 60m
estimate_rationale: "M across events, summary, watch loop, 791 cleanup, three legacy test isolations, and skill docs; weight 5 by the cursor-persisted 10m reminder across restarts and suite verification."
---

# 793 - Watch shows a stopped task as stopped (card 474)

## Goal

The `watch` `now:` line lists only working tasks under `running:` with a matching seat count, puts stopped tasks waiting for the coordinator first with their reason and duration, and reminds the coordinator every 10 minutes until the task is continued, cancelled, or the run is closed.

## Locked Decisions and Scope

1. **Stopped states.** `STOPPED_STATUSES` in `supervisor-events.mjs` owns the non-terminal states where nothing works and the task waits for the coordinator (`blocked`, `needs_input`, `needs_permission`); `ACTIONABLE_STATUSES` reuses it.
2. **`now:` line.** `formatNowLine` puts `STOPPED, needs you: <task> (<reason>, <duration>)` first when any stopped task exists, excludes stopped tasks from `running:`, and reports `seats <runningCount>/<max>` matching the names shown.
3. **10-minute reminder.** Inside the existing `supervisor-watch.mjs` cycle (no new process, no new option), an untouched stopped task emits a `stopped_reminder` event every 10 minutes and ends `watch --once` like any other event. Last-reminded state persists in `cursor.stopped` after stdout flushes so restarts do not repeat at once, and reminders stop when the task is continued, cancelled, or the run is closed.
4. **Review 791 follow-ups.** Remove the speculative lines named by `review-791-watch-route-and-limits/review.md` from `supervisor-watch.mjs` (`remaining_percent` fallback, stderr JSON search, `providerName`/`provider_name`/`modelId`/`model_id`/`provider_instance_id` aliases, awaited stdout write wrapper) and isolate watch spawns in `card_hook_test.mjs`, `external_source_test.mjs`, and `progress_stall_scheduled_retry_test.mjs` from the live `watch.json`.
5. **Docs and bundle.** Update `SKILL.md` and `references/watch-and-events.md` (and `references/scripts.md` if needed), regenerate bundled skills, and verify with `--check`.
6. **Out of scope.** No runtime, no environment, no live run/cursor/`watch.json` read or write, no push, no PR, no tracker.

## Gates

### G0 - Red tests first
- [x] `summary_test.mjs` covers `formatNowLine` with `blocked`, `needs_input`, `needs_permission`, stale `manifest.active`, only-stopped, and no-stopped cases.
- [x] `watch_grouped_test.mjs` covers the 10-minute reminder with fake clock, `watch --once` exit, restart persistence without immediate repeat, and stop on continue, cancel, and run close.
- [x] `card_hook_test.mjs`, `external_source_test.mjs`, and `progress_stall_scheduled_retry_test.mjs` isolate their `watch` spawns from the live `watch.json`.

### G1 - Implementation and 791 cleanup
- [x] `STOPPED_STATUSES` extracted in `supervisor-events.mjs`.
- [x] `formatNowLine` updated in `supervisor-summary.mjs`.
- [x] `stopped_reminder` loop and cursor persistence added in `supervisor-watch.mjs`.
- [x] Speculative lines from 791 review removed from `supervisor-watch.mjs`.

### G2 - Documentation and bundled skills
- [x] `SKILL.md` and `references/watch-and-events.md` describe the stopped part of `now:`, the 10-minute reminder, and what to do (continue, or cancel and dispatch again).
- [x] Bundled skills regenerated and checked.

### G3 - Verification and delivery
- [x] Affected tests pass in parallel with durations recorded, and the full supervisor suite passes once with `TMPDIR=/Volumes/Storage/development/.tmp-tests` (one 300ms progress-stall contention flake in `supervisor_test.mjs:3461` verified green in isolation).
- [x] Landing checks pass: `agent` `test/guards`, `check_plan_numbers.rb`, and `check_done_gates.rb main`.
- [x] Task plan moved to `docs/plans/tasks/done/`, `docs/llms.txt` updated, local commit created, and `REPORT.md` written.

## Acceptance Criteria
- [x] A stopped task (`blocked`, `needs_input`, `needs_permission`) never appears in `running:` and is not counted in `seats`.
- [x] `STOPPED, needs you: <task> (<reason>, <duration>)` appears first in `now:` when any stopped task exists.
- [x] An untouched stopped task emits `stopped_reminder` again after 10 minutes (fake clock), ending `watch --once` with exit 0.
- [x] Restarting `watch` after a reminder does not repeat it immediately.
- [x] Continuing, cancelling, or closing stops further reminders.
- [x] The three legacy test files never inherit the live `watch.json`.

## Definition of Done
- [x] Tests first, then implementation, then docs, then bundled skills regeneration/check.
- [x] Affected and full supervisor tests pass.
- [x] Landing checks pass.
- [x] Plan archived in `done/`, `docs/llms.txt` updated, local commit only.

## Review repair
- `now:` and reminders share one stopped-task classifier: held tasks require enqueue, a failed prerequisite needs resolution, and scheduled retries do not require action. A stopped reminder cannot defer owner comments. Cursor cleanup covers closed and completed runs even with an old blocked task.
- A continued session without route flags fills missing route fields from the event's validated `result-file`, then reads usage through the existing bounded provider lookup.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | gemini-helium-high (terminal) | 12.7 | 0.0 | - | route terminal-only |
| reviewer r1 [review-793-watch-blocked-task] | 72a58d55-61e8-427d-b780-bb1a6d9fbf11/gpt-6.2-sol (terminal) | 9.0 | 0.0 | - | route terminal-only |

Estimate vs actual: time 60m vs 22m wall; lines 220 vs 617; weight 5 vs -; review rounds 1
