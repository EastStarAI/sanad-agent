import { execFileSync } from 'node:child_process';
import { appendFileSync, chmodSync, mkdirSync, mkdtempSync, readFileSync, realpathSync, renameSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join, resolve } from 'node:path';
import test from 'node:test';
import assert from 'node:assert/strict';
import { fileURLToPath } from 'node:url';

// The external source and the D49 merge policy: pure decisions with fake
// clocks, then the real watch CLI against a fake source script and a journal
// fixture. No tracker is involved anywhere (D38).

const HERE = dirname(fileURLToPath(import.meta.url));
const SKILL = resolve(HERE, '..');
const SUPERVISOR = join(SKILL, 'scripts', 'supervisor.mjs');
const {
  EXTERNAL_BATCH_MAX_WAIT_MS,
  EXTERNAL_RESTART_LIMIT,
  cardNumberFromLine,
  classifyExternalLine,
  createExternalEvents,
  decideExternalFlush,
  parseExternalSpec,
  parseRunningCards,
  restartDelayMs,
} = await import(join(SKILL, 'scripts', 'supervisor-external.mjs'));

function fixtureRoot(name) {
  return realpathSync(mkdtempSync(join(tmpdir(), name)));
}

function isolatedEnv(root) {
  const config = join(root, 'config');
  mkdirSync(join(config, 'delegate-task-supervisor'), { recursive: true });
  const env = { ...process.env, XDG_CONFIG_HOME: config, APPDATA: config };
  delete env.SANAD_STATE_HOME;
  delete env.SANAD_HOME;
  return env;
}

function runWatch(root, args) {
  return execFileSync(process.execPath, [SUPERVISOR, 'watch', ...args], {
    encoding: 'utf8',
    env: isolatedEnv(root),
    timeout: 30_000,
    stdio: ['ignore', 'pipe', 'pipe'],
  });
}

// A journal fixture the watcher reads exactly like a live run's: one
// actionable completion, and a busy seat so level 3 has a reason to wait.
function writeRun(root, { active = 1, max = 1 } = {}) {
  const runDir = join(root, 'run');
  mkdirSync(runDir, { recursive: true });
  writeFileSync(join(runDir, 'manifest.json'), JSON.stringify({
    version: 'delegate-supervisor.v1',
    runDir,
    supervisorPid: process.pid,
    status: 'running',
    closed: false,
    seq: 1,
    startedAt: new Date().toISOString(),
    active,
    maxConcurrency: max,
    tasks: {
      'task-a': { id: 'task-a', implementer: 'sanad', workspace: root, status: 'running' },
    },
  }), 'utf8');
  appendFileSync(join(runDir, 'events.jsonl'), `${JSON.stringify({
    seq: 1,
    taskId: 'task-a',
    implementer: 'sanad',
    workspace: root,
    from: 'running',
    to: 'completed',
    at: new Date().toISOString(),
  })}\n`, 'utf8');
  return runDir;
}

// A fake producer in the reference line shape: one event per physical line,
// then it stays alive so the watcher owns stopping it.
function writeSource(root, lines) {
  const path = join(root, 'source.mjs');
  writeFileSync(path, [
    ...lines.map((line) => `console.log(${JSON.stringify(line)});`),
    'setTimeout(() => {}, 30_000);',
    '',
  ].join('\n'), 'utf8');
  return path;
}

test('external lines are classified by the first card number and the running-card set', () => {
  assert.equal(cardNumberFromLine('op: #123 Owner comment | text'), '123');
  assert.equal(cardNumberFromLine('op: #007 leading zeros'), '7');
  assert.equal(cardNumberFromLine('op: #12abc not a number'), null);
  assert.equal(cardNumberFromLine('no card here'), null);
  // The first token is the event's card; a later number in the text never wins.
  assert.equal(cardNumberFromLine('op: #5 title mentions #99'), '5');

  const running = parseRunningCards('7\n#8\n\nnot-a-card\n');
  assert.deepEqual([...running].sort(), ['7', '8']);
  assert.deepEqual(classifyExternalLine('op: #7 answer', running), { card: '7', level: 1 });
  assert.deepEqual(classifyExternalLine('op: #9 new card', running), { card: '9', level: 3 });
  assert.deepEqual(classifyExternalLine('plain notice', running), { card: null, level: 3 });
});

test('the external source spec is one generic option: a command or file:<path>', () => {
  assert.deepEqual(parseExternalSpec('python3 watcher.py --once'), {
    kind: 'command',
    command: 'python3 watcher.py --once',
  });
  assert.deepEqual(parseExternalSpec('file:tmp/inbox.log'), { kind: 'file', path: resolve('tmp/inbox.log') });
  assert.throws(() => parseExternalSpec('  '), /command or file/);
  assert.throws(() => parseExternalSpec('file:  '), /needs a path/);
});

test('restart backoff grows exponentially and stays capped', () => {
  assert.equal(restartDelayMs(1), 1_000);
  assert.equal(restartDelayMs(2), 2_000);
  assert.equal(restartDelayMs(3), 4_000);
  assert.equal(restartDelayMs(20), 30_000);
});

test('level 3 flushes on a free seat, a quiet local stream, or the ten-minute maximum', () => {
  assert.deepEqual(decideExternalFlush({ pendingCount: 0, oldestPendingAt: 0, now: 0, seatFree: true, localActions: 0 }), { flush: false, reason: 'idle' });
  assert.deepEqual(decideExternalFlush({ pendingCount: 1, oldestPendingAt: 0, now: EXTERNAL_BATCH_MAX_WAIT_MS, seatFree: false, localActions: 3 }), { flush: true, reason: 'max-wait' });
  assert.deepEqual(decideExternalFlush({ pendingCount: 1, oldestPendingAt: 0, now: 1, seatFree: true, localActions: 3 }), { flush: true, reason: 'seat-free' });
  assert.deepEqual(decideExternalFlush({ pendingCount: 1, oldestPendingAt: 0, now: 1, seatFree: false, localActions: 0 }), { flush: true, reason: 'quiet' });
  assert.deepEqual(decideExternalFlush({ pendingCount: 1, oldestPendingAt: 0, now: 1, seatFree: false, localActions: 2 }), { flush: false, reason: 'held' });
});

test('a held file line is not committed until it is printed, and the ten-minute wait flushes it', () => {
  const root = fixtureRoot('delegate-external-hold-test-');
  const inbox = join(root, 'inbox.log');
  const content = 'op: #9 new card\n';
  writeFileSync(inbox, content, 'utf8');
  let now = 1_000;
  const events = createExternalEvents({
    spec: { kind: 'file', path: resolve(inbox) },
    now: () => now,
  });
  const cursor = {};

  const first = events.poll();
  assert.deepEqual(first.level1, [], 'card 9 is not running work');
  assert.deepEqual(events.flushDecision({ localActions: 1, seatFree: false }), [], 'held while local work is busy');
  assert.equal(events.hasPending(), true, 'a gather can see the D49-held line without new bytes');
  assert.equal(events.commit(cursor), true);
  assert.equal(cursor.external.offset, 0, 'a held line is never committed as handled');

  now += EXTERNAL_BATCH_MAX_WAIT_MS;
  const flushed = events.flushDecision({ localActions: 1, seatFree: false });
  assert.equal(flushed.length, 1);
  assert.equal(flushed[0].level, 3);
  events.settle(flushed);
  events.commit(cursor);
  assert.equal(cursor.external.offset, Buffer.byteLength(content));
  events.stop();
});

test('watch merges local action first, then running-card lines, then batched external work', () => {
  const root = fixtureRoot('delegate-external-merge-test-');
  const runDir = writeRun(root);
  const source = writeSource(root, ['op: #7 owner answered the decision', 'op: #9 new card']);
  writeFileSync(join(root, 'running.txt'), '#7\n', 'utf8');

  const output = runWatch(root, [
    '--run', runDir,
    '--cursor', join(root, 'cursor.json'),
    '--external', `node ${source}`,
    '--running-cards', join(root, 'running.txt'),
    '--once', '--linger-sec', '1',
  ]);

  const local = output.indexOf('task-a');
  const touching = output.indexOf('EXT1  op: #7 owner answered the decision');
  const batched = output.indexOf('EXT3  op: #9 new card');
  assert.ok(local >= 0, 'the local actionable event prints');
  assert.ok(touching > local, 'running-work external work follows local work');
  assert.ok(batched > touching, 'new external work is batched after it');
});

test('a failing external source notices and restarts without blocking local events', () => {
  const root = fixtureRoot('delegate-external-failure-test-');
  const runDir = writeRun(root);
  const failing = join(root, 'failing.mjs');
  writeFileSync(failing, 'process.exit(3);\n', 'utf8');

  const output = runWatch(root, [
    '--run', runDir,
    '--cursor', join(root, 'cursor.json'),
    '--external', `node ${failing}`,
    '--once', '--linger-sec', '2',
  ]);

  assert.match(output, /task-a/);
  assert.match(output, new RegExp(`external source exited \\(exit 3\\); restarting in 1s \\(attempt 1/${EXTERNAL_RESTART_LIMIT}\\)`));
});

test('a file source resumes from the cursor offset instead of replaying settled lines', () => {
  const root = fixtureRoot('delegate-external-file-test-');
  const inbox = join(root, 'inbox.log');
  const cursorPath = join(root, 'cursor.json');
  const first = 'op: #1 first event\nop: #2 second event\n';
  writeFileSync(inbox, first, 'utf8');

  const firstOutput = runWatch(root, ['--cursor', cursorPath, '--external', `file:${inbox}`, '--once', '--linger-sec', '1']);
  assert.match(firstOutput, /#1 first event/);
  assert.match(firstOutput, /#2 second event/);
  const cursor = JSON.parse(readFileSync(cursorPath, 'utf8'));
  assert.equal(cursor.external.path, resolve(inbox));
  assert.equal(cursor.external.offset, Buffer.byteLength(first));

  appendFileSync(inbox, 'op: #3 third event\n', 'utf8');
  const secondOutput = runWatch(root, ['--cursor', cursorPath, '--external', `file:${inbox}`, '--once', '--linger-sec', '1']);
  assert.match(secondOutput, /#3 third event/);
  assert.doesNotMatch(secondOutput, /#1 first event/, 'settled lines are not replayed');
});

// A mode-000 file stats fine but cannot be opened, so existence is not
// readability: the failure streak must stay bounded and the exhausted state
// must survive until a read actually succeeds (review r2 finding 1).
test('an existing but unreadable file source retries boundedly, then stays silent until a read succeeds', {
  skip: process.platform === 'win32' ? 'file permissions do not deny reads on Windows' : false,
}, () => {
  const root = fixtureRoot('delegate-external-unreadable-test-');
  const inbox = join(root, 'inbox.log');
  writeFileSync(inbox, 'op: #4 hidden event\n', 'utf8');
  chmodSync(inbox, 0o000);
  let now = 0;
  const notices = [];
  const events = createExternalEvents({
    spec: { kind: 'file', path: resolve(inbox) },
    now: () => now,
  });
  // 120 polls, one fake second apart: enough for every backoff step and a long
  // silent tail after the bound.
  for (let step = 0; step < 120; step += 1) {
    now += 1_000;
    for (const notice of events.poll().notices) notices.push(notice.text);
  }
  chmodSync(inbox, 0o644);

  const retries = notices.filter((text) => /retrying in/.test(text));
  assert.deepEqual(
    retries.map((text) => /retrying in (\S+) \(attempt (\d+)\/5\)/.exec(text).slice(1)),
    [['1s', '1'], ['2s', '2'], ['4s', '3'], ['8s', '4'], ['16s', '5']],
  );
  assert.equal(notices.length, 6, 'five bounded retries and one stop notice');
  assert.match(notices[5], /stopped after 5 attempts .*; local events continue/);
  assert.equal(notices.filter((text) => /available again/.test(text)).length, 0, 'existence alone never clears exhaustion');

  // Only a successful open/read resumes, and the buffered line is delivered.
  now += 60_000;
  const recovered = events.poll();
  assert.equal(recovered.notices.length, 1);
  assert.match(recovered.notices[0].text, /is available again; resuming/);
  const flushed = events.flushAll();
  assert.equal(flushed.length, 1);
  assert.equal(flushed[0].text, 'op: #4 hidden event');
  events.stop();
});

test('watch keeps local events while an unreadable file source stays bounded', {
  skip: process.platform === 'win32' ? 'file permissions do not deny reads on Windows' : false,
}, () => {
  const root = fixtureRoot('delegate-external-unreadable-watch-test-');
  const runDir = writeRun(root);
  const inbox = join(root, 'inbox.log');
  writeFileSync(inbox, 'op: #4 hidden event\n', 'utf8');
  chmodSync(inbox, 0o000);

  const output = runWatch(root, [
    '--run', runDir,
    '--cursor', join(root, 'cursor.json'),
    '--external', `file:${inbox}`,
    '--once', '--linger-sec', '2', '--json',
  ]);
  chmodSync(inbox, 0o644);

  const entries = output.trim().split('\n').filter(Boolean).map((line) => JSON.parse(line));
  assert.ok(entries.some((entry) => entry.taskId === 'task-a'), 'the local event still prints');
  const notices = entries.filter((entry) => entry.kind === 'external_notice');
  // Two seconds hold one retry (at 1s) at most: never one notice per poll.
  assert.ok(notices.length <= 2, `bounded retry notices, got ${notices.length}: ${notices.map((entry) => entry.text).join(' | ')}`);
  assert.ok(notices.every((entry) => /retrying in/.test(entry.text)));
});

test('a truncated or replaced file persists the lower offset so a restart loses no line and repeats none', () => {
  const root = fixtureRoot('delegate-external-truncate-test-');
  const inbox = join(root, 'inbox.log');
  const original = Array.from({ length: 20 }, (_, i) => `op: #${i + 1} original event line with enough padding to grow past 1KB\n`).join('');
  assert.ok(Buffer.byteLength(original) > 1000);
  writeFileSync(inbox, original, 'utf8');
  const cursor = {};

  const first = createExternalEvents({ spec: { kind: 'file', path: resolve(inbox) }, now: () => 1_000 });
  first.poll();
  const initial = first.flushAll();
  assert.equal(initial.length, 20);
  first.settle(initial);
  assert.equal(first.commit(cursor), true);
  assert.equal(cursor.external.offset, Buffer.byteLength(original));

  // Truncate in place to a single short line (28 bytes < 1000+).
  const afterTruncate = 'op: #100 after truncate line\n';
  writeFileSync(inbox, afterTruncate, 'utf8');
  const polled = first.poll();
  assert.ok(polled.notices.some((notice) => /truncated/.test(notice.text)), 'truncation is noticed');
  const truncatedBatch = first.flushAll();
  assert.deepEqual(truncatedBatch.map((entry) => entry.text), ['op: #100 after truncate line']);
  first.settle(truncatedBatch);
  assert.equal(first.commit(cursor), true, 'lower offset must be persisted');
  assert.equal(cursor.external.offset, Buffer.byteLength(afterTruncate), 'cursor drops to the new end offset');
  first.stop();

  // Append 19 new lines and restart from the persisted cursor offset.
  const appended = Array.from({ length: 19 }, (_, i) => `op: #${101 + i} post-truncate event line number ${101 + i} padded\n`).join('');
  appendFileSync(inbox, appended, 'utf8');
  const second = createExternalEvents({
    spec: { kind: 'file', path: resolve(inbox) },
    startOffset: cursor.external.offset,
    startFileId: cursor.external.fileId ?? null,
    now: () => 2_000,
  });
  second.poll();
  const afterRestart = second.flushAll();
  assert.equal(afterRestart.length, 19, 'all 19 appended lines arrive with none lost and #100 not repeated');
  assert.equal(afterRestart[0].text, 'op: #101 post-truncate event line number 101 padded');
  assert.equal(afterRestart[18].text, 'op: #119 post-truncate event line number 119 padded');
  second.settle(afterRestart);
  second.commit(cursor);
  second.stop();

  // Atomic rename with a new file that is larger than the previous offset.
  const replacementPath = join(root, 'inbox.replacement.log');
  const replacement = `${'op: #200 replaced file line with padding so size exceeds old offset\n'.repeat(30)}`;
  assert.ok(Buffer.byteLength(replacement) > cursor.external.offset);
  writeFileSync(replacementPath, replacement, 'utf8');
  renameSync(replacementPath, inbox);
  const third = createExternalEvents({
    spec: { kind: 'file', path: resolve(inbox) },
    startOffset: cursor.external.offset,
    startFileId: cursor.external.fileId ?? null,
    now: () => 3_000,
  });
  const replacedPolled = third.poll();
  assert.ok(replacedPolled.notices.some((notice) => /replaced/.test(notice.text)), 'replacement is noticed');
  const replacedBatch = third.flushAll();
  assert.equal(replacedBatch.length, 30, 'all lines from the replaced file are delivered from byte 0');
  third.settle(replacedBatch);
  assert.equal(third.commit(cursor), true);
  assert.equal(cursor.external.offset, Buffer.byteLength(replacement));
  third.stop();
});
