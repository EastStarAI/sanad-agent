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
function makeWorker(runDir) {
  const ctx = createWorkerContext({ run: runDir, 'max-concurrency': '1' });
  Object.assign(ctx, createFollower(ctx));
  Object.assign(ctx, createRequestHandler(ctx));
  return ctx;
}

function sendHandover(ctx, paths) {
  writeFileSync(join(paths.requests, 'req-1.req.json'), JSON.stringify({ id: 'req-1', type: 'handover' }));
  ctx.processPendingRequests();
  return JSON.parse(readFileSync(join(paths.requests, 'req-1.ack.json'), 'utf8'));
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
  assert.equal(ctx.manifest.tasks.turn.follow.confirmed, true);
  assert.equal(ctx.manifest.tasks.turn.follow.turnBaseline.finalAnswers, 0);
  assert.equal(ctx.manifest.tasks.turn.attempts, undefined, 'no second attempt entry is invented');
  assert.equal(ctx.manifest.tasks.next.status, 'queued');
  assert.equal(ctx.settled.size, 0);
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
