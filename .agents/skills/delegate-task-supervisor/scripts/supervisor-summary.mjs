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
import { basename, join } from 'node:path';

import { codeStaleness } from './supervisor-provenance.mjs';
import { runPaths } from './supervisor-core.mjs';

const SUMMARY_COMMAND_TIMEOUT_MS = 10_000;
const GIT_TIMEOUT_MS = 2_000;
const VERSION_TIMEOUT_MS = 3_000;
// Commit staleness moves slowly, while events can arrive in bursts: one small
// cached read keeps a burst from spawning a git child per event.
const BEHIND_CACHE_TTL_MS = 5_000;

/** Compact rendering of one session route for an event line. */
export function formatRoute(route) {
  if (!route || typeof route !== 'object') return null;
  return `provider=${route.providerInstanceId ?? '-'} model=${route.model ?? '-'}`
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

function behindOriginMain(cwd, commit) {
  if (!commit || !/^[0-9a-f]{7,40}$/i.test(commit)) return null;
  if (!cwd || !existsSync(cwd)) return null;
  const originMain = git(['rev-parse', '--verify', '--quiet', 'origin/main'], cwd);
  if (!originMain) return null;
  const behind = Number(git(['rev-list', '--count', `${commit}..origin/main`], cwd));
  return Number.isInteger(behind) && behind >= 0 ? behind : null;
}

function readTasks(runDir) {
  try {
    const doc = JSON.parse(readFileSync(runPaths(runDir).tasks, 'utf8'));
    return Array.isArray(doc?.tasks) ? doc.tasks : [];
  } catch {
    return [];
  }
}

function taskArg(args, flag) {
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

/** The route Sanad's own CLI reports for the binary, including its build commit. */
function cliBehindForTask(task, fallbackRoots) {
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
    for (const root of fallbackRoots) {
      const behind = behindOriginMain(root, commit);
      if (behind != null) return behind;
    }
    return null;
  }
  if (/^(fvm|dart)(\.(exe|cmd|bat))?$/.test(base)) {
    const checkout = task.sourceRoot || task.spawnCwd || task.workspace;
    const commit = headCommit(checkout);
    return behindOriginMain(checkout, commit);
  }
  return null;
}

/**
 * The source checkout of the daemon a task talks to.
 *
 * `sanad-dev` records a live lease under `<home>/dev/runtime-launcher-<port>.json`
 * with the running runtime's `source_root` and `source_commit`. Reading the
 * record is a local file read with no subprocess and no socket call; when the
 * lease family is absent the task's declared `sourceRoot` is the fallback.
 */
function daemonSourceForHomes(homes, tasks) {
  const candidates = [];
  for (const home of homes) {
    if (!home) continue;
    const dir = join(home, 'dev');
    if (!existsSync(dir)) continue;
    let names;
    try {
      names = readdirSync(dir);
    } catch {
      continue;
    }
    for (const name of names) {
      if (!/^runtime-launcher-\d+\.json$/.test(name)) continue;
      let lease;
      try {
        lease = JSON.parse(readFileSync(join(dir, name), 'utf8'));
      } catch {
        continue;
      }
      if (!lease?.source_root || !processAlive(Number(lease.launcher_pid))) continue;
      candidates.push({
        root: lease.source_root,
        commit: lease.source_commit || null,
        updatedAt: String(lease.updated_at ?? ''),
      });
    }
  }
  candidates.sort((left, right) => right.updatedAt.localeCompare(left.updatedAt));
  if (candidates[0]) return candidates[0];
  const fallback = tasks.find((task) => task?.sourceRoot);
  if (fallback) {
    return { root: fallback.sourceRoot, commit: headCommit(fallback.sourceRoot), updatedAt: '' };
  }
  return null;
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

/**
 * The whole one-line situation summary for the current event batch.
 *
 * Every input is a cheap local read: manifests/tasks JSON, optional configured
 * command output, bounded git refs, one `statfsSync`, and `stat` calls for the
 * configured file caps. `cache` is owned by the watcher for its lifetime.
 */
export function buildWatchSummary({ runDirs, manifests, options, cache = {} }) {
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
  const parts = [`seats ${active}/${max} queued=${queued}`];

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
    parts.push(condensed ?? 'situation=unavailable');
  }

  const tasks = runDirs.flatMap((runDir) => readTasks(runDir));
  const homes = [...new Set(tasks.map((task) => task?.home ?? taskArg(task?.args, '--home')).filter(Boolean))];
  const now = Date.now();
  if (!cache.behind || now - cache.behind.at > BEHIND_CACHE_TTL_MS) {
    const supervisorCode = manifests.find((manifest) => manifest?.code)?.code ?? null;
    const supervisorRoot = supervisorCode?.root ?? null;
    const fallbackRoots = [...new Set([
      supervisorRoot,
      ...tasks.map((task) => task?.sourceRoot),
      ...tasks.map((task) => task?.spawnCwd || task?.workspace),
    ].filter(Boolean))];
    // CLI identity never changes inside one watcher process, so probe it once.
    if (cache.cli === undefined) {
      const sanadTask = tasks.find((task) => task?.implementer === 'sanad' && task?.command && !task?.remote);
      const firstTask = sanadTask ?? tasks.find((task) => task?.command);
      cache.cli = firstTask ? cliBehindForTask(firstTask, fallbackRoots) : null;
    }
    const staleness = supervisorCode ? codeStaleness(supervisorCode) : null;
    const supervisorBehind = staleness?.behind ?? null;
    const daemon = daemonSourceForHomes(homes, tasks);
    const daemonBehind = daemon
      ? behindOriginMain(daemon.root, daemon.commit || headCommit(daemon.root))
      : null;
    cache.behind = { at: now, cli: cache.cli, daemon: daemonBehind, sup: supervisorBehind };
  }
  const behind = cache.behind;
  const label = (value) => (value == null ? '?' : String(value));
  parts.push(`behind cli=${label(behind.cli)} daemon=${label(behind.daemon)} sup=${label(behind.sup)}`);

  const disk = diskFree();
  if (disk) parts.push(`disk ${disk}`);

  const caps = capSegment(parseSizeCaps(options?.sizeCaps ?? []));
  if (caps) parts.push(`caps ${caps}`);

  return parts.join('  ');
}
