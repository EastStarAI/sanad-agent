// The one watch command: machine-local config, grouped output, hooks, idle alert.
//
// These tests drive the real CLI against fixture run directories and a
// temporary config root. They never read or write the live supervisor state
// under the owner's home, and a fake clock file compresses the quiet-minute and
// idle waits.

import assert from 'node:assert/strict';
import { execFileSync, spawn, spawnSync } from 'node:child_process';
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

function createFixture(name) {
  const root = realpathSync(mkdtempSync(join(tmpdir(), name)));
  const config = join(root, 'config');
  const configDir = join(config, 'delegate-task-supervisor');
  mkdirSync(configDir, { recursive: true });
  const clockFile = join(root, 'clock.txt');
  writeFileSync(clockFile, `${BASE_NOW_MS}\n`, 'utf8');
  const env = { ...process.env, XDG_CONFIG_HOME: config, APPDATA: config, [CLOCK_ENV]: clockFile };
  return {
    root,
    config,
    configDir,
    clockFile,
    env,
    now() {
      return Number(readFileSync(clockFile, 'utf8').trim());
    },
    advance(ms) {
      const temporary = `${clockFile}.tmp`;
      writeFileSync(temporary, `${this.now() + ms}\n`, 'utf8');
      // Atomic like the production fixtures: a reader never sees a truncated file.
      execFileSync('mv', [temporary, clockFile]);
      return this.now();
    },
    writeConfig(value) {
      writeFileSync(join(configDir, 'watch.json'), JSON.stringify(value), 'utf8');
    },
    cleanup() {
      rmSync(root, { recursive: true, force: true });
    },
  };
}

function runSupervisor(args, env, { allowFail = false } = {}) {
  const result = spawnSync(process.execPath, [SUPERVISOR, ...args], {
    encoding: 'utf8',
    env,
    timeout: 30_000,
  });
  if (!allowFail && result.status !== 0) {
    throw new Error(`supervisor ${args.join(' ')} exited ${result.status}: ${result.stderr}`);
  }
  return result;
}

function startSupervisor(args, env) {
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
  const closed = new Promise((resolvePromise) => {
    child.on('close', (status, signal) => resolvePromise({ status, signal, stdout, stderr }));
  });
  return { child, closed, out: () => stdout, err: () => stderr };
}

async function stop(handle) {
  if (handle.child.exitCode === null && handle.child.signalCode === null) handle.child.kill('SIGTERM');
  return handle.closed;
}

async function waitFor(predicate, message, timeoutMs = 8_000) {
  const deadline = Date.now() + timeoutMs;
  while (Date.now() < deadline) {
    if (await predicate()) return;
    await new Promise((resolvePromise) => setTimeout(resolvePromise, 25));
  }
  throw new Error(`timed out waiting for ${typeof message === 'function' ? message() : message}`);
}

// A run directory the older running supervisor could have written: manifest,
// journal, and task spec, with no new field required.
function writeRun(root, {
  name = 'run',
  tasks = { 'task-a': { id: 'task-a', status: 'running' } },
  events = [],
  active = 1,
  max = 1,
  specTasks = [],
} = {}) {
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
    tasks: Object.fromEntries(Object.entries(tasks).map(([id, task]) => [id, {
      implementer: 'sanad',
      workspace: root,
      briefPath: join(runDir, `${id}-brief.md`),
      resultPath: join(runDir, `${id}.result.json`),
      startedAt: new Date(BASE_NOW_MS - 60_000).toISOString(),
      finishedAt: new Date(BASE_NOW_MS).toISOString(),
      attempt: 1,
      ...task,
      id,
    }])),
  }), 'utf8');
  writeFileSync(join(runDir, 'tasks.json'), JSON.stringify({ version: 'delegate-task-spec.v1', tasks: specTasks }), 'utf8');
  writeFileSync(join(runDir, 'events.jsonl'), events.map((event) => JSON.stringify(event)).join('\n') + (events.length ? '\n' : ''), 'utf8');
  return runDir;
}

function transition(runDir, seq, taskId, from, to, extra = {}) {
  return {
    seq,
    taskId,
    implementer: 'sanad',
    workspace: runDir,
    from,
    to,
    at: new Date(BASE_NOW_MS + seq * 1_000).toISOString(),
    ...extra,
  };
}

function appendEvent(runDir, { seq, taskId, from, to, atMs, extra = {} }) {
  const event = { ...transition(runDir, seq, taskId, from, to, extra), at: new Date(atMs).toISOString() };
  appendFileSync(join(runDir, 'events.jsonl'), `${JSON.stringify(event)}\n`, 'utf8');
}

function setTaskStatus(runDir, taskId, status) {
  const path = join(runDir, 'manifest.json');
  const manifest = JSON.parse(readFileSync(path, 'utf8'));
  manifest.tasks[taskId] = { ...manifest.tasks[taskId], status };
  writeFileSync(path, JSON.stringify(manifest), 'utf8');
}

function cursorSeqAt(cursorPath, runDir) {
  if (!existsSync(cursorPath)) return 0;
  return JSON.parse(readFileSync(cursorPath, 'utf8')).runs?.[runDir]?.seq ?? 0;
}

function closeWithin(handle, timeoutMs = 8_000) {
  return new Promise((resolvePromise, reject) => {
    const timer = setTimeout(() => reject(new Error(
      `watch did not exit within ${timeoutMs}ms (out: ${handle.out()} err: ${handle.err()})`,
    )), timeoutMs);
    timer.unref();
    handle.closed.then((result) => {
      clearTimeout(timer);
      resolvePromise(result);
    });
  });
}

test('eight external comments in one batch are all printed in full and counted', () => {
  const fx = createFixture('delegate-watch-grouped-batch-');
  try {
    const runDir = writeRun(fx.root, { tasks: {}, active: 0 });
    const inbox = join(fx.root, 'inbox.log');
    const long = `op: #257 owner comment with detail ${'x'.repeat(1_200)}`;
    const comments = [
      'op: #250 first comment',
      'op: #251 second comment',
      'op: #252 third comment',
      'op: #253 fourth comment',
      'op: #254 fifth comment',
      'op: #255 sixth comment',
      'op: #256 seventh comment',
      long,
    ];
    writeFileSync(inbox, `${comments.join('\n')}\n`, 'utf8');
    fx.writeConfig({
      version: 'delegate-watch-config.v1',
      run: runDir,
      cursor: join(runDir, 'coordinator.cursor'),
      external: [`file:${inbox}`],
    });

    const result = runSupervisor(['watch', '--once', '--linger-sec', '1'], fx.env);
    assert.match(result.stdout, /^EVENTS 8\b/m, `header counts every comment:\n${result.stdout}`);
    for (const comment of comments) {
      assert.ok(result.stdout.includes(comment), `comment is complete: ${comment.slice(0, 60)}`);
    }
    const header = result.stdout.split('\n').find((line) => line.startsWith('EVENTS 8'));
    for (const card of ['#250', '#257']) assert.ok(header.includes(card), `header names ${card}: ${header}`);
  } finally {
    fx.cleanup();
  }
});

test('an event held in the timeout cycle is printed and never reported as a timeout', () => {
  const fx = createFixture('delegate-watch-timeout-race-');
  try {
    const runDir = writeRun(fx.root, {
      events: [transition(fx.root, 1, 'task-a', 'running', 'completed')],
      active: 1,
      max: 1,
    });
    const inbox = join(fx.root, 'inbox.log');
    writeFileSync(inbox, 'op: #900 new card while the seat is busy\n', 'utf8');

    const result = runSupervisor([
      'watch', '--run', runDir,
      '--cursor', join(fx.root, 'cursor.json'),
      '--external', `file:${inbox}`,
      '--once', '--timeout-sec', '0.3',
    ], fx.env, { allowFail: true });
    assert.equal(result.status, 0, `printed event is not a timeout (stderr: ${result.stderr})`);
    assert.match(result.stdout, /#900 new card while the seat is busy/);
    assert.doesNotMatch(result.stderr, /watch timed out/);
  } finally {
    fx.cleanup();
  }
});

test('a finished review prints its verdict, every blocking line, and its report path', () => {
  const fx = createFixture('delegate-watch-review-');
  try {
    const outDir = join(fx.root, 'review-778');
    mkdirSync(outDir, { recursive: true });
    const blocking = 'Blocks the merge - agent/lib/evolution/db/runtime/background_tool_task_repository.dart:303,333: terminal transitions and task deletion leave checkpoints behind.';
    const second = 'Blocks the merge - agent/lib/engine/runtime/tool_background_registry.dart:407: list Cancel only looks in memory.';
    const report = join(outDir, 'review.md');
    writeFileSync(report, [
      'CHANGES REQUIRED',
      'The move is consistent with the old raw delete.',
      blocking,
      second,
      'After the merge - add the missing fixture.',
      'Offline: analyzer clean; 31/31 tests.',
    ].join('\n'), 'utf8');
    const runDir = writeRun(fx.root, {
      tasks: { 'review-778': { id: 'review-778', status: 'completed', briefPath: join(outDir, 'brief.md') } },
      events: [transition(fx.root, 1, 'review-778', 'running', 'completed')],
      specTasks: [{ id: 'review-778', args: ['run', '--brief-file', join(outDir, 'brief.md'), '--out-dir', outDir] }],
    });
    fx.writeConfig({ version: 'delegate-watch-config.v1', run: runDir, cursor: join(runDir, 'coordinator.cursor') });

    const result = runSupervisor(['watch', '--once', '--linger-sec', '1'], fx.env);
    assert.match(result.stdout, /^EVENTS 1\b/m);
    assert.match(result.stdout, /VERDICT {2}CHANGES REQUIRED/);
    assert.ok(result.stdout.includes(blocking), 'the first blocking line is complete');
    assert.ok(result.stdout.includes(second), 'the second blocking line is complete');
    assert.ok(result.stdout.includes(`REPORT  ${report}`), `the report path is named:\n${result.stdout}`);
    assert.doesNotMatch(result.stdout, /After the merge/, 'non-blocking lines stay out of the blocking list');
  } finally {
    fx.cleanup();
  }
});

test('the idle alert prints once and again only when the work answer changes', async () => {
  const fx = createFixture('delegate-watch-idle-');
  let handle;
  try {
    const runDir = writeRun(fx.root, { tasks: {}, active: 0 });
    const answerFile = join(fx.root, 'answer.txt');
    const workScript = join(fx.root, 'work.mjs');
    writeFileSync(answerFile, 'CARD 900 ready to start\n', 'utf8');
    writeFileSync(workScript, `
      import { readFileSync } from 'node:fs';
      process.stdout.write(readFileSync(${JSON.stringify(answerFile)}, 'utf8'));
    `, 'utf8');
    fx.writeConfig({
      version: 'delegate-watch-config.v1',
      run: runDir,
      cursor: join(runDir, 'coordinator.cursor'),
      idleMin: 30,
      work: `${JSON.stringify(process.execPath)} ${JSON.stringify(workScript)}`,
    });

    handle = startSupervisor(['watch'], fx.env);
    await new Promise((resolvePromise) => setTimeout(resolvePromise, 500));
    fx.advance(31 * 60_000);
    await waitFor(() => handle.out().includes('CARD 900 ready to start'), () => `the first idle alert (out: ${handle.out()} err: ${handle.err()})`);
    assert.equal((handle.out().match(/CARD 900 ready to start/g) ?? []).length, 1);

    fx.advance(5 * 60_000);
    await new Promise((resolvePromise) => setTimeout(resolvePromise, 1_200));
    assert.equal((handle.out().match(/CARD 900 ready to start/g) ?? []).length, 1, 'an unchanged answer never repeats');

    writeFileSync(answerFile, 'CARD 901 ready to start\n', 'utf8');
    fx.advance(60_000);
    await waitFor(() => handle.out().includes('CARD 901 ready to start'), 'the changed idle answer');
  } finally {
    if (handle) await stop(handle);
    fx.cleanup();
  }
});

test('a repeatedly failing health hook becomes one event, not a repeated one', async () => {
  const fx = createFixture('delegate-watch-health-');
  let handle;
  try {
    const runDir = writeRun(fx.root, { tasks: {}, active: 0 });
    const callsFile = join(fx.root, 'calls.txt');
    fx.writeConfig({
      version: 'delegate-watch-config.v1',
      run: runDir,
      cursor: join(runDir, 'coordinator.cursor'),
      // One generic command hook: it records each call and keeps failing.
      health: `echo call >> ${JSON.stringify(callsFile)}; echo "watcher: failed tunnel"; exit 1`,
    });

    handle = startSupervisor(['watch'], fx.env);
    // Let the watcher read the base clock before the first jump, so the jump is
    // activity-free elapsed time instead of its starting point.
    await new Promise((resolvePromise) => setTimeout(resolvePromise, 500));
    for (let call = 1; call <= 3; call += 1) {
      fx.advance(61_000);
      await waitFor(
        () => existsSync(callsFile) && (readFileSync(callsFile, 'utf8').match(/call/g) ?? []).length >= call,
        `health call ${call}`,
      );
    }
    await waitFor(() => handle.out().includes('HEALTH'), 'the health event');
    assert.equal((handle.out().match(/HEALTH/g) ?? []).length, 1);
    assert.match(handle.out(), /3/);

    fx.advance(61_000);
    await new Promise((resolvePromise) => setTimeout(resolvePromise, 1_000));
    assert.equal((handle.out().match(/HEALTH/g) ?? []).length, 1, 'an unchanged failure never repeats');
  } finally {
    if (handle) await stop(handle);
    fx.cleanup();
  }
});

test('explicit options win over the config, and the seat supplies the default run', async () => {
  const fx = createFixture('delegate-watch-config-');
  try {
    const { loadWatchSettings } = await import(join(SKILL, 'scripts', 'supervisor-watch-config.mjs'));
    const seatRun = join(fx.root, 'seat-run');
    mkdirSync(seatRun, { recursive: true });
    writeFileSync(join(fx.configDir, 'supervisor-seat.json'), JSON.stringify({
      version: 'delegate-supervisor-seat.v1',
      pid: process.pid,
      runDir: seatRun,
    }), 'utf8');
    fx.writeConfig({
      version: 'delegate-watch-config.v1',
      cursor: join(fx.root, 'config.cursor'),
      external: ['file:/config/inbox.log'],
      idleMin: 30,
    });

    const fromConfigAndSeat = loadWatchSettings({ configDir: fx.config, options: { runs: [], externals: [], sizeCaps: [] } });
    assert.deepEqual(fromConfigAndSeat.runDirs, [seatRun]);
    assert.equal(fromConfigAndSeat.cursor, join(fx.root, 'config.cursor'));
    assert.deepEqual(fromConfigAndSeat.external, ['file:/config/inbox.log']);
    assert.equal(fromConfigAndSeat.idleMs, 30 * 60_000);
    assert.equal(fromConfigAndSeat.gatherMs, 0, 'gatherSec defaults to zero');

    fx.writeConfig({ version: 'delegate-watch-config.v1', cursor: join(fx.root, 'config.cursor'), gatherSec: 120 });
    const gathered = loadWatchSettings({ configDir: fx.config, options: { runs: [seatRun], sizeCaps: [] } });
    assert.equal(gathered.gatherMs, 120_000);

    const explicit = loadWatchSettings({
      configDir: fx.config,
      options: {
        runs: [join(fx.root, 'explicit-run')],
        cursor: join(fx.root, 'explicit.cursor'),
        externals: ['file:/explicit/inbox.log'],
        'idle-min': '5',
        sizeCaps: [],
      },
    });
    assert.deepEqual(explicit.runDirs, [join(fx.root, 'explicit-run')]);
    assert.equal(explicit.cursor, join(fx.root, 'explicit.cursor'));
    assert.deepEqual(explicit.external, ['file:/explicit/inbox.log']);
    assert.equal(explicit.idleMs, 5 * 60_000);
  } finally {
    fx.cleanup();
  }
});

test('guard takes its cursor from the same config', () => {
  const fx = createFixture('delegate-watch-guard-');
  try {
    const cursor = join(fx.root, 'coordinator.cursor');
    fx.writeConfig({ version: 'delegate-watch-config.v1', cursor });

    // No fake clock here: the guard's absence loop reads the real clock.
    const env = { ...fx.env };
    delete env[CLOCK_ENV];
    const result = runSupervisor(['guard', '--absent-sec', '0.2', '--interval-sec', '0.05'], env);
    assert.match(result.stdout, /GUARD {2}no watch for this coordinator/);
  } finally {
    fx.cleanup();
  }
});

test('external owner comments do not reset the idle clock', async () => {
  const fx = createFixture('delegate-watch-idle-external-');
  let handle;
  try {
    const runDir = writeRun(fx.root, { tasks: {}, active: 0 });
    const inbox = join(fx.root, 'inbox.log');
    writeFileSync(inbox, '', 'utf8');
    fx.writeConfig({
      version: 'delegate-watch-config.v1',
      run: runDir,
      cursor: join(fx.root, 'coordinator.cursor'),
      external: [`file:${inbox}`],
      idleMin: 30,
      work: 'echo "CARD 905 ready to start"',
    });

    handle = startSupervisor(['watch'], fx.env);
    await new Promise((resolvePromise) => setTimeout(resolvePromise, 400));

    fx.advance(10 * 60_000);
    appendFileSync(inbox, 'op: #42 owner comment at 10m\n', 'utf8');
    await waitFor(() => handle.out().includes('owner comment at 10m'), 'first owner comment');

    fx.advance(10 * 60_000);
    appendFileSync(inbox, 'op: #42 owner comment at 20m\n', 'utf8');
    await waitFor(() => handle.out().includes('owner comment at 20m'), 'second owner comment');

    // Only 11m since the last owner comment, but 31m since the last task event.
    fx.advance(11 * 60_000);
    await waitFor(
      () => handle.out().includes('CARD 905 ready to start'),
      () => `idle alert despite external comments (out: ${handle.out()} err: ${handle.err()})`,
    );
  } finally {
    if (handle) await stop(handle);
    fx.cleanup();
  }
});

test('health, work, and after hook state survive a restart keyed to the hook command', async () => {
  const fx = createFixture('delegate-watch-hook-persist-');
  let handle;
  try {
    const runDir = writeRun(fx.root, { tasks: {}, active: 0 });
    const cursorPath = join(fx.root, 'coordinator.cursor');
    const callsFile = join(fx.root, 'health-calls.txt');
    const healthCmd = `${JSON.stringify(process.execPath)} -e ${JSON.stringify(
      `const fs=require('fs'); fs.appendFileSync(${JSON.stringify(callsFile)},'c\\n');`
      + ` console.log('health broken'); process.exit(1);`,
    )}`;
    const workCallsFile = join(fx.root, 'work-calls.txt');
    const workAnswerFile = join(fx.root, 'work-answer.txt');
    writeFileSync(workAnswerFile, 'CARD 900 ready', 'utf8');
    const workCmd = `${JSON.stringify(process.execPath)} -e ${JSON.stringify(
      `const fs=require('fs'); fs.appendFileSync(${JSON.stringify(workCallsFile)},'w\\n');`
      + ` process.stdout.write(fs.readFileSync(${JSON.stringify(workAnswerFile)},'utf8'));`,
    )}`;
    const afterCmd = `${JSON.stringify(process.execPath)} -e ${JSON.stringify("console.log('after boom'); process.exit(2);")}`;
    const inbox = join(fx.root, 'inbox.log');
    writeFileSync(inbox, 'op: #1 first event\n', 'utf8');

    fx.writeConfig({
      version: 'delegate-watch-config.v1',
      run: runDir,
      cursor: cursorPath,
      external: [`file:${inbox}`],
      idleMin: 30,
      health: healthCmd,
      work: workCmd,
      after: afterCmd,
    });

    // Run 1: after fails once and prints; health fails 3 times and alerts; work prints once.
    handle = startSupervisor(['watch'], fx.env);
    await waitFor(() => handle.out().includes('!!! AFTER  after boom'), 'first after failure');
    for (let call = 1; call <= 3; call += 1) {
      fx.advance(61_000);
      await waitFor(
        () => existsSync(callsFile) && readFileSync(callsFile, 'utf8').trim().split('\n').length >= call,
        `health call ${call}`,
      );
    }
    await waitFor(() => handle.out().includes('HEALTH'), 'first health alert');
    fx.advance(31 * 60_000);
    await waitFor(() => handle.out().includes('CARD 900 ready'), 'first work alert');
    // Wait until the cursor durably records the flushed hook states.
    await waitFor(() => {
      if (!existsSync(cursorPath)) return false;
      const saved = JSON.parse(readFileSync(cursorPath, 'utf8'));
      return saved.hooks?.health?.alerted === true
        && saved.hooks?.work?.lastAnswer === 'CARD 900 ready'
        && saved.hooks?.after?.lastFailure === 'after boom';
    }, 'cursor persists hook states');
    await stop(handle);
    handle = null;

    // Run 2: restart with identical hooks. None of HEALTH, WORK, or AFTER may repeat.
    appendFileSync(inbox, 'op: #2 second event\n', 'utf8');
    handle = startSupervisor(['watch'], fx.env);
    await waitFor(() => handle.out().includes('op: #2 second event'), 'second event after restart');
    const prevHealthCalls = readFileSync(callsFile, 'utf8').trim().split('\n').length;
    const prevWorkCalls = readFileSync(workCallsFile, 'utf8').trim().split('\n').length;
    fx.advance(31 * 60_000);
    await waitFor(
      () => readFileSync(callsFile, 'utf8').trim().split('\n').length > prevHealthCalls
        && readFileSync(workCallsFile, 'utf8').trim().split('\n').length > prevWorkCalls,
      'health and work ran again after restart',
    );
    await new Promise((resolvePromise) => setTimeout(resolvePromise, 700));
    assert.doesNotMatch(handle.out(), /!!! AFTER/, 'unchanged after failure does not repeat across restart');
    assert.doesNotMatch(handle.out(), /HEALTH/, 'already-shown health alert does not repeat across restart');
    assert.doesNotMatch(handle.out(), /CARD 900 ready/, 'unchanged work answer does not repeat across restart');
    await stop(handle);
    handle = null;

    // Run 3: different hook commands ignore the old command's persisted state.
    const healthCalls2 = join(fx.root, 'health-calls-2.txt');
    fx.writeConfig({
      version: 'delegate-watch-config.v1',
      run: runDir,
      cursor: cursorPath,
      external: [`file:${inbox}`],
      idleMin: 30,
      health: `${JSON.stringify(process.execPath)} -e ${JSON.stringify(
        `require('fs').appendFileSync(${JSON.stringify(healthCalls2)},'c\\n'); console.log('new health broken'); process.exit(1);`,
      )}`,
      work: `${JSON.stringify(process.execPath)} -e ${JSON.stringify("process.stdout.write('CARD 900 ready')")}`,
      after: `${JSON.stringify(process.execPath)} -e ${JSON.stringify("console.log('after boom'); process.exit(3);")}`,
    });
    appendFileSync(inbox, 'op: #3 third event\n', 'utf8');
    handle = startSupervisor(['watch'], fx.env);
    await waitFor(() => handle.out().includes('!!! AFTER  after boom'), 'changed after command reports failure again');
    for (let call = 1; call <= 3; call += 1) {
      fx.advance(61_000);
      await waitFor(
        () => existsSync(healthCalls2) && readFileSync(healthCalls2, 'utf8').trim().split('\n').length >= call,
        `changed health call ${call}`,
      );
    }
    await waitFor(() => handle.out().includes('HEALTH'), 'changed health command alerts after 3 failures');
    fx.advance(31 * 60_000);
    await waitFor(() => handle.out().includes('CARD 900 ready'), 'changed work command prints its answer');
    await stop(handle);
    handle = null;
  } finally {
    if (handle) await stop(handle);
    fx.cleanup();
  }
});

test('missing-report fallback names REVIEW.md, and unknown/malformed watch config fail clearly in watch and guard', () => {
  const fx = createFixture('delegate-watch-config-errors-');
  try {
    const outDir = join(fx.root, 'no-report-task');
    mkdirSync(outDir, { recursive: true });
    const runDir = writeRun(fx.root, {
      tasks: { 'no-report': { id: 'no-report', status: 'completed', briefPath: join(outDir, 'brief.md') } },
      events: [transition(fx.root, 1, 'no-report', 'running', 'completed')],
      specTasks: [{ id: 'no-report', args: ['run', '--brief-file', join(outDir, 'brief.md'), '--out-dir', outDir] }],
    });
    fx.writeConfig({ version: 'delegate-watch-config.v1', run: runDir, cursor: join(runDir, 'coordinator.cursor') });
    const noReport = runSupervisor(['watch', '--once', '--linger-sec', '1'], fx.env);
    assert.match(noReport.stdout, /REPORT {2}none in .*\(review\.md, REPORT\.md, REVIEW\.md or finalMessage\)/);

    const env = { ...fx.env };
    delete env[CLOCK_ENV];

    // Unknown key.
    fx.writeConfig({ version: 'delegate-watch-config.v1', cursor: join(fx.root, 'c.json'), bogusKey: true });
    const watchUnknown = runSupervisor(['watch', '--once'], env, { allowFail: true });
    assert.notEqual(watchUnknown.status, 0);
    assert.match(watchUnknown.stderr, /unknown.*bogusKey/i);
    const guardUnknown = runSupervisor(['guard'], env, { allowFail: true });
    assert.notEqual(guardUnknown.status, 0);
    assert.match(guardUnknown.stderr, /unknown.*bogusKey/i);

    // gatherSec takes a finite JSON number from 0 to 3600 only.
    for (const bad of ['120', true, [120], -1, 3601]) {
      fx.writeConfig({ version: 'delegate-watch-config.v1', cursor: join(fx.root, 'c.json'), gatherSec: bad });
      const watchGather = runSupervisor(['watch', '--once'], env, { allowFail: true });
      assert.notEqual(watchGather.status, 0, `gatherSec ${JSON.stringify(bad)} is refused`);
      assert.match(watchGather.stderr, /gatherSec must be a number from 0 to 3600/);
    }
    fx.writeConfig({ version: 'delegate-watch-config.v1', cursor: join(fx.root, 'c.json'), gatherSec: 3600 });
    const watchBound = runSupervisor(['watch', '--once'], env, { allowFail: true });
    assert.doesNotMatch(watchBound.stderr, /gatherSec/);

    // Malformed JSON.
    writeFileSync(join(fx.configDir, 'watch.json'), '{not-json', 'utf8');
    const watchBad = runSupervisor(['watch', '--once'], env, { allowFail: true });
    assert.notEqual(watchBad.status, 0);
    assert.match(watchBad.stderr, /cannot read watch config/i);
    const guardBad = runSupervisor(['guard'], env, { allowFail: true });
    assert.notEqual(guardBad.status, 0);
    assert.match(guardBad.stderr, /cannot read watch config/i);
  } finally {
    fx.cleanup();
  }
});

test('a held task needs enqueue, while a scheduled retry is not stopped; owner comments share the reminder batch', () => {
  const fx = createFixture('delegate-watch-held-');
  try {
    const since = new Date(fx.now()).toISOString();
    const runDir = writeRun(fx.root, {
      tasks: {
        held: { status: 'held', stateSince: since },
        retry: { status: 'retrying', stateSince: since },
        backoff: { status: 'blocked', stateSince: since, nextRetryAt: new Date(fx.now() + 1_200_000).toISOString() },
        failed: { status: 'failed' },
        gated: { status: 'queued', startAfter: 'failed', queuedAt: new Date(fx.now() + 300_000).toISOString() },
      },
      events: [transition(fx.root, 1, 'failed', 'running', 'failed')],
      active: 2,
      max: 2,
    });
    const inbox = join(fx.root, 'inbox.log');
    writeFileSync(inbox, 'op: #474 owner comment\n');
    fx.writeConfig({ version: 'delegate-watch-config.v1', run: runDir, external: [`file:${inbox}`] });
    fx.advance(600_000);
    const result = runSupervisor(['watch', '--once'], fx.env);
    assert.match(result.stdout, /^EVENTS 3\b/m, result.stdout);
    assert.match(result.stdout, /owner comment[^]*held  STOPPED, needs you \(held, 10m 0s\)  enqueue, or cancel/, result.stdout);
    assert.match(result.stdout, /^now: STOPPED, needs you: held \(held, 10m 0s\), gated \(start_after_unmet: failed, 5m 0s\)  seats 2\/2 queued=0  running: retry \(10m 0s\), backoff \(10m 0s\)/m);
  } finally {
    fx.cleanup();
  }
});

test('a blocked task is kept out of running, reminded every 10 minutes across restarts, and stops on continue, cancel, or close', async () => {
  const fx = createFixture('delegate-watch-stopped-remind-');
  let handle;
  try {
    const blockedAt = new Date(BASE_NOW_MS).toISOString();
    const runDir = writeRun(fx.root, {
      tasks: {
        'task-work': { id: 'task-work', status: 'running', stateSince: blockedAt },
        'task-blocked': { id: 'task-blocked', status: 'blocked', cause: 'invalid_request', stateSince: blockedAt },
      },
      events: [transition(fx.root, 1, 'task-blocked', 'following', 'blocked', { cause: 'invalid_request', at: blockedAt })],
      active: 2,
      max: 3,
    });
    const cursorPath = join(runDir, 'coordinator.cursor');
    fx.writeConfig({ version: 'delegate-watch-config.v1', run: runDir, cursor: cursorPath });

    // Initial report: blocked event prints once without a duplicate reminder in
    // the same batch, and `now:` separates stopped tasks from running tasks.
    const first = runSupervisor(['watch', '--once'], fx.env);
    assert.equal(first.status, 0, first.stderr);
    assert.match(first.stdout, /following -> blocked \(invalid_request\)/);
    assert.doesNotMatch(first.stdout, /stopped_reminder|STOPPED, needs you: task-blocked \(invalid_request, 0s\).*continue, or cancel/);
    assert.match(first.stdout, /^now: STOPPED, needs you: task-blocked \(invalid_request, 0s\)  seats 1\/3 queued=0  running: task-work \(0s\)/m);

    // At 10 minutes: watch --once emits the reminder as its own event and exits 0.
    fx.advance(10 * 60_000);
    const remind = runSupervisor(['watch', '--once'], fx.env);
    assert.equal(remind.status, 0, remind.stderr);
    assert.match(remind.stdout, /^EVENTS 1  task-blocked$/m, remind.stdout);
    assert.match(remind.stdout, /task-blocked  STOPPED, needs you \(invalid_request, 10m 0s\)/, remind.stdout);
    assert.match(remind.stdout, /continue, or cancel and dispatch again/, remind.stdout);

    // Restart right after at 12m: does not repeat at once.
    fx.advance(2 * 60_000);
    handle = startSupervisor(['watch'], fx.env);
    await new Promise((resolvePromise) => setTimeout(resolvePromise, 800));
    assert.doesNotMatch(handle.out(), /STOPPED, needs you \(invalid_request/, 'restart does not repeat immediately');

    // At 20m: reminds again.
    fx.advance(8 * 60_000);
    await waitFor(
      () => handle.out().includes('20m 0s'),
      () => `second 10m reminder (out: ${handle.out()} err: ${handle.err()})`,
    );
    await stop(handle);
    handle = null;

    // Continued task (running, attempt 2) never reminds again.
    const updateManifest = (mutate) => {
      const manifestPath = join(runDir, 'manifest.json');
      const manifest = JSON.parse(readFileSync(manifestPath, 'utf8'));
      mutate(manifest);
      writeFileSync(manifestPath, JSON.stringify(manifest), 'utf8');
    };
    updateManifest((m) => {
      m.tasks['task-blocked'].status = 'running';
      m.tasks['task-blocked'].attempt = 2;
      m.tasks['task-blocked'].cause = null;
    });
    fx.advance(15 * 60_000);
    handle = startSupervisor(['watch'], fx.env);
    await new Promise((resolvePromise) => setTimeout(resolvePromise, 800));
    assert.equal(handle.out(), '', 'continued task stays quiet');
    assert.deepEqual(JSON.parse(readFileSync(cursorPath, 'utf8')).stopped, {}, 'continue prunes the cursor');
    await stop(handle);
    handle = null;

    // Cancelled task never reminds again.
    updateManifest((m) => {
      m.tasks['task-blocked'].status = 'cancelled';
      m.tasks['task-blocked'].cause = 'cancelled';
    });
    fx.advance(15 * 60_000);
    handle = startSupervisor(['watch'], fx.env);
    await new Promise((resolvePromise) => setTimeout(resolvePromise, 800));
    assert.equal(handle.out(), '', 'cancelled task stays quiet');
    await stop(handle);
    handle = null;

    // Closed run stops reminders even for a task left blocked.
    updateManifest((m) => {
      m.closed = true;
      m.tasks['task-blocked'].status = 'blocked';
      m.tasks['task-blocked'].cause = 'invalid_request';
      m.tasks['task-blocked'].attempt = 3;
      m.tasks['task-blocked'].stateSince = new Date(fx.now() - 20 * 60_000).toISOString();
    });
    handle = startSupervisor(['watch'], fx.env);
    await new Promise((resolvePromise) => setTimeout(resolvePromise, 800));
    assert.equal(handle.out(), '', 'closed run stays quiet');
    await stop(handle);
    handle = null;

    const cursor = JSON.parse(readFileSync(cursorPath, 'utf8'));
    const staleKey = `${runDir}|task-blocked|blocked|3|${new Date(fx.now() - 20 * 60_000).toISOString()}`;
    for (const [status, closed] of [['running', true], ['completed', false]]) {
      updateManifest((m) => { m.status = status; m.closed = closed; });
      writeFileSync(cursorPath, JSON.stringify({ ...cursor, stopped: { [staleKey]: fx.now() - 600_000 } }));
      const finished = runSupervisor(['watch', '--once', '--timeout-sec', '1'], fx.env, { allowFail: true });
      assert.equal(finished.status, closed ? 4 : 0, finished.stderr);
      assert.equal(finished.stdout, '', 'an old blocked task never reminds after close or completion');
      assert.deepEqual(JSON.parse(readFileSync(cursorPath, 'utf8')).stopped, {}, 'close or completion prunes the cursor');
    }
  } finally {
    if (handle) await stop(handle);
    fx.cleanup();
  }
});

test('gatherSec waits from the first task event and prints 0 s and +40 s events once at +120', async () => {
  const fx = createFixture('delegate-watch-gather-window-');
  let handle;
  try {
    const runDir = writeRun(fx.root, {
      tasks: {
        'task-a': { status: 'running' },
        'task-b': { status: 'running' },
        'task-c': { status: 'running' },
      },
      active: 3,
      max: 3,
    });
    const cursorPath = join(runDir, 'coordinator.cursor');
    fx.writeConfig({ version: 'delegate-watch-config.v1', run: runDir, cursor: cursorPath, gatherSec: 120 });

    // --timeout-sec is real and short: it must not cut the wait short.
    handle = startSupervisor(['watch', '--once', '--timeout-sec', '0.3'], fx.env);
    appendEvent(runDir, { seq: 1, taskId: 'task-a', from: 'running', to: 'completed', atMs: BASE_NOW_MS });
    setTaskStatus(runDir, 'task-a', 'completed');
    await new Promise((resolvePromise) => setTimeout(resolvePromise, 700));
    assert.equal(handle.out(), '', 'the event at +0 s is not printed yet');

    fx.advance(40_000);
    appendEvent(runDir, { seq: 2, taskId: 'task-b', from: 'running', to: 'completed', atMs: BASE_NOW_MS + 40_000 });
    setTaskStatus(runDir, 'task-b', 'completed');
    await new Promise((resolvePromise) => setTimeout(resolvePromise, 700));
    assert.equal(handle.out(), '', 'the +40 s event joins the same window');
    assert.equal(handle.child.exitCode, null, 'the watch is still waiting');

    fx.advance(80_000);
    const closed = await closeWithin(handle);
    handle = null;
    assert.equal(closed.status, 0, closed.stderr);
    assert.doesNotMatch(closed.stderr, /watch timed out/);
    assert.equal((closed.stdout.match(/^EVENTS /gm) ?? []).length, 1, closed.stdout);
    assert.match(closed.stdout, /^EVENTS 2 {2}task-a task-b$/m, closed.stdout);
    assert.match(closed.stdout, /task-a {2}running -> completed/);
    assert.match(closed.stdout, /task-b {2}running -> completed/);
    assert.equal((closed.stdout.match(/^now: /gm) ?? []).length, 1);
    assert.equal(cursorSeqAt(cursorPath, runDir), 2);
  } finally {
    if (handle) await stop(handle);
    fx.cleanup();
  }
});

test('a level-3 comment with full seats and a task event in the same moment prints once, immediately', async () => {
  const fx = createFixture('delegate-watch-gather-board-');
  let handle;
  try {
    const runDir = writeRun(fx.root, {
      tasks: { 'task-a': { status: 'running' }, 'task-b': { status: 'running' } },
      active: 2,
      max: 2,
    });
    const inbox = join(fx.root, 'inbox.log');
    writeFileSync(inbox, '', 'utf8');
    const runningCards = join(fx.root, 'running-cards.txt');
    // Card 123 is not running, so the comment is D49 level 3 and the seats are full.
    writeFileSync(runningCards, '999\n', 'utf8');
    const afterLog = join(fx.root, 'after.log');
    const afterScript = join(fx.root, 'after.mjs');
    writeFileSync(afterScript, `import { appendFileSync } from 'node:fs';\nappendFileSync(${JSON.stringify(afterLog)}, 'after\\n');\n`, 'utf8');
    const cursorPath = join(runDir, 'coordinator.cursor');
    fx.writeConfig({
      version: 'delegate-watch-config.v1',
      run: runDir,
      cursor: cursorPath,
      external: [`file:${inbox}`],
      runningCards,
      gatherSec: 120,
      after: `${JSON.stringify(process.execPath)} ${JSON.stringify(afterScript)}`,
    });

    handle = startSupervisor(['watch', '--once'], fx.env);
    appendEvent(runDir, { seq: 1, taskId: 'task-a', from: 'running', to: 'completed', atMs: BASE_NOW_MS });
    setTaskStatus(runDir, 'task-a', 'completed');
    await new Promise((resolvePromise) => setTimeout(resolvePromise, 700));
    assert.equal(handle.out(), '', 'the task event waits in the journal');

    appendFileSync(inbox, 'op: #123 owner asked for a change\n', 'utf8');
    appendEvent(runDir, { seq: 2, taskId: 'task-b', from: 'running', to: 'progress_stall', atMs: BASE_NOW_MS + 5_000, extra: { kind: 'progress_stall' } });
    const closed = await closeWithin(handle);
    handle = null;
    assert.equal(closed.status, 0, closed.stderr);
    assert.equal((closed.stdout.match(/^EVENTS /gm) ?? []).length, 1, closed.stdout);
    assert.match(closed.stdout, /owner asked for a change/);
    assert.match(closed.stdout, /task-a {2}running -> completed/);
    assert.match(closed.stdout, /task-b {2}running -> progress_stall/);
    assert.equal((closed.stdout.match(/^now: /gm) ?? []).length, 1);
    assert.equal(readFileSync(afterLog, 'utf8').trim().split('\n').length, 1, 'after runs once for the one print');
    assert.ok(cursorSeqAt(cursorPath, runDir) === 2, 'both task events are handled in that print');
  } finally {
    if (handle) await stop(handle);
    fx.cleanup();
  }
});

test('the last task ending closes the wait at once', async () => {
  const fx = createFixture('delegate-watch-gather-last-');
  let handle;
  try {
    const runDir = writeRun(fx.root, {
      tasks: { 'task-a': { status: 'running' }, 'task-b': { status: 'running' } },
      active: 2,
      max: 2,
    });
    const cursorPath = join(runDir, 'coordinator.cursor');
    fx.writeConfig({ version: 'delegate-watch-config.v1', run: runDir, cursor: cursorPath, gatherSec: 120 });

    handle = startSupervisor(['watch', '--once'], fx.env);
    appendEvent(runDir, { seq: 1, taskId: 'task-a', from: 'running', to: 'completed', atMs: BASE_NOW_MS });
    setTaskStatus(runDir, 'task-a', 'completed');
    await new Promise((resolvePromise) => setTimeout(resolvePromise, 700));
    assert.equal(handle.out(), '', 'the first event waits while task-b is still live');

    appendEvent(runDir, { seq: 2, taskId: 'task-b', from: 'running', to: 'completed', atMs: BASE_NOW_MS + 40_000 });
    setTaskStatus(runDir, 'task-b', 'completed');
    const closed = await closeWithin(handle, 4_000);
    handle = null;
    assert.equal(closed.status, 0, closed.stderr);
    assert.match(closed.stdout, /^EVENTS 2 {2}task-a task-b$/m, closed.stdout);
    assert.equal((closed.stdout.match(/^now: /gm) ?? []).length, 1);
  } finally {
    if (handle) await stop(handle);
    fx.cleanup();
  }
});

test('gatherSec does not extend an armed five-second linger', async () => {
  const fx = createFixture('delegate-watch-gather-linger-');
  let handle;
  try {
    const runDir = writeRun(fx.root, {
      tasks: {
        'task-a': { status: 'completed' },
        'task-b': { status: 'running' },
        'task-c': { status: 'running' },
      },
      active: 2,
      max: 3,
    });
    appendEvent(runDir, { seq: 1, taskId: 'task-a', from: 'running', to: 'completed', atMs: BASE_NOW_MS - 120_000 });
    fx.writeConfig({ version: 'delegate-watch-config.v1', run: runDir, gatherSec: 120 });

    handle = startSupervisor(['watch', '--once', '--linger-sec', '5'], fx.env);
    await waitFor(() => /^now: /m.test(handle.out()), 'the initial batch to print');
    fx.advance(1_000);
    appendEvent(runDir, { seq: 2, taskId: 'task-b', from: 'running', to: 'completed', atMs: BASE_NOW_MS + 1_000 });
    setTaskStatus(runDir, 'task-b', 'completed');
    await new Promise((resolvePromise) => setTimeout(resolvePromise, 700));
    assert.doesNotMatch(handle.out(), /task-b {2}running -> completed/);
    assert.equal(handle.child.exitCode, null);

    fx.advance(4_000);
    const closed = await closeWithin(handle, 3_000);
    handle = null;
    assert.equal(closed.status, 0, closed.stderr);
    assert.deepEqual(closed.stdout.match(/^EVENTS .*$/gm), ['EVENTS 1  task-a', 'EVENTS 1  task-b']);
    assert.match(closed.stdout, /task-b {2}running -> completed/);
  } finally {
    if (handle) await stop(handle);
    fx.cleanup();
  }
});

test('a signal while waiting loses nothing and the next watch prints the event once', async () => {
  const fx = createFixture('delegate-watch-gather-signal-');
  let handle;
  try {
    const runDir = writeRun(fx.root, {
      tasks: { 'task-a': { status: 'running' }, 'task-b': { status: 'running' } },
      active: 2,
      max: 2,
    });
    const cursorPath = join(runDir, 'coordinator.cursor');
    fx.writeConfig({ version: 'delegate-watch-config.v1', run: runDir, cursor: cursorPath, gatherSec: 120 });

    handle = startSupervisor(['watch', '--once'], fx.env);
    appendEvent(runDir, { seq: 1, taskId: 'task-a', from: 'running', to: 'completed', atMs: BASE_NOW_MS });
    setTaskStatus(runDir, 'task-a', 'completed');
    await new Promise((resolvePromise) => setTimeout(resolvePromise, 700));
    assert.equal(handle.out(), '', 'nothing was printed while waiting');
    assert.equal(handle.child.exitCode, null, 'the watch is waiting');

    handle.child.kill('SIGTERM');
    await handle.closed;
    handle = null;
    assert.equal(cursorSeqAt(cursorPath, runDir), 0, 'nothing was read or marked while waiting');

    fx.advance(122_000);
    const replay = runSupervisor(['watch', '--once'], fx.env);
    assert.equal(replay.status, 0, replay.stderr);
    assert.equal((replay.stdout.match(/task-a {2}running -> completed/g) ?? []).length, 1, 'the event prints once');
    assert.equal(cursorSeqAt(cursorPath, runDir), 1);
  } finally {
    if (handle) await stop(handle);
    fx.cleanup();
  }
});

test('a reminder cancelled during the wait is not printed', async () => {
  const fx = createFixture('delegate-watch-gather-reminder-');
  let handle;
  try {
    const runDir = writeRun(fx.root, {
      tasks: { 'task-a': { status: 'running' }, 'task-b': { status: 'running' } },
      active: 2,
      max: 2,
    });
    const cursorPath = join(runDir, 'coordinator.cursor');
    fx.writeConfig({ version: 'delegate-watch-config.v1', run: runDir, cursor: cursorPath, gatherSec: 120 });
    const created = runSupervisor(['remind', '--card', '713', '--at', '30s', '--text', 'owner check', '--json'], fx.env);
    const reminderId = JSON.parse(created.stdout.trim().split('\n').pop()).id;

    handle = startSupervisor(['watch', '--once'], fx.env);
    appendEvent(runDir, { seq: 1, taskId: 'task-a', from: 'running', to: 'completed', atMs: BASE_NOW_MS });
    setTaskStatus(runDir, 'task-a', 'completed');
    await new Promise((resolvePromise) => setTimeout(resolvePromise, 700));
    fx.advance(40_000);
    await new Promise((resolvePromise) => setTimeout(resolvePromise, 700));
    assert.equal(handle.out(), '', 'the due reminder is not read while waiting');

    runSupervisor(['cancel-reminder', '--id', reminderId], fx.env);
    fx.advance(82_000);
    const closed = await closeWithin(handle);
    handle = null;
    assert.equal(closed.status, 0, closed.stderr);
    assert.match(closed.stdout, /^EVENTS 1 {2}task-a$/m, closed.stdout);
    assert.doesNotMatch(closed.stdout, /REMINDER|owner check/);
    assert.equal(cursorSeqAt(cursorPath, runDir), 1);
  } finally {
    if (handle) await stop(handle);
    fx.cleanup();
  }
});

test('absent or zero gatherSec never waits for a task event window', async () => {
  for (const gatherSec of [undefined, 0]) {
    const fx = createFixture('delegate-watch-gather-off-');
    let handle;
    try {
      const runDir = writeRun(fx.root, {
        tasks: { 'task-a': { status: 'running' }, 'task-b': { status: 'running' } },
        active: 2,
        max: 2,
      });
      const cursorPath = join(runDir, 'coordinator.cursor');
      fx.writeConfig({
        version: 'delegate-watch-config.v1',
        run: runDir,
        cursor: cursorPath,
        ...(gatherSec === undefined ? {} : { gatherSec }),
      });

      handle = startSupervisor(['watch', '--once'], fx.env);
      appendEvent(runDir, { seq: 1, taskId: 'task-a', from: 'running', to: 'completed', atMs: BASE_NOW_MS });
      setTaskStatus(runDir, 'task-a', 'completed');
      const closed = await closeWithin(handle, 4_000);
      handle = null;
      assert.equal(closed.status, 0, closed.stderr);
      assert.match(closed.stdout, /task-a {2}running -> completed/);
      assert.equal(cursorSeqAt(cursorPath, runDir), 1);
    } finally {
      if (handle) await stop(handle);
      fx.cleanup();
    }
  }
});
