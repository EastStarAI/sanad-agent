// Durable, event-first journal wait for supervisor tests.
//
// A worker appends a complete JSONL record to `events.jsonl` before it rewrites
// `manifest.json` through an atomic rename (see supervisor-worker/context.mjs).
// Reading either file once after a poll can therefore observe a task transition
// in the journal while the manifest still carries the previous state, or see a
// half-written trailing line. This helper watches the run directory, registers
// its watcher before the initial scan, coalesces rescans, ignores an incomplete
// trailing JSONL record, and only resolves a matched event once the manifest
// sequence has caught up to that event's `seq` (unless the caller is making a
// journal-only assertion).
//
// Matching is pinned to one task id and a `seq` watermark: an event must belong
// to `taskId` and have `seq > afterSeq`, so an earlier record can never satisfy
// a later wait and the returned `seq` can be passed back as the next watermark.
// An unexpected terminal record fails the wait immediately instead of waiting
// for the deadline. Cleanup closes the watcher and clears every timer, and a
// timeout reports the observed task state plus a bounded journal tail.

import { existsSync, readFileSync, watch } from 'node:fs';
import { join } from 'node:path';

import { TERMINAL_STATUSES } from '../scripts/supervisor-events.mjs';

const DEFAULT_RESCAN_GAP_MS = 10;
const DEFAULT_FALLBACK_POLL_MS = 50;
const DEFAULT_JOURNAL_TAIL = 8;
const DEFAULT_FIELD_LIMIT = 400;
const MIN_DEADLINE_MULTIPLIER = 3;

function boundedJson(value, limit = DEFAULT_FIELD_LIMIT) {
  let text;
  try {
    text = JSON.stringify(value);
  } catch {
    text = String(value);
  }
  if (text == null) return 'null';
  return text.length <= limit ? text : `${text.slice(0, limit)}…`;
}

function readManifest(runDir) {
  const path = join(runDir, 'manifest.json');
  if (!existsSync(path)) return null;
  try {
    return JSON.parse(readFileSync(path, 'utf8'));
  } catch {
    // The manifest is replaced by atomic rename; an unreadable read is a
    // transient between-renames observation, never a failure.
    return null;
  }
}

/**
 * Parse only newline-terminated JSONL records. A writer caught mid-append can
 * leave a trailing fragment without a newline; that fragment is ignored until
 * the rest of the record arrives.
 */
export function readCompleteJournal(runDir) {
  const path = join(runDir, 'events.jsonl');
  const text = existsSync(path) ? readFileSync(path, 'utf8') : '';
  const lastNewline = text.lastIndexOf('\n');
  if (lastNewline < 0) return { events: [], partial: text };
  const complete = text.slice(0, lastNewline);
  const events = [];
  for (const rawLine of complete.split('\n')) {
    const line = rawLine.trim();
    if (!line) continue;
    events.push(JSON.parse(line));
  }
  return { events, partial: text.slice(lastNewline + 1) };
}

function formatWaitContext({ taskId, afterSeq, manifest, events, journalTail, fieldLimit }) {
  const task = manifest?.tasks?.[taskId] ?? null;
  const tail = events.slice(-journalTail);
  const tailText = tail.length === 0
    ? '<empty>'
    : tail.map((event, index) => {
      const seq = Number.isInteger(event?.seq) ? `#${event.seq}` : `#?${index}`;
      return `  ${seq} ${boundedJson(event, fieldLimit)}`;
    }).join('\n');
  return [
    `task=${taskId} afterSeq=${afterSeq} manifestSeq=${manifest?.seq ?? '<none>'}`,
    `observed task: ${boundedJson(task, fieldLimit)}`,
    `journal tail (${tail.length}):\n${tailText}`,
  ].join('\n');
}

/**
 * Wait for a durable journal event for one task.
 *
 * @param {string} runDir Supervisor run directory.
 * @param {object} options
 * @param {string} options.taskId Task whose event is awaited.
 * @param {number} [options.afterSeq=0] Only events with `seq > afterSeq` match.
 * @param {(event: object, context: object) => boolean} [options.predicate]
 * @param {(event: object, context: object) => boolean|string} [options.wrongTerminal]
 *   Return a reason (or true) when a matching-scope terminal record is the wrong
 *   outcome; the wait rejects immediately with the observed state.
 * @param {boolean} [options.requireManifestSeq=true] Wait for
 *   `manifest.seq >= event.seq`; set false only for journal-only assertions.
 * @param {number} [options.fixtureBudgetMs] Bounded fixture time budget. The
 *   failure deadline is always at least three times this value.
 * @param {number} [options.timeoutMs] Failure deadline (defaults to 3× the
 *   fixture budget when supplied, otherwise 10s).
 * @param {number} [options.journalTail=8] Records shown in failure diagnostics.
 * @param {number} [options.fieldLimit=400] Character bound per diagnostic field.
 * @returns {Promise<{event: object, manifest: object|null, journal: object[], seq: number, task: object|null}>}
 */
export function waitForDurableJournalEvent(runDir, options = {}) {
  const {
    taskId,
    afterSeq = 0,
    predicate = () => true,
    requireManifestSeq = true,
    fixtureBudgetMs = null,
    journalTail = DEFAULT_JOURNAL_TAIL,
    fieldLimit = DEFAULT_FIELD_LIMIT,
  } = options;
  if (typeof taskId !== 'string' || taskId.length === 0) {
    throw new Error('waitForDurableJournalEvent requires a taskId');
  }
  if (!Number.isInteger(afterSeq) || afterSeq < 0) {
    throw new Error('waitForDurableJournalEvent afterSeq must be a non-negative integer');
  }
  const minimumTimeout = Number.isFinite(fixtureBudgetMs) && fixtureBudgetMs > 0
    ? fixtureBudgetMs * MIN_DEADLINE_MULTIPLIER
    : 0;
  const requestedTimeout = Number.isFinite(options.timeoutMs)
    ? options.timeoutMs
    : (minimumTimeout > 0 ? minimumTimeout : 10_000);
  if (requestedTimeout <= 0) {
    throw new Error('waitForDurableJournalEvent timeoutMs must be positive');
  }
  if (minimumTimeout > 0 && requestedTimeout < minimumTimeout) {
    throw new Error(
      `waitForDurableJournalEvent timeoutMs (${requestedTimeout}) must be at least `
      + `${MIN_DEADLINE_MULTIPLIER}× fixtureBudgetMs (${minimumTimeout})`,
    );
  }
  const timeoutMs = requestedTimeout;
  // By default a terminal record for the awaited task fails the wait at once
  // unless the caller's predicate is the one that asked for that outcome.
  const rejectWrongTerminal = options.wrongTerminal === undefined
    ? (event, context) => (
      TERMINAL_STATUSES.has(event.to) && !predicate(event, context)
        ? `unexpected terminal result ${event.to}`
        : null
    )
    : options.wrongTerminal;

  return new Promise((resolvePromise, reject) => {
    let watcher;
    let rescanTimer = null;
    let fallbackTimer = null;
    let deadlineTimer = null;
    let finished = false;
    let rescanQueued = false;

    const cleanup = () => {
      if (rescanTimer != null) clearTimeout(rescanTimer);
      if (fallbackTimer != null) clearInterval(fallbackTimer);
      if (deadlineTimer != null) clearTimeout(deadlineTimer);
      rescanTimer = null;
      fallbackTimer = null;
      deadlineTimer = null;
      try { watcher?.close(); } catch {}
    };

    const finish = (error, value) => {
      if (finished) return;
      finished = true;
      cleanup();
      if (error) reject(error);
      else resolvePromise(value);
    };

    const failureError = (prefix, manifest, events, extra = '') => new Error(
      `${prefix}\n${formatWaitContext({ taskId, afterSeq, manifest, events, journalTail, fieldLimit })}`
      + (extra ? `\n${extra}` : ''),
    );

    const scan = () => {
      if (finished) return;
      let events;
      try {
        ({ events } = readCompleteJournal(runDir));
      } catch (error) {
        finish(failureError(`durable journal wait failed reading events.jsonl: ${error.message}`, null, []));
        return;
      }
      const manifest = readManifest(runDir);
      const context = { manifest, task: manifest?.tasks?.[taskId] ?? null, events };
      let matched = null;
      for (const event of events) {
        if (!event || event.taskId !== taskId) continue;
        if (!Number.isInteger(event.seq) || event.seq <= afterSeq) continue;
        if (rejectWrongTerminal) {
          const reason = rejectWrongTerminal(event, context);
          if (reason) {
            const detail = typeof reason === 'string' ? reason : 'unexpected terminal result';
            finish(failureError(
              `durable journal wait failed immediately for task ${taskId}: ${detail}`,
              manifest,
              events,
              `event: ${boundedJson(event, fieldLimit)}`,
            ));
            return;
          }
        }
        if (predicate(event, context)) {
          matched = event;
          break;
        }
      }
      if (!matched) return;
      if (requireManifestSeq) {
        if (!manifest || !Number.isInteger(manifest.seq) || manifest.seq < matched.seq) return;
      }
      finish(null, {
        event: matched,
        manifest,
        journal: events,
        seq: matched.seq,
        task: manifest?.tasks?.[taskId] ?? null,
      });
    };

    const scheduleRescan = () => {
      if (finished || rescanQueued) return;
      rescanQueued = true;
      rescanTimer = setTimeout(() => {
        rescanQueued = false;
        rescanTimer = null;
        scan();
      }, DEFAULT_RESCAN_GAP_MS);
    };

    // Register the watcher before the initial scan so a transition written
    // between the scan and the watcher setup cannot be missed.
    try {
      watcher = watch(runDir, scheduleRescan);
      watcher.on('error', () => {});
    } catch (error) {
      finish(failureError(`durable journal wait could not watch ${runDir}: ${error.message}`, null, []));
      return;
    }
    fallbackTimer = setInterval(scheduleRescan, DEFAULT_FALLBACK_POLL_MS);
    deadlineTimer = setTimeout(() => {
      if (finished) return;
      // Final rescan before declaring the deadline: an event that landed while
      // the timer was queued still resolves the wait.
      scan();
      if (finished) return;
      let events = [];
      try {
        ({ events } = readCompleteJournal(runDir));
      } catch {}
      finish(failureError(
        `durable journal wait timed out after ${timeoutMs}ms waiting for task ${taskId} after seq ${afterSeq}`,
        readManifest(runDir),
        events,
      ));
    }, timeoutMs);
    scan();
  });
}


