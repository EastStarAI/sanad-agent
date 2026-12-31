#!/usr/bin/env node
// Read-only timing report for delegated work.
//
// `task` mode reads the supervisor run records (manifest.json, tasks.json,
// events.jsonl, per-attempt result.json) and the shared test runner run records
// of one task pair and prints the D43 timing table. `calibrate` mode aggregates
// the timing tables of finished task files.
//
// It never writes to any input: no lock, no journal, no manifest update.

import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { execFileSync } from 'node:child_process';

const HELP = `Usage:
  node timing-report.mjs task --run <run-dir> --task <task-id> [--task <id>...] [options]
  node timing-report.mjs calibrate [--tasks-dir <dir>...] [--json]

task options:
  --run <dir>          Supervisor run directory (required)
  --task <id>          Task id in that run; repeat for a task pair (required)
  --runs-file <file>   Shared test runner records (default: $HOME/.sanad/dev/test-runner/runs.jsonl)
  --task-file <file>   Task file with the estimate and the Timing table (estimate vs actual)
  --workspace <dir>    Git checkout used for the actual line count (default: a recorded task workspace)
  --json               Print a machine-readable record instead of Markdown

calibrate options:
  --tasks-dir <dir>    Directory to scan; repeatable (default: docs/plans/tasks/done)
  --json               Print a machine-readable record instead of Markdown

Wait reasons are the fixed D43 list: provider limit or slowness, seat wait,
test-queue wait, owner decision, resources or environment, rework round; an
unmapped gap is "unclassified" and is never guessed.`;

const WAIT_REASONS = [
  'provider limit or slowness',
  'seat wait',
  'test-queue wait',
  'owner decision',
  'resources or environment',
  'rework round',
  'unclassified',
];

const PROVIDER_CAUSES = new Set([
  'rate_limit',
  'upstream_rate_limit',
  'overloaded',
  'provider_timeout',
  'provider_quota',
  'quota',
  'usage_limit',
]);

const ENVIRONMENT_CAUSES = new Set([
  'network_error',
  'session_unreadable',
  'worker_group_alive',
  'daemon_restart',
  'disk_full',
  'environment',
  'resource',
]);

const TERMINAL_STATES = new Set([
  'completed',
  'failed',
  'blocked',
  'timeout',
  'aborted',
  'interrupted',
  'cancelled',
  'incomplete',
  'needs_review',
  'follow_lost',
]);

const WAIT_STATES = new Set(['retrying', 'waiting', 'blocked', 'needs_input', 'needs_permission']);
// `resuming` is a live turn too: a wait ends when the session resumes.
const ACTIVE_STATES = new Set(['running', 'resumed', 'resuming']);

// The journal records a transition and the manifest records an attempt start
// independently, so their timestamps differ by a few milliseconds.
const START_TOLERANCE_MS = 5000;

const ROLE_NAMES = {
  write: 'writer',
  writer: 'writer',
  review: 'reviewer',
  reviewer: 'reviewer',
  study: 'study',
  critic: 'critic',
  test: 'tester',
  tests: 'tester',
  tester: 'tester',
  plan: 'planner',
  planner: 'planner',
  merge: 'merge',
  browser: 'browser',
  board: 'board',
};

function fail(message) {
  process.stderr.write(`timing-report: ${message}\n`);
  process.exit(64);
}

function readText(file) {
  try {
    return fs.readFileSync(file, 'utf8');
  } catch {
    return null;
  }
}

function readJson(file) {
  const text = readText(file);
  if (text === null) return null;
  try {
    return JSON.parse(text);
  } catch {
    return null;
  }
}

function readJsonLines(file) {
  const text = readText(file);
  if (text === null) return [];
  const records = [];
  for (const line of text.split('\n')) {
    if (!line.trim()) continue;
    try {
      records.push(JSON.parse(line));
    } catch {
      // A torn last line of a live journal is ignored, never guessed.
    }
  }
  return records;
}

function toMs(value) {
  if (typeof value === 'number' && Number.isFinite(value)) return value;
  if (typeof value !== 'string' || !value) return null;
  const ms = Date.parse(value);
  return Number.isNaN(ms) ? null : ms;
}

function minutes(ms) {
  return Math.round((ms / 60000) * 10) / 10;
}

function formatMinutes(ms) {
  return ms === null || ms === undefined ? '-' : minutes(ms).toFixed(1);
}

function git(cwd, args) {
  try {
    return execFileSync('git', args, {
      cwd,
      encoding: 'utf8',
      stdio: ['ignore', 'pipe', 'ignore'],
    }).trim();
  } catch {
    return null;
  }
}

function roleOf(taskId) {
  const prefix = String(taskId).split('-')[0].toLowerCase();
  return ROLE_NAMES[prefix] ?? prefix;
}

function isReviewRole(taskId) {
  return roleOf(taskId) === 'reviewer';
}

function mapCause(cause, state) {
  if (state === 'needs_input' || state === 'needs_permission') return 'owner decision';
  if (!cause) return 'unclassified';
  if (PROVIDER_CAUSES.has(cause)) return 'provider limit or slowness';
  if (ENVIRONMENT_CAUSES.has(cause)) return 'resources or environment';
  return 'unclassified';
}

function reasonRank(reason) {
  const index = WAIT_REASONS.indexOf(reason);
  return index === -1 ? WAIT_REASONS.length : index;
}

function argValue(argv, index, flag) {
  const value = argv[index + 1];
  if (value === undefined || value.startsWith('--')) fail(`${flag} needs a value`);
  return value;
}

function parseArgs(argv) {
  const options = {
    mode: argv[0],
    run: null,
    tasks: [],
    runsFile: null,
    taskFile: null,
    workspace: null,
    tasksDirs: [],
    json: false,
  };
  if (options.mode !== 'task' && options.mode !== 'calibrate') {
    fail(`unknown mode "${options.mode ?? ''}" (use task or calibrate)`);
  }
  for (let i = 1; i < argv.length; i += 1) {
    const arg = argv[i];
    if (arg === '--run') {
      options.run = argValue(argv, i, arg);
      i += 1;
    } else if (arg === '--task') {
      options.tasks.push(argValue(argv, i, arg));
      i += 1;
    } else if (arg === '--runs-file') {
      options.runsFile = argValue(argv, i, arg);
      i += 1;
    } else if (arg === '--task-file') {
      options.taskFile = argValue(argv, i, arg);
      i += 1;
    } else if (arg === '--workspace') {
      options.workspace = argValue(argv, i, arg);
      i += 1;
    } else if (arg === '--tasks-dir') {
      options.tasksDirs.push(argValue(argv, i, arg));
      i += 1;
    } else if (arg === '--json') {
      options.json = true;
    } else if (arg === '--help' || arg === '-h') {
      process.stdout.write(`${HELP}\n`);
      process.exit(0);
    } else {
      fail(`unknown option "${arg}"`);
    }
  }
  if (options.mode === 'task') {
    if (!options.run) fail('task mode needs --run <run-dir>');
    if (options.tasks.length === 0) fail('task mode needs at least one --task <task-id>');
  }
  return options;
}

function loadRun(runDir) {
  const manifest = readJson(path.join(runDir, 'manifest.json'));
  if (!manifest) fail(`no readable manifest.json in ${runDir}`);
  const spec = readJson(path.join(runDir, 'tasks.json')) ?? { tasks: [] };
  const specById = new Map();
  for (const entry of spec.tasks ?? []) specById.set(entry.id, entry);
  const eventsByTask = new Map();
  for (const event of readJsonLines(path.join(runDir, 'events.jsonl'))) {
    if (!event || typeof event.taskId !== 'string') continue;
    if (!eventsByTask.has(event.taskId)) eventsByTask.set(event.taskId, []);
    eventsByTask.get(event.taskId).push(event);
  }
  for (const events of eventsByTask.values()) {
    events.sort((a, b) => (a.seq ?? 0) - (b.seq ?? 0));
  }
  return { manifest, specById, eventsByTask };
}

function attemptList(task) {
  const attempts = Array.isArray(task.attempts) ? [...task.attempts] : [];
  attempts.sort((a, b) => (a.attempt ?? 0) - (b.attempt ?? 0));
  if (attempts.length === 0 && task.startedAt) {
    attempts.push({
      attempt: 1,
      startedAt: task.startedAt,
      finishedAt: task.finishedAt,
      status: task.status,
      cause: task.cause ?? null,
      result: task.result ?? null,
    });
  }
  return attempts.map((attempt, index) => ({
    attempt: attempt.attempt ?? index + 1,
    start: toMs(attempt.startedAt),
    finish: toMs(attempt.finishedAt),
    status: attempt.status ?? null,
    cause: attempt.cause ?? null,
    result: attempt.result ?? null,
  }));
}

// Wait intervals inside one attempt, from the run journal. Each interval keeps
// the reason of the event that opened it: a later event never relabels an
// earlier unknown wait, and a wait ends when the turn resumes.
function waitIntervals(events, attemptStart, attemptEnd) {
  const intervals = [];
  let open = null;
  for (const event of events) {
    const at = toMs(event.at);
    if (at === null) continue;
    if (at < attemptStart) continue;
    if (attemptEnd !== null && at > attemptEnd) break;
    const state = event.to;
    if (WAIT_STATES.has(state)) {
      if (open) {
        open.end = at;
        intervals.push(open);
      }
      open = { start: at, end: null, reason: mapCause(event.cause, state), cause: event.cause ?? null };
    } else if (open && (ACTIVE_STATES.has(state) || TERMINAL_STATES.has(state))) {
      open.end = at;
      intervals.push(open);
      open = null;
    }
  }
  if (open) {
    open.end = attemptEnd ?? open.start;
    intervals.push(open);
  }
  return intervals.filter((interval) => interval.end !== null && interval.end > interval.start);
}

// The queued-to-start gap of this attempt, and only when the queue entry is
// affirmative seat evidence: this attempt's own enqueue, with nothing but the
// attempt's own start after it. The launcher also re-queues a task for a
// daemon-launch retry (`cause: daemon_unavailable`, `launchRetryAt`, a
// `launch_retry` notice); that backoff proves no seat contention, so the
// interval is reported as unclassified instead of as a seat wait. The journal's
// `running` record and the manifest `startedAt` are sampled independently, so
// the start is correlated within START_TOLERANCE_MS instead of requiring exact
// equality.
function seatWait(events, attempt, previousFinish) {
  let queued = null;
  for (const event of events) {
    const at = toMs(event.at);
    if (at === null || at > attempt.start + START_TOLERANCE_MS) continue;
    if (event.to === 'queued') queued = { at, seq: event.seq ?? 0, event };
  }
  if (!queued) return { ms: 0, from: null, reason: null };
  if (previousFinish !== null && queued.at < previousFinish) return { ms: 0, from: null, reason: null };
  let startAt = attempt.start;
  let launchRetry = queued.event.cause === 'daemon_unavailable' || queued.event.launchRetryAt != null;
  for (const event of events) {
    const at = toMs(event.at);
    if (at === null || at < queued.at) continue;
    if (at > attempt.start + START_TOLERANCE_MS) break;
    if ((event.seq ?? 0) <= queued.seq) continue;
    if (event.kind === 'launch_retry') {
      launchRetry = true;
      continue;
    }
    if (event.to === 'queued') {
      launchRetry = launchRetry || event.cause === 'daemon_unavailable' || event.launchRetryAt != null;
      continue;
    }
    if (event.kind) continue;
    if (ACTIVE_STATES.has(event.to) && Math.abs(at - attempt.start) <= START_TOLERANCE_MS) {
      startAt = at;
      break;
    }
    // Another state change sits between this queue entry and the attempt
    // start: the queue entry is not this attempt's seat evidence.
    return { ms: Math.max(0, attempt.start - queued.at), from: queued.at, reason: 'unclassified' };
  }
  return {
    ms: Math.max(0, startAt - queued.at),
    from: queued.at,
    reason: launchRetry ? 'unclassified' : 'seat wait',
  };
}

// Waits between two attempts: a continuation marker is a rework round, a fresh
// queue entry is a seat wait, and every other part of the gap stays
// unclassified instead of being dropped or guessed.
function betweenAttemptWaits(events, previousFinish, attempt) {
  if (previousFinish === null || attempt.start === null) return [];
  const waits = [];
  let cursor = previousFinish;
  let marker = null;
  for (const event of events) {
    const at = toMs(event.at);
    if (at === null || at < previousFinish || at > attempt.start) continue;
    if (event.to === 'continue_requested' && marker === null) marker = at;
  }
  if (marker !== null) {
    waits.push({ reason: 'rework round', ms: Math.max(0, marker - cursor) });
    cursor = marker;
  }
  const seat = seatWait(events, attempt, previousFinish);
  if (seat.from !== null && seat.from >= cursor) {
    if (seat.from > cursor) waits.push({ reason: 'unclassified', ms: seat.from - cursor });
    waits.push({ reason: seat.reason, ms: seat.ms });
  } else if (attempt.start > cursor) {
    waits.push({ reason: 'unclassified', ms: attempt.start - cursor });
  }
  return waits.filter((wait) => wait.ms > 1000);
}

function overlap(ms, start, end) {
  if (start === null || end === null) return 0;
  return Math.max(0, Math.min(end, ms.end ?? end) - Math.max(start, ms.start));
}

function firstText(...values) {
  for (const value of values) {
    if (typeof value === 'string' && value.trim()) return value.trim();
  }
  return null;
}

// One route as the producer records it. A `route_changed` notice carries
// `providerInstanceId`, and a terminal result may carry `provider_instance_id`
// (new) or `provider` (legacy). They are normalised to one identity; the legacy
// provider name is only a fallback, so an instance-only switch never collapses
// into one label.
function routeParts(route) {
  if (!route) return null;
  if (typeof route === 'string') {
    const text = route.trim();
    return text ? { provider: null, providerIsInstance: false, model: text } : null;
  }
  if (typeof route !== 'object') return null;
  const providerInstance = firstText(route.providerInstanceId, route.provider_instance_id);
  const provider = firstText(providerInstance, route.provider, route.modelProvider, route.model_provider);
  const model = firstText(route.model, route.modelId, route.model_id);
  if (!provider && !model) return null;
  return { provider, providerIsInstance: providerInstance !== null, model };
}

function routeLabel(route) {
  const parts = routeParts(route);
  if (!parts) return null;
  return [parts.provider, parts.model].filter(Boolean).join('/');
}

// A route change is proven only by a different model or by two different
// provider instance ids. A legacy provider name and an instance id cannot be
// compared, so their mismatch alone is not a change; evidence labels (observed,
// terminal) never take part in the comparison.
function sameRoute(a, b) {
  if (!a || !b) return false;
  if (a.model && b.model && a.model !== b.model) return false;
  if (a.provider && b.provider && a.provider !== b.provider && a.providerIsInstance && b.providerIsInstance) {
    return false;
  }
  return true;
}

// Attempt-scoped route evidence only: the route_changed notices recorded inside
// the attempt window and the attempt's own terminal result. The task-level route
// snapshot and the task args are mutable requests, never evidence of execution.
function attemptRoute(events, attempt) {
  const observed = [];
  for (const event of events) {
    if (event.kind !== 'route_changed') continue;
    const at = toMs(event.at);
    if (at === null) continue;
    if (attempt.start !== null && at < attempt.start) continue;
    if (attempt.finish !== null && at > attempt.finish) continue;
    for (const route of [event.fromRoute, event.toRoute]) {
      const parts = routeParts(route);
      if (!parts) continue;
      if (observed.length === 0 || !sameRoute(observed[observed.length - 1], parts)) observed.push(parts);
    }
  }
  // The attempt record stores the route it ended on (the worker writes the
  // result digest at settlement). Every attempt of a task shares one live
  // result.json, so the file can only prove the last attempt's route: it is read
  // only for an older record that stored none.
  const stored = routeParts(attempt.result);
  const result = stored ? null : (attempt.result?.path ? readJson(attempt.result.path) : null);
  const terminal = stored ?? (result ? routeParts(result) ?? routeParts(result.route) : null);
  if (observed.length > 0) {
    let model = observed.map((parts) => routeLabel(parts)).join(' → ');
    if (terminal && !sameRoute(observed[observed.length - 1], terminal)) {
      model += ` → ${routeLabel(terminal)} (terminal)`;
      return { model, evidence: 'observed', first: observed[0], last: terminal };
    }
    return { model, evidence: 'observed', first: observed[0], last: observed[observed.length - 1] };
  }
  if (terminal) {
    return { model: `${routeLabel(terminal)} (terminal)`, evidence: 'terminal', first: terminal, last: terminal };
  }
  return { model: 'unknown', evidence: 'unknown', first: null, last: null };
}

function taskRows(run, taskId) {
  const entry = run.manifest.tasks?.[taskId];
  const events = run.eventsByTask.get(taskId) ?? [];
  if (!entry) {
    return [{ role: roleOf(taskId), model: '-', activeMs: null, waiting: [], note: 'no task record in this run' }];
  }
  const attempts = attemptList(entry);
  const review = isReviewRole(taskId);
  const reviewTaskCount = Object.keys(run.manifest.tasks ?? {}).filter((id) => isReviewRole(id)).length;
  const rows = [];
  let previousFinish = null;
  let previousRoute = null;
  attempts.forEach((attempt) => {
    if (attempt.start === null) return;
    const finish = attempt.finish ?? attempt.start;
    const waits = waitIntervals(events, attempt.start, finish);
    const activeMs = Math.max(0, finish - attempt.start - waits.reduce((total, wait) => total + (wait.end - wait.start), 0));
    const waiting = [];
    if (attempt.attempt === 1) {
      const seat = seatWait(events, attempt, null);
      if (seat.ms > 1000) waiting.push({ reason: seat.reason, ms: seat.ms });
    } else {
      waiting.push(...betweenAttemptWaits(events, previousFinish, attempt));
    }
    for (const wait of waits) waiting.push({ reason: wait.reason, ms: wait.end - wait.start, cause: wait.cause });
    const noteParts = [];
    for (const wait of waiting) {
      if (wait.cause && wait.reason === 'unclassified') noteParts.push(`cause ${wait.cause}`);
    }
    const route = attemptRoute(events, attempt);
    let routeChange = null;
    const changedTo =
      route.first && !sameRoute(previousRoute, route.first)
        ? route.first
        : route.last && !sameRoute(previousRoute, route.last)
          ? route.last
          : null;
    if (review && previousRoute && changedTo) {
      // A review round runs in its own row, so the change between rounds is
      // named here; a different evidence label for the same route is not one.
      routeChange = { from: routeLabel(previousRoute), to: routeLabel(changedTo) };
      noteParts.push(`route changed from ${routeChange.from} to ${routeChange.to}`);
    }
    if (route.evidence === 'terminal') noteParts.push('route terminal-only');
    if (route.evidence === 'unknown') noteParts.push('route unknown');
    const role = review ? `reviewer r${attempt.attempt}` : roleOf(taskId);
    const label = review && reviewTaskCount > 1 ? `${role} [${taskId}]` : role;
    rows.push({
      role: label,
      model: route.model,
      attempts: [{ attempt: attempt.attempt, model: route.model, evidence: route.evidence }],
      routeFirst: route.first,
      routeLast: route.last,
      routeChanged: routeChange !== null,
      routeChange,
      activeMs,
      waiting,
      note: noteParts.join('; '),
    });
    previousFinish = finish;
    previousRoute = route.last ?? previousRoute;
  });
  if (rows.length === 0) {
    rows.push({ role: roleOf(taskId), model: '-', activeMs: null, waiting: [], note: 'task did not start' });
  }
  if (!review && rows.length > 1) {
    // One row per non-review role: the D43 table names the writer once, so the
    // note keeps each attempt's own route and flags a change between attempts.
    const models = [...new Set(rows.map((row) => row.model))];
    const attemptNotes = rows.map((row) => `attempt ${row.attempts[0].attempt}: ${row.model}`);
    const causes = [...new Set(rows.flatMap((row) => (row.note ? [row.note] : [])))];
    let routeChange = null;
    for (let index = 1; index < rows.length && routeChange === null; index += 1) {
      const before = rows[index - 1].routeLast;
      const after = rows[index].routeFirst;
      if (before && after && !sameRoute(before, after)) {
        routeChange = { from: routeLabel(before), to: routeLabel(after) };
      }
    }
    return [
      {
        role: rows[0].role,
        model: models.join(' → '),
        attempts: rows.flatMap((row) => row.attempts),
        routeChanged: routeChange !== null,
        routeChange,
        activeMs: rows.reduce((total, row) => total + (row.activeMs ?? 0), 0),
        waiting: rows.flatMap((row) => row.waiting),
        note: [models.length > 1 ? attemptNotes.join('; ') : `${rows.length} attempts`, ...causes].join('; '),
      },
    ];
  }
  return rows;
}

function resolveRunsFile(explicit) {
  if (explicit) return explicit;
  const home = os.homedir();
  return home ? path.join(home, '.sanad', 'dev', 'test-runner', 'runs.jsonl') : null;
}

function canonicalPath(value) {
  const absolute = path.resolve(String(value));
  try {
    return fs.realpathSync(absolute);
  } catch {
    return absolute;
  }
}

function loadTestRuns(runsFile) {
  if (!runsFile) return [];
  const text = readText(runsFile);
  if (text === null) return [];
  const runs = [];
  for (const line of text.split('\n')) {
    const trimmed = line.trim();
    if (!trimmed) continue;
    let record;
    try {
      record = JSON.parse(trimmed);
    } catch {
      continue;
    }
    if (!record || typeof record !== 'object' || Array.isArray(record)) continue;
    runs.push(record);
  }
  return runs;
}

function queueRow(run, taskIds, runsFile) {
  const runs = loadTestRuns(runsFile);
  if (runs.length === 0) {
    return {
      role: 'test queue',
      model: '-',
      activeMs: null,
      waiting: [],
      count: 0,
      slowestMs: null,
      slowestTest: null,
      note: 'no run records found',
    };
  }
  const branches = new Set();
  const worktrees = new Set();
  let windowStart = null;
  let windowEnd = null;
  for (const taskId of taskIds) {
    const entry = run.manifest.tasks?.[taskId];
    if (!entry) continue;
    if (entry.workspace) worktrees.add(canonicalPath(entry.workspace));
    if (entry.workspace && fs.existsSync(entry.workspace)) {
      const branch = git(entry.workspace, ['rev-parse', '--abbrev-ref', 'HEAD']);
      if (branch && branch !== 'HEAD') branches.add(branch);
    }
    const taskFinish = toMs(entry.finishedAt);
    for (const attempt of attemptList(entry)) {
      if (attempt.start === null) continue;
      windowStart = windowStart === null ? attempt.start : Math.min(windowStart, attempt.start);
      const finish = attempt.finish ?? taskFinish ?? Date.now();
      windowEnd = windowEnd === null ? finish : Math.max(windowEnd, finish);
    }
  }
  const matched = [];
  for (const record of runs) {
    const slot = toMs(record.ts_slot);
    const started = toMs(record.ts_start);
    const ended = toMs(record.ts_end);
    const runStart = started ?? slot;
    const runEnd = ended ?? slot;
    if (runStart === null || runEnd === null) continue;
    if (windowStart === null || windowEnd === null) continue;
    const overlaps = runStart <= windowEnd && runEnd >= windowStart;
    if (!overlaps) continue;
    let basis = null;
    // Branch identity wins when both sides know it; a record or task without a
    // branch falls back to the canonical worktree.
    if (branches.size > 0 && record.branch) {
      if (branches.has(String(record.branch))) basis = 'branch';
    } else if (worktrees.size > 0 && record.worktree) {
      if (worktrees.has(canonicalPath(record.worktree))) basis = 'worktree';
    } else if (branches.size === 0 && worktrees.size === 0) {
      basis = 'time overlap (identity unknown)';
    }
    if (basis) matched.push({ record, basis });
  }
  if (matched.length === 0) {
    return {
      role: 'test queue',
      model: '-',
      activeMs: null,
      waiting: [],
      count: 0,
      slowestMs: null,
      slowestTest: null,
      note: 'no matching run records',
    };
  }
  let runningMs = 0;
  let waitMs = 0;
  let slowestMs = null;
  let slowestTest = null;
  const bases = new Set();
  for (const { record, basis } of matched) {
    bases.add(basis);
    const duration = Number(record.duration_ms ?? 0);
    const wait = Number(record.wait_ms ?? 0);
    if (Number.isFinite(duration) && duration > 0) runningMs += duration;
    if (Number.isFinite(wait) && wait > 0) waitMs += wait;
    const name = typeof record.tests === 'string' && record.tests ? record.tests : '(unknown test)';
    if (slowestMs === null || duration > slowestMs) {
      slowestMs = duration;
      slowestTest = name;
    }
  }
  const count = matched.length;
  const waiting = waitMs > 0 ? [{ reason: 'test-queue wait', ms: waitMs }] : [];
  return {
    role: 'test queue',
    model: '-',
    activeMs: runningMs,
    waiting,
    count,
    slowestMs,
    slowestTest,
    note:
      `${count} ${count === 1 ? 'test' : 'tests'}, slowest ${formatMinutes(slowestMs)}m ` +
      `(${slowestTest}); matched by ${[...bases].join(', ')}`,
  };
}

function parseDurationMinutes(value) {
  if (value === null || value === undefined) return null;
  const text = String(value).trim().toLowerCase();
  if (!text) return null;
  let minutesTotal = 0;
  let matched = false;
  const pattern = /(\d+(?:\.\d+)?)\s*(h|m)/g;
  let match;
  while ((match = pattern.exec(text)) !== null) {
    matched = true;
    minutesTotal += Number(match[1]) * (match[2] === 'h' ? 60 : 1);
  }
  return matched ? minutesTotal : null;
}

function parseFrontmatter(text) {
  const fields = {};
  if (!text || !text.startsWith('---')) return fields;
  const end = text.indexOf('\n---', 3);
  if (end === -1) return fields;
  for (const line of text.slice(3, end).split('\n')) {
    const match = /^([A-Za-z_][A-Za-z0-9_]*):\s*(.*)$/.exec(line);
    if (!match) continue;
    let value = match[2].trim();
    if ((value.startsWith('"') && value.endsWith('"')) || (value.startsWith("'") && value.endsWith("'"))) {
      value = value.slice(1, -1);
    }
    fields[match[1]] = value;
  }
  return fields;
}

function parseTimingSection(text) {
  if (!text) return { rows: [], summary: null };
  const lines = text.split('\n');
  let start = -1;
  for (let i = 0; i < lines.length; i += 1) {
    if (/^##\s+Timing\s*$/.test(lines[i].trim())) {
      start = i + 1;
      break;
    }
  }
  if (start === -1) return { rows: [], summary: null };
  const rows = [];
  let summary = null;
  for (let i = start; i < lines.length; i += 1) {
    const line = lines[i].trim();
    if (line.startsWith('## ')) break;
    if (line.startsWith('Estimate vs actual:')) {
      summary = line;
      continue;
    }
    if (!line.startsWith('|')) continue;
    const cells = line.split('|').slice(1, -1).map((cell) => cell.trim());
    if (cells.length < 4) continue;
    if (/^role$/i.test(cells[0]) || /^-+$/.test(cells[0])) continue;
    const active = Number(cells[2]);
    const waiting = Number(cells[3]);
    if (!Number.isFinite(active) && !Number.isFinite(waiting)) continue;
    rows.push({
      role: cells[0],
      model: cells[1],
      activeMin: Number.isFinite(active) ? active : 0,
      waitingMin: Number.isFinite(waiting) ? waiting : 0,
      reason: cells[4] ?? '',
      note: cells[5] ?? '',
    });
  }
  return { rows, summary };
}

function taskWindow(run, taskId) {
  const events = run.eventsByTask.get(taskId) ?? [];
  let start = null;
  let end = null;
  for (const event of events) {
    const at = toMs(event.at);
    if (at === null) continue;
    if (start === null && (event.to === 'queued' || event.to === 'running')) start = at;
    if (TERMINAL_STATES.has(event.to)) end = end === null ? at : Math.max(end, at);
  }
  const entry = run.manifest.tasks?.[taskId];
  if (entry) {
    for (const attempt of attemptList(entry)) {
      if (attempt.start !== null) start = start === null ? attempt.start : Math.min(start, attempt.start);
      if (attempt.finish !== null) end = end === null ? attempt.finish : Math.max(end, attempt.finish);
    }
  }
  return { start, end };
}

function estimateLine(options, run, taskIds, estimates) {
  let wallStart = null;
  let wallEnd = null;
  for (const taskId of taskIds) {
    const window = taskWindow(run, taskId);
    if (window.start !== null) wallStart = wallStart === null ? window.start : Math.min(wallStart, window.start);
    if (window.end !== null) wallEnd = wallEnd === null ? window.end : Math.max(wallEnd, window.end);
  }
  const wallMs = wallStart !== null && wallEnd !== null ? wallEnd - wallStart : null;
  const reviewRounds = taskIds.reduce((count, taskId) => {
    if (!isReviewRole(taskId)) return count;
    const entry = run.manifest.tasks?.[taskId];
    return count + (entry ? attemptList(entry).length : 0);
  }, 0);
  const estimateTime = estimates.time === null ? '-' : `${estimates.time}m`;
  const estimateLines = estimates.lines === null ? '-' : String(estimates.lines);
  const estimateWeight = estimates.weight === null ? '-' : String(estimates.weight);
  const actualLines = estimates.actualLines === null ? '-' : String(estimates.actualLines);
  const actualWeight = estimates.reestimateWeight === null ? '-' : String(estimates.reestimateWeight);
  const wall = wallMs === null ? '-' : `${minutes(wallMs)}m`;
  return (
    `Estimate vs actual: time ${estimateTime} vs ${wall} wall; ` +
    `lines ${estimateLines} vs ${actualLines}; weight ${estimateWeight} vs ${actualWeight}; ` +
    `review rounds ${reviewRounds}`
  );
}

function actualLineCount(workspace, baseRef) {
  if (!workspace || !baseRef || !fs.existsSync(workspace)) return null;
  const mergeBase = git(workspace, ['merge-base', 'HEAD', baseRef]);
  if (!mergeBase) return null;
  const numstat = git(workspace, ['diff', '--numstat', mergeBase, 'HEAD']);
  if (!numstat) return null;
  let total = 0;
  for (const line of numstat.split('\n')) {
    const [added, removed] = line.split('\t');
    if (added === '-' || removed === '-') continue;
    total += Number(added) + Number(removed);
  }
  return total;
}

function renderRow(row, index) {
  const reasons = [...new Set(row.waiting.map((wait) => wait.reason))].sort((a, b) => reasonRank(a) - reasonRank(b));
  const waitingMs = row.waiting.reduce((total, wait) => total + wait.ms, 0);
  const notes = [];
  if (row.note) notes.push(row.note);
  const byReason = new Map();
  for (const wait of row.waiting) {
    byReason.set(wait.reason, (byReason.get(wait.reason) ?? 0) + wait.ms);
  }
  for (const reason of reasons) {
    if (row.waiting.length > 1) notes.push(`${reason} ${minutes(byReason.get(reason))}m`);
  }
  return (
    `| ${row.role} | ${row.model} | ${formatMinutes(row.activeMs)} | ` +
    `${row.activeMs === null && row.waiting.length === 0 ? '-' : formatMinutes(waitingMs)} | ` +
    `${reasons.length ? reasons.join(', ') : '-'} | ${notes.join('; ') || '-'} |`
  );
}

function taskReport(options) {
  const run = loadRun(options.run);
  const rows = [];
  for (const taskId of options.tasks) rows.push(...taskRows(run, taskId));
  rows.push(queueRow(run, options.tasks, resolveRunsFile(options.runsFile)));

  let estimates = { time: null, lines: null, weight: null, reestimateWeight: null, actualLines: null };
  if (options.taskFile) {
    const text = readText(options.taskFile);
    if (text === null) fail(`cannot read task file ${options.taskFile}`);
    const fields = parseFrontmatter(text);
    const workspace =
      options.workspace ??
      options.tasks
        .map((taskId) => run.manifest.tasks?.[taskId]?.workspace)
        .find((candidate) => candidate && fs.existsSync(candidate)) ??
      null;
    estimates = {
      time: parseDurationMinutes(fields.estimate_time),
      lines: fields.estimate_lines ? Number(fields.estimate_lines) : null,
      weight: fields.weight ? Number(fields.weight) : null,
      reestimateWeight: fields.reestimate_weight ? Number(fields.reestimate_weight) : null,
      actualLines: actualLineCount(workspace, fields.merge_into ?? null),
    };
  }
  const summary = estimateLine(options, run, options.tasks, estimates);

  if (options.json) {
    return `${JSON.stringify(
      {
        mode: 'task',
        run: options.run,
        tasks: options.tasks,
        rows: rows.map((row) => ({
          role: row.role,
          model: row.model,
          attempts: row.attempts ?? [],
          routeChanged: row.routeChanged ?? false,
          routeChange: row.routeChange ?? null,
          activeMin: row.activeMs === null ? null : minutes(row.activeMs),
          waitingMin: minutes(row.waiting.reduce((total, wait) => total + wait.ms, 0)),
          runningMs: row.activeMs === null ? 0 : Math.round(row.activeMs),
          waitingMs: Math.round(row.waiting.reduce((total, wait) => total + wait.ms, 0)),
          count: row.count ?? 0,
          slowestMs: row.slowestMs ?? null,
          slowestTest: row.slowestTest ?? null,
          waitReasons: [...new Set(row.waiting.map((wait) => wait.reason))].sort((a, b) => reasonRank(a) - reasonRank(b)),
          note: row.note,
        })),
        estimate: {
          time: estimates.time,
          lines: estimates.lines,
          weight: estimates.weight,
          actualLines: estimates.actualLines,
        },
      },
      null,
      2,
    )}\n`;
  }

  const lines = [];
  lines.push(`### Timing: ${options.tasks.join(', ')}`);
  lines.push('');
  lines.push('| Role | Model | Active min | Waiting min | Wait reason | Note |');
  lines.push('|---|---|---:|---:|---|---|');
  rows.forEach((row, index) => lines.push(renderRow(row, index)));
  lines.push('');
  lines.push(summary);
  return `${lines.join('\n')}\n`;
}

function collectTaskFiles(dirs) {
  const files = [];
  for (const dir of dirs) {
    if (!fs.existsSync(dir)) continue;
    for (const name of fs.readdirSync(dir).sort()) {
      const file = path.join(dir, name);
      if (fs.statSync(file).isFile() && name.endsWith('.md')) files.push(file);
    }
  }
  return files;
}

function median(values) {
  if (values.length === 0) return null;
  const sorted = [...values].sort((a, b) => a - b);
  const middle = Math.floor(sorted.length / 2);
  if (sorted.length % 2 === 1) return sorted[middle];
  return (sorted[middle - 1] + sorted[middle]) / 2;
}

function round1(value) {
  return value === null ? null : Math.round(value * 10) / 10;
}

function normaliseRole(role) {
  return String(role).replace(/\s+r\d+(\s+\[.*\])?$/, '').trim();
}

// The landing line records the wall result of the task: that, not the sum of the
// concurrent role rows, is the actual time calibration compares to the estimate.
function parseWallMinutes(summary) {
  if (!summary) return null;
  const match = /time\s+[^;]*?\bvs\s+([0-9.]+)\s*m\s+wall/i.exec(summary);
  return match ? Number(match[1]) : null;
}

function calibrateReport(options) {
  const dirs = options.tasksDirs.length ? options.tasksDirs : ['docs/plans/tasks/done'];
  const files = collectTaskFiles(dirs);
  const samples = [];
  for (const file of files) {
    const text = readText(file);
    if (!text) continue;
    const fields = parseFrontmatter(text);
    const timing = parseTimingSection(text);
    if (timing.rows.length === 0) continue;
    const weight = fields.weight ? Number(fields.weight) : null;
    const size = fields.size ?? null;
    const estimateMin = parseDurationMinutes(fields.estimate_time ?? fields.reestimate_time);
    const wallMin = parseWallMinutes(timing.summary);
    const roleMinutes = new Map();
    for (const row of timing.rows) {
      const role = normaliseRole(row.role);
      const minutesTotal = row.activeMin + row.waitingMin;
      roleMinutes.set(role, (roleMinutes.get(role) ?? 0) + minutesTotal);
    }
    samples.push({
      file,
      weight,
      size,
      estimateMin,
      wallMin,
      roles: Object.fromEntries([...roleMinutes].map(([role, value]) => [role, round1(value)])),
      reasons: timing.rows.flatMap((row) => String(row.reason).split(',').map((reason) => reason.trim())).filter((reason) => reason && reason !== '-'),
    });
  }

  const byWeight = new Map();
  for (const sample of samples) {
    if (sample.weight === null) continue;
    if (!byWeight.has(sample.weight)) byWeight.set(sample.weight, []);
    byWeight.get(sample.weight).push(sample);
  }
  const weightGroups = [...byWeight.entries()]
    .sort((a, b) => a[0] - b[0])
    .map(([weight, group]) => {
      const walls = group.map((sample) => sample.wallMin).filter((value) => value !== null);
      // Only a task with both a recorded wall result and an estimate is a
      // comparable pair; two of them are needed before a weight is labelled.
      const pairs = group.filter(
        (sample) => sample.wallMin !== null && sample.estimateMin !== null && sample.estimateMin > 0,
      );
      const ratio = median(pairs.map((sample) => sample.wallMin / sample.estimateMin));
      const roles = new Map();
      for (const sample of group) {
        for (const [role, value] of Object.entries(sample.roles)) {
          if (!roles.has(role)) roles.set(role, []);
          roles.get(role).push(value);
        }
      }
      return {
        weight,
        tasks: group.length,
        pairs: pairs.length,
        medianWall: round1(median(walls)),
        spread: walls.length ? [Math.min(...walls), Math.max(...walls)] : [null, null],
        medianRatio: round1(ratio),
        medianRatioRaw: ratio,
        roles: [...roles.entries()]
          .map(([role, values]) => ({
            role,
            median: round1(median(values)),
            spread: [Math.min(...values), Math.max(...values)],
          }))
          .sort((a, b) => (b.median ?? 0) - (a.median ?? 0)),
      };
    });

  // Thresholds apply to the unrounded ratio: display rounding never decides a label.
  const under = weightGroups.filter(
    (group) => group.pairs >= 2 && group.medianRatioRaw !== null && group.medianRatioRaw > 1.25,
  );
  const over = weightGroups.filter(
    (group) => group.pairs >= 2 && group.medianRatioRaw !== null && group.medianRatioRaw < 0.8,
  );
  const roleSpread = new Map();
  for (const group of weightGroups) {
    for (const role of group.roles) {
      if (!roleSpread.has(role.role)) roleSpread.set(role.role, []);
      roleSpread.get(role.role).push(role.spread[1] - role.spread[0]);
    }
  }
  const mostVariableRole =
    [...roleSpread.entries()].sort((a, b) => median(b[1]) - median(a[1]))[0]?.[0] ?? null;
  const reasonCounts = new Map();
  for (const sample of samples) {
    for (const reason of sample.reasons) reasonCounts.set(reason, (reasonCounts.get(reason) ?? 0) + 1);
  }

  if (options.json) {
    return `${JSON.stringify(
      {
        mode: 'calibrate',
        dirs,
        samples: samples.length,
        weights: weightGroups,
        underEstimatedWeights: under.map((group) => group.weight),
        overEstimatedWeights: over.map((group) => group.weight),
        mostVariableRole,
        waitReasons: Object.fromEntries([...reasonCounts].sort((a, b) => b[1] - a[1])),
      },
      null,
      2,
    )}\n`;
  }

  const lines = [];
  lines.push('### Calibration');
  lines.push('');
  if (samples.length === 0) {
    lines.push(`No timing tables found under ${dirs.join(', ')}; the coordinator fills them at landing.`);
    return `${lines.join('\n')}\n`;
  }
  lines.push(`${samples.length} task files with timing tables.`);
  lines.push('');
  lines.push('| Weight | Tasks | Median wall | Spread | Median wall/estimate |');
  lines.push('|---:|---:|---:|---|---:|');
  for (const group of weightGroups) {
    const spread = group.spread[0] === null ? '-' : `${group.spread[0]}–${group.spread[1]}m`;
    const wall = group.medianWall === null ? '-' : `${group.medianWall}m`;
    lines.push(`| ${group.weight} | ${group.tasks} | ${wall} | ${spread} | ${group.medianRatio ?? '-'} |`);
  }
  lines.push('');
  lines.push('| Weight | Role | Median min | Spread |');
  lines.push('|---:|---|---:|---|');
  for (const group of weightGroups) {
    for (const role of group.roles) {
      lines.push(`| ${group.weight} | ${role.role} | ${role.median}m | ${role.spread[0]}–${role.spread[1]}m |`);
    }
  }
  lines.push('');
  lines.push(
    under.length
      ? `Under-estimated: weight ${under.map((group) => `${group.weight} (${group.medianRatio}x)`).join(', ')}.`
      : 'Under-estimated: none with enough samples.',
  );
  lines.push(
    over.length
      ? `Over-estimated: weight ${over.map((group) => `${group.weight} (${group.medianRatio}x)`).join(', ')}.`
      : 'Over-estimated: none with enough samples.',
  );
  lines.push(`Most variable role: ${mostVariableRole ?? '-'}.`);
  return `${lines.join('\n')}\n`;
}

function main() {
  const options = parseArgs(process.argv.slice(2));
  const output = options.mode === 'task' ? taskReport(options) : calibrateReport(options);
  process.stdout.write(output);
}

main();
