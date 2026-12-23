// Machine-local card reminders outside any single supervisor run.
//
// Reminders live under `<configRoot>/delegate-task-supervisor/reminders.json`
// (beside `supervisor-seat.json` and `workspaces.json`) so they survive
// supervisor restarts and new runs. Reads and writes share a short-lived `wx`
// lockfile (`reminders.lock`) and `writeJsonAtomic`, so two concurrent watches
// or a restart at delivery never emit the same reminder twice.
//
// Delivery rides the existing `supervisor-watch.mjs` cycle on its 500 ms
// liveness tick: no daemon, OS scheduler, new process, or second polling loop.

import {
  closeSync,
  existsSync,
  mkdirSync,
  openSync,
  readFileSync,
  statSync,
  unlinkSync,
  writeFileSync,
} from 'node:fs';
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

const DURATION_UNITS_MS = {
  s: 1_000,
  m: 60_000,
  h: 3_600_000,
  d: 86_400_000,
  w: 7 * 86_400_000,
};

const DURATION_RE = /^(\d+)([smhdw])$/i;
const ISO_WITH_ZONE_RE = /^(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2})(?::(\d{2})(?:\.(\d{1,3}))?)?(Z|[+-](\d{2}):?(\d{2}))$/i;
const BAD_TIME_MESSAGE = 'time must be a positive duration (e.g. 2h, 3d) or an ISO timestamp with timezone (e.g. 2026-12-24T10:00:00Z or +02:00)';

export function remindersPath({ configDir = configRoot() } = {}) {
  return join(configDir, 'delegate-task-supervisor', 'reminders.json');
}

function lockPathFor(storePath) {
  return join(dirname(storePath), 'reminders.lock');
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
    const unitMs = DURATION_UNITS_MS[duration[2].toLowerCase()];
    if (!Number.isSafeInteger(amount) || amount < 1) {
      throw new Error(`invalid duration ${JSON.stringify(raw)}: expected a positive integer followed by s, m, h, d, or w`);
    }
    const target = nowMs + amount * unitMs;
    if (!Number.isFinite(target)) throw new Error(`invalid duration ${JSON.stringify(raw)}: timestamp out of range`);
    return target;
  }

  const iso = ISO_WITH_ZONE_RE.exec(raw);
  if (!iso) throw new Error(`invalid time ${JSON.stringify(raw)}: ${BAD_TIME_MESSAGE}`);

  const year = Number(iso[1]);
  const month = Number(iso[2]);
  const day = Number(iso[3]);
  const hour = Number(iso[4]);
  const minute = Number(iso[5]);
  const second = iso[6] ? Number(iso[6]) : 0;
  const millisecond = iso[7] ? Number(iso[7].padEnd(3, '0')) : 0;
  const zone = iso[8];

  let offsetMs = 0;
  if (zone.toUpperCase() !== 'Z') {
    const offsetHour = Number(iso[9]);
    const offsetMinute = Number(iso[10]);
    if (offsetHour > 23 || offsetMinute > 59) {
      throw new Error(`invalid timezone offset in ${JSON.stringify(raw)}`);
    }
    const sign = zone.startsWith('-') ? -1 : 1;
    offsetMs = sign * (offsetHour * 60 + offsetMinute) * 60_000;
  }

  const localUtcMs = Date.UTC(year, month - 1, day, hour, minute, second, millisecond);
  const check = new Date(localUtcMs);
  if (
    check.getUTCFullYear() !== year
    || check.getUTCMonth() !== month - 1
    || check.getUTCDate() !== day
    || check.getUTCHours() !== hour
    || check.getUTCMinutes() !== minute
    || check.getUTCSeconds() !== second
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
  if (normalized.length > MAX_TEXT_LENGTH) {
    throw new Error(`${label} must be at most ${MAX_TEXT_LENGTH} characters`);
  }
  return normalized;
}

function emptyStore() {
  return { version: REMINDERS_VERSION, nextId: 1, reminders: [] };
}

function readRemindersStore(storePath) {
  if (!existsSync(storePath)) return emptyStore();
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
  let stat;
  try {
    stat = statSync(lockPath);
  } catch {
    return false;
  }
  const ageMs = Date.now() - stat.mtimeMs;
  if (ageMs > LOCK_STALE_AGE_MS) return true;
  if (ageMs < LOCK_STALE_PID_MIN_AGE_MS) return false;
  try {
    const pid = Number(readFileSync(lockPath, 'utf8').trim());
    return Number.isInteger(pid) && pid > 0 && !processIsAlive(pid);
  } catch {
    return false;
  }
}

function withRemindersLock(storePath, fn) {
  const lockPath = lockPathFor(storePath);
  mkdirSync(dirname(storePath), { recursive: true });
  const deadline = Date.now() + LOCK_TIMEOUT_MS;
  while (true) {
    let fd;
    try {
      fd = openSync(lockPath, 'wx');
      writeFileSync(fd, `${process.pid}\n`, 'utf8');
      closeSync(fd);
      fd = null;
      break;
    } catch (error) {
      if (fd != null) {
        try { closeSync(fd); } catch {}
      }
      if (error?.code !== 'EEXIST') throw error;
      if (lockIsStale(lockPath)) {
        try { unlinkSync(lockPath); } catch {}
        continue;
      }
      if (Date.now() >= deadline) {
        throw new Error(`timed out waiting for reminders lock at ${lockPath}`);
      }
      sleepSync(LOCK_RETRY_MS);
    }
  }
  try {
    return fn();
  } finally {
    try { unlinkSync(lockPath); } catch {}
  }
}

function compareDue(left, right) {
  if (left.dueAtMs !== right.dueAtMs) return left.dueAtMs - right.dueAtMs;
  return String(left.id).localeCompare(String(right.id), undefined, { numeric: true });
}

export function setReminder({
  at,
  card,
  text,
  reason = null,
  nowMs = clockNowMs(),
  path = remindersPath(),
}) {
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
  const store = readRemindersStore(path);
  return store.reminders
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
    if (entry.status !== 'pending') {
      throw new Error(`reminder ${targetId} is already ${entry.status}`);
    }
    entry.status = 'cancelled';
    entry.cancelledAt = new Date(nowMs).toISOString();
    writeJsonAtomic(path, store);
    return { ...entry };
  });
}

// Mark due reminders `delivered` atomically under lock before emitting them,
// so concurrent watches or a restart at delivery never emit a reminder twice.
export function claimDueReminders({ nowMs = clockNowMs(), path = remindersPath() } = {}) {
  if (!existsSync(path)) return [];
  return withRemindersLock(path, () => {
    const store = readRemindersStore(path);
    const due = store.reminders
      .filter((entry) => entry.status === 'pending' && entry.dueAtMs <= nowMs)
      .sort(compareDue);
    if (!due.length) return [];
    const deliveredAt = new Date(nowMs).toISOString();
    const claimed = [];
    for (const entry of due) {
      entry.status = 'delivered';
      entry.deliveredAt = deliveredAt;
      claimed.push({ ...entry });
    }
    writeJsonAtomic(path, store);
    return claimed;
  });
}

export function reminderWatchEntry(reminder, nowMs = clockNowMs()) {
  const at = new Date(nowMs).toISOString();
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
    at,
    actionable: true,
    line: `${reminder.dueAt}  REMINDER  card ${reminder.card}: ${reminder.text}${reasonSuffix}`,
  };
}

export function remindCommand(options) {
  if (!options.card) fail('remind requires --card <n>');
  if (!options.at) fail('remind requires --at <time>');
  if (!options.text) fail('remind requires --text <text>');
  let reminder;
  try {
    reminder = setReminder({
      card: options.card,
      at: options.at,
      text: options.text,
      reason: options.reason ?? null,
    });
  } catch (error) {
    fail(error.message);
  }
  if (options.json) {
    process.stdout.write(`${JSON.stringify(reminder)}\n`);
    return;
  }
  const replaceNote = reminder.replacedId
    ? ` (replaced ${reminder.replacedId}, reason: ${reminder.reason})`
    : (reminder.reason ? ` (reason: ${reminder.reason})` : '');
  process.stdout.write(`reminder ${reminder.id} set for card ${reminder.card} at ${reminder.dueAt}${replaceNote}: ${reminder.text}\n`);
}

export function remindersCommand(options) {
  let pending;
  try {
    pending = listReminders();
  } catch (error) {
    fail(error.message, 1);
  }
  if (options.json) {
    process.stdout.write(`${JSON.stringify(pending)}\n`);
    return;
  }
  if (!pending.length) {
    process.stdout.write('no pending reminders\n');
    return;
  }
  for (const reminder of pending) {
    const reasonSuffix = reminder.reason ? `  reason: ${reminder.reason}` : '';
    process.stdout.write(`${reminder.id}  ${reminder.dueAt}  card ${reminder.card}  ${reminder.text}${reasonSuffix}\n`);
  }
}

export function cancelReminderCommand(options) {
  if (!options.id) fail('cancel-reminder requires --id <id>');
  let reminder;
  try {
    reminder = cancelReminder({ id: options.id });
  } catch (error) {
    fail(error.message);
  }
  if (options.json) {
    process.stdout.write(`${JSON.stringify({ cancelled: true, reminder })}\n`);
    return;
  }
  process.stdout.write(`reminder ${reminder.id} cancelled (card ${reminder.card})\n`);
}
