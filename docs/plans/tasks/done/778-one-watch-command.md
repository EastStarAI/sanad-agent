---
base_branch: main
merge_into: main
size: M
weight: 5
estimate_lines: 900
estimate_time: 90m
estimate_rationale: "M across four supervisor modules, one config module, a grouped-output test file, SKILL.md plus one reference, and bundled skill regeneration; weight 5 by the timeout race, the post-print acknowledgement, and command hooks whose failure must not turn into a repeated event."
---

## Goal

Replace the coordinator's private wrapper scripts with one command, `supervisor.mjs watch`, that reads one machine-local config file, blocks until something happens, and prints a complete, grouped report; `guard` reads its cursor from the same file.

## Locked Decisions and Scope

1. **Config location and shape.** `<configRoot>/delegate-task-supervisor/watch.json` (`configRoot` is the existing `XDG_CONFIG_HOME` / `~/.config` on POSIX, `APPDATA` on Windows). Version `delegate-watch-config.v1`. Keys: `run` (string or array of absolute run directories; default the live run of `supervisor-seat.json`), `cursor` (absolute file; default `<first run>/coordinator.cursor`), `external` (string or array of `command` / `file:<path>` sources), `runningCards` (absolute file; default `<first run>/running-cards.txt`), `idleMin` (number, default 30), and the optional command hooks `health`, `after`, `work`. No tracker product, path, or card system is named in repository text.
2. **Explicit options win.** `--run`, `--cursor`, `--external` (now repeatable), `--running-cards`, and `--idle-min` override the matching config value; the config only fills what the caller omitted. Without a config or an option, the existing errors stay.
3. **One blocking watch.** With no options, `watch` runs continuously (no `--once`, no `--timeout-sec`): there is no caller loop and no caller timeout. An event that arrives in the same cycle as an internal timeout is printed and the run does not report a timeout (exit 0 when something printed, 4 only when nothing did). Events are acknowledged (cursor and external file offset) only after their line is flushed, as today.
4. **Grouped output (text mode, when a config is loaded).** One header per batch, `EVENTS <n>  <task ids and external item ids>`, then every event complete (external comments are never cut), then for a terminal task its verdict line, every merge-blocking line, and the report path (`review.md`, `REPORT.md`, `REVIEW.md` or `finalMessage`, read from the task's own output directory: `--out-dir`, then `--execution-root`, then the brief directory), then a failed card hook prefixed `!!! `, then exactly one `now:` line (seats, queued, running tasks with elapsed time, and `behind` only when a code path is actually behind). `--json` keeps its entry stream unchanged and adds the new fields.
5. **Hooks are generic commands.** `health` runs once per quiet minute (no event and no health run in the last 60 s, measured with the test-clock seam); three consecutive non-zero exits become one `HEALTH` event carrying the hook's full output, and the failure is not repeated until the hook succeeds and fails three times again. `after` runs once after each printed event batch; identical consecutive failures print once. A hook is bounded by a timeout and output cap.
6. **Idle alert (card 438).** When no task event has arrived for `idleMin` (default 30), the optional `work` hook runs on the quiet-minute tick; its non-empty output is printed as one `WORK` event only when it differs from the last answer, and never repeats an unchanged answer.
7. **Guard.** `guard` with no options takes its cursor from the same config (`cursor`, or the seat run's `coordinator.cursor`); `--cursor` still wins and remains required when neither exists.
8. **One watch path.** Extend `supervisor-watch.mjs`, `supervisor-external.mjs`, and `supervisor-summary.mjs`; `supervisor-watch-config.mjs` only resolves and validates the config (no watching). The external source list feeds the existing D49 merge, and the new watch reads the run directory written by the running older supervisor (no new required manifest field).
9. **Out of scope.** Push, PR, tracker access, attribution lines, any start of a runtime/environment/app, and any write to `~/.sanad-delegate`, the live run, its cursor, or the owner's processes. Tests set a temporary `XDG_CONFIG_HOME`/`APPDATA` and never touch the live machine state.

## Gates

### G0 - Task plan
- [x] Confirm plan number 778 is free; write and commit `docs/plans/tasks/778-one-watch-command.md`.

### G1 - Red tests first
- [x] `test/watch_grouped_test.mjs`: eight external comments in one batch are all printed in full and counted (`EVENTS 8`); a held external event plus a timeout prints the event and exits 0; a finished review prints its verdict, its blocking lines, and its report path; the idle alert prints once and again only when the work answer changes; health failure prints once after three failures; explicit options beat the config; `guard` starts from the config cursor.
- [x] Watch each test fail for the missing behavior (red: 6 failed, the timeout race already passed as a regression guard), then implement (`7/7` in `7461.088ms`).

### G2 - Implementation
- [x] `supervisor-watch-config.mjs` (163 lines): config load/validate, seat default only when a config exists, CLI precedence, guard cursor.
- [x] `supervisor-external.mjs`: multiple sources, per-source cursor slots, stable item ids, shared batch decision.
- [x] `supervisor-watch.mjs`: continuous grouped mode, headers and details, hook scheduling, idle alert, post-print acknowledgement unchanged.
- [x] `supervisor-summary.mjs`: the one `now:` line with version noise only when behind.
- [x] `supervisor.mjs`: repeatable `--external`, `--idle-min`, help text.

### G3 - Skill documentation and bundled output
- [x] Replace the watch and watch/guard pair sections in `SKILL.md` (no append) and update `references/watch-and-events.md` and `references/scripts.md`.
- [x] Regenerate bundled skills and verify `fvm dart run tool/generate_bundled_skills.dart --check` (`8` skills, `83` files, `a7db6e98…`).

### G4 - Verification and delivery
- [x] Run the whole skill test directory in bounded parts and record each duration: `75/75` in `11406.173334ms` (watch, external, summary, guard, reminders, card hook), `79/79` in `147670.403708ms` (supervisor), `151/151` in `33341.983875ms` (incident regression, bootstrap, claude, follow, handover, process guard, progress stall, retry, role skills, single instance, stall policy, start-after, timing): 305 pass, 0 fail.
- [x] Landing checks from the root: `LC_ALL=en_US.UTF-8 ruby scripts/ci/check_plan_numbers.rb` (exit 0) and `LC_ALL=en_US.UTF-8 ruby scripts/ci/check_done_gates.rb main` (exit 0 after the archive commit).
- [x] Archive the task file under `docs/plans/tasks/done/`, add its `docs/llms.txt` line, and commit locally (no push, no PR, no attribution lines).
- Not written in round 1: no round-1 `REPORT.md` exists; round 2 reports in its final message.

## Acceptance Criteria

- [x] `supervisor.mjs watch` with no arguments loads the config, blocks, and prints one grouped batch per event with a complete external comment.
- [x] `EVENTS <n>` counts exactly the printed events and names their task and external item ids.
- [x] A terminal task's batch shows the verdict line, every merge-blocking line, and the full report path from its own output directory.
- [x] An event in the timeout cycle is never dropped, and the process does not claim a timeout when it printed one.
- [x] Cursor and external offset advance only after the line is flushed.
- [x] `health` fails three times -> one event; unchanged failures never repeat. `after` runs once per batch. The idle `work` answer prints once per distinct answer.
- [x] `guard` with no options works from the config cursor; explicit options still win.
- [x] No tracker name, no live-state write from tests, no second watch implementation.

## Definition of Done

- [x] All gates ticked and committed in order.
- [x] Whole test directory passes with per-file durations recorded.
- [x] Both landing checks pass with `LC_ALL=en_US.UTF-8`.
- [x] Skill docs updated, bundled skills regenerated and checked.
- [x] Task archived in `done/`, `docs/llms.txt` updated, clean worktree, no push and no PR.
- Pending at landing: round-1 `REPORT.md` was not written; the coordinator fills the timing table below at landing.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | 411a17e1-393e-4c59-b1fa-88575db044ed/subq-savant-1.4-free (terminal) → 411a17e1-393e-4c59-b1fa-88575db044ed/subq-savant-1.4-free → 6982859f-48cb-4025-9821-1326b7d332bf/subq-savant-1.4-free | 61.6 | 23.7 | rework round, unclassified | attempt 1: 411a17e1-393e-4c59-b1fa-88575db044ed/subq-savant-1.4-free (terminal); attempt 2: 411a17e1-393e-4c59-b1fa-88575db044ed/subq-savant-1.4-free → 6982859f-48cb-4025-9821-1326b7d332bf/subq-savant-1.4-free; cause blocked; route terminal-only; cause blocked; rework round 0.1m; unclassified 23.6m |
| reviewer r1 [review-778-one-watch-command] | 72a58d55-61e8-427d-b780-bb1a6d9fbf11/gpt-6.2-sol (terminal) | 0.5 | 2.3 | provider limit or slowness | route terminal-only |
| reviewer r2 [review-778-one-watch-command] | a51b285d-c36d-403f-b7f1-9b8acdbd420f/gpt-6.2-sol (terminal) | 0.0 | 1.8 | provider limit or slowness, rework round | route changed from 72a58d55-61e8-427d-b780-bb1a6d9fbf11/gpt-6.2-sol to a51b285d-c36d-403f-b7f1-9b8acdbd420f/gpt-6.2-sol; route terminal-only; provider limit or slowness 1.7m; rework round 0.1m |
| reviewer r3 [review-778-one-watch-command] | 6982859f-48cb-4025-9821-1326b7d332bf/deepseek-v4.1-flash (terminal) | 11.5 | 0.1 | rework round | route changed from a51b285d-c36d-403f-b7f1-9b8acdbd420f/gpt-6.2-sol to 6982859f-48cb-4025-9821-1326b7d332bf/deepseek-v4.1-flash; route terminal-only |
| writer | gemini-helium-high (terminal) | 7.0 | 0.0 | - | route terminal-only |
| reviewer r1 [review-778-one-watch-command-r2] | 6982859f-48cb-4025-9821-1326b7d332bf/deepseek-v4.1-flash (terminal) | 4.3 | 0.0 | - | route terminal-only |

Estimate vs actual: time 90m vs 93m wall; lines 900 vs 1514; weight 5 vs -; review rounds 4
