// The compact per-event situation summary `watch` prints after each event.
//
// A coordinator used to wrap `supervisor.mjs watch` in a machine-local script
// that ran an inventory command, measured disk free, checked file-size caps,
// and compared the running commit of three code paths with `origin/main` after
// every event. That wrapper is retired: the same one-line summary is built in
// from cheap local reads only. No network, no per-session CLI calls, and no
// subprocess for disk free (one `statfsSync` call, omitted when the runtime
// does not expose it).

import { spawnSync, execFileSync } from 'node:child_process';
import { existsSync, readdirSync, readFileSync, statfsSync, statSync } from 'node:fs';
import { basename, join, resolve } from 'node:path';

import { codeStaleness } from './supervisor-provenance.mjs';
import { formatDuration, parseIsoMillis, runPaths, startAfterVerdict } from './supervisor-core.mjs';
import { STOPPED_STATUSES, TERMINAL_STATUSES } from './supervisor-events.mjs';
import { clockNowMs } from './supervisor-test-clock.mjs';

const SUMMARY_COMMAND_TIMEOUT_MS = 10_000;
const GIT_TIMEOUT_MS = 2_000;
const VERSION_TIMEOUT_MS = 3_000;

/** Compact rendering of one session route for an event line. */
export function formatRoute(route) {
  if (!route || typeof route !== 'object') return null;
  return `provider=${route.providerInstanceId ?? route.provider ?? '-'} model=${route.model ?? '-'}`
    + ` thinking=${route.thinkingMode ?? '-'} rev=${route.revision ?? '-'}`;
}

/** Validates `--size-cap path:bytes` entries once, before the watcher runs. */
export function parseSizeCaps(entries) {
  const result = [];
  for (const entry of entries ?? []) {
    if (typeof entry !== 'string' || !entry.trim()) {
      throw new Error('--size-cap must be <path>:<bytes>');
    }
    const separator = entry.lastIndexOf(':');
    if (separator <= 0) throw new Error(`--size-cap must be <path>:<bytes>: ${entry}`);
    const path = entry.slice(0, separator).trim();
    const capBytes = Number(entry.slice(separator + 1));
    if (!path || !Number.isInteger(capBytes) || capBytes < 1) {
      throw new Error(`--size-cap must be <path>:<positive bytes>: ${entry}`);
    }
    result.push({ path, capBytes });
  }
  return result;
}

function formatBytes(bytes) {
  if (!Number.isFinite(bytes) || bytes < 0) return '-';
  let value = bytes;
  const units = ['B', 'K', 'M', 'G', 'T'];
  let unit = 0;
  while (value >= 1024 && unit < units.length - 1) {
    value /= 1024;
    unit += 1;
  }
  return unit === 0 ? `${Math.round(value)}B` : `${value.toFixed(value >= 100 ? 0 : 1)}${units[unit]}`;
}

function git(args, cwd) {
  if (!cwd || !existsSync(cwd)) return null;
  try {
    const value = execFileSync('git', args, {
      cwd,
      encoding: 'utf8',
      stdio: ['ignore', 'pipe', 'ignore'],
      timeout: GIT_TIMEOUT_MS,
      windowsHide: true,
    });
    const trimmed = String(value ?? '').trim();
    return trimmed === '' ? null : trimmed;
  } catch {
    return null;
  }
}

function headCommit(cwd) {
  return git(['rev-parse', 'HEAD'], cwd);
}

export function behindOriginMain(cwd, commit) {
  if (!commit || !/^[0-9a-f]{7,40}$/i.test(commit)) return null;
  if (!cwd || !existsSync(cwd)) return null;
  const originMain = git(['rev-parse', '--verify', '--quiet', 'origin/main'], cwd);
  if (!originMain) return null;
  const raw = git(['rev-list', '--count', `${commit}..origin/main`], cwd);
  if (raw == null || !/^\d+$/.test(raw)) return null;
  const behind = Number(raw);
  return Number.isInteger(behind) && behind >= 0 ? behind : null;
}

export function readTasks(runDir) {
  try {
    const doc = JSON.parse(readFileSync(runPaths(runDir).tasks, 'utf8'));
    return Array.isArray(doc?.tasks) ? doc.tasks : [];
  } catch {
    return [];
  }
}

export function taskArg(args, flag) {
  if (!Array.isArray(args)) return null;
  for (let index = 0; index < args.length; index += 1) {
    const token = args[index];
    if (token === flag) return args[index + 1] ?? null;
    if (typeof token === 'string' && token.startsWith(`${flag}=`)) return token.slice(flag.length + 1);
  }
  return null;
}

function processAlive(pid) {
  if (!Number.isInteger(pid) || pid <= 0) return false;
  try {
    process.kill(pid, 0);
    return true;
  } catch {
    return false;
  }
}

/**
 * The build identity of the delegation CLI a task spawns, cached once per
 * watcher process. Only the commit (not its distance from a moving local ref)
 * is cached; the count is recomputed against the local `origin/main` on every
 * refresh so a fetch or local update is visible immediately.
 */
function cliIdentityForTask(task, fallbackRoots) {
  if (!task?.command) return null;
  const base = basename(task.command).toLowerCase();
  const cwd = task.spawnCwd || task.workspace || process.cwd();
  if (/^sanad(\.(exe|cmd|bat))?$/.test(base)) {
    const probe = spawnSync(task.command, ['--version'], {
      cwd,
      env: process.env,
      encoding: 'utf8',
      timeout: VERSION_TIMEOUT_MS,
      windowsHide: true,
      stdio: ['ignore', 'pipe', 'ignore'],
    });
    const output = `${probe.stdout ?? ''}\n${probe.stderr ?? ''}`;
    const match = output.match(/\bCommit:\s*([0-9a-f]{7,40})\b/i)
      ?? output.match(/\bcommit\s*[:=]\s*([0-9a-f]{7,40})\b/i);
    const commit = match?.[1] ?? null;
    if (!commit) return null;
    return {
      commit,
      roots: [...new Set([
        task.sourceRoot,
        task.spawnCwd || task.workspace,
        ...fallbackRoots,
      ].filter(Boolean))],
    };
  }
  if (/^(fvm|dart)(\.(exe|cmd|bat))?$/.test(base)) {
    const checkout = task.sourceRoot || task.spawnCwd || task.workspace;
    const commit = headCommit(checkout);
    if (!commit) return null;
    return {
      commit,
      roots: [...new Set([checkout, ...fallbackRoots].filter(Boolean))],
    };
  }
  return null;
}

function cliBehindFromIdentity(identity) {
  if (!identity?.commit) return null;
  for (const root of identity.roots ?? []) {
    const behind = behindOriginMain(root, identity.commit);
    if (behind != null) return behind;
  }
  return null;
}

function endpointPort(value) {
  if (value == null) return null;
  const text = String(value).trim();
  if (!text) return null;
  if (/^\d+$/.test(text)) return Number(text);
  try {
    const parsed = new URL(text);
    if (parsed.port) return Number(parsed.port);
    if (parsed.protocol === 'http:') return 80;
    if (parsed.protocol === 'https:') return 443;
  } catch {
    const match = text.match(/:(\d+)(?:\/|$)/);
    if (match) return Number(match[1]);
  }
  return null;
}

/**
 * Live `sanad-dev` runtime leases under one task Home. A lease whose launcher
 * is gone is not a running daemon and is ignored.
 */
function liveRuntimeLeases(home) {
  if (!home) return [];
  const dir = join(home, 'dev');
  if (!existsSync(dir)) return [];
  let names;
  try {
    names = readdirSync(dir);
  } catch {
    return [];
  }
  const leases = [];
  for (const name of names) {
    const fileMatch = name.match(/^runtime-launcher-(\d+)\.json$/);
    if (!fileMatch) continue;
    let lease;
    try {
      lease = JSON.parse(readFileSync(join(dir, name), 'utf8'));
    } catch {
      continue;
    }
    if (!lease?.source_root || !processAlive(Number(lease.launcher_pid))) continue;
    if (lease.sanad_home && resolve(String(lease.sanad_home)) !== resolve(home)) continue;
    const leasePort = Number.isInteger(Number(lease.agent_port))
      ? Number(lease.agent_port)
      : Number(fileMatch[1]);
    leases.push({
      root: String(lease.source_root),
      commit: lease.source_commit ? String(lease.source_commit).trim() : null,
      port: leasePort,
    });
  }
  return leases;
}

/**
 * The running daemon for one event, identified by the event task's Home and
 * gateway endpoint. A missing Home, a remote task, an ambiguous Home, or an
 * endpoint with no matching live lease is unknown (`?`) instead of borrowing
 * another runtime's commit or the checkout's current HEAD.
 */
function daemonBehindForEvent({ eventTask, daemonCache }) {
  if (!eventTask || eventTask.remote) return null;
  const home = eventTask.home ?? taskArg(eventTask.args, '--home') ?? null;
  if (!home) return null;
  const gateway = taskArg(eventTask.args, '--gateway-url')
    ?? eventTask.gatewayUrl
    ?? eventTask.endpoint
    ?? null;
  const port = endpointPort(gateway);
  const key = `${resolve(home)}|${port ?? gateway ?? ''}`;
  if (daemonCache?.has(key)) return daemonCache.get(key);
  const leases = liveRuntimeLeases(home);
  let match = null;
  if (port != null) {
    const exact = leases.filter((lease) => lease.port === port);
    if (exact.length === 1) match = exact[0];
  } else if (leases.length === 1) {
    match = leases[0];
  }
  const behind = match?.root && match?.commit
    ? behindOriginMain(match.root, match.commit)
    : null;
  daemonCache?.set(key, behind);
  return behind;
}

/** Condenses an inventory command's output into one short status segment. */
export function condenseSummaryOutput(stdout) {
  const text = typeof stdout === 'string' ? stdout : '';
  const trimmed = text.trim();
  if (!trimmed) return null;
  if (trimmed.startsWith('{')) {
    try {
      const doc = JSON.parse(trimmed);
      const fromJson = condenseInventoryJson(doc);
      if (fromJson) return fromJson;
    } catch {
      // Not JSON; fall through to the text projection.
    }
  }
  const lines = text.split(/\r?\n/);
  let safe = 0;
  let keep = 0;
  let dirty = 0;
  let worktreeTotal = null;
  let sawWorktree = false;
  let orphanCount = null;
  let testRunning = 0;
  let testTotal = 0;
  let sawTest = false;
  let section = null;
  for (const raw of lines) {
    const line = raw.trim();
    if (!line) continue;
    if (/^Worktrees \(\d+\)/.test(line)) { section = 'worktrees'; continue; }
    if (/^Test Homes \(\d+\)/.test(line)) { section = 'test'; continue; }
    const orphanHeader = line.match(/^Orphans \((\d+)\)/);
    if (orphanHeader) {
      section = 'orphans';
      orphanCount = Number(orphanHeader[1]);
      continue;
    }
    if (/^(Runtimes|Clients) \(/.test(line)) { section = 'other'; continue; }
    const removeMatch = line.match(/\bremove=(safe|keep)\b/);
    if (removeMatch) {
      sawWorktree = true;
      if (removeMatch[1] === 'safe') safe += 1;
      else keep += 1;
      const dirtyMatch = line.match(/\bdirty=(\d+)\b/);
      if (dirtyMatch && Number(dirtyMatch[1]) > 0) dirty += 1;
      continue;
    }
    const stateMatch = line.match(/\bstate=(running|stopped)\b/);
    if (stateMatch) {
      sawTest = true;
      testTotal += 1;
      if (stateMatch[1] === 'running') testRunning += 1;
      continue;
    }
    const totalMatch = line.match(/^Total:\s*(\d+)\s*worktrees?.*?\b(\d+)\s*orphans?/);
    if (totalMatch) {
      worktreeTotal = Number(totalMatch[1]);
      if (orphanCount == null) orphanCount = Number(totalMatch[2]);
    }
  }
  if (sawWorktree || sawTest || orphanCount != null || worktreeTotal != null) {
    const parts = [];
    if (sawWorktree || worktreeTotal != null) {
      const total = worktreeTotal != null ? worktreeTotal : safe + keep;
      parts.push(`worktrees=${total} safe=${safe} keep=${keep} dirty=${dirty}`);
    }
    if (orphanCount != null) parts.push(`orphans=${orphanCount}`);
    if (sawTest) parts.push(`test-env=${testRunning}/${testTotal}`);
    return parts.join(' ');
  }
  const last = lines.map((line) => line.trim()).filter(Boolean).pop() ?? '';
  const condensed = last.replace(/\s+/g, ' ').trim().slice(0, 160);
  return condensed || null;
}

function condenseInventoryJson(doc) {
  if (!doc || typeof doc !== 'object') return null;
  const summary = doc.summary && typeof doc.summary === 'object' ? doc.summary : null;
  const worktrees = Array.isArray(doc.worktrees) ? doc.worktrees : null;
  const testHomes = Array.isArray(doc.test_homes) ? doc.test_homes : null;
  if (!summary && !worktrees && !testHomes) return null;
  const safeFromRows = worktrees
    ? worktrees.filter((row) => (row?.removal?.verdict ?? row?.removal) === 'safe').length
    : 0;
  const safe = Number.isInteger(summary?.removal_safe) ? summary.removal_safe : safeFromRows;
  const total = Number.isInteger(summary?.worktrees)
    ? summary.worktrees
    : (worktrees?.length ?? safe);
  const keep = Number.isInteger(summary?.removal_keep) ? summary.removal_keep : Math.max(0, total - safe);
  const dirty = worktrees
    ? worktrees.filter((row) => Number(row?.dirty_count ?? row?.dirtyCount ?? 0) > 0).length
    : 0;
  const parts = [`worktrees=${total} safe=${safe} keep=${keep} dirty=${dirty}`];
  if (Number.isInteger(summary?.orphans)) parts.push(`orphans=${summary.orphans}`);
  else if (Array.isArray(doc.orphans)) parts.push(`orphans=${doc.orphans.length}`);
  if (testHomes) {
    const running = testHomes.filter((slot) => slot?.state === 'running').length;
    parts.push(`test-env=${running}/${testHomes.length}`);
  }
  return parts.join(' ');
}

function diskFree() {
  if (typeof statfsSync !== 'function') return null;
  try {
    const stats = statfsSync(process.cwd());
    const available = Number(stats.bavail) * Number(stats.bsize);
    return Number.isFinite(available) ? formatBytes(available) : null;
  } catch {
    return null;
  }
}

function capSegment(caps) {
  const parts = [];
  for (const { path, capBytes } of caps) {
    const label = basename(path);
    let size;
    try {
      size = statSync(path).size;
    } catch {
      parts.push(`${label}=missing`);
      continue;
    }
    parts.push(`${label}=${formatBytes(size)}/${formatBytes(capBytes)} ${size > capBytes ? 'OVER' : 'ok'}`);
  }
  return parts.join(' ');
}

function buildSharedSummary({ runDirs, manifests, options, cache = {} }) {
  let active = 0;
  let max = 0;
  let queued = 0;
  for (const manifest of manifests) {
    if (!manifest || typeof manifest !== 'object') continue;
    if (Number.isInteger(manifest.active)) active += manifest.active;
    if (Number.isInteger(manifest.maxConcurrency)) max += manifest.maxConcurrency;
    for (const task of Object.values(manifest.tasks ?? {})) {
      if (task?.status === 'queued') queued += 1;
    }
  }
  const seats = `seats ${active}/${max} queued=${queued}`;

  let situation = null;
  const summaryCommand = options?.['summary-command'];
  if (summaryCommand) {
    const probe = spawnSync(summaryCommand, {
      shell: true,
      cwd: process.cwd(),
      env: process.env,
      encoding: 'utf8',
      timeout: SUMMARY_COMMAND_TIMEOUT_MS,
      maxBuffer: 4 * 1024 * 1024,
      windowsHide: true,
      stdio: ['ignore', 'pipe', 'pipe'],
    });
    const condensed = probe.error == null && probe.status === 0
      ? condenseSummaryOutput(probe.stdout)
      : null;
    situation = condensed ?? 'situation=unavailable';
  }

  const tasks = runDirs.flatMap((runDir) => readTasks(runDir));
  const supervisorCode = manifests.find((manifest) => manifest?.code)?.code ?? null;
  const supervisorRoot = supervisorCode?.root ?? null;
  const fallbackRoots = [...new Set([
    supervisorRoot,
    ...tasks.map((task) => task?.sourceRoot),
    ...tasks.map((task) => task?.spawnCwd || task?.workspace),
  ].filter(Boolean))];
  // Only the CLI build identity is cached for the watcher's lifetime; its
  // distance from `origin/main` is recomputed on every refresh.
  if (cache.cli === undefined) {
    const sanadTask = tasks.find((task) => task?.implementer === 'sanad' && task?.command && !task?.remote);
    const firstTask = sanadTask ?? tasks.find((task) => task?.command);
    cache.cli = firstTask ? cliIdentityForTask(firstTask, fallbackRoots) : null;
  }
  const cli = cache.cli ? cliBehindFromIdentity(cache.cli) : null;
  const staleness = supervisorCode ? codeStaleness(supervisorCode) : null;
  const sup = staleness?.behind ?? null;
  const disk = diskFree();
  const caps = capSegment(parseSizeCaps(options?.sizeCaps ?? []));

  return { seats, situation, cli, sup, disk, caps };
}

function formatSummaryLine(shared, daemonBehind) {
  const parts = [shared.seats];
  if (shared.situation) parts.push(shared.situation);
  const label = (value) => (value == null ? '?' : String(value));
  parts.push(`behind cli=${label(shared.cli)} daemon=${label(daemonBehind)} sup=${label(shared.sup)}`);
  if (shared.disk) parts.push(`disk ${shared.disk}`);
  if (shared.caps) parts.push(`caps ${shared.caps}`);
  return parts.join('  ');
}

export function stoppedTask(task, manifest, now) {
  const retryScheduled = (state) => state?.status === 'blocked' && parseIsoMillis(state.nextRetryAt) > now;
  if (task.cancellationRequested || retryScheduled(task)) return null;
  if (task.status === 'queued' && task.startAfter) {
    const { reason } = startAfterVerdict(manifest, task.startAfter);
    if (!reason) return null;
    const prerequisite = manifest.tasks[task.startAfter];
    if (retryScheduled(prerequisite)) return null;
    const since = Math.max(parseIsoMillis(task.queuedAt) ?? 0,
      parseIsoMillis(prerequisite?.finishedAt ?? prerequisite?.blockedAt) ?? 0);
    return { reason: `start_after_unmet: ${reason}`, since: since || null, action: 'cancel, or resolve the prerequisite' };
  }
  if (task.status !== 'held' && !STOPPED_STATUSES.has(task.status)) return null;
  return {
    reason: task.cause ?? task.daemonRetryReason ?? task.status,
    since: parseIsoMillis(task.stateSince) ?? parseIsoMillis(task.blockedAt) ?? parseIsoMillis(task.startedAt),
    action: task.status === 'held' ? 'enqueue, or cancel' : 'continue, or cancel and dispatch again',
  };
}

/** The closing line of a grouped batch; unknown or current versions stay quiet. */
export function formatNowLine({ runDirs, manifests, options, cache = {} }) {
  const shared = buildSharedSummary({ runDirs, manifests, options, cache });
  const now = clockNowMs();
  const stopped = [];
  const running = [];
  let max = 0;
  let queued = 0;
  for (const manifest of manifests) {
    if (!manifest || typeof manifest !== 'object') continue;
    if (Number.isInteger(manifest.maxConcurrency)) max += manifest.maxConcurrency;
    for (const task of Object.values(manifest.tasks ?? {})) {
      if (!task || TERMINAL_STATUSES.has(task.status)) continue;
      const stop = stoppedTask(task, manifest, now);
      if (stop) {
        const { reason, since } = stop;
        stopped.push(`${task.id} (${since == null ? reason : `${reason}, ${formatDuration(Math.max(0, now - since))}`})`);
        continue;
      }
      if (task.status === 'queued') { queued += 1; continue; }
      if (task.status === 'held') continue;
      const since = parseIsoMillis(task.stateSince) ?? parseIsoMillis(task.startedAt);
      running.push(since == null ? task.id : `${task.id} (${formatDuration(Math.max(0, now - since))})`);
    }
  }
  const parts = [];
  if (stopped.length) parts.push(`STOPPED, needs you: ${stopped.join(', ')}`);
  parts.push(`seats ${running.length}/${max} queued=${queued}`);
  if (shared.situation) parts.push(shared.situation);
  parts.push(`running: ${running.length ? running.join(', ') : 'none'}`);
  const firstTask = runDirs.flatMap((runDir) => readTasks(runDir)).find((task) => Array.isArray(task?.args) && task.args.length) ?? null;
  const daemon = daemonBehindForEvent({ eventTask: firstTask, daemonCache: new Map() });
  const behind = [];
  if (Number(shared.cli) > 0) behind.push(`cli=${shared.cli}`);
  if (Number(daemon) > 0) behind.push(`daemon=${daemon}`);
  if (Number(shared.sup) > 0) behind.push(`sup=${shared.sup}`);
  if (behind.length) parts.push(`behind ${behind.join(' ')}`);
  return `now: ${parts.join('  ')}`;
}

/**
 * The whole one-line situation summary for one event context.
 *
 * Every input is a cheap local read: manifests/tasks JSON, optional configured
 * command output, bounded git refs, one `statfsSync`, and `stat` calls for the
 * configured file caps. `cache` is owned by the watcher for its lifetime.
 */
export function buildWatchSummary({
  runDirs,
  manifests,
  options,
  cache = {},
  eventTask = null,
  daemonCache = new Map(),
}) {
  const shared = buildSharedSummary({ runDirs, manifests, options, cache });
  const daemon = daemonBehindForEvent({ eventTask, daemonCache });
  return formatSummaryLine(shared, daemon);
}

/**
 * Summaries for one event batch: shared reads (seats, configured command, disk,
 * caps, CLI, supervisor code) run once, while each event resolves its own
 * runtime from its task Home and endpoint, reusing one result per runtime
 * within the batch.
 */
export function buildWatchSummaries({
  runDirs,
  manifests,
  options,
  cache = {},
  entries = [],
}) {
  const shared = buildSharedSummary({ runDirs, manifests, options, cache });
  const tasksByRun = new Map(runDirs.map((runDir) => [resolve(runDir), readTasks(runDir)]));
  const daemonCache = new Map();
  return entries.map((entry) => {
    const tasks = tasksByRun.get(resolve(entry.run ?? '')) ?? [];
    const eventTask = entry.taskId
      ? tasks.find((task) => task?.id === entry.taskId) ?? null
      : null;
    const daemon = daemonBehindForEvent({ eventTask, daemonCache });
    return formatSummaryLine(shared, daemon);
  });
}
