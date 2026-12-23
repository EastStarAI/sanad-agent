// Shared primitives for the supervisor scripts.
//
// This is the bottom layer: the entrypoint and the command modules above it
// import from here, and none of them keeps a private copy of a primitive. That
// is what stops a command and a worker from disagreeing about a run path, a
// manifest field, or a timestamp.
//
// Three groups live here, each mechanical rather than policy:
//
// 1. Fail-fast primitives: `fail`, single-run resolution, and the seconds and
//    integer options. Every command reports a bad flag through the same exit
//    path.
// 2. The run record's addressing: `runPaths` and `taskRunPaths` derive every
//    path, `publicTask` projects one spec task into the manifest's task record,
//    and `loadManifest`/`requireTask` are the two ways it is read. The task's own
//    argument surface belongs to the same projection: `sessionPin` reads the
//    daemon session a task pins, `stripSessionArguments` removes it for
//    `--new-session`, and `effectiveTaskArgs` composes what is spawned.
// 3. Durable primitives and run facts: atomic JSON writes, the hash the
//    workspace registry keys an identity by, process liveness, and the
//    `result.json` digest a terminal task is reported from.
//
// Nothing here knows a command name, so every other script may import it.

import { createHash } from 'node:crypto';
import { existsSync, mkdirSync, readFileSync, renameSync, statSync, unlinkSync, writeFileSync } from 'node:fs';
import { dirname, join, resolve } from 'node:path';

import { TERMINAL_STATUSES } from './supervisor-events.mjs';

export function fail(message, code = 2) {
  process.stderr.write(`supervisor: ${message}\n`);
  process.exit(code);
}

export function singleRun(options, command) {
  if (options.runs.length > 1) fail(`${command} accepts a single --run`);
  if (!options.run) fail(`${command} requires --run`);
  return resolve(options.run);
}

// Fractional seconds are only useful for compressed-time tests; a run that
// wants the documented default simply omits the flag.
export function secondsOption(options, key, defaultMs, label) {
  if (options[key] == null) return defaultMs;
  const seconds = Number(options[key]);
  if (!Number.isFinite(seconds) || seconds < 0) fail(`${label} must be a non-negative number`);
  return Math.round(seconds * 1000);
}

// Compressed-time switches take milliseconds directly so a test can exercise a
// three-minute grace period in a fraction of a second.
export function integerOption(options, key, defaultValue, label, minimum = 0) {
  if (options[key] == null) return defaultValue;
  const value = Number(options[key]);
  if (!Number.isInteger(value) || value < minimum) {
    fail(`${label} must be an integer >= ${minimum}`);
  }
  return value;
}

export function readJson(path, label = path) {
  try {
    return JSON.parse(readFileSync(path, 'utf8'));
  } catch (error) {
    fail(`cannot read ${label}: ${error.message}`);
  }
}

// The run journal is one JSON event per line; a partially flushed trailing line
// is not an event yet. Null means the journal exists but could not be read, so
// a caller reporting counts can say "unknown" instead of zero.
export function readJournalEvents(journalPath) {
  if (!existsSync(journalPath)) return [];
  let content;
  try {
    content = readFileSync(journalPath, 'utf8');
  } catch {
    return null;
  }
  const events = [];
  for (const line of content.split(/\r?\n/)) {
    if (!line.trim()) continue;
    try {
      const event = JSON.parse(line);
      if (event && Number.isInteger(event.seq)) events.push(event);
    } catch {
      // A partially flushed trailing line is re-read on the next scan.
    }
  }
  return events;
}

// A request acknowledgement, a run completion, and a follow view are waited
// for event-first (a watcher) with this bounded rescan as the contract: a
// missed filesystem event must not strand the caller until its deadline.
export const WAIT_RESCAN_MS = 500;

export function sleepSync(milliseconds) {
  Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, milliseconds);
}

export function writeTextAtomic(path, text) {
  mkdirSync(dirname(path), { recursive: true });
  const temporary = `${path}.${process.pid}.tmp`;
  writeFileSync(temporary, text, 'utf8');
  const deadline = Date.now() + 2_000;
  while (true) {
    try {
      renameSync(temporary, path);
      return;
    } catch (error) {
      const transientWindowsContention = process.platform === 'win32'
        && ['EPERM', 'EACCES', 'EBUSY'].includes(error.code);
      if (!transientWindowsContention || Date.now() >= deadline) throw error;
      sleepSync(25);
    }
  }
}

export function writeJsonAtomic(path, value) {
  writeTextAtomic(path, `${JSON.stringify(value, null, 2)}\n`);
}

// A short-lived `wx` lockfile for machine-local JSON state shared by several
// supervisor processes. A dead holder or an old file is stale and cleared.
const FILE_LOCK_TIMEOUT_MS = 5_000;
const FILE_LOCK_RETRY_MS = 15;
const FILE_LOCK_STALE_PID_MIN_AGE_MS = 200;
const FILE_LOCK_STALE_AGE_MS = 10_000;

function fileLockIsStale(lockPath) {
  try {
    const ageMs = Date.now() - statSync(lockPath).mtimeMs;
    if (ageMs > FILE_LOCK_STALE_AGE_MS) return true;
    if (ageMs < FILE_LOCK_STALE_PID_MIN_AGE_MS) return false;
    const pid = Number(readFileSync(lockPath, 'utf8').trim());
    return Number.isInteger(pid) && pid > 0 && !processIsAlive(pid);
  } catch {
    return false;
  }
}

export function withFileLock(lockPath, fn, label = 'file lock') {
  mkdirSync(dirname(lockPath), { recursive: true });
  const deadline = Date.now() + FILE_LOCK_TIMEOUT_MS;
  while (true) {
    try {
      writeFileSync(lockPath, `${process.pid}\n`, { flag: 'wx', encoding: 'utf8' });
      break;
    } catch (error) {
      if (error?.code !== 'EEXIST') throw error;
      if (fileLockIsStale(lockPath)) {
        try { unlinkSync(lockPath); } catch {}
        continue;
      }
      if (Date.now() >= deadline) throw new Error(`timed out waiting for ${label} at ${lockPath}`);
      sleepSync(FILE_LOCK_RETRY_MS);
    }
  }
  try {
    return fn();
  } finally {
    try { unlinkSync(lockPath); } catch {}
  }
}

export function getArgValue(args, taskId, ...flags) {
  const values = [];
  for (let i = 0; i < args.length; i += 1) {
    for (const flag of flags) {
      if (args[i] === flag) {
        const value = args[i + 1];
        if (!value || value.startsWith('-')) {
          fail(`task ${taskId} ${flag} requires a value`);
        }
        values.push(value);
      } else if (args[i].startsWith(`${flag}=`)) {
        const value = args[i].slice(flag.length + 1);
        if (!value) fail(`task ${taskId} ${flag} requires a value`);
        values.push(value);
      }
    }
  }
  if (values.length > 1) {
    fail(`task ${taskId} contains duplicate ${flags[0]} values`);
  }
  return values[0] ?? null;
}

// A task either pins one daemon session (`--session <id>`, `-s <id>`,
// `--session=<id>`) or it starts a fresh one on every attempt. `id` is the pinned
// identifier; `pinned` also covers `--continue`, which resumes without naming an
// id. Reading and stripping the same three forms from one place is what keeps
// `--new-session` and the pin a session back into the task from disagreeing.
export function sessionPin(args) {
  const pinned = { id: null, pinned: false };
  if (!Array.isArray(args)) return pinned;
  for (let index = 0; index < args.length; index += 1) {
    const arg = args[index];
    if (arg === '--continue') return { id: null, pinned: true };
    if (arg === '--session' || arg === '-s') {
      const value = args[index + 1];
      const named = typeof value === 'string' && value.trim() && !value.startsWith('-')
        ? value.trim()
        : null;
      return { id: named, pinned: true };
    }
    if (arg.startsWith('--session=')) {
      const named = arg.slice('--session='.length).trim();
      return { id: named || null, pinned: true };
    }
  }
  return pinned;
}

// `--new-session` drops the session pins so the next attempt starts a fresh
// daemon session instead of resuming the finished one.
export function stripSessionArguments(args) {
  const stripped = [];
  for (let index = 0; index < args.length; index += 1) {
    const arg = args[index];
    if (arg === '--session' || arg === '-s') {
      index += 1;
      continue;
    }
    if (arg.startsWith('--session=') || arg === '--continue') continue;
    stripped.push(arg);
  }
  return stripped;
}

// The route flags a Sanad task declares. An existing session keeps the route the
// daemon currently holds, so `continue` reads, strips, and re-applies these in
// one owner instead of guessing at the argument list.
const ROUTE_FLAGS = [
  { flag: '--provider', key: 'provider' },
  { flag: '--model', key: 'model' },
  { flag: '--thinking-mode', key: 'thinkingMode' },
];

function emptyRoute() {
  return { provider: null, model: null, thinkingMode: null };
}

export function routeArguments(args) {
  const route = emptyRoute();
  if (!Array.isArray(args)) return route;
  for (let index = 0; index < args.length; index += 1) {
    const arg = args[index];
    for (const { flag, key } of ROUTE_FLAGS) {
      if (arg === flag) {
        const value = args[index + 1];
        if (typeof value === 'string' && value.trim() && !value.startsWith('-')) {
          route[key] = value.trim();
        }
        index += 1;
        break;
      }
      if (arg.startsWith(`${flag}=`)) {
        const value = arg.slice(flag.length + 1).trim();
        route[key] = value || null;
        break;
      }
    }
  }
  return route;
}

export function stripRouteArguments(args) {
  const stripped = [];
  for (let index = 0; index < args.length; index += 1) {
    const arg = args[index];
    if (ROUTE_FLAGS.some(({ flag }) => arg === flag)) {
      index += 1;
      continue;
    }
    if (ROUTE_FLAGS.some(({ flag }) => arg.startsWith(`${flag}=`))) continue;
    stripped.push(arg);
  }
  return stripped;
}

// Explicit route values replace every stored occurrence (space or `=` form), so
// an attempt never carries two values for the same flag.
export function withRouteArguments(args, route) {
  const explicit = ROUTE_FLAGS.filter(({ key }) => {
    const value = route?.[key];
    return typeof value === 'string' && value.length > 0;
  });
  if (!explicit.length) return [...args];
  const stripped = stripRouteArguments(args);
  for (const { flag, key } of explicit) stripped.push(flag, route[key]);
  return stripped;
}

// The arguments a task is actually spawned with: its declared ones plus the
// `--home` pin a managed custom Home injects.
export function effectiveTaskArgs(args, home) {
  return home ? [...args, '--home', home] : args;
}

export function runPaths(runDir) {
  return {
    manifest: join(runDir, 'manifest.json'),
    journal: join(runDir, 'events.jsonl'),
    tasks: join(runDir, 'tasks.json'),
    runningCards: join(runDir, 'running-cards.txt'),
    requests: join(runDir, 'requests'),
    supervisorLog: join(runDir, 'supervisor.log'),
  };
}

// Task artifacts live in the run directory. A remote `sanad-client` task
// streams its NDJSON lifecycle events and terminal `--json` envelope over
// stdout, so the relayed stdout log is both the observed timeline and the
// source of the captured result; `--out-dir` would only create remote files.
export function taskRunPaths(task, runDir) {
  const stdoutPath = join(runDir, `${task.id}.stdout.log`);
  const stderrPath = join(runDir, `${task.id}.stderr.log`);
  if (!task.remote) {
    return { stdoutPath, stderrPath, timelinePath: task.timelinePath, resultPath: task.resultPath };
  }
  return {
    stdoutPath,
    stderrPath,
    timelinePath: stdoutPath,
    resultPath: task.resultPath ?? join(runDir, `${task.id}.result.json`),
  };
}

export function withRunPaths(task, runDir) {
  return { ...task, ...taskRunPaths(task, runDir) };
}

export function publicTask(task, runDir, initialStatus = 'queued') {
  const derived = taskRunPaths(task, runDir);
  return {
    id: task.id,
    implementer: task.implementer,
    workspace: task.workspace,
    sourceRoot: task.sourceRoot ?? null,
    home: task.home ?? null,
    spawnCwd: task.spawnCwd ?? task.workspace,
    remote: task.remote ?? false,
    remoteDevice: task.remoteDevice ?? null,
    status: initialStatus,
    // The card numbers a task names and the role it runs as: the supervisor
    // forwards them to the machine's card hook and knows nothing else about them.
    cards: task.cards ?? [],
    role: task.role ?? null,
    ...(task.startAfter ? { startAfter: task.startAfter } : {}),
    pid: null,
    startedAt: null,
    finishedAt: null,
    exitCode: null,
    signal: null,
    resultPath: derived.resultPath,
    timelinePath: derived.timelinePath,
    briefPath: task.briefPath ?? null,
    timelineFormat: task.timelineFormat,
    stdoutPath: derived.stdoutPath,
    stderrPath: derived.stderrPath,
    knownIdentity: task.knownIdentity,
    identity: null,
    // A task is one identity with numbered attempts: every `continue` adds an
    // entry here and archives the previous attempt's artifacts.
    attempt: 1,
    attempts: [],
    // Retry bookkeeping: `retryEpisode` numbers each distinct block so a retry
    // that recovers the turn does not leave the next block with no budget.
    retryEpisode: 0,
    retryAttempts: [],
    launchRetries: [],
    nextRetryAt: null,
    retryExhaustedAt: null,
    autoRetry: task.autoRetry ?? null,
    sessionId: null,
    // The daemon session the task's own arguments pin, if any: every attempt of
    // the task then resumes that conversation instead of opening a new one. It is
    // a projection of `args`, so `--new-session` clears it with the pin itself.
    pinnedSessionId: sessionPin(task.args).id,
    lastProgressAt: null,
    progressStall: null,
    progressStallMs: task.progressStallMs ?? null,
  };
}

// Shared by launch and status. Report freshness is measured against this
// attempt's start without moving or deleting the coordinator's report.
export function startAfterVerdict(manifest, id) {
  const named = manifest.tasks?.[id];
  if (!named) return { reason: 'missing_task' };
  if (named.status !== 'completed') {
    return TERMINAL_STATUSES.has(named.status) || named.status === 'blocked'
      ? { reason: named.status }
      : {};
  }
  if (!named.briefPath) return { reason: 'no_report' };
  const path = join(dirname(named.briefPath), 'REPORT.md');
  try {
    const startedAt = parseIsoMillis(named.startedAt);
    const report = statSync(path);
    if (!report.isFile()) return { reason: 'no_report' };
    if ((startedAt == null && named.attempt > 1) || report.mtimeMs < (startedAt ?? 0)) {
      return { reason: 'stale_report' };
    }
    const first = readFileSync(path, 'utf8').split('\n', 1)[0].trim();
    return first === 'READY' ? { ready: true } : { reason: 'not_ready' };
  } catch {
    return { reason: 'no_report' };
  }
}

function firstNonEmptyLine(value) {
  if (typeof value !== 'string') return null;
  for (const line of value.split(/\r?\n/)) {
    const trimmed = line.trim();
    if (trimmed) return trimmed;
  }
  return null;
}

export function readResultDigest(resultPath) {
  if (!resultPath || !existsSync(resultPath)) return null;
  let result;
  try {
    result = JSON.parse(readFileSync(resultPath, 'utf8'));
  } catch {
    return null;
  }
  if (!result || typeof result !== 'object') return null;
  const pick = (...keys) => {
    for (const key of keys) {
      const value = result[key];
      if (typeof value === 'string' && value.trim()) return value.trim();
    }
    return null;
  };
  const summarySource = pick('summary', 'final_summary', 'finalSummary') ?? firstNonEmptyLine(result.text);
  const summary = summarySource
    ? (summarySource.replace(/\s+/g, ' ').trim().slice(0, 200) || null)
    : null;
  return {
    path: resultPath,
    status: typeof result.status === 'string' ? result.status : null,
    branch: pick('branch', 'git_branch'),
    headSha: pick('head_sha', 'headSha', 'sha'),
    prUrl: pick('pr_url', 'prUrl', 'pull_request_url'),
    summary,
    // The route the turn actually ran on: the adapter label, the precise
    // provider instance, and the model. A continued session keeps its stored
    // route, so a differing result here is the only local evidence of a switch.
    provider: pick('provider', 'provider_name'),
    providerInstanceId: pick('provider_instance_id', 'providerInstanceId'),
    model: pick('model', 'model_name'),
    // The attempt window is what tells a result of *this* task from a later
    // attempt that reused the same `--out-dir`.
    startedAt: pick('started_at', 'startedAt'),
    endedAt: pick('ended_at', 'endedAt'),
    exitCode: typeof result.exit_code === 'number'
      ? result.exit_code
      : (typeof result.exitCode === 'number' ? result.exitCode : null),
    // A worker that exits without writing a verdict still leaves its cause, and a
    // followed turn reuses it when the durable session does not report one.
    cause: pick('cause', 'error_cause', 'block_cause'),
    error: pick('error', 'error_message'),
  };
}

// The route a result, manifest state, or daemon projection names, normalized to
// the fields that identify it. The provider instance id is the precise
// identity; the adapter label is display only. Unknown dimensions are omitted,
// never present as null, so merging an end into a digest cannot erase a known
// field.
export function routeEnd(source) {
  if (!source || typeof source !== 'object') return null;
  const text = (...values) => {
    for (const value of values) {
      if (typeof value === 'string' && value.trim()) return value.trim();
    }
    return null;
  };
  const route = {};
  const provider = text(source.provider, source.providerName, source.provider_name);
  const providerInstanceId = text(source.providerInstanceId, source.provider_instance_id);
  const model = text(source.model, source.modelName, source.model_name);
  if (provider) route.provider = provider;
  if (providerInstanceId) route.providerInstanceId = providerInstanceId;
  if (model) route.model = model;
  return Object.keys(route).length ? route : null;
}

// Two route ends differ when a dimension both ends name disagrees. The provider
// is compared by instance id only: an adapter label and an instance id can name
// the same provider, so a label is never evidence of a switch.
export function routeChange(fromSource, toSource) {
  const fromRoute = routeEnd(fromSource);
  const toRoute = routeEnd(toSource);
  if (!fromRoute || !toRoute) return null;
  const changed = [];
  if (fromRoute.providerInstanceId && toRoute.providerInstanceId
    && fromRoute.providerInstanceId !== toRoute.providerInstanceId) changed.push('provider');
  if (fromRoute.model && toRoute.model
    && fromRoute.model.toLowerCase() !== toRoute.model.toLowerCase()) changed.push('model');
  return changed.length ? { fromRoute, toRoute, changed } : null;
}

export function sha256(value) {
  return createHash('sha256').update(value).digest('hex');
}

/**
 * Whether a `result.json` artifact belongs to this task's attempt.
 *
 * `continue` archives an attempt's artifacts, but two tasks may also be declared
 * with the same `--out-dir` (the live run4 evidence did exactly that). An
 * artifact that started after the task settled was produced by a later attempt,
 * so it is neither adopted as this task's outcome nor printed as its result.
 */
export function resultBelongsToTask(task, digest) {
  if (!digest) return false;
  const startedMs = parseIsoMillis(digest.startedAt);
  const finishedMs = parseIsoMillis(task?.finishedAt);
  if (startedMs == null || finishedMs == null) return true;
  return startedMs <= finishedMs;
}

/**
 * The result a followed task publishes for its own verdict.
 *
 * A followed turn has no worker artifact of its own: its outcome comes from the
 * durable session or from the operator, including the reason it is not a
 * completion. Recording one result object keeps the status line, `status
 * --json`, and the journal agreeing on the same status — a late worker artifact
 * can never be printed next to it as if the two described the same thing.
 */
export function applyVisibleResult(task, artifact) {
  if (!task) return 'none';
  if (task.follow?.resultSource === 'daemon_session' && task.resultSource === 'daemon_session') {
    if (artifact && artifact.status !== task.result?.status) {
      const changed = task.laterResult?.status !== artifact.status;
      task.laterResult = artifact;
      return changed ? 'later' : 'none';
    }
    return 'none';
  }
  if (!artifact) {
    // A resolved follow owns its visible result even when it has none to show.
    return 'none';
  }
  if (!resultBelongsToTask(task, artifact)) {
    task.laterResult = artifact;
    if (task.result) delete task.result;
    return 'later';
  }
  // An operator cancellation is authoritative, so a worker artifact that reports
  // its own `interrupted`/`failed` exit is triage evidence, never the task's
  // result: `cancelled` and `result interrupted` on one line is the same
  // contradiction a followed completion must not show.
  if (task.cancellationRequested === true && artifact.status !== task.status) {
    task.laterResult = artifact;
    return 'later';
  }
  if (TERMINAL_STATUSES.has(task.status) || task.recovered) {
    task.result = artifact;
    return 'adopted';
  }
  return 'none';
}

/**
 * The result a reader should show for one task: the recorded one when the task
 * has one (a follow verdict is one), else the artifact on its path when that
 * artifact belongs to this attempt.
 */
export function taskResultForView(task) {
  const recorded = task && Object.hasOwn(task, 'result') ? task.result : null;
  if (recorded) {
    const digest = recorded;
    return resultBelongsToTask(task, digest) ? digest : null;
  }
  const digest = readResultDigest(task?.resultPath);
  if (!digest) return null;
  return resultBelongsToTask(task, digest) ? digest : null;
}

export function loadManifest(runDir) {
  const path = runPaths(resolve(runDir)).manifest;
  if (!existsSync(path)) fail(`manifest not found: ${path}`);
  return readJson(path, 'run manifest');
}

export function requireTask(manifest, id) {
  const task = manifest.tasks?.[id];
  if (!task) fail(`task not found: ${id}`);
  return task;
}

export function processIsAlive(pid) {
  if (!Number.isInteger(pid) || pid <= 0) return false;
  try {
    process.kill(pid, 0);
    return true;
  } catch {
    return false;
  }
}

export function formatDuration(ms) {
  if (ms == null || isNaN(ms) || ms < 0) return 'unknown';
  const totalSeconds = Math.floor(ms / 1000);
  const hours = Math.floor(totalSeconds / 3600);
  const minutes = Math.floor((totalSeconds % 3600) / 60);
  const seconds = totalSeconds % 60;
  if (hours > 0) return `${hours}h ${minutes}m ${seconds}s`;
  if (minutes > 0) return `${minutes}m ${seconds}s`;
  return `${seconds}s`;
}

export function parseIsoMillis(value) {
  if (!value) return null;
  const parsed = new Date(value).getTime();
  return Number.isNaN(parsed) ? null : parsed;
}
