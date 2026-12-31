// External event source for `watch`.
//
// D38 keeps the tracker out of the supervisor: this module reads one-line
// events from one configured command or file and knows nothing about what
// produced them (no tracker product, payload parser, or API call lives here).
// D49 owns the merge order, so every line is classified into its three levels:
// level 1 when the coordinator marked its card as running work, level 3
// otherwise. Level 3 is held until the batch policy allows it, and a source
// that fails or exits is restarted with bounded backoff while the local event
// stream keeps flowing.
//
// The pure policy functions are exported for the mechanism tests; the
// `createExternalEvents` factory owns the live source, the running-card set,
// the held batch, and the durable file offset.

import { spawn } from 'node:child_process';
import { closeSync, openSync, readFileSync, readSync, statSync } from 'node:fs';
import { resolve } from 'node:path';

import { WATCH_EVENT_VERSION } from './supervisor-events.mjs';

// D49: new external work is never held longer than ten minutes.
export const EXTERNAL_BATCH_MAX_WAIT_MS = 10 * 60 * 1000;
// A failed source is restarted a bounded number of times with exponential
// backoff; a run this long proves the source healthy again and resets the count.
export const EXTERNAL_RESTART_BASE_MS = 1_000;
export const EXTERNAL_RESTART_MAX_MS = 30_000;
export const EXTERNAL_RESTART_LIMIT = 5;
export const EXTERNAL_STABLE_MS = 60_000;
// One bounded read per poll keeps a huge appended file from blocking the
// watcher; the next poll continues from the same offset.
export const EXTERNAL_READ_CHUNK = 64 * 1024;

/**
 * One generic source value: `file:<path>` reads an appended file, anything
 * else is a shell command printing one event per physical line.
 */
export function parseExternalSpec(value) {
  const text = String(value ?? '').trim();
  if (!text) throw new Error('--external needs a command or file:<path>');
  if (text.startsWith('file:')) {
    const path = text.slice('file:'.length).trim();
    if (!path) throw new Error('--external file: needs a path');
    return { kind: 'file', path: resolve(path) };
  }
  return { kind: 'command', command: text };
}

/** Card numbers compare without their `#` marker or leading zeros. */
export function normalizeCardNumber(value) {
  return String(value ?? '').trim().replace(/^#/, '').replace(/^0+(?=\d)/, '');
}

/**
 * The reference producer prints `op: #<number> <title> | ...`, so a line's
 * first `#<digits>` token is its card number. A line without one can never
 * match running work.
 */
export function cardNumberFromLine(line) {
  const match = /#(\d+)(?![\w])/.exec(String(line ?? ''));
  return match ? normalizeCardNumber(match[1]) : null;
}

/** One card number per line (`123` or `#123`); anything else is ignored. */
export function parseRunningCards(text) {
  const cards = new Set();
  for (const raw of String(text ?? '').split(/\r?\n/)) {
    const match = /^\s*#?(\d+)\s*$/.exec(raw);
    if (match) cards.add(normalizeCardNumber(match[1]));
  }
  return cards;
}

/** D49 classification: a line touching a running card is level 1, else level 3. */
export function classifyExternalLine(line, runningCards) {
  const card = cardNumberFromLine(line);
  const level = card !== null && runningCards?.has(card) ? 1 : 3;
  return { card, level };
}

/** Exponential restart backoff, capped; attempt 1 is the first delay. */
export function restartDelayMs(attempt) {
  const steps = Math.max(1, Number(attempt) || 1) - 1;
  return Math.min(EXTERNAL_RESTART_MAX_MS, EXTERNAL_RESTART_BASE_MS * 2 ** steps);
}

/**
 * D49 level-3 batch policy: flush when a seat is free, when local events are
 * quiet, or at the ten-minute maximum; hold otherwise.
 */
export function decideExternalFlush({ pendingCount, oldestPendingAt, now, seatFree, localActions }) {
  if (!pendingCount) return { flush: false, reason: 'idle' };
  if (oldestPendingAt != null && now - oldestPendingAt >= EXTERNAL_BATCH_MAX_WAIT_MS) {
    return { flush: true, reason: 'max-wait' };
  }
  if (seatFree) return { flush: true, reason: 'seat-free' };
  if (!localActions) return { flush: true, reason: 'quiet' };
  return { flush: false, reason: 'held' };
}

function formatDelay(ms) {
  return ms >= 1_000 ? `${Math.round(ms / 1_000)}s` : `${ms}ms`;
}

/**
 * The live external source plus the D49 buffer.
 *
 * Returned entries are plain watch entries (`line`, `level`, `card`, `text`);
 * the caller prints them and passes the printed ones back to `settle`, which is
 * what advances the durable file offset. A held level-3 entry is not settled
 * until it is flushed, so a restarted watcher re-reads it instead of losing it.
 */
function fileIdentity(stat) {
  return Number.isFinite(stat?.ino) && stat.ino > 0 ? `${stat.dev}:${stat.ino}` : null;
}

export function createExternalEvents({
  spec,
  runningCardsPath = null,
  startOffset = 0,
  startFileId = null,
  announce = () => {},
  now = () => Date.now(),
}) {
  const lineQueue = [];
  const noticeQueue = [];
  const pending = [];
  const order = [];
  let recordByEntry = new WeakMap();

  let stopped = false;
  let exhausted = false;
  let attempts = 0;
  let nextAttemptAt = 0;

  // File source state: `readOffset` is the byte position after everything read
  // from the file, `remainder` the incomplete trailing line kept for the next
  // read, and `order` the read lines whose offsets may not be committed yet.
  let readOffset = spec.kind === 'file' ? startOffset : 0;
  let currentFileId = spec.kind === 'file' && typeof startFileId === 'string' ? startFileId : null;
  let resetPending = false;
  let remainder = Buffer.alloc(0);

  // Command source state.
  let child = null;
  let restartTimer = null;
  let attemptDone = true;
  let childStartedAt = 0;
  let childBuffer = '';
  let stderrTail = '';

  let runningCards = new Set();
  let runningStamp = null;
  // A stable id per external line for the grouped header: the card number when
  // the producer names one, otherwise this watcher's own line ordinal.
  let lineSeq = 0;

  function externalEventEntry({ at, text, card, level }) {
    lineSeq += 1;
    return {
      version: WATCH_EVENT_VERSION,
      run: null,
      source: 'external',
      kind: 'external_event',
      itemId: card != null ? `#${card}` : `ext-${lineSeq}`,
      level,
      card,
      text,
      at,
      actionable: level === 1,
      line: `${at}  ${level === 1 ? 'EXT1' : 'EXT3'}  ${text}`,
    };
  }

  function pushNotice(text) {
    const at = new Date(now()).toISOString();
    noticeQueue.push({
      version: WATCH_EVENT_VERSION,
      run: null,
      source: 'external',
      kind: 'external_notice',
      level: null,
      card: null,
      text,
      at,
      actionable: false,
      line: `${at}  EXT  ${text}`,
    });
  }

  function refreshRunningCards() {
    if (!runningCardsPath) return;
    let stat;
    try {
      stat = statSync(runningCardsPath);
    } catch {
      runningCards = new Set();
      runningStamp = null;
      return;
    }
    const stamp = `${stat.mtimeMs}:${stat.size}`;
    if (stamp === runningStamp) return;
    try {
      runningCards = parseRunningCards(readFileSync(runningCardsPath, 'utf8'));
      runningStamp = stamp;
    } catch {
      runningCards = new Set();
      runningStamp = null;
    }
  }

  function fileFailure(reason) {
    // Once the bound is spent the state stays exhausted and silent until a read
    // actually succeeds: repeated failures must not stack notices forever.
    if (exhausted) return;
    attempts += 1;
    if (attempts > EXTERNAL_RESTART_LIMIT) {
      exhausted = true;
      // Keep probing rarely and quietly; only a successful open/read resumes.
      nextAttemptAt = now() + EXTERNAL_RESTART_MAX_MS;
      pushNotice(`external file ${spec.path} stopped after ${EXTERNAL_RESTART_LIMIT} attempts (${reason}); local events continue`);
      return;
    }
    const delay = restartDelayMs(attempts);
    nextAttemptAt = now() + delay;
    pushNotice(`external file ${spec.path} ${reason}; retrying in ${formatDelay(delay)} (attempt ${attempts}/${EXTERNAL_RESTART_LIMIT})`);
  }

  // A readable file is the only thing that clears a failure streak: a stat that
  // succeeds proves existence, not readability (a mode-000 file stats fine).
  function fileSucceeded() {
    attempts = 0;
    nextAttemptAt = 0;
    if (exhausted) {
      exhausted = false;
      pushNotice(`external file ${spec.path} is available again; resuming`);
    }
  }

  function pollFile() {
    if (now() < nextAttemptAt) return;
    let stat;
    try {
      stat = statSync(spec.path);
    } catch (error) {
      fileFailure(error?.code === 'ENOENT' ? 'is missing' : `cannot be read (${error?.code ?? error?.message})`);
      return;
    }
    let fd;
    try {
      fd = openSync(spec.path, 'r');
    } catch (error) {
      fileFailure(`cannot be opened (${error?.code ?? error?.message})`);
      return;
    }
    const fileId = fileIdentity(stat);
    const replaced = currentFileId != null && fileId != null && fileId !== currentFileId;
    if (replaced || stat.size < readOffset) {
      pushNotice(`external file ${spec.path} was ${replaced ? 'replaced' : 'truncated'}; reading from the start`);
      readOffset = 0;
      remainder = Buffer.alloc(0);
      order.length = 0;
      recordByEntry = new WeakMap();
      resetPending = true;
    }
    currentFileId = fileId;
    if (stat.size === readOffset) {
      closeSync(fd);
      fileSucceeded();
      return;
    }
    const length = Math.min(EXTERNAL_READ_CHUNK, stat.size - readOffset);
    const buffer = Buffer.alloc(length);
    let read;
    try {
      read = readSync(fd, buffer, 0, length, readOffset);
    } catch (error) {
      closeSync(fd);
      fileFailure(`cannot be read (${error?.code ?? error?.message})`);
      return;
    }
    closeSync(fd);
    fileSucceeded();
    if (!read) return;
    const combined = Buffer.concat([remainder, buffer.subarray(0, read)]);
    // Byte position of combined[0] in the file: the remainder was read after
    // the previous offset, so it starts before the current readOffset.
    const base = readOffset - remainder.length;
    let start = 0;
    for (let index = 0; index < combined.length; index += 1) {
      if (combined[index] !== 0x0a) continue;
      lineQueue.push({
        text: combined.subarray(start, index).toString('utf8').replace(/\r$/, ''),
        endOffset: base + index + 1,
      });
      start = index + 1;
    }
    remainder = combined.subarray(start);
    readOffset += read;
  }

  function startCommand() {
    if (stopped || exhausted) return;
    attemptDone = false;
    childStartedAt = now();
    childBuffer = '';
    stderrTail = '';
    let spawned;
    try {
      spawned = spawn(spec.command, {
        shell: true,
        stdio: ['ignore', 'pipe', 'pipe'],
        windowsHide: true,
        detached: process.platform !== 'win32',
      });
    } catch (error) {
      finishAttempt(null, null, error?.message ?? 'spawn failed');
      return;
    }
    child = spawned;
    spawned.stdout.setEncoding('utf8');
    spawned.stdout.on('data', (chunk) => {
      childBuffer += chunk;
      let index;
      while ((index = childBuffer.indexOf('\n')) >= 0) {
        lineQueue.push({ text: childBuffer.slice(0, index).replace(/\r$/, ''), endOffset: null });
        childBuffer = childBuffer.slice(index + 1);
      }
      announce();
    });
    spawned.stderr.setEncoding('utf8');
    spawned.stderr.on('data', (chunk) => {
      const lines = String(chunk).split(/\r?\n/).filter((line) => line.trim());
      if (lines.length) stderrTail = lines[lines.length - 1].trim().slice(0, 200);
    });
    spawned.on('error', (error) => finishAttempt(null, null, error?.message ?? 'spawn failed'));
    spawned.on('close', (code, signal) => finishAttempt(code, signal, null));
  }

  function finishAttempt(code, signal, errorText) {
    if (attemptDone) return;
    attemptDone = true;
    child = null;
    if (childBuffer) {
      lineQueue.push({ text: childBuffer.replace(/\r$/, ''), endOffset: null });
      childBuffer = '';
    }
    if (stopped) return;
    if (now() - childStartedAt >= EXTERNAL_STABLE_MS) attempts = 0;
    attempts += 1;
    if (attempts > EXTERNAL_RESTART_LIMIT) {
      exhausted = true;
      pushNotice(`external source stopped after ${EXTERNAL_RESTART_LIMIT} restarts; local events continue`);
      announce();
      return;
    }
    const delay = restartDelayMs(attempts);
    const reason = errorText ?? (signal ? `signal ${signal}` : `exit ${code}`);
    const tail = stderrTail ? `: ${stderrTail}` : '';
    pushNotice(`external source ${errorText ? 'failed to start' : 'exited'} (${reason})${tail}; restarting in ${formatDelay(delay)} (attempt ${attempts}/${EXTERNAL_RESTART_LIMIT})`);
    restartTimer = setTimeout(() => {
      restartTimer = null;
      startCommand();
      announce();
    }, delay);
    restartTimer.unref?.();
    announce();
  }

  function flushAll() {
    return pending.splice(0).map((item) => item.entry);
  }

  if (spec.kind === 'command') startCommand();

  return {
    /** Read what is available now and classify it; level-3 entries are held. */
    poll() {
      if (stopped) return { level1: [], notices: [] };
      if (spec.kind === 'file') pollFile();
      refreshRunningCards();
      const level1 = [];
      while (lineQueue.length) {
        const line = lineQueue.shift();
        if (!line.text.trim()) {
          if (line.endOffset != null) order.push({ endOffset: line.endOffset, settled: true });
          continue;
        }
        const at = new Date(now()).toISOString();
        const { card, level } = classifyExternalLine(line.text, runningCards);
        const entry = externalEventEntry({ at, text: line.text, card, level });
        if (line.endOffset != null) {
          const record = { endOffset: line.endOffset, settled: false };
          order.push(record);
          recordByEntry.set(entry, record);
        }
        if (level === 1) level1.push(entry);
        else pending.push({ entry, firstAt: now() });
      }
      return { level1, notices: noticeQueue.splice(0) };
    },

    /** What the D49 batch decision needs to know about this source's hold. */
    pendingInfo() {
      return { count: pending.length, oldestAt: pending[0]?.firstAt ?? null };
    },

    /**
     * Side-effect-free look: true while a new line (any level) already stands in
     * the source or its queue and no poll has read it yet. A partial trailing
     * line is not a line until a newline completes it.
     */
    hasPending() {
      if (stopped) return false;
      if (lineQueue.length > 0) return true;
      if (spec.kind !== 'file') return false;
      let stat;
      try {
        stat = statSync(spec.path);
      } catch {
        return false;
      }
      const fileId = fileIdentity(stat);
      if ((currentFileId != null && fileId != null && fileId !== currentFileId) || stat.size < readOffset) return true;
      if (stat.size === readOffset) return false;
      let fd;
      try {
        fd = openSync(spec.path, 'r');
        const buffer = Buffer.alloc(Math.min(EXTERNAL_READ_CHUNK, stat.size - readOffset));
        const read = readSync(fd, buffer, 0, buffer.length, readOffset);
        return buffer.subarray(0, read).includes(0x0a);
      } catch {
        return false;
      } finally {
        if (fd != null) {
          try { closeSync(fd); } catch {}
        }
      }
    },

    /** Flush the held batch when D49 allows it, and return what was flushed. */
    flushDecision({ localActions, seatFree }) {
      const decision = decideExternalFlush({
        pendingCount: pending.length,
        oldestPendingAt: pending[0]?.firstAt ?? null,
        now: now(),
        seatFree,
        localActions,
      });
      return decision.flush ? flushAll() : [];
    },

    /** Flush the held batch regardless of policy (watcher exit). */
    flushAll,

    /** Mark printed entries as handled so their file offsets may persist. */
    settle(entries) {
      for (const entry of entries) {
        const record = recordByEntry.get(entry);
        if (record) {
          record.settled = true;
          recordByEntry.delete(entry);
        }
      }
    },

    /**
     * Persist the contiguous settled offset into the watch cursor. `key` is the
     * per-source slot when several external sources share one cursor; the
     * single-source form keeps the original `external` record.
     */
    commit(cursor, key = null) {
      if (spec.kind !== 'file' || !cursor || typeof cursor !== 'object') return false;
      const slot = key == null ? cursor.external : cursor.externals?.[key];
      const samePath = slot?.path === spec.path;
      // After a truncation or replacement, start the new epoch from 0 instead
      // of preserving the stale higher offset from the previous file content.
      let offset = !resetPending && samePath && Number.isInteger(slot.offset) ? slot.offset : 0;
      while (order.length && order[0].settled) {
        const record = order.shift();
        if (record.endOffset > offset) offset = record.endOffset;
      }
      const nextFileId = currentFileId ?? (samePath && typeof slot.fileId === 'string' ? slot.fileId : null);
      const previousOffset = samePath ? slot.offset : null;
      const previousFileId = samePath && typeof slot.fileId === 'string' ? slot.fileId : null;
      resetPending = false;
      if (previousOffset === offset && previousFileId === nextFileId) return false;
      const record = nextFileId ? { path: spec.path, offset, fileId: nextFileId } : { path: spec.path, offset };
      if (key == null) cursor.external = record;
      else (cursor.externals ??= {})[key] = record;
      return true;
    },

    stop() {
      if (stopped) return;
      stopped = true;
      if (restartTimer) {
        clearTimeout(restartTimer);
        restartTimer = null;
      }
      if (!child) return;
      const pid = child.pid;
      const target = process.platform === 'win32' || !pid ? child : -pid;
      try {
        process.kill(target, 'SIGTERM');
      } catch {
        try { child.kill('SIGTERM'); } catch {}
      }
      const killTimer = setTimeout(() => {
        try { process.kill(target, 'SIGKILL'); } catch {}
      }, 2_000);
      killTimer.unref?.();
      child = null;
    },
  };
}
