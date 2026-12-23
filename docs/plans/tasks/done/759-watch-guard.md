---
base_branch: main
merge_into: main
size: M
weight: 3
estimate_lines: 700
estimate_time: 60m
estimate_rationale: "M across one new presence module, small hooks in supervisor/watch, a full fake-clock test file, three skill references, and bundled skill regeneration; weight 3 by process-presence races, sleep handling, and multi-coordinator identity."
---

## Goal

Give the coordinator a second background command, `guard`, that ends with one clear line when no `watch` of the same coordinator has run for a continuous limit (default 10 minutes), so a session that forgot to restart its watcher is still woken.

## Locked Decisions and Scope

1. `guard` is one new supervisor command: `supervisor.mjs guard --cursor <file> [--absent-sec <n>] [--interval-sec <n>]` (`--run` is refused). It waits quietly, checks cheaply every few seconds, and on expiry prints exactly one line naming the absent duration, the action (start the watch and the guard again), and the waiting unread events and due reminders; it then exits 0. `--absent-sec` is the one user option (default 600); `--interval-sec` is the compressed-time diagnostic knob, mirroring `--progress-stall-ms`.
2. Coordinator identity is the resolved `--cursor` file, canonicalized through its nearest existing ancestor so a cursor that does not exist yet still matches later under a symlinked folder. Two cursors (two coordinators) never share presence, and a watch for another cursor never satisfies a guard.
3. Presence is a machine-local record under `<configRoot>/delegate-task-supervisor/presence/<sha256(identity)[:24]>/` (`watch.json`, `guard.json`, `notice.json`), written with `writeJsonAtomic` and heartbeats from the existing loops. A record is live only while its pid is alive and either its heartbeat is fresh or its recorded process start token (`ps -p <pid> -o lstart=` on POSIX) still matches; a killed process or a restart is therefore never mistaken for a live watch or guard, and a reused pid reads live only inside the 15 s fresh-heartbeat window until the start token rejects it. A stale record is replaced on the next start.
4. Sleep is not absence: the guard measures each loop gap and, when a gap exceeds the interval by a large threshold, restarts the absence count instead of charging suspended time. Waking after a long sleep therefore raises no alarm, and a still-running watch is seen as present again once it resumes.
5. A second guard for the same coordinator refuses to start while the first is live (clear message with its pid) and replaces only a stale record. Refusing is chosen over replacing because two guards would print duplicate alarm lines and race on the same record, while the stale case (restart) is already handled automatically.
6. Each watch start prints one short stderr line when no live guard exists for its identity, and only then; `notice.json` records the last notice and the last guard sighting, so the p1 shell loop that restarts `watch --once` every minute prints it once per guard-absence episode, not every minute. The line never enters the event stream, never ends the watch, and never changes its exit status. A watch started before the guard is fine.
7. Reuse `supervisor-core.mjs` (`fail`, `processIsAlive`, `writeJsonAtomic`, `sha256`, `formatDuration`, `secondsOption`, `sleepSync`), `supervisor-registry.mjs` (`configRoot`), `supervisor-reminders.mjs` (`dueReminders`), and `supervisor-test-clock.mjs` (`clockNowMs`). No daemon, OS scheduler, network, new dependency, or extra polling loop.
8. Skills: `delegate-task-supervisor` owns the command and its use (start both, start both again after either ends) in `SKILL.md`, `references/watch-and-events.md`, and `references/scripts.md`; `sanad-orchestrator` gets at most one sentence pointing to it. Regenerate bundled skills and verify `--check`.
9. Out of scope: push, PR, tracker, attribution lines, any live runtime or environment, and any change to the running supervisor, its run folder, or `~/.sanad-delegate` beyond the report.

## Gates

### G0 — Task plan
- [x] Confirm plan number 759 is free on `main`, every local/remote branch, and open PRs (checked: main, all local/remote branches, open PR titles/branches); write and commit `docs/plans/tasks/759-watch-guard.md`.

### G1 — Tests first
- [x] Add fake-clock tests in `.agents/skills/delegate-task-supervisor/test/guard_test.mjs`: silent over normal watch gaps; ends after the limit with one line and waiting counts; killed watch; killed guard; once-a-minute watch loop prints the no-guard line once; two coordinators stay independent; second guard refuses; sleep jump raises no false alarm; reused pid is not presence. (Round 1: 10/10 in `4828.339333ms`; round 2 adds the cursor-symlink identity, the five-second heartbeat throttle, the `--run` refusal, and a broken presence path: 14/14 in `6158.783792ms`.)

### G2 — Implementation
- [x] Add `scripts/supervisor-presence.mjs` (273 lines after round 2): identity, presence records and liveness, notice marker, sleep-aware absence loop, alarm line, and the `guard` CLI handler.
- [x] Hook watch presence heartbeat and the one-time no-guard notice into `scripts/supervisor-watch.mjs` without touching the event stream, exit codes, or the timeout contract; presence writes are best-effort so a broken presence path never stops the watch.
- [x] Register `guard` in `scripts/supervisor.mjs` (dispatch and help).
- [x] Round 2 review repairs: cursor-only guard identity with a `--run` refusal, best-effort presence writes, the journal reader shared from `supervisor-core.mjs`, a five-second heartbeat, and nearest-existing-ancestor identity canonicalization; the reviewer's `d9f73a8d2` guard-lock repair is kept.

### G3 — Skills and bundled output
- [x] Update `.agents/skills/delegate-task-supervisor/SKILL.md`, `references/watch-and-events.md`, and `references/scripts.md`.
- [x] Add one pointer sentence in `.agents/skills/sanad-orchestrator/SKILL.md` (§8 delegation mechanics; historical — now `SKILL.md` §1 and §5).
- [x] Regenerate bundled skills and verify `fvm dart run tool/generate_bundled_skills.dart --check`. (Valid: 8 skills, 78 files, `504b4b6f9de63b1e90cecb6249be8b0268676c3aaa2487b1a4fee48379b4d653`.)

### G4 — Verification and delivery
- [x] Run the focused `guard_test.mjs` (`14/14` in `6158.783792ms`, plus `reminders_test`+`supervisor_test` `90` pass in `319921.343833ms`) and the whole supervisor suite once at the end (`298` pass, `0` fail, `313952.747833ms`); record durations.
- [x] Merge the latest `main` into the branch: `56da4f987` (main `33f2e6514`) after round 1 and `adc9fd745` (main `3948775b5`) after round 2; `origin/main` was behind the real remote, so local `main` was the latest.
- [x] Run landing checks: `test/guards` of every changed package (`43` passed, `14790ms` run after an `82ms` admission wait), `LC_ALL=en_US.UTF-8 ruby scripts/ci/check_plan_numbers.rb`, `LC_ALL=en_US.UTF-8 ruby scripts/ci/check_done_gates.rb main`, and the bundled `--check` (`8` skills, `78` files, `504b4b6f…`); the ruby checks are re-run after the final commit.
- [x] Archive the task file to `docs/plans/tasks/done/759-watch-guard.md` (`9e011b374`), update `docs/llms.txt`, and write `REPORT.md`; the round 2 repairs and regenerated bundled output are committed with it.

## Acceptance Criteria

- [x] While a watch of the same coordinator runs, the guard stays silent; a gap between two watches shorter than the limit is tolerated, including the once-a-minute restart loop of the real caller.
- [x] With no watch for a continuous limit, the guard prints exactly one line with the duration, the instruction to start the watch and the guard again, and the unread-event and due-reminder counts, then exits.
- [x] A killed watch, a killed guard, a reused pid, and a restart never leave a live-looking presence record (a reused pid only inside the 15 s heartbeat window).
- [x] A long clock jump (sleep) does not raise an alarm, and absence after it counts only awake time.
- [x] Two coordinators (two cursors) never share presence, and a second guard for one coordinator refuses while the first is live.
- [x] The no-guard notice prints on watch start only when no guard is live, once per absence episode, on stderr, without ending the watch or becoming an event.
- [x] No daemon, OS scheduler, network, new dependency, or second polling loop is added.

## Definition of Done

- [x] All gates ticked and committed in order.
- [x] Focused tests, full supervisor suite, landing checks, and bundled-skill `--check` pass with durations recorded.
- [x] Owning skill documentation updated and regenerated bundled output committed.
- [x] Task file moved to `docs/plans/tasks/done/759-watch-guard.md`, `docs/llms.txt` updated, clean worktree, no push and no PR, `REPORT.md` written.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | 6982859f-48cb-4025-9821-1326b7d332bf/subq-savant-1.4-free (terminal) | 66.7 | 0.9 | provider limit or slowness, unclassified | cause retrying; route terminal-only; provider limit or slowness 0.3m; unclassified 0.7m |
| reviewer r1 [review-759-watch-guard] | 6982859f-48cb-4025-9821-1326b7d332bf/deepseek-v4.1-flash (terminal) | 7.3 | 0.0 | - | route terminal-only |
| reviewer r1 [review-759-watch-guard-r2] | 6982859f-48cb-4025-9821-1326b7d332bf/deepseek-v4.1-flash (terminal) | 1.1 | 0.0 | - | route terminal-only |

Estimate vs actual: time 60m vs 69.3m wall; lines 700 vs 1154; weight 3 vs -; review rounds 2
