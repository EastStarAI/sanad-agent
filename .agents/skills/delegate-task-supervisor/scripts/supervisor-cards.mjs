// The generic bridge between a delegated task and the card it names.
//
// The supervisor knows no tracker: a task spec names one or more card numbers
// and a role, and the machine-configured hook command decides what that means.
// This module owns the shared vocabulary a tracker-side hook is written
// against - the role list, the argument line, and the one-line-per-card report -
// together with the two mechanical halves the worker needs: the bounded
// asynchronous hook call, and the run's running-card file.
//
// Nothing here names a tracker, a status, or an address. Without a configured
// hook the worker never calls into this module's process code at all.

import { spawn } from 'node:child_process';

import { writeTextAtomic } from './supervisor-core.mjs';
import { TERMINAL_STATUSES, cardHookFailureReason } from './supervisor-events.mjs';
import { backoffDelay } from './supervisor-retry.mjs';

// The roles a task may declare (joint contract, cards 170/171). The hook, not
// the supervisor, decides which card status a role means.
export const CARD_ROLES = Object.freeze([
  'study',
  'critic',
  'writer',
  'reviewer',
  'tester',
  'browser',
  'issue-writer',
  'merge',
  'ops',
]);
const CARD_ROLE_SET = new Set(CARD_ROLES);

// The hook finishes within twenty seconds by contract; the bound below is the
// supervisor's own protection against a hook that does not keep it.
export const CARD_HOOK_TIMEOUT_MS = 20_000;
// 5/10/20 s: three background retries after the initial failure, then give up.
export const CARD_HOOK_RETRY_MAX_ATTEMPTS = 3;
export const CARD_HOOK_RETRY_BACKOFF_MS = 5_000;
export const CARD_HOOK_MAX_OUTPUT_BYTES = 8_192;
export const CARD_HOOK_MAX_LINES = 64;
// One reported line is a card plus a short reason or status pair, never a
// transcript: keep the same bound the supervisor's other diagnostics use.
export const CARD_HOOK_MAX_LINE_CHARS = 400;

/** Caps one report line by code points so a multibyte character is never cut. */
export function boundCardLine(line) {
  const text = String(line ?? '');
  const characters = [...text];
  return characters.length <= CARD_HOOK_MAX_LINE_CHARS
    ? text
    : characters.slice(0, CARD_HOOK_MAX_LINE_CHARS).join('');
}
// After the direct child exits, a pipe it inherited may still be open in a
// grandchild. The report is complete at that point, so the wait is short and
// bounded instead of following the inherited descriptor.
const CARD_HOOK_DRAIN_MS = 250;

/** The role field: one contract role, or null when the task declares none. */
export function normalizeRole(value) {
  if (value == null) return { role: null };
  if (typeof value !== 'string' || !CARD_ROLE_SET.has(value)) {
    return { error: `invalid role ${JSON.stringify(value)}; expected one of ${CARD_ROLES.join(', ')}` };
  }
  return { role: value };
}

/**
 * The cards field: one positive integer or a list of them. The result is the
 * canonical sorted, deduplicated list, so every later reader (hook arguments,
 * running-card file) orders cards the same way.
 */
export function normalizeCards(value) {
  if (value == null) return { cards: null };
  const raw = Array.isArray(value) ? value : [value];
  if (raw.length === 0) return { error: 'cards must contain at least one positive integer' };
  const cards = [];
  for (const entry of raw) {
    if (!Number.isInteger(entry) || entry < 1) {
      return { error: `cards must hold positive integers, got ${JSON.stringify(entry)}` };
    }
    cards.push(entry);
  }
  return { cards: [...new Set(cards)].sort((left, right) => left - right) };
}

/**
 * Splits the configured hook command into argv without a shell: whitespace
 * separates tokens, single and double quotes group them, and nothing is
 * expanded. A backslash is literal everywhere except inside double quotes,
 * where `\"` and `\\` are the only escapes; every other backslash, including
 * Windows path separators, passes through unchanged. Operators such as `;` or
 * `$HOME` stay ordinary argument text, which is exactly what "without a shell"
 * means for both sides.
 */
export function splitHookCommand(command) {
  const text = String(command ?? '');
  if (/[\0\r\n]/.test(text)) throw new Error('the card hook command must be a single line');
  const tokens = [];
  let current = '';
  let started = false;
  let quote = null;
  for (let index = 0; index < text.length; index += 1) {
    const character = text[index];
    if (quote) {
      if (character === quote) {
        quote = null;
      } else if (character === '\\' && quote === '"' && index + 1 < text.length
        && (text[index + 1] === '"' || text[index + 1] === '\\')) {
        index += 1;
        current += text[index];
      } else {
        current += character;
      }
      continue;
    }
    if (character === '"' || character === "'") {
      quote = character;
      started = true;
      continue;
    }
    if (/\s/.test(character)) {
      if (started) tokens.push(current);
      current = '';
      started = false;
      continue;
    }
    current += character;
    started = true;
  }
  if (quote) throw new Error('the card hook command has an unterminated quote');
  if (started) tokens.push(current);
  if (tokens.length === 0) throw new Error('the card hook command is empty');
  return tokens;
}

/** The argument line the joint contract fixes for one attempt start. */
export function cardHookArguments({ taskId, role, cards, event = 'started' }) {
  const args = ['--event', event, '--task', String(taskId), '--role', String(role)];
  for (const card of cards ?? []) args.push('--card', String(card));
  return args;
}

/**
 * One reported line, classified by shape: a move (`card 5: old -> new`), an
 * `unchanged <reason>`, a `failed <reason>`, or an unrecognized line that is
 * kept verbatim. Returns null when the line is not a card report at all.
 */
export function parseCardHookLine(line) {
  const text = String(line ?? '').trim();
  const match = /^card\s+(\d+):\s*(.*)$/.exec(text);
  if (!match) return null;
  const card = Number(match[1]);
  const rest = match[2].trim();
  // The prefixed forms are checked first: a reason may itself contain `->`.
  if (rest === 'unchanged' || rest.startsWith('unchanged ')) {
    return { card, outcome: 'unchanged', reason: rest.slice('unchanged'.length).trim(), line: text };
  }
  if (rest === 'failed' || rest.startsWith('failed ')) {
    return { card, outcome: 'failed', reason: rest.slice('failed'.length).trim(), line: text };
  }
  // A status name may contain spaces ("old state"), so the arrow is the separator.
  const moved = /^(.*?)\s+->\s+(.*)$/.exec(rest);
  if (moved && moved[1] && moved[2]) {
    return { card, outcome: 'moved', from: moved[1], to: moved[2], line: text };
  }
  return { card, outcome: 'unknown', line: text };
}

/** The failed card lines of one report; the only lines that are actionable. */
export function failedCardLines(lines) {
  return (lines ?? []).filter((line) => parseCardHookLine(line)?.outcome === 'failed');
}

function boundedCollector() {
  let text = '';
  let truncated = false;
  return {
    push(chunk) {
      if (truncated) return;
      const value = String(chunk);
      if (!value) return;
      const used = Buffer.byteLength(text, 'utf8');
      if (used >= CARD_HOOK_MAX_OUTPUT_BYTES) {
        truncated = true;
        return;
      }
      const room = CARD_HOOK_MAX_OUTPUT_BYTES - used;
      const bytes = Buffer.from(value, 'utf8');
      if (bytes.length <= room) {
        text += value;
        return;
      }
      // Take only whole characters that fit the remaining byte budget: a cut
      // inside a multibyte character would emit a replacement character and
      // could exceed the bound once encoded again.
      let cut = room;
      while (cut > 0 && (bytes[cut] & 0xc0) === 0x80) cut -= 1;
      text += bytes.subarray(0, cut).toString('utf8');
      truncated = true;
    },
    lines() {
      return text
        .split(/\r?\n/)
        .map((line) => line.trimEnd())
        .filter(Boolean)
        .slice(0, CARD_HOOK_MAX_LINES)
        .map(boundCardLine);
    },
    get truncated() {
      return truncated;
    },
  };
}

/**
 * Starts the hook for one attempt and returns at once with the child handle.
 *
 * The call never delays or fails the launch: every failure (an unsplittable
 * command, a missing executable, a timeout, an inherited pipe) is reported
 * through `onDone` exactly once, asynchronously. The direct child is killed at
 * `timeoutMs`, and its streams are destroyed afterwards, so neither a hung hook
 * nor a grandchild holding an inherited pipe can keep the worker alive.
 */
export function startCardHook({
  hook,
  taskId,
  role,
  cards,
  onDone,
  timeoutMs = CARD_HOOK_TIMEOUT_MS,
}) {
  let settled = false;
  let child = null;
  let timer = null;
  let drainTimer = null;
  let exitCode = null;
  let signal = null;
  let timedOut = false;
  let spawnError = null;
  const output = boundedCollector();

  const finish = () => {
    if (settled) return;
    settled = true;
    if (timer) clearTimeout(timer);
    if (drainTimer) clearTimeout(drainTimer);
    try { child?.stdout?.destroy(); } catch {}
    try { child?.stderr?.destroy(); } catch {}
    try { child?.unref(); } catch {}
    const lines = output.lines();
    try {
      onDone({
        event: 'started',
        role: role ?? null,
        cards: [...(cards ?? [])],
        exitCode,
        signal,
        timedOut,
        truncated: output.truncated,
        lines,
        failed: failedCardLines(lines),
        ...(spawnError ? { error: spawnError } : {}),
      });
    } catch {
      // The caller's journal writer must never re-enter the launch path.
    }
  };

  // A malformed command is a report, not a launch failure.
  let tokens;
  try {
    tokens = splitHookCommand(hook);
  } catch (error) {
    queueMicrotask(() => {
      spawnError = error.message;
      finish();
    });
    return { started: false, pid: null };
  }
  const [command, ...baseArgs] = tokens;
  try {
    child = spawn(command, [...baseArgs, ...cardHookArguments({ taskId, role, cards })], {
      shell: false,
      windowsHide: true,
      stdio: ['ignore', 'pipe', 'pipe'],
    });
  } catch (error) {
    queueMicrotask(() => {
      spawnError = error.message;
      finish();
    });
    return { started: false, pid: null };
  }

  child.stdout?.on('data', (chunk) => output.push(chunk));
  child.stderr?.on('data', (chunk) => output.push(chunk));
  child.once('error', (error) => {
    spawnError = error.message;
    finish();
  });
  // The exit is the report's end. `close` normally follows at once; when an
  // inherited pipe keeps it from firing, the short drain bound ends the call.
  child.once('exit', (code, childSignal) => {
    exitCode = code;
    signal = childSignal;
    drainTimer = setTimeout(finish, CARD_HOOK_DRAIN_MS);
    if (typeof drainTimer.unref === 'function') drainTimer.unref();
  });
  child.once('close', (code, childSignal) => {
    if (exitCode == null) {
      exitCode = code;
      signal = childSignal;
    }
    finish();
  });
  timer = setTimeout(() => {
    timedOut = true;
    try { child.kill('SIGKILL'); } catch {}
    finish();
  }, Math.max(1, Number(timeoutMs) || CARD_HOOK_TIMEOUT_MS));
  if (typeof timer.unref === 'function') timer.unref();
  return { started: true, pid: child.pid ?? null };
}

function failedCardIds(failed) {
  const ids = new Set();
  for (const line of failed ?? []) {
    const parsed = parseCardHookLine(line);
    if (parsed && Number.isInteger(parsed.card)) ids.add(parsed.card);
  }
  return ids;
}

// Restricts a hook report's cards and per-card lines to the still-live cards.
function scopeReport(report, cards, clearExit = false) {
  const cardSet = new Set(cards);
  const keep = (lines) => (Array.isArray(lines) ? lines : []).filter((line) => {
    const parsed = parseCardHookLine(line);
    return parsed ? cardSet.has(parsed.card) : true;
  });
  return {
    ...report,
    cards,
    lines: keep(report.lines),
    failed: clearExit ? [] : keep(report.failed),
    ...(clearExit ? { exitCode: 0 } : {}),
  };
}

/**
 * Runs card hooks with bounded exponential-backoff retries in the background.
 *
 * At most one hook runs at a time per card so an older in-flight hook never
 * finishes after a newer move. A newer move for the same card bumps its
 * generation, voids its pending retry without disturbing sibling cards, and
 * filters overtaken cards out of any stale report. One event is emitted on the
 * first failure (unchanged wording) and one on the final outcome (`succeeded`
 * or `given_up`), with nothing in between. Every retry timer is unref'd so
 * supervisor exit never waits for a pending retry.
 */
export function createCardHookRunner({
  startHook = startCardHook,
  timeoutMs = CARD_HOOK_TIMEOUT_MS,
  maxRetries = CARD_HOOK_RETRY_MAX_ATTEMPTS,
  backoffMs = CARD_HOOK_RETRY_BACKOFF_MS,
} = {}) {
  let nextGeneration = 0;
  const latestGenByCard = new Map();
  const pendingByCard = new Map();
  const inFlightByCard = new Map();

  const cancelCardRetry = (card) => {
    const entry = pendingByCard.get(card);
    if (!entry) return;
    pendingByCard.delete(card);
    entry.cards.delete(card);
    if (entry.cards.size === 0 && entry.timer) {
      clearTimeout(entry.timer);
      entry.timer = null;
    }
  };

  function run({ hook, taskId, role, cards, onEvent }) {
    const initialCards = [...(cards ?? [])];
    if (initialCards.length === 0) return;
    const gen = ++nextGeneration;
    for (const card of initialCards) {
      latestGenByCard.set(card, gen);
      cancelCardRetry(card);
    }
    const liveCards = (list) => list.filter((card) => latestGenByCard.get(card) === gen);
    const emit = (report) => {
      try {
        onEvent(report);
      } catch {
        // The caller's journal writer must never re-enter the launch path.
      }
    };

    const scheduleRetry = (retryCards, nextAttempt) => {
      const delayMs = backoffDelay(nextAttempt - 2, backoffMs);
      const entry = { cards: new Set(retryCards), timer: null };
      entry.timer = setTimeout(() => {
        entry.timer = null;
        for (const card of entry.cards) {
          if (pendingByCard.get(card) === entry) pendingByCard.delete(card);
        }
        const active = liveCards([...entry.cards]);
        if (active.length === 0) return;
        dispatch(active, nextAttempt);
      }, delayMs);
      if (typeof entry.timer.unref === 'function') entry.timer.unref();
      for (const card of retryCards) pendingByCard.set(card, entry);
    };

    const handleDone = (activeCards, attemptNumber, report) => {
      const currentCards = liveCards(activeCards);
      if (currentCards.length === 0) return;
      const rawFailed = Array.isArray(report.failed) ? report.failed : [];
      const rawFailedIds = failedCardIds(rawFailed);
      const currentSet = new Set(currentCards);
      const overtaken = activeCards.filter((card) => !currentSet.has(card));
      const perCardFailure = !report.error && !report.timedOut && rawFailed.length > 0;
      const allFailuresOvertaken = perCardFailure && overtaken.length > 0
        && currentCards.every((card) => !rawFailedIds.has(card))
        && overtaken.some((card) => rawFailedIds.has(card));
      const scoped = overtaken.length > 0 || rawFailedIds.size > 0
        ? scopeReport(report, currentCards, allFailuresOvertaken)
        : report;
      if (cardHookFailureReason({ kind: 'card_hook', ...scoped }) === null) {
        emit(attemptNumber === 1 ? scoped : { ...scoped, retryOutcome: 'succeeded', tries: attemptNumber });
        return;
      }
      const retryCards = perCardFailure ? currentCards.filter((card) => rawFailedIds.has(card)) : currentCards;
      if (attemptNumber === 1) emit(scoped);
      else if (retryCards.length > 0) {
        // Sibling cards that recovered on this retry get their final outcome now.
        const retrySet = new Set(retryCards);
        const recovered = currentCards.filter((card) => !retrySet.has(card));
        if (recovered.length > 0) {
          emit({ ...scopeReport(scoped, recovered), exitCode: 0, timedOut: false, failed: [], retryOutcome: 'succeeded', tries: attemptNumber });
        }
      }
      if (retryCards.length === 0 || attemptNumber > maxRetries) {
        emit({ ...scopeReport(scoped, retryCards.length > 0 ? retryCards : currentCards), retryOutcome: 'given_up', tries: attemptNumber });
        return;
      }
      scheduleRetry(retryCards, attemptNumber + 1);
    };

    const dispatch = (attemptCards, attemptNumber) => {
      const prev = [...new Set(attemptCards.map((card) => inFlightByCard.get(card)).filter(Boolean))];
      const runAttempt = () => new Promise((resolve) => {
        const active = liveCards(attemptCards);
        if (active.length === 0) return resolve();
        let done = false;
        const finish = (report) => {
          if (done) return;
          done = true;
          try { if (report) handleDone(active, attemptNumber, report); } finally { resolve(); }
        };
        try {
          startHook({ hook, taskId, role, cards: active, timeoutMs, onDone: finish });
        } catch {
          finish();
        }
      });
      const gate = prev.length === 0 ? runAttempt() : Promise.all(prev).then(runAttempt);
      for (const card of attemptCards) inFlightByCard.set(card, gate);
      gate.then(() => {
        for (const card of attemptCards) {
          if (inFlightByCard.get(card) === gate) inFlightByCard.delete(card);
        }
      });
    };

    dispatch(initialCards, 1);
  }

  return { run };
}

/**
 * The card numbers of tasks that are running or queued to run: everything not
 * terminal and not held. A followed or blocked task is still working, so its
 * card stays; a held task has not been queued, so it does not count.
 */
export function runningCardNumbers(tasks) {
  const numbers = new Set();
  for (const task of tasks ?? []) {
    if (!task || !Array.isArray(task.cards) || task.cards.length === 0) continue;
    if (task.status === 'held' || TERMINAL_STATUSES.has(task.status)) continue;
    for (const card of task.cards) {
      if (Number.isInteger(card) && card > 0) numbers.add(card);
    }
  }
  return [...numbers].sort((left, right) => left - right);
}

/**
 * Rewrites the run's running-card file from the live task set. Written by the
 * worker on every state change, it is the list `watch --running-cards` reads to
 * give external events touching running work priority.
 *
 * Only a run that declares at least one card gets a file: when no task names a
 * card, an existing file (for example a coordinator's hand-written list) is
 * left untouched. A card task keeps its cards after it finishes, so the file
 * still clears to empty once the last card task ends or is cancelled.
 */
export function writeRunningCards(path, tasks) {
  const declaresCards = (tasks ?? [])
    .some((task) => task && Array.isArray(task.cards) && task.cards.length > 0);
  if (!declaresCards) return null;
  const content = runningCardNumbers(tasks).map((card) => `${card}\n`).join('');
  writeTextAtomic(path, content);
  return content;
}
