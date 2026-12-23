// The one watch command: machine-local config, grouped output, hooks, idle alert.
//
// These tests drive the real CLI against fixture run directories and a
// temporary config root. They never read or write the live supervisor state
// under the owner's home, and a fake clock file compresses the quiet-minute and
// idle waits.

import assert from 'node:assert/strict';
import { execFileSync, spawn, spawnSync } from 'node:child_process';
import { existsSync, mkdirSync, mkdtempSync, readFileSync, realpathSync, rmSync, writeFileSync } from 'node:fs';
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
