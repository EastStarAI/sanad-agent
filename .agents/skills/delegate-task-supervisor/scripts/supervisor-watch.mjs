// The durable watch loop and the run reconciliation behind it.
//
// `watch` is the coordinator interface for several runs at once: it persists
// the last handled sequence per run in a cursor file, replays what a re-invoked
// orchestrator missed, and prints one line per actionable event.
//
// `reconcileRun` lives here because it answers the same question one step
// earlier: a worker that died without journaling, or a session that settled
// after its worker exited, is turned into manifest state before either `watch`
// or `status` reports it. `status` imports it rather than keeping a copy.
//
// The wake vocabulary itself is shared with `watch-once.mjs` through
// `supervisor-events.mjs`; this module only decides when to read the journal.

import { spawnSync } from 'node:child_process';
import { appendFileSync, existsSync, readFileSync, watch } from 'node:fs';
import { basename, dirname, join, resolve } from 'node:path';

import {
  applyVisibleResult,
  fail,
  formatDuration,
  parseIsoMillis,
  processIsAlive,
  readJournalEvents,
  readResultDigest,
  resultBelongsToTask,
  routeArguments,
  runPaths,
  secondsOption,
  taskResultForView,
  writeJsonAtomic,
} from './supervisor-core.mjs';
import {
  TERMINAL_STATUSES,
  WATCH_EVENT_VERSION,
  cardHookFailureReason,
  isActionableEvent,
} from './supervisor-events.mjs';
import { boundCardLine, parseCardHookLine, writeRunningCards } from './supervisor-cards.mjs';
import { buildWatchSummaries, formatNowLine, formatRoute, parseSizeCaps, readTasks, stoppedTask, taskArg } from './supervisor-summary.mjs';
import { createExternalEvents, decideExternalFlush, parseExternalSpec } from './supervisor-external.mjs';
import { dueReminders as loadDueReminders, markRemindersDelivered, reminderWatchEntry } from './supervisor-reminders.mjs';
import { coordinatorIdentity, watchPresenceStart } from './supervisor-presence.mjs';
import { loadWatchSettings } from './supervisor-watch-config.mjs';
import { clockNowMs } from './supervisor-test-clock.mjs';
import { spawnCommand, taskEnvironment } from './supervisor-worker/child-process.mjs';

const CURSOR_VERSION = 'delegate-watch-cursor.v1';

// The one watch command's own rhythm. A quiet minute is a minute with no event
// and no earlier hook run; three failed health checks in a row are worth one
// event; a hook is bounded so a stuck command can never freeze the watcher.
const QUIET_MINUTE_MS = 60_000;
const STOPPED_REMIND_MS = 10 * 60_000;
const HEALTH_FAILURE_THRESHOLD = 3;
const HOOK_TIMEOUT_MS = 120_000;
const HOOK_OUTPUT_LIMIT = 8 * 1024;
const REPORT_NAMES = ['review.md', 'REPORT.md', 'REVIEW.md', 'finalMessage'];
const BLOCKING_LINE = /^\s*(?:[-*]\s*)?(?:blocks?\s+the\s+merge|merge\s+blocker|blocking\b|blocked\b|not\s+ready)\b/i;
const LIMITS_TIMEOUT_MS = 5_000;
const LIMITS_RESET_PERCENT = 80;
const ROUTE_EVENT_STATUSES = new Set(['completed', 'failed', 'blocked']);

function taskOutputDir(runDir, task) {
  const spec = readTasks(runDir).find((entry) => entry?.id === task?.id);
  const args = Array.isArray(spec?.args) ? spec.args : [];
  const named = taskArg(args, '--out-dir') ?? taskArg(args, '--execution-root');
  if (named) return resolve(named);
  if (task?.briefPath) return dirname(task.briefPath);
  if (task?.resultPath) return dirname(task.resultPath);
  return runDir;
}

function reportFor(runDir, task) {
  const dir = taskOutputDir(runDir, task);
  for (const name of REPORT_NAMES) {
    const path = join(dir, name);
    if (!existsSync(path)) continue;
    try {
      return { path, text: readFileSync(path, 'utf8') };
    } catch {
      continue;
    }
  }
  if (task?.resultPath && existsSync(task.resultPath)) {
    try {
      const doc = JSON.parse(readFileSync(task.resultPath, 'utf8'));
      const final = doc.finalMessage ?? doc.final_message ?? doc.text;
      if (typeof final === 'string' && final.trim()) return { path: task.resultPath, text: final };
    } catch {}
  }
  return { path: null, text: null, dir };
}

function taskReportDetails(runDir, task) {
  const report = reportFor(runDir, task);
  const lines = String(report.text ?? '').split(/\r?\n/).map((line) => line.trim());
  const verdict = lines.find(Boolean) ?? null;
  const blocking = [...new Set(lines.filter((line) => BLOCKING_LINE.test(line)))];
  const details = [];
  if (verdict) details.push(`VERDICT  ${verdict.slice(0, 400)}`);
  if (blocking.length) details.push('BLOCKS THE MERGE', ...blocking);
  details.push(report.path ? `REPORT  ${report.path}` : `REPORT  none in ${report.dir} (review.md, REPORT.md, REVIEW.md or finalMessage)`);
  return { verdict, blocking, reportPath: report.path, details };
}

function readManifestQuiet(runDir) {
  const path = runPaths(runDir).manifest;
  if (!existsSync(path)) return null;
  try {
    return JSON.parse(readFileSync(path, 'utf8'));
  } catch {
    return null;
  }
}

function loadCursor(cursorPath) {
  if (!existsSync(cursorPath)) return { version: CURSOR_VERSION, updatedAt: null, runs: {} };
  let value;
  try {
    value = JSON.parse(readFileSync(cursorPath, 'utf8'));
  } catch (error) {
    fail(`cannot read watch cursor ${cursorPath}: ${error.message}`);
  }
  if (value?.version !== CURSOR_VERSION || value.runs === null || typeof value.runs !== 'object') {
    fail(`unsupported watch cursor at ${cursorPath}`);
  }
  return value;
}

function cursorSeq(cursor, runDir) {
  const seq = Number(cursor.runs?.[runDir]?.seq);
  return Number.isInteger(seq) && seq >= 0 ? seq : 0;
}

// Cursor writes are atomic (temp file + rename), so a watcher that is killed
// mid-write can never leave a truncated cursor that replays or skips events.
function saveCursor(cursorPath, cursor) {
  cursor.updatedAt = new Date().toISOString();
  writeJsonAtomic(cursorPath, cursor);
}

function runIsFinished(runDir) {
  const manifest = readManifestQuiet(runDir);
  if (!manifest) return true;
  if (['completed', 'stale', 'failed'].includes(manifest.status)) return true;
  if (manifest.closed) {
    const tasks = Object.values(manifest.tasks || {});
    if (tasks.every((task) => TERMINAL_STATUSES.has(task?.status))) return true;
  }
  return false;
}

/**
 * Nothing else can come: every watched run has ended, or has no running,
 * stopped, held, or queued task left. A gathered batch ends on this instead of
 * waiting out its window for events that cannot arrive.
 */
function nothingLeftToRun(runDirs) {
  if (!runDirs.length) return false;
  return runDirs.every((runDir) => {
    const manifest = readManifestQuiet(runDir);
    if (!manifest) return true;
    if (['completed', 'stale', 'failed'].includes(manifest.status)) return true;
    return Object.values(manifest.tasks || {}).every((task) => task && TERMINAL_STATUSES.has(task.status));
  });
}

/**
 * D49 level 3 waits for a free seat: true when every watched run is below its
 * concurrency limit. An unknown limit is not a promise of a free seat, so a run
 * with active work and no recorded maximum counts as full.
 */
function runsHaveFreeSeat(runDirs) {
  if (!runDirs.length) return true;
  for (const runDir of runDirs) {
    const manifest = readManifestQuiet(runDir);
    const active = Number.isInteger(manifest?.active) ? manifest.active : 0;
    const max = Number.isInteger(manifest?.maxConcurrency) ? manifest.maxConcurrency : null;
    if (max == null ? active > 0 : active >= max) return false;
  }
  return true;
}

/**
 * Repairs a run whose supervisor is gone.
 *
 * A dead supervisor leaves tasks parked in a live-looking state forever, which
 * is how a coordinator ends up believing five sessions are running when only
 * four are. Nothing else can write this run, so the repair is performed here
 * (and journaled exactly like a worker transition). A live run is never
 * touched: its worker owns task state.
 */
export function reconcileRun(runDir) {
  const paths = runPaths(runDir);
  const manifest = readManifestQuiet(runDir);
  if (!manifest) return { runDir, manifest: null, changed: false, lost: [], recovered: [], orphaned: [] };
  // A handed-over run waits for its new supervisor: nothing here may rewrite it.
  if (manifest.handover) return { runDir, manifest, changed: false, lost: [], recovered: [], orphaned: [] };
  let changed = false;
  let supervisorDied = false;
  if (manifest.status === 'running' && !processIsAlive(manifest.supervisorPid)) {
    supervisorDied = true;
    manifest.status = 'stale';
    manifest.staleReason = 'Supervisor process is not running.';
    manifest.supervisorDeadAt = new Date().toISOString();
    changed = true;
  }
  const outcome = { runDir, manifest, changed, lost: [], recovered: [], orphaned: [] };
  if (manifest.status !== 'stale') return outcome;

  let seq = Number.isInteger(manifest.seq) ? manifest.seq : 0;
  const records = [];
  // A dead supervisor with work still non-terminal is its own, actionable fact:
  // nothing will ever advance those tasks again. It is reported once, at the
  // moment the run is repaired, and it is deliberately not a `progress_stall` —
  // that one only says a single task went quiet while its supervisor is alive.
  if (supervisorDied && manifest.supervisorDeadNoticed !== true) {
    const nonTerminal = Object.entries(manifest.tasks || {})
      .filter(([, task]) => task && !TERMINAL_STATUSES.has(task.status))
      .map(([id]) => id);
    if (nonTerminal.length > 0) {
      seq += 1;
      records.push({
        seq,
        taskId: null,
        implementer: null,
        workspace: null,
        from: 'running',
        to: 'supervisor_dead',
        at: manifest.supervisorDeadAt,
        kind: 'supervisor_dead',
        supervisorPid: manifest.supervisorPid ?? null,
        nonTerminal,
      });
      manifest.supervisorDeadNoticed = true;
    }
  }
  for (const [id, task] of Object.entries(manifest.tasks || {})) {
    if (!task) continue;
    if (TERMINAL_STATUSES.has(task.status)) {
      // A completion that landed after the supervisor died must still be
      // reported: an already-repaired `failed/worker_lost` task upgrades to the
      // task's own terminal artifact instead of staying wrong forever.
      if (task.cause === 'worker_lost') {
        const late = readResultDigest(task.resultPath);
        if (late?.status && TERMINAL_STATUSES.has(late.status) && resultBelongsToTask(task, late)) {
          seq += 1;
          task.status = late.status;
          task.cause = 'result_recorded_after_exit';
          task.error = null;
          task.result = late;
          task.laterResult = null;
          records.push({
            seq,
            taskId: id,
            implementer: task.implementer ?? null,
            workspace: task.workspace ?? null,
            from: 'failed',
            to: late.status,
            at: new Date().toISOString(),
            kind: 'recovered',
            cause: 'result_recorded_after_exit',
            recovered: true,
          });
          outcome.recovered.push(id);
          changed = true;
        }
      } else {
        // A terminal task keeps its own outcome. If the artifact on its path was
        // produced after it settled (a later attempt reused the same --out-dir),
        // it is reported as `later-result` for triage instead of being adopted or
        // printed as this task's result. A followed task is the same case with a
        // stronger reason: its verdict came from the durable session.
        if (applyVisibleResult(task, readResultDigest(task.resultPath)) === 'later') changed = true;
      }
      continue;
    }
    if (['queued', 'held'].includes(task.status)) continue;
    const from = task.status;
    // A followed task has no worker to lose: the supervisor died while polling a
    // daemon-owned turn, so nothing here can observe that turn again. A terminal
    // artifact written during the follow is still adopted; otherwise the honest
    // report is that the outcome is unknown, not that the worker vanished.
    if (task.follow?.active === true) {
      const lateFollow = readResultDigest(task.resultPath);
      const adoptFollow = lateFollow?.status && TERMINAL_STATUSES.has(lateFollow.status)
        && resultBelongsToTask(task, lateFollow);
      const followStatus = adoptFollow ? lateFollow.status : 'failed';
      const followFinishedAt = new Date().toISOString();
      Object.assign(task, {
        status: followStatus,
        finishedAt: followFinishedAt,
        stateSince: followFinishedAt,
        cause: adoptFollow ? 'result_recorded_after_exit' : 'follow_abandoned',
        recovered: true,
        follow: { ...task.follow, active: false, endedAt: followFinishedAt },
        ...(adoptFollow ? { result: lateFollow } : {}),
      });
      if (!adoptFollow) {
        task.error = 'the supervisor died while following the daemon session; the turn outcome is unknown';
      }
      seq += 1;
      records.push({
        seq,
        taskId: id,
        implementer: task.implementer ?? null,
        workspace: task.workspace ?? null,
        from,
        to: followStatus,
        at: followFinishedAt,
        kind: adoptFollow ? 'recovered' : 'follow_abandoned',
        cause: task.cause,
        recovered: true,
      });
      if (adoptFollow) outcome.recovered.push(id);
      else outcome.lost.push(id);
      changed = true;
      continue;
    }
    // A process that is still alive is still running, even though its
    // supervisor is gone. Failing it would be as wrong as claiming it is
    // healthy, so the run reports it as orphaned and journals that once; the
    // next read after the process exits records the real `worker_lost` outcome.
    if (processIsAlive(task.pid)) {
      const orphanFields = {
        orphaned: true,
        orphanPid: task.pid,
        orphanNote: 'process outlived its supervisor and is unmanaged',
        orphanSince: task.orphanSince ?? new Date().toISOString(),
      };
      const needsNotice = task.orphanNoticed !== true;
      Object.assign(task, orphanFields, needsNotice ? { orphanNoticed: true } : {});
      if (needsNotice) {
        seq += 1;
        records.push({
          seq,
          taskId: id,
          implementer: task.implementer ?? null,
          workspace: task.workspace ?? null,
          from,
          to: from,
          at: new Date().toISOString(),
          kind: 'worker_orphaned',
          cause: 'supervisor_stale',
          orphanPid: task.pid,
        });
      }
      outcome.orphaned.push(id);
      changed = true;
      continue;
    }
    const digest = readResultDigest(task.resultPath);
    const terminalFromResult = digest?.status && TERMINAL_STATUSES.has(digest.status)
      && resultBelongsToTask(task, digest);
    const status = terminalFromResult ? digest.status : 'failed';
    const cause = terminalFromResult ? 'result_recorded_after_exit' : 'worker_lost';
    const finishedAt = new Date().toISOString();
    Object.assign(task, {
      status,
      finishedAt,
      stateSince: finishedAt,
      cause,
      recovered: true,
      orphaned: false,
      ...(digest ? { result: digest } : {}),
    });
    if (!terminalFromResult) {
      task.error = 'task process is no longer running and no terminal result was recorded';
    }
    seq += 1;
    records.push({
      seq,
      taskId: id,
      implementer: task.implementer ?? null,
      workspace: task.workspace ?? null,
      from,
      to: status,
      at: finishedAt,
      kind: terminalFromResult ? 'recovered' : 'worker_lost',
      cause,
      recovered: true,
    });
    if (terminalFromResult) outcome.recovered.push(id);
    else outcome.lost.push(id);
    changed = true;
  }
  if (records.length) {
    appendFileSync(paths.journal, records.map((record) => `${JSON.stringify(record)}\n`).join(''), 'utf8');
  }
  if (changed) {
    // Live counters belong to the dead worker, so they are recomputed here
    // instead of being carried over into a repaired manifest.
    manifest.active = Object.values(manifest.tasks || {})
      .filter((task) => task && !TERMINAL_STATUSES.has(task.status) && !['queued', 'held'].includes(task.status))
      .length;
    manifest.seq = seq;
    writeJsonAtomic(paths.manifest, manifest);
    // The running-card list is the same projection as the repaired task set:
    // a card whose only task was just settled must leave it here too, or a
    // watcher would keep prioritizing a dead run's cards.
    try {
      writeRunningCards(paths.runningCards, Object.values(manifest.tasks || {}));
    } catch {}
  }
  outcome.changed = changed;
  return outcome;
}

/**
 * Renders one journal record for a coordinator: the transition, its elapsed
 * time, and — for a terminal outcome — the result status, artifact path, and
 * any branch/SHA/PR the task published. No second call is needed to triage.
 */
function validTaskRoute(task) {
  const route = task?.route ?? null;
  if (!route || typeof route !== 'object') return null;
  if (!task?.sessionId || route.sessionId !== task.sessionId) return null;
  return route;
}

function firstText(...values) {
  for (const value of values) {
    if (typeof value === 'string' && value.trim()) return value.trim();
  }
  return null;
}

// A notice line may precede the JSON compound, so only lines that parse as an
// accepted object count and the last one wins.
function parseJsonLine(text, accept) {
  const lines = String(text ?? '').split(/\r?\n/).map((line) => line.trim()).filter(Boolean);
  for (let index = lines.length - 1; index >= 0; index -= 1) {
    const line = lines[index];
    if (!line.startsWith('{')) continue;
    try {
      const value = JSON.parse(line);
      if (value && typeof value === 'object' && !Array.isArray(value) && accept(value)) return value;
    } catch {
      // Not the JSON projection.
    }
  }
  return null;
}

// One bounded read with the task's own CLI invocation and Home. It always
// resolves, on timeout or failure with empty output, so a slow provider never
// holds an event or changes the watcher's exit code.
function runBoundedRead(invocation, specTask) {
  return new Promise((resolvePromise) => {
    let child;
    try {
      child = spawnCommand(invocation.command, invocation.args, {
        cwd: invocation.cwd,
        env: taskEnvironment(specTask, process.env),
        windowsHide: true,
        stdio: ['ignore', 'pipe', 'ignore'],
      });
    } catch {
      resolvePromise('');
      return;
    }
    let stdout = '';
    let settled = false;
    const finish = () => {
      if (settled) return;
      settled = true;
      clearTimeout(timer);
      resolvePromise(stdout);
    };
    const timer = setTimeout(() => {
      // A wrapper like fvm can leave the real process alive on these pipes, so
      // kill hard and release them: a late read must never keep watch alive.
      try { child.kill('SIGKILL'); } catch {}
      child.stdout?.destroy();
      finish();
    }, LIMITS_TIMEOUT_MS);
    timer.unref();
    child.stdout?.setEncoding('utf8');
    child.stdout?.on('data', (chunk) => { stdout += chunk; });
    child.once('error', finish);
    child.once('close', finish);
  });
}

// Mirrors the task's own invocation form (installed `sanad` or `fvm dart run
// <entry>/sanad_agent.dart`) plus its gateway and Home pins, so a provider read
// reaches the exact daemon the task ran against.
function providersInvocation(specTask, subcommand) {
  if (!specTask?.command || specTask.remote) return null;
  const args = Array.isArray(specTask.args) ? specTask.args : [];
  const base = basename(specTask.command).toLowerCase();
  const pinned = [...subcommand];
  const gateway = taskArg(args, '--gateway-url');
  if (gateway) pinned.push('--gateway-url', gateway);
  if (specTask.home) pinned.push('--home', specTask.home);
  const cwd = specTask.spawnCwd || specTask.workspace || process.cwd();
  if (/^sanad(\.(exe|cmd|bat))?$/.test(base)) return { command: specTask.command, args: pinned, cwd };
  if (/^fvm(\.(exe|cmd|bat))?$/.test(base) && args[0] === 'dart' && args[1] === 'run'
    && typeof args[2] === 'string') {
    return { command: specTask.command, args: ['dart', 'run', args[2], ...pinned], cwd };
  }
  return null;
}

function formatLimits(projection) {
  if (!projection || projection.status !== 'available' || !Array.isArray(projection.windows)) {
    return 'limits unknown';
  }
  const segments = [];
  for (const window of projection.windows) {
    if (!window || typeof window.type !== 'string') continue;
    const usedRaw = window.used_percent == null ? NaN : Number(window.used_percent);
    if (!Number.isFinite(usedRaw)) continue;
    const used = Math.round(usedRaw * 10) / 10;
    let segment = `${window.type} ${Number.isInteger(used) ? used : used.toFixed(1)}%`;
    if (used >= LIMITS_RESET_PERCENT && typeof window.reset_at === 'string' && window.reset_at) {
      segment += ` reset ${window.reset_at}`;
    }
    segments.push(segment);
  }
  return segments.length ? `limits ${segments.join(' ')}` : 'limits unknown';
}

// What the supervisor already observed about the route that ran, then the
// task's own spec arguments as the fallback.
function resolveEventRoute(entry, task, specTask) {
  const args = Array.isArray(specTask?.args) ? specTask.args : (Array.isArray(task?.args) ? task.args : []);
  const flags = routeArguments(args);
  const sources = [];
  if (entry.kind === 'provider_wait') sources.push({ providerInstanceId: entry.provider, model: entry.model });
  const route = validTaskRoute(task);
  if (route) sources.push({ providerInstanceId: route.providerInstanceId, provider: route.provider, model: route.model });
  if (task?.routeChange?.toRoute) sources.push(task.routeChange.toRoute);
  if (task?.result && typeof task.result === 'object') sources.push(task.result);
  let instanceId = null;
  let label = null;
  let model = null;
  for (const source of sources) {
    if (!source || typeof source !== 'object') continue;
    instanceId ??= firstText(source.providerInstanceId);
    label ??= firstText(source.provider);
    model ??= firstText(source.model);
  }
  if ((!instanceId || !label || !model) && entry.result?.path) {
    const artifact = readResultDigest(entry.result.path);
    if (resultBelongsToTask(task, artifact)) {
      instanceId ??= artifact.providerInstanceId;
      label ??= artifact.provider;
      model ??= artifact.model;
    }
  }
  return { instanceId: instanceId ?? flags.provider, label, model: model ?? flags.model };
}

// One `ROUTE` line per eligible event: the route that ran plus the provider's
// usage limits. All reads are started together, one per provider and batch, so
// the event lines stay first and no limit read can reorder or delay them.
function planRouteLines(batch, { runDirs, manifests }) {
  const manifestByRun = new Map(runDirs.map((runDir, index) => [
    resolve(runDir),
    manifests[index] ?? readManifestQuiet(runDir),
  ]));
  const specsByRun = new Map();
  const specFor = (runDir, taskId) => {
    const key = resolve(runDir);
    if (!specsByRun.has(key)) specsByRun.set(key, readTasks(runDir));
    return specsByRun.get(key).find((task) => task?.id === taskId) ?? null;
  };
  const targets = [];
  for (const entry of batch) {
    if (!entry?.taskId || !entry?.run) continue;
    if (!(entry.kind === 'provider_wait' || ROUTE_EVENT_STATUSES.has(entry.to))) continue;
    const specTask = specFor(entry.run, entry.taskId);
    const task = manifestByRun.get(resolve(entry.run))?.tasks?.[entry.taskId] ?? null;
    const implementer = firstText(specTask?.implementer, task?.implementer, entry.implementer);
    if (implementer !== 'sanad' && implementer !== 'agy') continue;
    targets.push({ entry, implementer, specTask, route: resolveEventRoute(entry, task, specTask) });
  }
  if (!targets.length) return [];

  const usageReads = new Map();
  let namesPromise = null;
  for (const target of targets) {
    const { instanceId } = target.route;
    if (target.implementer !== 'sanad' || !instanceId || !target.specTask) continue;
    if (!usageReads.has(instanceId)) {
      const invocation = providersInvocation(target.specTask, ['providers', 'usage', instanceId, '--json']);
      const read = invocation
        ? runBoundedRead(invocation, target.specTask)
          .then((stdout) => parseJsonLine(stdout, (value) => typeof value.status === 'string'))
          .catch(() => null)
        : Promise.resolve(null);
      usageReads.set(instanceId, read);
    }
    if (namesPromise === null) {
      const invocation = providersInvocation(target.specTask, ['providers', '--json']);
      namesPromise = invocation
        ? runBoundedRead(invocation, target.specTask).then((stdout) => {
          const doc = parseJsonLine(stdout, (value) => Array.isArray(value.providers));
          const names = new Map();
          for (const provider of doc?.providers ?? []) {
            const id = firstText(provider?.id);
            const name = firstText(provider?.display_name, provider?.displayName);
            if (id && name) names.set(id, name);
          }
          return names;
        }).catch(() => new Map())
        : Promise.resolve(new Map());
    }
  }
  if (namesPromise === null) namesPromise = Promise.resolve(new Map());
  const names = namesPromise;

  return targets.map((target) => ({
    entry: target.entry,
    line: async () => {
      const { instanceId, label, model } = target.route;
      if (target.implementer === 'agy') {
        return `  ROUTE  ${model ?? '-'} on agy  limits unknown`;
      }
      let providerLabel = label;
      if (instanceId) {
        const display = (await names)?.get(instanceId) ?? null;
        providerLabel = display ?? instanceId.slice(0, 8);
      }
      const projection = instanceId && usageReads.has(instanceId)
        ? await usageReads.get(instanceId)
        : null;
      return `  ROUTE  ${model ?? '-'} on ${providerLabel ?? '-'}  ${formatLimits(projection)}`;
    },
  }));
}

function enrichWatchEvent(runDir, event) {
  const actionable = isActionableEvent(event);
  const manifest = readManifestQuiet(runDir);
  const task = event.taskId ? manifest?.tasks?.[event.taskId] ?? null : null;
  const at = event.at ?? event.timestamp ?? null;
  const enriched = {
    version: WATCH_EVENT_VERSION,
    run: runDir,
    ...event,
    actionable,
  };
  // A card hook reports one line per card. Success and unchanged lines stay
  // quiet; each failed line becomes its own low-priority actionable entry, so a
  // two-card failure is two lines naming two cards instead of one blob. A hook
  // that could not start, timed out, or exited non-zero without a failed line
  // still names every card it was asked to move, with the short cause.
  if (event.kind === 'card_hook') {
    const failed = Array.isArray(event.failed) ? event.failed : [];
    const cards = Array.isArray(event.cards) ? event.cards : [];
    const cause = cardHookFailureReason(event);
    const isSucceeded = event.retryOutcome === 'succeeded';
    const isGivenUp = event.retryOutcome === 'given_up';
    if (!isSucceeded && cause === null) {
      enriched.line = `${at ?? '[unknown time]'}  ${event.taskId ?? '?'}  card_hook`
        + `  ${boundCardLine((event.lines ?? []).join('; ') || 'no output')}`;
      return enriched;
    }
    const causeText = cause && cause.startsWith('failed ') ? cause.slice('failed '.length) : cause;
    const formatLine = (card, reason = causeText) => {
      const text = isSucceeded
        ? `succeeded after ${event.tries} tries`
        : isGivenUp
          ? `gave up after ${event.tries} tries (${reason})`
          : cause;
      return card == null ? text : `card ${card}: ${text}`;
    };
    const reported = !isSucceeded && failed.length > 0
      ? failed.map((line) => {
        if (!isGivenUp) return line;
        const parsed = parseCardHookLine(line);
        return formatLine(parsed?.card ?? null, parsed?.reason || causeText);
      })
      : (cards.length > 0 ? cards.map((card) => formatLine(card)) : [formatLine(null)]);
    return reported.map((line) => {
      const bounded = boundCardLine(line);
      return {
        ...enriched,
        actionable: true,
        cardHookFailed: !isSucceeded,
        cardHookLine: bounded,
        line: `${at ?? '[unknown time]'}  ${event.taskId ?? '?'}  card_hook  ${bounded}`,
      };
    });
  }
  if (!event.taskId) {
    // A dead supervisor is a run-level fact, so the line names the lost pid and
    // the tasks it left non-terminal instead of pretending a task stalled.
    const detail = event.kind === 'supervisor_dead'
      ? ` (supervisor pid ${event.supervisorPid ?? '?'} is gone;`
        + ` ${(event.nonTerminal ?? []).length} non-terminal task(s): ${(event.nonTerminal ?? []).join(', ')})`
      : (event.cause ? ` (${event.cause})` : '');
    enriched.line = `${at ?? '[unknown time]'}  RUN ${event.to}${detail}`;
    return enriched;
  }
  if (event.kind === 'route_changed') {
    // Sanad moved the session to another route on its own: name both ends so
    // the coordinator can see the failover without a second `session show`.
    const fromLine = formatRoute(event.fromRoute);
    const toLine = formatRoute(event.toRoute);
    enriched.fromRoute = event.fromRoute ?? null;
    enriched.toRoute = event.toRoute ?? null;
    enriched.route = event.toRoute ?? task?.route ?? null;
    enriched.line = `${at ?? '[unknown time]'}  ${event.taskId}  route_changed`
      + `  ${fromLine ?? '?'} -> ${toLine ?? '?'}`;
    return enriched;
  }
  if (event.kind === 'provider_wait') {
    // The wait is the event: name who is waiting and, when the daemon stated
    // it, the time the next attempt returns, so the coordinator can decide
    // without a second read.
    const who = [event.provider, event.model].filter(Boolean).join('/') || 'provider ?';
    const waited = Number(event.waitedMs);
    enriched.provider = event.provider ?? null;
    enriched.model = event.model ?? null;
    enriched.resumeAt = event.resumeAt ?? null;
    enriched.line = `${at ?? '[unknown time]'}  ${event.taskId}  provider_wait  ${who}`
      + (event.cause ? ` (${event.cause})` : '')
      + (Number.isFinite(waited) ? `  waited ${formatDuration(waited)}` : '')
      + (event.resumeAt ? `  resume ${event.resumeAt}` : '');
    return enriched;
  }
  const terminal = TERMINAL_STATUSES.has(event.to);
  const startedAt = task?.startedAt ?? null;
  const finishedAt = task?.finishedAt ?? at;
  const elapsedMs = startedAt
    ? Math.max(0, (parseIsoMillis(finishedAt) ?? Date.now()) - (parseIsoMillis(startedAt) ?? 0))
    : null;
  const result = terminal ? taskResultForView(task) : null;
  // A finished task is not triaged from its one-line result: the batch carries
  // the verdict, every merge-blocking line, and where the full report lives.
  if (terminal && task) {
    const report = taskReportDetails(runDir, task);
    enriched.verdict = report.verdict;
    enriched.blocking = report.blocking;
    enriched.reportPath = report.reportPath;
    enriched.details = report.details;
  }
  enriched.elapsedMs = elapsedMs;
  enriched.elapsed = elapsedMs == null ? null : formatDuration(elapsedMs);
  enriched.attempt = task?.attempt ?? 1;
  if (result) enriched.result = result;

  const parts = [
    `${at ?? '[unknown time]'}`,
    event.taskId,
    `${event.from ?? '?'} -> ${event.to}${event.cause ? ` (${event.cause})` : ''}`,
  ];
  if (enriched.elapsed) parts.push(`elapsed ${enriched.elapsed}`);
  if (enriched.attempt > 1) parts.push(`attempt ${enriched.attempt}`);
  const route = validTaskRoute(task);
  if (route) {
    enriched.route = route;
    const routeLine = formatRoute(route);
    if (routeLine) parts.push(`route ${routeLine}`);
  }
  if (result) {
    if (result.status) parts.push(`result ${result.status}`);
    if (result.prUrl) parts.push(`pr ${result.prUrl}`);
    if (result.headSha) parts.push(`sha ${result.headSha}`);
    if (result.branch) parts.push(`branch ${result.branch}`);
    if (result.summary) parts.push(`summary ${result.summary}`);
    // A followed task's verdict has no artifact path: it comes from the durable
    // session, and printing `result-file undefined` for it named a file that
    // never existed (2026-11-09, every `follow_lost` line).
    if (result.path) parts.push(`result-file ${result.path}`);
  }
  enriched.line = parts.join('  ');
  return enriched;
}

/**
 * `watch` is the coordinator interface: several runs, a durable cursor, and one
 * line per actionable event. Nothing that happened while no watcher ran is
 * lost, and nothing already handled is printed twice.
 */
export async function watchCommand(options) {
  // Options first, then the machine-local config, then the live seat: the file
  // only fills what the caller omitted, so every explicit option still wins.
  const settings = loadWatchSettings({ options });
  const runDirs = [...new Set(settings.runDirs.map((entry) => resolve(entry)))];
  const externalSpecs = [];
  for (const value of settings.external) {
    try {
      externalSpecs.push(parseExternalSpec(value));
    } catch (error) {
      fail(error.message);
    }
  }
  if (!runDirs.length && !externalSpecs.length) fail('watch requires at least one --run or --external');
  for (const runDir of runDirs) {
    if (!existsSync(runDir)) fail(`run directory does not exist: ${runDir}`);
  }
  if (!settings.cursor) fail('watch requires --cursor <file>');
  const cursorPath = resolve(settings.cursor);
  // Presence is keyed by the cursor, so every watch of this coordinator - a
  // restart, a new process, the same file - is the same watch to the guard.
  const presence = watchPresenceStart({ identity: coordinatorIdentity({ cursor: cursorPath }) });
  if (presence.notice) process.stderr.write(`supervisor: ${presence.notice}\n`);
  const once = options.once === true;
  const includeAll = options.all === true;
  const timeoutMs = secondsOption(options, 'timeout-sec', 0, '--timeout-sec');
  // How long a `--once` watcher keeps consuming after its first batch. Zero (the
  // default) keeps the documented one-shot contract exactly; a positive value is
  // the long-lived watcher a coordinator needs, and it is additive so every
  // existing invocation behaves byte-for-byte as before.
  const lingerMs = secondsOption(options, 'linger-sec', 0, '--linger-sec');
  let lingerDeadline = null;
  try {
    parseSizeCaps(options.sizeCaps ?? []);
  } catch (error) {
    fail(error.message);
  }
  const summaryCache = {};
  // Grouped output is the configured coordinator interface: one header per
  // batch, complete events, and one closing line. `--json` keeps its entry
  // stream for tools, and an unconfigured invocation keeps the old text shape.
  const grouped = settings.loaded && options.json !== true;
  const hooks = settings.hooks;
  const idleMs = settings.idleMs;
  // gatherSec > 0 holds an ordinary event for its window and prints everything
  // that arrives as one batch; zero keeps the immediate batch of every cycle.
  const gatherMs = settings.gatherMs ?? 0;
  let gathering = null;
  const joinOnlyKinds = new Set(['health_failed', 'external_notice', 'external_event']);
  const startsGathering = (entry) => !joinOnlyKinds.has(entry.kind);
  const endsGathering = (entry) => entry.kind === 'external_event';
  // Reminders are read from shared stores on every cycle, so a held reminder is
  // marked to keep the next cycle from gathering the same one twice.
  const gatherKey = (entry) => {
    if (entry.kind === 'reminder_due' && entry.reminderId) return `reminder:${entry.reminderId}`;
    if (entry.kind === 'stopped_reminder' && entry.stoppedKey) return `stopped:${entry.stoppedKey}`;
    return null;
  };

  const cursor = loadCursor(cursorPath);
  const runs = runDirs.map((runDir) => ({
    runDir,
    journal: runPaths(runDir).journal,
    manifest: runPaths(runDir).manifest,
    handled: cursorSeq(cursor, runDir),
  }));

  // Wake-up plumbing exists before the external source: its stdout and restart
  // timer announce into this same wait.
  let wake = null;
  const announce = () => {
    const resolver = wake;
    wake = null;
    resolver?.();
  };
  const waitForWake = () => new Promise((resolvePromise) => { wake = resolvePromise; });

  // Several sources share one cursor: a single source keeps the original
  // `external` record, more than one gets a slot per source key.
  const externalKeys = externalSpecs.map((spec, index) => {
    if (externalSpecs.length === 1) return null;
    return spec.kind === 'file' ? spec.path : `command-${index}`;
  });
  const externalSlot = (key, path) => {
    const slot = key == null ? cursor.external : cursor.externals?.[key];
    return slot?.path === path ? slot : null;
  };
  const externalHandles = externalSpecs.map((spec, index) => {
    const slot = spec.kind === 'file' ? externalSlot(externalKeys[index], spec.path) : null;
    return createExternalEvents({
      spec,
      runningCardsPath: settings.runningCards ? resolve(settings.runningCards) : null,
      startOffset: slot && Number.isInteger(slot.offset) ? slot.offset : 0,
      startFileId: typeof slot?.fileId === 'string' ? slot.fileId : null,
      announce,
    });
  });

  const pendingCursor = new Map();
  const pendingReminderIds = new Set();
  const lastReminderErrors = new Map();
  let writeFailed = false;
  let inFlight = 0;
  let drained = null;
  let stopped = false;
  const watchers = [];

  // Hooks are the machine's own commands: the supervisor owns only when they
  // run and how their outcome is reported, never what they do. Activity is the
  // last task event, so a long-quiet run is what the idle alert is about.
  let lastActivityAt = (() => {
    let last = null;
    for (const run of runs) {
      for (const event of readJournalEvents(run.journal) ?? []) {
        const at = parseIsoMillis(event.at);
        if (at != null) last = last == null ? at : Math.max(last, at);
      }
    }
    return last ?? clockNowMs();
  })();
  let lastHealthAt = lastActivityAt;
  let lastWorkAt = lastActivityAt;
  const savedHookState = (name, command) => {
    if (!command) return null;
    const entry = cursor.hooks?.[name];
    return entry && typeof entry === 'object' && entry.command === command ? entry : null;
  };
  const persistHookState = (name, state) => {
    cursor.hooks ??= {};
    cursor.hooks[name] = state;
    saveCursor(cursorPath, cursor);
  };
  const initialHealth = savedHookState('health', hooks.health);
  const initialWork = savedHookState('work', hooks.work);
  const initialAfter = savedHookState('after', hooks.after);
  let healthFailures = Number.isInteger(initialHealth?.failures) && initialHealth.failures >= 0 ? initialHealth.failures : 0;
  let healthAlerted = initialHealth?.alerted === true;
  let lastWorkAnswer = typeof initialWork?.lastAnswer === 'string' ? initialWork.lastAnswer : null;
  let lastAfterFailure = typeof initialAfter?.lastFailure === 'string' ? initialAfter.lastFailure : null;
  const workAnswerByEntry = new WeakMap();
  const stoppedSentAtByEntry = new WeakMap();
  const pendingStopped = new Map();
  let liveStoppedKeys = new Set();
  let pendingHookState = {};
  const hookQueue = [];

  const readStoppedReminders = (manifests, localBatch) => {
    const now = clockNowMs();
    const live = new Set();
    const entries = [];
    for (let index = 0; index < runDirs.length; index += 1) {
      const runDir = runDirs[index];
      const manifest = manifests[index];
      if (!manifest || manifest.closed === true || runIsFinished(runDir)) continue;
      for (const task of Object.values(manifest.tasks ?? {})) {
        const stop = task && stoppedTask(task, manifest, now);
        if (!stop) continue;
        const { since: sinceMs, reason, action } = stop;
        const sinceIso = sinceMs == null ? '' : new Date(sinceMs).toISOString();
        const key = `${runDir}|${task.id}|${task.status}|${task.attempt ?? 1}|${sinceIso}`;
        live.add(key);
        const reportedNow = localBatch.some(
          (entry) => entry.run === runDir && entry.taskId === task.id
            && (entry.to === task.status || (task.status === 'queued' && entry.kind === 'start_after_unmet')),
        );
        if (reportedNow) {
          pendingStopped.set(key, now);
          continue;
        }
        // A reminder already held by an unprinted gathered batch is pending, not
        // yet in the cursor, and must not be gathered a second time.
        const saved = cursor.stopped?.[key] ?? pendingStopped.get(key);
        const lastAt = Number.isFinite(saved) ? saved : sinceMs;
        if (lastAt == null) {
          pendingStopped.set(key, now);
          continue;
        }
        if (now - lastAt < STOPPED_REMIND_MS) continue;
        const age = formatDuration(Math.max(0, now - (sinceMs ?? lastAt)));
        const at = new Date(now).toISOString();
        const entry = {
          version: WATCH_EVENT_VERSION,
          run: runDir,
          source: 'stopped_task',
          kind: 'stopped_reminder',
          taskId: task.id,
          status: task.status,
          cause: reason,
          stoppedKey: key,
          at,
          actionable: true,
          line: `${at}  ${task.id}  STOPPED, needs you (${reason}, ${age})  ${action}`,
        };
        stoppedSentAtByEntry.set(entry, now);
        entries.push(entry);
      }
    }
    liveStoppedKeys = live;
    return entries;
  };

  const runHook = (command) => {
    const result = spawnSync(command, {
      shell: true,
      encoding: 'utf8',
      timeout: HOOK_TIMEOUT_MS,
      maxBuffer: HOOK_OUTPUT_LIMIT * 4,
      windowsHide: true,
      stdio: ['ignore', 'pipe', 'pipe'],
    });
    const output = `${result.stdout ?? ''}${result.stderr ?? ''}`.trim();
    return { ok: result.status === 0, output: output.slice(0, HOOK_OUTPUT_LIMIT) };
  };

  const hookEntry = ({ kind, id, label, text, emphasize = false }) => {
    const lines = String(text ?? '').split(/\r?\n/).map((line) => line.trimEnd()).filter((line) => line.trim());
    const [first = '', ...rest] = lines;
    return {
      version: WATCH_EVENT_VERSION,
      run: null,
      source: 'hook',
      kind,
      itemId: id,
      at: new Date(clockNowMs()).toISOString(),
      actionable: true,
      line: `${emphasize ? '!!! ' : ''}${label}  ${first}`,
      details: rest,
    };
  };

  // The after hook is a side effect of a batch, not one of its events: its
  // output trails the closing line, and an unchanged failure is not repeated.
  const runAfterHook = async () => {
    if (!hooks.after) return;
    const result = runHook(hooks.after);
    const text = result.output.trim();
    if (!text) {
      if (result.ok && lastAfterFailure !== null) {
        lastAfterFailure = null;
        persistHookState('after', { command: hooks.after, lastFailure: null });
      }
      return;
    }
    if (!result.ok && text === lastAfterFailure) return;
    const nextFailure = result.ok ? null : text;
    const label = result.ok ? 'AFTER' : '!!! AFTER';
    await new Promise((resolvePromise) => {
      process.stdout.write(`${label}  ${text.split(/\r?\n/).join('\n  ')}\n`, (err) => {
        if (!err && nextFailure !== lastAfterFailure) {
          lastAfterFailure = nextFailure;
          persistHookState('after', { command: hooks.after, lastFailure: nextFailure });
        }
        resolvePromise();
      });
    });
  };

  const runTimedHooks = () => {
    const now = clockNowMs();
    if (hooks.health && now - Math.max(lastActivityAt, lastHealthAt) >= QUIET_MINUTE_MS) {
      lastHealthAt = now;
      const result = runHook(hooks.health);
      if (result.ok) {
        if (healthFailures !== 0 || healthAlerted) {
          healthFailures = 0;
          healthAlerted = false;
          persistHookState('health', { command: hooks.health, failures: 0, alerted: false });
        }
      } else {
        healthFailures += 1;
        if (healthFailures >= HEALTH_FAILURE_THRESHOLD && !healthAlerted) {
          healthAlerted = true;
          hookQueue.push(hookEntry({
            kind: 'health_failed',
            id: 'health',
            label: 'HEALTH',
            text: [`failed ${healthFailures} times in a row`, result.output].filter(Boolean).join('\n'),
            emphasize: true,
          }));
          announce();
        } else if (!healthAlerted) {
          persistHookState('health', { command: hooks.health, failures: healthFailures, alerted: false });
        }
      }
    }
    if (hooks.work && now - lastActivityAt >= idleMs && now - Math.max(lastActivityAt, lastWorkAt) >= QUIET_MINUTE_MS) {
      lastWorkAt = now;
      const result = runHook(hooks.work);
      const answer = result.output.trim();
      if (answer !== lastWorkAnswer) {
        lastWorkAnswer = answer;
        if (answer) {
          const entry = hookEntry({ kind: 'idle_work', id: 'work', label: 'WORK', text: answer });
          workAnswerByEntry.set(entry, answer);
          hookQueue.push(entry);
          announce();
        } else {
          persistHookState('work', { command: hooks.work, lastAnswer: '' });
        }
      }
    }
  };

  const reportReminderError = (phase, error) => {
    const message = error?.message ?? String(error);
    if (lastReminderErrors.get(phase) === message) return;
    lastReminderErrors.set(phase, message);
    process.stderr.write(`supervisor: ${message}\n`);
  };

  const readDueReminders = () => {
    try {
      const entries = loadDueReminders().map((reminder) => reminderWatchEntry(reminder));
      lastReminderErrors.delete('read');
      return entries;
    } catch (error) {
      reportReminderError('read', error);
      return [];
    }
  };

  const flushCursor = () => {
    let changed = false;
    for (const [runDir, seq] of pendingCursor) {
      if (seq > cursorSeq(cursor, runDir)) {
        cursor.runs[runDir] = { seq, updatedAt: new Date().toISOString() };
        changed = true;
      }
    }
    pendingCursor.clear();
    externalHandles.forEach((handle, index) => {
      if (handle.commit(cursor, externalKeys[index])) changed = true;
    });
    for (const [name, state] of Object.entries(pendingHookState)) {
      cursor.hooks ??= {};
      cursor.hooks[name] = state;
      changed = true;
    }
    pendingHookState = {};
    if (pendingStopped.size > 0) {
      cursor.stopped ??= {};
      for (const [key, atMs] of pendingStopped) {
        if (cursor.stopped[key] !== atMs) {
          cursor.stopped[key] = atMs;
          changed = true;
        }
      }
      pendingStopped.clear();
    }
    if (cursor.stopped && typeof cursor.stopped === 'object') {
      for (const key of Object.keys(cursor.stopped)) {
        const owned = runDirs.some((runDir) => key.startsWith(`${runDir}|`));
        if (owned && !liveStoppedKeys.has(key)) {
          delete cursor.stopped[key];
          changed = true;
        }
      }
    }
    if (changed) saveCursor(cursorPath, cursor);
    if (pendingReminderIds.size > 0) {
      const ids = [...pendingReminderIds];
      pendingReminderIds.clear();
      try {
        markRemindersDelivered({ ids });
        lastReminderErrors.delete('mark');
      } catch (error) {
        reportReminderError('mark', error);
      }
    }
  };

  const whenDrained = () => {
    if (inFlight === 0) return Promise.resolve();
    return new Promise((resolvePromise) => { drained = resolvePromise; });
  };

  const emit = (entry) => {
    let line;
    if (options.json) {
      line = `${JSON.stringify(entry)}\n`;
    } else {
      // A failed card hook stands out, and a finished task's report details
      // follow its line without being cut.
      const head = entry.cardHookFailed ? `!!! ${entry.line}` : entry.line;
      const details = (entry.details ?? []).map((detail) => `  ${detail}\n`).join('');
      line = `${head}\n${details}${entry.summary ? `summary  ${entry.summary}\n` : ''}`;
    }
    inFlight += 1;
    // The cursor and reminder delivery advance only after this line is flushed,
    // so a watcher that dies or fails mid-print replays instead of losing it.
    process.stdout.write(line, (err) => {
      if (err) {
        writeFailed = true;
      } else if (entry.kind === 'reminder_due' && entry.reminderId) {
        pendingReminderIds.add(entry.reminderId);
      } else if (entry.kind === 'health_failed' && hooks.health) {
        pendingHookState.health = { command: hooks.health, failures: healthFailures, alerted: true };
      } else if (entry.kind === 'idle_work' && hooks.work && workAnswerByEntry.has(entry)) {
        pendingHookState.work = { command: hooks.work, lastAnswer: workAnswerByEntry.get(entry) };
        workAnswerByEntry.delete(entry);
      } else if (entry.kind === 'stopped_reminder' && entry.stoppedKey && stoppedSentAtByEntry.has(entry)) {
        pendingStopped.set(entry.stoppedKey, stoppedSentAtByEntry.get(entry));
        stoppedSentAtByEntry.delete(entry);
      }
      inFlight -= 1;
      if (inFlight === 0) {
        if (!writeFailed) flushCursor();
        const resolver = drained;
        drained = null;
        resolver?.();
      }
    });
  };

  const scan = () => {
    const batch = [];
    for (const run of runs) {
      const events = readJournalEvents(run.journal) ?? [];
      let boundary = run.handled;
      for (const event of events) {
        if (event.seq > boundary) boundary = event.seq;
        if (event.seq <= run.handled) continue;
        // Any new task event is activity: the idle alert is about a run where
        // nothing has happened, not one whose tasks are busy.
        const at = parseIsoMillis(event.at);
        if (at != null) lastActivityAt = Math.max(lastActivityAt, at);
        const enriched = enrichWatchEvent(run.runDir, event);
        for (const entry of Array.isArray(enriched) ? enriched : [enriched]) {
          if (includeAll || entry.actionable) batch.push(entry);
        }
      }
      if (boundary > (pendingCursor.get(run.runDir) ?? 0)) pendingCursor.set(run.runDir, boundary);
    }
    batch.sort((left, right) => {
      const leftAt = parseIsoMillis(left.at ?? left.timestamp) ?? 0;
      const rightAt = parseIsoMillis(right.at ?? right.timestamp) ?? 0;
      if (leftAt !== rightAt) return leftAt - rightAt;
      return left.seq - right.seq;
    });
    return batch;
  };

  const entryId = (entry) => entry.taskId ?? entry.itemId ?? entry.reminderId ?? entry.kind ?? 'event';

  // One cycle's readable events, before anything is printed: reconcile each
  // run, scan the journals, read reminders, and poll the external sources.
  const collect = ({ forceExternal = false } = {}) => {
    for (const runDir of runDirs) reconcileRun(runDir);
    const localBatch = scan();
    const dueReminders = readDueReminders();
    const manifests = runDirs.map((runDir) => readManifestQuiet(runDir));
    const stoppedDue = readStoppedReminders(manifests, localBatch);
    let batch;
    if (!externalHandles.length) {
      batch = [...localBatch, ...dueReminders, ...stoppedDue];
    } else {
      const notices = [];
      const level1 = [];
      let pendingCount = 0;
      let oldestPendingAt = null;
      for (const handle of externalHandles) {
        const polled = handle.poll();
        notices.push(...polled.notices);
        level1.push(...polled.level1);
        const info = handle.pendingInfo();
        pendingCount += info.count;
        if (info.oldestAt != null) {
          oldestPendingAt = oldestPendingAt == null ? info.oldestAt : Math.min(oldestPendingAt, info.oldestAt);
        }
      }
      const actionableLocal = localBatch.filter((entry) => entry.actionable);
      const otherLocal = includeAll ? localBatch.filter((entry) => !entry.actionable) : [];
      const flush = forceExternal || stoppedDue.length > 0 || decideExternalFlush({
        pendingCount,
        oldestPendingAt,
        now: clockNowMs(),
        seatFree: runsHaveFreeSeat(runDirs),
        localActions: actionableLocal.length + dueReminders.length,
      }).flush;
      const level3 = flush ? externalHandles.flatMap((handle) => handle.flushAll()) : [];
      // D49 order inside one cycle: source notices, level 1 (local work and due
      // reminders first, then external events touching running cards), level 2,
      // the batched level 3. A stopped reminder never holds owner comments.
      batch = [...notices, ...actionableLocal, ...dueReminders, ...level1, ...otherLocal, ...level3, ...stoppedDue];
    }
    // Hook events are produced between cycles and join the next batch.
    batch.push(...hookQueue.splice(0));
    return batch;
  };

  // A held gathering prints nothing and lets the cursor pass nothing: only the
  // in-memory handled boundary moves so the next scan skips what is already
  // held instead of reading it twice; the durable cursor stays at the last
  // printed sequence, so a watcher stopped or killed now replays the batch.
  const hold = () => {
    for (const run of runs) {
      run.handled = Math.max(run.handled, pendingCursor.get(run.runDir) ?? 0);
    }
    return 0;
  };

  // One printed batch: header, every complete entry, the route lines, the
  // cursor, the closing now: line, and the after hook once.
  const publish = async (batch) => {
    const manifests = runDirs.map((runDir) => readManifestQuiet(runDir));
    const routePlans = options.json ? [] : planRouteLines(batch, { runDirs, manifests });
    if (batch.length > 0) {
      if (!grouped) {
        const summaries = buildWatchSummaries({
          runDirs,
          manifests,
          options,
          cache: summaryCache,
          entries: batch,
        });
        batch.forEach((entry, index) => {
          entry.summary = summaries[index];
        });
      } else {
        const ids = [...new Set(batch.map(entryId))];
        process.stdout.write(`EVENTS ${batch.length}${ids.length ? `  ${ids.join(' ')}` : ''}\n`);
      }
    }
    for (const entry of batch) emit(entry);
    // An external entry is settled only after it is printed: the durable file
    // offset then advances over it.
    for (const handle of externalHandles) handle.settle(batch);
    // Capture the handled boundary before any route read await below, so a
    // flushed cursor that clears pendingCursor can never rewind the scan.
    for (const run of runs) {
      run.handled = Math.max(run.handled, pendingCursor.get(run.runDir) ?? 0);
    }
    // The `ROUTE` line trails the event in batch order; a slow provider read is
    // bounded and already started, so it can never delay the event line itself.
    for (const plan of routePlans) {
      let routeLine = null;
      try {
        routeLine = await plan.line();
      } catch {
        routeLine = null;
      }
      if (!routeLine || writeFailed) continue;
      process.stdout.write(`${routeLine}\n`);
    }
    await whenDrained();
    if (!writeFailed) flushCursor();
    if (batch.length > 0 && grouped) {
      process.stdout.write(`${formatNowLine({ runDirs, manifests, options, cache: summaryCache })}\n`);
    }
    if (batch.length > 0) await runAfterHook();
    return batch.length;
  };

  const cycle = async ({ forceExternal = false } = {}) => {
    const batch = collect({ forceExternal });
    if (gatherMs > 0) {
      // Only an ordinary event opens a gathering; a health event or a board
      // event alone prints at once, exactly as it did before gatherSec.
      if (!gathering && (forceExternal || !batch.some(startsGathering))) return publish(batch);
      if (!gathering) {
        // The window runs from the ordinary event that opened it, not from when
        // this watcher happened to notice it (an old replayed event never waits).
        const first = batch.find(startsGathering);
        const at = parseIsoMillis(first?.at) ?? clockNowMs();
        gathering = { entries: [], keys: new Set(), deadlineMs: at + gatherMs };
      }
      for (const entry of batch) {
        const key = gatherKey(entry);
        if (key && gathering.keys.has(key)) continue;
        if (key) gathering.keys.add(key);
        gathering.entries.push(entry);
      }
      // A board event ends the gathering at once and prints what was gathered
      // with it; a health event only joins; so does every ordinary event until
      // the window closes or nothing is left to happen.
      const ended = forceExternal
        || batch.some(endsGathering)
        || nothingLeftToRun(runDirs)
        || clockNowMs() >= gathering.deadlineMs;
      if (!ended) return hold();
      const entries = gathering.entries;
      gathering = null;
      return publish(entries);
    }
    return publish(batch);
  };

  for (const dir of new Set(runs.map((run) => dirname(run.journal)))) {
    try {
      const watcher = watch(dir, (_eventType, filename) => {
        if (!filename) {
          announce();
          return;
        }
        const name = String(filename);
        if (runs.some((run) => name === basename(run.journal) || name === basename(run.manifest))) {
          announce();
        }
      });
      watcher.once('error', () => {});
      watchers.push(watcher);
    } catch {
      // The bounded liveness rescan below keeps the watcher working.
    }
  }
  // Filesystem events are the primary wake-up path; this bounded rescan also
  // repairs a run whose supervisor died while no watcher was listening.
  const liveness = setInterval(() => {
    presence.beat();
    runTimedHooks();
    announce();
  }, 500);
  const stop = () => {
    if (stopped) return;
    stopped = true;
    clearInterval(liveness);
    for (const watcher of watchers) {
      try { watcher.close(); } catch {}
    }
    for (const handle of externalHandles) handle.stop();
  };

  const deadline = { handle: null };
  const stopDeadline = () => {
    if (deadline.handle) clearTimeout(deadline.handle);
    deadline.handle = null;
  };
  let timedOut = false;
  // The timeout means "no new actionable event for n seconds". A lingering
  // watcher re-arms it after every printed batch so it keeps that meaning, and a
  // one-shot watcher keeps its single absolute deadline. The timer only asks for
  // one last cycle: exiting inside it would drop a held external batch and any
  // queued stdout write.
  const armDeadline = () => {
    stopDeadline();
    if (timeoutMs <= 0) return;
    deadline.handle = setTimeout(() => {
      timedOut = true;
      announce();
    }, timeoutMs);
    if (typeof deadline.handle.unref === 'function') deadline.handle.unref();
  };
  armDeadline();

  const allRunsEnded = () => runDirs.length > 0 && runDirs.every((runDir) => runIsFinished(runDir));

  try {
    while (!stopped) {
      if (timedOut) {
        if (gathering) {
          // An event gathered inside the window is a new actionable event, so the
          // timeout re-arms instead of cutting the gathering short: only the
          // window, a board event, or an empty run ends the batch.
          timedOut = false;
          armDeadline();
          continue;
        }
        // The final cycle can still flush a held external batch. An event it
        // printed is a normal success: the cursor consumed it, so declaring a
        // timeout would make its reader discard the only copy.
        const printed = await cycle({ forceExternal: true });
        if (printed === 0) {
          process.stderr.write(`supervisor: watch timed out after ${timeoutMs}ms with no new actionable event\n`);
          process.exitCode = 4;
        }
        stop();
        return;
      }
      const printed = await cycle();
      if (once && printed > 0) {
        // A lingering watcher has already reported its first batch; it now keeps
        // streaming every later alert for the requested window instead of exiting
        // and leaving them unread until someone re-invokes it.
        if (lingerMs > 0) {
          if (lingerDeadline == null) lingerDeadline = Date.now() + lingerMs;
          armDeadline();
        } else {
          await cycle({ forceExternal: true });
          stop();
          return;
        }
      }
      if (allRunsEnded()) {
        await cycle({ forceExternal: true });
        return;
      }
      if (lingerDeadline != null && Date.now() >= lingerDeadline) {
        await cycle({ forceExternal: true });
        stop();
        return;
      }
      if (once && printed === 0) {
        // Nothing actionable yet: wait for the next wake-up instead of
        // re-invoking the caller with an empty batch.
        await waitForWake();
        continue;
      }
      await waitForWake();
    }
  } finally {
    stop();
    stopDeadline();
  }
}
