# Delegate Task Supervisor Scripts

Read this when you need to know which module owns a supervisor responsibility, or before changing the skill's code.

## Included scripts

- `scripts/supervisor.mjs` — the CLI entrypoint (flags, `HELP`, `main`), `start` (including `--take-over`), and the composition root for `__worker`; every command it dispatches lives in the module that owns that responsibility.
- `scripts/supervisor-spec.mjs` — `validateTask`/`validateSpec`: the only place a submitted spec is accepted.
- `scripts/supervisor-core.mjs` — the shared primitives every other script imports: fail-fast errors and option helpers, run paths and the run manifest, `publicTask`, the task's argument surface (`sessionPin`, `stripSessionArguments`, `effectiveTaskArgs`), atomic JSON, time parsing, the bounded wait-rescan interval, and the `result.json` digest a terminal task is reported from.
- `scripts/supervisor-registry.mjs` — run identity and the workspace registry: the project/session remembered per workspace, keyed by the canonical workspace path.
- `scripts/supervisor-windows.mjs` — the Windows broker, its handshake, and the batch quoting both launch paths share.
- `scripts/supervisor-control.mjs` — `sendControlRequest` and the commands that change a live run: `add`, `enqueue`, `continue`, `steer`, `retry`, `cancel`, `set-concurrency`, `close`, `handover`, plus the launch verification they report.
- `scripts/supervisor-views.mjs` — the read-only surfaces (`status` verbose/`--brief`/`--json`, `inspect`, `timeline`, `logs`, `view`) and the queue/progress formatting they quote; the `timeline`/`logs` follow streams drain on a bounded rescan beside their watcher, so a dropped filesystem event never freezes the view.
- `scripts/supervisor-watch.mjs` — the durable `watch` loop with its cursor, the actionable-event enrichment every wake-up goes through (including the compact route on each line and the `route_changed` event), and `reconcileRun`, which turns a dead worker or a settled session into manifest state (`status` imports it too, so both surfaces repair the same way).
- `scripts/supervisor-external.mjs` — the generic external event source of `watch` and the D49 policy it applies: line intake from a command or appended file, card extraction, running-card levels, the ten-minute batch decision, bounded restart, and the durable file offset.
- `scripts/supervisor-reminders.mjs` — machine-local card reminders outside any run (`reminders.json` beside `supervisor-seat.json`), strict duration and timezone-qualified ISO parsing, locked read-modify-write (`reminders.lock` + `writeJsonAtomic`), replace-with-reason, cancel, read-only `dueReminders` plus post-flush `markRemindersDelivered`, and the `remind`/`reminders`/`cancel-reminder` CLI handlers.
- `scripts/supervisor-summary.mjs` — the compact per-event summary: route formatting, `--summary-command` output condensation, seats/queued counts, offline `origin/main` staleness for the CLI, per-event Home/endpoint daemon resolution, and supervisor code, one-statfs disk free, and `--size-cap` checks.
- `scripts/supervisor-provenance.mjs` — the code a run executes (`git rev-parse` of the skill's own checkout at `start`) and the offline comparison with `origin/main` that `status` reports as its `CODE` line.
- `scripts/supervisor-seat.mjs` — the per-user single-instance seat: `start` refuses a live supervisor pid and silently replaces a dead one.
- `scripts/supervisor-worker/context.mjs` — `createWorkerContext`: run configuration, mutable worker state, and the four journal writers (`persist`, `persistTasks`, `transition`, `notice`).
- `scripts/supervisor-worker/child-process.mjs` — process spawning, task environment composition, process-group signalling, and group-survival probes.
- `scripts/supervisor-worker/reconcile.mjs` — `createReconciler`: progress-signal sampling (timeline, stdout/stderr, and result artifact growth), queue stall, progress stall, and lost-worker detection.
- `scripts/supervisor-worker/scheduler.mjs` — `createScheduler`: monitor tick, run completion checks, request watcher/rescan, signal handling, and worker startup (`runWorker`).
- `scripts/supervisor-worker/launcher.mjs` — `createLauncher`: slot concurrency, launch backoff (a timer that fires before its deadline re-arms for the remaining time instead of forgetting the relaunch), process exit handling (`finishTask`), and task launching; a result artifact that names its session is reported to the session owner like any lifecycle event. A failed result whose `cause` is `turn_not_admitted` goes through the same bounded launch-retry path as an exit 78: the turn never started, so it is relaunched, and a spent budget settles it failed. Any `result.json` left by an earlier attempt is moved to `stale-results/` at spawn, so a relaunch that dies before writing its own artifact cannot reuse the old verdict.
- `scripts/supervisor-worker/timeline.mjs` — `createTimelineObserver`: timeline file and relay stream observation with a bounded rescan beside the watcher (cleared with it at task exit), session id extraction into the session owner.
- `scripts/supervisor-worker/follower.mjs` — `createFollower`: background turn follow loop, probe polling, and follow settlement.
- `scripts/supervisor-worker/session.mjs` — `createSessionSupport`: auxiliary CLI command invocation (`show`, `stop`, `steer`, `retry`) and `recordTaskSession`, the one owner of the session a task's attempts belong to (it pins the id into the task's arguments when the attempt started unpinned).
- `scripts/supervisor-worker/requests.mjs` — `createRequestHandler`: control request processing (`cancel`, `continue`, `steer`, `retry`, `add`, `enqueue`, `set-concurrency`, `close`, `handover`) and auto-retry evaluation; `continue` rewrites the delta brief and, with `--new-session`, strips the session pin the session owner later restores.
- `scripts/bootstrap.mjs` — discover and check delegate skills or implementer CLIs (`opencode`, `agy`, `sanad`).
- `scripts/watch-once.mjs` — race-safe event-driven wait for intervention (`needs_input`, `needs_permission`) or terminal transitions.
- `scripts/timing-report.mjs` — read-only per-task timing table from the run records and test-queue job records (D43): role, model, active and waiting minutes, mapped wait reason, estimate versus actual; `calibrate` aggregates the timing tables of finished task files per weight. Each attempt's provider and model come from the attempt record the worker stored when it ended, not from the one live `result.json` every attempt of a task shares; a record without a stored route keeps the file read.
- `scripts/supervisor-events.mjs` — the shared journal vocabulary: terminal states, actionable notices, and the `watch-once` wake set.
- `scripts/supervisor-cards.mjs` — the generic card contract: the role vocabulary, the shell-free hook command split (backslashes literal except `\"` and `\\` inside double quotes), the contract argument line, the one-line-per-card report parsing, the bounded asynchronous hook call (20 s, 8 KiB output, 400-character lines, direct child killed on timeout), and the running-card file the worker keeps (written only when the run declares a card).
- `scripts/supervisor-role-skills.mjs` — parses the roles table, resolves skills, checks manifest agreement, and checks the load-first block without writing the brief. See [Role skills](task-specs.md#role-skills).
- `scripts/supervisor-stalls.mjs` — the stall policy both the worker and `status` import: the artifact signatures that count as progress, the silence verdict measured from the latest signal, and the queue verdict that separates `awaiting_slot` from `launch_pending` and `slots_frozen`.

The pure policy modules `scripts/supervisor-events.mjs`, `scripts/supervisor-stalls.mjs`, `scripts/supervisor-retry.mjs`, and `scripts/supervisor-follow.mjs` are imported by these owners as well; none of the scripts keeps a private copy of their rules.

## Views

`view` follows a task's observable events in a dedicated terminal until interrupted; closing it does not stop the task. On Windows it opens through the Explorer shell, outside an Agent-owned kill-on-close Job. OpenCode exposes structured tool events; Antigravity only its relay's lifecycle and log data, so never claim unavailable private reasoning or tool detail.

## Tests

`test/` holds the mechanism suite (`supervisor_test.mjs`, `card_hook_test.mjs`, `reminders_test.mjs`, `retry_policy_test.mjs`, `follow_classification_test.mjs`, `process_guard_test.mjs`, `bootstrap_test.mjs`) and `test/incident_regression_test.mjs`, which states one named scenario per past supervisor incident. Every supervisor fix ships a named incident-regression test there. Run them from this directory with `node --test test/*_test.mjs`; Public CI runs the same command as the `Supervisor skill tests` job, so a change that breaks following, alerting, or a previous incident fails a pull request instead of a live run.
