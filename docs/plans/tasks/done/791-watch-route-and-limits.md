---
base_branch: main
merge_into: main
size: S
weight: 3
estimate_lines: 260
estimate_time: 45m
estimate_rationale: "S across one supervisor watch module, one test file, one fixture-prefix registration, and two skill docs; weight 3 by the bounded parallel limits read and its ordering/exit-code guarantees."
---

# 791 - Watch route and provider limits (card 470)

## Goal

Every `completed`, `failed`, `blocked`, and `provider_wait` watch event of a
`sanad` task also prints the route that really ran (model and provider) and the
provider's usage limits, in one short `ROUTE` line, without ever delaying,
reordering, or losing the event.

## Locked Decisions and Scope

1. **Inside the existing watch command.** The work lives in
   `.agents/skills/delegate-task-supervisor/scripts/supervisor-watch.mjs`; no new
   command and no wrapper script.
2. **Route source order.** The observed route wins (the `provider_wait` event
   fields, the session route on the task, `routeChange.toRoute`, the terminal
   result digest), else the task spec's `--provider` / `--model` arguments.
3. **Limits read.** `providers usage <instance-id> --json` runs through the
   task's own spec command (installed `sanad` or `fvm dart run
   <entry>/sanad_agent.dart` plus its gateway and Home pins), never a hardcoded
   path or a plain `sanad`. A notice line before the JSON on stdout or stderr is
   tolerated.
4. **One line per event.** `  ROUTE  <model> on <provider>  limits session
   <n>% weekly <n>% monthly <n>%`; a window at 80% or more also names its
   `reset_at`. The provider label is the display name from `sanad providers
   --json` when one exists, else the instance id's first 8 characters.
5. **Bounded and parallel.** At most one usage read per provider instance and
   batch, plus one provider-name read, all started in parallel with a 5 s bound.
   Unknown or late limits print `limits unknown` and never delay, reorder, or
   lose the event, nor change the exit code.
6. **`agy`.** A relay `agy` task prints its model and `limits unknown` without
   any call.
7. **Out of scope.** No runtime, no environment, no live supervisor run against
   `~/.sanad-delegate`, no push, no PR, no tracker.

## Gates

### G0 - Red tests first
- [x] `test/watch_route_limits_test.mjs` covers normal, notice line before the JSON, not supported, timeout, two tasks on one provider (one usage call), and agy with a fake `sanad` command; no real provider call.

### G1 - Implementation
- [x] `supervisor-watch.mjs` resolves the route, reads limits once per provider per batch in parallel, bounds each read at 5 s, and prints the `ROUTE` line without delaying or reordering events.

### G2 - Documentation and bundled skills
- [x] One or two sentences in `SKILL.md` and `references/follow-and-observability.md`.
- [x] Bundled skills regenerated and checked.

### G3 - Verification and delivery
- [x] Supervisor test suite passes with per-file durations recorded.
- [x] Landing checks pass: package guard tests and both plan/done-gate scripts.
- [x] Task plan moved to `docs/plans/tasks/done/`, `docs/llms.txt` updated, local commit, report written.

## Acceptance Criteria
- [x] A finished `sanad` task prints the executed model and provider with `limits session <n>% weekly <n>% monthly <n>%`.
- [x] A leading notice line before the JSON is ignored and a window at 80% or more names its reset time.
- [x] An unsupported usage response prints `limits unknown`.
- [x] A hanging usage read prints the event immediately, prints `limits unknown` within the 5 s bound, and keeps exit code 0.
- [x] Two tasks on one provider make one usage read and share one provider-name read.
- [x] An `agy` task prints its model and `limits unknown` with zero calls.

## Definition of Done
- [x] Tests first, then implementation, then docs, then the bundled skills check.
- [x] Supervisor test suite passes with durations recorded.
- [x] Landing checks pass.
- [x] Task archived in `done/`, `docs/llms.txt` updated, local commit only.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | 6982859f-48cb-4025-9821-1326b7d332bf/deepseek-v4.1-flash (terminal) | 25.5 | 0.0 | - | route terminal-only |
| reviewer r1 [review-791-watch-route-and-limits] | 6982859f-48cb-4025-9821-1326b7d332bf/deepseek-v4.1-flash (terminal) | 12.8 | 0.0 | - | route terminal-only |

Estimate vs actual: time 45m vs 38.9m wall; lines 260 vs 742; weight 3 vs -; review rounds 1
