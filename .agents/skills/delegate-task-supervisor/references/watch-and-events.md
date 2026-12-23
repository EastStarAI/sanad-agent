# Watcher Events and External Sources

Read this when you run `watch` with an external source, use a linger window, or need the per-event summary fields.

## External event source

**Card hook events.** The `card_hook` journal event is one attempt start's hook report: `cards`, `role`, `lines`, `failed`, `exitCode`, `timedOut`, and `error` when the hook could not run (plus `retryOutcome: 'succeeded' | 'given_up'` and `tries` on the final retry outcome). Success on the first try and unchanged lines are not actionable; each failed line is printed by `watch` as its own actionable entry naming the card, and a hook that cannot start, times out, or exits non-zero without a failed line prints one actionable line per named card with the short cause. A failed or timed-out hook retries in the background up to 3 times (5 s, 10 s, 20 s) with `unref()`'d timers; at most one hook runs at a time per card, and a newer move for the same card voids its older pending retry and omits overtaken cards from stale reports. Only the first failure (unchanged wording) and the final outcome (`card <n>: succeeded after <n> tries` or `card <n>: gave up after <n> tries (<cause>)`) are emitted, with nothing in between. Collected lines are capped at 400 characters and the report at 8 KiB. The run's `running-cards.txt` is written by the worker itself (one card number per line, atomic) as the union of the cards of tasks that are running or queued to run, and only when some task of the run declares a card; a run with no cards leaves any existing file untouched. `--running-cards` reads exactly that file.

**External event source.** `watch --external <command|file:path>` adds one generic source to the same stream (D38: the supervisor holds no tracker code). Each physical line is one event and its first `#<number>` is its card number; `file:<path>` reads an appended file instead of running a command. The coordinator writes the cards that are running work, one per line (`123` or `#123`), to the file given by `--running-cards`, and D49 orders the merge: level 1 at once (local action-needed events first, then external lines touching a running card), level 2 the other local events (`--all`), level 3 the remaining external lines, batched until a seat is free or local events are quiet and never held past ten minutes. A source that fails or exits prints one clear notice and is restarted with bounded exponential backoff; after the bound it stops and local events keep flowing. A file source resumes from the offset recorded in the cursor. In local mode no external source is configured (D42).

## A one-shot watcher is not a daemon

**A one-shot watcher is not a daemon.** `supervisor.mjs watch --once` prints the current batch and returns by design: everything journaled after it exits stays unread until it is invoked again. On 2026-11-09 (run13) that cost three `blocked` transitions and four `follow_lost` records, which sat unread for 17 minutes after the run had already stopped. For a coordinator that wants to be told, keep the watcher running with an additive linger window instead of re-invoking it by hand:

```bash
node "<skill-dir>/scripts/supervisor.mjs" watch \
  --run <run-directory> \
  --cursor <cursor-file> \
  --once --linger-sec 3600 \
  --summary-command "./scripts/sanad-dev inventory --no-size --no-pr --no-remote"
```

`--linger-sec <n>` keeps consuming for `n` seconds after the first batch and prints every later alerting transition as it arrives; with it set, `--timeout-sec` measures "no new actionable event for n seconds" from the last printed batch instead of from the start. Omitting the flag keeps the documented one-shot contract exactly. `--cursor` still advances only after a line is flushed, so a killed watcher replays rather than loses. The optional `--summary-command` above uses the cheap read-only inventory path (no disk scan, no pull-request lookup) to compute the worktree/orphan/test-environment segment once per event batch.

## One event, one compact summary

After each printed text event (and attached as `summary` on each `--json` entry), `watch` prints one short `summary` line built from cheap local reads only; a machine-local wrapper script that filtered events and ran these checks is retired. It reports seats `active/max` and `queued`, commits behind the locally known `origin/main` for the delegation CLI the supervisor spawns (`sanad --version` now prints its build `Commit:`; the build SHA is cached while the count is recomputed against the local ref each refresh), the running daemon resolved for the event's task Home and gateway endpoint (live `dev/runtime-launcher-*.json` lease only; `?` when no matching runtime can be identified), and the supervisor code, disk free from a single `statfsSync` call (omitted when the runtime exposes none; no subprocess), and every configured file cap. Two options feed the project-specific parts: `--summary-command <command>` runs one user-configured read-only command once per event batch and condenses its output (inventory-shaped text or JSON reduces to worktrees removable/keep/dirty, test environments, and orphans; any other text is condensed to its last line), and repeatable `--size-cap <path>:<bytes>` reports each file's size against its cap (`ok` or `OVER`). No network is used, no per-session CLI call is made, and no running-test-process count is attempted.

## Watch guard

A one-shot watcher wakes nobody once it has ended, so a coordinator keeps a `guard` beside its watch and starts both again when either ends. The guard is silent while a watch of the same coordinator runs, tolerates the normal gap between two watches (a caller loop that restarts `watch --once` every minute is continuous watching), and ends with exactly one line when no watch has run for a continuous limit:

```bash
node "<skill-dir>/scripts/supervisor.mjs" guard --cursor <same-cursor-file> [--absent-sec <n>]
```

- The line names the absent duration, the limit, the action (start the watch and the guard again), and the waiting work: unread events counted from the cursor against each run journal, and due reminders from the machine-local store. `--absent-sec` changes the limit (default 600); `--interval-sec` is the compressed-time diagnostic for tests.
- Identity is the resolved `--cursor` file (the same file the watch uses), canonicalized through its nearest existing ancestor so a cursor that does not exist yet still matches later under a symlinked folder. Two coordinators never share presence, and a watch for another cursor never satisfies a guard.
- Presence lives outside any run at `<configRoot>/delegate-task-supervisor/presence/<identity-hash>/` as small JSON records with a pid, the process start token, and a five-second heartbeat. A killed process, a reused pid, and a restart are therefore never mistaken for a live watch or guard; a stale record is replaced on the next start, and a broken presence path never stops the watch itself.
- Waking after a long sleep raises no alarm: the guard restarts its absence count when one loop gap is far larger than the interval, so only awake time counts.
- A second guard for the same coordinator refuses while the first is live (it names the pid); replacing would only duplicate the alarm line and race on one record.
- Every watch start prints one short stderr line when no guard is live, and only then. It is not an event, does not end the watch, and does not change its exit status; a marker file makes it once per guard-absence episode, so a once-a-minute watcher loop prints it once, not every minute. A watch started before the guard is fine.

## Card reminders

Reminders are stored outside any run at `<configRoot>/delegate-task-supervisor/reminders.json` (beside `supervisor-seat.json` and `workspaces.json`), so they survive a supervisor restart and a new run. Manage them with three commands:

```bash
node "<skill-dir>/scripts/supervisor.mjs" remind --card <n> --at <duration|iso-with-zone> --text "<short text>" [--reason "<reason>"] [--json]
node "<skill-dir>/scripts/supervisor.mjs" reminders [--json]
node "<skill-dir>/scripts/supervisor.mjs" cancel-reminder --id <id> [--json]
```

- `--at` accepts a positive integer duration (`30s`, `45m`, `2h`, `3d`, `1w`) or an ISO-8601 timestamp with an explicit timezone (`Z`, `+02:00`, `-0500`). Naive timestamps without a timezone, zero or negative durations, and invalid calendar dates are refused.
- Setting a reminder again for the same card replaces the pending reminder and requires `--reason`, which is kept on the new pending record and shown by `reminders`.
- Due reminders are delivered through the existing `supervisor.mjs watch` loop on its existing 500 ms liveness tick (largest delay while `watch` is running: 500 ms; when a reminder passed while nothing was running, it arrives on the next `watch` start). Each reminder prints once as an actionable `reminder_due` entry containing the card number, text, and reason when present, alongside local actionable events (never held back as D49 level 3).
- Delivery never loses a reminder: `dueReminders` reads pending due records without modifying `reminders.json`, `watch` emits the batch and flushes stdout, and only after flush succeeds does `markRemindersDelivered` take the short-lived `wx` lockfile (`reminders.lock`) and mark exactly those ids `delivered` with `writeJsonAtomic`. Ordinary single-watch use delivers once; a crash or stdout failure before marking replays on the next watch instead of dropping. With two concurrent watches a repeat is acceptable and a loss is not; cancelled and replaced reminders never fire. A damaged or unreadable `reminders.json` never stops `watch`: it prints one clear non-repeating stderr line, leaves the file untouched, and keeps other events flowing. `watch-once.mjs` stays read-only and does not consume global reminders.

## Stale-state fallback

The synthetic `supervisor_stale` intervention is produced using filesystem events first and a one-second bounded liveness fallback, so callers cannot block forever on stale state.
