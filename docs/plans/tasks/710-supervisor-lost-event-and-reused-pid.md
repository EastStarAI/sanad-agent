---
base_branch: main
merge_into: main
size: S
weight: 3
estimate_lines: 120
estimate_time: 60m
estimate_rationale: "S by code: two small repairs in the watcher and the worker; weight 3 for two independent behaviors, two test files, and the bundled-skill regeneration."
---

# 710 - Supervisor lost event and reused pid (cards 253 and 280)

## Goal

A `watch` that prints an event in its final cycle exits as a normal success instead of declaring a timeout, a continued attempt prints its own result, and a finished task is never blocked, or signalled, by a pid the OS reused for another process.

## Locked decisions and scope

- Card 253: the timeout branch keeps exit 4 and the `watch timed out` line only when the final forced cycle printed nothing. A quiet timeout is unchanged. The external board label is not changed: the owner's correction says the label defect is the continued attempt's stale result.
- Card 280: one rule at one place. In `continueTask` (`scripts/supervisor-worker/requests.mjs`) a finished task's recorded pid is cleared, and only a child the worker still owns can refuse. The control CLI's pre-flight no longer refuses on a recorded pid because the worker repeats the check authoritatively; an old manifest with a stale pid therefore works.
- Card 280, round 2: one rule, "a process group belongs to one attempt". A group id is reusable once its last member exits, so a recorded group is an attempt's only while its oldest member began with that attempt's recorded start (two seconds tolerance, reusing card 197's take-over check). `groupBelongsToAttempt` in `scripts/supervisor-core.mjs` is the one check; `continueTask` refuses while it holds (naming the group, `pgid`, and attempt) and clears `pgid` on the queued transition, and the forced-kill timers in `launcher.mjs` and `requests.mjs` capture (attempt, group, start) when armed and re-check them when they fire. A number that fails the check is foreign: no refusal and no signal. Handover reads the recorded manifest values, and shutdown signals only groups with a live owned child, so both already satisfy the rule.
- Signals: cancel, the forced kill, shutdown, handover, and take-over were audited. No path signals a terminal task's recorded pid or a later attempt's group; they target the owned child handle or the attempt that armed them.
- Excluded: the running supervisor and its run folder, and any unrelated tracker behavior.

## Gates

### G1 - Card 253: the last event is not a timeout, and an attempt prints its own result

- [x] In `scripts/supervisor-watch.mjs`'s timeout branch, exit 0 with no timeout text when the final forced cycle printed an event; a quiet timeout keeps exit 4 and its message.
- [x] In `continueTask`, clear the previous attempt's visible `result`/`laterResult`; they remain in `attempts`.
- [x] One incident-regression test (`2026-12-22/card-253-last-attempt`) covers both: a held external line flushed by the final cycle prints once with exit 0, and the completed attempt after a cancelled one prints `result completed`. Red-first evidence captured for both halves.

### G2 - Card 280: a reused pid never blocks a round and never gets a signal

- [x] In `continueTask`, refuse only while `ctx.children` still owns the task's worker; otherwise clear the recorded pid. Remove the control CLI's recorded-pid pre-flight so an old manifest is not refused before the worker can clear it.
- [x] One incident-regression test (`2026-12-22/card-280-reused-pid`) hands a finished task's number to the test process, hands the run over, and proves the new round starts, the manifest drops that number, and the other process is untouched.

### G3 - Round 2: a group that outlives its attempt never leaks into the next one

- [x] `continue` is refused, with the group and `pgid` named, while a member of the finished attempt's group traces back to that attempt's start; a foreign or reused number is refused neither here nor by a signal.
- [x] Two tests in `test/supervisor_test.mjs` cover it: `continue is refused while the finished attempt still owns a verifiable group member`, and `the forced-kill timer of an old attempt never signals the next attempt`. Both failed on the unfixed tree and pass after.

## Acceptance Criteria

- [x] A last-cycle event exits 0 with no `watch timed out`; a quiet timeout still exits 4.
- [x] A completed attempt after a cancelled one prints `result completed`, never `result cancelled`.
- [x] A finished task whose recorded pid belongs to another process is continued successfully, while a worker of the task that is really alive is still refused.
- [x] The unrelated process receives no signal.
- [x] A wrapper that exits while its group lives refuses `continue` while the group is verifiable, and an old attempt's forced-kill timer leaves the continued attempt running.

## Definition of Done

- [x] Changed test files run once, independent files concurrently, with their durations recorded.
- [x] `test/guards` of every changed package, plus `check_plan_numbers.rb` and `check_done_gates.rb main`, pass.
- [x] Bundled skills regenerated in `agent/`.
- [x] Three local commits (two in round 1, one in round 2), no push, no attribution lines.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---|---|---|---|

Estimate vs actual: time -; lines -; weight -; review rounds -
