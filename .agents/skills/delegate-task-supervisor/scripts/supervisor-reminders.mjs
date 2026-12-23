// Machine-local card reminders stored at `<configRoot>/delegate-task-supervisor/reminders.json`
// so they survive restarts and new runs. Writes take a short-lived `wx` lockfile (`reminders.lock`)
// and use `writeJsonAtomic`. Delivery rides `supervisor-watch.mjs` on its 500 ms tick: due entries
// are read first and marked delivered only after stdout flushes, so a failure never loses a reminder.

import { existsSync, mkdirSync, readFileSync, statSync, unlinkSync, writeFileSync } from 'node:fs';
import { dirname, join } from 'node:path';

import { fail, processIsAlive, sleepSync, writeJsonAtomic } from './supervisor-core.mjs';
import { WATCH_EVENT_VERSION } from './supervisor-events.mjs';
import { normalizeCardNumber } from './supervisor-external.mjs';
import { configRoot } from './supervisor-registry.mjs';
import { clockNowMs } from './supervisor-test-clock.mjs';

const REMINDERS_VERSION = 'delegate-reminders.v1';
const MAX_TEXT_LENGTH = 200;
const LOCK_TIMEOUT_MS = 5_000;
const LOCK_RETRY_MS = 15;
const LOCK_STALE_PID_MIN_AGE_MS = 200;
const LOCK_STALE_AGE_MS = 10_000;
const DURATION_UNITS_MS = { s: 1_000, m: 60_000, h: 3_600_000, d: 86_400_000, w: 604_800_000 };
const DURATION_RE = /^(\d+)([smhdw])$/i;
const ISO_WITH_ZONE_RE = /^(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2})(?::(\d{2})(?:\.(\d{1,3}))?)?(Z|[+-](\d{2}):?(\d{2}))$/i;
const BAD_TIME_MESSAGE = 'time must be a positive duration (e.g. 2h, 3d) or an ISO timestamp with timezone (e.g. 2026-12-24T10:00:00Z or +02:00)';

const compareDue = (a, b) => a.dueAtMs - b.dueAtMs || String(a.id).localeCompare(String(b.id), undefined, { numeric: true });

export function remindersPath({ configDir = configRoot() } = {}) {
  return join(configDir, 'delegate-task-supervisor', 'reminders.json');
}

export function parseCardNumber(value) {
  const normalized = normalizeCardNumber(value);
  if (!/^[1-9]\d*$/.test(normalized)) {
    throw new Error(`invalid card number: ${value ?? '(missing)'} (expected a positive integer)`);
  }
  return Number(normalized);
}

export function parseReminderTime(value, nowMs = clockNowMs()) {
  const raw = String(value ?? '').trim();
  if (!raw) throw new Error(BAD_TIME_MESSAGE);

  const duration = DURATION_RE.exec(raw);
  if (duration) {
    const amount = Number(duration[1]);
    if (!Number.isSafeInteger(amount) || amount < 1) {
      throw new Error(`invalid duration ${JSON.stringify(raw)}: expected a positive integer followed by s, m, h, d, or w`);
    }
    const target = nowMs + amount * DURATION_UNITS_MS[duration[2].toLowerCase()];
    if (!Number.isFinite(target)) throw new Error(`invalid duration ${JSON.stringify(raw)}: timestamp out of range`);
    return target;
  }

  const iso = ISO_WITH_ZONE_RE.exec(raw);
  if (!iso) throw new Error(`invalid time ${JSON.stringify(raw)}: ${BAD_TIME_MESSAGE}`);

  const [, y, mo, d, h, mi, s, ms, zone, offH, offM] = iso;
  const [year, month, day, hour, minute, second, millisecond] = [
    Number(y), Number(mo), Number(d), Number(h), Number(mi), s ? Number(s) : 0, ms ? Number(ms.padEnd(3, '0')) : 0,
  ];
  let offsetMs = 0;
  if (zone.toUpperCase() !== 'Z') {
    const oh = Number(offH);
    const om = Number(offM);
    if (oh > 23 || om > 59) throw new Error(`invalid timezone offset in ${JSON.stringify(raw)}`);
    offsetMs = (zone.startsWith('-') ? -1 : 1) * (oh * 60 + om) * 60_000;
  }

  const localUtcMs = Date.UTC(year, month - 1, day, hour, minute, second, millisecond);
  const check = new Date(localUtcMs);
  if (
    check.getUTCFullYear() !== year || check.getUTCMonth() !== month - 1 || check.getUTCDate() !== day
    || check.getUTCHours() !== hour || check.getUTCMinutes() !== minute || check.getUTCSeconds() !== second
  ) {
    throw new Error(`invalid calendar date/time ${JSON.stringify(raw)}`);
  }
  return localUtcMs - offsetMs;
}

function normalizeShortText(value, label, { required = true } = {}) {
  const normalized = String(value ?? '').replace(/\s+/g, ' ').trim();
  if (!normalized) {
    if (required) throw new Error(`${label} is required and cannot be empty`);
    return null;
  }
  if (normalized.length > MAX_TEXT_LENGTH) throw new Error(`${label} must be at most ${MAX_TEXT_LENGTH} characters`);
  return normalized;
}

function readRemindersStore(storePath) {
  if (!existsSync(storePath)) return { version: REMINDERS_VERSION, nextId: 1, reminders: [] };
  let parsed;
  try {
    parsed = JSON.parse(readFileSync(storePath, 'utf8'));
  } catch (error) {
    throw new Error(`cannot read reminders store ${storePath}: ${error.message}`);
  }
  if (parsed?.version !== REMINDERS_VERSION || !Array.isArray(parsed.reminders)) {
    throw new Error(`unsupported reminders store at ${storePath}`);
  }
  return parsed;
}

function lockIsStale(lockPath) {
  try {
    const ageMs = Date.now() - statSync(lockPath).mtimeMs;
    if (ageMs > LOCK_STALE_AGE_MS) return true;
    if (ageMs < LOCK_STALE_PID_MIN_AGE_MS) return false;
    const pid = Number(readFileSync(lockPath, 'utf8').trim());
    return Number.isInteger(pid) && pid > 0 && !processIsAlive(pid);
  } catch {
    return false;
  }
}

function withRemindersLock(storePath, fn) {
  const lockPath = join(dirname(storePath), 'reminders.lock');
  mkdirSync(dirname(storePath), { recursive: true });
  const deadline = Date.now() + LOCK_TIMEOUT_MS;
  while (true) {
    try {
      writeFileSync(lockPath, `${process.pid}\n`, { flag: 'wx', encoding: 'utf8' });
      break;
    } catch (error) {
      if (error?.code !== 'EEXIST') throw error;
      if (lockIsStale(lockPath)) {
        try { unlinkSync(lockPath); } catch {}
        continue;
      }
      if (Date.now() >= deadline) throw new Error(`timed out waiting for reminders lock at ${lockPath}`);
      sleepSync(LOCK_RETRY_MS);
    }
  }
  try {
    return fn();
  } finally {
    try { unlinkSync(lockPath); } catch {}
  }
}

export function setReminder({ at, card, text, reason = null, nowMs = clockNowMs(), path = remindersPath() }) {
  const cardNumber = parseCardNumber(card);
  const dueAtMs = parseReminderTime(at, nowMs);
  const message = normalizeShortText(text, 'reminder text', { required: true });
  const normalizedReason = normalizeShortText(reason, 'reason', { required: false });
  const nowIso = new Date(nowMs).toISOString();

  return withRemindersLock(path, () => {
    const store = readRemindersStore(path);
    const existing = store.reminders.find((entry) => entry.status === 'pending' && entry.card === cardNumber) ?? null;
    if (existing && !normalizedReason) {
      throw new Error(`card ${cardNumber} already has pending reminder ${existing.id}; pass --reason <text> to replace it`);
    }
    const id = `rem-${store.nextId}`;
    store.nextId = (Number.isInteger(store.nextId) && store.nextId > 0 ? store.nextId : 1) + 1;
    if (existing) {
      existing.status = 'replaced';
      existing.replacedAt = nowIso;
      existing.replacedBy = id;
    }
    const reminder = {
      id,
      card: cardNumber,
      dueAt: new Date(dueAtMs).toISOString(),
      dueAtMs,
      text: message,
      reason: normalizedReason,
      status: 'pending',
      createdAt: nowIso,
      deliveredAt: null,
      cancelledAt: null,
      replacedId: existing ? existing.id : null,
    };
    store.reminders.push(reminder);
    writeJsonAtomic(path, store);
    return { ...reminder };
  });
}

export function listReminders({ path = remindersPath() } = {}) {
  return readRemindersStore(path).reminders
    .filter((entry) => entry.status === 'pending')
    .sort(compareDue)
    .map((entry) => ({ ...entry }));
}

export function cancelReminder({ id, nowMs = clockNowMs(), path = remindersPath() }) {
  const targetId = String(id ?? '').trim();
  if (!targetId) throw new Error('cancel-reminder requires --id <id>');
  return withRemindersLock(path, () => {
    const store = readRemindersStore(path);
    const entry = store.reminders.find((item) => item.id === targetId);
    if (!entry) throw new Error(`reminder not found: ${targetId}`);
    if (entry.status !== 'pending') throw new Error(`reminder ${targetId} is already ${entry.status}`);
    entry.status = 'cancelled';
    entry.cancelledAt = new Date(nowMs).toISOString();
    writeJsonAtomic(path, store);
    return { ...entry };
  });
}

// Read-only lookup: `supervisor-watch.mjs` emits due reminders and marks them
// delivered only after stdout flushes, so a crash before flush replays instead of dropping.
export function dueReminders({ nowMs = clockNowMs(), path = remindersPath() } = {}) {
  if (!existsSync(path)) return [];
  return readRemindersStore(path).reminders
    .filter((entry) => entry.status === 'pending' && entry.dueAtMs <= nowMs)
    .sort(compareDue)
    .map((entry) => ({ ...entry }));
}

export function markRemindersDelivered({ ids, nowMs = clockNowMs(), path = remindersPath() } = {}) {
  const idSet = new Set((ids ?? []).filter(Boolean));
  if (!idSet.size || !existsSync(path)) return [];
  return withRemindersLock(path, () => {
    const store = readRemindersStore(path);
    const deliveredAt = new Date(nowMs).toISOString();
    const marked = [];
    for (const entry of store.reminders) {
      if (entry.status === 'pending' && idSet.has(entry.id)) {
        entry.status = 'delivered';
        entry.deliveredAt = deliveredAt;
        marked.push({ ...entry });
      }
    }
    if (marked.length) writeJsonAtomic(path, store);
    return marked;
  });
}

export function reminderWatchEntry(reminder, nowMs = clockNowMs()) {
  const reasonSuffix = reminder.reason ? ` (reason: ${reminder.reason})` : '';
  return {
    version: WATCH_EVENT_VERSION,
    run: null,
    source: 'reminder',
    kind: 'reminder_due',
    reminderId: reminder.id,
    card: reminder.card,
    dueAt: reminder.dueAt,
    text: reminder.text,
    ...(reminder.reason ? { reason: reminder.reason } : {}),
    at: new Date(nowMs).toISOString(),
    actionable: true,
    line: `${reminder.dueAt}  REMINDER  card ${reminder.card}: ${reminder.text}${reasonSuffix}`,
  };
}

function runReminderCli(fn, options, formatText, exitCode = 2) {
  let value;
  try { value = fn(); } catch (error) { fail(error.message, exitCode); }
  process.stdout.write(options.json ? `${JSON.stringify(value)}\n` : formatText(value));
}

export function remindCommand(options) {
  if (!options.card) fail('remind requires --card <n>');
  if (!options.at) fail('remind requires --at <time>');
  if (!options.text) fail('remind requires --text <text>');
  runReminderCli(
    () => setReminder({ card: options.card, at: options.at, text: options.text, reason: options.reason ?? null }),
    options,
    (r) => {
      const note = r.replacedId ? ` (replaced ${r.replacedId}, reason: ${r.reason})` : (r.reason ? ` (reason: ${r.reason})` : '');
      return `reminder ${r.id} set for card ${r.card} at ${r.dueAt}${note}: ${r.text}\n`;
    },
  );
}

export function remindersCommand(options) {
  runReminderCli(
    () => listReminders(),
    options,
    (pending) => (pending.length
      ? pending.map((r) => `${r.id}  ${r.dueAt}  card ${r.card}  ${r.text}${r.reason ? `  reason: ${r.reason}` : ''}\n`).join('')
      : 'no pending reminders\n'),
    1,
  );
}

export function cancelReminderCommand(options) {
  if (!options.id) fail('cancel-reminder requires --id <id>');
  runReminderCli(
    () => ({ cancelled: true, reminder: cancelReminder({ id: options.id }) }),
    options,
    ({ reminder: r }) => `reminder ${r.id} cancelled (card ${r.card})\n`,
  );
}
