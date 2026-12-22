// `startAfter`: a task waits in the queue for an earlier task's READY report.
//
// The gate is a decision over persisted state: the task list names the wait,
// the manifest holds the named task's end, and the report is a file beside its
// brief. No daemon and no relay are involved, so a real short-lived child
// process is enough to prove that a launch happened - or did not.

import assert from 'node:assert/strict';
import { once } from 'node:events';
import { mkdirSync, mkdtempSync, readFileSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';

import { runPaths } from '../scripts/supervisor-core.mjs';
import { isActionableEvent } from '../scripts/supervisor-events.mjs';
import { validateSpec } from '../scripts/supervisor-spec.mjs';
import { describeQueuedTask } from '../scripts/supervisor-views.mjs';
import { createWorkerContext } from '../scripts/supervisor-worker/context.mjs';
import { createLauncher } from '../scripts/supervisor-worker/launcher.mjs';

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
  Object.assign(ctx, createLauncher(ctx));
  // The launcher's neighbours are owned by other modules in a real worker;
  // this test proves the gate, not stream observation or run completion.
  ctx.observeTimeline = () => {};
  ctx.checkRunCompletion = () => {};
  return ctx;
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
    ['completed', 'not_ready'],
  ];
  for (const [status, expected] of ends) {
    const { root, runDir } = makeRun([]);
    const writer = specTask('writer', root);
    const review = specTask('review', root, { startAfter: 'writer' });
    writeFileSync(runPaths(runDir).tasks, JSON.stringify({ tasks: [writer, review] }));
    const ctx = makeWorker(runDir);
    if (expected === 'not_ready') writeReport(writer, 'DONE');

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

test('two reviewers may name the same writer and both start after it', async () => {
  const { root, runDir } = makeRun([]);
  const writer = specTask('writer', root);
  const first = specTask('review-a', root, { startAfter: 'writer' });
  const second = specTask('review-b', root, { startAfter: 'writer' });
  writeFileSync(runPaths(runDir).tasks, JSON.stringify({ tasks: [writer, first, second] }));
  const ctx = makeWorker(runDir, { 'max-concurrency': '3' });
  writeReport(writer, 'READY');

  ctx.transition(ctx.taskMap.get('writer'), 'completed', { attempt: 1 });
  ctx.launchAvailable();

  assert.ok(ctx.children.has('review-a'));
  assert.ok(ctx.children.has('review-b'));
  await Promise.all([once(ctx.children.get('review-a'), 'exit'), once(ctx.children.get('review-b'), 'exit')]);
});

test('the wait survives a supervisor restart and shows as waits for', () => {
  const { root, runDir } = makeRun([]);
  const writer = specTask('writer', root);
  const review = specTask('review', root, { startAfter: 'writer' });
  writeFileSync(runPaths(runDir).tasks, JSON.stringify({ tasks: [writer, review] }));

  const first = makeWorker(runDir, { 'max-concurrency': '1' });
  first.transition(first.taskMap.get('writer'), 'running', { pid: process.pid, attempt: 1 });
  first.launchAvailable();
  assert.equal(first.children.has('review'), false);
  const description = describeQueuedTask(first.manifest, 'review');
  assert.equal(description.reason, 'start_after');
  assert.match(description.reasonText, /waits for writer/);
  assert.equal(description.stalled, false, 'a designed wait is no queued stall');

  // A restart rebuilds the worker from the persisted task list; the gate is
  // still there and releases on the next READY end.
  const second = makeWorker(runDir, { 'max-concurrency': '1' });
  assert.equal(second.manifest.tasks.review.status, 'queued');
  second.transition(second.taskMap.get('writer'), 'running', { pid: process.pid, attempt: 1 });
  second.launchAvailable();
  assert.equal(second.children.has('review'), false);
  writeReport(writer, 'READY');
  second.transition(second.taskMap.get('writer'), 'completed', { attempt: 1 });
  second.launchAvailable();
  assert.ok(second.children.has('review'));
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

  // The accepted shapes: two reviewers on one writer, and a delta naming a
  // task that already lives in the run.
  assert.equal(validateSpec(spec(base('writer'), base('r1', { startAfter: 'writer' }), base('r2', { startAfter: 'writer' }))).length, 3);
  assert.equal(validateSpec(spec(base('review', { startAfter: 'writer' })), { writer: { id: 'writer' } }).length, 1);
});
