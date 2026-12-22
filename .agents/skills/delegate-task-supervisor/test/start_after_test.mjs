// `startAfter`: a task waits in the queue for an earlier task's READY report.
//
// The gate is a decision over persisted state: the task list names the wait,
// the manifest holds the named task's end, and the report is a file beside its
// brief. No daemon and no relay are involved, so a real short-lived child
// process is enough to prove that a launch happened - or did not.

import assert from 'node:assert/strict';
import { once } from 'node:events';
import { mkdirSync, mkdtempSync, readFileSync, utimesSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';

import { runPaths } from '../scripts/supervisor-core.mjs';
import { isActionableEvent } from '../scripts/supervisor-events.mjs';
import { validateSpec } from '../scripts/supervisor-spec.mjs';
import { describeQueuedTask } from '../scripts/supervisor-views.mjs';
import { createWorkerContext } from '../scripts/supervisor-worker/context.mjs';
import { createLauncher } from '../scripts/supervisor-worker/launcher.mjs';
import { createRequestHandler } from '../scripts/supervisor-worker/requests.mjs';

function makeRun(tasks) {
  const root = mkdtempSync(join(tmpdir(), 'delegate-start-after-'));
  const runDir = join(root, 'run');
  mkdirSync(runPaths(runDir).requests, { recursive: true });
  writeFileSync(runPaths(runDir).tasks, JSON.stringify({ version: 'delegate-task-spec.v1', tasks }));
  writeFileSync(runPaths(runDir).manifest, JSON.stringify({ version: 'delegate-supervisor.v1', seq: 0, tasks: {} }));
  return { root, runDir };
}

// One task with a brief folder of its own, so its report path is unambiguous.
function specTask(id, root, extra = {}) {
  const briefDir = join(root, id);
  mkdirSync(briefDir, { recursive: true });
  const briefPath = join(briefDir, 'BRIEF.md');
  writeFileSync(briefPath, `${id}\n`);
  return {
    id,
    implementer: 'opencode',
    workspace: root,
    command: process.execPath,
    args: ['-e', 'process.exit(0)'],
    briefPath,
    ...extra,
  };
}

function makeWorker(runDir, options = {}) {
  const ctx = createWorkerContext({ run: runDir, 'max-concurrency': '2', ...options });
  Object.assign(ctx, createLauncher(ctx), createRequestHandler(ctx));
  // The launcher's neighbours are owned by other modules in a real worker;
  // this test proves the gate, not stream observation or run completion.
  ctx.observeTimeline = () => {};
  ctx.checkRunCompletion = () => {};
  return ctx;
}

function request(ctx, name, payload) {
  writeFileSync(join(ctx.paths.requests, `${name}.req.json`), JSON.stringify(payload));
  ctx.processPendingRequests();
  return JSON.parse(readFileSync(join(ctx.paths.requests, `${name}.ack.json`), 'utf8'));
}

function journalEvents(runDir) {
  const path = runPaths(runDir).journal;
  try {
    return readFileSync(path, 'utf8').split(/\r?\n/).filter(Boolean).map((line) => JSON.parse(line));
  } catch {
    return [];
  }
}

function writeReport(task, firstLine) {
  writeFileSync(join(task.briefPath, '..', 'REPORT.md'), `${firstLine}\nbody\n`);
}

test('a reviewer starts only after the writer completed with a READY report', async () => {
  const { root, runDir } = makeRun([]);
  const writer = specTask('writer', root);
  const review = specTask('review', root, { startAfter: 'writer' });
  writeFileSync(runPaths(runDir).tasks, JSON.stringify({ tasks: [writer, review] }));
  const ctx = makeWorker(runDir);
  writeReport(writer, 'READY');

  ctx.transition(ctx.taskMap.get('writer'), 'completed', { attempt: 1 });
  ctx.launchAvailable();

  assert.ok(ctx.children.has('review'), 'the reviewer takes a seat after READY');
  assert.equal(ctx.manifest.tasks.review.status, 'running');
  await once(ctx.children.get('review'), 'exit');
});

test('an unmet start after starts nothing and journals one actionable event', async () => {
  const ends = [
    ['failed', 'failed'],
    ['cancelled', 'cancelled'],
    ['blocked', 'blocked'],
    ['completed', 'no_report'],
    ['completed', 'not_ready', 'DONE'],
    ['completed', 'not_ready', '\nREADY'],
  ];
  for (const [status, expected, report] of ends) {
    const { root, runDir } = makeRun([]);
    const writer = specTask('writer', root);
    const review = specTask('review', root, { startAfter: 'writer' });
    writeFileSync(runPaths(runDir).tasks, JSON.stringify({ tasks: [writer, review] }));
    const ctx = makeWorker(runDir);
    if (report != null) writeReport(writer, report);

    ctx.transition(ctx.taskMap.get('writer'), status, { attempt: 1 });
    ctx.launchAvailable();
    // A second settlement-shaped call must not repeat the event.
    ctx.launchAvailable();

    assert.equal(ctx.children.has('review'), false, `${expected}: the reviewer never starts`);
    assert.equal(ctx.manifest.tasks.review.status, 'queued', `${expected}: it stays queued`);
    const unmet = journalEvents(runDir).filter((event) => event.kind === 'start_after_unmet');
    assert.equal(unmet.length, 1, `${expected}: exactly one event`);
    assert.equal(unmet[0].reason, expected);
    assert.equal(isActionableEvent(unmet[0]), true, `${expected}: the coordinator is woken`);
  }
});

test('a continued writer cannot release a waiter with its old READY', async () => {
  const { root, runDir } = makeRun([]);
  const writer = specTask('writer', root);
  const review = specTask('review', root, { startAfter: 'writer' });
  writeFileSync(runPaths(runDir).tasks, JSON.stringify({ tasks: [writer, review] }));
  const ctx = makeWorker(runDir);
  const named = ctx.taskMap.get('writer');
  const report = join(root, 'writer', 'REPORT.md');
  named.args.push('--', '--brief-file', writer.briefPath);
  const old = new Date('2020-01-01T00:00:00Z');
  writeReport(writer, 'READY');
  utimesSync(report, old, old);
  assert.equal(request(ctx, 'cancel', { type: 'cancel', taskIds: ['writer'] }).ok, true);
  assert.equal(journalEvents(runDir).at(-1).reason, 'aborted');
  const resume = { type: 'continue', taskId: 'writer', briefPath: writer.briefPath };
  assert.equal(request(ctx, 'continue-2', resume).ok, true);
  await once(ctx.children.get('writer'), 'exit');
  assert.equal(ctx.manifest.tasks.writer.status, 'completed');
  assert.equal(ctx.children.has('review'), false);
  assert.equal(journalEvents(runDir).at(-1).reason, 'stale_report');

  named.args[1] = `require('node:fs').writeFileSync(${JSON.stringify(report)}, 'READY\\n')`;
  assert.equal(request(ctx, 'continue-3', resume).ok, true);
  await once(ctx.children.get('writer'), 'exit');
  await once(ctx.children.get('review'), 'exit');
  ctx.launchAvailable();
  assert.equal(journalEvents(runDir).filter((event) => event.taskId === 'review' && event.to === 'running').length, 1);
});

test('two eligible reviewers share one seat and use the normal stall policy', async () => {
  const { root, runDir } = makeRun([]);
  const writer = specTask('writer', root);
  const first = specTask('review-a', root, { startAfter: 'writer' });
  const second = specTask('review-b', root, { startAfter: 'writer' });
  writeFileSync(runPaths(runDir).tasks, JSON.stringify({ tasks: [writer, first, second] }));
  const ctx = makeWorker(runDir, { 'max-concurrency': '1' });
  writeReport(writer, 'READY');
  const finishedAt = new Date().toISOString();
  ctx.transition(ctx.taskMap.get('writer'), 'completed', { attempt: 1, finishedAt });
  ctx.launchAvailable();

  assert.ok(ctx.children.has('review-a'));
  const launched = once(ctx.children.get('review-a'), 'exit');
  assert.equal(ctx.children.has('review-b'), false);
  assert.equal(describeQueuedTask(ctx.manifest, 'review-b').reason, 'awaiting_slot');
  const idle = { ...ctx.manifest, active: 0, tasks: { ...ctx.manifest.tasks, 'review-a': { status: 'completed' } } };
  const readyAt = Date.parse(finishedAt);
  assert.equal(describeQueuedTask(idle, 'review-b', readyAt).stalled, false);
  const overdue = describeQueuedTask(idle, 'review-b', readyAt + ctx.manifest.queuedStallMs);
  assert.equal(overdue.reason, 'launch_pending');
  assert.equal(overdue.stalled, true);
  await launched;
  await once(ctx.children.get('review-b'), 'exit');
  ctx.launchAvailable();
  assert.equal(journalEvents(runDir).filter((event) => event.taskId === 'review-b' && event.to === 'running').length, 1);
});

test('takeover between READY and launch preserves the queue and a waiter cancellation', async () => {
  const { root, runDir } = makeRun([]);
  const writer = specTask('writer', root);
  const review = specTask('review', root, { startAfter: 'writer' });
  const dropped = specTask('dropped', root, { startAfter: 'writer' });
  writeFileSync(runPaths(runDir).tasks, JSON.stringify({ tasks: [writer, review, dropped] }));

  const first = makeWorker(runDir, { 'max-concurrency': '1' });
  first.transition(first.taskMap.get('writer'), 'running', { pid: process.pid, attempt: 1 });
  first.launchAvailable();
  assert.equal(first.children.has('review'), false);
  const description = describeQueuedTask(first.manifest, 'review');
  assert.equal(description.reason, 'start_after');
  assert.match(description.reasonText, /waits for writer/);
  assert.equal(description.stalled, false, 'a designed wait is no queued stall');

  assert.equal(request(first, 'cancel', { type: 'cancel', taskIds: ['dropped'] }).ok, true);
  writeReport(writer, 'READY');
  first.transition(first.taskMap.get('writer'), 'completed', { finishedAt: new Date().toISOString() });
  first.active = 0;
  first.manifest.handover = { at: new Date().toISOString(), fromPid: process.pid };
  first.persist();

  const second = makeWorker(runDir, { 'max-concurrency': '1', 'take-over': true });
  second.launchAvailable();
  assert.ok(second.children.has('review'));
  await once(second.children.get('review'), 'exit');
  second.launchAvailable();
  const launched = journalEvents(runDir).filter((event) => event.to === 'running').map((event) => event.taskId);
  assert.deepEqual(launched, ['writer', 'review']);
  assert.equal(second.manifest.tasks.dropped.status, 'aborted');
});

test('start and enqueue refuse an unknown id, a circle, and a task that waits', () => {
  const { root } = makeRun([]);
  const base = (id, extra = {}) => ({
    id,
    implementer: 'opencode',
    workspace: root,
    command: 'node',
    args: [],
    ...extra,
  });
  const spec = (...tasks) => ({ tasks });
  // The spec owner reports a refusal through `fail`, which writes and exits:
  // hold the exit to turn it back into a catchable test failure.
  const refusal = (run) => {
    const exit = process.exit;
    const write = process.stderr.write;
    let message = '';
    process.exit = (code) => { throw new Error(`exit ${code}`); };
    process.stderr.write = (chunk) => { message += chunk; return true; };
    try {
      run();
    } catch {
      // The refusal is the expected outcome; its message was captured above.
    } finally {
      process.exit = exit;
      process.stderr.write = write;
    }
    return message;
  };

  assert.match(refusal(() => validateSpec(spec(base('writer'), base('review', { startAfter: 'ghost' })))), /unknown task ghost/);
  assert.match(refusal(() => validateSpec(spec(base('self', { startAfter: 'self' })))), /circle/);
  assert.match(
    refusal(() => validateSpec(spec(base('a', { startAfter: 'b' }), base('b', { startAfter: 'a' })))),
    /circle/,
  );
  assert.match(
    refusal(() => validateSpec(spec(base('writer'), base('review', { startAfter: 'writer' }), base('second', { startAfter: 'review' })))),
    /itself waits/,
  );

  const review = (id) => base(id, { startAfter: 'writer' });
  assert.match(refusal(() => validateSpec(spec(base('writer'), review('a'), review('b'), review('c')))), /more than two/);
  // A task joining a live run owns its own workspace, or that check refuses first.
  assert.match(refusal(() => validateSpec(spec({ ...review('c'), workspace: makeRun([]).root }), {
    writer: base('writer'), a: review('a'), b: review('b'),
  })), /more than two/);

  // The accepted shapes: two reviewers on one writer, and a delta naming a
  // task that already lives in the run.
  assert.equal(validateSpec(spec(base('writer'), base('r1', { startAfter: 'writer' }), base('r2', { startAfter: 'writer' }))).length, 3);
  assert.equal(validateSpec(spec(base('review', { startAfter: 'writer' })), { writer: { id: 'writer' } }).length, 1);
});
