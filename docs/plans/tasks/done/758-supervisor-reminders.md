---
base_branch: main
merge_into: main
size: S
weight: 2
estimate_lines: 180
estimate_time: 25m
estimate_rationale: "S across one cohesive reminder module, minimal hooks in supervisor/events/watch, focused fake-clock tests, skill updates, and bundled skill regeneration; weight 2 by exactly-once locking and timezone/duration parsing edge cases."
---

## Goal

Add machine-local, persistent card reminders to the supervisor so a postponed card wakes the coordinator through the existing `watch` loop once at its due time (or on the next `watch` start after downtime), surviving restarts and new runs.

## Locked Decisions and Scope

1. Three supervisor commands:
   - `remind --card <n> --at <time> --text <text> [--reason <text>] [--json]` — sets a reminder at a positive duration (`s`, `m`, `h`, `d`, `w`) or an ISO-8601 timestamp with explicit timezone (`Z` or `±HH:MM` / `±HHMM`). Setting again for the same card replaces the pending reminder and requires a non-empty `--reason`, kept on the record and shown in the list.
   - `reminders [--json]` — lists pending reminders sorted by due time (including `id`, `card`, `dueAt`, `text`, and `reason` when present).
   - `cancel-reminder --id <id> [--json]` — cancels a pending reminder by id; refuses unknown, already delivered, replaced, or cancelled ids clearly.
2. Store reminders outside any run directory at `join(configRoot(), 'delegate-task-supervisor', 'reminders.json')`, matching `supervisor-seat.json` and `workspaces.json`, using `writeJsonAtomic` and a short-lived `wx` lockfile (`reminders.lock`) for read-modify-write mutual exclusion.
3. Deliver due reminders through the existing `supervisor-watch.mjs` cycle on its existing 500 ms liveness tick (largest delay while `watch` is running: 500 ms; when overdue after downtime, delivered immediately on the next `watch` start). No daemon, OS scheduler, new dependency, new process, or second polling loop.
4. Never-lost delivery: `dueReminders` reads pending due records without mutating `reminders.json`, `supervisor-watch.mjs` emits the batch and flushes stdout, and only after flush succeeds does `markRemindersDelivered` lock `reminders.lock` and mark exactly those ids `delivered` via `writeJsonAtomic`. Ordinary single-watch use delivers once; a crash or stdout failure before marking replays instead of dropping. With two watches at the same moment a repeat is acceptable, a loss is not. Cancelled and replaced reminders never fire. A damaged or unreadable `reminders.json` never stops `watch`: it prints one non-repeating clean line, leaves the file untouched, and keeps other events flowing.
5. `supervisor-events.mjs` adds `reminder_due` to `ACTIONABLE_KINDS` and `WATCH_STATUSES`. `supervisor-views.mjs` is untouched (does not grow).
6. `watch-once.mjs` stays read-only and single-run; reminder delivery belongs to `supervisor-watch.mjs` so a read-only run query cannot mutate global reminder state.
7. Reuse `supervisor-core.mjs` (`fail`, `writeJsonAtomic`, `processIsAlive`, `sleepSync`), `supervisor-registry.mjs` (`configRoot`), `supervisor-external.mjs` (`normalizeCardNumber`), `supervisor-events.mjs` (`WATCH_EVENT_VERSION`), and `supervisor-test-clock.mjs` (`clockNowMs`).
8. Skills:
   - `sanad-orchestrator` §2 "Waits": add one generic sentence requiring a reminder for time/measurement waits and action or reschedule with a written reason when it fires (no command detail, no product/person name).
   - `sanad-planner` where `Component` is described: add one generic sentence that cards changing workflow skills or tools take the `workflow` component (no product/person name).
   - `delegate-task-supervisor` `SKILL.md`, `references/watch-and-events.md`, and `references/scripts.md`: document the three commands, storage, replace-with-reason, delivery path, 500 ms max delay, and `scripts/supervisor-reminders.mjs`.
   - Regenerate bundled skills (`cd agent && fvm dart run tool/generate_bundled_skills.dart`) and verify `--check`.
9. Out of scope: push, PR, tracker updates, live runtimes, attribution lines, `supervisor-views.mjs`, touching the running supervisor or `~/.sanad-delegate`.

## Gates

### G0 — Task plan
- [x] Confirm plan number 758 is free on `main`, local/remote branches, and open PRs; write and commit `docs/plans/tasks/758-supervisor-reminders.md`.

### G1 — Tests first
- [x] Add focused fake-clock tests in `.agents/skills/delegate-task-supervisor/test/reminders_test.mjs` covering: due on time; survives restart and new run; late delivery after downtime; normal single delivery and restart after flush; failure before flush keeps pending and replays; concurrent watches lose none (repeat acceptable); replace requires reason and replaces old pending reminder (reason kept in list); cancel prevents delivery and refuses non-pending ids; bad time/duration/naive timestamp/invalid calendar date refused; damaged/unreadable store does not stop watch, repeats no error line, leaves file untouched, and still delivers other events; non-vacuous D49 level-3 assertion. (11/11 pass in `7260.9345ms`.)

### G2 — Implementation
- [x] Add `.agents/skills/delegate-task-supervisor/scripts/supervisor-reminders.mjs` (trimmed lock/CLI helpers: 377 -> 288 lines; read-only `dueReminders` and lock-guarded `markRemindersDelivered`).
- [x] Register `reminder_due` in `.agents/skills/delegate-task-supervisor/scripts/supervisor-events.mjs`.
- [x] Read, emit, flush, and only then mark due reminders in `.agents/skills/delegate-task-supervisor/scripts/supervisor-watch.mjs`; report damaged/unreadable store once per watch without stopping other events.
- [x] Wire `remind`, `reminders`, and `cancel-reminder` commands and help text in `.agents/skills/delegate-task-supervisor/scripts/supervisor.mjs`.

### G3 — Skills and bundled output
- [x] Update `.agents/skills/sanad-orchestrator/SKILL.md` §2 "Waits" (one sentence).
- [x] Update `.agents/skills/sanad-planner/SKILL.md` Component description (one sentence).
- [x] Update `.agents/skills/delegate-task-supervisor/SKILL.md`, `references/watch-and-events.md`, and `references/scripts.md`.
- [x] Regenerate bundled skills and verify `fvm dart run tool/generate_bundled_skills.dart --check`. (Valid: 8 skills, 77 files, `5f16542566ebd010038d8d965f747d6dabcb37667475959e69660624334ce172`.)

### G4 — Verification and delivery
- [x] Run focused test file (`reminders_test.mjs`, 11/11 in `7260.9345ms`) and then the full supervisor suite (`node --test test/*_test.mjs`, 284/284 in `242212.371542ms`).
- [x] Confirm `main` (`8b8545852`, which already includes `fix/373-card-hook-retry`) is an ancestor of `HEAD`.
- [x] Run landing checks: agent guards (`43/43`, `duration=16095ms`), `LC_ALL=en_US.UTF-8 ruby scripts/ci/check_plan_numbers.rb` (exit 0), and `LC_ALL=en_US.UTF-8 ruby scripts/ci/check_done_gates.rb main` (exit 0).
- [x] Archive task file to `docs/plans/tasks/done/758-supervisor-reminders.md`, update `docs/llms.txt`, commit, and write `REPORT.md`.

## Acceptance Criteria

- [x] Setting a reminder accepts a duration (`2h`, `3d`, etc.) or ISO-8601 timestamp with explicit timezone, rejects naive/invalid times with a clear message, and persists outside any run directory.
- [x] Setting a reminder again for the same card refuses without `--reason`, replaces the pending reminder with `--reason`, and `reminders` shows the new pending reminder with its reason.
- [x] A due reminder arrives through `supervisor.mjs watch` as one event line containing the card number and text, including after a supervisor restart, in a new run, or after downtime; a damaged or unreadable store never stops the watch or repeats an error on every tick. (Covered in `reminders_test.mjs`: damaged store emits 1 stderr line across multiple 500 ms ticks, keeps local event flowing, and leaves file untouched.)
- [x] Normal use delivers a reminder once; a failure/crash before flush keeps it pending and replays it; with two concurrent watches no reminder is lost (a repeat is acceptable); cancelled and replaced reminders never fire. (Covered in `reminders_test.mjs`: read-only `dueReminders`, selective `markRemindersDelivered`, simulated stdout flush failure keeps pending and replays once, concurrent watches deliver all 5 cards.)
- [x] `supervisor-views.mjs` is unchanged; no new daemon, OS scheduler, dependency, process, or polling loop is added.
- [x] Skill updates match the brief constraints and bundled skills pass `--check`.

## Definition of Done

- [x] All gates ticked and committed in order.
- [x] Focused tests, full supervisor suite, and landing checks pass with bounded output and recorded durations.
- [x] Task file moved to `docs/plans/tasks/done/758-supervisor-reminders.md` and `docs/llms.txt` updated.
- [x] Clean worktree with no push and no PR; `REPORT.md` written.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | gemini-helium-high (terminal) | 7.4 | 0.0 | - | route terminal-only |
| reviewer r1 [review-758-supervisor-reminders] | 6982859f-48cb-4025-9821-1326b7d332bf/deepseek-v4.1-flash (terminal) | 4.8 | 0.0 | - | route terminal-only |
| writer | gemini-helium-high (terminal) | 7.0 | 0.0 | - | route terminal-only |
| reviewer r1 [review-758-supervisor-reminders-r2] | 6982859f-48cb-4025-9821-1326b7d332bf/deepseek-v4.1-flash (terminal) | 2.6 | 0.0 | - | route terminal-only |

Estimate vs actual: time 25m vs 22.6m wall; lines 180 vs 1020; weight 2 vs -; review rounds 2
