// The worker's shared context: the run record, the live counters, and the journal.
//
// A run has exactly one of each — one manifest, one sequence, one active-slot
// count, one set of task collections — and every owner in this folder reads and
// writes them through this object instead of through a closure of its own. The
// four writers below are the only code that appends to `events.jsonl` or rewrites
// `manifest.json`, so a task transition, a notice, and the run record can never
// disagree about the sequence number, the queue order, or the live counters.
//
// Construction only builds state: no writer runs, no timer is armed, and no peer
// owner is called until the composition root invokes `runWorker`. That is what
// lets the other modules be created in any order and still share one context.

import { appendFileSync, existsSync, mkdirSync, readFileSync } from 'node:fs';
import { resolve } from 'node:path';

import { TERMINAL_STATUSES } from '../supervisor-events.mjs';

import {
  DEFAULT_AUTO_RETRY_BACKOFF_MS,
  DEFAULT_AUTO_RETRY_GRACE_MS,
  DEFAULT_AUTO_RETRY_MAX_ATTEMPTS,
  DEFAULT_LAUNCH_RETRY_BACKOFF_MS,
  DEFAULT_LAUNCH_RETRY_MAX_ATTEMPTS,
  retryPolicy,
} from '../supervisor-retry.mjs';
import {
  DEFAULT_FOLLOW_DEADLINE_MS,
  DEFAULT_FOLLOW_LOST_POLLS,
  DEFAULT_FOLLOW_MAX_POLL_MS,
  DEFAULT_FOLLOW_POLL_MS,
  DEFAULT_FOLLOW_PROBE_TIMEOUT_MS,
  DEFAULT_FOLLOW_UNREADABLE_GRACE_MS,
  followPolicy,
} from '../supervisor-follow.mjs';
import {
  DEFAULT_PROGRESS_STALL_MS,
  DEFAULT_QUEUED_STALL_MS,
} from '../supervisor-stalls.mjs';
import { CANCEL_FORCE_KILL_MS } from '../supervisor-windows.mjs';
import { clockNowIso } from '../supervisor-test-clock.mjs';
import {
  fail,
  integerOption,
  publicTask,
  readJson,
  routeChange,
  routeEnd,
  runPaths,
  sessionPin,
  withRunPaths,
  writeJsonAtomic,
} from '../supervisor-core.mjs';
import { writeRunningCards } from '../supervisor-cards.mjs';

// The journal is the run's exactly-once record: a take-over reads it once for the
// highest sequence (a cursor never replays one) and every settled (task, attempt).
function readJournalState(journalPath) {
  const state = { seq: 0, terminal: new Map() };
  if (!existsSync(journalPath)) return state;
  for (const line of readFileSync(journalPath, 'utf8').split(/\r?\n/)) {
    if (!line.trim()) continue;
    let event;
    try { event = JSON.parse(line); } catch { continue; }
    if (Number.isInteger(event?.seq)) state.seq = Math.max(state.seq, event.seq);
    if (!event?.taskId || !TERMINAL_STATUSES.has(event.to)) continue;
    const { seq, taskId, implementer, workspace, from, to, at, ...adopted } = event;
    state.terminal.set(`${taskId}:${adopted.attempt ?? 1}`, { to, at, adopted });
  }
  return state;
}

export function createWorkerContext(options) {
  const runDir = resolve(options.run || '');
  const paths = runPaths(runDir);
  // What the previous manifest recorded before this worker took over. `start`
  // wrote the code this run executes and the run-level card hook, and a
  // handover left the whole run record here, so it is read before any policy.
  const previousManifest = (() => {
    try {
      return readJson(paths.manifest, 'run manifest');
    } catch {
      return null;
    }
  })();
  // A take-over continues the handed-over run with exactly the policy it had.
  const takeOver = options['take-over'] === true;
  if (takeOver && !previousManifest?.handover) fail('--take-over needs a handed-over run');
  const journalState = takeOver ? readJournalState(paths.journal) : { seq: 0, terminal: new Map() };
  let maxConcurrency = Number(options['max-concurrency']);
  const queuedStallMs = options['queued-stall-ms'] == null
    ? DEFAULT_QUEUED_STALL_MS
    : Number(options['queued-stall-ms']);
  let progressStallMs = options['progress-stall-ms'] == null
    ? DEFAULT_PROGRESS_STALL_MS
    : Number(options['progress-stall-ms']);
  if (!runDir
    || !Number.isInteger(maxConcurrency) || maxConcurrency < 1
    || !Number.isInteger(progressStallMs) || progressStallMs < 1
    || !Number.isInteger(queuedStallMs) || queuedStallMs < 1) {
    fail('invalid internal worker invocation');
  }
  const closeWhenIdle = options['close-when-idle'] === true;
  // The grace window the run was started with: cancel and the forced kill use it,
  // so a compressed value never has to be re-derived in the worker.
  const cancelForceKillMs = integerOption(options, 'cancel-force-kill-ms', CANCEL_FORCE_KILL_MS, '--cancel-force-kill-ms', 1);
  // The policy the run was started with. Every value is explicit here so the
  // worker never re-derives a default the handshake did not report.
  const autoRetry = retryPolicy({
    enabled: options['auto-retry'] === true,
    graceMs: integerOption(options, 'auto-retry-grace-ms', DEFAULT_AUTO_RETRY_GRACE_MS, '--auto-retry-grace-ms', 1),
    maxAttempts: integerOption(options, 'auto-retry-max-attempts', DEFAULT_AUTO_RETRY_MAX_ATTEMPTS, '--auto-retry-max-attempts', 1),
    backoffMs: integerOption(options, 'auto-retry-backoff-ms', DEFAULT_AUTO_RETRY_BACKOFF_MS, '--auto-retry-backoff-ms', 1),
    launchMaxAttempts: integerOption(options, 'launch-retry-max-attempts', DEFAULT_LAUNCH_RETRY_MAX_ATTEMPTS, '--launch-retry-max-attempts', 0),
    launchBackoffMs: integerOption(options, 'launch-retry-backoff-ms', DEFAULT_LAUNCH_RETRY_BACKOFF_MS, '--launch-retry-backoff-ms', 1),
  });
  // The follow policy the run was started with. A task whose worker exits while
  // its daemon turn is still in flight is followed with exactly these bounds.
  const followPolicyConfig = followPolicy({
    pollMs: integerOption(options, 'follow-poll-ms', DEFAULT_FOLLOW_POLL_MS, '--follow-poll-ms', 1),
    maxPollMs: integerOption(options, 'follow-poll-max-ms', DEFAULT_FOLLOW_MAX_POLL_MS, '--follow-poll-max-ms', 1),
    deadlineMs: integerOption(options, 'follow-deadline-ms', DEFAULT_FOLLOW_DEADLINE_MS, '--follow-deadline-ms', 1),
    lostAfterPolls: integerOption(options, 'follow-lost-polls', DEFAULT_FOLLOW_LOST_POLLS, '--follow-lost-polls', 1),
    unreadableGraceMs: integerOption(options, 'follow-unreadable-grace-ms', DEFAULT_FOLLOW_UNREADABLE_GRACE_MS, '--follow-unreadable-grace-ms', 1),
    probeTimeoutMs: integerOption(options, 'follow-probe-timeout-ms', DEFAULT_FOLLOW_PROBE_TIMEOUT_MS, '--follow-probe-timeout-ms', 1),
  });
  mkdirSync(paths.requests, { recursive: true });
  const initialTasks = readJson(paths.tasks, 'normalized tasks').tasks
    .map((task) => withRunPaths(task, runDir));
  const taskMap = new Map(initialTasks.map((task) => [task.id, task]));
  const taskList = [...initialTasks];
  // One object owns every live value a later owner may read or change. A local
  // copy of `seq`, `active`, `queueSeq`, or `maxConcurrency` would be a second
  // source of truth, so there is none: readers go through `ctx` and nothing
  // caches one across a callback or an awaited probe.
  const ctx = {
    runDir,
    maxConcurrency,
    queuedStallMs,
    progressStallMs,
    closeWhenIdle,
    cancelForceKillMs,
    autoRetry,
    followPolicyConfig,
    paths,
    taskMap,
    taskList,
    // Never restarted inside a run directory: a cursor at or below it skips nothing.
    seq: Math.max(previousManifest?.seq ?? 0, journalState.seq),
    active: 0,
    queueSeq: previousManifest?.queueSeq ?? initialTasks.length,
    // Set during a handover: nothing may be launched or re-armed after it.
    handingOver: false,
    settled: new Set(),
    timelineWatchers: new Map(),
    children: new Map(),
    forceKillTimers: new Map(),
    // Session stops and retries in flight: `continue` must not re-dispatch a task
    // while its previous daemon session is still being torn down (one session per
    // task), and the retry policy must never send two retries for one block.
    pendingSessionStops: new Map(),
    retryInFlight: new Set(),
    launchRetryTimers: new Map(),
    // Followed tasks: the interval that polls a daemon-owned turn after the worker
    // that started it is gone, and the guard that keeps one probe in flight.
    followTimers: new Map(),
    followInFlight: new Set(),
  };

  const workerStartedAt = clockNowIso();
  const startedCode = previousManifest?.code ?? null;
  // The hook command stays opaque here: the supervisor forwards it and knows
  // nothing about what it does or which platform it talks to.
  const cardHook = options['card-hook'] ?? previousManifest?.cardHook ?? null;
  // The roles file is run-level state like the hook: a restarted worker keeps
  // it so a later add/enqueue still checks role skills against the same table.
  const rolesFile = previousManifest?.rolesFile ?? null;
  const taskStates = Object.fromEntries(initialTasks.map((task, index) => [task.id,
    (takeOver ? previousManifest.tasks?.[task.id] : null) ?? {
      ...publicTask(task, runDir, 'queued'),
      queuedAt: workerStartedAt,
      queuedSeq: index + 1,
    }]));
  const manifest = {
    version: 'delegate-supervisor.v1',
    runDir,
    supervisorPid: process.pid,
    status: 'running',
    closed: false,
    seq: ctx.seq,
    startedAt: workerStartedAt,
    finishedAt: null,
    code: startedCode,
    cardHook,
    ...(rolesFile ? { rolesFile } : {}),
    maxConcurrency: ctx.maxConcurrency,
    active: ctx.active,
    queuedStallMs: ctx.queuedStallMs,
    progressStallMs: ctx.progressStallMs,
    autoRetry: ctx.autoRetry,
    follow: ctx.followPolicyConfig,
    cancelForceKillMs: ctx.cancelForceKillMs,
    closeWhenIdle: ctx.closeWhenIdle,
    queueSeq: ctx.queueSeq,
    tasks: taskStates,
  };
  if (takeOver) {
    // The handover record is spent once the seat is taken: only what a new
    // supervisor owns is replaced, every other recorded field survives.
    Object.assign(manifest, previousManifest, {
      supervisorPid: process.pid,
      status: 'running',
      handover: null,
      seq: ctx.seq,
      tasks: taskStates,
    });
    for (const [id, state] of Object.entries(manifest.tasks)) {
      // No running worker exists after a handover: only a followed daemon turn remains.
      if (state.status === 'running' && state.follow?.active === true) state.status = 'following';
      // A followed turn has no child process; its recorded pid is the dead
      // transport, never a live task process a later take-over must find.
      if (state.follow?.active === true) state.pid = null;
      const terminal = journalState.terminal.get(`${id}:${state.attempt ?? 1}`);
      if (TERMINAL_STATUSES.has(state.status)) ctx.settled.add(id);
      else if (terminal) {
        // The manifest write was lost with the old supervisor: adopt the
        // journal's outcome instead of settling the attempt twice.
        Object.assign(state, terminal.adopted, {
          status: terminal.to,
          stateSince: terminal.adopted.finishedAt ?? terminal.at,
        });
        ctx.settled.add(id);
      }
    }
  }
  ctx.manifest = manifest;

  // The manifest is the only state a read-only `status` sees, so the live
  // counters are written with every state change instead of being derived.
  const persist = () => {
    manifest.active = ctx.active;
    manifest.queueSeq = ctx.queueSeq;
    writeJsonAtomic(paths.manifest, manifest);
  };

  // The run's running-card file is a projection of the live task set, kept by
  // the worker itself on every state change so `watch --running-cards` never
  // reads a list the supervisor did not write. It is an ordering hint, so a
  // write failure is never allowed to fail a transition.
  const syncRunningCards = () => {
    try {
      writeRunningCards(paths.runningCards, Object.values(manifest.tasks));
    } catch {}
  };

  // The normalized task list is the worker's own input, but a real launch change
  // (a continued task with a new brief) must survive a later read of the run.
  const persistTasks = () => {
    writeJsonAtomic(paths.tasks, {
      version: 'delegate-task-spec.v1',
      tasks: taskList.map((task) => {
        const { stdoutPath, stderrPath, ...rest } = task;
        if (task.remote) rest.timelinePath = null;
        return rest;
      }),
    });
  };

  const transition = (task, to, extra = {}) => {
    const state = manifest.tasks[task.id];
    if (!state) return;
    const from = state.status;
    // Entering the queue stamps FIFO order and start time; entering a running
    // state clears any queue stall flag from the episode it just left.
    const queueFields = to === 'queued'
      ? { queuedAt: clockNowIso(), queuedSeq: ++ctx.queueSeq, queueStall: null }
      : (to === 'running' ? { queueStall: null } : {});
    // A progress stall belongs to a live turn only. Leaving `running`/`resuming`
    // — for a block, an intervention, or a terminal outcome — settles that
    // episode, so a settled task never carries a stale PROGRESS_STALL.
    const progressFields = ['running', 'resuming'].includes(to) ? {} : { progressStall: null };
    // Every block is its own retry episode: recovery through a retry must not
    // leave the next block with an exhausted budget, and the receipt time is a
    // fallback clock for a notice that carried no timestamp.
    const retryFields = to === 'blocked'
      ? {
        retryEpisode: (state.retryEpisode ?? 0) + 1,
        blockedAt: new Date().toISOString(),
        nextRetryAt: null,
        retryExhaustedAt: null,
      }
      : {};
    // One provider-wait episode runs from entering a wait state until the task
    // leaves it: repeated retry attempts keep the first start so the wait is
    // reported once, and a later separate wait starts a new episode.
    const waitFields = to === 'retrying' || to === 'waiting'
      ? (state.providerWait ? {} : { providerWait: { since: extra.stateSince ?? clockNowIso() } })
      : { providerWait: null };
    Object.assign(state, queueFields, progressFields, retryFields, waitFields, extra, { status: to });
    // The pinned session is a projection of the task's own arguments, so
    // `--new-session` clears it in the same transition that clears the live
    // session id and no writer can leave the two disagreeing.
    if (Array.isArray(task?.args)) state.pinnedSessionId = sessionPin(task.args).id;
    manifest.seq = ++ctx.seq;
    const event = {
      seq: ctx.seq,
      taskId: task.id,
      // Keyed with the task id, this makes a terminal record exactly-once.
      attempt: state.attempt ?? 1,
      implementer: task.implementer,
      workspace: task.workspace,
      from,
      to,
      at: new Date().toISOString(),
      ...extra,
    };
    appendFileSync(paths.journal, `${JSON.stringify(event)}\n`, 'utf8');
    persist();
    syncRunningCards();
  };

  // Non-transition notices (`queued_stall`, `cancel_requested`, `session_stop`)
  // never change task state but share the monotonic sequence, so a watcher
  // cursor stays valid across both kinds of journal record.
  const notice = (task, kind, extra = {}) => {
    const state = task ? manifest.tasks[task.id] : null;
    manifest.seq = ++ctx.seq;
    const event = {
      seq: ctx.seq,
      taskId: task?.id ?? null,
      implementer: task?.implementer ?? null,
      workspace: task?.workspace ?? null,
      from: state?.status ?? null,
      to: kind,
      kind,
      at: new Date().toISOString(),
      ...extra,
    };
    appendFileSync(paths.journal, `${JSON.stringify(event)}\n`, 'utf8');
    persist();
    return event;
  };

  // One attempt's settled route is compared with the route the same session
  // held before it. A continued attempt resends no route flags, so a differing
  // result is the only local evidence of a switch: journal both ends once per
  // attempt (with routeKept) and keep the change visible in status.
  const recordRouteChange = (task, { attempt, digest, finishedAt }) => {
    const state = task ? manifest.tasks[task.id] : null;
    if (!state || state.routeChange?.attempt === attempt) return null;
    const history = [...(state.attempts ?? [])]
      .filter((entry) => entry.attempt !== attempt && entry.result);
    history.sort((a, b) => a.attempt - b.attempt);
    const previousRoute = history.length
      ? routeEnd(history[history.length - 1].result)
      : routeEnd(state.route);
    const expectedRoute = state.routeKept === true ? previousRoute : state.routeFlags;
    const change = routeChange(expectedRoute, digest);
    if (!change) return null;
    state.routeChange = {
      attempt,
      routeKept: state.routeKept === true,
      at: finishedAt,
      ...change,
    };
    notice(task, 'route_changed', {
      attempt,
      routeKept: state.routeKept === true,
      fromRoute: change.fromRoute,
      toRoute: change.toRoute,
      changed: change.changed,
    });
    return change;
  };

  // The four writers are the context's only executable surface: every owner
  // journals through them, and none of them keeps a private copy of the run
  // record or the sequence.
  ctx.persist = persist;
  ctx.persistTasks = persistTasks;
  ctx.transition = transition;
  ctx.notice = notice;
  ctx.recordRouteChange = recordRouteChange;
  ctx.updateRunningCards = syncRunningCards;
  ctx.cardHook = cardHook;

  return ctx;
}
