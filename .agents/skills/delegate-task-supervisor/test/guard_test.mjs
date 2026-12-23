// The watch/guard pair is presence-based: the guard ends only when no watch of
// the same coordinator has run for a continuous limit, and a watch warns once
// when no guard is live. These tests drive real supervisor processes on a fake
// clock, so killed processes, restarts, sleep jumps, and the once-a-minute
// watcher loop are exercised without waiting real minutes.

import assert from 'node:assert/strict';
import { execFileSync, spawn, spawnSync } from 'node:child_process';
import { appendFileSync, chmodSync, mkdirSync, mkdtempSync, readFileSync, realpathSync, renameSync, rmSync, symlinkSync, writeFileSync } from 'node:fs';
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
  coordinatorIdentity,
  presenceIsLive,
  presencePaths,
  readPresence,
  watchPresenceStart,
  writePresence,
} = await import(join(SKILL, 'scripts', 'supervisor-presence.mjs'));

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
    now() {
      return Number(readFileSync(clockFile, 'utf8').trim());
    },
    advance(ms) {
      // Atomic like the production fixtures: a reader must never see the
      // truncated file and mistake an empty clock for epoch zero.
      const temporary = `${clockFile}.tmp`;
      writeFileSync(temporary, `${this.now() + ms}\n`, 'utf8');
      renameSync(temporary, clockFile);
      return this.now();
    },
    cleanup() {
      rmSync(root, { recursive: true, force: true });
    },
  };
}

function writeRun(root, name = 'run') {
  const runDir = join(root, name);
  mkdirSync(runDir, { recursive: true });
  writeFileSync(join(runDir, 'manifest.json'), JSON.stringify({
    version: 'delegate-supervisor.v1',
    runDir,
    supervisorPid: process.pid,
    status: 'running',
    closed: false,
    seq: 0,
    startedAt: new Date(BASE_NOW_MS).toISOString(),
    active: 1,
    maxConcurrency: 1,
    tasks: {
      'task-a': { id: 'task-a', implementer: 'sanad', workspace: root, status: 'running' },
    },
  }), 'utf8');
  return runDir;
}

function writeJournal(runDir, count) {
  const lines = [];
  for (let seq = 1; seq <= count; seq += 1) {
    lines.push(JSON.stringify({
      seq,
      at: new Date(BASE_NOW_MS + seq * 1000).toISOString(),
      kind: 'task_transition',
      taskId: 'task-a',
      from: 'running',
      to: 'running',
    }));
  }
  appendFileSync(join(runDir, 'events.jsonl'), `${lines.join('\n')}\n`, 'utf8');
}

function writeCursor(path, runs) {
  writeFileSync(path, JSON.stringify({
    version: 'delegate-watch-cursor.v1',
    updatedAt: new Date(BASE_NOW_MS).toISOString(),
    runs,
  }), 'utf8');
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
  if (handle.child.exitCode === null && handle.child.signalCode === null) {
    handle.child.kill('SIGKILL');
  }
  return handle.closed;
}

async function waitFor(predicate, message, timeoutMs = 8_000) {
  const deadline = Date.now() + timeoutMs;
  while (Date.now() < deadline) {
    if (await predicate()) return;
    await new Promise((resolvePromise) => setTimeout(resolvePromise, 20));
  }
  throw new Error(`timed out waiting for ${message}`);
}

async function waitExit(handle, timeoutMs = 8_000) {
  let timer;
  try {
    return await Promise.race([
      handle.closed,
      new Promise((_, reject) => {
        timer = setTimeout(() => reject(new Error(
          `process did not exit; stdout=${JSON.stringify(handle.out())} stderr=${JSON.stringify(handle.err())}`,
        )), timeoutMs);
        timer.unref?.();
      }),
    ]);
  } finally {
    clearTimeout(timer);
  }
}

function presenceOf(fx, cursorPath, kind) {
  const identity = coordinatorIdentity({ cursor: cursorPath });
  return readPresence(kind, identity, { configDir: fx.config });
}

function livePresence(fx, cursorPath, kind) {
  const record = presenceOf(fx, cursorPath, kind);
  return record && presenceIsLive(record, { nowMs: fx.now() }) ? record : null;
}

function watchOnce(fx, runDir, cursorPath, timeoutSec = '0.3') {
  return runSupervisor(
    ['watch', '--run', runDir, '--cursor', cursorPath, '--once', '--timeout-sec', timeoutSec],
    fx.env,
    { allowFail: true },
  );
}

test('guard CLI requires a coordinator identity', () => {
  const fx = createFixture('delegate-guard-args-');
  try {
    const result = runSupervisor(['guard'], fx.env, { allowFail: true });
    assert.equal(result.status, 2);
    assert.match(result.stderr, /requires --cursor/);

    const refused = runSupervisor(['guard', '--run', fx.root], fx.env, { allowFail: true });
    assert.equal(refused.status, 2);
    assert.match(refused.stderr, /does not take --run/);
  } finally {
    fx.cleanup();
  }
});

test('coordinator identity is the resolved cursor file', () => {
  const fx = createFixture('delegate-guard-identity-');
  try {
    assert.notEqual(
      coordinatorIdentity({ cursor: join(fx.root, 'a.cursor') }),
      coordinatorIdentity({ cursor: join(fx.root, 'b.cursor') }),
    );
    // The cursor may not exist yet, and a symlinked folder must give the same
    // identity before and after the file is created.
    const real = join(fx.root, 'real');
    const link = join(fx.root, 'link');
    mkdirSync(real);
    symlinkSync(real, link);
    assert.equal(
      coordinatorIdentity({ cursor: join(link, 'coordinator.cursor') }),
      coordinatorIdentity({ cursor: join(real, 'coordinator.cursor') }),
    );
  } finally {
    fx.cleanup();
  }
});

test('the watch heartbeat is throttled to five seconds', () => {
  const fx = createFixture('delegate-guard-beat-');
  try {
    const identity = coordinatorIdentity({ cursor: join(fx.root, 'coordinator.cursor') });
    const presence = watchPresenceStart({ identity, nowMs: BASE_NOW_MS, configDir: fx.config });
    assert.equal(readPresence('watch', identity, { configDir: fx.config }).updatedAtMs, BASE_NOW_MS);
    presence.beat(BASE_NOW_MS + 1_000);
    assert.equal(readPresence('watch', identity, { configDir: fx.config }).updatedAtMs, BASE_NOW_MS);
    presence.beat(BASE_NOW_MS + 5_000);
    assert.equal(readPresence('watch', identity, { configDir: fx.config }).updatedAtMs, BASE_NOW_MS + 5_000);
  } finally {
    fx.cleanup();
  }
});

test('a reused pid or a dead pid is never a live presence', () => {
  const fx = createFixture('delegate-guard-pid-');
  try {
    const identity = coordinatorIdentity({ cursor: join(fx.root, 'cursor.json') });
    const now = BASE_NOW_MS;
    writePresence('guard', identity, { nowMs: now, configDir: fx.config });
    const record = readPresence('guard', identity, { configDir: fx.config });
    assert.ok(record, 'record written');
    assert.equal(presenceIsLive(record, { nowMs: now }), true);

    // A stale heartbeat with the real process identity is still live: that is
    // the post-sleep case, where the process exists but has not beaten yet.
    assert.equal(presenceIsLive({ ...record, updatedAtMs: now - 3_600_000 }, { nowMs: now }), true);

    // A reused pid keeps the number but not the process start token.
    assert.equal(
      presenceIsLive({ ...record, pidStart: 'Thu Jan  1 00:00:00 1970', updatedAtMs: now - 60_000 }, { nowMs: now }),
      false,
    );

    // A dead pid is never live, however fresh the heartbeat looks.
    const child = spawnSync(process.execPath, ['-e', '']);
    assert.equal(presenceIsLive({ ...record, pid: child.pid, updatedAtMs: now }, { nowMs: now }), false);
  } finally {
    fx.cleanup();
  }
});

test('the no-guard notice prints once per absence, never while a guard is live', async () => {
  const fx = createFixture('delegate-guard-notice-');
  const guard = { child: null };
  try {
    const runDir = writeRun(fx.root);
    const cursor = join(fx.root, 'coordinator.cursor');

    const first = watchOnce(fx, runDir, cursor);
    assert.equal(first.status, 4);
    assert.equal(first.stdout.trim(), '', 'the notice is not an event');
    assert.match(first.stderr, /no guard is running for this coordinator/);

    const second = watchOnce(fx, runDir, cursor);
    assert.doesNotMatch(second.stderr, /no guard is running/, 'restarts of the same chain stay quiet');

    Object.assign(guard, startSupervisor(
      ['guard', '--cursor', cursor, '--absent-sec', '60', '--interval-sec', '0.05'],
      fx.env,
    ));
    await waitFor(() => livePresence(fx, cursor, 'guard'), 'guard presence');

    const third = watchOnce(fx, runDir, cursor);
    assert.doesNotMatch(third.stderr, /no guard is running/, 'a live guard suppresses the notice');

    await stop(guard);
    const fourth = watchOnce(fx, runDir, cursor);
    assert.match(fourth.stderr, /no guard is running/, 'a killed guard brings the notice back');
  } finally {
    if (guard.child) await stop(guard);
    fx.cleanup();
  }
});

test('guard tolerates normal gaps between watches and ends after the limit', async () => {
  const fx = createFixture('delegate-guard-gaps-');
  const guard = { child: null };
  try {
    const runDir = writeRun(fx.root);
    const cursor = join(fx.root, 'coordinator.cursor');
    Object.assign(guard, startSupervisor(
      ['guard', '--cursor', cursor, '--absent-sec', '1', '--interval-sec', '0.05'],
      fx.env,
    ));
    await waitFor(() => livePresence(fx, cursor, 'guard'), 'guard presence');

    for (let round = 0; round < 3; round += 1) {
      watchOnce(fx, runDir, cursor, '0.2');
      fx.advance(300);
    }
    await new Promise((resolvePromise) => setTimeout(resolvePromise, 150));
    assert.equal(guard.child.exitCode, null, 'short gaps between watches are tolerated');

    fx.advance(1500);
    const result = await waitExit(guard);
    assert.equal(result.status, 0);
    const lines = result.stdout.trim().split('\n');
    assert.equal(lines.length, 1, 'exactly one line');
    assert.match(lines[0], /no watch for this coordinator/);
  } finally {
    if (guard.child) await stop(guard);
    fx.cleanup();
  }
});

test('the guard line names the duration, the action, and the waiting work', async () => {
  const fx = createFixture('delegate-guard-line-');
  const guard = { child: null };
  try {
    const runDir = writeRun(fx.root);
    writeJournal(runDir, 5);
    const cursor = join(fx.root, 'coordinator.cursor');
    writeCursor(cursor, { [runDir]: { seq: 2, updatedAt: new Date(BASE_NOW_MS).toISOString() } });
    runSupervisor(['remind', '--card', '7', '--at', '1m', '--text', 'check the deploy'], fx.env);
    fx.advance(120_000);

    Object.assign(guard, startSupervisor(
      ['guard', '--cursor', cursor, '--absent-sec', '1', '--interval-sec', '0.05'],
      fx.env,
    ));
    await waitFor(() => livePresence(fx, cursor, 'guard'), 'guard presence');
    fx.advance(2_000);
    const result = await waitExit(guard);
    assert.equal(result.status, 0);
    const lines = result.stdout.trim().split('\n');
    assert.equal(lines.length, 1, `expected one line, got ${result.stdout}`);
    assert.match(lines[0], /for \d+s/);
    assert.match(lines[0], /start the watch and the guard again/);
    assert.match(lines[0], /unread events: 3/);
    assert.match(lines[0], /due reminders: 1/);
  } finally {
    if (guard.child) await stop(guard);
    fx.cleanup();
  }
});

test('an alive watch resets absence and a killed watch brings the guard line', async () => {
  const fx = createFixture('delegate-guard-killed-watch-');
  const watch = { child: null };
  const guard = { child: null };
  try {
    const runDir = writeRun(fx.root);
    const cursor = join(fx.root, 'coordinator.cursor');
    Object.assign(watch, startSupervisor(
      ['watch', '--run', runDir, '--cursor', cursor, '--once', '--timeout-sec', '30'],
      fx.env,
    ));
    Object.assign(guard, startSupervisor(
      ['guard', '--cursor', cursor, '--absent-sec', '1', '--interval-sec', '0.05'],
      fx.env,
    ));
    await waitFor(
      () => livePresence(fx, cursor, 'watch') && livePresence(fx, cursor, 'guard'),
      'watch and guard presence',
    );

    fx.advance(3_000);
    await new Promise((resolvePromise) => setTimeout(resolvePromise, 150));
    assert.equal(guard.child.exitCode, null, 'an alive watch suppresses absence');

    // A suspend/resume jump is not absence either.
    fx.advance(3_600_000);
    await new Promise((resolvePromise) => setTimeout(resolvePromise, 150));
    assert.equal(guard.child.exitCode, null, 'a long clock jump raises no alarm');

    await stop(watch);
    fx.advance(2_000);
    const result = await waitExit(guard);
    assert.equal(result.status, 0);
    assert.match(result.stdout, /no watch for this coordinator/);
  } finally {
    if (watch.child) await stop(watch);
    if (guard.child) await stop(guard);
    fx.cleanup();
  }
});

test('a sleep jump restarts the absence count instead of alarming', async () => {
  const fx = createFixture('delegate-guard-sleep-');
  const guard = { child: null };
  try {
    const cursor = join(fx.root, 'coordinator.cursor');
    Object.assign(guard, startSupervisor(
      ['guard', '--cursor', cursor, '--absent-sec', '1', '--interval-sec', '0.05'],
      fx.env,
    ));
    await waitFor(() => livePresence(fx, cursor, 'guard'), 'guard presence');

    fx.advance(3_600_000);
    await new Promise((resolvePromise) => setTimeout(resolvePromise, 200));
    assert.equal(guard.child.exitCode, null, 'waking does not raise a false alarm');

    fx.advance(2_000);
    const result = await waitExit(guard);
    assert.equal(result.status, 0);
    assert.match(result.stdout, /no watch for this coordinator/);
  } finally {
    if (guard.child) await stop(guard);
    fx.cleanup();
  }
});

test('the once-a-minute watch loop prints the no-guard notice only once', () => {
  const fx = createFixture('delegate-guard-loop-');
  try {
    const runDir = writeRun(fx.root);
    const cursor = join(fx.root, 'coordinator.cursor');
    let notices = 0;
    for (let round = 0; round < 4; round += 1) {
      const result = watchOnce(fx, runDir, cursor, '0.2');
      if (/no guard is running/.test(result.stderr)) notices += 1;
      fx.advance(60_000);
    }
    assert.equal(notices, 1);
  } finally {
    fx.cleanup();
  }
});

test('a killed guard leaves a stale record that the next guard replaces', async () => {
  const fx = createFixture('delegate-guard-stale-');
  const guard = { child: null };
  try {
    const cursor = join(fx.root, 'coordinator.cursor');
    Object.assign(guard, startSupervisor(
      ['guard', '--cursor', cursor, '--absent-sec', '600', '--interval-sec', '0.05'],
      fx.env,
    ));
    await waitFor(() => livePresence(fx, cursor, 'guard'), 'first guard presence');
    await stop(guard);
    fx.advance(60_000);

    Object.assign(guard, startSupervisor(
      ['guard', '--cursor', cursor, '--absent-sec', '1', '--interval-sec', '0.05'],
      fx.env,
    ));
    await waitFor(() => livePresence(fx, cursor, 'guard'), 'replacement guard presence');
    fx.advance(2_000);
    const result = await waitExit(guard);
    assert.equal(result.status, 0, result.stderr);
    assert.match(result.stdout, /no watch for this coordinator/);
  } finally {
    if (guard.child) await stop(guard);
    fx.cleanup();
  }
});

test('damaged presence records never stop the watch or silence the guard', async () => {
  const fx = createFixture('delegate-guard-damaged-');
  const guard = { child: null };
  try {
    const runDir = writeRun(fx.root);
    const cursor = join(fx.root, 'coordinator.cursor');
    const paths = presencePaths(coordinatorIdentity({ cursor }), { configDir: fx.config });
    mkdirSync(paths.dir, { recursive: true });
    for (const file of [paths.watch, paths.guard, paths.notice]) writeFileSync(file, '{ damaged', 'utf8');

    const watch = watchOnce(fx, runDir, cursor);
    assert.equal(watch.status, 4, watch.stderr);
    assert.match(watch.stderr, /no guard is running/);

    Object.assign(guard, startSupervisor(
      ['guard', '--cursor', cursor, '--absent-sec', '1', '--interval-sec', '0.05'],
      fx.env,
    ));
    await waitFor(() => livePresence(fx, cursor, 'guard'), 'guard presence over a damaged record');
    fx.advance(2_000);
    const result = await waitExit(guard);
    assert.equal(result.status, 0, result.stderr);
    assert.match(result.stdout, /no watch for this coordinator/);
  } finally {
    if (guard.child) await stop(guard);
    fx.cleanup();
  }
});

test('a broken presence path never stops the watch', () => {
  const fx = createFixture('delegate-guard-broken-');
  try {
    const runDir = writeRun(fx.root);
    const cursor = join(fx.root, 'coordinator.cursor');
    const paths = presencePaths(coordinatorIdentity({ cursor }), { configDir: fx.config });
    // A directory where a record belongs.
    mkdirSync(paths.watch, { recursive: true });
    const directory = watchOnce(fx, runDir, cursor);
    assert.equal(directory.status, 4, directory.stderr);
    // An unwritable presence folder.
    rmSync(paths.watch, { recursive: true, force: true });
    if (process.getuid?.() === 0) return;
    chmodSync(paths.dir, 0o500);
    try {
      const unwritable = watchOnce(fx, runDir, cursor);
      assert.equal(unwritable.status, 4, unwritable.stderr);
    } finally {
      chmodSync(paths.dir, 0o700);
    }
  } finally {
    fx.cleanup();
  }
});

test('two coordinators stay independent and a second guard refuses', async () => {
  const fx = createFixture('delegate-guard-two-');
  const watchB = { child: null };
  const guardA = { child: null };
  const guardB = { child: null };
  try {
    const runB = writeRun(fx.root, 'run-b');
    const cursorA = join(fx.root, 'a.cursor');
    const cursorB = join(fx.root, 'b.cursor');
    Object.assign(watchB, startSupervisor(
      ['watch', '--run', runB, '--cursor', cursorB, '--once', '--timeout-sec', '30'],
      fx.env,
    ));
    Object.assign(guardA, startSupervisor(
      ['guard', '--cursor', cursorA, '--absent-sec', '1', '--interval-sec', '0.05'],
      fx.env,
    ));
    await waitFor(
      () => livePresence(fx, cursorB, 'watch') && livePresence(fx, cursorA, 'guard'),
      'independent presence',
    );

    // Watch B must not satisfy guard A.
    fx.advance(2_000);
    const resultA = await waitExit(guardA);
    assert.equal(resultA.status, 0);
    assert.match(resultA.stdout, /no watch for this coordinator/);

    // A second guard for A refuses while A's guard is... already gone, so start
    // a fresh pair: guard B sees watch B, and a second guard B refuses.
    Object.assign(guardB, startSupervisor(
      ['guard', '--cursor', cursorB, '--absent-sec', '60', '--interval-sec', '0.05'],
      fx.env,
    ));
    await waitFor(() => livePresence(fx, cursorB, 'guard'), 'guard B presence');
    const second = runSupervisor(['guard', '--cursor', cursorB, '--absent-sec', '60'], fx.env, { allowFail: true });
    assert.equal(second.status, 2);
    assert.match(second.stderr, /guard is already running/);
    assert.equal(guardB.child.exitCode, null);
  } finally {
    if (watchB.child) await stop(watchB);
    if (guardA.child) await stop(guardA);
    if (guardB.child) await stop(guardB);
    fx.cleanup();
  }
});
