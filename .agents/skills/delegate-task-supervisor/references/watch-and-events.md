# Watcher Events and External Sources

Read this when you run `watch` with an external source, use a linger window, or need the per-event summary fields.

## External event source

**Card hook events.** The `card_hook` journal event is one attempt start's hook report: `cards`, `role`, `lines`, `failed`, `exitCode`, `timedOut`, and `error` when the hook could not run (plus `retryOutcome: 'succeeded' | 'given_up'` and `tries` on the final retry outcome). Success on the first try and unchanged lines are not actionable; each failed line is printed by `watch` as its own actionable entry naming the card, and a hook that cannot start, times out, or exits non-zero without a failed line prints one actionable line per named card with the short cause. A failed or timed-out hook retries in the background up to 3 times (5 s, 10 s, 20 s) with `unref()`'d timers; at most one hook runs at a time per card, and a newer move for the same card voids its older pending retry and omits overtaken cards from stale reports. Only the first failure (unchanged wording) and the final outcome (`card <n>: succeeded after <n> tries` or `card <n>: gave up after <n> tries (<cause>)`) are emitted, with nothing in between. Collected lines are capped at 400 characters and the report at 8 KiB. The run's `running-cards.txt` is written by the worker itself (one card number per line, atomic) as the union of the cards of tasks that are running or queued to run, and only when some task of the run declares a card; a run with no cards leaves any existing file untouched. `--running-cards` reads exactly that file.

**External event source.** `watch --external <command|file:path>` adds one generic source to the same stream (D38: the supervisor holds no tracker code). Each physical line is one event and its first `#<number>` is its card number; `file:<path>` reads an appended file instead of running a command. The coordinator writes the cards that are running work, one per line (`123` or `#123`), to the file given by `--running-cards`, and D49 orders the merge: level 1 at once (local action-needed events first, then external lines touching a running card), level 2 the other local events (`--all`), level 3 the remaining external lines, batched until a seat is free or local events are quiet and never held past ten minutes. A source that fails or exits prints one clear notice and is restarted with bounded exponential backoff; after the bound it stops and local events keep flowing. A file source resumes from the offset recorded in the cursor and resets to 0 when truncated or replaced. In local mode no external source is configured (D42).

## One watch command

`supervisor.mjs watch` with no options reads the machine config
(`<configRoot>/delegate-task-supervisor/watch.json`) and blocks continuously:
the coordinator runs no caller loop and sets no caller timeout. The config
holds `run` (a string or array; default the live run of the per-user seat),
`cursor`, `external` (one or more `command` / `file:<path>` sources),
`runningCards`, `idleMin`, `gatherSec` (default `0`), and the optional command hooks `health`, `after`, and
`work`. Explicit options still win over the file. In that configured text mode a
batch prints `EVENTS <n>` with its task and external ids, every event complete
(an external comment is never cut), a finished task's verdict, merge-blocking
lines, and report path, a `!!!` failed card hook, and one closing `now:` line.

**Gathering a batch (`gatherSec`).** `gatherSec` (a JSON number from `0` to
`3600`, default `0`) batches events that arrive close together instead of waking
`watch --once` once per event. Before each cycle the watch makes a side-effect-free
look at the journals: an actionable task event after the cursor is not printed
yet, and the watch waits until that event's time plus `gatherSec`, then runs the
one ordinary cycle that prints everything that arrived in between as one batch
(one `EVENTS` header, one `now:` line, one `after` run). Gathering is best effort:
a task event appended after the journal look can print in the ordinary cycle
without opening a window. The wait consumes no events and advances no cursor.
The wait ends at once — and the cycle runs with `forceExternal` — when a line
stands in an external source or is already held by D49, so a person's comment
joins the same print. It also ends at once, without
`forceExternal`, when a queued health alert is waiting, or when a fresh manifest
look (read before the journal look) finds no task running, queued, or held in
any watched run (an unreadable manifest keeps waiting). A trigger other than a
task event (reminder, idle work, health, external line) prints as it always did
and opens no wait, `--once --timeout-sec` re-arms instead of cutting the wait
short, and an armed `--linger-sec` deadline caps any gather wait. With
`gatherSec` absent or `0`, the watch never makes the extra look. A crash between the
printed line and the cursor write is not exactly-once: the cursor advances only
after the flush, so that boundary replays the batch (at-least-once).

The hooks are the machine's own commands: `health` runs on every quiet minute
and three consecutive failures become one event (an unchanged failure never
repeats); `after` runs once after an event; `work` is asked when no task event
has arrived for `idleMin` and its lines print once per changed answer. Hook
alert state persists in the cursor, keyed to each hook command.

`--once` keeps the one-shot contract: it prints the current batch and returns,
so everything journaled after it exits stays unread until it is invoked again.
On 2026-11-09 (run13) that cost three `blocked` transitions and four
`follow_lost` records, which sat unread for 17 minutes after the run had already
stopped. `--linger-sec <n>` keeps consuming for n seconds after the first batch
instead, and `--timeout-sec <n>` still means "no new actionable event for n
seconds": an event printed in the timeout cycle is a success, never a timeout.

## One event, one compact summary

After each printed text event in an unconfigured invocation (and attached as
`summary` on each `--json` entry), `watch` prints one short `summary` line built
from cheap local reads only; a machine-local wrapper script that filtered
events and ran these checks is retired. In the configured grouped mode the
summary is one closing `now:` line per batch instead, and the version note
appears only when a code path is actually behind. `running:` and `seats`
count only working tasks (their number matches the names shown); tasks stopped
and waiting for the coordinator appear first as `STOPPED, needs you: <task>
(<reason>, <duration>)`. This includes `blocked`, `needs_input`, `needs_permission`,
`held` tasks that must be enqueued, and tasks queued behind an unmet prerequisite.
Scheduled automatic retries are not stopped. While a task stays stopped, `watch`
emits a `stopped_reminder` every 10 minutes, after owner comments in the same
batch. The event ends `watch --once`; `cursor.stopped` prevents immediate repeats
after restart and is pruned when the task moves on or the run ends. It reports seats
`active/max` and `queued`, commits behind the locally known `origin/main` for
the delegation CLI the supervisor spawns (`sanad --version` now prints its build
`Commit:`; the build SHA is cached while the count is recomputed against the
local ref each refresh), the running daemon resolved for the event's task Home
and gateway endpoint (live `dev/runtime-launcher-*.json` lease only; `?` when no
matching runtime can be identified), and the supervisor code, disk free from a
single `statfsSync` call (omitted when the runtime exposes none; no subprocess),
and every configured file cap. Two options feed the project-specific parts:
`--summary-command <command>` runs one user-configured read-only command once
per event batch and condenses its output (inventory-shaped text or JSON reduces
to worktrees removable/keep/dirty, test environments, and orphans; any other
text is condensed to its last line), and repeatable `--size-cap <path>:<bytes>`
reports each file's size against its cap (`ok` or `OVER`). No network is used, no
per-session CLI call is made, and no running-test-process count is attempted.

## Watch guard

A one-shot watcher wakes nobody once it has ended, so a coordinator keeps a
`guard` beside its watch and starts both again when either ends. With a watch
config the guard needs no options either: it takes the same cursor. It is
silent while a watch of the same coordinator runs, tolerates the normal gap
between two watches (a caller loop that restarts `watch --once` every minute is
continuous watching), and ends with exactly one line when no watch has run for a
continuous limit:

```bash
node "<skill-dir>/scripts/supervisor.mjs" guard [--cursor <file>] [--absent-sec <n>]
```

- The line names the absent duration, the limit, the action (start the watch and the guard again), and the waiting work: unread events counted from the cursor against each run journal, and due reminders from the machine-local store. `--absent-sec` changes the limit (default 600); `--interval-sec` is the compressed-time diagnostic for tests.
- Identity is the resolved cursor (option or config), canonicalized through its nearest existing ancestor so a cursor that does not exist yet still matches later under a symlinked folder. Two coordinators never share presence, and a watch for another cursor never satisfies a guard.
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
