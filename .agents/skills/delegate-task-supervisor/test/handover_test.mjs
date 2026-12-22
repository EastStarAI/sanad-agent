// The handover control request and the take-over restore, without a runtime.
//
// Both halves are decisions over state the test can write directly: the request
// handler refuses a relay (its turn is its child) or a Sanad task that has no
// session id yet, and the worker context restores a handed-over run instead of
// rebuilding it. The end-to-end scenario lives in incident_regression_test.mjs.

import assert from 'node:assert/strict';
import { mkdirSync, mkdtempSync, readFileSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';

import { runPaths } from '../scripts/supervisor-core.mjs';
import { createWorkerContext } from '../scripts/supervisor-worker/context.mjs';
import { createFollower } from '../scripts/supervisor-worker/follower.mjs';
import { createLauncher } from '../scripts/supervisor-worker/launcher.mjs';
import { createRequestHandler } from '../scripts/supervisor-worker/requests.mjs';

const task = (id, implementer = 'sanad') => ({
  id,
  implementer,
  workspace: '/tmp',
  command: process.execPath,
  args: ['run', '--brief-file', '/tmp/brief.md', '--events'],
});

function makeRun(tasks, manifest = null) {
  const runDir = mkdtempSync(join(tmpdir(), 'delegate-handover-test-'));
  const paths = runPaths(runDir);
  mkdirSync(paths.requests, { recursive: true });
  writeFileSync(paths.tasks, JSON.stringify({ version: 'delegate-task-spec.v1', tasks }));
  const { journal, ...record } = manifest ?? { version: 'delegate-supervisor.v1', seq: 0, tasks: {} };
  writeFileSync(paths.manifest, JSON.stringify(record));
  if (journal) writeFileSync(paths.journal, journal.map((event) => `${JSON.stringify(event)}\n`).join(''));
  return { runDir, paths };
}

// One composed worker: the context plus the owners the handover request reads.
function makeWorker(runDir, options = {}) {
  const ctx = createWorkerContext({ run: runDir, 'max-concurrency': '1', ...options });
  Object.assign(ctx, createFollower(ctx));
  Object.assign(ctx, createRequestHandler(ctx));
  return ctx;
}

function sendHandover(ctx, paths) {
  writeFileSync(join(paths.requests, 'req-1.req.json'), JSON.stringify({ id: 'req-1', type: 'handover' }));
  ctx.processPendingRequests();
  return JSON.parse(readFileSync(join(paths.requests, 'req-1.ack.json'), 'utf8'));
}

// A handover that succeeds exits the worker: keep the test process alive, let
// the deferred signal run, and restore the exit before the test returns.
async function finishHandover(ctx, paths) {
  const exit = process.exit;
  process.exit = () => {};
  try {
    const ack = sendHandover(ctx, paths);
    await new Promise((resolve) => setImmediate(resolve));
    return ack;
  } finally {
    process.exit = exit;
  }
}

test('handover refuses a relay child and names the task and pid without signalling it', () => {
  const { runDir, paths } = makeRun([task('relay', 'opencode')]);
  const ctx = makeWorker(runDir);
  let signalled = null;
  ctx.children.set('relay', { pid: 4242, kill: (signal) => { signalled = signal; } });
  ctx.transition(ctx.taskMap.get('relay'), 'running', { pid: 4242, pgid: null });

  const ack = sendHandover(ctx, paths);

  assert.equal(ack.ok, false);
  assert.match(ack.error, /relay task relay \(pid 4242\)/);
  assert.equal(signalled, null, 'the relay child is never signalled');
  assert.equal(ctx.manifest.handover, undefined);
});

test('handover refuses a Sanad task whose session id is not recorded yet', () => {
  const { runDir, paths } = makeRun([task('turn')]);
  const ctx = makeWorker(runDir);
  ctx.children.set('turn', { pid: 4343 });
  ctx.transition(ctx.taskMap.get('turn'), 'running', { pid: 4343, pgid: null });

  const ack = sendHandover(ctx, paths);

  assert.equal(ack.ok, false);
  assert.match(ack.error, /task turn has no recorded session id yet/);
});

test('a take-over restores the run record instead of rebuilding it', () => {
  const startedAt = '2026-12-22T09:00:00.000Z';
  const { runDir } = makeRun([task('turn'), task('next')], {
    version: 'delegate-supervisor.v1',
    runDir: 'ignored',
    supervisorPid: 999_999,
    status: 'running',
    closed: false,
    seq: 4,
    startedAt,
    maxConcurrency: 3,
    queueSeq: 7,
    handover: { at: '2026-12-22T09:30:00.000Z', fromPid: 999_999 },
    tasks: {
      turn: {
        id: 'turn',
        status: 'following',
        pid: 12345,
        attempt: 2,
        startedAt: '2026-12-22T09:10:00.000Z',
        sessionId: 'ses_1',
        follow: { active: true, confirmed: true, turnBaseline: { finalAnswers: 0 } },
      },
      next: { id: 'next', status: 'queued', queuedAt: startedAt, queuedSeq: 6 },
    },
    journal: [
      { seq: 5, taskId: 'turn', attempt: 2, from: 'running', to: 'following', at: startedAt },
    ],
  });

  const ctx = createWorkerContext({ run: runDir, 'max-concurrency': '3', 'take-over': true });

  assert.equal(ctx.seq, 5, 'the sequence continues from the journal, never from zero');
  assert.equal(ctx.manifest.seq, 5);
  assert.equal(ctx.manifest.handover, null);
  assert.equal(ctx.manifest.supervisorPid, process.pid);
  assert.equal(ctx.manifest.startedAt, startedAt, 'the run keeps its own start time');
  assert.equal(ctx.queueSeq, 7);
  assert.equal(ctx.maxConcurrency, 3);
  assert.equal(ctx.manifest.tasks.turn.status, 'following');
  assert.equal(ctx.manifest.tasks.turn.pid, null, 'a followed task keeps no live pid');
  assert.equal(ctx.manifest.tasks.turn.follow.confirmed, true);
  assert.equal(ctx.manifest.tasks.turn.follow.turnBaseline.finalAnswers, 0);
  assert.equal(ctx.manifest.tasks.turn.attempts, undefined, 'no second attempt entry is invented');
  assert.equal(ctx.manifest.tasks.next.status, 'queued');
  assert.equal(ctx.settled.size, 0);
});

test('a restored running task with a live follow is following and launches nothing', () => {
  const startedAt = '2026-12-22T09:00:00.000Z';
  const { runDir } = makeRun([task('turn')], {
    version: 'delegate-supervisor.v1',
    supervisorPid: 999_999,
    status: 'running',
    closed: false,
    seq: 2,
    startedAt,
    handover: { at: '2026-12-22T09:30:00.000Z', fromPid: 999_999 },
    tasks: {
      turn: {
        id: 'turn',
        status: 'running',
        pid: 12345,
        attempt: 1,
        sessionId: 'ses_1',
        follow: { active: true, confirmed: true, turnBaseline: { finalAnswers: 0 } },
      },
    },
    journal: [{ seq: 1, taskId: 'turn', attempt: 1, from: 'queued', to: 'running', at: startedAt }],
  });
  const ctx = createWorkerContext({ run: runDir, 'max-concurrency': '1', 'take-over': true });
  Object.assign(ctx, createLauncher(ctx));

  ctx.launchAvailable();

  assert.equal(ctx.manifest.tasks.turn.status, 'following');
  assert.equal(ctx.children.size, 0, 'the followed task is never launched a second time');
});

test('a take-over adopts a terminal journal record the manifest lost', () => {
  const { runDir } = makeRun([task('turn')], {
    version: 'delegate-supervisor.v1',
    supervisorPid: 999_999,
    status: 'running',
    seq: 3,
    handover: { at: '2026-12-22T09:30:00.000Z', fromPid: 999_999 },
    tasks: {
      turn: { id: 'turn', status: 'following', attempt: 2, sessionId: 'ses_1', follow: { active: true } },
    },
    journal: [
      {
        seq: 4,
        taskId: 'turn',
        attempt: 2,
        from: 'following',
        to: 'completed',
        at: '2026-12-22T09:31:00.000Z',
        finishedAt: '2026-12-22T09:31:00.000Z',
        follow: { active: false },
      },
    ],
  });

  const ctx = createWorkerContext({ run: runDir, 'max-concurrency': '3', 'take-over': true });

  assert.equal(ctx.seq, 4);
  assert.equal(ctx.settled.has('turn'), true, 'the recorded attempt is settled once');
  assert.equal(ctx.manifest.tasks.turn.status, 'completed');
  assert.equal(ctx.manifest.tasks.turn.follow.active, false);
});

test('handover refuses a task whose cancellation is still in flight', () => {
  const { runDir, paths } = makeRun([task('turn')]);
  const ctx = makeWorker(runDir);
  ctx.children.set('turn', { pid: 4444 });
  ctx.transition(ctx.taskMap.get('turn'), 'running', { pid: 4444, pgid: null, sessionId: 'ses_1' });
  ctx.manifest.tasks.turn.cancellationRequested = true;

  const ack = sendHandover(ctx, paths);

  assert.equal(ack.ok, false);
  assert.match(ack.error, /task turn is still being cancelled/);
  assert.equal(ctx.manifest.handover, undefined);
});

test('a take-over keeps a task added after start, from add or enqueue --spec', () => {
  const { runDir, paths } = makeRun([task('a')]);
  const ctx = makeWorker(runDir);
  ctx.maxConcurrency = 1;
  ctx.active = 1;
  writeFileSync(join(paths.requests, 'req-add.req.json'), JSON.stringify({
    id: 'req-add', type: 'add', tasks: [task('added')],
  }));
  writeFileSync(join(paths.requests, 'req-enq.req.json'), JSON.stringify({
    id: 'req-enq', type: 'enqueue', spec: true, tasks: [task('specadded')],
  }));
  ctx.processPendingRequests();

  ctx.manifest.handover = { at: '2026-12-22T09:30:00.000Z', fromPid: process.pid };
  ctx.persist();
  const next = createWorkerContext({ run: runDir, 'max-concurrency': '1', 'take-over': true });

  assert.deepEqual(Object.keys(next.manifest.tasks).sort(), ['a', 'added', 'specadded']);
  assert.equal(next.manifest.tasks.added.status, 'held');
  assert.equal(next.manifest.tasks.specadded.status, 'queued');
});

// The follower polls asynchronously (resumeFollow is fire and forget): run the
// probe to its end without a real wait.
async function drainFollow(ctx, id) {
  ctx.resumeFollow(ctx.taskMap.get(id));
  for (let tick = 0; tick < 100 && ctx.followInFlight.has(id); tick += 1) {
    await new Promise((resolve) => setImmediate(resolve));
  }
  assert.equal(ctx.followInFlight.has(id), false, `the follow ${id} probe finished`);
}

test('a handed-over follow reads the ended turn instead of failing it, and an unreadable one is lost', async (t) => {
  const follow = (extra) => ({ active: true, confirmed: false, handover: true, lastLive: 'live', lostAfterPolls: 1, unreadableGraceMs: 1, ...extra });
  const { runDir } = makeRun([task('read'), task('gone')], {
    version: 'delegate-supervisor.v1',
    supervisorPid: 999_999,
    status: 'running',
    seq: 2,
    handover: { at: '2026-12-22T09:30:00.000Z', fromPid: 999_999 },
    tasks: {
      read: { id: 'read', status: 'running', attempt: 1, sessionId: 'ses_1', follow: follow() },
      gone: { id: 'gone', status: 'running', attempt: 1, sessionId: 'ses_2', follow: follow({ firstFailureAt: '2020-01-01T00:00:00.000Z' }) },
    },
  });
  const ctx = makeWorker(runDir, { 'take-over': true });
  // A follow that does not settle leaves its timer behind: never hang the run.
  t.after(() => ['read', 'gone'].forEach((id) => ctx.stopFollow(id)));
  ctx.sessionShowInvocation = () => ({ command: process.execPath, args: ['-e', '0'] });
  ctx.runAuxiliaryCommand = async (invocation, entry) => (entry.id === 'read'
    ? { ok: true, stdout: JSON.stringify({ status: 'idle', summary: { final_answers: 1, user_messages: 1 } }) }
    : { ok: false, stdout: JSON.stringify({ error_code: 'session_not_found' }), stderr: 'session not found' });

  await drainFollow(ctx, 'read');
  await drainFollow(ctx, 'gone');

  assert.equal(ctx.manifest.tasks.read.status, 'completed', 'the durable reply is the outcome, not a failure');
  assert.equal(ctx.manifest.tasks.gone.status, 'follow_lost', 'a session that cannot be read is lost, never failed');
});

test('handover publishes the follow state and the handover mark in one manifest write', async () => {
  const { runDir, paths } = makeRun([task('turn')]);
  const ctx = makeWorker(runDir);
  ctx.children.set('turn', { pid: 4545 });
  ctx.transition(ctx.taskMap.get('turn'), 'running', { pid: 4545, pgid: null, sessionId: 'ses_1' });
  let writes = 0;
  const persist = ctx.persist;
  ctx.persist = (...args) => { writes += 1; return persist(...args); };

  const ack = await finishHandover(ctx, paths);

  assert.equal(ack.ok, true);
  assert.equal(writes, 1, 'the handover mark and the follow are written together');
  const manifest = JSON.parse(readFileSync(paths.manifest, 'utf8'));
  assert.equal(manifest.handover.fromPid, process.pid);
  assert.equal(manifest.tasks.turn.follow.active, true);
});

test('a second handover carries a followed task and stops its polling', async () => {
  const { runDir, paths } = makeRun([task('turn')], {
    version: 'delegate-supervisor.v1',
    supervisorPid: 999_999,
    status: 'running',
    seq: 2,
    handover: { at: '2026-12-22T09:30:00.000Z', fromPid: 999_999 },
    tasks: {
      turn: { id: 'turn', status: 'following', attempt: 1, sessionId: 'ses_1', follow: { active: true, confirmed: true, turnBaseline: { finalAnswers: 0 } } },
    },
  });
  const ctx = makeWorker(runDir, { 'take-over': true });
  const timer = setTimeout(() => {}, 60_000);
  // Unref'd: a handover that fails to stop it must fail the assertion, not hang
  // the test process for a minute.
  timer.unref();
  ctx.followTimers.set('turn', timer);

  const ack = await finishHandover(ctx, paths);

  assert.deepEqual(ack.tasks, ['turn'], 'the followed task is carried by the next handover');
  assert.equal(ctx.followTimers.has('turn'), false, 'its polling is stopped before the handover');
  const manifest = JSON.parse(readFileSync(paths.manifest, 'utf8'));
  assert.equal(manifest.tasks.turn.follow.confirmed, true, 'an existing follow keeps its baseline');
});

test('a probe that fails after the handover leaves the handed-over record untouched', async (t) => {
  const { runDir, paths } = makeRun([task('turn')], {
    version: 'delegate-supervisor.v1',
    supervisorPid: 999_999,
    status: 'running',
    seq: 2,
    handover: { at: '2026-12-22T09:30:00.000Z', fromPid: 999_999 },
    tasks: {
      turn: {
        id: 'turn',
        status: 'following',
        attempt: 1,
        startedAt: '2026-12-22T09:10:00.000Z',
        sessionId: 'ses_1',
        follow: {
          active: true, confirmed: true, turnBaseline: { finalAnswers: 0 },
          lostAfterPolls: 1, unreadableGraceMs: 1, firstFailureAt: '2020-01-01T00:00:00.000Z',
        },
      },
    },
  });
  const ctx = makeWorker(runDir, { 'take-over': true });
  t.after(() => ctx.stopFollow('turn'));
  ctx.sessionShowInvocation = () => ({ command: process.execPath, args: ['-e', '0'] });
  let rejectProbe = null;
  ctx.runAuxiliaryCommand = () => new Promise((_, reject) => { rejectProbe = reject; });
  ctx.resumeFollow(ctx.taskMap.get('turn'));
  for (let tick = 0; tick < 100 && !rejectProbe; tick += 1) {
    await new Promise((resolve) => setImmediate(resolve));
  }
  assert.ok(rejectProbe, 'the follow probe is in flight');
  await finishHandover(ctx, paths);
  rejectProbe(new Error('probe exploded'));
  for (let tick = 0; tick < 5; tick += 1) await new Promise((resolve) => setImmediate(resolve));

  const manifest = JSON.parse(readFileSync(paths.manifest, 'utf8'));
  assert.equal(manifest.tasks.turn.status, 'following', 'the late failure never settles the task');
  assert.equal(manifest.tasks.turn.follow.unreadablePolls ?? 0, 0);
});
