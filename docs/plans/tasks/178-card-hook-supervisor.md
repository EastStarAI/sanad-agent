---
title: "Supervisor card hook: task cards, role, attempt-start hook, running cards"
status: active
current_gate: G0
remaining: "G0-G5"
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

- [ ] Confirm `178-card-hook-supervisor.md` is free with `ruby scripts/ci/check_plan_numbers.rb`.
- [ ] Write and commit this task file.

### G1 - Spec fields

- [ ] `cards` (a positive integer or a list of them) and `role` are optional task fields, validated by the one spec owner: `cards` must hold positive integers (deduplicated, sorted), `role` must be one of the contract roles, and `role` is required when `cards` is set.
- [ ] A spec without either field validates exactly as before.
- [ ] `status` shows a task's cards and role (brief line and `--json`).

### G2 - Attempt-start hook

- [ ] `start --card-hook <command>` stores the command in the manifest as the run-level hook, and the worker keeps it across a restart (manifest fallback when the flag is absent).
- [ ] On every real attempt start (initial launch and a `continue` re-dispatch) of a task with cards, the worker calls the hook once with the contract arguments, asynchronously: never delaying or failing the launch.
- [ ] The hook call is bounded to 20 seconds with bounded output; on timeout the direct child is killed and its pipes are destroyed, so no inherited pipe can hold the worker.
- [ ] The hook's lines are journaled in one event; a spawn failure or timeout is recorded, never raised.
- [ ] `watch` stays quiet for success and unchanged lines; a failed line is one low-priority actionable line naming the card.
- [ ] Without a configured hook nothing runs and no event is written.

### G3 - Running cards

- [ ] The worker writes `<run>/running-cards.txt` itself (one number per line, atomic): the union of the cards of tasks that are running or queued to run, and a card leaves when no such task names it.
- [ ] `watch --running-cards` keeps reading that same file.

### G4 - Documentation

- [ ] The skill's task-spec and event references document `cards`, `role`, the hook command, its event, and the running-cards file.
- [ ] Supervisor `HELP` documents `--card-hook`.
- [ ] `sanad-orchestrator` section 2 no longer makes the coordinator set the start/review statuses by hand when the task names its card and a hook is configured; finishing still never moves or closes the card.
- [ ] Bundled-skills output regenerated.

### G5 - Verification and delivery

- [ ] Tests were written red first, then green: spec validation, hook arguments and parsing, timeout kill, journal event, watch quiet/actionable, running-cards content.
- [ ] The supervisor suite runs split into parallel parts; the doc and skill checks pass.
- [ ] Latest local `main` merged into the branch, focused tests rerun.
- [ ] Branch pushed to `gitlab`; `REPORT.md` written.

## Acceptance Criteria

- [ ] Given a task with `cards: 171` and `role: writer`, when its attempt starts, then the hook receives `--event started --task <id> --role writer --card 171` once and the card event is in the journal.
- [ ] Given a hook that hangs, when the attempt starts, then the task still launches, the hook is killed at the bound, and the worker keeps running.
- [ ] Given no `--card-hook`, when a task with cards runs, then no hook process starts and no card event is journaled.
- [ ] Given tasks running and queued with cards 3, 5 and 5, when the running set changes, then `running-cards.txt` holds each number once, sorted, and drops a card once no running or queued task names it.
- [ ] Given a hook line `card 5: failed offline`, when `watch` reads the journal, then exactly one actionable line names card 5; success and unchanged lines print nothing.
- [ ] No tracker name, status name, address, or token appears in repository text.

## Definition of Done

- [ ] Analyzer/checks: the supervisor suite, governance validation, plan numbers, the bundled-skills generator `--check` and its test, and `git diff --check`.
- [ ] Owning documentation and `HELP` updated in the same change.
- [ ] No attribution lines; branch pushed to `gitlab` only (local mode, no `gh`).

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---|---|---|---|

Estimate vs actual: time -; lines -; weight -; review rounds -
