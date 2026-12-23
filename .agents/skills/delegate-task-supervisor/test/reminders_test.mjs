import assert from 'node:assert/strict';
import { execFileSync, spawn } from 'node:child_process';
import { appendFileSync, existsSync, mkdirSync, mkdtempSync, readFileSync, realpathSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join, resolve } from 'node:path';
import test from 'node:test';
import { fileURLToPath } from 'node:url';

const HERE = dirname(fileURLToPath(import.meta.url));
const SKILL = resolve(HERE, '..');
const SUPERVISOR = join(SKILL, 'scripts', 'supervisor.mjs');
const CLOCK_ENV = 'SANAD_SUPERVISOR_TEST_CLOCK_FILE';
const BASE_NOW_MS = Date.parse('2026-12-23T10:00:00.000Z');

const {
  dueReminders,
  listReminders,
  markRemindersDelivered,
  parseReminderTime,
  remindersPath,
  setReminder,
} = await import(join(SKILL, 'scripts', 'supervisor-reminders.mjs'));

function createFixture(name) {
  const root = realpathSync(mkdtempSync(join(tmpdir(), name)));
  const config = join(root, 'config');
  const clockFile = join(root, 'clock.txt');
  mkdirSync(config, { recursive: true });
  writeFileSync(clockFile, `${BASE_NOW_MS}\n`, 'utf8');
  const env = {
    ...process.env,
    XDG_CONFIG_HOME: config,
    APPDATA: config,
    [CLOCK_ENV]: clockFile,
  };
  return {
    root,
    config,
    clockFile,
    env,
    setClock(ms) {
      writeFileSync(clockFile, `${ms}\n`, 'utf8');
    },
    advance(ms) {
      const current = Number(readFileSync(clockFile, 'utf8').trim());
      writeFileSync(clockFile, `${current + ms}\n`, 'utf8');
      return current + ms;
    },
    cleanup() {
      rmSync(root, { recursive: true, force: true });
    },
  };
}

function writeRun(root, name = 'run', { active = 1, max = 1, events = [] } = {}) {
  const runDir = join(root, name);
  mkdirSync(runDir, { recursive: true });
  writeFileSync(join(runDir, 'manifest.json'), JSON.stringify({
    version: 'delegate-supervisor.v1',
    runDir,
    supervisorPid: process.pid,
    status: 'running',
    closed: false,
    seq: events.length,
    startedAt: new Date(BASE_NOW_MS).toISOString(),
    active,
    maxConcurrency: max,
    tasks: {
      'task-a': { id: 'task-a', implementer: 'sanad', workspace: root, status: 'running' },
    },
  }), 'utf8');
  if (events.length) {
    appendFileSync(join(runDir, 'events.jsonl'), events.map((e) => `${JSON.stringify(e)}\n`).join(''), 'utf8');
  }
  return runDir;
}

function runSupervisor(args, env, { allowFail = false } = {}) {
  try {
    const stdout = execFileSync(process.execPath, [SUPERVISOR, ...args], {
      encoding: 'utf8',
      env,
      timeout: 15_000,
      stdio: ['ignore', 'pipe', 'pipe'],
    });
    return { status: 0, stdout, stderr: '' };
  } catch (error) {
    if (!allowFail) throw error;
    return {
      status: error.status ?? 1,
      stdout: error.stdout?.toString() ?? '',
      stderr: error.stderr?.toString() ?? '',
    };
  }
}

function spawnSupervisor(args, env) {
  return new Promise((resolvePromise, rejectPromise) => {
    const child = spawn(process.execPath, [SUPERVISOR, ...args], {
      env,
      stdio: ['ignore', 'pipe', 'pipe'],
    });
    let stdout = '';
    let stderr = '';
    child.stdout.setEncoding('utf8');
    child.stderr.setEncoding('utf8');
    child.stdout.on('data', (chunk) => { stdout += chunk; });
    child.stderr.on('data', (chunk) => { stderr += chunk; });
    child.on('error', rejectPromise);
    child.on('close', (status) => resolvePromise({ status, stdout, stderr }));
  });
}

function parseJsonLines(output) {
  return output.split(/\r?\n/).filter((line) => line.trim()).map((line) => JSON.parse(line));
}

test('parseReminderTime accepts durations and timezone-qualified ISO timestamps and rejects bad times', () => {
  assert.equal(parseReminderTime('30s', BASE_NOW_MS), BASE_NOW_MS + 30_000);
  assert.equal(parseReminderTime('45m', BASE_NOW_MS), BASE_NOW_MS + 45 * 60_000);
  assert.equal(parseReminderTime('2h', BASE_NOW_MS), BASE_NOW_MS + 2 * 3_600_000);
  assert.equal(parseReminderTime('3d', BASE_NOW_MS), BASE_NOW_MS + 3 * 86_400_000);
  assert.equal(parseReminderTime('1w', BASE_NOW_MS), BASE_NOW_MS + 7 * 86_400_000);
  assert.equal(parseReminderTime('2026-12-24T12:00:00Z', BASE_NOW_MS), Date.parse('2026-12-24T12:00:00.000Z'));
  assert.equal(parseReminderTime('2026-12-24T14:00:00+02:00', BASE_NOW_MS), Date.parse('2026-12-24T12:00:00.000Z'));
  assert.equal(parseReminderTime('2026-12-24T07:00:00-0500', BASE_NOW_MS), Date.parse('2026-12-24T12:00:00.000Z'));

  const badTimes = [
    '',
    '   ',
    '0h',
    '-2h',
    '1.5h',
    '2y',
    'tomorrow',
    '2026-12-24',
    '2026-12-24T10:00:00',
    '2026-12-24T10:00:00+25:00',
    '2026-12-24T10:00:00+02:70',
    '2026-02-30T10:00:00Z',
    '2026-13-01T10:00:00Z',
  ];
  for (const bad of badTimes) {
    assert.throws(() => parseReminderTime(bad, BASE_NOW_MS), /duration|timezone|invalid/i, `expected ${JSON.stringify(bad)} to be rejected`);
  }
});

test('remind CLI refuses bad time, card, and empty text with clear messages', () => {
  const fx = createFixture('delegate-reminders-bad-');
  try {
    const noZone = runSupervisor(['remind', '--card', '379', '--at', '2026-12-24T10:00:00', '--text', 'check metrics'], fx.env, { allowFail: true });
    assert.notEqual(noZone.status, 0);
    assert.match(noZone.stderr, /timezone/i);

    const zeroDur = runSupervisor(['remind', '--card', '379', '--at', '0h', '--text', 'check metrics'], fx.env, { allowFail: true });
    assert.notEqual(zeroDur.status, 0);
    assert.match(zeroDur.stderr, /duration|positive/i);

    const badCard = runSupervisor(['remind', '--card', '0', '--at', '2h', '--text', 'check metrics'], fx.env, { allowFail: true });
    assert.notEqual(badCard.status, 0);
    assert.match(badCard.stderr, /card/i);

    const emptyText = runSupervisor(['remind', '--card', '379', '--at', '2h', '--text', '   '], fx.env, { allowFail: true });
    assert.notEqual(emptyText.status, 0);
    assert.match(emptyText.stderr, /text/i);
  } finally {
    fx.cleanup();
  }
});

test('reminder is not delivered before due time and arrives once when due on fake clock', async () => {
  const fx = createFixture('delegate-reminders-due-');
  try {
    const runDir = writeRun(fx.root, 'run1');
    const created = JSON.parse(runSupervisor(['remind', '--card', '#379', '--at', '2h', '--text', 'measure retry latency', '--json'], fx.env).stdout);
    assert.equal(created.card, 379);
    assert.equal(created.dueAt, new Date(BASE_NOW_MS + 2 * 3_600_000).toISOString());

    const listed = JSON.parse(runSupervisor(['reminders', '--json'], fx.env).stdout);
    assert.equal(listed.length, 1);
    assert.equal(listed[0].id, created.id);
    assert.equal(listed[0].text, 'measure retry latency');

    // Before due time: watch times out quietly with no reminder emitted.
    fx.advance(3_600_000);
    const early = runSupervisor([
      'watch', '--run', runDir, '--cursor', join(fx.root, 'cursor-early.json'),
      '--once', '--timeout-sec', '0.7', '--json',
    ], fx.env, { allowFail: true });
    assert.equal(early.status, 4);
    assert.equal(early.stdout.trim(), '');

    // Start watch before due time and advance the fake clock while it runs:
    // the reminder arrives on the existing 500ms liveness tick.
    const watchPromise = spawnSupervisor([
      'watch', '--run', runDir, '--cursor', join(fx.root, 'cursor-live.json'),
      '--once', '--timeout-sec', '5',
    ], fx.env);
    await new Promise((r) => setTimeout(r, 150));
    fx.setClock(BASE_NOW_MS + 2 * 3_600_000);
    const delivered = await watchPromise;
    assert.equal(delivered.status, 0, delivered.stderr);
    assert.match(delivered.stdout, /REMINDER\s+card 379: measure retry latency/);
    assert.equal(delivered.stdout.split('\n').filter((line) => line.includes('REMINDER')).length, 1);

    // No pending reminders remain.
    const after = JSON.parse(runSupervisor(['reminders', '--json'], fx.env).stdout);
    assert.deepEqual(after, []);
  } finally {
    fx.cleanup();
  }
});

test('reminder survives restart and new run and delivers late after downtime without duplicating', () => {
  const fx = createFixture('delegate-reminders-restart-');
  try {
    runSupervisor(['remind', '--card', '412', '--at', '2026-12-23T14:00:00+02:00', '--text', 'check post-deploy error rate'], fx.env);
    const dueMs = Date.parse('2026-12-23T12:00:00.000Z');

    // Simulate long downtime (3 days) and a brand new run directory + cursor.
    const newRunDir = writeRun(fx.root, 'run-after-restart');
    fx.setClock(dueMs + 3 * 86_400_000);

    const firstWatch = runSupervisor([
      'watch', '--run', newRunDir, '--cursor', join(fx.root, 'cursor-1.json'),
      '--once', '--json', '--timeout-sec', '2',
    ], fx.env);
    const entries = parseJsonLines(firstWatch.stdout);
    const reminderEntries = entries.filter((e) => e.kind === 'reminder_due');
    assert.equal(reminderEntries.length, 1);
    assert.equal(reminderEntries[0].card, 412);
    assert.equal(reminderEntries[0].text, 'check post-deploy error rate');
    assert.equal(reminderEntries[0].dueAt, new Date(dueMs).toISOString());
    assert.equal(reminderEntries[0].actionable, true);

    // Simulate restart at delivery: brand new run and cursor see nothing.
    const restartRunDir = writeRun(fx.root, 'run-after-delivery');
    const secondWatch = runSupervisor([
      'watch', '--run', restartRunDir, '--cursor', join(fx.root, 'cursor-2.json'),
      '--once', '--json', '--timeout-sec', '0.7',
    ], fx.env, { allowFail: true });
    assert.equal(secondWatch.status, 4);
    assert.equal(secondWatch.stdout.trim(), '');
  } finally {
    fx.cleanup();
  }
});

test('two concurrent watches lose no due reminder (repeats allowed)', async () => {
  const fx = createFixture('delegate-reminders-race-');
  try {
    const runA = writeRun(fx.root, 'run-a');
    const runB = writeRun(fx.root, 'run-b');
    for (let i = 1; i <= 5; i += 1) {
      runSupervisor(['remind', '--card', String(500 + i), '--at', '1h', '--text', `check ${i}`], fx.env);
    }
    fx.advance(2 * 3_600_000);

    const [resA, resB] = await Promise.all([
      spawnSupervisor([
        'watch', '--run', runA, '--cursor', join(fx.root, 'cursor-a.json'),
        '--once', '--linger-sec', '0.6', '--json', '--timeout-sec', '2',
      ], fx.env),
      spawnSupervisor([
        'watch', '--run', runB, '--cursor', join(fx.root, 'cursor-b.json'),
        '--once', '--linger-sec', '0.6', '--json', '--timeout-sec', '2',
      ], fx.env),
    ]);
    const all = [
      ...parseJsonLines(resA.stdout),
      ...parseJsonLines(resB.stdout),
    ].filter((e) => e.kind === 'reminder_due');
    const cards = [...new Set(all.map((e) => e.card))].sort((a, b) => a - b);
    assert.deepEqual(cards, [501, 502, 503, 504, 505]);
    assert.deepEqual(JSON.parse(runSupervisor(['reminders', '--json'], fx.env).stdout), []);
  } finally {
    fx.cleanup();
  }
});

test('replace requires a reason, keeps it in the list, and prevents the old reminder from firing', () => {
  const fx = createFixture('delegate-reminders-replace-');
  try {
    const runDir = writeRun(fx.root, 'run');
    const first = JSON.parse(runSupervisor(['remind', '--card', '379', '--at', '1h', '--text', 'initial check', '--json'], fx.env).stdout);

    // Replacing without reason must fail and keep the original pending reminder.
    const refused = runSupervisor(['remind', '--card', '379', '--at', '3h', '--text', 'later check'], fx.env, { allowFail: true });
    assert.notEqual(refused.status, 0);
    assert.match(refused.stderr, /reason/i);
    assert.equal(JSON.parse(runSupervisor(['reminders', '--json'], fx.env).stdout)[0].id, first.id);

    // Replacing with a reason replaces the pending one.
    const replaced = JSON.parse(runSupervisor([
      'remind', '--card', '379', '--at', '3h', '--text', 'later check',
      '--reason', 'waiting for traffic peak', '--json',
    ], fx.env).stdout);
    assert.notEqual(replaced.id, first.id);
    assert.equal(replaced.replacedId, first.id);
    assert.equal(replaced.reason, 'waiting for traffic peak');

    const textList = runSupervisor(['reminders'], fx.env).stdout;
    assert.match(textList, /later check/);
    assert.match(textList, /waiting for traffic peak/);
    assert.doesNotMatch(textList, /initial check/);

    // At the old reminder's due time, nothing fires.
    fx.setClock(BASE_NOW_MS + 2 * 3_600_000);
    const early = runSupervisor([
      'watch', '--run', runDir, '--cursor', join(fx.root, 'cursor-1.json'),
      '--once', '--timeout-sec', '0.7', '--json',
    ], fx.env, { allowFail: true });
    assert.equal(early.status, 4);
    assert.equal(early.stdout.trim(), '');

    // At the new reminder's due time, only the replacement fires with its reason.
    fx.setClock(BASE_NOW_MS + 3 * 3_600_000);
    const due = runSupervisor([
      'watch', '--run', runDir, '--cursor', join(fx.root, 'cursor-2.json'),
      '--once', '--json', '--timeout-sec', '2',
    ], fx.env);
    const entries = parseJsonLines(due.stdout).filter((e) => e.kind === 'reminder_due');
    assert.equal(entries.length, 1);
    assert.equal(entries[0].reminderId, replaced.id);
    assert.equal(entries[0].text, 'later check');
    assert.equal(entries[0].reason, 'waiting for traffic peak');

    // Cancelling the replaced id fails clearly.
    const cancelOld = runSupervisor(['cancel-reminder', '--id', first.id], fx.env, { allowFail: true });
    assert.notEqual(cancelOld.status, 0);
    assert.match(cancelOld.stderr, /replaced/i);
  } finally {
    fx.cleanup();
  }
});

test('cancel prevents delivery and refuses unknown or already settled ids', () => {
  const fx = createFixture('delegate-reminders-cancel-');
  try {
    const runDir = writeRun(fx.root, 'run');
    const created = JSON.parse(runSupervisor(['remind', '--card', '380', '--at', '1h', '--text', 'drop me', '--json'], fx.env).stdout);
    const cancelled = JSON.parse(runSupervisor(['cancel-reminder', '--id', created.id, '--json'], fx.env).stdout);
    assert.equal(cancelled.cancelled, true);
    assert.equal(cancelled.reminder.id, created.id);
    assert.deepEqual(JSON.parse(runSupervisor(['reminders', '--json'], fx.env).stdout), []);

    fx.advance(2 * 3_600_000);
    const watch = runSupervisor([
      'watch', '--run', runDir, '--cursor', join(fx.root, 'cursor.json'),
      '--once', '--timeout-sec', '0.7', '--json',
    ], fx.env, { allowFail: true });
    assert.equal(watch.status, 4);
    assert.equal(watch.stdout.trim(), '');

    const unknown = runSupervisor(['cancel-reminder', '--id', 'rem-999'], fx.env, { allowFail: true });
    assert.notEqual(unknown.status, 0);
    assert.match(unknown.stderr, /not found/i);

    const twice = runSupervisor(['cancel-reminder', '--id', created.id], fx.env, { allowFail: true });
    assert.notEqual(twice.status, 0);
    assert.match(twice.stderr, /cancelled/i);

    // Deliver another reminder, then verify cancelling a delivered id is refused.
    const deliveredTarget = JSON.parse(runSupervisor(['remind', '--card', '381', '--at', '1m', '--text', 'deliver me', '--json'], fx.env).stdout);
    fx.advance(2 * 60_000);
    runSupervisor(['watch', '--run', runDir, '--cursor', join(fx.root, 'cursor-2.json'), '--once', '--timeout-sec', '2'], fx.env);
    const cancelDelivered = runSupervisor(['cancel-reminder', '--id', deliveredTarget.id], fx.env, { allowFail: true });
    assert.notEqual(cancelDelivered.status, 0);
    assert.match(cancelDelivered.stderr, /delivered/i);
  } finally {
    fx.cleanup();
  }
});

test('dueReminders is read-only and markRemindersDelivered marks only specified pending ids', () => {
  const fx = createFixture('delegate-reminders-store-');
  try {
    const store = join(fx.config, 'delegate-task-supervisor', 'reminders.json');
    assert.equal(existsSync(store), false);
    assert.deepEqual(dueReminders({ nowMs: BASE_NOW_MS, path: store }), []);
    assert.equal(existsSync(store), false);
    assert.equal(remindersPath({ configDir: fx.config }), store);

    const first = setReminder({ card: 601, at: '1m', text: 'first due', nowMs: BASE_NOW_MS, path: store });
    const second = setReminder({ card: 602, at: '1m', text: 'second due', nowMs: BASE_NOW_MS, path: store });
    const dueAt = BASE_NOW_MS + 2 * 60_000;

    // Lookup never mutates: repeating it returns both reminders again.
    assert.deepEqual(dueReminders({ nowMs: dueAt, path: store }).map((r) => r.id), [first.id, second.id]);
    assert.deepEqual(listReminders({ path: store }).map((r) => r.id), [first.id, second.id]);

    // Marking only the first leaves the second pending.
    const marked = markRemindersDelivered({ ids: [first.id], nowMs: dueAt, path: store });
    assert.deepEqual(marked.map((r) => r.id), [first.id]);
    assert.deepEqual(dueReminders({ nowMs: dueAt, path: store }).map((r) => r.id), [second.id]);
    assert.deepEqual(listReminders({ path: store }).map((r) => r.id), [second.id]);
  } finally {
    fx.cleanup();
  }
});

test('flush failure before marking keeps due reminder pending and replays once on next watch', async () => {
  const fx = createFixture('delegate-reminders-flush-fail-');
  try {
    const runDir = writeRun(fx.root, 'run');
    const created = JSON.parse(runSupervisor(['remind', '--card', '610', '--at', '1m', '--text', 'survive flush error', '--json'], fx.env).stdout);
    fx.advance(2 * 60_000);

    const watchModule = join(SKILL, 'scripts', 'supervisor-watch.mjs');
    const script = [
      `import { watchCommand } from ${JSON.stringify(`file://${watchModule}`)};`,
      `process.stdout.write = (_chunk, _enc, cb) => {`,
      `  const done = typeof _enc === 'function' ? _enc : cb;`,
      `  if (done) process.nextTick(() => done(new Error('simulated flush failure')));`,
      `  return false;`,
      `};`,
      `await watchCommand({ runs: [${JSON.stringify(runDir)}], run: ${JSON.stringify(runDir)}, cursor: ${JSON.stringify(join(fx.root, 'cursor-fail.json'))}, once: true, 'timeout-sec': '2', json: true });`,
    ].join('\n');
    const failed = await new Promise((resolvePromise, rejectPromise) => {
      const child = spawn(process.execPath, ['--input-type=module', '-e', script], {
        env: fx.env,
        stdio: ['ignore', 'pipe', 'pipe'],
      });
      let stderr = '';
      child.stderr.setEncoding('utf8');
      child.stderr.on('data', (chunk) => { stderr += chunk; });
      child.on('error', rejectPromise);
      child.on('close', (status) => resolvePromise({ status, stderr }));
    });
    assert.equal(failed.status, 0, failed.stderr);

    // Must still be pending because stdout never flushed.
    const stillPending = JSON.parse(runSupervisor(['reminders', '--json'], fx.env).stdout);
    assert.deepEqual(stillPending.map((r) => r.id), [created.id]);

    // Next normal watch delivers it once and marks it delivered.
    const replayed = runSupervisor([
      'watch', '--run', runDir, '--cursor', join(fx.root, 'cursor-ok.json'),
      '--once', '--json', '--timeout-sec', '2',
    ], fx.env);
    const entries = parseJsonLines(replayed.stdout).filter((e) => e.kind === 'reminder_due');
    assert.equal(entries.length, 1);
    assert.equal(entries[0].reminderId, created.id);
    assert.deepEqual(JSON.parse(runSupervisor(['reminders', '--json'], fx.env).stdout), []);
  } finally {
    fx.cleanup();
  }
});

test('damaged reminders.json reports one clean line per watch without stopping other events or modifying file', async () => {
  const fx = createFixture('delegate-reminders-corrupt-');
  try {
    const runDir = writeRun(fx.root, 'run');
    const store = remindersPath({ configDir: fx.config });
    mkdirSync(dirname(store), { recursive: true });
    const raw = '{not json';
    writeFileSync(store, raw, 'utf8');

    const watchPromise = spawnSupervisor([
      'watch', '--run', runDir, '--cursor', join(fx.root, 'cursor.json'),
      '--once', '--json', '--timeout-sec', '4',
    ], fx.env);

    // Let multiple 500ms liveness ticks pass before sending a normal local event.
    await new Promise((r) => setTimeout(r, 1_200));
    appendFileSync(join(runDir, 'events.jsonl'), `${JSON.stringify({
      seq: 1,
      at: new Date(BASE_NOW_MS).toISOString(),
      kind: 'task_transition',
      taskId: 'task-a',
      from: 'running',
      to: 'completed',
    })}\n`, 'utf8');

    const result = await watchPromise;
    assert.equal(result.status, 0, result.stderr);
    const entries = parseJsonLines(result.stdout);
    assert.ok(entries.some((e) => e.taskId === 'task-a' && e.to === 'completed'), 'local event still arrives');
    const errorLines = result.stderr.split(/\r?\n/).filter((line) => line.trim() && !line.includes('no guard is running'));
    assert.equal(errorLines.length, 1, `expected one error line, got: ${result.stderr}`);
    assert.match(errorLines[0], /^supervisor: cannot read reminders store /);
    assert.equal(readFileSync(store, 'utf8'), raw);
  } finally {
    fx.cleanup();
  }
});

test('due reminder keeps level-3 external events batched when seats are busy', () => {
  const fx = createFixture('delegate-reminders-d49-');
  try {
    const runDir = writeRun(fx.root, 'run', { active: 1, max: 1 });
    const inbox = join(fx.root, 'inbox.log');
    writeFileSync(inbox, 'op: #99 unrelated new card\n', 'utf8');
    runSupervisor(['remind', '--card', '379', '--at', '1m', '--text', 'urgent follow-up'], fx.env);
    fx.advance(2 * 60_000);

    const output = runSupervisor([
      'watch', '--run', runDir, '--cursor', join(fx.root, 'cursor.json'),
      '--external', `file:${inbox}`, '--once', '--json', '--timeout-sec', '2',
    ], fx.env).stdout;
    const entries = parseJsonLines(output);
    const reminderIndex = entries.findIndex((e) => e.kind === 'reminder_due');
    const ext3Index = entries.findIndex((e) => e.kind === 'external_event' && e.level === 3);
    assert.ok(reminderIndex >= 0, 'due reminder emitted');
    assert.ok(ext3Index >= 0, 'level-3 external event emitted');
    assert.ok(reminderIndex < ext3Index, 'due reminder prints before level-3 external events');
  } finally {
    fx.cleanup();
  }
});
