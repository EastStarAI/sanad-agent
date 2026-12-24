// The watch/guard pair's machine-local presence.
//
// A coordinator is identified by its watch cursor file, so two coordinators on
// one machine never share a heartbeat. Each side keeps one small JSON record with
// its pid, that process's start token, and a heartbeat:
//
// - a killed process fails the liveness check, whatever the file says;
// - a reused pid keeps the number but not the start token, so it is not live;
// - a restart replaces a stale record instead of inheriting it;
// - a suspended machine is handled by the guard, which restarts its absence
//   count when one loop gap is far larger than the sleep interval.
//
// `guard` waits while a watch of the same coordinator runs, tolerates the
// normal gap between two watches, and ends with one line after the limit.
// `watch` prints one short notice when no guard is live, recorded in
// `notice.json` so a once-a-minute watcher loop does not repeat it.

import { spawnSync } from 'node:child_process';
import { existsSync, readFileSync, realpathSync } from 'node:fs';
import { basename, dirname, join, resolve } from 'node:path';

import {
  fail,
  formatDuration,
  processIsAlive,
  readJournalEvents,
  secondsOption,
  sha256,
  sleepSync,
  withFileLock,
  writeJsonAtomic,
} from './supervisor-core.mjs';
import { dueReminders } from './supervisor-reminders.mjs';
import { configRoot } from './supervisor-registry.mjs';
import { guardCursor } from './supervisor-watch-config.mjs';
import { clockNowMs } from './supervisor-test-clock.mjs';

export const PRESENCE_VERSION = 'delegate-presence.v1';
export const DEFAULT_ABSENT_MS = 10 * 60_000;
export const DEFAULT_INTERVAL_MS = 5_000;
const PRESENCE_STALE_MS = 15_000;
// One gap this much larger than the loop interval is a suspend/resume (or a long
// stall), not absence: the count restarts instead of charging suspended time.
const SLEEP_JUMP_MS = 30_000;
// Five seconds stays well inside PRESENCE_STALE_MS and keeps the watch's 500 ms
// liveness tick from rewriting the record every second.
const HEARTBEAT_MS = 5_000;

// The cursor may not exist yet at the first start: resolve the nearest existing
// ancestor and re-append the missing tail, so a symlinked folder gives the same
// identity before and after the file is created.
function canonicalPath(path) {
  const absolute = resolve(path);
  let existing = absolute;
  const missing = [];
  while (!existsSync(existing) && dirname(existing) !== existing) {
    missing.unshift(basename(existing));
    existing = dirname(existing);
  }
  try {
    return join(realpathSync(existing), ...missing);
  } catch {
    return absolute;
  }
}

export function coordinatorIdentity({ cursor } = {}) {
  return `cursor:${canonicalPath(cursor)}`;
}

export function presencePaths(identity, { configDir = configRoot() } = {}) {
  const dir = join(configDir, 'delegate-task-supervisor', 'presence', sha256(identity).slice(0, 24));
  return {
    dir,
    watch: join(dir, 'watch.json'),
    guard: join(dir, 'guard.json'),
    notice: join(dir, 'notice.json'),
  };
}

// The process start token tells a live owner from a later process that reused
// its pid. Windows has no portable `ps`, so there the heartbeat is the only
// evidence and a suspended process can read as absent until it beats again.
function processStartToken(pid) {
  if (process.platform === 'win32') return null;
  const result = spawnSync('ps', ['-p', String(pid), '-o', 'lstart='], {
    encoding: 'utf8',
    env: { ...process.env, LC_ALL: 'C' },
  });
  if (result.error || result.status !== 0) return null;
  const token = result.stdout.trim();
  return token || null;
}

export function readPresence(kind, identity, options = {}) {
  const path = presencePaths(identity, options)[kind];
  if (!existsSync(path)) return null;
  try {
    const record = JSON.parse(readFileSync(path, 'utf8'));
    if (record?.version !== PRESENCE_VERSION || record.kind !== kind || record.identity !== identity) return null;
    if (!Number.isInteger(record.pid) || record.pid <= 0 || !Number.isFinite(record.updatedAtMs)) return null;
    return record;
  } catch {
    // A damaged record cannot name a live owner; the next start replaces it.
    return null;
  }
}

let ownStartToken;
function cachedStartToken() {
  if (ownStartToken === undefined) ownStartToken = processStartToken(process.pid);
  return ownStartToken;
}

export function writePresence(kind, identity, { nowMs = clockNowMs(), configDir = configRoot() } = {}) {
  const paths = presencePaths(identity, { configDir });
  const previous = readPresence(kind, identity, { configDir });
  const record = {
    version: PRESENCE_VERSION,
    kind,
    identity,
    pid: process.pid,
    pidStart: cachedStartToken(),
    startedAtMs: previous?.pid === process.pid && Number.isFinite(previous.startedAtMs) ? previous.startedAtMs : nowMs,
    updatedAtMs: nowMs,
  };
  writeJsonAtomic(paths[kind], record);
  return record;
}

export function presenceIsLive(record, { nowMs = clockNowMs() } = {}) {
  if (!record || !processIsAlive(record.pid)) return false;
  if (nowMs - record.updatedAtMs <= PRESENCE_STALE_MS) return true;
  const token = processStartToken(record.pid);
  return token != null && record.pidStart != null && token === record.pidStart;
}

function readNotice(identity, options) {
  const path = presencePaths(identity, options).notice;
  if (!existsSync(path)) return null;
  try {
    const notice = JSON.parse(readFileSync(path, 'utf8'));
    return notice && typeof notice === 'object' ? notice : null;
  } catch {
    return null;
  }
}

// A guard sighting ends the current notice episode: the next absence is worth
// one new line even though an earlier one was already printed.
export function noteGuardSeen({ identity, configDir = configRoot() } = {}) {
  const notice = readNotice(identity, { configDir });
  if (notice && notice.lastNoticedAtMs == null) return;
  writeJsonAtomic(presencePaths(identity, { configDir }).notice, { ...notice, lastNoticedAtMs: null });
}

// One notice per guard-absence episode: a watch chain that restarts every
// minute prints nothing after the first line until a guard has run and gone.
export function noteWatchStart({ identity, nowMs = clockNowMs(), configDir = configRoot() } = {}) {
  const guard = readPresence('guard', identity, { configDir });
  if (presenceIsLive(guard, { nowMs })) return null;
  const notice = readNotice(identity, { configDir });
  const lastNoticed = notice?.lastNoticedAtMs;
  if (typeof lastNoticed === 'number' && Number.isFinite(lastNoticed)) return null;
  writeJsonAtomic(presencePaths(identity, { configDir }).notice, { ...notice, lastNoticedAtMs: nowMs });
  return 'no guard is running for this coordinator; start one with: supervisor.mjs guard --cursor <file>';
}

const quietly = (write) => {
  try { return write(); } catch { return null; }
};

// Registers this watch process and returns its throttled heartbeat plus the
// one-time notice (null when a guard is live or one was already printed).
// Presence is best-effort: a directory in a record's place, an unwritable
// folder, or a full disk must never stop the watch itself.
export function watchPresenceStart({ identity, nowMs = clockNowMs(), configDir = configRoot() } = {}) {
  const notice = quietly(() => noteWatchStart({ identity, nowMs, configDir }));
  quietly(() => writePresence('watch', identity, { nowMs, configDir }));
  let lastBeatMs = nowMs;
  return {
    notice,
    beat(beatMs = clockNowMs()) {
      if (beatMs - lastBeatMs < HEARTBEAT_MS) return;
      lastBeatMs = beatMs;
      quietly(() => writePresence('watch', identity, { nowMs: beatMs, configDir }));
    },
  };
}

function lastJournalSeq(runDir) {
  const events = readJournalEvents(join(runDir, 'events.jsonl'));
  if (events == null) return null;
  return events.reduce((last, event) => Math.max(last, event.seq), 0);
}

function unreadEventCount(cursorPath) {
  if (!cursorPath || !existsSync(cursorPath)) return null;
  try {
    const cursor = JSON.parse(readFileSync(cursorPath, 'utf8'));
    if (!cursor || typeof cursor.runs !== 'object' || cursor.runs === null) return 0;
    let unread = 0;
    for (const [runDir, entry] of Object.entries(cursor.runs)) {
      const seq = Number(entry?.seq);
      const last = lastJournalSeq(runDir);
      if (last == null) return null;
      if (Number.isInteger(seq)) unread += Math.max(0, last - seq);
    }
    return unread;
  } catch {
    return null;
  }
}

const dueReminderCount = () => quietly(() => dueReminders().length);

const waiting = (count, label) => (count == null ? `${label}: unknown` : `${label}: ${count}`);

function guardAlarmLine({ absentMs, limitMs, cursor }) {
  return `GUARD  no watch for this coordinator for ${formatDuration(absentMs)}`
    + ` (limit ${formatDuration(limitMs)}): start the watch and the guard again;`
    + ` ${waiting(unreadEventCount(cursor), 'unread events')}, ${waiting(dueReminderCount(), 'due reminders')}`;
}

export function guardCommand(options) {
  if (options.runs?.length) fail('guard does not take --run; give its coordinator cursor with --cursor <file>');
  // The same machine-local config the watch reads names the coordinator's
  // cursor, so a configured guard needs no options either.
  const cursorValue = guardCursor({ options });
  if (!cursorValue) fail('guard requires --cursor <file> (or a watch config that names one)');
  const cursor = resolve(cursorValue);
  const identity = coordinatorIdentity({ cursor });
  const limitMs = secondsOption(options, 'absent-sec', DEFAULT_ABSENT_MS, '--absent-sec');
  const intervalMs = Math.max(10, secondsOption(options, 'interval-sec', DEFAULT_INTERVAL_MS, '--interval-sec'));
  const startedMs = clockNowMs();

  // One guard per coordinator: a live one refuses the second, a stale or
  // damaged one (killed, restarted machine) is replaced. Two guards would only
  // duplicate the same alarm line and race on one record.
  const guardPath = join(presencePaths(identity).dir, 'guard.lock');
  const conflict = withFileLock(guardPath, () => {
    const existing = readPresence('guard', identity);
    if (existing && presenceIsLive(existing, { nowMs: startedMs })) return existing;
    writePresence('guard', identity, { nowMs: startedMs });
    return null;
  }, 'guard lock');
  if (conflict) {
    fail(`a guard is already running for this coordinator (pid ${conflict.pid}); stop it first`);
  }
  noteGuardSeen({ identity });

  let lastTickMs = startedMs;
  let lastSeenMs = null;
  // Absence is counted from this guard's own start, never from an old record:
  // a guard that starts after a sleep cannot tell suspended time from absence,
  // so it restarts the count instead of alarming on it.
  let absentSinceMs = startedMs;
  for (;;) {
    sleepSync(intervalMs);
    const nowMs = clockNowMs();
    if (nowMs - lastTickMs > intervalMs + SLEEP_JUMP_MS) absentSinceMs = nowMs; // suspend/resume
    lastTickMs = nowMs;

    const watch = readPresence('watch', identity);
    if (presenceIsLive(watch, { nowMs })) {
      absentSinceMs = null;
      lastSeenMs = nowMs;
    } else if (absentSinceMs == null) {
      absentSinceMs = lastSeenMs ?? nowMs;
    }
    if (absentSinceMs != null && nowMs - absentSinceMs >= limitMs) {
      process.stdout.write(`${guardAlarmLine({ absentMs: nowMs - absentSinceMs, limitMs, cursor })}\n`);
      return;
    }
    writePresence('guard', identity, { nowMs });
  }
}
