#!/usr/bin/env node

import { spawn } from 'node:child_process';
import { closeSync, existsSync, mkdirSync, openSync, statSync } from 'node:fs';
import { isAbsolute, resolve } from 'node:path';

// Retry decisions (blocked-session retry and exit-78 launch relaunch) are pure
// and clock-injected, so grace, backoff, and exhaustion are testable without
// sleeping and both the CLI and the worker share one rule set.
import {
  DEFAULT_AUTO_RETRY_BACKOFF_MS,
  DEFAULT_AUTO_RETRY_GRACE_MS,
  DEFAULT_AUTO_RETRY_MAX_ATTEMPTS,
  DEFAULT_LAUNCH_RETRY_BACKOFF_MS,
  DEFAULT_LAUNCH_RETRY_MAX_ATTEMPTS,
  LAUNCH_RETRY_EXIT_CODE,
  retryPolicy,
} from './supervisor-retry.mjs';
// Follow decisions (deadline, snapshot interpretation, durable outcome) are pure
// for the same reason: a worker exits while its turn is still in flight, and the
// rule that keeps the task non-terminal must be testable without a daemon.
import {
  DEFAULT_FOLLOW_DEADLINE_MS,
  DEFAULT_FOLLOW_LOST_POLLS,
  DEFAULT_FOLLOW_MAX_POLL_MS,
  DEFAULT_FOLLOW_POLL_MS,
  DEFAULT_FOLLOW_PROBE_TIMEOUT_MS,
  DEFAULT_FOLLOW_UNREADABLE_GRACE_MS,
  followPolicy,
} from './supervisor-follow.mjs';

// Command and surface owners. The entrypoint keeps the CLI contract — flag
// parsing, `HELP`, `start`, `main`, and the `__worker` composition root — and
// routes every command to the module that owns it.
import {
  fail,
  integerOption,
  publicTask,
  readJson,
  runPaths,
  secondsOption,
  writeJsonAtomic,
} from './supervisor-core.mjs';
import { identityCommand } from './supervisor-registry.mjs';
import { splitHookCommand } from './supervisor-cards.mjs';
import { assertSupervisorSeatFree, recordSupervisorSeat } from './supervisor-seat.mjs';
import { codeIdentity } from './supervisor-provenance.mjs';
import { validateSpec } from './supervisor-spec.mjs';
import {
  CANCEL_FORCE_KILL_MS,
  SCRIPT_PATH,
  launchThroughWindowsExplorer,
  waitForWindowsWorkerHandshake,
  workerFollowArgs,
  workerRetryArgs,
  workerCardArgs,
  writeWindowsWorkerBroker,
} from './supervisor-windows.mjs';
import {
  addCommand,
  cancelCommand,
  closeCommand,
  continueCommand,
  enqueueCommand,
  handoverCommand,
  observeLaunch,
  retryCommand,
  setConcurrencyCommand,
  steerCommand,
  verifyOption,
} from './supervisor-control.mjs';
import {
  inspectCommand,
  logsCommand,
  statusCommand,
  timelineCommand,
  viewCommand,
} from './supervisor-views.mjs';
import {
  DEFAULT_PROGRESS_STALL_MS,
  DEFAULT_QUEUED_STALL_MS,
} from './supervisor-stalls.mjs';
import { watchCommand } from './supervisor-watch.mjs';
import {
  cancelReminderCommand,
  remindCommand,
  remindersCommand,
} from './supervisor-reminders.mjs';
import { guardCommand } from './supervisor-presence.mjs';
// The worker's owners. `workerCommand` creates the one shared context and wires
// these onto it; the loop itself belongs to the scheduler.
import { createWorkerContext } from './supervisor-worker/context.mjs';
import { createReconciler } from './supervisor-worker/reconcile.mjs';
import { createScheduler } from './supervisor-worker/scheduler.mjs';
import { createLauncher } from './supervisor-worker/launcher.mjs';
import { createTimelineObserver } from './supervisor-worker/timeline.mjs';
import { createFollower } from './supervisor-worker/follower.mjs';
import { createSessionSupport } from './supervisor-worker/session.mjs';
import { createRequestHandler } from './supervisor-worker/requests.mjs';

const HELP = `delegate-task-supervisor

Usage:
  supervisor.mjs start --spec <tasks.json> --run-dir <absolute-dir> [--max-concurrency <n>] [--queued-stall-ms <n>] [--progress-stall-sec <n>] [--verify-sec <n>] [--card-hook <command>] [--roles-file <path>] [--auto-retry] [--auto-retry-grace-ms <n>] [--auto-retry-backoff-ms <n>] [--auto-retry-max-attempts <n>] [--follow-poll-ms <n>] [--follow-poll-max-ms <n>] [--follow-deadline-ms <n>] [--follow-lost-polls <n>] [--follow-unreadable-grace-ms <n>] [--cancel-force-kill-ms <n>] [--close-when-idle]
  supervisor.mjs start --run-dir <absolute-dir> --take-over
  supervisor.mjs handover --run <dir> [--json]
  supervisor.mjs add --run <dir> --spec <tasks.json> [--json]
  supervisor.mjs enqueue --run <dir> (--task <id> | --tasks <id1,id2> | --spec <tasks.json>) [--verify-sec <n>] [--json]
  supervisor.mjs cancel --run <dir> --task <id> [--json]
  supervisor.mjs continue --run <dir> --task <id> --brief-file <path> [--new-session] [--provider <instance-id>] [--model <model-id>] [--thinking-mode <mode>] [--verify-sec <n>] [--json]
  supervisor.mjs steer --run <dir> --task <id> (--message <text> | --message-file <path>) [--json]
  supervisor.mjs retry --run <dir> --task <id> [--provider <instance-id>] [--model <model-id>] [--json]
  supervisor.mjs set-concurrency --run <dir> --max <n> [--json]
  supervisor.mjs close --run <dir> [--abort-queued] [--wait] [--json]
  supervisor.mjs status (--run <dir> [--run <dir> ...]) [--brief] [--json] [--task <id>]
  supervisor.mjs watch [--run <dir> ...] [--cursor <file>] [--once] [--linger-sec <n>] [--timeout-sec <n>] [--all] [--json] [--summary-command <command>] [--size-cap <path>:<bytes> ...] [--external <command|file:path> ...] [--running-cards <file>] [--idle-min <n>]
  supervisor.mjs guard --cursor <file> [--absent-sec <n>] [--interval-sec <n>]
  supervisor.mjs inspect --run <dir> --task <id>
  supervisor.mjs timeline --run <dir> --task <id> [--follow]
  supervisor.mjs logs --run <dir> --task <id> [--stream stdout|stderr|both] [--tail <n>] [--follow]
  supervisor.mjs view --run <dir> --task <id>
  supervisor.mjs identity --workspace <absolute-path>
  supervisor.mjs remind --card <n> --at <time> --text <text> [--reason <text>] [--json]
  supervisor.mjs reminders [--json]
  supervisor.mjs cancel-reminder --id <id> [--json]

The optional run-level --card-hook <command> is the machine's own card
command. A task spec may name one or more trackable cards (\`cards\`: a positive
integer or a list) and the role it runs as (\`role\`: study, critic, writer,
reviewer, tester, browser, issue-writer, merge, ops; required when cards is
set). At every real attempt start - the first launch and every \`continue\`
re-dispatch - the supervisor runs the hook once, without a shell, as
\`<command> --event started --task <task-id> --role <role> --card <n> [--card
<n> ...]\`. It is asynchronous: it never delays or fails the launch, it is
bounded to 20 seconds with bounded output, and on timeout only the direct child
is killed. The hook prints one line per card (\`card <n>: <old> -> <new>\`,
\`card <n>: unchanged <reason>\`, or \`card <n>: failed <reason>\`) and decides
which status a role means; the supervisor knows no tracker. Its report is one
journal event, quiet in \`watch\` unless a card failed. The worker also keeps
<run>/running-cards.txt (one card number per line, atomic) as the union of the
cards of tasks that are running or queued to run, which \`watch --running-cards\`
reads to prioritize external events. Without --card-hook nothing runs.

The optional run-level --roles-file <path> names the coordinator's checklist
file. Every task that names a \`role\` is checked against its \`### Roles\` row
before it enters the run, and its brief must already carry the role's
load-first block: the supervisor never writes it and refuses a brief without
it. The full contract is in references/task-specs.md (\`Role skills\`).
Without --roles-file nothing changes.

Concurrency is always reported. When --max-concurrency is omitted, start uses
one slot per spec task (no artificial queueing) and prints the effective value as
\`maxConcurrency\` in its JSON handshake. Queued tasks report their position,
the active/max counts, and the reason they are waiting; a task waiting for a busy
slot is expected, so \`status\` reports it instead of waking anyone, and only a
stuck queue (a free slot the task was not launched into, or slots held by
processes that are gone) is flagged past --queued-stall-ms
(default ${DEFAULT_QUEUED_STALL_MS}ms).

\`watch\` is the coordinator interface for several runs at once: it persists the
last handled sequence per run in --cursor, replays everything an orchestrator
missed, and prints exactly one line per actionable event (terminal states,
blocked/intervention, and stall notices). Plain progress is never a wake-up.
With no options it reads <configRoot>/delegate-task-supervisor/watch.json (run,
cursor, external sources, runningCards, idleMin, gatherSec, and the
health/after/work command hooks) and blocks continuously: no caller loop and no
caller timeout.
The run defaults to the live run of the per-user seat, and explicit options
always win over the file. In that configured text mode one batch prints
\`EVENTS <n>\` with its task and external ids, every event complete (a finished
task also its verdict, merge-blocking lines, and report path), and one closing
\`now:\` line; --json keeps its entry stream.
--once prints the current batch and exits, which suits an orchestrator that is
re-invoked when the watcher exits. Add --linger-sec <n> to keep consuming for n
seconds after that first batch instead: every alert that arrives in the window is
printed without waiting for a re-invocation, and --timeout-sec re-arms per batch
so it still means "no new actionable event for n seconds".
Each task event line carries the session route when known, and a route revision
increase is its own actionable route_changed event. One short summary line
follows each text event (and is attached as summary in --json) with seats
active/max and queued, the condensed output of the optional read-only
--summary-command (run once per event batch), commits behind origin/main for
the delegation CLI, the running daemon source checkout, and the supervisor
code, disk free from one statfs call, and each repeatable
--size-cap <path>:<bytes> entry.

--external adds one generic external event source: a command that prints one
event per physical line, or file:<path> for an appended file. The lines are
merged with the local agent events by the D49 priority order: level 1 at once
(local action-needed events first, then external lines whose first #<number>
card is listed in --running-cards), level 2 the other local events (with
--all), level 3 the remaining external lines, batched until a seat is free or
local events are quiet and never held past 10 minutes. A source that fails or
exits is restarted with bounded exponential backoff and one clear notice;
when it stops, local events keep flowing. A file source resumes from the offset
recorded in the cursor. In local mode no external source is configured (D42).

\`steer\` relays a mid-turn message to a running task's daemon session without
stopping it; \`continue\` re-dispatches a finished task as a numbered new attempt
with a delta brief. Both are journaled, and steering never records the message
body. A plain \`continue\` on a task that pins an existing session does not resend
\`--provider\`, \`--model\`, or \`--thinking-mode\`, so the daemon keeps the route the
session already holds; pass those flags explicitly to switch the route for that
attempt, or \`--new-session\` to start a fresh conversation with the task's route.

A claude task continues in the session its last attempt recorded, in the same
worktree; only --model applies. Its \`retry\` runs a failed attempt again with the
same brief in a fresh session, and \`steer\` is refused: it takes no input.

\`retry\` resumes a task the daemon left \`blocked\` or \`waiting\` by sending\n\`sanad session retry <session-id>\`, so a headless worker recovers the same way
the Client's Retry action does. With --auto-retry (or a per-task \"autoRetry\"
spec field) the supervisor applies the policy itself: a transient cause
(provider_timeout, network_error, rate_limit) blocked for longer than the grace
period (default ${DEFAULT_AUTO_RETRY_GRACE_MS}ms) is retried with exponential
backoff up to ${DEFAULT_AUTO_RETRY_MAX_ATTEMPTS} attempts, then reported as an
actionable \`retry_exhausted\`. auth_error, provider_quota, needs_input, and
needs_permission are never retried automatically. A spawn that exits
${LAUNCH_RETRY_EXIT_CODE} within seconds of launch is a launch race, not a task
failure, so it is relaunched up to ${DEFAULT_LAUNCH_RETRY_MAX_ATTEMPTS} times
with backoff before it counts as failed.

\`follow\`: when a Sanad worker exits while the daemon still owns its turn, the
task becomes \`following\` instead of \`failed\`. The worker polls
\`sanad session show <id> --json\` with a one-shot timer that starts at
--follow-poll-ms (default ${DEFAULT_FOLLOW_POLL_MS}ms) and doubles after each
unchanged idle poll up to --follow-poll-max-ms (default
${DEFAULT_FOLLOW_MAX_POLL_MS}ms), resetting to the base interval on activity,
transition, retry, or an unreadable probe. Every readable poll journals the same
transitions an attached worker produces (needs_input, needs_permission, blocked,
waiting, resuming, completed, failed), so the automatic retry policy applies to
a followed task too. The follow window is the task's own --timeout, or --follow-deadline-ms
(default ${DEFAULT_FOLLOW_DEADLINE_MS}ms). After --follow-lost-polls (default
${DEFAULT_FOLLOW_LOST_POLLS}) consecutive unreadable session reads, and only once
the restart window of --follow-unreadable-grace-ms (default
${DEFAULT_FOLLOW_UNREADABLE_GRACE_MS}ms) has also elapsed, the task ends
\`follow_lost\` instead of blocking forever. A read the CLI answers with
\`session_not_found\` is definitive and ends the follow at the poll floor; an
unreachable daemon is a restart, so the same follow survives it and the poll
resumes the same session. A degraded follow is journalled once as
\`follow_unreadable\` (not a wake-up) and stays \`following\` while it waits.
Every attention state still wakes a
watcher; \`following\` itself is progress, never a wake-up. A followed turn is
\`completed\` only when its durable messages hold a final assistant reply; an
idle session without one ends \`failed\` with cause \`turn_interrupted\`.

\`process groups\`: every task is spawned as the leader of its own process group
(POSIX) and the group id is recorded as \`pgid\`. Cancel, the forced kill after
--cancel-force-kill-ms (default ${CANCEL_FORCE_KILL_MS}ms), and a graceful
supervisor shutdown signal the group, and an exit is only treated as a departure
after the group is verified empty. A group that outlives its direct child is
journaled as \`worker_group_alive\` and the follow names it
(\`worker_exited_group_alive\`) instead of claiming the turn lost its transport.
`;

const BOOLEAN_FLAGS = new Set([
  'follow',
  'json',
  'wait',
  'abort-queued',
  'brief',
  'once',
  'all',
  'close-when-idle',
  'new-session',
  'auto-retry',
  'take-over',
]);

function parseOptions(argv) {
  const options = { _: [], runs: [], externals: [], sizeCaps: [] };
  for (let index = 0; index < argv.length; index += 1) {
    const token = argv[index];
    if (!token.startsWith('--')) {
      options._.push(token);
      continue;
    }
    const key = token.slice(2);
    if (BOOLEAN_FLAGS.has(key)) {
      options[key] = true;
      continue;
    }
    const value = argv[index + 1];
    if (value == null || value.startsWith('--')) fail(`missing value for ${token}`);
    if (key === 'run') {
      // `--run` repeats for the read-only commands (`status`, `watch`). The
      // single-run commands read `options.run` and fail closed when a caller
      // passes more than one.
      options.runs.push(value);
      if (options.run == null) options.run = value;
    } else if (key === 'size-cap') {
      // `--size-cap` repeats for `watch`: each entry is one configured file cap.
      options.sizeCaps.push(value);
      options[key] = value;
    } else if (key === 'external') {
      // `--external` repeats for `watch`: each entry is one generic source.
      options.externals.push(value);
      options.external = value;
    } else {
      options[key] = value;
    }
    index += 1;
  }
  return options;
}

async function startCommand(options) {
  if (!options['run-dir']) fail('start requires --run-dir');
  if (!isAbsolute(options['run-dir'])) fail('--run-dir must be absolute');
  const runDir = resolve(options['run-dir']);
  const takeOver = options['take-over'] === true;
  if (!options.spec && !takeOver) fail('start requires --spec (or --take-over)');
  assertSupervisorSeatFree();
  const paths = runPaths(runDir);
  mkdirSync(runDir, { recursive: true });
  mkdirSync(paths.requests, { recursive: true });
  const previous = takeOver && existsSync(paths.manifest) ? readJson(paths.manifest, 'run manifest') : null;
  if (existsSync(paths.manifest) || existsSync(paths.journal)) {
    if (!takeOver) fail(`run directory already contains supervisor state: ${runDir}`);
    // A handover is the only reason to start over existing state: the seat is
    // dead and the manifest says the next supervisor is expected.
    if (!previous?.handover) fail(`--take-over needs a run that was handed over: ${runDir}`);
  } else if (takeOver) {
    fail(`--take-over needs an existing run: ${runDir}`);
  }
  const spec = options.spec ? readJson(resolve(options.spec), 'task spec') : null;
  // The roles file is run-level state like the card hook: read once here, kept
  // in the manifest, and used by every later add/enqueue against this run.
  let rolesFile = null;
  if (options['roles-file'] != null) {
    if (!isAbsolute(String(options['roles-file']))) fail('--roles-file must be an absolute path');
    rolesFile = resolve(String(options['roles-file']));
    if (!existsSync(rolesFile) || !statSync(rolesFile).isFile()) {
      fail(`--roles-file must be an existing file: ${rolesFile}`);
    }
  }
  const tasks = spec ? validateSpec(spec, null, { rolesFile, runDir }) : null;
  // Concurrency is never a hidden default: the effective value is validated,
  // persisted, and printed by `start`. Omitting the flag means one slot per spec
  // task, so a fresh run never silently queues behind a single slot.
  const maxConcurrency = takeOver
    ? previous.maxConcurrency
    : (options['max-concurrency'] == null
      ? Math.max(1, tasks.length)
      : Number(options['max-concurrency']));
  if (!Number.isInteger(maxConcurrency) || maxConcurrency < 1) {
    fail('--max-concurrency must be a positive integer');
  }
  const queuedStallMs = options['queued-stall-ms'] == null
    ? DEFAULT_QUEUED_STALL_MS
    : Number(options['queued-stall-ms']);
  if (!Number.isInteger(queuedStallMs) || queuedStallMs < 1) {
    fail('--queued-stall-ms must be a positive integer');
  }
  // The silence threshold is a run-level default that a spec may override per
  // task. `--progress-stall-ms` exists for compressed-time diagnosis and tests.
  const progressStallMs = options['progress-stall-ms'] == null
    ? secondsOption(options, 'progress-stall-sec', DEFAULT_PROGRESS_STALL_MS, '--progress-stall-sec')
    : Number(options['progress-stall-ms']);
  if (!Number.isInteger(progressStallMs) || progressStallMs < 1) {
    fail('--progress-stall-ms must be a positive integer');
  }
  const verifyMs = verifyOption(options);
  const closeWhenIdle = options['close-when-idle'] === true;
  // The run-level card hook stays opaque: it is split only to prove the command
  // is usable, then stored verbatim in the manifest and handed to the worker.
  let cardHook = null;
  if (options['card-hook'] != null) {
    cardHook = String(options['card-hook']);
    try {
      splitHookCommand(cardHook);
    } catch (error) {
      fail(`--card-hook ${error.message}`);
    }
  }
  // `--auto-retry` enables the policy for the whole run; a spec may enable or
  // disable it per task, and only an enabling default is inherited.
  const autoRetry = retryPolicy({
    enabled: options['auto-retry'] === true || spec?.autoRetry === true,
    graceMs: integerOption(options, 'auto-retry-grace-ms', DEFAULT_AUTO_RETRY_GRACE_MS, '--auto-retry-grace-ms', 1),
    maxAttempts: integerOption(options, 'auto-retry-max-attempts', DEFAULT_AUTO_RETRY_MAX_ATTEMPTS, '--auto-retry-max-attempts', 1),
    backoffMs: integerOption(options, 'auto-retry-backoff-ms', DEFAULT_AUTO_RETRY_BACKOFF_MS, '--auto-retry-backoff-ms', 1),
    launchMaxAttempts: integerOption(options, 'launch-retry-max-attempts', DEFAULT_LAUNCH_RETRY_MAX_ATTEMPTS, '--launch-retry-max-attempts', 0),
    launchBackoffMs: integerOption(options, 'launch-retry-backoff-ms', DEFAULT_LAUNCH_RETRY_BACKOFF_MS, '--launch-retry-backoff-ms', 1),
  });
  // Following a daemon-owned turn is part of the run's contract, so its window
  // and cadence are reported by the handshake instead of living in the worker.
  const follow = followPolicy({
    pollMs: integerOption(options, 'follow-poll-ms', DEFAULT_FOLLOW_POLL_MS, '--follow-poll-ms', 1),
    maxPollMs: integerOption(options, 'follow-poll-max-ms', DEFAULT_FOLLOW_MAX_POLL_MS, '--follow-poll-max-ms', 1),
    deadlineMs: integerOption(options, 'follow-deadline-ms', DEFAULT_FOLLOW_DEADLINE_MS, '--follow-deadline-ms', 1),
    lostAfterPolls: integerOption(options, 'follow-lost-polls', DEFAULT_FOLLOW_LOST_POLLS, '--follow-lost-polls', 1),
    unreadableGraceMs: integerOption(options, 'follow-unreadable-grace-ms', DEFAULT_FOLLOW_UNREADABLE_GRACE_MS, '--follow-unreadable-grace-ms', 1),
    probeTimeoutMs: integerOption(options, 'follow-probe-timeout-ms', DEFAULT_FOLLOW_PROBE_TIMEOUT_MS, '--follow-probe-timeout-ms', 1),
  });
  const startedAt = new Date().toISOString();
  // The code this run will execute for its whole life, recorded once so `status`
  // can say whether it is still the code on origin/main instead of leaving
  // "merged" to be read as "running" (2026-11-09, run13).
  const code = codeIdentity();
  // The grace window between the cancelling SIGTERM and the forced SIGKILL. It
  // is reported by the handshake and passed to the worker, so a compressed value
  // in a test or a diagnosis is the same value everywhere.
  const cancelForceKillMs = integerOption(options, 'cancel-force-kill-ms', CANCEL_FORCE_KILL_MS, '--cancel-force-kill-ms', 1);
  const launchIds = takeOver ? Object.keys(previous.tasks ?? {}) : tasks.map((task) => task.id);
  // A take-over replays the recorded configuration instead of inventing one.
  const summary = takeOver
    ? { cursor: previous.seq ?? 0, code: previous.code, cardHook: previous.cardHook, maxConcurrency: previous.maxConcurrency, queuedStallMs: previous.queuedStallMs, progressStallMs: previous.progressStallMs, autoRetry: previous.autoRetry, follow: previous.follow, cancelForceKillMs: previous.cancelForceKillMs, closeWhenIdle: previous.closeWhenIdle, tasks: launchIds.length, tookOver: true }
    : { cursor: 0, code, cardHook, maxConcurrency, queuedStallMs, progressStallMs, autoRetry, follow, cancelForceKillMs, closeWhenIdle, tasks: launchIds.length };
  if (!takeOver) writeJsonAtomic(paths.tasks, { version: 'delegate-task-spec.v1', tasks });
  if (!takeOver) writeJsonAtomic(paths.manifest, {
    version: 'delegate-supervisor.v1',
    runDir,
    supervisorPid: null,
    status: 'starting',
    closed: false,
    seq: 0,
    startedAt,
    finishedAt: null,
    code,
    ...(rolesFile ? { rolesFile } : {}),
    maxConcurrency,
    active: 0,
    queuedStallMs,
    progressStallMs,
    autoRetry,
    follow,
    cancelForceKillMs,
    closeWhenIdle,
    queueSeq: tasks.length,
    tasks: Object.fromEntries(tasks.map((task, index) => [task.id, {
      ...publicTask(task, runDir, 'queued'),
      queuedAt: startedAt,
      queuedSeq: index + 1,
    }])),
  });

  if (process.platform === 'win32') {
    try {
      const brokerPath = writeWindowsWorkerBroker(runDir, paths, summary.maxConcurrency, summary.queuedStallMs, summary.progressStallMs, summary.autoRetry, summary.follow, summary.closeWhenIdle, summary.cancelForceKillMs, summary.cardHook, takeOver);
      launchThroughWindowsExplorer(brokerPath);
      const running = waitForWindowsWorkerHandshake(paths, { afterPid: previous?.supervisorPid ?? null });
      recordSupervisorSeat(running.supervisorPid, runDir);
      const verification = await observeLaunch(runDir, launchIds, { verifyMs });
      process.stdout.write(`${JSON.stringify({ runDir, supervisorPid: running.supervisorPid, ...summary, verification })}\n`);
      if (verification.spawnFailed.length) process.exit(1);
    } catch (error) {
      fail(error.message, 1);
    }
    return;
  }

  const logFd = openSync(paths.supervisorLog, 'a');
  const child = spawn(process.execPath, [
    SCRIPT_PATH,
    '__worker',
    '--run', runDir,
    '--max-concurrency', String(summary.maxConcurrency),
    '--queued-stall-ms', String(summary.queuedStallMs),
    '--progress-stall-ms', String(summary.progressStallMs),
    ...workerRetryArgs(summary.autoRetry),
    ...workerFollowArgs(summary.follow),
    '--cancel-force-kill-ms', String(summary.cancelForceKillMs),
    ...workerCardArgs(summary.cardHook),
    ...(summary.closeWhenIdle ? ['--close-when-idle'] : []),
    ...(takeOver ? ['--take-over'] : []),
  ], {
    detached: true,
    windowsHide: true,
    stdio: ['ignore', logFd, logFd],
  });
  closeSync(logFd);
  child.unref();
  recordSupervisorSeat(child.pid, runDir);
  // A launch is only reported after it is observed: every submitted task must
  // be running, honestly queued behind busy slots, or visibly failed.
  const verification = await observeLaunch(runDir, launchIds, { verifyMs });
  process.stdout.write(`${JSON.stringify({ runDir, supervisorPid: child.pid, ...summary, verification })}\n`);
  if (verification.spawnFailed.length) process.exit(1);
}

// `__worker` is the run's only executing process, and this is its composition
// root: it creates the one shared context, attaches every owner to it, and then
// starts the loop. Construction is inert — no owner runs, no timer is armed, and
// no peer is called until `runWorker` — so the wiring order below is unobservable.
// A factory may only add members: the state lives on the context, so a colliding
// key would silently replace a counter or another owner's surface, and the loop
// refuses to start with one.
function workerCommand(options) {
  const ctx = createWorkerContext(options);
  const surfaces = [
    createReconciler(ctx),
    createScheduler(ctx),
    createLauncher(ctx),
    createTimelineObserver(ctx),
    createFollower(ctx),
    createSessionSupport(ctx),
    createRequestHandler(ctx),
  ];
  for (const surface of surfaces) {
    for (const [key, value] of Object.entries(surface)) {
      if (Object.hasOwn(ctx, key)) fail(`internal worker wiring collision: ${key}`);
      ctx[key] = value;
    }
  }
  ctx.runWorker();
}

async function main() {
  const [command, ...rest] = process.argv.slice(2);
  if (!command || command === '-h' || command === '--help') {
    process.stdout.write(HELP);
    return;
  }
  const options = parseOptions(rest);
  switch (command) {
    case 'start': await startCommand(options); break;
    case '__worker': workerCommand(options); break;
    case 'add': await addCommand(options); break;
    case 'enqueue': await enqueueCommand(options); break;
    case 'cancel': await cancelCommand(options); break;
    case 'continue': await continueCommand(options); break;
    case 'steer': await steerCommand(options); break;
    case 'retry': await retryCommand(options); break;
    case 'watch': await watchCommand(options); break;
    case 'guard': guardCommand(options); break;
    case 'set-concurrency': await setConcurrencyCommand(options); break;
    case 'close': await closeCommand(options); break;
    case 'handover': await handoverCommand(options); break;
    case 'status': statusCommand(options); break;
    case 'inspect': inspectCommand(options); break;
    case 'timeline': timelineCommand(options); break;
    case 'logs': logsCommand(options); break;
    case 'view': viewCommand(options); break;
    case 'identity': identityCommand(options); break;
    case 'remind': remindCommand(options); break;
    case 'reminders': remindersCommand(options); break;
    case 'cancel-reminder': cancelReminderCommand(options); break;
    default: fail(`unknown command: ${command}\n${HELP}`);
  }
}

await main().catch((error) => fail(error.message, 1));
