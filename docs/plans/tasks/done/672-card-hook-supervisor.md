---
title: "Supervisor card hook: task cards, role, attempt-start hook, running cards"
status: done
current_gate: G5
remaining: "none"
base_branch: main
merge_into: main
size: L
weight: 5
estimate_lines: 420
estimate_time: 2h
estimate_rationale: "L by supervisor modules touched (spec, context, launcher, watch, views, HELP) plus a new card owner; weight 5 by the joint hook contract, the async bounded child, and the running-cards file."
---

# 178 - Supervisor card hook: task cards, role, attempt-start hook, running cards

## Goal

A delegated task that names its tracker card moves that card by itself: the
supervisor runs one machine-configured card hook at every real attempt start,
records its lines, keeps the run's running-card file current, and stays fully
generic - it knows no tracker, no status name, and no address.

## Locked decisions and scope

Owner decisions (2026-12-22):

- The card number is written once in the task spec; starting work moves the
  card; finishing never moves or closes it (closure stays the coordinator's
  decision after verification).
- An unreachable tracker never stops delegation and shows one line.
- The supervisor stays generic: no tracker name, status name, or address in the
  repository. Without a configured hook nothing happens.

Joint contract (cards 170 and 171; neither side changes it alone; both sides
test against a fake that honours it):

- The supervisor runs
  `<card hook command> --event started --task <task-id> --role <role> --card <n> [--card <n> ...]`
  without a shell.
- Roles: `study`, `critic`, `writer`, `reviewer`, `tester`, `browser`,
  `issue-writer`, `merge`, `ops`.
- The hook prints exactly one line per card:
  `card <n>: <old> -> <new>`, `card <n>: unchanged <reason>`, or
  `card <n>: failed <reason>`; it exits 0 when no card failed and 1 otherwise,
  and finishes within 20 seconds.
- The hook, not the supervisor, decides which status a role means.

Scope: the supervisor half only (this repository). The tracker tool half is
card 170 in its own repository; no tracker product, status, or endpoint is
named here.

## Gates

### G0 - Task record

- [x] Confirm `672-card-hook-supervisor.md` is free with `ruby scripts/ci/check_plan_numbers.rb`.
- [x] Write and commit this task file.

### G1 - Spec fields

- [x] `cards` (a positive integer or a list of them) and `role` are optional task fields, validated by the one spec owner: `cards` must hold positive integers (deduplicated, sorted), `role` must be one of the contract roles, and `role` is required when `cards` is set.
- [x] A spec without either field validates exactly as before.
- [x] `status` shows a task's cards and role (brief line and `--json`).

### G2 - Attempt-start hook

- [x] `start --card-hook <command>` stores the command in the manifest as the run-level hook, and the worker keeps it across a restart (manifest fallback when the flag is absent).
- [x] On every real attempt start (initial launch and a `continue` re-dispatch) of a task with cards, the worker calls the hook once with the contract arguments, asynchronously: never delaying or failing the launch.
- [x] The hook call is bounded to 20 seconds with bounded output; on timeout the direct child is killed and its pipes are destroyed, so no inherited pipe can hold the worker.
- [x] The hook's lines are journaled in one event; a spawn failure or timeout is recorded, never raised.
- [x] `watch` stays quiet for success and unchanged lines; a failed line is one low-priority actionable line naming the card.
- [x] Without a configured hook nothing runs and no event is written.
- Red run (rework, 2026-12-22): `node --test test/card_hook_test.mjs` failed 7 of 17 tests in 5.27 s (5266 ms) before the fixes, including the splitter, bounded-output, spawn-failure and watch-failure cases.

### G3 - Running cards

- [x] The worker writes `<run>/running-cards.txt` itself (one number per line, atomic): the union of the cards of tasks that are running or queued to run, and a card leaves when no such task names it.
- [x] `watch --running-cards` keeps reading that same file.
- Red run (rework, 2026-12-22): the same 5.27 s red run (5266 ms, 7 of 17 failing) failed the running-card union, `reconcileRun`, and no-card worker tests.

### G4 - Documentation

- [x] The skill's task-spec and event references document `cards`, `role`, the hook command, its event, and the running-cards file.
- [x] Supervisor `HELP` documents `--card-hook`.
- [x] `sanad-orchestrator` section 2 no longer makes the coordinator set the start/review statuses by hand when the task names its card and a hook is configured; finishing still never moves or closes the card.
- [x] Bundled-skills output regenerated.

### G5 - Verification and delivery

- [x] Tests were written red first, then green: spec validation, hook arguments and parsing, timeout kill, journal event, watch quiet/actionable, running-cards content.
- [x] The supervisor suite runs split into parallel parts; the doc and skill checks pass.
- [x] Latest local `main` merged into the branch, focused tests rerun.
- [x] Branch pushed to `gitlab`; `REPORT.md` written.
- Rework (review 2026-12-22): run tests close their run from `t.after`; the four leaked test workers named in the review were verified as `__worker` processes of test-TMPDIR runs and stopped.

## Acceptance Criteria

- [x] Given a task with `cards: 171` and `role: writer`, when its attempt starts, then the hook receives `--event started --task <id> --role writer --card 171` once and the card event is in the journal.
- [x] Given a hook that hangs, when the attempt starts, then the task still launches, the hook is killed at the bound, and the worker keeps running.
- [x] Given no `--card-hook`, when a task with cards runs, then no hook process starts and no card event is journaled.
- [x] Given tasks running and queued with cards 3, 5 and 5, when the running set changes, then `running-cards.txt` holds each number once, sorted, and drops a card once no running or queued task names it.
- [x] Given a hook line `card 5: failed offline`, when `watch` reads the journal, then exactly one actionable line names card 5; success and unchanged lines print nothing.
- [x] No tracker name, status name, address, or token appears in repository text.

## Definition of Done

- [x] Analyzer/checks: the supervisor suite, governance validation, plan numbers, the bundled-skills generator `--check` and its test, and `git diff --check`.
- [x] Owning documentation and `HELP` updated in the same change.
- [x] No attribution lines; branch pushed to `gitlab` only (local mode, no `gh`).

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---|---|---|---|
| writer | subq-savant-1.4-free | 24.1 | 13.5 | rework round | first attempt |
| writer | deepseek-v4.1-flash | 7.9 | 0 | - | rework; the old CLI build switched the route |
| reviewer | deepseek-v4.1-flash | 18.8 | 0 | - | 11.2 REQUEST-CHANGES, 7.6 APPROVE |

Estimate vs actual: time 2h vs 51m; lines 420 vs 1347 (tests, docs and bundled skills included); weight 5 vs 5; review rounds 2
