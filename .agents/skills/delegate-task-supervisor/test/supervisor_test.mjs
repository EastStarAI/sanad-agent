import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { once } from 'node:events';
import { execFileSync, spawn } from 'node:child_process';
import { appendFileSync, chmodSync, existsSync, mkdirSync, mkdtempSync, readFileSync, readdirSync, realpathSync, renameSync, watch, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { basename, dirname, join, resolve } from 'node:path';
import test, { beforeEach, mock } from 'node:test';
import { fileURLToPath } from 'node:url';

// The only sanctioned way for a test to signal a process, plus the ownership-
// proven sweep used by the teardown below. `groupMembers` reads one process
// group by the id a fixture manifest recorded, never by a name or a pattern.
import { groupMembers, processCommand, sweepOrphanedFixtures } from './process_guard.mjs';
import { waitForDurableJournalEvent } from './journal_wait.mjs';
import { observeLaunch } from '../scripts/supervisor-control.mjs';

const HERE = dirname(fileURLToPath(import.meta.url));
// Supervisor seat state lives under the user config directory; this file owns a
// throwaway one so parallel test files and a real local supervisor never share a
// seat record.
const SKILL = resolve(HERE, '..');
process.env.XDG_CONFIG_HOME = mkdtempSync(join(tmpdir(), 'delegate-config-supervisor-test-'));
// A fresh config root per test keeps a supervisor one test left alive from
// holding the single-instance seat against the next test.
beforeEach(() => {
  process.env.XDG_CONFIG_HOME = mkdtempSync(join(tmpdir(), 'delegate-config-supervisor-test-'));
});
const SUPERVISOR = join(SKILL, 'scripts', 'supervisor.mjs');
const WATCH_ONCE = join(SKILL, 'scripts', 'watch-once.mjs');
// The shared journal vocabulary is the same module the scripts use, so a test can
// assert what a coordinator would consider actionable.
const { isActionableEvent, TERMINAL_STATUSES } = await import(join(SKILL, 'scripts', 'supervisor-events.mjs'));

// -------------------------------------------------------------------------
// Bounded teardown (W10).
//
// A supervisor worker is detached on purpose: it must outlive the CLI call that
// started it. That also means a test that fails before `close` leaves the worker
// (and its children) behind. The sweep below lives in `process_guard.mjs`, which
// also owns the only allowed way to signal a process: a pid this test spawned,
// proven by its command line naming this fixture. A kill selected by pattern or
// name is never allowed here, because it reaches the coordinator's live
// supervisors.
// -------------------------------------------------------------------------

// Every fixture family this file creates, and nothing else. The sweep proves
// ownership from the command line and the fixture manifest, so naming another
// file's family would let this teardown signal a live fixture that a
// concurrently running test file still owns (`node --test test/*_test.mjs` runs
// files in parallel). A new fixture in this file must be registered here; the
// guard below fails loudly when one is not.
const FIXTURE_PREFIXES = [
  'delegate-add-enqueue-test-',
  'delegate-attempt-group-test-',
  'delegate-add-path-guard-test-',
  'delegate-config-supervisor-test-',
  'delegate-auto-retry-auth-test-',
  'delegate-auto-retry-spec-test-',
  'delegate-auto-retry-test-',
  'delegate-brief-test-',
  'delegate-cancel-queued-test-',
  'delegate-cancel-running-test-',
  'delegate-claim-test-',
  'delegate-collision-test-',
  'delegate-concurrency-test-',
  'delegate-continue-keep-log-',
  'delegate-continue-keep-test-',
  'delegate-continue-pin-log-',
  'delegate-continue-pin-test-',
  'delegate-continue-result-pin-log-',
  'delegate-continue-result-pin-test-',
  'delegate-continue-resume-log-',
  'delegate-continue-resume-test-',
  'delegate-continue-test-',
  'delegate-continue-unpinned-log-',
  'delegate-continue-unpinned-test-',
  'delegate-follow-backoff-test-',
  'delegate-follow-completed-test-',
  'delegate-follow-exhausted-test-',
  'delegate-follow-input-test-',
  'delegate-follow-interrupted-exit-test-',
  'delegate-follow-interrupted-test-',
  'delegate-follow-lost-test-',
  'delegate-follow-retry-test-',
  'delegate-follow-retrying-test-',
  'delegate-follow-slot-test-',
  'delegate-follow-stopped-test-',
  'delegate-follow-verdict-test-',
  'delegate-follow-watch-test-',
  'delegate-group-cancel-test-',
  'delegate-group-follow-test-',
  'delegate-home-test-',
  'delegate-homeval-test-',
  'delegate-idle-test-',
  'delegate-late-result-test-',
  'delegate-launch-barrier-test-',
  'delegate-launch-cancel-test-',
  'delegate-launch-retry-test-',
  'delegate-longlived-test-',
  'delegate-observe-held-',
  'delegate-path-owner-test-',
  'delegate-progress-resume-test-',
  'delegate-progress-signal-test-',
  'delegate-progress-stall-test-',
  'delegate-provider-wait-run-test-',
  'delegate-queue-report-test-',
  'delegate-queued-stall-test-',
  'delegate-remote-exit-test-',
  'delegate-remote-run-test-',
  'delegate-remote-val-test-',
  'delegate-retry-manual-test-',
  'delegate-retry-recovery-test-',
  'delegate-retry-refused-by-daemon-test-',
  'delegate-retry-refused-test-',
  'delegate-rootonly-test-',
  'delegate-sanad-fixture-test-',
  'delegate-sourceroot-test-',
  'delegate-sourceval-test-',
  'delegate-steer-test-',
  'delegate-supervisor-dead-test-',
  'delegate-supervisor-stale-test-',
  'delegate-supervisor-test-',
  'delegate-take-over-refusal-',
  'delegate-val-test-',
  'delegate-verify-test-',
  'delegate-watch-cursor-test-',
  'delegate-watch-replay-test-',
  'delegate-worker-lost-test-',
];

test.after(() => {
  const { reaped } = sweepOrphanedFixtures({ root: tmpdir(), prefixes: FIXTURE_PREFIXES });
  if (reaped.length > 0) {
    const detail = reaped.map((entry) => {
      const commands = entry.commands ?? (entry.command ? [entry.command] : []);
      const shown = commands.join(' | ').slice(0, 400);
      return `${entry.pid}@${basename(entry.needle)}${shown ? ` "${shown}"` : ''}`;
    }).join(', ');
    process.stderr.write(`[teardown] reaped ${reaped.length} leftover supervisor process(es): ${detail}\n`);
  }
});

// The list above is the only scope this teardown may signal, so a fixture created
// without being registered would silently stop being reaped. This guard reads the
// file's own fixture creation sites, and the sibling test files' ones, instead of
// trusting the list to be maintained.
test('the teardown sweep names every fixture family this file creates and no other', () => {
  const here = fileURLToPath(import.meta.url);
  // A fixture family is created either inline or through a helper that takes the
  // prefix as its first argument. Helpers are named here on purpose: a new one has
  // to be added, which keeps the guard from silently covering nothing.
  const prefixesIn = (source) => {
    const found = [...source.matchAll(/mkdtempSync\(\s*\n?\s*join\(\s*tmpdir\(\),\s*\n?\s*'([^']+)'/g)]
      .map((match) => match[1]);
    for (const match of source.matchAll(/(?:startPinnedTaskFixture|incidentRoot)\(\s*'([^']+)'/g)) {
      found.push(match[1]);
    }
    return new Set(found);
  };

  const own = prefixesIn(readFileSync(here, 'utf8'));
  const unregistered = [...own]
    .filter((prefix) => prefix.startsWith('delegate-') && !FIXTURE_PREFIXES.includes(prefix))
    .sort();
  assert.deepEqual(unregistered, [], 'register the new fixture prefix in FIXTURE_PREFIXES');
  assert.equal(new Set(FIXTURE_PREFIXES).size, FIXTURE_PREFIXES.length, 'FIXTURE_PREFIXES has no duplicates');

  // A prefix another file also creates is the 2026-11-10 hazard: the sweep proves
  // ownership from the command line, not from the process that started the
  // fixture, so this teardown could signal a live fixture of a file that is still
  // running. `node --test test/*_test.mjs` runs those files in parallel.
  const siblings = readdirSync(HERE)
    .filter((entry) => entry.endsWith('_test.mjs') && join(HERE, entry) !== here);
  const shared = [];
  for (const sibling of siblings) {
    const foreign = prefixesIn(readFileSync(join(HERE, sibling), 'utf8'));
    for (const prefix of FIXTURE_PREFIXES) {
      if (foreign.has(prefix)) shared.push(`${prefix} (${sibling})`);
    }
  }
  assert.deepEqual(shared, [], 'a fixture prefix must belong to one test file only');
});

function waitForFileChange(directory, predicate, timeoutMs = 8_000) {
  return new Promise((resolvePromise, reject) => {
    let watcher;
    let timer;
    let watchdog;
    // The watchdog is cleared on success: a pending timeout would otherwise keep
    // the test process alive for its whole duration and inflate suite timing.
    const cleanup = () => {
      clearInterval(timer);
      clearTimeout(watchdog);
      try { watcher?.close(); } catch {}
    };
    const check = () => {
      try {
        const value = predicate();
        if (!value) return;
        cleanup();
        resolvePromise(value);
      } catch {
        // The writer may be between atomic rename operations; the next event retries.
      }
    };
    try {
      watcher = watch(directory, check);
    } catch {}
    timer = setInterval(check, 100);
    watchdog = setTimeout(() => {
      cleanup();
      reject(new Error(`condition not met within ${timeoutMs}ms`));
    }, timeoutMs);
    check();
  });
}

function runNode(script, args, env = process.env) {
  return execFileSync(process.execPath, [script, ...args], {
    encoding: 'utf8',
    env,
  }).trim();
}

function runNodeThrows(script, args, env = process.env) {
  try {
    execFileSync(process.execPath, [script, ...args], {
      encoding: 'utf8',
      env,
      stdio: ['ignore', 'pipe', 'pipe'],
    });
    assert.fail('command expected to fail');
  } catch (error) {
    return `${error.stdout || ''}\n${error.stderr || ''}\n${error.message || ''}`;
  }
}

function collectProcess(child) {
  return new Promise((resolvePromise, reject) => {
    let stdout = '';
    let stderr = '';
    child.stdout.on('data', (chunk) => { stdout += chunk; });
    child.stderr.on('data', (chunk) => { stderr += chunk; });
    child.once('error', reject);
    child.once('exit', (code, signal) => resolvePromise({ code, signal, stdout, stderr }));
  });
}

function createNamedWrapper(directory, name, scriptPath) {
  const isWin = process.platform === 'win32';
  const wrapperName = isWin ? `${name}.cmd` : name;
  const wrapperPath = join(directory, wrapperName);
  if (isWin) {
    writeFileSync(
      wrapperPath,
      `@echo off\r\n"${process.execPath}" "${scriptPath}" %*\r\n`,
      'utf8',
    );
  } else {
    writeFileSync(
      wrapperPath,
      `#!/bin/sh\nexec "${process.execPath}" "${scriptPath}" "$@"\n`,
      'utf8',
    );
    chmodSync(wrapperPath, 0o755);
  }
  return wrapperPath;
}

function createSanadWrapper(directory, scriptPath) {
  return createNamedWrapper(directory, 'sanad', scriptPath);
}

function createFvmWrapper(directory, scriptPath) {
  return createNamedWrapper(directory, 'fvm', scriptPath);
}

test('supervises out-of-order tasks and watch-once survives watcher replacement', async () => {
  const root = mkdtempSync(join(tmpdir(), 'delegate-supervisor-test-'));
  const workspace = join(root, 'workspace with spaces');
  const runDir = join(root, 'run');
  const results = join(root, 'results');
  const config = join(root, 'config');
  mkdirSync(workspace, { recursive: true });
  mkdirSync(results, { recursive: true });
  mkdirSync(config, { recursive: true });

  const fixture = join(root, 'fixture.mjs');
  writeFileSync(fixture, `
    import {mkdirSync, writeFileSync, appendFileSync} from 'node:fs';
    import {dirname} from 'node:path';
    const [delay, status, resultPath, timelinePath, identity] = process.argv.slice(2);
    mkdirSync(dirname(resultPath), {recursive:true});
    appendFileSync(timelinePath, JSON.stringify({type:'tool_use', timestamp:Date.now(), part:{type:'tool', tool:'read', state:{status:'completed', input:{filePath:'fixture.txt'}}}})+'\\n');
    setTimeout(() => {
      writeFileSync(resultPath, JSON.stringify({status, exitCode: status === 'failed' ? 7 : 0, sessionId: identity || null}));
      process.exit(status === 'failed' ? 7 : 0);
    }, Number(delay));
  `, 'utf8');

  const task = (id, delay, status, identity = '') => {
    const out = join(results, id);
    return {
      id,
      implementer: 'opencode',
      workspace,
      command: process.execPath,
      args: [fixture, String(delay), status, join(out, 'result.json'), join(out, 'events.jsonl'), identity],
      resultPath: join(out, 'result.json'),
      timelinePath: join(out, 'events.jsonl'),
      timelineFormat: 'jsonl',
    };
  };
  const specPath = join(root, 'tasks.json');
  writeFileSync(specPath, JSON.stringify({ tasks: [
    task('slow', 1_300, 'failed'),
    task('fast', 800, 'completed', 'ses_test_fast'),
    task('middle', 1_050, 'timeout'),
  ] }), 'utf8');

  const env = { ...process.env, XDG_CONFIG_HOME: config };
  const started = JSON.parse(runNode(SUPERVISOR, [
    'start', '--spec', specPath, '--run-dir', runDir, '--max-concurrency', '3',
  ], env));
  assert.equal(started.cursor, 0);

  const manifestPath = join(runDir, 'manifest.json');
  const running = await waitForFileChange(runDir, () => {
    const manifest = JSON.parse(readFileSync(manifestPath, 'utf8'));
    return manifest.seq >= 3 ? manifest : null;
  });
  assert.deepEqual(Object.values(running.tasks).map((entry) => entry.status), [
    'running', 'running', 'running',
  ]);

  const interrupted = spawn(process.execPath, [WATCH_ONCE, '--run', runDir, '--since', '3'], {
    env,
    stdio: ['ignore', 'pipe', 'pipe'],
  });
  await new Promise((resolvePromise) => setTimeout(resolvePromise, 100));
  interrupted.kill('SIGTERM');
  const interruptedResult = await collectProcess(interrupted);
  assert.notEqual(interruptedResult.code, 0);

  // A watcher timeout/interruption never stops the worker: the run is still
  // running and unfinished work keeps progressing. Re-entry uses a bounded
  // status read plus the cursor, never scheduled polling.
  const midStatus = JSON.parse(runNode(SUPERVISOR, ['status', '--run', runDir, '--json'], env));
  assert.equal(midStatus.status, 'running');
  assert.equal(midStatus.tasks.slow.status, 'running');

  const first = JSON.parse(runNode(WATCH_ONCE, ['--run', runDir, '--since', '3'], env));
  assert.equal(first.taskId, 'fast');
  assert.equal(first.to, 'completed');

  const second = JSON.parse(runNode(WATCH_ONCE, [
    '--run', runDir, '--since', String(first.seq),
  ], env));
  assert.equal(second.taskId, 'middle');
  assert.equal(second.to, 'timeout');

  const third = JSON.parse(runNode(WATCH_ONCE, [
    '--run', runDir, '--since', String(second.seq),
  ], env));
  assert.equal(third.taskId, 'slow');
  assert.equal(third.to, 'failed');

  runNode(SUPERVISOR, ['close', '--run', runDir], env);

  const finalManifest = await waitForFileChange(runDir, () => {
    const manifest = JSON.parse(readFileSync(manifestPath, 'utf8'));
    return manifest.status === 'completed' ? manifest : null;
  });
  assert.equal(finalManifest.status, 'completed');

  const timeline = runNode(SUPERVISOR, [
    'timeline', '--run', runDir, '--task', 'fast',
  ], env);
  assert.match(timeline, /queued -> running/);
  assert.match(timeline, /tool:read/);
  assert.match(timeline, /running -> completed/);

  const identity = JSON.parse(runNode(SUPERVISOR, [
    'identity', '--workspace', workspace,
  ], env));
  assert.equal(identity.opencode.sessionId, 'ses_test_fast');
});

test('reports a dead running supervisor as stale instead of blocking', () => {
  const runDir = mkdtempSync(join(tmpdir(), 'delegate-supervisor-stale-test-'));
  const deadPid = 2_147_483_647;
  writeFileSync(join(runDir, 'events.jsonl'), '', 'utf8');
  writeFileSync(join(runDir, 'manifest.json'), `${JSON.stringify({
    version: 'delegate-supervisor.v1',
    runDir,
    supervisorPid: deadPid,
    status: 'running',
    seq: 4,
    startedAt: new Date().toISOString(),
    finishedAt: null,
    maxConcurrency: 1,
    tasks: {},
  }, null, 2)}\n`, 'utf8');

  const status = JSON.parse(runNode(SUPERVISOR, [
    'status', '--run', runDir, '--json',
  ]));
  assert.equal(status.status, 'stale');
  assert.match(status.staleReason, /not running/);

  const event = JSON.parse(runNode(WATCH_ONCE, [
    '--run', runDir, '--since', '4',
  ]));
  assert.equal(event.kind, 'supervisor_stale');
  assert.equal(event.to, 'stale');
  assert.equal(event.supervisorPid, deadPid);
});
test('one open run stays alive after initial tasks settle and later enqueue launches in same run', async () => {
  const root = mkdtempSync(join(tmpdir(), 'delegate-longlived-test-'));
  const workspace = join(root, 'workspace');
  const runDir = join(root, 'run');
  const results = join(root, 'results');
  mkdirSync(workspace, { recursive: true });
  mkdirSync(results, { recursive: true });

  const fixture = join(root, 'quick_task.mjs');
  writeFileSync(fixture, `
    import {mkdirSync, writeFileSync} from 'node:fs';
    import {dirname} from 'node:path';
    const [resultPath] = process.argv.slice(2);
    mkdirSync(dirname(resultPath), {recursive:true});
    writeFileSync(resultPath, JSON.stringify({status:'completed', exitCode:0}));
    process.exit(0);
  `, 'utf8');

  const task = (id) => {
    const taskRoot = join(workspace, id);
    mkdirSync(taskRoot, { recursive: true });
    return {
      id,
      implementer: 'opencode',
      workspace: taskRoot,
      command: process.execPath,
      args: [fixture, join(results, id, 'result.json')],
      resultPath: join(results, id, 'result.json'),
    };
  };

  const spec1 = join(root, 'spec1.json');
  writeFileSync(spec1, JSON.stringify({ tasks: [task('initial-1')] }), 'utf8');

  runNode(SUPERVISOR, ['start', '--spec', spec1, '--run-dir', runDir, '--max-concurrency', '2']);

  const event1 = JSON.parse(runNode(WATCH_ONCE, ['--run', runDir, '--since', '0']));
  assert.equal(event1.taskId, 'initial-1');
  assert.equal(event1.to, 'completed');

  // Verify run is still running even though all tasks have settled. A transition
  // appends the journal record before it persists the manifest, and `watch` reads
  // the journal while `status` reads the manifest, so the projection the status
  // command reports is awaited here instead of assumed: two CLI processes start
  // between the two reads, and a preempted worker in that window is what reported
  // `running` for a settled task on the merge queue (2026-11-10).
  await waitForFileChange(runDir, () => {
    const manifest = JSON.parse(readFileSync(join(runDir, 'manifest.json'), 'utf8'));
    return manifest.tasks['initial-1']?.status === 'completed' ? manifest : null;
  });
  const statusMid = JSON.parse(runNode(SUPERVISOR, ['status', '--run', runDir, '--json']));
  assert.equal(statusMid.status, 'running');
  assert.equal(statusMid.tasks['initial-1'].status, 'completed');

  // Enqueue a new spec into the same run
  const spec2 = join(root, 'spec2.json');
  writeFileSync(spec2, JSON.stringify({ tasks: [task('dynamic-2')] }), 'utf8');

  const enqueueOut = JSON.parse(runNode(SUPERVISOR, [
    'enqueue', '--run', runDir, '--spec', spec2, '--json',
  ]));
  assert.equal(enqueueOut.enqueued, true);
  assert.deepEqual(enqueueOut.taskIds, ['dynamic-2']);

  const event2 = JSON.parse(runNode(WATCH_ONCE, ['--run', runDir, '--since', String(event1.seq)]));
  assert.equal(event2.taskId, 'dynamic-2');
  assert.equal(event2.to, 'completed');
  assert.ok(event2.seq > event1.seq, 'monotonic journal sequence');

  // Close the run and verify completion
  runNode(SUPERVISOR, ['close', '--run', runDir]);
  const manifestPath = join(runDir, 'manifest.json');
  const finalManifest = await waitForFileChange(runDir, () => {
    const m = JSON.parse(readFileSync(manifestPath, 'utf8'));
    return m.status === 'completed' ? m : null;
  });
  assert.equal(finalManifest.status, 'completed');
});

test('add, enqueue, and close semantics, duplicate ID rejection, and post-close rejection', async () => {
  const root = mkdtempSync(join(tmpdir(), 'delegate-add-enqueue-test-'));
  const workspace = join(root, 'workspace');
  const runDir = join(root, 'run');
  const results = join(root, 'results');
  const manifestPath = join(runDir, 'manifest.json');
  mkdirSync(workspace, { recursive: true });
  mkdirSync(results, { recursive: true });

  const fixture = join(root, 'task_runner.mjs');
  writeFileSync(fixture, `
    import {mkdirSync, writeFileSync} from 'node:fs';
    import {dirname} from 'node:path';
    const [resultPath] = process.argv.slice(2);
    mkdirSync(dirname(resultPath), {recursive:true});
    writeFileSync(resultPath, JSON.stringify({status:'completed', exitCode:0}));
    process.exit(0);
  `, 'utf8');

  const task = (id) => {
    const taskRoot = join(workspace, id);
    mkdirSync(taskRoot, { recursive: true });
    return {
      id,
      implementer: 'opencode',
      workspace: taskRoot,
      command: process.execPath,
      args: [fixture, join(results, id, 'result.json')],
      resultPath: join(results, id, 'result.json'),
    };
  };

  // Start with empty spec
  const emptySpec = join(root, 'empty.json');
  writeFileSync(emptySpec, JSON.stringify({ tasks: [] }), 'utf8');
  const started = JSON.parse(runNode(SUPERVISOR, ['start', '--spec', emptySpec, '--run-dir', runDir, '--max-concurrency', '2']));
  const supervisorPid = started.supervisorPid;
  assert.ok(Number.isInteger(supervisorPid), 'the start handshake names the supervisor pid');

  // Add task in held state
  const heldSpec = join(root, 'held.json');
  writeFileSync(heldSpec, JSON.stringify({ tasks: [task('task-held')] }), 'utf8');
  const addResult = JSON.parse(runNode(SUPERVISOR, ['add', '--run', runDir, '--spec', heldSpec, '--json']));
  assert.equal(addResult.added, true);

  const statusHeld = JSON.parse(runNode(SUPERVISOR, ['status', '--run', runDir, '--json']));
  assert.equal(statusHeld.tasks['task-held'].status, 'held');

  // Reject duplicate task ID
  const dupError = runNodeThrows(SUPERVISOR, ['add', '--run', runDir, '--spec', heldSpec]);
  assert.match(dupError, /duplicate task id/);

  // Reject non-existent enqueue
  const nonExistentError = runNodeThrows(SUPERVISOR, ['enqueue', '--run', runDir, '--task', 'no-such-task']);
  assert.match(nonExistentError, /task not found/);

  // Enqueue the held task
  const enqueueResult = JSON.parse(runNode(SUPERVISOR, [
    'enqueue', '--run', runDir, '--task', 'task-held', '--json',
  ]));
  assert.equal(enqueueResult.enqueued, true);

  // Capture the fixture's process set while it is recorded in the manifest:
  // the live supervisor and task pids plus the task's process group.
  const observed = await waitForCondition(() => {
    const m = JSON.parse(readFileSync(manifestPath, 'utf8'));
    const state = m.tasks['task-held'];
    return Number.isInteger(state?.pid)
      ? { supervisorPid: m.supervisorPid, taskPid: state.pid, taskPgid: state.pgid ?? null }
      : null;
  }, 8_000);
  assert.equal(observed.supervisorPid, supervisorPid);

  // Close the run
  runNode(SUPERVISOR, ['close', '--run', runDir]);

  // Reject additions after close
  const afterCloseSpec = join(root, 'after_close.json');
  writeFileSync(afterCloseSpec, JSON.stringify({ tasks: [task('late-task')] }), 'utf8');
  const addAfterCloseError = runNodeThrows(SUPERVISOR, ['add', '--run', runDir, '--spec', afterCloseSpec]);
  assert.match(addAfterCloseError, /closed run|already completed/);

  const enqueueAfterCloseError = runNodeThrows(SUPERVISOR, ['enqueue', '--run', runDir, '--spec', afterCloseSpec]);
  assert.match(enqueueAfterCloseError, /closed run|already completed/);

  // Wait for run to drain and complete
  const completed = await waitForFileChange(runDir, () => {
    const m = JSON.parse(readFileSync(manifestPath, 'utf8'));
    return m.status === 'completed' ? m : null;
  });
  assert.equal(completed.status, 'completed');
  assert.equal(completed.tasks['task-held'].status, 'completed');
  // The completed manifest still names the same process set the run owned.
  assert.equal(completed.supervisorPid, supervisorPid);
  assert.equal(completed.tasks['task-held'].pid, observed.taskPid);
  assert.equal(completed.tasks['task-held'].pgid ?? null, observed.taskPgid);

  // A completed run leaves no process behind: the supervisor, the task pid, and
  // the task's process group must all be gone before teardown sweeps.
  const survivors = () => {
    const alive = [];
    if (processIsAlive(supervisorPid)) {
      alive.push(`supervisor pid ${supervisorPid}: ${processCommand(supervisorPid).slice(0, 400)}`);
    }
    if (processIsAlive(observed.taskPid)) {
      alive.push(`task pid ${observed.taskPid}: ${processCommand(observed.taskPid).slice(0, 400)}`);
    }
    if (observed.taskPgid != null) {
      for (const member of groupMembers(observed.taskPgid)) {
        alive.push(`task group ${observed.taskPgid} member pid ${member.pid}: ${member.command.slice(0, 400)}`);
      }
    }
    return alive;
  };
  try {
    await waitForCondition(() => (survivors().length === 0 ? true : null), 5_000);
  } catch {
    assert.fail(`a completed run left a process behind: ${survivors().join('; ')}`);
  }
  const sweep = sweepOrphanedFixtures({ root: tmpdir(), prefix: basename(root), dryRun: true });
  assert.ok(sweep.scanned > 0, 'the dry-run sweep inspected this fixture manifest');
  assert.deepEqual(
    sweep.reaped,
    [],
    `a completed run left a reapable process: ${sweep.reaped.map((entry) => `${entry.pid}@${entry.command ?? ''}`).join(', ')}`,
  );
});

test('Sanad fixture writing G2 events: intervention and resuming states wake default watch-once, session identity recorded', async () => {
  const root = mkdtempSync(join(tmpdir(), 'delegate-sanad-fixture-test-'));
  const workspace = join(root, 'worktree');
  const runDir = join(root, 'run');
  const outDir = join(root, 'task_out');
  const briefFile = join(root, 'brief.txt');
  const config = join(root, 'config');
  mkdirSync(workspace, { recursive: true });
  mkdirSync(outDir, { recursive: true });
  mkdirSync(config, { recursive: true });
  writeFileSync(briefFile, 'Test Sanad brief', 'utf8');

  const mockSanad = join(root, 'mock_sanad.mjs');
  writeFileSync(mockSanad, `
    import {appendFileSync, mkdirSync, writeFileSync} from 'node:fs';
    import {dirname, resolve} from 'node:path';

    const args = process.argv.slice(2);
    let outDir = '';
    let execRoot = '';
    for (let i = 0; i < args.length; i++) {
      if (args[i] === '--out-dir' || args[i] === '-o') outDir = args[i + 1];
      if (args[i] === '--execution-root') execRoot = args[i + 1];
    }
    const eventsPath = resolve(outDir, 'events.jsonl');
    const resultPath = resolve(outDir, 'result.json');
    mkdirSync(dirname(eventsPath), {recursive:true});

    // 1. Initial running event
    appendFileSync(eventsPath, JSON.stringify({
      timestamp: new Date().toISOString(),
      type: 'running',
      session_id: 'ses_sanad_42',
      data: { workspace_id: 'ws_logical', execution_root: execRoot }
    }) + '\\n');

    setTimeout(() => {
      // 2. Needs input event
      appendFileSync(eventsPath, JSON.stringify({
        timestamp: new Date().toISOString(),
        type: 'needs_input',
        session_id: 'ses_sanad_42',
        data: {
          kind: 'needs_input',
          request_id: 'req-input-1',
          questions: [{ question: 'Confirm?' }],
          secret: 'must-not-reach-supervisor-journal',
          provider_payload: { internal: true }
        }
      }) + '\\n');

      setTimeout(() => {
        // 3. Resumed event
        appendFileSync(eventsPath, JSON.stringify({
          timestamp: new Date().toISOString(),
          type: 'resumed',
          session_id: 'ses_sanad_42',
          data: { status: 'running' }
        }) + '\\n');

        setTimeout(() => {
          // 4. Needs permission event
          appendFileSync(eventsPath, JSON.stringify({
            timestamp: new Date().toISOString(),
            type: 'needs_permission',
            session_id: 'ses_sanad_42',
            data: { kind: 'needs_permission', request_id: 'req-perm-1', tool: 'shell_execute' }
          }) + '\\n');

          setTimeout(() => {
            // 5. Second resumed event
            appendFileSync(eventsPath, JSON.stringify({
              timestamp: new Date().toISOString(),
              type: 'resumed',
              session_id: 'ses_sanad_42',
              data: { status: 'running' }
            }) + '\\n');

            setTimeout(() => {
              // 6. Terminal result and completed event
              writeFileSync(resultPath, JSON.stringify({
                "$schema": "https://sanad.dev/schemas/run-result-v1.json",
                "version": "1.0.0",
                "session_id": "ses_sanad_42",
                "workspace_id": "ws_logical",
                "execution_root": execRoot,
                "status": "completed",
                "exit_code": 0
              }));
              appendFileSync(eventsPath, JSON.stringify({
                timestamp: new Date().toISOString(),
                type: 'completed',
                session_id: 'ses_sanad_42',
                data: { session_id: 'ses_sanad_42', status: 'completed', exit_code: 0 }
              }) + '\\n');
              process.exit(0);
            }, 100);
          }, 100);
        }, 100);
      }, 100);
    }, 100);
  `, 'utf8');

  const sanadBinary = createSanadWrapper(root, mockSanad);

  const spec = join(root, 'tasks.json');
  writeFileSync(spec, JSON.stringify({
    tasks: [{
      id: 'sanad-task-1',
      implementer: 'sanad',
      workspace,
      command: sanadBinary,
      args: [
        'run',
        '--brief-file', briefFile,
        '--workspace', 'ws_logical',
        '--out-dir', outDir,
        '--events',
      ],
      resultPath: join(outDir, 'result.json'),
      timelinePath: join(outDir, 'events.jsonl'),
      timelineFormat: 'jsonl',
    }],
  }), 'utf8');

  const env = { ...process.env, XDG_CONFIG_HOME: config };
  runNode(SUPERVISOR, ['start', '--spec', spec, '--run-dir', runDir, '--max-concurrency', '1'], env);

  // 1. watch-once wakes up on needs_input
  const event1 = JSON.parse(runNode(WATCH_ONCE, ['--run', runDir, '--since', '0'], env));
  assert.equal(event1.taskId, 'sanad-task-1');
  assert.equal(event1.to, 'needs_input');
  assert.equal(event1.sessionId, 'ses_sanad_42');
  assert.equal(event1.requestId, 'req-input-1');
  assert.deepEqual(event1.intervention, {
    kind: 'needs_input',
    request_id: 'req-input-1',
    questions: [{ question: 'Confirm?' }],
  });
  assert.equal(JSON.stringify(event1).includes('must-not-reach'), false);
  assert.equal(JSON.stringify(event1).includes('provider_payload'), false);

  // 2. watch-once surfaces the meaningful resuming transition.
  const event2 = JSON.parse(runNode(WATCH_ONCE, ['--run', runDir, '--since', String(event1.seq)], env));
  assert.equal(event2.taskId, 'sanad-task-1');
  assert.equal(event2.to, 'resuming');

  // 3. The next intervention remains observable.
  const event3 = JSON.parse(runNode(WATCH_ONCE, ['--run', runDir, '--since', String(event2.seq)], env));
  assert.equal(event3.taskId, 'sanad-task-1');
  assert.equal(event3.to, 'needs_permission');
  assert.equal(event3.sessionId, 'ses_sanad_42');
  assert.equal(event3.requestId, 'req-perm-1');

  // 4. A second resume and the eventual terminal state are distinct wakes.
  const event4 = JSON.parse(runNode(WATCH_ONCE, ['--run', runDir, '--since', String(event3.seq)], env));
  assert.equal(event4.to, 'resuming');
  const event5 = JSON.parse(runNode(WATCH_ONCE, ['--run', runDir, '--since', String(event4.seq)], env));
  assert.equal(event5.taskId, 'sanad-task-1');
  assert.equal(event5.to, 'completed');

  const supervisorEvents = readFileSync(join(runDir, 'events.jsonl'), 'utf8')
    .trim()
    .split(/\r?\n/)
    .map((line) => JSON.parse(line));
  assert.equal(supervisorEvents.filter((event) => event.to === 'needs_input').length, 1);
  assert.equal(supervisorEvents.filter((event) => event.to === 'needs_permission').length, 1);

  runNode(SUPERVISOR, ['close', '--run', runDir, '--wait'], env);

  // Verify identity registry recorded Sanad session_id
  const identity = JSON.parse(runNode(SUPERVISOR, ['identity', '--workspace', workspace], env));
  assert.equal(identity.sanad.sessionId, 'ses_sanad_42');
});

test('isolated workspaces do not collide across concurrent Sanad tasks', async () => {
  const root = realpathSync(mkdtempSync(join(tmpdir(), 'delegate-collision-test-')));
  const worktreeA = join(root, 'worktree-a');
  const worktreeB = join(root, 'worktree-b');
  const outA = join(root, 'out-a');
  const outB = join(root, 'out-b');
  const briefA = join(root, 'brief-a.txt');
  const briefB = join(root, 'brief-b.txt');
  const runDir = join(root, 'run');
  mkdirSync(worktreeA, { recursive: true });
  mkdirSync(worktreeB, { recursive: true });
  mkdirSync(outA, { recursive: true });
  mkdirSync(outB, { recursive: true });
  writeFileSync(briefA, 'Brief A', 'utf8');
  writeFileSync(briefB, 'Brief B', 'utf8');
  // The same-root fvm source-development task validates its source entry
  // point relative to the spawn working directory (task workspace here).
  mkdirSync(join(worktreeA, 'agent', 'bin'), { recursive: true });
  writeFileSync(
    join(worktreeA, 'agent', 'bin', 'sanad_agent.dart'),
    '// fixture entry point\n',
    'utf8',
  );

  const mockScript = join(root, 'mock_fast.mjs');
  writeFileSync(mockScript, `
    import {appendFileSync, mkdirSync, writeFileSync} from 'node:fs';
    import {dirname, resolve} from 'node:path';
    const args = process.argv.slice(2);
    let outDir = '';
    let execRoot = '';
    for (let i = 0; i < args.length; i++) {
      if (args[i] === '--out-dir') outDir = args[i + 1];
      if (args[i] === '--execution-root') execRoot = args[i + 1];
    }
    const resPath = resolve(outDir, 'result.json');
    const evPath = resolve(outDir, 'events.jsonl');
    mkdirSync(dirname(resPath), {recursive:true});
    writeFileSync(resPath, JSON.stringify({
      status: 'completed',
      exit_code: 0,
      execution_root: execRoot,
      spawned_cwd: process.cwd(),
    }));
    appendFileSync(evPath, JSON.stringify({type: 'completed', status: 'completed'}) + '\\n');
    process.exit(0);
  `, 'utf8');

  const sanadBin = createSanadWrapper(root, mockScript);
  const fvmBin = createFvmWrapper(root, mockScript);

  const spec = join(root, 'tasks.json');
  writeFileSync(spec, JSON.stringify({
    tasks: [
      {
        id: 'task-a',
        implementer: 'sanad',
        workspace: worktreeA,
        command: fvmBin,
        args: ['dart', 'run', 'agent/bin/sanad_agent.dart', 'run', '--brief-file', briefA, '--workspace', 'create', '--execution-root', worktreeA, '--out-dir', outA, '--events'],
      },
      {
        id: 'task-b',
        implementer: 'sanad',
        workspace: worktreeB,
        command: sanadBin,
        args: ['run', '--brief-file', briefB, '--workspace', 'ws-shared-logical', '--execution-root', worktreeB, '--out-dir', outB, '--events'],
      },
    ],
  }), 'utf8');

  runNode(SUPERVISOR, ['start', '--spec', spec, '--run-dir', runDir, '--max-concurrency', '2']);

  const ev1 = JSON.parse(runNode(WATCH_ONCE, ['--run', runDir, '--since', '0']));
  assert.equal(ev1.to, 'completed');
  const ev2 = JSON.parse(runNode(WATCH_ONCE, ['--run', runDir, '--since', String(ev1.seq)]));
  assert.equal(ev2.to, 'completed');

  const resA = JSON.parse(readFileSync(join(outA, 'result.json'), 'utf8'));
  const resB = JSON.parse(readFileSync(join(outB, 'result.json'), 'utf8'));
  assert.equal(resA.execution_root, worktreeA);
  assert.equal(resB.execution_root, worktreeB);
  // Normal same-root compatibility: without sourceRoot the fvm task spawns
  // from its task workspace, which is also where its source entry lives.
  assert.equal(resolve(resA.spawned_cwd), resolve(worktreeA));

  runNode(SUPERVISOR, ['close', '--run', runDir]);
});

test('an added spec may not keep another task\'s paths', () => {
  const root = realpathSync(mkdtempSync(join(tmpdir(), 'delegate-path-owner-test-')));
  const worktreeA = join(root, 'worktree-a');
  const worktreeB = join(root, 'worktree-b');
  const sourceRoot = join(root, 'source-root');
  const outA = join(root, 'out-a');
  const outB = join(root, 'out-b');
  for (const dir of [worktreeA, worktreeB, sourceRoot, outA, outB]) mkdirSync(dir, { recursive: true });
  const briefA = join(root, 'brief-a.md');
  const briefB = join(outB, 'brief.md');
  const deltaA = join(outA, 'delta.md');
  writeFileSync(briefA, 'Brief A', 'utf8');
  writeFileSync(briefB, 'Brief B', 'utf8');
  writeFileSync(deltaA, 'Delta A', 'utf8');

  // Validation exits the process on the first violation, so every case runs in
  // a child process: an accepted spec is proven by its printed task ids and a
  // rejected one by the message it wrote.
  const probe = join(root, 'validate.mjs');
  writeFileSync(probe, `
    const { validateSpec } = await import(${JSON.stringify(join(SKILL, 'scripts', 'supervisor-spec.mjs'))});
    const tasks = validateSpec(JSON.parse(process.env.SPEC), JSON.parse(process.env.EXISTING));
    process.stdout.write(JSON.stringify(tasks.map((task) => task.id)));
  `, 'utf8');
  const runProbe = (spec, existing = null) => ({ ...process.env, SPEC: JSON.stringify(spec), EXISTING: JSON.stringify(existing) });
  const validate = (spec, existing = null) => runNode(probe, [], runProbe(spec, existing));

  // task-a already owns its checkout, its spawn root and its artifact folder.
  const existingTasks = {
    'task-a': {
      id: 'task-a',
      workspace: worktreeA,
      spawnCwd: sourceRoot,
      briefPath: briefA,
      resultPath: join(outA, 'result.json'),
      timelinePath: join(outA, 'events.jsonl'),
    },
  };
  const derived = (overrides = {}) => {
    const workspace = overrides.workspace ?? worktreeB;
    return {
      id: overrides.id ?? 'task-b',
      implementer: 'claude',
      workspace,
      command: 'claude',
      args: [
        '--brief', overrides.brief ?? briefB,
        '--cd', workspace,
        '--out-dir', overrides.outDir ?? outB,
      ],
    };
  };
  const rejectsSpec = (spec, pattern) => assert.match(
    runNodeThrows(probe, [], runProbe(spec, existingTasks)),
    pattern,
  );
  const rejects = (task, pattern) => rejectsSpec({ tasks: [task] }, pattern);

  // Every task-specific path of a copied spec is refused.
  rejects(derived({ workspace: worktreeA }), /task-b workspace .* belongs to task task-a \(workspace/);
  rejects(derived({ workspace: sourceRoot }), /belongs to task task-a \(execution root/);
  rejects(derived({ outDir: outA }), /belongs to task task-a/);
  rejects(derived({ brief: briefA }), /task-b brief .* belongs to task task-a \(brief/);
  rejects(derived({ brief: deltaA }), /task-b brief .* belongs to task task-a \(out-dir/);

  // A task that resets every path validates, and a second task of the same
  // submitted batch may not reuse the first one's paths either.
  assert.equal(validate({ tasks: [derived()] }, existingTasks), '["task-b"]');
  rejectsSpec({ tasks: [derived(), derived({ id: 'task-c' })] }, /task-c .* belongs to task task-b/);
  // A whole start spec is composed deliberately and keeps its current freedom.
  assert.equal(validate({ tasks: [derived({ workspace: worktreeA })] }), '["task-b"]');
});

test('add on a live run rejects another task\'s paths, including a continued task\'s current brief', async () => {
  const root = realpathSync(mkdtempSync(join(tmpdir(), 'delegate-add-path-guard-test-')));
  const config = join(root, 'config');
  mkdirSync(config, { recursive: true });
  const env = { ...process.env, XDG_CONFIG_HOME: config };

  const worktreeA = join(root, 'worktree-a');
  const worktreeB = join(root, 'worktree-b');
  const outA = join(root, 'out-a');
  const outB = join(root, 'out-b');
  for (const dir of [worktreeA, worktreeB, outA, outB]) mkdirSync(dir, { recursive: true });
  const briefA = join(root, 'brief-a.md');
  const briefB = join(root, 'brief-b.md');
  const deltaBrief = join(root, 'delta-brief.md');
  for (const [path, text] of [[briefA, 'Brief A'], [briefB, 'Brief B'], [deltaBrief, 'Delta']]) {
    writeFileSync(path, text, 'utf8');
  }

  // The mock writes the artifacts its out-dir declares, so task-a reaches a
  // terminal status and `continue` becomes legal.
  const mockSanad = join(root, 'mock-sanad.mjs');
  writeFileSync(mockSanad, `
    import {mkdirSync, writeFileSync, appendFileSync} from 'node:fs';
    import {dirname, resolve} from 'node:path';
    const args = process.argv.slice(2);
    let outDir = '';
    for (let i = 0; i < args.length; i++) if (args[i] === '--out-dir') outDir = args[i + 1];
    const resPath = resolve(outDir, 'result.json');
    mkdirSync(dirname(resPath), {recursive:true});
    writeFileSync(resPath, JSON.stringify({status:'completed', exit_code:0}));
    appendFileSync(resolve(outDir, 'events.jsonl'), JSON.stringify({type:'completed', status:'completed'}) + '\\\\n');
    process.exit(0);
  `, 'utf8');
  const sanadBin = createSanadWrapper(root, mockSanad);

  const runDir = join(root, 'run');
  const startSpec = join(root, 'start.json');
  writeFileSync(startSpec, JSON.stringify({ tasks: [{
    id: 'task-a',
    implementer: 'sanad',
    workspace: worktreeA,
    command: sanadBin,
    args: ['run', '--brief-file', briefA, '--workspace', 'ws-a', '--execution-root', worktreeA, '--out-dir', outA],
  }] }), 'utf8');
  runNode(SUPERVISOR, ['start', '--spec', startSpec, '--run-dir', runDir], env);
  await waitForFileChange(runDir, () => {
    const manifest = JSON.parse(readFileSync(join(runDir, 'manifest.json'), 'utf8'));
    return manifest.tasks['task-a']?.status === 'completed' ? manifest : null;
  }, 15_000);

  const derived = (overrides = {}) => {
    const workspace = overrides.workspace ?? worktreeB;
    return {
      id: 'task-b',
      implementer: 'sanad',
      workspace,
      command: sanadBin,
      args: [
        'run',
        '--brief-file', overrides.brief ?? briefB,
        '--workspace', 'ws-b',
        '--execution-root', workspace,
        '--out-dir', overrides.outDir ?? outB,
      ],
    };
  };
  const addSpec = join(root, 'add.json');
  const add = (task) => {
    writeFileSync(addSpec, JSON.stringify({ tasks: [task] }), 'utf8');
    return runNodeThrows(SUPERVISOR, ['add', '--run', runDir, '--spec', addSpec], env);
  };

  // The CLI wiring, not just validateSpec: a live manifest rejects a copied
  // workspace and names both tasks.
  assert.match(add(derived({ workspace: worktreeA })), /task-b workspace .* belongs to task task-a \(workspace/);

  // `continue` replaces task-a's brief, and the manifest records the new
  // owner: the delta brief is now task-a's, so a derived spec may not keep it.
  runNode(SUPERVISOR, ['continue', '--run', runDir, '--task', 'task-a', '--brief-file', deltaBrief], env);
  await waitForFileChange(runDir, () => {
    const manifest = JSON.parse(readFileSync(join(runDir, 'manifest.json'), 'utf8'));
    return manifest.tasks['task-a']?.attempt === 2 && manifest.tasks['task-a']?.status === 'completed'
      ? manifest
      : null;
  }, 20_000);
  assert.match(add(derived({ brief: deltaBrief })), /task-b brief .* belongs to task task-a \(brief/);
  assert.equal(
    JSON.parse(readFileSync(join(runDir, 'manifest.json'), 'utf8')).tasks['task-a'].briefPath,
    deltaBrief,
  );

  runNode(SUPERVISOR, ['close', '--run', runDir], env);
});

test('validation rejects malformed Sanad specs without confusing workspace IDs for commands', () => {
  const root = mkdtempSync(join(tmpdir(), 'delegate-val-test-'));
  const workspace = join(root, 'workspace');
  const outDir = join(root, 'out');
  const brief = join(root, 'brief.txt');
  mkdirSync(workspace, { recursive: true });
  mkdirSync(outDir, { recursive: true });
  writeFileSync(brief, 'Brief', 'utf8');

  const sanadBin = createSanadWrapper(root, join(root, 'mock.mjs'));

  const validate = (taskOverrides) => {
    const spec = join(root, `spec_${Math.random().toString(36).slice(2)}.json`);
    const runDir = join(root, `run_${Math.random().toString(36).slice(2)}`);
    writeFileSync(spec, JSON.stringify({
      tasks: [{
        id: 'val-task',
        implementer: 'sanad',
        workspace,
        command: sanadBin,
        args: ['run', '--brief-file', brief, '--workspace', 'ws-valid', '--execution-root', workspace, '--out-dir', outDir, '--events'],
        resultPath: join(outDir, 'result.json'),
        timelinePath: join(outDir, 'events.jsonl'),
        timelineFormat: 'jsonl',
        ...taskOverrides,
      }],
    }), 'utf8');
    return runNodeThrows(SUPERVISOR, ['start', '--spec', spec, '--run-dir', runDir]);
  };

  // 1. Unknown implementer
  assert.match(validate({ implementer: 'unknown' }), /unsupported implementer/);

  // 2. Shell metacharacters
  assert.match(validate({ command: `${sanadBin}; rm -rf` }), /shell metacharacters/);

  // 3. Credentials in argv
  assert.match(validate({ args: ['run', '--brief-file', brief, '--workspace', 'ws', '--execution-root', workspace, '--out-dir', outDir, '--api-key=secret123'] }), /credentials/);

  // 4. Missing both targeting modes
  assert.match(validate({ args: ['run', '--brief-file', brief, '--out-dir', outDir] }), /requires --workspace or --execution-root/);

  // 5. execution-root-only mode requires an absolute path
  assert.match(validate({ args: ['run', '--brief-file', brief, '--execution-root', 'relative-root', '--out-dir', outDir] }), /must be an absolute path/);

  // 6. execution-root-only mode must match task.workspace
  assert.match(validate({ args: ['run', '--brief-file', brief, '--execution-root', root, '--out-dir', outDir] }), /must match task workspace/);

  // 7. Workspace identity does not weaken the execution-root boundary
  assert.match(validate({
    args: ['run', '--brief-file', brief, '--workspace', 'ws', '--execution-root', 'relative-root', '--out-dir', outDir],
    resultPath: join(root, 'other', 'result.json'),
  }), /--execution-root must be an absolute path/);

  // 8. Result path mismatch
  assert.match(validate({ resultPath: join(root, 'other', 'result.json') }), /resultPath must match/);

  // 9. Duplicate semantic flags are ambiguous and fail closed
  assert.match(validate({
    args: ['run', '--brief-file', brief, '--workspace', 'ws-a', '-w', 'ws-b', '--execution-root', workspace, '--out-dir', outDir],
  }), /duplicate --workspace/);

  // 10. A following option is not accepted as a missing semantic value
  assert.match(validate({
    args: ['run', '--brief-file', brief, '--workspace', '--execution-root', workspace, '--out-dir', outDir],
  }), /--workspace requires a value/);
});

test('sanad sourceRoot separates the source checkout from the delegated execution root', async () => {
  const root = realpathSync(mkdtempSync(join(tmpdir(), 'delegate-sourceroot-test-')));
  const sourceCheckout = join(root, 'source-checkout');
  const worktree = join(root, 'target-worktree');
  const outDir = join(root, 'task-out');
  const briefFile = join(root, 'brief.txt');
  const runDir = join(root, 'run');
  mkdirSync(join(sourceCheckout, 'agent', 'bin'), { recursive: true });
  mkdirSync(worktree, { recursive: true });
  mkdirSync(outDir, { recursive: true });
  writeFileSync(briefFile, 'Brief', 'utf8');
  writeFileSync(
    join(sourceCheckout, 'agent', 'bin', 'sanad_agent.dart'),
    '// fixture entry point\n',
    'utf8',
  );

  const mockScript = join(root, 'mock_fvm.mjs');
  writeFileSync(mockScript, `
    import {mkdirSync, writeFileSync} from 'node:fs';
    import {dirname, resolve} from 'node:path';
    const args = process.argv.slice(2);
    let outDir = '';
    let execRoot = '';
    for (let i = 0; i < args.length; i++) {
      if (args[i] === '--out-dir') outDir = args[i + 1];
      if (args[i] === '--execution-root') execRoot = args[i + 1];
    }
    const resPath = resolve(outDir, 'result.json');
    mkdirSync(dirname(resPath), {recursive:true});
    writeFileSync(resPath, JSON.stringify({
      status: 'completed',
      exit_code: 0,
      execution_root: execRoot,
      spawned_cwd: process.cwd(),
    }));
    process.exit(0);
  `, 'utf8');
  const fvmBin = createFvmWrapper(root, mockScript);

  const spec = join(root, 'tasks.json');
  writeFileSync(spec, JSON.stringify({
    tasks: [{
      id: 'source-root-task',
      implementer: 'sanad',
      workspace: worktree,
      sourceRoot: sourceCheckout,
      command: fvmBin,
      args: [
        'dart', 'run', 'agent/bin/sanad_agent.dart', 'run',
        '--brief-file', briefFile,
        '--workspace', 'ws-logical',
        '--execution-root', worktree,
        '--out-dir', outDir,
        '--events',
      ],
      resultPath: join(outDir, 'result.json'),
      timelinePath: join(outDir, 'events.jsonl'),
      timelineFormat: 'jsonl',
    }],
  }), 'utf8');

  runNode(SUPERVISOR, ['start', '--spec', spec, '--run-dir', runDir, '--max-concurrency', '1']);

  const event = JSON.parse(runNode(WATCH_ONCE, ['--run', runDir, '--since', '0']));
  assert.equal(event.to, 'completed');

  const result = JSON.parse(readFileSync(join(outDir, 'result.json'), 'utf8'));
  assert.equal(result.execution_root, worktree);
  // The CLI process is spawned from the source checkout, not the execution root.
  assert.equal(resolve(result.spawned_cwd), resolve(sourceCheckout));

  const manifest = JSON.parse(readFileSync(join(runDir, 'manifest.json'), 'utf8'));
  // The logical workspace and execution root stay untouched while the spawn
  // root is decoupled and observable.
  assert.equal(manifest.tasks['source-root-task'].workspace, worktree);
  assert.equal(resolve(manifest.tasks['source-root-task'].spawnCwd), resolve(sourceCheckout));
  assert.equal(manifest.tasks['source-root-task'].sourceRoot, sourceCheckout);

  runNode(SUPERVISOR, ['close', '--run', runDir]);
});

test('sanad root-only targeting with a separate sourceRoot validates the execution root', async () => {
  const root = realpathSync(mkdtempSync(join(tmpdir(), 'delegate-rootonly-test-')));
  const sourceCheckout = join(root, 'source-checkout');
  const worktree = join(root, 'target-worktree');
  const outDir = join(root, 'task-out');
  const briefFile = join(root, 'brief.txt');
  const runDir = join(root, 'run');
  mkdirSync(join(sourceCheckout, 'agent', 'bin'), { recursive: true });
  mkdirSync(worktree, { recursive: true });
  mkdirSync(outDir, { recursive: true });
  writeFileSync(briefFile, 'Brief', 'utf8');
  writeFileSync(
    join(sourceCheckout, 'agent', 'bin', 'sanad_agent.dart'),
    '// fixture entry point\n',
    'utf8',
  );

  const mockScript = join(root, 'mock_root_only.mjs');
  writeFileSync(mockScript, `
    import {mkdirSync, writeFileSync} from 'node:fs';
    import {dirname, resolve} from 'node:path';
    const args = process.argv.slice(2);
    let outDir = '';
    let execRoot = '';
    for (let i = 0; i < args.length; i++) {
      if (args[i] === '--out-dir') outDir = args[i + 1];
      if (args[i] === '--execution-root') execRoot = args[i + 1];
    }
    const resPath = resolve(outDir, 'result.json');
    mkdirSync(dirname(resPath), {recursive:true});
    writeFileSync(resPath, JSON.stringify({
      status: 'completed',
      exit_code: 0,
      execution_root: execRoot,
      spawned_cwd: process.cwd(),
    }));
    process.exit(0);
  `, 'utf8');
  const fvmBin = createFvmWrapper(root, mockScript);

  const spec = join(root, 'tasks.json');
  writeFileSync(spec, JSON.stringify({
    tasks: [{
      id: 'root-only-task',
      implementer: 'sanad',
      workspace: worktree,
      sourceRoot: sourceCheckout,
      command: fvmBin,
      args: [
        'dart', 'run', 'agent/bin/sanad_agent.dart', 'run',
        '--brief-file', briefFile,
        '--execution-root', worktree,
        '--out-dir', outDir,
        '--events',
      ],
      resultPath: join(outDir, 'result.json'),
      timelinePath: join(outDir, 'events.jsonl'),
      timelineFormat: 'jsonl',
    }],
  }), 'utf8');

  runNode(SUPERVISOR, ['start', '--spec', spec, '--run-dir', runDir, '--max-concurrency', '1']);

  const event = JSON.parse(runNode(WATCH_ONCE, ['--run', runDir, '--since', '0']));
  assert.equal(event.to, 'completed');

  const result = JSON.parse(readFileSync(join(outDir, 'result.json'), 'utf8'));
  assert.equal(result.execution_root, worktree);
  assert.equal(resolve(result.spawned_cwd), resolve(sourceCheckout));

  runNode(SUPERVISOR, ['close', '--run', runDir]);
});

test('sanad sourceRoot validation fails closed on missing roots, entries, and wrong invocation forms', () => {
  const root = mkdtempSync(join(tmpdir(), 'delegate-sourceval-test-'));
  const worktree = join(root, 'workspace');
  const outDir = join(root, 'out');
  const brief = join(root, 'brief.txt');
  const emptySource = join(root, 'empty-source');
  mkdirSync(worktree, { recursive: true });
  mkdirSync(outDir, { recursive: true });
  mkdirSync(emptySource, { recursive: true });
  writeFileSync(brief, 'Brief', 'utf8');

  const sanadBin = createSanadWrapper(root, join(root, 'mock.mjs'));
  const fvmBin = createFvmWrapper(root, join(root, 'mock.mjs'));

  const validate = (taskOverrides) => {
    const spec = join(root, `spec_${Math.random().toString(36).slice(2)}.json`);
    const runDir = join(root, `run_${Math.random().toString(36).slice(2)}`);
    writeFileSync(spec, JSON.stringify({
      tasks: [{
        id: 'src-val-task',
        implementer: 'sanad',
        workspace: worktree,
        command: sanadBin,
        args: ['run', '--brief-file', brief, '--workspace', 'ws-valid', '--execution-root', worktree, '--out-dir', outDir, '--events'],
        resultPath: join(outDir, 'result.json'),
        timelinePath: join(outDir, 'events.jsonl'),
        timelineFormat: 'jsonl',
        ...taskOverrides,
      }],
    }), 'utf8');
    return runNodeThrows(SUPERVISOR, ['start', '--spec', spec, '--run-dir', runDir]);
  };

  // 1. sourceRoot must be an existing directory
  assert.match(validate({
    sourceRoot: join(root, 'missing-source'),
    command: fvmBin,
    args: ['dart', 'run', 'agent/bin/sanad_agent.dart', 'run', '--brief-file', brief, '--execution-root', worktree, '--out-dir', outDir],
  }), /sourceRoot must be an existing directory/);

  // 2. sourceRoot must contain the requested source entry point
  assert.match(validate({
    sourceRoot: emptySource,
    command: fvmBin,
    args: ['dart', 'run', 'agent/bin/sanad_agent.dart', 'run', '--brief-file', brief, '--execution-root', worktree, '--out-dir', outDir],
  }), /source entry point not found/);

  // 3. Same-root fvm invocation fails closed when the workspace lacks the entry point
  assert.match(validate({
    command: fvmBin,
    args: ['dart', 'run', 'agent/bin/sanad_agent.dart', 'run', '--brief-file', brief, '--execution-root', worktree, '--out-dir', outDir],
  }), /source entry point not found/);

  // 4. sourceRoot is rejected for the installed sanad binary
  assert.match(validate({ sourceRoot: emptySource }), /sourceRoot is only valid for the fvm/);

  // 5. sourceRoot is rejected for non-sanad implementers
  assert.match(validate({
    implementer: 'opencode',
    sourceRoot: emptySource,
    workspace: worktree,
    command: process.execPath,
    args: ['-e', 'process.exit(0)'],
    resultPath: join(outDir, 'result.json'),
    timelinePath: join(outDir, 'events.jsonl'),
    timelineFormat: 'jsonl',
  }), /sourceRoot is only valid for sanad/);

  // 6. Nested consumer entry layout resolves relative to the sourceRoot
  const nestedSource = join(root, 'vendor', 'sanad-agent');
  mkdirSync(join(nestedSource, 'agent', 'bin'), { recursive: true });
  writeFileSync(
    join(nestedSource, 'agent', 'bin', 'sanad_agent.dart'),
    '// fixture entry point\n',
    'utf8',
  );
  const nestedMock = join(root, 'nested_ok.mjs');
  writeFileSync(nestedMock, `
    import {mkdirSync, writeFileSync} from 'node:fs';
    import {dirname, resolve} from 'node:path';
    const args = process.argv.slice(2);
    let outDir = '';
    for (let i = 0; i < args.length; i++) {
      if (args[i] === '--out-dir') outDir = args[i + 1];
    }
    const resPath = resolve(outDir, 'result.json');
    mkdirSync(dirname(resPath), {recursive:true});
    writeFileSync(resPath, JSON.stringify({status: 'completed', exit_code: 0}));
    process.exit(0);
  `, 'utf8');
  const nestedFvm = createFvmWrapper(root, nestedMock);
  const nestedSpec = join(root, 'nested_ok_spec.json');
  const nestedRun = join(root, 'nested_run');
  writeFileSync(
    nestedSpec,
    JSON.stringify({
      tasks: [{
        id: 'nested-ok',
        implementer: 'sanad',
        workspace: worktree,
        sourceRoot: nestedSource,
        command: nestedFvm,
        args: ['dart', 'run', 'agent/bin/sanad_agent.dart', 'run', '--brief-file', brief, '--execution-root', worktree, '--out-dir', outDir, '--events'],
        resultPath: join(outDir, 'result.json'),
        timelinePath: join(outDir, 'events.jsonl'),
        timelineFormat: 'jsonl',
      }],
    }),
    'utf8',
  );
  runNode(SUPERVISOR, ['start', '--spec', nestedSpec, '--run-dir', nestedRun, '--max-concurrency', '1']);
  const nestedEvent = JSON.parse(runNode(WATCH_ONCE, ['--run', nestedRun, '--since', '0']));
  assert.equal(nestedEvent.to, 'completed');
  const nestedResult = JSON.parse(readFileSync(join(outDir, 'result.json'), 'utf8'));
  assert.equal(nestedResult.status, 'completed');
  runNode(SUPERVISOR, ['close', '--run', nestedRun]);
});

test('sanad custom Home propagation injects --home and fails closed on ambiguity', async () => {
  // Canonical root: macOS tmpdir is a /var -> /private/var symlink and the
  // supervisor records canonical workspaces.
  const root = realpathSync(mkdtempSync(join(tmpdir(), 'delegate-home-test-')));
  const worktree = join(root, 'target-worktree');
  const customHome = join(root, 'managed-home');
  const outDir = join(root, 'task-out');
  const briefFile = join(root, 'brief.txt');
  const runDir = join(root, 'run');
  mkdirSync(worktree, { recursive: true });
  mkdirSync(customHome, { recursive: true });
  mkdirSync(outDir, { recursive: true });
  writeFileSync(briefFile, 'Brief', 'utf8');

  // Mock sanad records the full argument vector it received. No token is ever
  // part of the spec; this proves the detached worker attached to the declared
  // custom Home without starting a second runtime.
  const mockScript = join(root, 'mock_home.mjs');
  writeFileSync(mockScript, `
    import {appendFileSync, mkdirSync, writeFileSync} from 'node:fs';
    import {dirname, resolve} from 'node:path';
    const args = process.argv.slice(2);
    let outDir = '';
    let home = null;
    for (let i = 0; i < args.length; i++) {
      if (args[i] === '--out-dir') outDir = args[i + 1];
      if (args[i] === '--home') home = args[i + 1];
    }
    const resPath = resolve(outDir, 'result.json');
    const evPath = resolve(outDir, 'events.jsonl');
    mkdirSync(dirname(resPath), {recursive:true});
    writeFileSync(resPath, JSON.stringify({
      status: 'completed', exit_code: 0, home, argv: args,
      envHome: process.env.SANAD_HOME ?? null,
      envStateHome: process.env.SANAD_STATE_HOME ?? null,
    }));
    appendFileSync(evPath, JSON.stringify({type: 'completed', status: 'completed'}) + '\\n');
    process.exit(0);
  `, 'utf8');
  const sanadBin = createSanadWrapper(root, mockScript);

  const spec = join(root, 'tasks.json');
  writeFileSync(spec, JSON.stringify({
    tasks: [{
      id: 'home-task',
      implementer: 'sanad',
      workspace: worktree,
      home: customHome,
      command: sanadBin,
      args: [
        'run',
        '--brief-file', briefFile,
        '--workspace', 'ws-logical',
        '--execution-root', worktree,
        '--out-dir', outDir,
        '--events',
      ],
      resultPath: join(outDir, 'result.json'),
      timelinePath: join(outDir, 'events.jsonl'),
      timelineFormat: 'jsonl',
    }],
  }), 'utf8');

  // The caller's own Home and state root must never reach the worker (G0).
  runNode(SUPERVISOR, ['start', '--spec', spec, '--run-dir', runDir, '--max-concurrency', '1'], {
    ...process.env,
    SANAD_HOME: join(root, 'caller-home'),
    SANAD_STATE_HOME: join(root, 'caller-state'),
  });

  const event = JSON.parse(runNode(WATCH_ONCE, ['--run', runDir, '--since', '0']));
  assert.equal(event.to, 'completed');

  const result = JSON.parse(readFileSync(join(outDir, 'result.json'), 'utf8'));
  assert.equal(result.status, 'completed');
  assert.equal(result.home, customHome);
  assert.equal(result.argv.filter((value) => value === '--home').length, 1);
  assert.equal(result.envHome, customHome);
  assert.equal(result.envStateHome, null);

  const manifest = JSON.parse(readFileSync(join(runDir, 'manifest.json'), 'utf8'));
  assert.equal(manifest.tasks['home-task'].home, customHome);
  assert.equal(manifest.tasks['home-task'].workspace, worktree);
  assert.equal(JSON.stringify(result).includes('secret'), false);

  runNode(SUPERVISOR, ['close', '--run', runDir]);
});

test('sanad home validation fails closed on relative, missing, or duplicate declarations', () => {
  const root = mkdtempSync(join(tmpdir(), 'delegate-homeval-test-'));
  const worktree = join(root, 'workspace');
  const outDir = join(root, 'out');
  const brief = join(root, 'brief.txt');
  mkdirSync(worktree, { recursive: true });
  mkdirSync(outDir, { recursive: true });
  writeFileSync(brief, 'Brief', 'utf8');
  const missingHome = join(root, 'no-such-home');

  const sanadBin = createSanadWrapper(root, join(root, 'mock.mjs'));
  const fvmBin = createFvmWrapper(root, join(root, 'mock.mjs'));

  const validate = (taskOverrides) => {
    const spec = join(root, `spec_${Math.random().toString(36).slice(2)}.json`);
    const runDir = join(root, `run_${Math.random().toString(36).slice(2)}`);
    writeFileSync(spec, JSON.stringify({
      tasks: [{
        id: 'home-val-task',
        implementer: 'sanad',
        workspace: worktree,
        command: sanadBin,
        args: ['run', '--brief-file', brief, '--workspace', 'ws-valid', '--execution-root', worktree, '--out-dir', outDir, '--events'],
        resultPath: join(outDir, 'result.json'),
        timelinePath: join(outDir, 'events.jsonl'),
        timelineFormat: 'jsonl',
        ...taskOverrides,
      }],
    }), 'utf8');
    return runNodeThrows(SUPERVISOR, ['start', '--spec', spec, '--run-dir', runDir]);
  };

  // 1. Relative home is rejected (a detached worker must never guess a Home).
  assert.match(validate({ home: 'relative-home' }), /home must be an absolute path/);

  // 2. Missing home directory fails closed before any worker spawns.
  assert.match(validate({ home: missingHome }), /home must be an existing directory/);

  // 3. Declaring --home inside args is ambiguous and rejected; task.home owns it.
  assert.match(validate({
    home: worktree,
    args: ['run', '--brief-file', brief, '--workspace', 'ws-valid', '--execution-root', worktree, '--out-dir', outDir, '--home', worktree, '--events'],
  }), /declare the custom Home via task.home/);
  assert.match(validate({
    args: ['run', '--brief-file', brief, '--workspace', 'ws-valid', '--execution-root', worktree, '--out-dir', outDir, `--home=${worktree}`, '--events'],
  }), /declare the custom Home via task.home/);

  // 4. home is valid only for sanad tasks and the relay implementers.
  assert.match(validate({
    implementer: 'antigravity',
    home: worktree,
    command: process.execPath,
    args: ['-e', 'process.exit(0)'],
  }), /home is only valid for sanad and relay tasks/);

  // 5. The fvm source-development form accepts an explicit custom Home too,
  //    with the same injection guarantees (no standalone fallback path).
  const fvmSpec = join(root, 'fvm_home_ok.json');
  const fvmRun = join(root, 'fvm_home_run');
  const fvmOut = join(root, 'fvm_home_out');
  mkdirSync(join(worktree, 'agent', 'bin'), { recursive: true });
  writeFileSync(join(worktree, 'agent', 'bin', 'sanad_agent.dart'), '// fixture entry\n', 'utf8');
  const fvmHomeMock = join(root, 'fvm_home_ok.mjs');
  writeFileSync(fvmHomeMock, `
    import {mkdirSync, writeFileSync} from 'node:fs';
    import {dirname, resolve} from 'node:path';
    const args = process.argv.slice(2);
    let outDir = '';
    let home = null;
    for (let i = 0; i < args.length; i++) {
      if (args[i] === '--out-dir') outDir = args[i + 1];
      if (args[i] === '--home') home = args[i + 1];
    }
    const resPath = resolve(outDir, 'result.json');
    mkdirSync(dirname(resPath), {recursive:true});
    writeFileSync(resPath, JSON.stringify({status: 'completed', exit_code: 0, home}));
    process.exit(0);
  `, 'utf8');
  const fvmHomeBin = createFvmWrapper(root, fvmHomeMock);
  writeFileSync(fvmSpec, JSON.stringify({
    tasks: [{
      id: 'fvm-home-ok',
      implementer: 'sanad',
      workspace: worktree,
      home: worktree,
      command: fvmHomeBin,
      args: ['dart', 'run', 'agent/bin/sanad_agent.dart', 'run', '--brief-file', brief, '--execution-root', worktree, '--out-dir', fvmOut, '--events'],
      resultPath: join(fvmOut, 'result.json'),
      timelinePath: join(fvmOut, 'events.jsonl'),
      timelineFormat: 'jsonl',
    }],
  }), 'utf8');
  runNode(SUPERVISOR, ['start', '--spec', fvmSpec, '--run-dir', fvmRun, '--max-concurrency', '1']);
  const fvmEvent = JSON.parse(runNode(WATCH_ONCE, ['--run', fvmRun, '--since', '0']));
  assert.equal(fvmEvent.to, 'completed');
  const fvmResult = JSON.parse(readFileSync(join(fvmOut, 'result.json'), 'utf8'));
  assert.equal(fvmResult.home, worktree);
  runNode(SUPERVISOR, ['close', '--run', fvmRun]);
});

test('timeline formatting distinguishes source timestamp, receipt timestamp, and unknown time', () => {
  const root = mkdtempSync(join(tmpdir(), 'timeline-format-test-'));
  const runDir = join(root, 'run');
  const out = join(root, 'out');
  mkdirSync(runDir, { recursive: true });
  mkdirSync(out, { recursive: true });

  const eventsPath = join(out, 'events.jsonl');
  writeFileSync(eventsPath, [
    JSON.stringify({ type: 'session_started', timestamp: '2026-09-23T01:00:00.000Z' }),
    JSON.stringify({ type: 'notice', timestamp: '2026-09-23T01:01:00.000Z', code: 'provider_timeout', message: 'upstream timed out' }),
    JSON.stringify({ type: 'blocked', timestamp: '2026-09-23T01:01:05.000Z', data: { cause: 'provider_timeout' } }),
    JSON.stringify({ type: 'resumed', timestamp: '2026-09-23T01:02:00.000Z' }),
    JSON.stringify({ type: 'tool_use', timestamp: '2026-09-23T01:02:30.000Z', part: { tool: 'view_file', state: { status: 'running', input: { path: 'lib/test.dart' } } } }),
    JSON.stringify({ type: 'plain_event' }),
    'raw unparseable text without date',
  ].join('\n') + '\n', 'utf8');

  const manifest = {
    version: 'delegate-supervisor.v1',
    runDir,
    supervisorPid: process.pid,
    status: 'running',
    closed: false,
    seq: 1,
    startedAt: '2026-09-23T01:00:00.000Z',
    finishedAt: null,
    maxConcurrency: 1,
    tasks: {
      t1: {
        id: 't1',
        implementer: 'sanad',
        workspace: root,
        status: 'running',
        timelinePath: eventsPath,
        timelineFormat: 'jsonl',
        stdoutPath: join(runDir, 't1.stdout.log'),
        stderrPath: join(runDir, 't1.stderr.log'),
        resultPath: join(out, 'result.json'),
        pid: process.pid,
        startedAt: '2026-09-23T01:00:00.000Z',
        finishedAt: null,
        exitCode: null,
        signal: null,
        error: null,
        cause: null,
        stateSince: null,
        lastProgressAt: null,
      },
    },
  };
  writeFileSync(join(runDir, 'manifest.json'), JSON.stringify(manifest, null, 2), 'utf8');
  writeFileSync(join(runDir, 'events.jsonl'), JSON.stringify({
    seq: 1,
    taskId: 't1',
    implementer: 'sanad',
    workspace: root,
    from: 'queued',
    to: 'running',
    at: '2026-09-23T01:00:00.000Z',
  }) + '\n', 'utf8');

  const timelineOutput = runNode(SUPERVISOR, ['timeline', '--run', runDir, '--task', 't1']);
  assert.match(timelineOutput, /2026-09-23T01:00:00\.000Z\s+t1\s+queued -> running/);
  assert.match(timelineOutput, /2026-09-23T01:01:00\.000Z\s+notice:provider_timeout\s+upstream timed out/);
  assert.match(timelineOutput, /2026-09-23T01:01:05\.000Z\s+blocked \(provider_timeout\)/);
  assert.match(timelineOutput, /2026-09-23T01:02:00\.000Z\s+resuming/);
  assert.match(timelineOutput, /2026-09-23T01:02:30\.000Z\s+tool:view_file/);
  assert.match(timelineOutput, /\[unknown time\]\s+plain_event/);
  assert.match(timelineOutput, /\[unknown time\]\s+raw unparseable text without date/);

  // Footer verification
  assert.match(timelineOutput, /--- Session Observability ---/);
  // A live PID without an authoritative persisted progress timestamp is not
  // evidence that the session is actively working.
  assert.match(timelineOutput, /Session State:\s+unknown/);
  assert.match(timelineOutput, /Current Time:\s+\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}/);
});

test('session footer derives blocked state, cause, progress, and preserves json compatibility', () => {
  const root = mkdtempSync(join(tmpdir(), 'session-footer-test-'));
  const runDir = join(root, 'run');
  const out = join(root, 'out');
  mkdirSync(runDir, { recursive: true });
  mkdirSync(out, { recursive: true });

  const resultPath = join(out, 'result.json');
  writeFileSync(resultPath, JSON.stringify({
    status: 'blocked',
    cause: 'provider_timeout',
    state_since: '2026-09-23T01:10:00.000Z',
    last_progress_at: '2026-09-23T01:08:00.000Z',
    started_at: '2026-09-23T01:00:00.000Z',
  }), 'utf8');

  const manifest = {
    version: 'delegate-supervisor.v1',
    runDir,
    supervisorPid: process.pid,
    status: 'running',
    closed: false,
    seq: 2,
    startedAt: '2026-09-23T01:00:00.000Z',
    finishedAt: null,
    maxConcurrency: 1,
    tasks: {
      stalled_task: {
        id: 'stalled_task',
        implementer: 'sanad',
        workspace: root,
        status: 'running',
        timelinePath: null,
        stdoutPath: join(runDir, 'stalled.stdout.log'),
        stderrPath: join(runDir, 'stalled.stderr.log'),
        resultPath,
        pid: process.pid,
        startedAt: '2026-09-23T01:00:00.000Z',
        finishedAt: null,
        cause: 'provider_timeout',
        stateSince: '2026-09-23T01:10:00.000Z',
        lastProgressAt: '2026-09-23T01:08:00.000Z',
      },
    },
  };
  writeFileSync(join(runDir, 'manifest.json'), JSON.stringify(manifest, null, 2), 'utf8');
  writeFileSync(join(runDir, 'events.jsonl'), '', 'utf8');

  const humanStatus = runNode(SUPERVISOR, ['status', '--run', runDir]);
  assert.match(humanStatus, /--- Session Observability ---/);
  assert.match(humanStatus, /Task ID:\s+stalled_task/);
  assert.match(humanStatus, /Session State:\s+blocked/);
  assert.match(humanStatus, /Cause:\s+provider_timeout/);
  assert.match(humanStatus, /State Since:\s+2026-09-23T01:10:00\.000Z/);
  assert.match(humanStatus, /Last Progress:\s+2026-09-23T01:08:00\.000Z/);
  assert.match(humanStatus, /Observation Source:\s+result\.json \(process alive: \d+\)/);

  const jsonStatus = JSON.parse(runNode(SUPERVISOR, ['status', '--run', runDir, '--json']));
  assert.equal(jsonStatus.status, 'running');
  assert.equal(jsonStatus.tasks.stalled_task.sessionState, 'blocked');
  assert.equal(jsonStatus.tasks.stalled_task.sessionCause, 'provider_timeout');
  assert.equal(jsonStatus.tasks.stalled_task.stateSince, '2026-09-23T01:10:00.000Z');
  assert.equal(jsonStatus.tasks.stalled_task.lastProgressAt, '2026-09-23T01:08:00.000Z');
});

test('default watch-once surfaces blocked and resuming transitions', () => {
  const runDir = mkdtempSync(join(tmpdir(), 'watch-state-test-'));
  writeFileSync(join(runDir, 'manifest.json'), JSON.stringify({
    status: 'running',
    supervisorPid: process.pid,
    seq: 2,
  }), 'utf8');
  writeFileSync(join(runDir, 'events.jsonl'), [
    JSON.stringify({ seq: 1, taskId: 'task-1', from: 'running', to: 'blocked', cause: 'provider_timeout' }),
    JSON.stringify({ seq: 2, taskId: 'task-1', from: 'blocked', to: 'resuming' }),
  ].join('\n') + '\n', 'utf8');

  const blocked = JSON.parse(runNode(WATCH_ONCE, ['--run', runDir, '--since', '0']));
  assert.equal(blocked.to, 'blocked');
  assert.equal(blocked.cause, 'provider_timeout');
  const resuming = JSON.parse(runNode(WATCH_ONCE, ['--run', runDir, '--since', '1']));
  assert.equal(resuming.to, 'resuming');
});

test('legacy timeout footer and logs use honest causes and timestamps', () => {
  const root = mkdtempSync(join(tmpdir(), 'legacy-observability-test-'));
  const runDir = join(root, 'run');
  const out = join(root, 'out');
  mkdirSync(runDir, { recursive: true });
  mkdirSync(out, { recursive: true });
  const resultPath = join(out, 'result.json');
  const stdoutPath = join(runDir, 'legacy.stdout.log');
  const stderrPath = join(runDir, 'legacy.stderr.log');
  writeFileSync(resultPath, JSON.stringify({ status: 'timeout', exit_code: 124 }), 'utf8');
  writeFileSync(stdoutPath, '2026-09-23T03:30:00+02:00 source event\nlegacy line without time\n', 'utf8');
  writeFileSync(stderrPath, '', 'utf8');
  writeFileSync(join(runDir, 'events.jsonl'), '', 'utf8');
  writeFileSync(join(runDir, 'manifest.json'), JSON.stringify({
    version: 'delegate-supervisor.v1',
    runDir,
    supervisorPid: process.pid,
    status: 'running',
    closed: false,
    seq: 1,
    tasks: {
      legacy: {
        id: 'legacy',
        implementer: 'sanad',
        workspace: root,
        status: 'timeout',
        pid: 2147483647,
        startedAt: '2026-09-23T01:00:00.000Z',
        finishedAt: '2026-09-23T01:15:00.000Z',
        resultPath,
        timelinePath: null,
        stdoutPath,
        stderrPath,
      },
    },
  }), 'utf8');

  const status = runNode(SUPERVISOR, ['status', '--run', runDir, '--task', 'legacy']);
  assert.match(status, /Session State:\s+stopped/);
  assert.match(status, /Cause:\s+timeout/);
  assert.match(status, /State Since:\s+2026-09-23T01:15:00\.000Z/);
  assert.doesNotMatch(status, /State Since:\s+2026-09-23T01:00:00\.000Z/);

  const logs = runNode(SUPERVISOR, ['logs', '--run', runDir, '--task', 'legacy']);
  assert.match(logs, /2026-09-23T01:30:00\.000Z\s+source event/);
  assert.match(logs, /\[unknown time\]\s+legacy line without time/);
});

test('supervisor preserves incomplete status and missing_final cause from result.json without false completion', () => {
  const root = mkdtempSync(join(tmpdir(), 'incomplete-observability-test-'));
  const runDir = join(root, 'run');
  const out = join(root, 'out');
  mkdirSync(runDir, { recursive: true });
  mkdirSync(out, { recursive: true });
  const resultPath = join(out, 'result.json');
  const stdoutPath = join(runDir, 'inc.stdout.log');
  const stderrPath = join(runDir, 'inc.stderr.log');
  writeFileSync(resultPath, JSON.stringify({
    status: 'incomplete',
    exit_code: 1,
    cause: 'missing_final',
    error: 'Execution finished without a final summary (missing final).',
    state_since: '2026-09-24T04:00:00.000Z',
  }), 'utf8');
  writeFileSync(stdoutPath, 'running/...\n', 'utf8');
  writeFileSync(stderrPath, 'Error: Turn execution completed without a final summary (missing final).\n', 'utf8');
  writeFileSync(join(runDir, 'events.jsonl'), '', 'utf8');
  writeFileSync(join(runDir, 'manifest.json'), JSON.stringify({
    version: 'delegate-supervisor.v1',
    runDir,
    supervisorPid: process.pid,
    status: 'running',
    closed: false,
    seq: 1,
    tasks: {
      task97f: {
        id: 'task97f',
        implementer: 'sanad',
        workspace: root,
        status: 'incomplete',
        cause: 'missing_final',
        pid: 2147483647,
        startedAt: '2026-09-24T03:50:00.000Z',
        finishedAt: '2026-09-24T04:00:00.000Z',
        resultPath,
        timelinePath: null,
        stdoutPath,
        stderrPath,
      },
    },
  }), 'utf8');

  const status = runNode(SUPERVISOR, ['status', '--run', runDir, '--task', 'task97f']);
  assert.match(status, /Session State:\s+incomplete/);
  assert.match(status, /Cause:\s+missing_final/);
  assert.doesNotMatch(status, /Session State:\s+completed/);
});

test('observer records start timing and cancellation without manufacturing durations', async () => {
  const root = mkdtempSync(join(tmpdir(), 'observer-timing-test-'));
  const runDir = join(root, 'run');
  const out = join(root, 'out');
  const observersDir = join(runDir, 'observers');
  mkdirSync(runDir, { recursive: true });
  mkdirSync(out, { recursive: true });
  mkdirSync(observersDir, { recursive: true });

  const timelinePath = join(out, 'events.jsonl');
  writeFileSync(timelinePath, JSON.stringify({ type: 'start', timestamp: new Date().toISOString() }) + '\n', 'utf8');

  const manifest = {
    version: 'delegate-supervisor.v1',
    runDir,
    supervisorPid: process.pid,
    status: 'running',
    closed: false,
    seq: 1,
    startedAt: new Date().toISOString(),
    finishedAt: null,
    maxConcurrency: 1,
    tasks: {
      obs_task: {
        id: 'obs_task',
        implementer: 'sanad',
        workspace: root,
        status: 'running',
        timelinePath,
        timelineFormat: 'jsonl',
        stdoutPath: join(runDir, 'obs.stdout.log'),
        stderrPath: join(runDir, 'obs.stderr.log'),
        resultPath: null,
        pid: process.pid,
        startedAt: new Date().toISOString(),
      },
    },
  };
  writeFileSync(join(runDir, 'manifest.json'), JSON.stringify(manifest, null, 2), 'utf8');
  writeFileSync(join(runDir, 'events.jsonl'), '', 'utf8');

  const child = spawn(process.execPath, [
    SUPERVISOR,
    'timeline',
    '--run', runDir,
    '--task', 'obs_task',
    '--follow',
  ], { stdio: ['ignore', 'pipe', 'pipe'] });
  let childStderr = '';
  let childStdout = '';
  child.stderr.on('data', (d) => { childStderr += d.toString(); });
  child.stdout.on('data', (d) => { childStdout += d.toString(); });

  const observerFile = join(observersDir, `${child.pid}.json`);

  const record = await waitForFileChange(observersDir, () => {
    if (!existsSync(observerFile)) return null;
    return JSON.parse(readFileSync(observerFile, 'utf8'));
  });
  assert.equal(record.pid, child.pid);
  assert.equal(record.command, 'timeline');
  assert.equal(record.status, 'active');
  assert.ok(record.startedAt, 'startedAt is set');
  assert.equal(record.endedAt, null, 'endedAt is initially null');

  child.kill();
  await new Promise((res) => {
    child.once('exit', res);
    setTimeout(res, 1000);
  });

  const finalRecord = JSON.parse(readFileSync(observerFile, 'utf8'));
  assert.ok(finalRecord.startedAt, 'startedAt is preserved');
  if (finalRecord.status === 'cancelled') {
    assert.ok(finalRecord.endedAt, 'endedAt set on graceful cancellation');
  } else {
    assert.equal(finalRecord.endedAt, null, 'endedAt remains null on hard kill');
  }
});

test('a follow view drains appended lines when the watcher delivers no event', async () => {
  const root = mkdtempSync(join(tmpdir(), 'follow-rescan-test-'));
  const runDir = join(root, 'run');
  const out = join(root, 'out');
  mkdirSync(join(runDir, 'observers'), { recursive: true });
  mkdirSync(out, { recursive: true });
  const timelinePath = join(out, 'events.jsonl');
  writeFileSync(timelinePath, `${JSON.stringify({ type: 'start', timestamp: new Date().toISOString() })}\n`, 'utf8');
  writeFileSync(join(runDir, 'events.jsonl'), '', 'utf8');
  writeFileSync(join(runDir, 'manifest.json'), JSON.stringify({
    version: 'delegate-supervisor.v1',
    runDir,
    supervisorPid: process.pid,
    status: 'running',
    closed: false,
    seq: 1,
    startedAt: new Date().toISOString(),
    finishedAt: null,
    maxConcurrency: 1,
    tasks: {
      rescan_task: {
        id: 'rescan_task',
        implementer: 'sanad',
        workspace: root,
        status: 'running',
        timelinePath,
        timelineFormat: 'jsonl',
        stdoutPath: join(runDir, 'rescan.stdout.log'),
        stderrPath: join(runDir, 'rescan.stderr.log'),
        resultPath: null,
        pid: process.pid,
        startedAt: new Date().toISOString(),
      },
    },
  }, null, 2), 'utf8');

  // The watcher is stubbed before the CLI loads it, so no change notification
  // can reach the follow loop: only its periodic rescan can deliver new lines.
  const noWatch = join(root, 'no-watch.cjs');
  writeFileSync(noWatch, `require('node:fs').watch = () => {
    const keepAlive = setInterval(() => {}, 60_000);
    return { close() { clearInterval(keepAlive); } };
  };\n`, 'utf8');
  const child = spawn(process.execPath, [
    '--require', noWatch,
    SUPERVISOR, 'timeline', '--run', runDir, '--task', 'rescan_task', '--follow',
  ], { stdio: ['ignore', 'pipe', 'pipe'] });
  let stdout = '';
  child.stdout.on('data', (chunk) => { stdout += chunk; });
  const exit = new Promise((resolvePromise) => child.once('exit', resolvePromise));

  const observerFile = join(runDir, 'observers', `${child.pid}.json`);
  try {
    await waitForCondition(() => existsSync(observerFile), 8_000);
    // Let the CLI finish registering the watcher before appending.
    await sleep(100);
    const line = (text) => `${JSON.stringify({ type: 'text', timestamp: new Date().toISOString(), part: { text } })}\n`;
    appendFileSync(timelinePath, line('rescan-first مرحبًا'), 'utf8');
    await waitForCondition(() => stdout.includes('rescan-first مرحبًا'), 950);
    appendFileSync(timelinePath, line('rescan-second'), 'utf8');
    await waitForCondition(() => stdout.includes('  text  rescan-second\n'), 950);
  } finally {
    child.kill();
    await exit;
  }
  if (process.platform !== 'win32') assert.equal(child.exitCode, 0, 'SIGTERM closes the follow view');
  assert.equal(stdout.split('rescan-first').length - 1, 1, 'first line printed exactly once');
  assert.equal(stdout.split('rescan-second').length - 1, 1, 'second line printed exactly once');
  assert.ok(stdout.indexOf('rescan-first') < stdout.indexOf('rescan-second'), 'lines keep their order');
});

test('the worker timeline observer rescans on a missed event and stops rescanning on close', () => {
  const root = mkdtempSync(join(tmpdir(), 'observe-rescan-test-'));
  const timelinePath = join(root, 'events.jsonl');
  writeFileSync(timelinePath, '', 'utf8');
  const fixture = join(root, 'observe_rescan.mjs');
  const timelineModule = join(SKILL, 'scripts', 'supervisor-worker', 'timeline.mjs');
  writeFileSync(fixture, `
    import { createRequire } from 'node:module';

    // Stub the watcher before any ESM import of node:fs fixes its binding.
    const require = createRequire(import.meta.url);
    const fs = require('node:fs');
    fs.watch = () => ({ close() {} });
    const { appendFileSync } = fs;
    const { createTimelineObserver } = await import(${JSON.stringify(timelineModule)});

    const timelinePath = process.argv[2];
    const seen = [];
    const ctx = {
      settled: new Set(),
      timelineWatchers: new Map(),
      manifest: { tasks: { t1: { id: 't1', status: 'running' } } },
      recordTaskSession: () => {},
      transition: (_task, _type, extra) => seen.push(extra.cause ?? null),
    };
    createTimelineObserver(ctx).observeTimeline({ id: 't1', timelinePath }, null);
    appendFileSync(timelinePath, JSON.stringify({ type: 'blocked', data: { cause: 'no-event-a' } }) + '\\n');
    appendFileSync(timelinePath, JSON.stringify({ type: 'blocked', data: { cause: 'no-event-b' } }) + '\\n');
    await new Promise((resolvePromise) => setTimeout(resolvePromise, 900));
    ctx.timelineWatchers.get('t1').close();
    appendFileSync(timelinePath, JSON.stringify({ type: 'blocked', data: { cause: 'after-close' } }) + '\\n');
    await new Promise((resolvePromise) => setTimeout(resolvePromise, 600));
    if (JSON.stringify(seen) !== JSON.stringify(['no-event-a', 'no-event-b'])) {
      console.error('observed ' + JSON.stringify(seen));
      process.exit(1);
    }
    console.log('observed ' + JSON.stringify(seen));
  `, 'utf8');
  const output = execFileSync(process.execPath, [fixture, timelinePath], { encoding: 'utf8', timeout: 5_000 });
  assert.match(output, /observed \["no-event-a","no-event-b"\]/);
});

// Remote `sanad-client` delegation: the supervisor drives the loopback Client
// CLI instead of a local `sanad run`. The fixture stands in for that client:
// it reads the local brief, requires immediate stdin EOF, relays NDJSON
// lifecycle events plus the terminal `--json` envelope on stdout, and exits
// with the documented Client CLI codes.
function writeRemoteSanadClientFixture(root) {
  const fixture = join(root, 'mock_sanad_client.mjs');
  writeFileSync(fixture, `
    import {readFileSync} from 'node:fs';

    const args = process.argv.slice(2);
    const deviceFlagIndex = args.findIndex((arg) => arg === '-d' || arg === '--device');
    const device = deviceFlagIndex >= 0
      ? args[deviceFlagIndex + 1]
      : (args[0]?.startsWith('--device=') ? args[0].slice('--device='.length) : null);
    const valueOf = (flag) => {
      const index = args.indexOf(flag);
      return index >= 0 ? args[index + 1] : null;
    };
    const session = valueOf('--session');
    const briefPath = valueOf('--brief-file');

    // A supervised child must observe immediate stdin EOF. An inherited pipe
    // that the supervisor never closes blocks this read forever.
    const stdinText = readFileSync(0, 'utf8');
    const brief = readFileSync(briefPath, 'utf8');
    const envelope = (exitCode) => JSON.stringify({
      session_id: session,
      text: brief.trim(),
      tool_executions: [],
      exit_code: exitCode,
      remote_argv: args,
      stdin_bytes: stdinText.length,
    });

    if (device === 'dev-ok') {
      process.stdout.write(JSON.stringify({
        type: 'running',
        timestamp: new Date().toISOString(),
        session_id: session,
        data: {},
      }) + '\\n');
      process.stdout.write(JSON.stringify({
        type: 'needs_input',
        timestamp: new Date().toISOString(),
        session_id: session,
        data: { request_id: 'req-remote-1', kind: 'question', questions: [{ text: 'Which branch?' }] },
      }) + '\\n');
      setTimeout(() => {
        process.stdout.write(envelope(0) + '\\n');
        process.exit(0);
      }, 400);
    } else if (device === 'silent-0') {
      // A control socket that closes without a terminal result frame.
      process.exit(0);
    } else {
      const code = Number(String(device).replace('code-', ''));
      if (code === 69) {
        process.stderr.write('Error: No active Sanad Client found for Sanad Home: /tmp/remote-home.\\n');
      }
      if (code === 77) {
        process.stderr.write('Error: Client CLI is disabled in Sanad Client settings for Sanad Home: /tmp/remote-home.\\n');
      }
      if (code === 124 || code === 130) {
        process.stdout.write(envelope(code) + '\\n');
      }
      process.exit(code);
    }
  `, 'utf8');
  return createNamedWrapper(root, 'sanad-client', fixture);
}

test('sanad-client remote validation requires the relay contract and rejects malformed forms', () => {
  const root = mkdtempSync(join(tmpdir(), 'delegate-remote-val-test-'));
  const workspace = join(root, 'workspace');
  const brief = join(root, 'brief.md');
  mkdirSync(workspace, { recursive: true });
  writeFileSync(brief, 'Remote brief\n', 'utf8');

  const remoteBin = writeRemoteSanadClientFixture(root);
  const baseArgs = (extra = []) => [
    '-d', 'dev-linux-build-node', 'run',
    '--workspace', 'ws-remote-01',
    '--brief-file', brief,
    '--session', 'session-remote-01',
    '--events', '--json',
    ...extra,
  ];

  const validate = (taskOverrides) => {
    const spec = join(root, `spec_${Math.random().toString(36).slice(2)}.json`);
    const runDir = join(root, `run_${Math.random().toString(36).slice(2)}`);
    writeFileSync(spec, JSON.stringify({
      tasks: [{
        id: 'remote-val-task',
        implementer: 'sanad',
        workspace,
        command: remoteBin,
        args: baseArgs(),
        ...taskOverrides,
      }],
    }), 'utf8');
    return runNodeThrows(SUPERVISOR, ['start', '--spec', spec, '--run-dir', runDir]);
  };

  // 1. The canonical form is accepted and derives its own artifact paths.
  const acceptedSpec = join(root, 'spec_ok.json');
  const acceptedRun = join(root, 'run_ok');
  writeFileSync(acceptedSpec, JSON.stringify({
    tasks: [{
      id: 'remote-accepted',
      implementer: 'sanad',
      workspace,
      command: remoteBin,
      args: baseArgs(),
    }],
  }), 'utf8');
  runNode(SUPERVISOR, ['start', '--spec', acceptedSpec, '--run-dir', acceptedRun]);
  const acceptedManifest = JSON.parse(readFileSync(join(acceptedRun, 'manifest.json'), 'utf8'));
  const accepted = acceptedManifest.tasks['remote-accepted'];
  assert.equal(accepted.remote, true);
  assert.equal(accepted.remoteDevice, 'dev-linux-build-node');
  assert.equal(resolve(accepted.timelinePath), resolve(accepted.stdoutPath));
  assert.equal(resolve(accepted.resultPath), resolve(acceptedRun, 'remote-accepted.result.json'));
  runNode(SUPERVISOR, ['close', '--run', acceptedRun, '--wait']);

  // 2. Only `-d <device> run` may be relayed: no other Sanad subcommand.
  assert.match(validate({ args: ['-d', 'dev-a', 'session', 'stop', 'sess-1', '--json'] }), /sanad-client invocation must be/);
  assert.match(validate({ args: ['run', '--workspace', 'ws', '--brief-file', brief, '--session', 's', '--events', '--json'] }), /sanad-client invocation must be/);

  // 3. The device is mandatory, needs a value, and cannot be re-targeted later.
  assert.match(validate({ args: ['--json', 'run'] }), /sanad-client invocation must be/);
  assert.match(validate({ args: ['-d', '--json', 'run', '--workspace', 'ws', '--brief-file', brief, '--session', 's', '--events'] }), /-d requires a value/);
  assert.match(validate({ args: baseArgs(['-d', 'dev-other']) }), /duplicate --device/);

  // 4. A built binary path must be absolute when it names a location.
  assert.match(validate({ command: 'bin/sanad-client' }), /sanad-client command path must be absolute/);

  // 5. Remote targeting: one of --workspace/--execution-root, brief, session.
  assert.match(validate({ args: ['-d', 'dev-a', 'run', '--brief-file', brief, '--session', 's', '--events', '--json'] }), /requires --workspace \(remote workspace id\) or --execution-root/);
  assert.match(validate({ args: ['-d', 'dev-a', 'run', '--workspace', 'ws', '--session', 's', '--events', '--json'] }), /requires --brief-file/);
  assert.match(validate({ args: ['-d', 'dev-a', 'run', '--workspace', 'ws', '--brief-file', join(root, 'missing.md'), '--session', 's', '--events', '--json'] }), /--brief-file must be an existing absolute file path/);
  assert.match(validate({ args: ['-d', 'dev-a', 'run', '--workspace', 'ws', '--brief-file', brief, '--events', '--json'] }), /requires --session/);

  // 6. Machine-readable artifacts are mandatory and caller-owned.
  assert.match(validate({ args: ['-d', 'dev-a', 'run', '--workspace', 'ws', '--brief-file', brief, '--session', 's', '--events'] }), /requires --json/);
  assert.match(validate({ args: ['-d', 'dev-a', 'run', '--workspace', 'ws', '--brief-file', brief, '--session', 's', '--json'] }), /requires --events/);
  assert.match(validate({ args: baseArgs(['--out-dir', join(root, 'out')]) }), /must not pass --out-dir/);
  assert.match(validate({ timelinePath: join(root, 'events.jsonl') }), /do not declare timelinePath/);

  // 7. Shared Sanad guards still apply to the remote form.
  assert.match(validate({ sourceRoot: root }), /sourceRoot is only valid for the fvm/);
  assert.match(validate({ args: baseArgs(['--home', root]) }), /declare the custom Home via task.home/);
  assert.match(validate({ args: baseArgs(['--api-key=secret']) }), /must not pass credentials/);
  assert.match(validate({ home: 'relative-home' }), /home must be an absolute path/);
});

test('sanad-client remote task streams relayed events, captures the envelope, and preserves identity', async () => {
  const root = mkdtempSync(join(tmpdir(), 'delegate-remote-run-test-'));
  const workspace = join(root, 'workspace');
  const brief = join(root, 'brief.md');
  const runDir = join(root, 'run');
  mkdirSync(workspace, { recursive: true });
  writeFileSync(brief, 'Remote brief body\n', 'utf8');

  const remoteBin = writeRemoteSanadClientFixture(root);
  const spec = join(root, 'tasks.json');
  writeFileSync(spec, JSON.stringify({
    tasks: [{
      id: 'remote-run',
      implementer: 'sanad',
      workspace,
      command: remoteBin,
      args: [
        '-d', 'dev-ok', 'run',
        '--workspace', 'ws-remote-01',
        // A remote execution root is a target-side path: it must never be
        // validated or canonicalized against the local workspace.
        '--execution-root', '/srv/remote/worktree',
        '--brief-file', brief,
        '--session', 'session-remote-1',
        '--events', '--json',
      ],
    }],
  }), 'utf8');

  runNode(SUPERVISOR, ['start', '--spec', spec, '--run-dir', runDir, '--max-concurrency', '1']);

  const intervention = JSON.parse(runNode(WATCH_ONCE, ['--run', runDir, '--since', '0']));
  assert.equal(intervention.to, 'needs_input');
  assert.equal(intervention.requestId, 'req-remote-1');
  assert.equal(intervention.intervention.kind, 'question');

  const completion = JSON.parse(runNode(WATCH_ONCE, ['--run', runDir, '--since', String(intervention.seq)]));
  assert.equal(completion.to, 'completed');

  const manifest = JSON.parse(readFileSync(join(runDir, 'manifest.json'), 'utf8'));
  const task = manifest.tasks['remote-run'];
  assert.equal(task.status, 'completed');
  assert.equal(task.exitCode, 0);
  assert.equal(task.resultCaptured, true);
  assert.equal(task.remoteDevice, 'dev-ok');
  assert.equal(task.identity.sessionId, 'session-remote-1');
  assert.equal(resolve(task.timelinePath), resolve(task.stdoutPath));

  const envelope = JSON.parse(readFileSync(task.resultPath, 'utf8'));
  assert.equal(envelope.exit_code, 0);
  assert.equal(envelope.session_id, 'session-remote-1');
  assert.equal(envelope.text, 'Remote brief body');
  // The brief was read locally and stdin reached EOF; the relayed argv kept the
  // remote workspace id and remote execution root verbatim.
  assert.equal(envelope.stdin_bytes, 0);
  assert.match(envelope.remote_argv.join(' '), /--workspace ws-remote-01/);
  assert.match(envelope.remote_argv.join(' '), /--execution-root \/srv\/remote\/worktree/);

  const status = runNode(SUPERVISOR, ['status', '--run', runDir, '--task', 'remote-run']);
  assert.match(status, /Session State:\s+completed/);
  assert.match(status, /Observation Source:\s+result\.json/);

  runNode(SUPERVISOR, ['close', '--run', runDir]);
});

test('sanad-client remote exit codes map to timeout, cancelled, blocked, and incomplete', async () => {
  const root = mkdtempSync(join(tmpdir(), 'delegate-remote-exit-test-'));
  const workspace = join(root, 'workspace');
  const brief = join(root, 'brief.md');
  const runDir = join(root, 'run');
  mkdirSync(workspace, { recursive: true });
  writeFileSync(brief, 'Remote brief body\n', 'utf8');

  const remoteBin = writeRemoteSanadClientFixture(root);
  const devices = [
    ['remote-timeout', 'code-124'],
    ['remote-cancelled', 'code-130'],
    ['remote-client-down', 'code-69'],
    ['remote-cli-disabled', 'code-77'],
    ['remote-silent-success', 'silent-0'],
  ];
  const spec = join(root, 'tasks.json');
  writeFileSync(spec, JSON.stringify({
    tasks: devices.map(([id, device]) => ({
      id,
      implementer: 'sanad',
      workspace,
      command: remoteBin,
      args: [
        '-d', device, 'run',
        '--workspace', 'ws-remote-01',
        '--brief-file', brief,
        '--session', `session-${id}`,
        '--events', '--json',
      ],
    })),
  }), 'utf8');

  runNode(SUPERVISOR, ['start', '--spec', spec, '--run-dir', runDir, '--max-concurrency', '1']);
  runNode(SUPERVISOR, ['close', '--run', runDir, '--wait']);

  const manifest = JSON.parse(readFileSync(join(runDir, 'manifest.json'), 'utf8'));
  const timeout = manifest.tasks['remote-timeout'];
  assert.equal(timeout.status, 'timeout');
  assert.equal(timeout.cause, 'timeout');
  assert.equal(timeout.exitCode, 124);

  const cancelled = manifest.tasks['remote-cancelled'];
  assert.equal(cancelled.status, 'cancelled');
  assert.equal(cancelled.exitCode, 130);

  const clientDown = manifest.tasks['remote-client-down'];
  assert.equal(clientDown.status, 'blocked');
  assert.equal(clientDown.cause, 'client_unavailable');
  assert.equal(clientDown.exitCode, 69);
  assert.match(clientDown.error, /No active Sanad Client/);

  const disabled = manifest.tasks['remote-cli-disabled'];
  assert.equal(disabled.status, 'blocked');
  assert.equal(disabled.cause, 'client_cli_disabled');
  assert.match(disabled.error, /Client CLI is disabled/);

  // Exit 0 without a relayed envelope is not a completed turn.
  const silent = manifest.tasks['remote-silent-success'];
  assert.equal(silent.status, 'incomplete');
  assert.equal(silent.cause, 'missing_result_envelope');
  assert.equal(silent.resultCaptured, false);
  assert.equal(existsSync(silent.resultPath), false);
});

test('watch-once wakes on journaled incomplete and needs_review terminals', () => {
  const root = mkdtempSync(join(tmpdir(), 'watch-incomplete-test-'));
  const runDir = join(root, 'run');
  mkdirSync(runDir, { recursive: true });
  writeFileSync(join(runDir, 'manifest.json'), JSON.stringify({
    version: 'delegate-supervisor.v1',
    runDir,
    supervisorPid: process.pid,
    status: 'running',
    closed: false,
    seq: 2,
    tasks: {},
  }), 'utf8');
  writeFileSync(join(runDir, 'events.jsonl'), [
    JSON.stringify({ seq: 1, taskId: 'remote-silent', to: 'running', at: '2026-10-22T00:00:00.000Z' }),
    JSON.stringify({ seq: 2, taskId: 'remote-silent', to: 'incomplete', at: '2026-10-22T00:00:01.000Z' }),
    JSON.stringify({ seq: 3, taskId: 'review', to: 'needs_review', at: '2026-10-22T00:00:02.000Z' }),
  ].join('\n') + '\n', 'utf8');

  const first = JSON.parse(runNode(WATCH_ONCE, ['--run', runDir, '--since', '0']));
  assert.equal(first.to, 'incomplete');
  const second = JSON.parse(runNode(WATCH_ONCE, ['--run', runDir, '--since', String(first.seq)]));
  assert.equal(second.to, 'needs_review');
});

// --- Queue controls (S1-S5) -------------------------------------------------

// Shared fixture: a task records that it actually started (so a cancelled or
// aborted task can be proven never to have run) and settles after its delay.
function writePacedFixture(root) {
  const fixture = join(root, 'paced_task.mjs');
  writeFileSync(fixture, `
    import {mkdirSync, writeFileSync} from 'node:fs';
    import {dirname} from 'node:path';
    const [delay, resultPath, markerPath] = process.argv.slice(2);
    mkdirSync(dirname(markerPath), {recursive:true});
    writeFileSync(markerPath, 'started');
    setTimeout(() => {
      mkdirSync(dirname(resultPath), {recursive:true});
      writeFileSync(resultPath, JSON.stringify({status:'completed', exitCode:0}));
      process.exit(0);
    }, Number(delay));
  `, 'utf8');
  return fixture;
}

function pacedTask(fixture, workspace, results, id, delay) {
  const out = join(results, id);
  return {
    id,
    implementer: 'opencode',
    workspace: taskWorkspace(workspace, id),
    command: process.execPath,
    args: [fixture, String(delay), join(out, 'result.json'), taskMarker(results, id)],
    resultPath: join(out, 'result.json'),
  };
}

// One checkout per task keeps an added spec from inheriting the paths of the
// task it was derived from; the supervisor requires it for a delta.
function taskWorkspace(workspace, id) {
  const dir = join(workspace, id);
  mkdirSync(dir, { recursive: true });
  return dir;
}

function taskMarker(results, id) {
  return join(results, id, 'started.marker');
}

// A task that writes to its own stdout while it works and never publishes a
// structured timeline record: the exact shape of a headless `sanad run` turn,
// which used to read as silent for its whole length (2026-11-08, run12).
// `quietMs` delays the first line so a test can also produce a real silence.
function writeStreamingFixture(root) {
  const fixture = join(root, 'streaming_task.mjs');
  writeFileSync(fixture, `
    import {mkdirSync, writeFileSync} from 'node:fs';
    import {dirname} from 'node:path';
    const [runMs, quietMs, tickMs, resultPath] = process.argv.slice(2);
    const started = Date.now();
    const ticker = setInterval(() => {
      if (Date.now() - started < Number(quietMs)) return;
      process.stdout.write('streamed line after ' + (Date.now() - started) + 'ms\\n');
    }, Number(tickMs));
    setTimeout(() => {
      clearInterval(ticker);
      mkdirSync(dirname(resultPath), {recursive:true});
      writeFileSync(resultPath, JSON.stringify({status:'completed', exitCode:0}));
      process.exit(0);
    }, Number(runMs));
  `, 'utf8');
  return fixture;
}

function streamingTask(fixture, workspace, results, id, { runMs, quietMs = 0, tickMs = 40, progressStallMs }) {
  const out = join(results, id);
  return {
    id,
    implementer: 'opencode',
    workspace: taskWorkspace(workspace, id),
    command: process.execPath,
    args: [fixture, String(runMs), String(quietMs), String(tickMs), join(out, 'result.json')],
    resultPath: join(out, 'result.json'),
    progressStallMs,
  };
}

function readJournal(runDir) {
  const path = join(runDir, 'events.jsonl');
  if (!existsSync(path)) return [];
  return readFileSync(path, 'utf8')
    .split(/\r?\n/)
    .filter((line) => line.trim())
    .map((line) => {
      try {
        return JSON.parse(line);
      } catch {
        return null;
      }
    })
    .filter(Boolean);
}

function queueFixture(root, name) {
  const workspace = join(root, `${name}-workspace`);
  const results = join(root, `${name}-results`);
  mkdirSync(workspace, { recursive: true });
  mkdirSync(results, { recursive: true });
  return { workspace, results };
}

test('start reports the effective concurrency and enqueue reports per-task position and counts', async () => {
  const root = mkdtempSync(join(tmpdir(), 'delegate-queue-report-test-'));
  const fixture = writePacedFixture(root);
  const config = join(root, 'config');
  mkdirSync(config, { recursive: true });
  const env = { ...process.env, XDG_CONFIG_HOME: config };

  // S1: omitting the flag is not a hidden single slot. One slot per spec task
  // is the documented default and the handshake states it.
  const defaultRun = join(root, 'run-default');
  const defaultTasks = queueFixture(root, 'default');
  const defaultSpec = join(root, 'default.json');
  writeFileSync(defaultSpec, JSON.stringify({ tasks: [
    pacedTask(fixture, defaultTasks.workspace, defaultTasks.results, 'auto-1', 150),
    pacedTask(fixture, defaultTasks.workspace, defaultTasks.results, 'auto-2', 150),
  ] }), 'utf8');
  const handshake = JSON.parse(runNode(SUPERVISOR, [
    'start', '--spec', defaultSpec, '--run-dir', defaultRun,
  ], env));
  assert.equal(handshake.maxConcurrency, 2);
  assert.equal(handshake.tasks, 2);
  assert.equal(handshake.queuedStallMs, 120000);
  runNode(SUPERVISOR, ['close', '--run', defaultRun, '--wait'], env);

  // S2: every enqueued task reports started-or-queued, its position, and the
  // live active/max counts, in text and in JSON.
  const runDir = join(root, 'run-limited');
  const tasks = queueFixture(root, 'limited');
  const limitedSpec = join(root, 'limited.json');
  writeFileSync(limitedSpec, JSON.stringify({ tasks: [
    pacedTask(fixture, tasks.workspace, tasks.results, 'runner', 2_000),
  ] }), 'utf8');
  const limited = JSON.parse(runNode(SUPERVISOR, [
    'start', '--spec', limitedSpec, '--run-dir', runDir, '--max-concurrency', '1',
  ], env));
  assert.equal(limited.maxConcurrency, 1);
  // Wait until the worker is provably live and draining before queueing, so the
  // positions below describe a real running slot rather than a startup race.
  await waitForFileChange(runDir, () => {
    const manifest = JSON.parse(readFileSync(join(runDir, 'manifest.json'), 'utf8'));
    return manifest.tasks.runner?.status === 'running' ? manifest : null;
  }, 15_000);

  const extraSpec = join(root, 'extra.json');
  writeFileSync(extraSpec, JSON.stringify({ tasks: [
    pacedTask(fixture, tasks.workspace, tasks.results, 'wait-1', 10),
    pacedTask(fixture, tasks.workspace, tasks.results, 'wait-2', 10),
  ] }), 'utf8');
  const enqueueText = runNode(SUPERVISOR, ['enqueue', '--run', runDir, '--spec', extraSpec], env);
  assert.match(enqueueText, /Enqueued 2 task\(s\): wait-1, wait-2/);
  assert.match(enqueueText, /wait-1: queued at position 1 of 2/);
  assert.match(enqueueText, /wait-2: queued at position 2 of 2/);
  assert.match(enqueueText, /waiting for a concurrency slot \(1\/1 active\)/);

  const thirdSpec = join(root, 'third.json');
  writeFileSync(thirdSpec, JSON.stringify({ tasks: [
    pacedTask(fixture, tasks.workspace, tasks.results, 'wait-3', 10),
  ] }), 'utf8');
  const enqueued = JSON.parse(runNode(SUPERVISOR, [
    'enqueue', '--run', runDir, '--spec', thirdSpec, '--json',
  ], env));
  assert.equal(enqueued.enqueued, true);
  assert.equal(enqueued.active, 1);
  assert.equal(enqueued.maxConcurrency, 1);
  assert.equal(enqueued.queued, 3);
  assert.equal(enqueued.tasks[0].status, 'queued');
  assert.equal(enqueued.tasks[0].position, 3);
  assert.equal(enqueued.tasks[0].queuedTotal, 3);
  assert.equal(enqueued.tasks[0].reason, 'awaiting_slot');
  assert.equal(enqueued.tasks[0].stalled, false);

  // `add` reports held tasks per task as well; they never start on `add`.
  const heldSpec = join(root, 'held.json');
  writeFileSync(heldSpec, JSON.stringify({ tasks: [
    pacedTask(fixture, tasks.workspace, tasks.results, 'hold-1', 10),
  ] }), 'utf8');
  const addText = runNode(SUPERVISOR, ['add', '--run', runDir, '--spec', heldSpec], env);
  assert.match(addText, /hold-1: held — not queued until enqueue --task hold-1 \(1\/1 active\)/);

  // S5 prelude + "status shows the queue reason per queued task".
  const statusText = runNode(SUPERVISOR, ['status', '--run', runDir], env);
  assert.match(statusText, /QUEUE active=1\/1\s+queued=3\s+stall-after=2m 0s/);
  assert.match(statusText, /wait-1\s+position 1 of 3/);
  assert.match(statusText, /wait-2\s+position 2 of 3/);
  assert.match(statusText, /awaiting_slot: waiting for a concurrency slot \(1\/1 active\)/);

  const statusJson = JSON.parse(runNode(SUPERVISOR, ['status', '--run', runDir, '--json'], env));
  assert.equal(statusJson.active, 1);
  assert.equal(statusJson.queue.maxConcurrency, 1);
  assert.deepEqual(statusJson.queue.queued.map((entry) => entry.id), ['wait-1', 'wait-2', 'wait-3']);
  assert.equal(statusJson.queue.queued[0].position, 1);
  assert.equal(statusJson.tasks['wait-2'].queue.reason, 'awaiting_slot');
  assert.equal(statusJson.tasks['wait-2'].queue.stalled, false);
  assert.equal(statusJson.tasks['hold-1'].status, 'held');

  // `close --abort-queued` clears queued and held tasks; the running task is
  // left to finish, and aborted tasks never launched.
  const closed = JSON.parse(runNode(SUPERVISOR, [
    'close', '--run', runDir, '--abort-queued', '--json',
  ], env));
  assert.deepEqual(closed.aborted.sort(), ['hold-1', 'wait-1', 'wait-2', 'wait-3']);

  const completed = await waitForFileChange(runDir, () => {
    const manifest = JSON.parse(readFileSync(join(runDir, 'manifest.json'), 'utf8'));
    return manifest.status === 'completed' ? manifest : null;
  }, 15_000);
  assert.equal(completed.tasks['wait-1'].status, 'aborted');
  assert.equal(completed.tasks['hold-1'].status, 'aborted');
  assert.equal(completed.tasks.runner.status, 'completed');
  assert.equal(existsSync(taskMarker(tasks.results, 'wait-1')), false);
  assert.equal(existsSync(taskMarker(tasks.results, 'wait-3')), false);
  assert.equal(existsSync(taskMarker(tasks.results, 'hold-1')), false);
  assert.equal(existsSync(taskMarker(tasks.results, 'runner')), true);
  const aborted = readJournal(runDir).filter((event) => event.to === 'aborted');
  assert.ok(aborted
    .filter((event) => event.taskId !== 'hold-1')
    .every((event) => event.cancellationRequested === true));
});

test('cancel aborts a queued task before it can start and wakes a watcher', async () => {
  const root = mkdtempSync(join(tmpdir(), 'delegate-cancel-queued-test-'));
  const fixture = writePacedFixture(root);
  const { workspace, results } = queueFixture(root, 'cancel');
  const runDir = join(root, 'run');
  const config = join(root, 'config');
  mkdirSync(config, { recursive: true });
  const env = { ...process.env, XDG_CONFIG_HOME: config };

  const specPath = join(root, 'tasks.json');
  writeFileSync(specPath, JSON.stringify({ tasks: [
    pacedTask(fixture, workspace, results, 'runner', 1_800),
    pacedTask(fixture, workspace, results, 'wait-1', 10),
  ] }), 'utf8');
  runNode(SUPERVISOR, ['start', '--spec', specPath, '--run-dir', runDir, '--max-concurrency', '1'], env);

  await waitForFileChange(runDir, () => {
    const manifest = JSON.parse(readFileSync(join(runDir, 'manifest.json'), 'utf8'));
    const runner = manifest.tasks.runner;
    const waiting = manifest.tasks['wait-1'];
    return runner?.status === 'running' && waiting?.status === 'queued' ? manifest : null;
  }, 15_000);

  const cancelText = runNode(SUPERVISOR, ['cancel', '--run', runDir, '--task', 'wait-1'], env);
  assert.match(cancelText, /Cancelled task wait-1 \(queued -> aborted\); it will never start\./);

  const statusJson = JSON.parse(runNode(SUPERVISOR, ['status', '--run', runDir, '--json'], env));
  assert.equal(statusJson.tasks['wait-1'].status, 'aborted');
  assert.equal(statusJson.queue.queued.length, 0);

  const abortedEvent = readJournal(runDir).find((event) => event.taskId === 'wait-1' && event.to === 'aborted');
  assert.ok(abortedEvent, 'queued cancel journals an aborted transition');
  assert.equal(abortedEvent.from, 'queued');
  assert.equal(abortedEvent.cancellationRequested, true);
  assert.match(abortedEvent.error, /never started/);

  const watched = JSON.parse(runNode(WATCH_ONCE, [
    '--run', runDir, '--since', String(abortedEvent.seq - 1),
  ], env));
  assert.equal(watched.taskId, 'wait-1');
  assert.equal(watched.to, 'aborted');

  const repeatError = runNodeThrows(SUPERVISOR, ['cancel', '--run', runDir, '--task', 'wait-1'], env);
  assert.match(repeatError, /already aborted/);
  const missingError = runNodeThrows(SUPERVISOR, ['cancel', '--run', runDir, '--task', 'no-such-task'], env);
  assert.match(missingError, /task not found/);

  runNode(SUPERVISOR, ['close', '--run', runDir, '--wait'], env);
  assert.equal(existsSync(taskMarker(results, 'wait-1')), false);
  assert.equal(existsSync(taskMarker(results, 'runner')), true);
});

test('cancel signals a running task, stops its daemon session by id, and records cancelled', async () => {
  const root = mkdtempSync(join(tmpdir(), 'delegate-cancel-running-test-'));
  const workspace = join(root, 'worktree');
  const runDir = join(root, 'run');
  const outDir = join(root, 'task_out');
  const binDir = join(root, 'bin');
  const config = join(root, 'config');
  mkdirSync(workspace, { recursive: true });
  mkdirSync(outDir, { recursive: true });
  mkdirSync(binDir, { recursive: true });
  mkdirSync(config, { recursive: true });
  const briefFile = join(root, 'brief.txt');
  writeFileSync(briefFile, 'Cancel brief', 'utf8');
  const env = { ...process.env, XDG_CONFIG_HOME: config };

  // The mock publishes its session id and then stays alive until signalled;
  // `session stop <id>` is recorded so the stop can be proven by session id.
  const stopLog = join(root, 'session-stop.log');
  const mockSanad = join(root, 'mock_sanad.mjs');
  writeFileSync(mockSanad, `
    import {appendFileSync, mkdirSync} from 'node:fs';
    import {dirname, resolve} from 'node:path';
    const NL = String.fromCharCode(10);
    const args = process.argv.slice(2);
    if (args[0] === 'session' && args[1] === 'stop') {
      appendFileSync(${JSON.stringify(stopLog)}, args[2] + NL);
      process.exit(0);
    }
    let outDir = '';
    for (let i = 0; i < args.length; i++) {
      if (args[i] === '--out-dir' || args[i] === '-o') outDir = args[i + 1];
    }
    const eventsPath = resolve(outDir, 'events.jsonl');
    mkdirSync(dirname(eventsPath), {recursive:true});
    appendFileSync(eventsPath, JSON.stringify({
      timestamp: new Date().toISOString(),
      type: 'running',
      session_id: 'ses_cancel_1',
      data: {},
    }) + NL);
    setInterval(() => {}, 1000);
  `, 'utf8');
  const sanadCommand = createSanadWrapper(binDir, mockSanad);

  const specPath = join(root, 'tasks.json');
  writeFileSync(specPath, JSON.stringify({ tasks: [{
    id: 'sanad-cancel',
    implementer: 'sanad',
    workspace,
    command: sanadCommand,
    args: [
      'run',
      '--brief-file', briefFile,
      '--workspace', 'ws_logical',
      '--out-dir', outDir,
      '--events',
    ],
  }] }), 'utf8');
  runNode(SUPERVISOR, ['start', '--spec', specPath, '--run-dir', runDir, '--max-concurrency', '1'], env);

  const running = await waitForFileChange(runDir, () => {
    const manifest = JSON.parse(readFileSync(join(runDir, 'manifest.json'), 'utf8'));
    const task = manifest.tasks['sanad-cancel'];
    return task.status === 'running' && task.sessionId === 'ses_cancel_1' ? manifest : null;
  }, 15_000);
  assert.equal(running.active, 1);

  const cancelled = JSON.parse(runNode(SUPERVISOR, [
    'cancel', '--run', runDir, '--task', 'sanad-cancel', '--json',
  ], env));
  assert.equal(cancelled.from, 'running');
  assert.equal(cancelled.status, 'cancelling');
  assert.equal(cancelled.signalled, 'SIGTERM');
  assert.equal(cancelled.sessionId, 'ses_cancel_1');
  assert.equal(cancelled.sessionStop.requested, true);

  const terminal = await waitForFileChange(runDir, () => {
    const manifest = JSON.parse(readFileSync(join(runDir, 'manifest.json'), 'utf8'));
    const task = manifest.tasks['sanad-cancel'];
    return task.status === 'cancelled' ? manifest : null;
  }, 15_000);
  assert.equal(terminal.tasks['sanad-cancel'].cause, 'cancelled');
  assert.equal(terminal.active, 0);

  await waitForFileChange(root, () => (
    existsSync(stopLog) && readFileSync(stopLog, 'utf8').includes('ses_cancel_1') ? true : null
  ), 15_000);

  const journal = readJournal(runDir);
  assert.ok(journal.some((event) => event.kind === 'cancel_requested' && event.signalled === 'SIGTERM'));
  assert.ok(journal.some((event) => event.taskId === 'sanad-cancel' && event.to === 'cancelled'));

  runNode(SUPERVISOR, ['close', '--run', runDir, '--wait'], env);
});

test('set-concurrency raises live slots and lowering never kills running tasks', async () => {
  const root = mkdtempSync(join(tmpdir(), 'delegate-concurrency-test-'));
  const fixture = writePacedFixture(root);
  const { workspace, results } = queueFixture(root, 'concurrency');
  const runDir = join(root, 'run');
  const config = join(root, 'config');
  mkdirSync(config, { recursive: true });
  const env = { ...process.env, XDG_CONFIG_HOME: config };

  const specPath = join(root, 'tasks.json');
  writeFileSync(specPath, JSON.stringify({ tasks: [
    pacedTask(fixture, workspace, results, 'runner', 2_000),
    pacedTask(fixture, workspace, results, 'slot-1', 1_200),
    pacedTask(fixture, workspace, results, 'slot-2', 1_200),
  ] }), 'utf8');
  runNode(SUPERVISOR, ['start', '--spec', specPath, '--run-dir', runDir, '--max-concurrency', '1'], env);

  await waitForFileChange(runDir, () => {
    const manifest = JSON.parse(readFileSync(join(runDir, 'manifest.json'), 'utf8'));
    const runner = manifest.tasks.runner;
    const waiting = manifest.tasks['slot-1'];
    return runner?.status === 'running' && waiting?.status === 'queued' ? manifest : null;
  }, 15_000);

  const raised = JSON.parse(runNode(SUPERVISOR, [
    'set-concurrency', '--run', runDir, '--max', '3', '--json',
  ], env));
  assert.equal(raised.previous, 1);
  assert.equal(raised.maxConcurrency, 3);
  assert.equal(raised.active, 3);
  assert.equal(raised.queued, 0);
  assert.deepEqual(raised.started.sort(), ['slot-1', 'slot-2']);
  assert.ok(raised.tasks.every((task) => task.status === 'started'));

  // Lowering the ceiling applies to future fills only: nothing running is
  // signalled or aborted, and the counts stay honest.
  const lowered = JSON.parse(runNode(SUPERVISOR, [
    'set-concurrency', '--run', runDir, '--max', '2', '--json',
  ], env));
  assert.equal(lowered.previous, 3);
  assert.equal(lowered.maxConcurrency, 2);
  assert.equal(lowered.active, 3);
  assert.deepEqual(lowered.started, []);

  const statusJson = JSON.parse(runNode(SUPERVISOR, ['status', '--run', runDir, '--json'], env));
  assert.equal(statusJson.maxConcurrency, 2);
  assert.equal(statusJson.active, 3);
  for (const id of ['runner', 'slot-1', 'slot-2']) {
    assert.equal(statusJson.tasks[id].status, 'running');
  }

  const invalid = runNodeThrows(SUPERVISOR, ['set-concurrency', '--run', runDir, '--max', '0'], env);
  assert.match(invalid, /--max must be a positive integer/);

  runNode(SUPERVISOR, ['close', '--run', runDir, '--wait'], env);
  const finalManifest = JSON.parse(readFileSync(join(runDir, 'manifest.json'), 'utf8'));
  assert.equal(finalManifest.status, 'completed');
  for (const id of ['runner', 'slot-1', 'slot-2']) {
    assert.equal(finalManifest.tasks[id].status, 'completed');
  }
});

test('a task waiting for a busy concurrency slot is reported, never journaled as a queue stall', async () => {
  const root = mkdtempSync(join(tmpdir(), 'delegate-queued-stall-test-'));
  const fixture = writePacedFixture(root);
  const { workspace, results } = queueFixture(root, 'stall');
  const runDir = join(root, 'run');
  const config = join(root, 'config');
  mkdirSync(config, { recursive: true });
  const env = { ...process.env, XDG_CONFIG_HOME: config };

  const specPath = join(root, 'tasks.json');
  writeFileSync(specPath, JSON.stringify({ tasks: [
    pacedTask(fixture, workspace, results, 'runner', 2_500),
    pacedTask(fixture, workspace, results, 'wait-1', 10),
  ] }), 'utf8');
  const started = JSON.parse(runNode(SUPERVISOR, [
    'start', '--spec', specPath, '--run-dir', runDir,
    '--max-concurrency', '1', '--queued-stall-ms', '400',
  ], env));
  assert.equal(started.queuedStallMs, 400);

  // Wait for the queue to be past its own threshold while the only slot is
  // busy: this is the exact shape that used to wake a coordinator (2026-11-08,
  // run12: nine `queued_stall` notices for `awaiting_slot`).
  await waitForCondition(() => {
    const manifest = JSON.parse(readFileSync(join(runDir, 'manifest.json'), 'utf8'));
    const waiter = manifest.tasks['wait-1'];
    const runner = manifest.tasks.runner;
    if (runner?.status !== 'running' || waiter?.status !== 'queued') return null;
    const queuedForMs = Date.now() - Date.parse(waiter.queuedAt);
    return queuedForMs >= 900 ? manifest : null;
  }, 15_000);

  // Nothing is journaled: a busy slot is the queue working as designed.
  assert.equal(readJournal(runDir).filter((event) => event.to === 'queued_stall').length, 0);

  // `status` still reports the wait honestly — reason, position, counts — so the
  // information is not lost, only kept out of the actionable stream.
  const statusText = runNode(SUPERVISOR, ['status', '--run', runDir], env);
  assert.doesNotMatch(statusText, /QUEUED_STALL/);
  assert.match(statusText, /awaiting_slot: waiting for a concurrency slot \(1\/1 active\)/);
  assert.match(statusText, /stall-after=400ms/);
  const statusJson = JSON.parse(runNode(SUPERVISOR, ['status', '--run', runDir, '--json'], env));
  assert.equal(statusJson.tasks['wait-1'].queue.reason, 'awaiting_slot');
  assert.equal(statusJson.tasks['wait-1'].queue.stalled, false);
  assert.equal(statusJson.queue.queued[0].stalled, false);
  assert.equal(statusJson.queuedStallMs, 400);

  // The coordinator's stream stays silent while the queue is only waiting.
  const watchOutput = execFileSync(process.execPath, [
    SUPERVISOR, 'watch', '--run', runDir, '--cursor', join(root, 'cursor.json'),
    '--once', '--timeout-sec', '2',
  ], { encoding: 'utf8', env, stdio: ['ignore', 'pipe', 'pipe'] });
  assert.doesNotMatch(watchOutput, /queued_stall/);

  runNode(SUPERVISOR, ['close', '--run', runDir, '--wait'], env);
  const finalManifest = JSON.parse(readFileSync(join(runDir, 'manifest.json'), 'utf8'));
  assert.equal(finalManifest.status, 'completed');
  assert.equal(finalManifest.tasks['wait-1'].status, 'completed');
  assert.equal(finalManifest.tasks['wait-1'].queueStall, null);
});

// ---------------------------------------------------------------------------
// Coordinator-facing supervisor gaps (W1-W8).
//
// Every test here uses fake processes (a scripted `sanad` mock) and compressed
// time (millisecond thresholds, so a 15-minute silence or a 15-second launch
// verification is exercised in milliseconds) instead of sleeping for real.
// ---------------------------------------------------------------------------

// A scripted `sanad` CLI: it answers `run`, `session stop`, and
// `session steer`, and records every invocation so a test can assert the exact
// argv the supervisor produced. Behaviour is driven by MOCK_* environment
// variables that the supervisor passes through to the task process.
function writeSanadMock(root) {
  const scriptPath = join(root, 'mock_sanad.mjs');
  writeFileSync(scriptPath, `
    import {appendFileSync, existsSync, mkdirSync, readFileSync, writeFileSync} from 'node:fs';
    const args = process.argv.slice(2);
    const log = process.env.MOCK_LOG;
    const record = (entry) => { if (log) appendFileSync(log, JSON.stringify({...entry, time: Date.now()}) + '\\n'); };
    const readFlag = (flag) => { const i = args.indexOf(flag); return i === -1 ? null : args[i + 1]; };

    if (args[0] === 'session' && args[1] === 'steer') {
      const messageFile = readFlag('--message-file');
      record({
        kind: 'steer',
        argv: args,
        session: readFlag('--session'),
        gateway: readFlag('--gateway-url'),
        home: readFlag('--home'),
        body: messageFile ? readFileSync(messageFile, 'utf8') : null,
      });
      if (args.includes('--json')) process.stdout.write(JSON.stringify({request_id: 'req_cli_steer_1'}) + '\\n');
      process.exit(Number(process.env.MOCK_STEER_EXIT || 0));
    }
    if (args[0] === 'session' && args[1] === 'stop') {
      record({kind: 'stop', argv: args});
      process.exit(0);
    }
    // 'sanad session retry <id> [--provider <id>] [--model <id>] [--json]' is the
    // recovery command a blocked headless worker needs. The mock answers like the
    // real CLI: 'retrying' with a request id, or the configured failure code.
    if (args[0] === 'session' && args[1] === 'retry') {
      record({
        kind: 'retry',
        argv: args,
        session: args[2],
        provider: readFlag('--provider'),
        model: readFlag('--model'),
        home: readFlag('--home'),
        gateway: readFlag('--gateway-url'),
      });
      if (args.includes('--json')) {
        process.stdout.write(JSON.stringify({status: 'retrying', request_id: 'req_cli_retry_' + args[2]}) + '\\n');
      }
      if (process.env.MOCK_RETRY_STDERR) process.stderr.write(process.env.MOCK_RETRY_STDERR + '\\n');
      process.exit(Number(process.env.MOCK_RETRY_EXIT || 0));
    }

    if (args[0] === 'session' && args[1] === 'show') {
      // 'sanad session show <id> --json' is how a supervisor observes a turn whose
      // worker is gone. The fixture's answer is a file the test rewrites, so a
      // follow poll can walk through running -> needs_input -> idle.
      const sessionFile = process.env.MOCK_SESSION_FILE;
      record({
        kind: 'show',
        argv: args,
        session: args[2],
        home: readFlag('--home'),
        gateway: readFlag('--gateway-url'),
      });
      let body = null;
      try { body = JSON.parse(readFileSync(sessionFile, 'utf8')); } catch {}
      if (!body || body.__unreadable) {
        // Two failure shapes, because the difference between them is the whole
        // 2026-11-09 defect: a transport failure (a daemon restart) must never
        // end a follow, while a session the daemon says it does not know must.
        const transient = body && body.__unreadable === 'transient';
        const sessionId = (body && body.session_id) || 'ses_mock_1';
        const error = transient
          ? 'SocketException: Connection refused (errno = 61)'
          : 'Session ' + sessionId + ' was not found on this daemon.';
        process.stderr.write('Error: ' + (transient ? 'Failed to show session: ' : '') + error);
        process.stdout.write(JSON.stringify(transient
          ? {exit_code: 1, error}
          : {exit_code: 1, error_code: 'session_not_found', session_id: sessionId, error}));
        process.exit(Number(process.env.MOCK_SHOW_EXIT || 1));
      }
      const payload = {...body};
      delete payload.__unreadable;
      const exitCode = Number(payload.__exit || 0);
      delete payload.__exit;
      process.stdout.write(JSON.stringify(payload) + '\\n');
      process.exit(exitCode);
    }

    const outDir = readFlag('--out-dir');
    const brief = readFlag('--brief-file');
    // How many spawns already ran: exit 78 is the daemon-health pre-check, and a
    // relaunch is only observable if the fixture can fail the first N times.
    const priorRuns = (() => {
      if (!log) return 0;
      try {
        return readFileSync(log, 'utf8').split('\\n').filter(Boolean)
          .map((line) => JSON.parse(line)).filter((entry) => entry.kind === 'run').length;
      } catch { return 0; }
    })();
    const briefText = brief ? readFileSync(brief, 'utf8').trim() : '';
    const exit78Prefix = 'exit78x';
    const exit78Count = briefText.startsWith(exit78Prefix)
      && /^[0-9]+$/.test(briefText.slice(exit78Prefix.length))
      ? Number(briefText.slice(exit78Prefix.length))
      : null;
    const exit78Now = (() => {
      if (exit78Count == null) return false;
      if (!log) return true;
      try {
        const prior78 = readFileSync(log, 'utf8')
          .split(String.fromCharCode(10))
          .filter(Boolean)
          .map((line) => JSON.parse(line))
          .filter((entry) => entry.kind === 'run' && entry.exit78 === true
            && String(entry.briefBody ?? '').trim() === briefText).length;
        return prior78 < exit78Count;
      } catch { return true; }
    })();
    record({
      kind: 'run',
      argv: args,
      brief,
      briefBody: brief ? readFileSync(brief, 'utf8') : null,
      ...(exit78Count != null ? {exit78: exit78Now} : {}),
    });
    mkdirSync(outDir, {recursive: true});
    if (exit78Count != null) {
      if (exit78Now) process.exit(78);
    } else if (priorRuns < Number(process.env.MOCK_78_TIMES || 0)) process.exit(78);
    const timeline = outDir + '/events.jsonl';
    const emit = (entry) => appendFileSync(timeline, JSON.stringify({timestamp: new Date().toISOString(), ...entry}) + '\\n');

    // The session this attempt runs in. An explicit '--session' pin is honoured
    // the way the real CLI honours it, MOCK_SESSION forces one fixed id,
    // MOCK_SESSION_SEQ numbers the attempts, and MOCK_SESSION='' reports none.
    const pinnedSession = readFlag('--session');
    const defaultSession = process.env.MOCK_SESSION_SEQ === '1' ? 'ses_mock_' + (priorRuns + 1) : 'ses_mock_1';
    const sessionId = process.env.MOCK_SESSION === ''
      ? null
      : (process.env.MOCK_SESSION || pinnedSession || defaultSession);
    emit({type: 'running', session_id: sessionId});
    emit({type: 'tool_use', part: {type: 'tool', tool: 'read', state: {status: 'completed', input: {filePath: 'a'}}}});

    // A worker that exits while the daemon still owns its turn. Only the durable
    // session can report the turn afterwards, so the fixture writes the early
    // verdict run7 produced (a contradictory 'failed') and then dies.
    const earlyBrief = brief ? readFileSync(brief, 'utf8').trim() : '';
    const runExit = process.env.MOCK_RUN_EXIT
      ? Number(process.env.MOCK_RUN_EXIT)
      : (earlyBrief === 'exit1' ? 1 : null);
    // A task that the daemon leaves blocked: the process stays alive (like a real
    // 'sanad run' waiting for a recovery command), so only an external retry can
    // resume it. MOCK_BLOCK_MS bounds the block so a test can end cleanly.
    const blockCause = process.env.MOCK_BLOCK_CAUSE;
    if (runExit != null) {
      if (process.env.MOCK_RUN_EARLY_RESULT === '1') {
        writeFileSync(outDir + '/result.json', JSON.stringify({
          status: process.env.MOCK_RUN_EARLY_STATUS || 'failed',
          exit_code: runExit,
          cause: process.env.MOCK_RUN_EARLY_CAUSE || 'provider_timeout',
          started_at: new Date(Date.now() - 60000).toISOString(),
          ended_at: new Date().toISOString(),
          text: 'the worker exited before the turn finished.',
        }));
      }
      emit({type: 'failed', data: {cause: process.env.MOCK_RUN_EARLY_CAUSE || 'provider_timeout'}});
      setTimeout(() => process.exit(runExit), Number(process.env.MOCK_RUN_EXIT_DELAY_MS || 25));
      setInterval(() => {}, 1000);
    } else if (blockCause) {
      const blockMs = Number(process.env.MOCK_BLOCK_MS || 3000);
      const retryAfter = process.env.MOCK_RETRY_AFTER ? Number(process.env.MOCK_RETRY_AFTER) : null;
      setTimeout(() => emit({
        type: 'blocked',
        data: {cause: blockCause, ...(retryAfter ? {retry_after: retryAfter} : {})},
      }), Number(process.env.MOCK_BLOCK_AT || 20));
      if (process.env.MOCK_BLOCK_NEVER === '1') {
        setInterval(() => {}, 1000);
      } else {
        setTimeout(() => {
          emit({type: 'resumed', session_id: sessionId});
          setTimeout(() => {
            writeFileSync(outDir + '/result.json', JSON.stringify({
              status: 'completed',
              exit_code: 0,
              started_at: new Date(Date.now() - blockMs).toISOString(),
              ended_at: new Date().toISOString(),
              text: 'recovered after the block.',
            }));
            emit({type: 'completed'});
            process.exit(0);
          }, 30);
        }, blockMs);
      }
    } else {

    const progressAt = Number(process.env.MOCK_PROGRESS_AT || 0);
    if (progressAt > 0) {
      setTimeout(() => emit({type: 'tool_use', part: {type: 'tool', tool: 'edit', state: {status: 'completed', input: {filePath: 'b'}}}}), progressAt);
    }
    const progressAgain = Number(process.env.MOCK_PROGRESS_AGAIN_AT || 0);
    if (progressAgain > 0) {
      setTimeout(() => emit({type: 'tool_use', part: {type: 'tool', tool: 'edit', state: {status: 'completed', input: {filePath: 'c'}}}}), progressAgain);
    }

    // A turn the daemon is retrying on its own: the event shape a rate limit or
    // a usage window produces, with an optional stated retry-after.
    const retryingCause = process.env.MOCK_RETRYING_CAUSE;
    if (retryingCause) {
      setTimeout(() => emit({
        type: 'retrying',
        data: {
          status: 'retrying',
          code: retryingCause,
          cause: retryingCause,
          retry_attempt: 1,
          retry_budget: 3,
          ...(process.env.MOCK_RETRYING_AFTER ? {retry_after_ms: Number(process.env.MOCK_RETRYING_AFTER)} : {}),
        },
      }), Number(process.env.MOCK_RETRYING_AT || 20));
    }

    // A brief whose whole content is a number is a compressed-time duration for
    // this task, so one run can hold tasks with different lengths.
    const runMs = /^\\d+$/.test(briefText) ? Number(briefText) : Number(process.env.MOCK_RUN_MS || 400);
    const complete = () => {
      writeFileSync(outDir + '/result.json', JSON.stringify({
        status: process.env.MOCK_STATUS || 'completed',
        exit_code: 0,
        branch: process.env.MOCK_BRANCH || null,
        head_sha: process.env.MOCK_SHA || null,
        pr_url: process.env.MOCK_PR || null,
        // A real 'sanad run --json' artifact carries the session it ran in; a
        // fixture can report it only here, with no lifecycle event naming it.
        ...(process.env.MOCK_RESULT_SESSION ? {session_id: process.env.MOCK_RESULT_SESSION} : {}),
        text: process.env.MOCK_TEXT || 'Mock summary line.',
      }));
      emit({type: 'completed'});
      process.exit(0);
    };
    // The fixture stays live until the test creates the release marker, so a
    // loaded host can never complete the task before the snapshot reads it.
    const holdFile = process.env.MOCK_HOLD_FILE;
    if (holdFile) {
      const hold = setInterval(() => {
        if (!existsSync(holdFile)) return;
        clearInterval(hold);
        setTimeout(complete, runMs);
      }, 20);
    } else {
      setTimeout(complete, runMs);
    }
    }
  `, 'utf8');
  return createSanadWrapper(root, scriptPath);
}

function sanadTask(root, id, overrides = {}) {
  const workspace = overrides.workspace || root;
  const outDir = join(root, `out-${id}`);
  return {
    id,
    implementer: 'sanad',
    workspace,
    command: overrides.command || writeSanadMock(root),
    args: [
      'run',
      '--brief-file', overrides.briefFile || join(root, 'brief.md'),
      '--workspace', 'ws-brief',
      '--execution-root', workspace,
      '--out-dir', outDir,
      '--events',
    ],
    ...(overrides.task || {}),
  };
}

function writeSpec(root, tasks, name = 'tasks.json') {
  const specPath = join(root, name);
  writeFileSync(specPath, JSON.stringify({ tasks }), 'utf8');
  return specPath;
}

function writeBrief(root, name, content) {
  const path = join(root, name);
  writeFileSync(path, content, 'utf8');
  return path;
}

function processIsAlive(pid) {
  if (!Number.isInteger(pid) || pid <= 0) return false;
  try {
    process.kill(pid, 0);
    return true;
  } catch {
    return false;
  }
}

function readJsonFile(path) {
  return JSON.parse(readFileSync(path, 'utf8'));
}

// A fixture-owned clock: the worker/read-only queue verdict reads this instant
// instead of wall time, so eligibility cannot race a test assertion.
function writeTestClock(path, nowMs) {
  const temporary = `${path}.tmp`;
  writeFileSync(temporary, String(nowMs), 'utf8');
  renameSync(temporary, path);
}

// A control request that calls `launchAvailable` synchronously before it is
// acknowledged, used as a deterministic scheduler checkpoint.
function schedulerCheckpoint(runDir, env) {
  return JSON.parse(runNode(SUPERVISOR, [
    'set-concurrency', '--run', runDir, '--max', '1', '--json',
  ], env));
}

function waitForCondition(predicate, timeoutMs = 10_000, intervalMs = 50) {
  return new Promise((resolvePromise, reject) => {
    const deadline = Date.now() + timeoutMs;
    const check = () => {
      try {
        const value = predicate();
        if (value) {
          resolvePromise(value);
          return;
        }
      } catch {
        // Keep polling until the deadline; a partially written file is transient.
      }
      if (Date.now() >= deadline) {
        reject(new Error(`condition not met within ${timeoutMs}ms`));
        return;
      }
      setTimeout(check, intervalMs);
    };
    check();
  });
}

test('watch replays actionable events across a restart without loss or duplication', async () => {
  const root = realpathSync(mkdtempSync(join(tmpdir(), 'delegate-watch-replay-test-')));
  const runDir = join(root, 'run');
  const cursorPath = join(root, 'cursor.json');
  const logPath = join(root, 'mock.log');
  const env = {
    ...process.env,
    MOCK_LOG: logPath,
    MOCK_RUN_MS: '400',
  };
  // Staggered durations: the first task settles long before the second, so each
  // watcher batch is deterministic.
  const tasks = [
    sanadTask(root, 'first', { briefFile: writeBrief(root, 'brief.md', '600') }),
    sanadTask(root, 'second', { briefFile: writeBrief(root, 'brief2.md', '3000') }),
  ];
  const specPath = writeSpec(root, tasks);

  runNode(SUPERVISOR, ['start', '--spec', specPath, '--run-dir', runDir, '--max-concurrency', '2'], env);

  // One completion is handled, then the watcher disappears (the coordinator is
  // re-invoked per batch, so a restart is the normal case).
  const firstEvent = JSON.parse(runNode(SUPERVISOR, [
    'watch', '--run', runDir, '--cursor', cursorPath, '--once', '--json', '--timeout-sec', '10',
  ], env));
  assert.equal(firstEvent.taskId, 'first');
  assert.equal(firstEvent.to, 'completed');
  assert.equal(firstEvent.actionable, true);
  assert.equal(firstEvent.result.status, 'completed');
  assert.equal(firstEvent.result.path, join(root, 'out-first', 'result.json'));
  assert.ok(firstEvent.elapsedMs >= 0);

  // The cursor is durable state, not a process-local counter.
  const cursorAfterFirst = readJsonFile(cursorPath);
  assert.equal(cursorAfterFirst.version, 'delegate-watch-cursor.v1');
  assert.ok(cursorAfterFirst.runs[runDir].seq >= firstEvent.seq);

  const secondEvent = JSON.parse(runNode(SUPERVISOR, [
    'watch', '--run', runDir, '--cursor', cursorPath, '--once', '--json', '--timeout-sec', '10',
  ], env));
  assert.equal(secondEvent.taskId, 'second');
  assert.equal(secondEvent.to, 'completed');
  assert.notEqual(secondEvent.seq, firstEvent.seq);

  // Nothing is replayed twice: the same cursor, now that both tasks are done.
  runNode(SUPERVISOR, ['close', '--run', runDir, '--wait'], env);
  const replay = execFileSync(process.execPath, [
    SUPERVISOR, 'watch', '--run', runDir, '--cursor', cursorPath, '--once', '--timeout-sec', '2',
  ], { encoding: 'utf8', env, stdio: ['ignore', 'pipe', 'pipe'] });
  assert.equal(replay.trim(), '');

  // Nothing is lost either: a fresh cursor (a watcher that never ran before)
  // replays every actionable event of the whole run.
  const freshCursor = join(root, 'cursor-fresh.json');
  const batch = runNode(SUPERVISOR, [
    'watch', '--run', runDir, '--cursor', freshCursor, '--once', '--json', '--timeout-sec', '5',
  ], env).trim().split('\n').filter(Boolean).map((line) => JSON.parse(line));
  assert.deepEqual(batch.map((entry) => entry.taskId).sort(), ['first', 'second']);
  assert.ok(batch.every((entry) => entry.to === 'completed'));
});

test('the watch cursor is written atomically and never observed half-written', async () => {
  const root = realpathSync(mkdtempSync(join(tmpdir(), 'delegate-watch-cursor-test-')));
  const runDir = join(root, 'run');
  const cursorPath = join(root, 'cursor.json');
  const env = {
    ...process.env,
    MOCK_LOG: join(root, 'mock.log'),
    MOCK_RUN_MS: '1200',
  };
  const specPath = writeSpec(root, [sanadTask(root, 'one'), sanadTask(root, 'two')]);
  writeBrief(root, 'brief.md', 'brief');
  runNode(SUPERVISOR, ['start', '--spec', specPath, '--run-dir', runDir, '--max-concurrency', '2'], env);

  const watcher = spawn(process.execPath, [
    SUPERVISOR, 'watch', '--run', runDir, '--cursor', cursorPath, '--timeout-sec', '6',
  ], { env, stdio: ['ignore', 'pipe', 'pipe'] });
  let observed = '';
  watcher.stdout.setEncoding('utf8');
  watcher.stdout.on('data', (chunk) => { observed += chunk; });

  // Read the cursor repeatedly while the watcher advances it: a temp-file +
  // rename write can never expose a partial document.
  const reads = [];
  const deadline = Date.now() + 2_500;
  while (Date.now() < deadline) {
    if (existsSync(cursorPath)) reads.push(readJsonFile(cursorPath));
    await new Promise((resolvePromise) => setTimeout(resolvePromise, 25));
  }
  assert.ok(reads.length > 5, 'expected the cursor to be readable while watching');
  for (const cursor of reads) {
    assert.equal(cursor.version, 'delegate-watch-cursor.v1');
    assert.ok(Number.isInteger(cursor.runs[runDir].seq));
  }
  watcher.kill('SIGTERM');
  await collectProcess(watcher);
  assert.match(observed, /one/);

  // The atomic write leaves no temporary sibling behind.
  const leftovers = readdirSync(root).filter((entry) => entry.startsWith('cursor.json.') && entry.endsWith('.tmp'));
  assert.deepEqual(leftovers, []);
  const finalCursor = readJsonFile(cursorPath);
  assert.ok(finalCursor.runs[runDir].seq >= 1);
  // The `start` above owns a supervisor process that outlives the watcher this
  // test kills. Without closing it the run leaks one live supervisor into every
  // later test in the suite (2026-11-10: reaped by another file's teardown).
  runNode(SUPERVISOR, ['close', '--run', runDir, '--wait'], env);
});

test('progress_stall is journaled once per stall and progress_resumed clears it', async () => {
  const root = realpathSync(mkdtempSync(join(tmpdir(), 'delegate-progress-stall-test-')));
  const runDir = join(root, 'run');
  const env = {
    ...process.env,
    MOCK_LOG: join(root, 'mock.log'),
    // Compressed time: silence past 400ms, one progress burst at 900ms, then a
    // second silent stretch before the task finishes.
    MOCK_PROGRESS_AT: '900',
    MOCK_RUN_MS: '1800',
  };
  writeBrief(root, 'brief.md', 'brief');
  const specPath = writeSpec(root, [
    sanadTask(root, 'silent', { task: { progressStallMs: 400 } }),
  ]);
  runNode(SUPERVISOR, ['start', '--spec', specPath, '--run-dir', runDir, '--max-concurrency', '1'], env);

  await waitForCondition(
    () => readJournal(runDir).some((event) => event.kind === 'progress_stall'),
    8_000,
  );
  // One read is not enough under load: the 900 ms progress burst can land
  // between the stall notice and the read, so the observation is retried inside a
  // bounded window instead of asserting on a single racing snapshot.
  const midStatus = await waitForCondition(() => {
    const snapshot = JSON.parse(runNode(SUPERVISOR, ['status', '--run', runDir, '--json'], env));
    return snapshot.tasks.silent.progress.stalled ? snapshot : null;
  }, 3_000);
  assert.equal(midStatus.tasks.silent.progress.stalled, true);
  assert.equal(midStatus.tasks.silent.progress.thresholdMs, 400);
  assert.ok(midStatus.tasks.silent.progressStall !== null);

  await waitForCondition(
    () => readJournal(runDir).some((event) => event.to === 'completed'),
    10_000,
  );

  const journal = readJournal(runDir);
  const stalls = journal.filter((event) => event.kind === 'progress_stall');
  const resumes = journal.filter((event) => event.kind === 'progress_resumed');
  // One stall before the progress burst, one after: never a stream of repeats.
  // The count is only exact when a compressed 400 ms tick lands where the test
  // expects, so the invariant is asserted instead: stalls and resumes alternate,
  // a stall is never journaled twice for the same silence.
  assert.ok(stalls.length >= 2, 'each silent stretch is reported');
  assert.ok(resumes.length >= 1);
  assert.equal(stalls[0].thresholdMs, 400);
  assert.ok(stalls[0].silentForMs >= 400);
  assert.equal(stalls[1].taskId, 'silent');
  const stallKinds = journal
    .filter((event) => ['progress_stall', 'progress_resumed'].includes(event.kind))
    .map((event) => event.kind);
  assert.equal(stallKinds[0], 'progress_stall');
  for (let index = 1; index < stallKinds.length; index += 1) {
    assert.notEqual(stallKinds[index], stallKinds[index - 1], 'a stall is never repeated before its resume');
  }

  // A stall notice is actionable for a coordinator; the resume is not.
  const watchBatch = runNode(SUPERVISOR, [
    'watch', '--run', runDir, '--cursor', join(root, 'cursor.json'), '--once', '--json', '--timeout-sec', '5',
  ], env).trim().split('\n').filter(Boolean).map((line) => JSON.parse(line));
  const watched = watchBatch[0];
  assert.equal(watched.to, 'progress_stall');
  assert.equal(watched.actionable, true);
  const stalledKinds = journal.filter((event) => ['progress_stall', 'progress_resumed'].includes(event.kind))
    .map((event) => event.kind);
  assert.equal(stalledKinds[0], 'progress_stall');
  assert.equal(stalledKinds[1], 'progress_resumed');
  // The run's supervisor is not the task: it stays alive after the last task
  // settles. Closing it here is what keeps one started supervisor from outliving
  // this test and loading every test that runs after it.
  runNode(SUPERVISOR, ['close', '--run', runDir, '--wait'], env);
});

test('a long provider wait is journaled once and wakes the watcher', async () => {
  const root = realpathSync(mkdtempSync(join(tmpdir(), 'delegate-provider-wait-run-test-')));
  const runDir = join(root, 'run');
  const clockPath = join(root, 'clock');
  const holdPath = join(root, 'hold');
  writeTestClock(clockPath, Date.now());
  const env = {
    ...process.env,
    MOCK_LOG: join(root, 'mock.log'),
    // The daemon retries on its own and stays parked: the shape of a usage
    // window, which publishes no further output while it waits.
    MOCK_RETRYING_CAUSE: 'rate_limit',
    MOCK_HOLD_FILE: holdPath,
    SANAD_SUPERVISOR_TEST_CLOCK_FILE: clockPath,
  };
  writeBrief(root, 'brief.md', 'brief');
  const waiter = sanadTask(root, 'waiter');
  waiter.args = [...waiter.args, '--provider', 'inst-wait', '--model', 'model-wait'];
  const specPath = writeSpec(root, [waiter]);
  runNode(SUPERVISOR, [
    'start', '--spec', specPath, '--run-dir', runDir, '--max-concurrency', '1',
    '--progress-stall-ms', '400', '--verify-ms', '0',
  ], env);

  const entered = await waitForDurableJournalEvent(runDir, {
    taskId: 'waiter',
    afterSeq: 0,
    fixtureBudgetMs: 2_000,
    timeoutMs: 10_000,
    predicate: (event) => event.to === 'retrying',
  });
  assert.equal(
    readJournal(runDir).some((event) => event.kind === 'provider_wait'),
    false,
    'a wait that just started is not reported',
  );

  // The fixture clock is the only thing that moves: a real three-minute wait
  // would never fit a test, and the worker reads this same seam in production.
  writeTestClock(clockPath, Date.now() + 181_000);
  const reported = await waitForDurableJournalEvent(runDir, {
    taskId: 'waiter',
    afterSeq: entered.event.seq,
    fixtureBudgetMs: 2_000,
    timeoutMs: 10_000,
    predicate: (event) => event.kind === 'provider_wait',
  });
  assert.equal(reported.event.provider, 'inst-wait');
  assert.equal(reported.event.model, 'model-wait');
  assert.equal(reported.event.cause, 'rate_limit');
  assert.ok(reported.event.waitedMs >= 180_000);

  // The coordinator interface wakes on it like on the other actionable events.
  const batch = runNode(SUPERVISOR, [
    'watch', '--run', runDir, '--cursor', join(root, 'cursor.json'), '--once', '--json', '--timeout-sec', '5',
  ], env).trim().split('\n').filter(Boolean).map((line) => JSON.parse(line));
  const watched = batch.find((entry) => entry.kind === 'provider_wait');
  assert.ok(watched, 'watch must print the provider wait');
  assert.equal(watched.actionable, true);
  assert.match(watched.line, /provider_wait/);
  assert.match(watched.line, /inst-wait\/model-wait/);
  assert.match(watched.line, /waited /);

  // Release the fixture, then close the run this test started.
  writeFileSync(holdPath, 'release');
  await waitForDurableJournalEvent(runDir, {
    taskId: 'waiter',
    afterSeq: reported.event.seq,
    fixtureBudgetMs: 2_000,
    timeoutMs: 10_000,
    predicate: (event) => event.to === 'completed',
  });
  assert.equal(
    readJournal(runDir).filter((event) => event.kind === 'provider_wait').length,
    1,
    'one wait is one event, however many monitor ticks observed it',
  );
  runNode(SUPERVISOR, ['close', '--run', runDir, '--wait'], env);
});

test('a streaming task that publishes no timeline record is never reported as a progress stall', async () => {
  const root = realpathSync(mkdtempSync(join(tmpdir(), 'delegate-progress-signal-test-')));
  const runDir = join(root, 'run');
  const config = join(root, 'config');
  mkdirSync(config, { recursive: true });
  const env = { ...process.env, XDG_CONFIG_HOME: config };
  const fixture = writeStreamingFixture(root);
  const { workspace, results } = queueFixture(root, 'streaming');
  const specPath = writeSpec(root, [
    streamingTask(fixture, workspace, results, 'streaming', { runMs: 2_000, progressStallMs: 300 }),
  ]);
  runNode(SUPERVISOR, ['start', '--spec', specPath, '--run-dir', runDir, '--max-concurrency', '1'], env);

  // Past several thresholds while the task streamed output the whole time: the
  // old clock read `startedAt` here and woke a coordinator at exactly the limit.
  const snapshot = await waitForCondition(() => {
    const manifest = readJsonFile(join(runDir, 'manifest.json'));
    const state = manifest.tasks.streaming;
    if (state?.status !== 'running') return null;
    const elapsedMs = Date.now() - Date.parse(state.startedAt);
    return elapsedMs >= 900 ? manifest : null;
  }, 15_000);
  assert.ok(snapshot.tasks.streaming.lastProgressAt > snapshot.tasks.streaming.startedAt,
    'stream output must advance the progress clock');
  const statusJson = JSON.parse(runNode(SUPERVISOR, ['status', '--run', runDir, '--json'], env));
  assert.equal(statusJson.tasks.streaming.progress.stalled, false);

  await waitForCondition(
    () => readJournal(runDir).some((event) => event.to === 'completed'),
    15_000,
  );
  // Not one false notice for the whole run.
  assert.equal(readJournal(runDir).filter((event) => event.kind === 'progress_stall').length, 0);
  runNode(SUPERVISOR, ['close', '--run', runDir, '--wait'], env);
});

test('a real silence is still reported once, cleared by progress_resumed, and never repeated while work continues', async () => {
  const root = realpathSync(mkdtempSync(join(tmpdir(), 'delegate-progress-resume-test-')));
  const runDir = join(root, 'run');
  const config = join(root, 'config');
  mkdirSync(config, { recursive: true });
  const env = { ...process.env, XDG_CONFIG_HOME: config };
  const fixture = writeStreamingFixture(root);
  const { workspace, results } = queueFixture(root, 'resume');
  const specPath = writeSpec(root, [
    // Silent past its 300 ms threshold, then streaming until it finishes.
    streamingTask(fixture, workspace, results, 'late', { runMs: 2_400, quietMs: 1_000, progressStallMs: 300 }),
  ]);
  runNode(SUPERVISOR, ['start', '--spec', specPath, '--run-dir', runDir, '--max-concurrency', '1'], env);

  const stall = await waitForCondition(
    () => readJournal(runDir).find((event) => event.kind === 'progress_stall') ?? null,
    15_000,
  );
  assert.equal(stall.taskId, 'late');
  assert.equal(stall.thresholdMs, 300);
  assert.ok(stall.silentForMs >= 300, `silent for ${stall.silentForMs}ms`);
  assert.ok(Number.isFinite(Date.parse(stall.lastProgressAt)),
    'the notice names the clock the silence was measured from');

  const resumed = await waitForCondition(
    () => readJournal(runDir).find((event) => event.kind === 'progress_resumed') ?? null,
    15_000,
  );
  assert.ok(resumed.silentForMs >= 300);

  await waitForCondition(
    () => readJournal(runDir).some((event) => event.to === 'completed'),
    15_000,
  );
  const journal = readJournal(runDir);
  // One stall for one silence: resuming work must never re-fire the notice.
  assert.equal(journal.filter((event) => event.kind === 'progress_stall').length, 1);
  assert.equal(journal.filter((event) => event.kind === 'progress_resumed').length, 1);
  const manifest = readJsonFile(join(runDir, 'manifest.json'));
  assert.equal(manifest.tasks.late.progressStall, null, 'a resumed task must not stay flagged');

  // `watch` prints the actionable stall only. The resume notice and the routine
  // transitions stay out of the coordinator's stream unless `--all` asks for them.
  const watchArgs = ['watch', '--run', runDir, '--once', '--json', '--timeout-sec', '5'];
  const actionable = execFileSync(process.execPath, [
    SUPERVISOR, ...watchArgs, '--cursor', join(root, 'cursor-actionable.json'),
  ], { encoding: 'utf8', env, stdio: ['ignore', 'pipe', 'pipe'] })
    .trim().split('\n').filter(Boolean).map((line) => JSON.parse(line));
  assert.ok(actionable.length > 0);
  assert.ok(actionable.every((entry) => entry.actionable === true));
  assert.deepEqual(actionable.map((entry) => entry.to), ['progress_stall', 'completed']);

  const everything = execFileSync(process.execPath, [
    SUPERVISOR, ...watchArgs, '--all', '--cursor', join(root, 'cursor-all.json'),
  ], { encoding: 'utf8', env, stdio: ['ignore', 'pipe', 'pipe'] })
    .trim().split('\n').filter(Boolean).map((line) => JSON.parse(line));
  assert.ok(everything.length > actionable.length, '--all must include the non-actionable records');
  assert.ok(everything.some((entry) => entry.to === 'progress_resumed' && entry.actionable === false));

  runNode(SUPERVISOR, ['close', '--run', runDir, '--wait'], env);
});

test('a task left running by a dead supervisor is repaired to failed/worker_lost', async () => {
  const root = realpathSync(mkdtempSync(join(tmpdir(), 'delegate-worker-lost-test-')));
  const runDir = join(root, 'run');
  const env = {
    ...process.env,
    MOCK_LOG: join(root, 'mock.log'),
    MOCK_RUN_MS: '60000',
  };
  writeBrief(root, 'brief.md', 'brief');
  const specPath = writeSpec(root, [sanadTask(root, 'stuck')]);
  const started = JSON.parse(runNode(SUPERVISOR, [
    'start', '--spec', specPath, '--run-dir', runDir, '--max-concurrency', '1',
  ], env));

  const manifestPath = join(runDir, 'manifest.json');
  const running = await waitForCondition(() => {
    const manifest = readJsonFile(manifestPath);
    return manifest.tasks.stuck.status === 'running' ? manifest : null;
  });
  const taskPid = running.tasks.stuck.pid;
  assert.ok(Number.isInteger(taskPid));

  // The supervisor dies while its task process keeps running. A live orphan is
  // still running, so it is reported as orphaned rather than failed - and the
  // coordinator is woken once to decide what to do with it.
  process.kill(started.supervisorPid, 'SIGKILL');
  try {
    const orphaned = JSON.parse(runNode(SUPERVISOR, ['status', '--run', runDir, '--json'], env));
    assert.equal(orphaned.status, 'stale');
    assert.equal(orphaned.tasks.stuck.status, 'running');
    assert.equal(orphaned.tasks.stuck.orphaned, true);
    assert.equal(orphaned.tasks.stuck.orphanPid, taskPid);
    const orphanNotice = readJournal(runDir).find((event) => event.kind === 'worker_orphaned');
    assert.ok(orphanNotice, 'the orphan must be journaled once');
    assert.equal(orphanNotice.orphanPid, taskPid);
    const orphanWatch = JSON.parse(runNode(SUPERVISOR, [
      'watch', '--run', runDir, '--cursor', join(root, 'cursor-orphan.json'), '--once', '--json', '--timeout-sec', '5',
    ], env).trim().split('\n').filter(Boolean)[0]);
    // The supervisor's death is the first actionable fact, and it is distinct
    // from the per-task orphan notice that follows it.
    assert.equal(orphanWatch.kind, 'supervisor_dead');
    assert.equal(orphanWatch.actionable, true);
    assert.deepEqual(orphanWatch.nonTerminal, ['stuck']);
    assert.match(orphanWatch.line, /supervisor_dead/);
    const orphanEvents = runNode(SUPERVISOR, [
      'watch', '--run', runDir, '--cursor', join(root, 'cursor-orphan-all.json'), '--once', '--json', '--timeout-sec', '5',
    ], env).trim().split('\n').filter(Boolean).map((line) => JSON.parse(line));
    assert.deepEqual(orphanEvents.map((entry) => entry.kind), ['supervisor_dead', 'worker_orphaned']);
    assert.equal(readJournal(runDir).filter((event) => event.kind === 'supervisor_dead').length, 1);
    // A second read must not repeat the notice.
    runNode(SUPERVISOR, ['status', '--run', runDir, '--json'], env);
    assert.equal(readJournal(runDir).filter((event) => event.kind === 'worker_orphaned').length, 1);

    // Once the process is gone with no terminal artifact, the task is a lost
    // worker: it is never left running forever.
    process.kill(taskPid, 'SIGKILL');
    await waitForCondition(() => !processIsAlive(taskPid), 5_000);
    const status = JSON.parse(runNode(SUPERVISOR, ['status', '--run', runDir, '--json'], env));
    assert.equal(status.status, 'stale');
    assert.equal(status.tasks.stuck.status, 'failed');
    assert.equal(status.tasks.stuck.cause, 'worker_lost');
    assert.equal(status.tasks.stuck.recovered, true);
    assert.equal(status.active, 0);
    const repair = readJournal(runDir).find((event) => event.kind === 'worker_lost');
    assert.ok(repair, 'worker_lost must be journaled');
    assert.equal(repair.to, 'failed');
    assert.equal(repair.from, 'running');

    // A fresh cursor replays the whole story of the run: the orphan notice and
    // then the lost-worker failure, in order.
    const repairBatch = runNode(SUPERVISOR, [
      'watch', '--run', runDir, '--cursor', join(root, 'cursor.json'), '--once', '--json', '--timeout-sec', '5',
    ], env).trim().split('\n').filter(Boolean).map((line) => JSON.parse(line));
    assert.deepEqual(repairBatch.map((entry) => entry.kind), ['supervisor_dead', 'worker_orphaned', 'worker_lost']);
    assert.ok(repairBatch.every((entry) => entry.actionable === true));
    assert.ok(repairBatch.slice(1).every((entry) => entry.taskId === 'stuck'));
    const watched = repairBatch[2];
    assert.equal(watched.to, 'failed');

    // A completion that lands after the supervisor died is still adopted: a
    // missed completion must never stay missed.
    writeFileSync(join(root, 'out-stuck', 'result.json'), JSON.stringify({
      status: 'completed',
      text: 'finished after the supervisor died',
    }), 'utf8');
    const repaired = JSON.parse(runNode(SUPERVISOR, ['status', '--run', runDir, '--json'], env));
    assert.equal(repaired.tasks.stuck.status, 'completed');
    assert.equal(repaired.tasks.stuck.cause, 'result_recorded_after_exit');
    assert.equal(readJournal(runDir).filter((event) => event.kind === 'recovered').length, 1);
  } finally {
    try { process.kill(taskPid, 'SIGKILL'); } catch {}
  }
});

test('status --brief summarises several runs with queue, progress, and result facts', async () => {
  const root = realpathSync(mkdtempSync(join(tmpdir(), 'delegate-brief-test-')));
  const runA = join(root, 'run-a');
  const runB = join(root, 'run-b');
  const env = {
    ...process.env,
    MOCK_LOG: join(root, 'mock.log'),
    MOCK_RUN_MS: '400',
    MOCK_BRANCH: 'fix/supervisor-queue-controls',
    MOCK_SHA: '0e0c7fb0deadbeef',
    MOCK_PR: 'https://example.test/pr/267',
    MOCK_TEXT: 'W7 rich completion line\nsecond line',
  };
  writeBrief(root, 'brief.md', 'brief');

  // Run A: one slot, so the second task is honestly queued behind it. The
  // fixture holds its completion until this test creates the gate marker, so a
  // loaded host cannot finish the active task before the snapshot reads it.
  const releaseGate = join(root, 'release-active');
  const gatedEnv = { ...env, MOCK_RUN_MS: '0', MOCK_HOLD_FILE: releaseGate };
  const specA = writeSpec(root, [
    sanadTask(root, 'active'),
    sanadTask(root, 'waiting', { briefFile: writeBrief(root, 'brief-waiting.md', 'waiting brief') }),
  ], 'tasks-a.json');
  runNode(SUPERVISOR, ['start', '--spec', specA, '--run-dir', runA, '--max-concurrency', '1'], gatedEnv);

  // Run B: finished, with result facts. Two live supervisors cannot share one
  // per-user seat, so this run uses its own config root.
  const envB = { ...env, XDG_CONFIG_HOME: join(root, 'config-b') };
  const specB = writeSpec(root, [sanadTask(root, 'done')], 'tasks-b.json');
  runNode(SUPERVISOR, ['start', '--spec', specB, '--run-dir', runB, '--max-concurrency', '1'], envB);
  runNode(SUPERVISOR, ['close', '--run', runB, '--wait'], envB);

  try {
    const brief = runNode(SUPERVISOR, ['status', '--run', runA, '--run', runB, '--brief'], env);
    assert.match(brief, new RegExp(`RUN ${runA.replace(/[/\\]/g, '.')}`));
    assert.match(brief, new RegExp(`RUN ${runB.replace(/[/\\]/g, '.')}`));
    assert.match(brief, /active {2}running {2}elapsed /);
    assert.match(brief, /waiting {2}queued {2}elapsed .*queue #1\/1 awaiting_slot/);
    assert.match(brief, /done {2}completed .*result completed {2}pr https:\/\/example\.test\/pr\/267/);
    assert.match(brief, /sha 0e0c7fb0deadbeef/);
    assert.match(brief, /branch fix\/supervisor-queue-controls/);
    // Only the first line of the final summary is carried: the completion line
    // stays one line per task.
    assert.match(brief, /summary W7 rich completion line( {2}|$)/);

    const json = JSON.parse(runNode(SUPERVISOR, ['status', '--run', runA, '--run', runB, '--brief', '--json'], env));
    assert.equal(json.version, 'delegate-status-brief.v1');
    assert.equal(json.runs.length, 2);
    const runAView = json.runs.find((entry) => entry.runDir === runA);
    assert.equal(runAView.tasks.find((task) => task.id === 'waiting').queue.reason, 'awaiting_slot');
    const runBView = json.runs.find((entry) => entry.runDir === runB);
    assert.equal(runBView.tasks[0].resultStatus, 'completed');
    assert.equal(runBView.tasks[0].prUrl, 'https://example.test/pr/267');
    assert.equal(runBView.tasks[0].headSha, '0e0c7fb0deadbeef');

    // The default output is unchanged (verbose), so existing callers keep working.
    const verbose = runNode(SUPERVISOR, ['status', '--run', runB], env);
    assert.match(verbose, /TASK\tIMPLEMENTER\tSTATUS\tPID\tWORKSPACE/);
  } finally {
    writeFileSync(releaseGate, 'release\n', 'utf8');
  }
  runNode(SUPERVISOR, ['close', '--run', runA, '--abort-queued', '--wait'], gatedEnv);
});

test('start and enqueue verify the observed launch and fail on a spawn error', async () => {
  const root = realpathSync(mkdtempSync(join(tmpdir(), 'delegate-verify-test-')));
  const runDir = join(root, 'run');
  const env = { ...process.env, MOCK_LOG: join(root, 'mock.log'), MOCK_RUN_MS: '400' };
  writeBrief(root, 'brief.md', 'brief');

  const ghost = {
    id: 'ghost',
    implementer: 'opencode',
    workspace: root,
    command: join(root, 'missing-binary'),
    args: ['--noop'],
    resultPath: join(root, 'out-ghost', 'result.json'),
    timelinePath: join(root, 'out-ghost', 'events.jsonl'),
    timelineFormat: 'jsonl',
  };
  const specPath = writeSpec(root, [ghost, sanadTask(root, 'real')]);
  const failure = runNodeThrows(SUPERVISOR, [
    'start', '--spec', specPath, '--run-dir', runDir, '--verify-sec', '5',
  ], env);
  assert.match(failure, /failed to spawn/);
  assert.match(failure, /ENOENT/);

  const verification = JSON.parse(runNode(SUPERVISOR, [
    'status', '--run', runDir, '--json',
  ], env));
  assert.equal(verification.tasks.ghost.status, 'failed');
  assert.equal(verification.tasks.ghost.cause, 'spawn_failed');
  assert.equal(verification.tasks.real.status, 'running');

  // A queued task is reported as queued with its reason, and that is a success:
  // the launch is not silently claimed.
  const queuedRun = join(root, 'run-queued');
  // The first run is still live here, so the second one gets its own seat.
  const queuedEnv = { ...env, MOCK_RUN_MS: '1500', XDG_CONFIG_HOME: join(root, 'config-queued') };
  const queuedSpec = writeSpec(root, [
    sanadTask(root, 'slot'),
    sanadTask(root, 'behind', { briefFile: writeBrief(root, 'brief-behind.md', 'behind') }),
  ], 'tasks-queued.json');
  const started = JSON.parse(runNode(SUPERVISOR, [
    'start', '--spec', queuedSpec, '--run-dir', queuedRun, '--max-concurrency', '1', '--verify-sec', '5',
  ], queuedEnv));
  const summary = started.verification.summary.join('\n');
  assert.match(summary, /slot: running/);
  assert.match(summary, /behind: queued at position 1 of 1 — waiting for a concurrency slot/);
  assert.deepEqual(started.verification.spawnFailed, []);
  assert.equal(started.verification.timedOut, false);

  // `enqueue` verifies too: the observation follows the acknowledgement.
  const laterWorkspace = join(root, 'workspace-later');
  mkdirSync(laterWorkspace, { recursive: true });
  const heldSpec = writeSpec(root, [
    sanadTask(root, 'later', {
      workspace: laterWorkspace,
      briefFile: writeBrief(root, 'brief-later.md', 'later'),
    }),
  ], 'tasks-later.json');
  runNode(SUPERVISOR, ['add', '--run', queuedRun, '--spec', heldSpec], queuedEnv);
  const enqueued = JSON.parse(runNode(SUPERVISOR, [
    'enqueue', '--run', queuedRun, '--task', 'later', '--json', '--verify-sec', '5',
  ], queuedEnv));
  assert.equal(enqueued.verification.verified, true);
  assert.ok(enqueued.verification.summary.some((line) => line.startsWith('later: queued at position')));

  runNode(SUPERVISOR, ['close', '--run', runDir, '--abort-queued', '--wait'], env);
  runNode(SUPERVISOR, ['close', '--run', queuedRun, '--abort-queued', '--wait'], queuedEnv);
});

test('continue re-dispatches a finished task as a numbered attempt and refuses a live worker', async () => {
  const root = realpathSync(mkdtempSync(join(tmpdir(), 'delegate-continue-test-')));
  const runDir = join(root, 'run');
  const logPath = join(root, 'mock.log');
  const env = { ...process.env, MOCK_LOG: logPath, MOCK_RUN_MS: '300' };
  writeBrief(root, 'brief.md', 'original brief');
  const specPath = writeSpec(root, [sanadTask(root, 'scope')]);
  runNode(SUPERVISOR, ['start', '--spec', specPath, '--run-dir', runDir, '--max-concurrency', '1'], env);

  const manifestPath = join(runDir, 'manifest.json');
  await waitForCondition(() => {
    const manifest = readJsonFile(manifestPath);
    return manifest.tasks.scope.status === 'completed' ? manifest : null;
  });

  const deltaBrief = writeBrief(root, 'delta.md', 'Delta: also cover the queue reason.');
  const continued = JSON.parse(runNode(SUPERVISOR, [
    'continue', '--run', runDir, '--task', 'scope', '--brief-file', deltaBrief, '--json', '--verify-sec', '5',
  ], env));
  assert.equal(continued.attempt, 2);
  assert.equal(continued.previousStatus, 'completed');
  assert.ok(continued.archived.some((path) => path.endsWith('result.json')));

  const manifest = await waitForCondition(() => {
    const current = readJsonFile(manifestPath);
    return current.tasks.scope.status === 'completed' && current.tasks.scope.attempt === 2 ? current : null;
  });
  // History is kept and numbered; the artifact of attempt 1 is archived.
  assert.equal(manifest.tasks.scope.attempts.length, 2);
  assert.deepEqual(manifest.tasks.scope.attempts.map((entry) => entry.attempt), [1, 2]);
  assert.ok(existsSync(join(runDir, 'attempts', 'scope', 'attempt-1', 'result.json')));
  assert.equal(manifest.tasks.scope.briefFile, deltaBrief);

  // The new attempt really ran with the delta brief, in the same workspace.
  const runs = readFileSync(logPath, 'utf8').split(/\r?\n/).filter(Boolean)
    .map((line) => JSON.parse(line)).filter((entry) => entry.kind === 'run');
  assert.equal(runs.length, 2);
  assert.equal(runs[1].briefBody, 'Delta: also cover the queue reason.');
  assert.equal(runs[1].argv[runs[1].argv.indexOf('--execution-root') + 1], root);

  // A live worker blocks a re-dispatch: one session per task.
  // The first run is still live here, so the second one gets its own seat.
  const liveEnv = { ...env, MOCK_RUN_MS: '30000', XDG_CONFIG_HOME: join(root, 'config-live') };
  const liveRun = join(root, 'run-live');
  const liveSpec = writeSpec(root, [sanadTask(root, 'busy')], 'tasks-live.json');
  runNode(SUPERVISOR, ['start', '--spec', liveSpec, '--run-dir', liveRun, '--max-concurrency', '1'], liveEnv);
  const liveRefusal = runNodeThrows(SUPERVISOR, [
    'continue', '--run', liveRun, '--task', 'busy', '--brief-file', deltaBrief,
  ], liveEnv);
  assert.match(liveRefusal, /is running; continue needs a finished task/);

  runNode(SUPERVISOR, ['cancel', '--run', liveRun, '--task', 'busy'], liveEnv);
  runNode(SUPERVISOR, ['close', '--run', liveRun, '--abort-queued', '--wait'], liveEnv);

  runNode(SUPERVISOR, ['close', '--run', runDir, '--wait'], env);
});

// The attempts the fixture actually spawned, with the arguments each one ran
// with: the spawn argv is the authoritative evidence of which session an attempt
// resumed.
function mockRunInvocations(logPath) {
  if (!existsSync(logPath)) return [];
  return readFileSync(logPath, 'utf8').split(/\r?\n/).filter(Boolean)
    .map((line) => JSON.parse(line)).filter((entry) => entry.kind === 'run');
}

function sessionPinOf(args) {
  const index = args.indexOf('--session');
  return index === -1 ? null : args[index + 1];
}

async function startPinnedTaskFixture(prefix, name, env) {
  const root = realpathSync(mkdtempSync(join(tmpdir(), prefix)));
  const runDir = join(root, 'run');
  writeBrief(root, 'brief.md', 'original brief');
  const specPath = writeSpec(root, [sanadTask(root, name)]);
  runNode(SUPERVISOR, ['start', '--spec', specPath, '--run-dir', runDir, '--max-concurrency', '1'], env);
  const paths = {
    root,
    runDir,
    manifest: join(runDir, 'manifest.json'),
    tasks: join(runDir, 'tasks.json'),
  };
  await waitForCondition(() => (readJsonFile(paths.manifest).tasks[name].status === 'completed' ? true : null));
  return paths;
}

// 2026-11-09: `continue --new-session` stripped the session pin, the attempt that
// opened a fresh daemon session was never written back onto the task, and the
// next plain `continue` opened yet another session — the conversation context the
// operator expected to continue was gone.
test('continue --new-session pins the session the new attempt opened', async () => {
  const logPath = join(realpathSync(mkdtempSync(join(tmpdir(), 'delegate-continue-pin-log-'))), 'mock.log');
  const env = { ...process.env, MOCK_LOG: logPath, MOCK_RUN_MS: '300', MOCK_SESSION_SEQ: '1' };
  const paths = await startPinnedTaskFixture('delegate-continue-pin-test-', 'pin', env);
  const taskArgs = () => readJsonFile(paths.tasks).tasks.find((task) => task.id === 'pin').args;

  // Attempt 1 started unpinned, so the session it opened is the task's session.
  assert.equal(sessionPinOf(taskArgs()), 'ses_mock_1');

  const deltaBrief = writeBrief(paths.root, 'delta.md', 'Delta: also cover the pin.');
  const continued = JSON.parse(runNode(SUPERVISOR, [
    'continue', '--run', paths.runDir, '--task', 'pin', '--brief-file', deltaBrief,
    '--new-session', '--json', '--verify-sec', '5',
  ], env));
  assert.equal(continued.newSession, true);

  const secondAttempt = await waitForCondition(() => {
    const task = readJsonFile(paths.manifest).tasks.pin;
    return task.attempt === 2 && task.status === 'completed' ? task : null;
  });
  // The fresh session the new attempt opened is what the task now pins.
  assert.equal(secondAttempt.sessionId, 'ses_mock_2');
  assert.equal(secondAttempt.pinnedSessionId, 'ses_mock_2');
  assert.equal(sessionPinOf(taskArgs()), 'ses_mock_2');

  // Every read surface names the pinned session instead of leaving it implicit.
  const status = JSON.parse(runNode(SUPERVISOR, ['status', '--run', paths.runDir, '--json'], env));
  assert.equal(status.tasks.pin.pinnedSessionId, 'ses_mock_2');
  const inspected = JSON.parse(runNode(SUPERVISOR, ['inspect', '--run', paths.runDir, '--task', 'pin'], env));
  assert.equal(inspected.task.pinnedSessionId, 'ses_mock_2');
  const verbose = runNode(SUPERVISOR, ['status', '--run', paths.runDir, '--task', 'pin'], env);
  assert.match(verbose, /Pinned Session:\s+ses_mock_2/);
  assert.match(runNode(SUPERVISOR, ['status', '--run', paths.runDir, '--brief'], env), /session ses_mock_2/);

  runNode(SUPERVISOR, ['close', '--run', paths.runDir, '--wait'], env);
});

test('a plain continue after --new-session resumes the pinned session', async () => {
  const logPath = join(realpathSync(mkdtempSync(join(tmpdir(), 'delegate-continue-resume-log-'))), 'mock.log');
  const env = { ...process.env, MOCK_LOG: logPath, MOCK_RUN_MS: '300', MOCK_SESSION_SEQ: '1' };
  const paths = await startPinnedTaskFixture('delegate-continue-resume-test-', 'resume', env);

  const firstDelta = writeBrief(paths.root, 'delta-1.md', 'Delta: cover the pin.');
  runNode(SUPERVISOR, [
    'continue', '--run', paths.runDir, '--task', 'resume', '--brief-file', firstDelta,
    '--new-session', '--json', '--verify-sec', '5',
  ], env);
  await waitForCondition(() => {
    const task = readJsonFile(paths.manifest).tasks.resume;
    return task.attempt === 2 && task.status === 'completed' ? task : null;
  });

  // No `--new-session` this time: the pinned session is the one to resume.
  const secondDelta = writeBrief(paths.root, 'delta-2.md', 'Delta: verify the resumed session.');
  const continued = JSON.parse(runNode(SUPERVISOR, [
    'continue', '--run', paths.runDir, '--task', 'resume', '--brief-file', secondDelta,
    '--json', '--verify-sec', '5',
  ], env));
  assert.equal(continued.newSession, false);
  await waitForCondition(() => {
    const task = readJsonFile(paths.manifest).tasks.resume;
    return task.attempt === 3 && task.status === 'completed' ? task : null;
  });

  const runs = mockRunInvocations(logPath);
  assert.equal(runs.length, 3);
  // The two `--new-session`-less spawns: the first started unpinned, and the one
  // that follows the fresh-session attempt resumes exactly the session it opened.
  assert.equal(sessionPinOf(runs[0].argv), null);
  assert.equal(sessionPinOf(runs[1].argv), null);
  assert.equal(sessionPinOf(runs[2].argv), 'ses_mock_2');
  assert.equal(runs[2].briefBody, 'Delta: verify the resumed session.');

  runNode(SUPERVISOR, ['close', '--run', paths.runDir, '--wait'], env);
});

test('plain continue keeps the session a task already used', async () => {
  const logPath = join(realpathSync(mkdtempSync(join(tmpdir(), 'delegate-continue-keep-log-'))), 'mock.log');
  const env = { ...process.env, MOCK_LOG: logPath, MOCK_RUN_MS: '300' };
  const paths = await startPinnedTaskFixture('delegate-continue-keep-test-', 'keep', env);
  const taskArgs = () => readJsonFile(paths.tasks).tasks.find((task) => task.id === 'keep').args;
  assert.equal(sessionPinOf(taskArgs()), 'ses_mock_1');

  const deltaBrief = writeBrief(paths.root, 'delta.md', 'Delta: keep the same conversation.');
  runNode(SUPERVISOR, [
    'continue', '--run', paths.runDir, '--task', 'keep', '--brief-file', deltaBrief,
    '--json', '--verify-sec', '5',
  ], env);
  const secondAttempt = await waitForCondition(() => {
    const task = readJsonFile(paths.manifest).tasks.keep;
    return task.attempt === 2 && task.status === 'completed' ? task : null;
  });

  const runs = mockRunInvocations(logPath);
  assert.equal(runs.length, 2);
  // A task that was never re-scoped to a new session keeps the conversation its
  // first attempt opened instead of silently starting a second one.
  assert.equal(sessionPinOf(runs[1].argv), 'ses_mock_1');
  assert.equal(secondAttempt.sessionId, 'ses_mock_1');
  assert.equal(secondAttempt.pinnedSessionId, 'ses_mock_1');

  runNode(SUPERVISOR, ['close', '--run', paths.runDir, '--wait'], env);
});

test('an attempt that never reports a session id pins nothing', async () => {
  const logPath = join(realpathSync(mkdtempSync(join(tmpdir(), 'delegate-continue-unpinned-log-'))), 'mock.log');
  const env = { ...process.env, MOCK_LOG: logPath, MOCK_RUN_MS: '300', MOCK_SESSION: '' };
  const paths = await startPinnedTaskFixture('delegate-continue-unpinned-test-', 'unpinned', env);
  const taskArgs = () => readJsonFile(paths.tasks).tasks.find((task) => task.id === 'unpinned').args;
  assert.equal(taskArgs().includes('--session'), false);
  assert.equal(readJsonFile(paths.manifest).tasks.unpinned.pinnedSessionId, null);

  const deltaBrief = writeBrief(paths.root, 'delta.md', 'Delta: nothing to resume.');
  runNode(SUPERVISOR, [
    'continue', '--run', paths.runDir, '--task', 'unpinned', '--brief-file', deltaBrief,
    '--json', '--verify-sec', '5',
  ], env);
  await waitForCondition(() => {
    const task = readJsonFile(paths.manifest).tasks.unpinned;
    return task.attempt === 2 && task.status === 'completed' ? task : null;
  });

  const runs = mockRunInvocations(logPath);
  assert.equal(runs.length, 2);
  assert.equal(sessionPinOf(runs[1].argv), null);
  assert.equal(sessionPinOf(taskArgs()), null);

  runNode(SUPERVISOR, ['close', '--run', paths.runDir, '--wait'], env);
});

test('a session id reported only by the attempt result is pinned too', async () => {
  const logPath = join(realpathSync(mkdtempSync(join(tmpdir(), 'delegate-continue-result-pin-log-'))), 'mock.log');
  const env = {
    ...process.env,
    MOCK_LOG: logPath,
    MOCK_RUN_MS: '300',
    MOCK_SESSION: '',
    MOCK_RESULT_SESSION: 'ses_result_only',
  };
  const paths = await startPinnedTaskFixture('delegate-continue-result-pin-test-', 'resultpin', env);
  const taskArgs = () => readJsonFile(paths.tasks).tasks.find((task) => task.id === 'resultpin').args;

  // The lifecycle events named no session; the terminal artifact did.
  assert.equal(sessionPinOf(taskArgs()), 'ses_result_only');
  const task = readJsonFile(paths.manifest).tasks.resultpin;
  assert.equal(task.sessionId, 'ses_result_only');
  assert.equal(task.pinnedSessionId, 'ses_result_only');

  runNode(SUPERVISOR, ['close', '--run', paths.runDir, '--wait'], env);
});

test('steer relays a mid-turn message through the CLI contract and journals only its digest', async () => {
  const root = realpathSync(mkdtempSync(join(tmpdir(), 'delegate-steer-test-')));
  const runDir = join(root, 'run');
  const logPath = join(root, 'mock.log');
  const env = { ...process.env, MOCK_LOG: logPath, MOCK_RUN_MS: '60000' };
  writeBrief(root, 'brief.md', 'brief');
  const specPath = writeSpec(root, [sanadTask(root, 'running')]);
  runNode(SUPERVISOR, ['start', '--spec', specPath, '--run-dir', runDir, '--max-concurrency', '1'], env);

  const manifestPath = join(runDir, 'manifest.json');
  await waitForCondition(() => {
    const manifest = readJsonFile(manifestPath);
    return manifest.tasks.running.sessionId ? manifest : null;
  });

  const message = 'Also update the docs page for the new command.';
  const steered = JSON.parse(runNode(SUPERVISOR, [
    'steer', '--run', runDir, '--task', 'running', '--message', message, '--json',
  ], env));
  assert.equal(steered.steered, true);
  assert.equal(steered.sessionId, 'ses_mock_1');
  assert.equal(steered.cliRequestId, 'req_cli_steer_1');
  assert.equal(steered.messageLength, message.length);
  assert.equal(
    steered.messageSha256,
    createHash('sha256').update(message).digest('hex'),
  );

  const journalEvent = readJournal(runDir).find((event) => event.kind === 'steer_sent');
  assert.ok(journalEvent, 'steer_sent must be journaled');
  // A steer notice never wakes a coordinator by itself.
  assert.equal(isActionableEvent(journalEvent), false);
  assert.equal(journalEvent.sessionId, 'ses_mock_1');
  assert.equal(journalEvent.messageLength, message.length);
  assert.equal(journalEvent.messageSha256, steered.messageSha256);
  assert.equal(journalEvent.result, 'completed');
  // The body itself is never persisted anywhere in the run.
  assert.doesNotMatch(readFileSync(join(runDir, 'events.jsonl'), 'utf8'), /update the docs page/);

  // The CLI contract: the same invocation form and pins as the task spawn.
  const steerCall = readFileSync(logPath, 'utf8').split(/\r?\n/).filter(Boolean)
    .map((line) => JSON.parse(line)).find((entry) => entry.kind === 'steer');
  assert.deepEqual(steerCall.argv.slice(0, 4), ['session', 'steer', '--session', 'ses_mock_1']);
  assert.equal(steerCall.body, message);
  assert.equal(steerCall.session, 'ses_mock_1');

  // Refusals: no recorded session id, and not running.
  const noSessionRun = join(root, 'run-nosession');
  // The first run is still live here, so the second one gets its own seat.
  const noSessionEnv = { ...env, MOCK_SESSION: '', MOCK_RUN_MS: '20000', XDG_CONFIG_HOME: join(root, 'config-nosession') };
  const noSessionSpec = writeSpec(root, [sanadTask(root, 'anonymous')], 'tasks-nosession.json');
  runNode(SUPERVISOR, ['start', '--spec', noSessionSpec, '--run-dir', noSessionRun, '--max-concurrency', '1'], noSessionEnv);
  const noSession = runNodeThrows(SUPERVISOR, [
    'steer', '--run', noSessionRun, '--task', 'anonymous', '--message', 'hello',
  ], noSessionEnv);
  assert.match(noSession, /no recorded session id yet/);
  runNode(SUPERVISOR, ['cancel', '--run', noSessionRun, '--task', 'anonymous'], noSessionEnv);

  runNode(SUPERVISOR, ['cancel', '--run', runDir, '--task', 'running'], env);
  runNode(SUPERVISOR, ['close', '--run', runDir, '--wait'], env);
  const finished = runNodeThrows(SUPERVISOR, [
    'steer', '--run', runDir, '--task', 'running', '--message', 'too late',
  ], env);
  assert.match(finished, /steer needs a running task/);
  runNode(SUPERVISOR, ['close', '--run', noSessionRun, '--abort-queued', '--wait'], noSessionEnv);
});

// ---------------------------------------------------------------------------
// Retry of blocked work (round 2).
// ---------------------------------------------------------------------------

// A pid that is provably gone: a child this test spawned and reaped. Used as a
// fixture's `supervisorPid` so the repair path sees a dead supervisor without
// signalling anything.
async function reapedPid() {
  const child = spawn(process.execPath, ['-e', ''], { stdio: 'ignore' });
  const pid = child.pid;
  await new Promise((resolvePromise) => child.once('exit', resolvePromise));
  return pid;
}

// A run that a dead supervisor left behind, with the manifest shape the worker
// writes. `supervisorDeadNoticed` keeps the supervisor_dead notice out of the way
// when a test is only interested in task-level repair.
function writeStaleRunFixture(runDir, tasks, { supervisorDeadNoticed = true } = {}) {
  mkdirSync(runDir, { recursive: true });
  const manifest = {
    version: 'delegate-supervisor.v1',
    runDir,
    supervisorPid: 1,
    status: 'stale',
    staleReason: 'fixture',
    closed: false,
    seq: 3,
    startedAt: '2026-10-22T10:00:00.000Z',
    finishedAt: null,
    maxConcurrency: 2,
    active: 1,
    queuedStallMs: 120_000,
    progressStallMs: 900_000,
    closeWhenIdle: false,
    queueSeq: 2,
    autoRetry: {
      enabled: true,
      graceMs: 180_000,
      maxAttempts: 3,
      backoffMs: 30_000,
      launchMaxAttempts: 3,
      launchBackoffMs: 15_000,
    },
    ...(supervisorDeadNoticed ? { supervisorDeadNoticed: true } : {}),
    tasks,
  };
  writeFileSync(join(runDir, 'manifest.json'), JSON.stringify(manifest, null, 2));
  writeFileSync(join(runDir, 'events.jsonl'), '');
  return manifest;
}

function fixtureTask(id, overrides = {}) {
  return {
    id,
    implementer: 'sanad',
    workspace: `/tmp/fixture-${id}`,
    status: 'running',
    pid: null,
    startedAt: '2026-10-22T10:00:00.000Z',
    finishedAt: null,
    exitCode: null,
    signal: null,
    resultPath: null,
    timelinePath: null,
    timelineFormat: 'jsonl',
    stdoutPath: null,
    stderrPath: null,
    identity: null,
    attempt: 1,
    attempts: [],
    retryEpisode: 0,
    retryAttempts: [],
    launchRetries: [],
    nextRetryAt: null,
    retryExhaustedAt: null,
    autoRetry: null,
    sessionId: 'ses_fixture',
    lastProgressAt: null,
    progressStall: null,
    progressStallMs: null,
    ...overrides,
  };
}

test('retry resumes a blocked task through the CLI contract and journals only its verdict', async () => {
  const root = realpathSync(mkdtempSync(join(tmpdir(), 'delegate-retry-manual-test-')));
  const runDir = join(root, 'run');
  const logPath = join(root, 'mock.log');
  const homeDir = join(root, 'home');
  mkdirSync(homeDir, { recursive: true });
  const env = {
    ...process.env,
    MOCK_LOG: logPath,
    MOCK_BLOCK_CAUSE: 'provider_timeout',
    MOCK_BLOCK_MS: '1500',
  };
  writeBrief(root, 'brief.md', 'brief');
  const task = sanadTask(root, 'blocked-task', { task: { home: homeDir } });
  // The endpoint pin must be repeated by the retry, like it is by steer.
  task.args.push('--gateway-url', 'http://127.0.0.1:6553');
  const specPath = writeSpec(root, [task], 'tasks-retry.json');
  runNode(SUPERVISOR, [
    'start', '--spec', specPath, '--run-dir', runDir, '--max-concurrency', '1', '--verify-ms', '0',
  ], env);

  const manifestPath = join(runDir, 'manifest.json');
  const blocked = await waitForCondition(() => {
    const manifest = readJsonFile(manifestPath);
    return manifest.tasks['blocked-task']?.status === 'blocked' ? manifest : null;
  });
  assert.equal(blocked.tasks['blocked-task'].cause, 'provider_timeout');
  assert.equal(blocked.tasks['blocked-task'].sessionId, 'ses_mock_1');

  const retried = JSON.parse(runNode(SUPERVISOR, [
    'retry', '--run', runDir, '--task', 'blocked-task',
    '--provider', 'inst-1', '--model', 'model-9', '--json',
  ], env));
  assert.equal(retried.retried, true);
  assert.equal(retried.result, 'retrying');
  assert.equal(retried.attempt, 1);
  assert.equal(retried.exitCode, 0);
  assert.equal(retried.sessionId, 'ses_mock_1');
  assert.equal(retried.cliRequestId, 'req_cli_retry_ses_mock_1');

  const retryCall = readFileSync(logPath, 'utf8').split(/\r?\n/).filter(Boolean)
    .map((line) => JSON.parse(line)).find((entry) => entry.kind === 'retry');
  assert.deepEqual(retryCall.argv.slice(0, 3), ['session', 'retry', 'ses_mock_1']);
  assert.equal(retryCall.provider, 'inst-1');
  assert.equal(retryCall.model, 'model-9');
  // One helper builds stop, steer, and retry, so the pins are the task's own.
  assert.equal(retryCall.home, homeDir);
  assert.equal(retryCall.gateway, 'http://127.0.0.1:6553');

  const journal = readJournal(runDir);
  const sentEvents = journal.filter((event) => event.kind === 'retry_sent');
  assert.equal(sentEvents.length, 1);
  assert.equal(sentEvents[0].sent, true);
  assert.equal(sentEvents[0].result, 'retrying');
  assert.equal(sentEvents[0].attempt, 1);
  assert.equal(sentEvents[0].automatic, false);
  // A retry is the caller's own action, never a wake-up.
  assert.equal(isActionableEvent(sentEvents[0]), false);

  const allEvents = runNode(SUPERVISOR, [
    'watch', '--run', runDir, '--cursor', join(root, 'cursor-all.json'), '--once', '--all', '--json', '--timeout-sec', '5',
  ], env).trim().split('\n').filter(Boolean).map((line) => JSON.parse(line));
  const watchedRetry = allEvents.find((entry) => entry.kind === 'retry_sent');
  assert.ok(watchedRetry, 'retry_sent must be visible with --all');
  assert.equal(watchedRetry.actionable, false);

  // The fixture resumes on its own after the block, so the run can close cleanly.
  runNode(SUPERVISOR, ['close', '--run', runDir, '--wait'], env);
  const finishedManifest = readJsonFile(manifestPath);
  assert.equal(finishedManifest.tasks['blocked-task'].status, 'completed');
});

test('a route-changing retry is refused while the daemon is recovering the turn', () => {
  const root = realpathSync(mkdtempSync(join(tmpdir(), 'delegate-retry-recovery-test-')));
  const runDir = join(root, 'run');
  mkdirSync(runDir, { recursive: true });
  // A retrying task is mid-recovery: the daemon owns a scheduled attempt, so a
  // route change would cancel it. The run is stale, so a plain retry reaches the
  // control path and fails only on the dead supervisor, never on the guard.
  writeFileSync(join(runDir, 'manifest.json'), JSON.stringify({
    version: 1,
    status: 'stale',
    supervisorPid: null,
    tasks: {
      'recovering-task': {
        id: 'recovering-task',
        status: 'retrying',
        sessionId: 'ses_recovering',
        retryEpisode: 0,
        retryAttempts: [],
      },
    },
  }), 'utf8');

  const refused = runNodeThrows(SUPERVISOR, [
    'retry', '--run', runDir, '--task', 'recovering-task', '--provider', 'inst-2', '--model', 'model-2',
  ]);
  assert.match(refused, /daemon is recovering the turn/);
  assert.match(refused, /a finished task continues/);
  assert.match(refused, /still parked blocked/);
  // Either route flag refuses on its own.
  assert.match(
    runNodeThrows(SUPERVISOR, ['retry', '--run', runDir, '--task', 'recovering-task', '--model', 'model-2']),
    /daemon is recovering the turn/,
  );

  // A plain retry is never refused by this guard: it shortens the daemon's wait.
  const plain = runNodeThrows(SUPERVISOR, ['retry', '--run', runDir, '--task', 'recovering-task']);
  assert.doesNotMatch(plain, /daemon is recovering the turn/);
});

test('the spec field opts one task in and another out without a run flag', async () => {
  const root = realpathSync(mkdtempSync(join(tmpdir(), 'delegate-auto-retry-spec-test-')));
  const runDir = join(root, 'run');
  const logPath = join(root, 'mock.log');
  const env = {
    ...process.env,
    MOCK_LOG: logPath,
    MOCK_BLOCK_CAUSE: 'network_error',
    MOCK_BLOCK_MS: '1600',
  };
  writeBrief(root, 'brief.md', 'brief');
  const specPath = writeSpec(root, [
    { ...sanadTask(root, 'opted-in'), autoRetry: true },
    { ...sanadTask(root, 'opted-out'), autoRetry: false },
  ], 'tasks-spec-retry.json');
  // No --auto-retry: the task-level field is the only source of the policy.
  const started = JSON.parse(runNode(SUPERVISOR, [
    'start', '--spec', specPath, '--run-dir', runDir, '--max-concurrency', '2',
    '--auto-retry-grace-ms', '250',
    '--auto-retry-backoff-ms', '250',
    '--auto-retry-max-attempts', '1',
    '--verify-ms', '0',
  ], env));
  assert.equal(started.autoRetry.enabled, false);

  const manifestPath = join(runDir, 'manifest.json');
  await waitForCondition(() => {
    const manifest = readJsonFile(manifestPath);
    const tasks = Object.values(manifest.tasks || {});
    return tasks.length === 2 && tasks.every((task) => task.status === 'completed') ? manifest : null;
  }, 20_000);

  const retries = readJournal(runDir).filter((event) => event.kind === 'auto_retry');
  assert.equal(retries.length, 1);
  assert.equal(retries[0].taskId, 'opted-in');
  // A task with a reporting-only block is left alone, even in a retrying run.
  assert.equal(readJournal(runDir).some((event) => event.kind === 'auto_retry' && event.taskId === 'opted-out'), false);

  runNode(SUPERVISOR, ['close', '--run', runDir, '--wait'], env);
});

test('a retry the daemon refuses is reported and journaled as not sent', async () => {
  const root = realpathSync(mkdtempSync(join(tmpdir(), 'delegate-retry-refused-by-daemon-test-')));
  const runDir = join(root, 'run');
  const logPath = join(root, 'mock.log');
  const env = {
    ...process.env,
    MOCK_LOG: logPath,
    MOCK_BLOCK_CAUSE: 'provider_timeout',
    MOCK_BLOCK_MS: '1500',
    // `sanad session retry` exits 3 when the session is not retryable.
    MOCK_RETRY_EXIT: '3',
    MOCK_RETRY_STDERR: 'session is not blocked',
  };
  writeBrief(root, 'brief.md', 'brief');
  const specPath = writeSpec(root, [sanadTask(root, 'blocked-task')], 'tasks-refused-daemon.json');
  runNode(SUPERVISOR, [
    'start', '--spec', specPath, '--run-dir', runDir, '--max-concurrency', '1', '--verify-ms', '0',
  ], env);
  await waitForCondition(() => readJsonFile(join(runDir, 'manifest.json')).tasks['blocked-task']?.status === 'blocked');

  const output = runNodeThrows(SUPERVISOR, ['retry', '--run', runDir, '--task', 'blocked-task'], env);
  assert.match(output, /retry not_blocked/);
  assert.match(output, /session is not blocked/);

  const sent = readJournal(runDir).find((event) => event.kind === 'retry_sent');
  assert.ok(sent);
  assert.equal(sent.sent, false);
  assert.equal(sent.result, 'not_blocked');
  assert.equal(sent.exitCode, 3);
  assert.equal(isActionableEvent(sent), false);

  runNode(SUPERVISOR, ['close', '--run', runDir, '--wait'], env);
});

test('retry is refused for a task that is not blocked or waiting, in the CLI and in the worker', async () => {
  const root = realpathSync(mkdtempSync(join(tmpdir(), 'delegate-retry-refused-test-')));
  const runDir = join(root, 'run');
  const logPath = join(root, 'mock.log');
  const env = { ...process.env, MOCK_LOG: logPath, MOCK_RUN_MS: '4000' };
  writeBrief(root, 'brief.md', 'brief');
  const specPath = writeSpec(root, [sanadTask(root, 'running-task')], 'tasks-refused.json');
  runNode(SUPERVISOR, [
    'start', '--spec', specPath, '--run-dir', runDir, '--max-concurrency', '1', '--verify-ms', '0',
  ], env);
  const manifestPath = join(runDir, 'manifest.json');
  await waitForCondition(() => readJsonFile(manifestPath).tasks['running-task']?.status === 'running');

  const refused = runNodeThrows(SUPERVISOR, ['retry', '--run', runDir, '--task', 'running-task'], env);
  assert.match(refused, /retry needs a blocked or waiting task/);

  // The worker repeats the check authoritatively, so a raw control request (a
  // caller that skipped the CLI) cannot retry a healthy turn either.
  const requests = join(runDir, 'requests');
  mkdirSync(requests, { recursive: true });
  const requestId = 'req-retry-refused';
  writeFileSync(join(requests, `${requestId}.req.json`), JSON.stringify({
    id: requestId,
    type: 'retry',
    taskId: 'running-task',
    provider: null,
    model: null,
  }), 'utf8');
  const ack = await waitForCondition(() => {
    const ackPath = join(requests, `${requestId}.ack.json`);
    return existsSync(ackPath) ? readJsonFile(ackPath) : null;
  });
  assert.equal(ack.ok, false);
  assert.match(ack.error, /retry needs a blocked or waiting task/);

  runNode(SUPERVISOR, ['close', '--run', runDir, '--wait'], env);
  const afterFinish = runNodeThrows(SUPERVISOR, ['retry', '--run', runDir, '--task', 'running-task'], env);
  assert.match(afterFinish, /retry needs a blocked or waiting task \(use continue for a finished one\)/);

  // No retry ever reached the CLI.
  const attempts = existsSync(logPath)
    ? readFileSync(logPath, 'utf8').split(/\r?\n/).filter(Boolean)
      .map((line) => JSON.parse(line)).filter((entry) => entry.kind === 'retry')
    : [];
  assert.equal(attempts.length, 0);
});

test('the automatic policy retries a transient block with backoff and then reports exhaustion', async () => {
  const root = realpathSync(mkdtempSync(join(tmpdir(), 'delegate-auto-retry-test-')));
  const runDir = join(root, 'run');
  const logPath = join(root, 'mock.log');
  const env = {
    ...process.env,
    MOCK_LOG: logPath,
    MOCK_BLOCK_CAUSE: 'provider_timeout',
    MOCK_BLOCK_MS: '2600',
  };
  writeBrief(root, 'brief.md', 'brief');
  const specPath = writeSpec(root, [sanadTask(root, 'blocked-task')], 'tasks-auto.json');
  const started = JSON.parse(runNode(SUPERVISOR, [
    'start', '--spec', specPath, '--run-dir', runDir, '--max-concurrency', '1',
    '--auto-retry',
    '--auto-retry-grace-ms', '300',
    '--auto-retry-backoff-ms', '300',
    '--auto-retry-max-attempts', '2',
    '--verify-ms', '0',
  ], env));
  // The policy is part of the handshake, never a hidden default.
  assert.deepEqual(started.autoRetry, {
    enabled: true,
    graceMs: 300,
    maxAttempts: 2,
    backoffMs: 300,
    launchMaxAttempts: 3,
    launchBackoffMs: 15_000,
  });

  const manifestPath = join(runDir, 'manifest.json');
  await waitForCondition(() => {
    const manifest = readJsonFile(manifestPath);
    return manifest.tasks['blocked-task']?.status === 'completed' ? manifest : null;
  }, 20_000);

  const events = readJournal(runDir);
  const retries = events.filter((event) => event.kind === 'auto_retry');
  assert.equal(retries.length, 2);
  assert.deepEqual(retries.map((event) => event.attempt), [1, 2]);
  assert.ok(retries.every((event) => event.automatic === true));
  assert.ok(retries.every((event) => event.result === 'retrying'));
  assert.ok(retries.every((event) => isActionableEvent(event) === false));
  // Exponential backoff between the two sends (300ms base, so 600ms before the
  // second attempt), measured on the fixture's own clock.
  const retryCalls = readFileSync(logPath, 'utf8').split(/\r?\n/).filter(Boolean)
    .map((line) => JSON.parse(line)).filter((entry) => entry.kind === 'retry');
  assert.equal(retryCalls.length, 2);
  assert.ok(retryCalls[1].time - retryCalls[0].time >= 500, 'the second retry must wait for its backoff');

  const exhausted = events.filter((event) => event.kind === 'retry_exhausted');
  assert.equal(exhausted.length, 1);
  assert.equal(exhausted[0].attempts, 2);
  assert.equal(exhausted[0].maxAttempts, 2);
  assert.equal(exhausted[0].cause, 'provider_timeout');
  // Exhaustion is the coordinator's cue: it is actionable.
  assert.equal(isActionableEvent(exhausted[0]), true);

  const mention = runNode(SUPERVISOR, [
    'watch', '--run', runDir, '--cursor', join(root, 'cursor.json'), '--once', '--json', '--timeout-sec', '5',
  ], env).trim().split('\n').filter(Boolean).map((line) => JSON.parse(line));
  const woke = mention.find((entry) => entry.kind === 'retry_exhausted');
  assert.ok(woke, 'a watcher must be woken by retry_exhausted');
  assert.equal(woke.actionable, true);

  const brief = runNode(SUPERVISOR, ['status', '--run', runDir, '--brief'], env);
  assert.match(brief, /retries 2\/2/);
  assert.match(brief, /RETRY_EXHAUSTED/);
  const briefJson = JSON.parse(runNode(SUPERVISOR, ['status', '--run', runDir, '--brief', '--json'], env));
  const facts = briefJson.runs[0].tasks.find((entry) => entry.id === 'blocked-task');
  assert.equal(facts.retry.attempts, 2);
  assert.equal(facts.retry.maxAttempts, 2);
  assert.equal(facts.retry.exhausted, true);

  runNode(SUPERVISOR, ['close', '--run', runDir, '--wait'], env);
});

test('a non-transient block is never auto-retried', async () => {
  const root = realpathSync(mkdtempSync(join(tmpdir(), 'delegate-auto-retry-auth-test-')));
  const runDir = join(root, 'run');
  const logPath = join(root, 'mock.log');
  const env = {
    ...process.env,
    MOCK_LOG: logPath,
    MOCK_BLOCK_CAUSE: 'auth_error',
    MOCK_BLOCK_MS: '1200',
  };
  writeBrief(root, 'brief.md', 'brief');
  const specPath = writeSpec(root, [sanadTask(root, 'blocked-task')], 'tasks-auth.json');
  runNode(SUPERVISOR, [
    'start', '--spec', specPath, '--run-dir', runDir, '--max-concurrency', '1',
    '--auto-retry',
    '--auto-retry-grace-ms', '200',
    '--auto-retry-backoff-ms', '200',
    '--auto-retry-max-attempts', '3',
    '--verify-ms', '0',
  ], env);

  const manifestPath = join(runDir, 'manifest.json');
  await waitForCondition(() => {
    const manifest = readJsonFile(manifestPath);
    return manifest.tasks['blocked-task']?.status === 'completed' ? manifest : null;
  }, 20_000);

  const kinds = readJournal(runDir).map((event) => event.kind);
  assert.equal(kinds.includes('auto_retry'), false);
  assert.equal(kinds.includes('retry_exhausted'), false);
  assert.equal(readFileSync(logPath, 'utf8').includes('"kind":"retry"'), false);
  runNode(SUPERVISOR, ['close', '--run', runDir, '--wait'], env);
});

test('a spawn that exits 78 before a healthy daemon is relaunched and recorded', async (t) => {
  const root = realpathSync(mkdtempSync(join(tmpdir(), 'delegate-launch-retry-test-')));
  const runDir = join(root, 'run');
  const logPath = join(root, 'mock.log');
  const env = {
    ...process.env,
    MOCK_LOG: logPath,
    MOCK_RUN_MS: '300',
  };
  writeBrief(root, 'brief.md', 'exit78x2');
  const specPath = writeSpec(root, [sanadTask(root, 'flaky')], 'tasks-78.json');
  // Register the fixture teardown before waiting: a failed or timed-out durable
  // wait must still close the detached supervisor worker for this fixture.
  t.after(() => {
    try { runNode(SUPERVISOR, ['close', '--run', runDir, '--wait'], env); } catch {}
  });
  runNode(SUPERVISOR, [
    'start', '--spec', specPath, '--run-dir', runDir, '--max-concurrency', '1',
    '--launch-retry-backoff-ms', '30',
    '--verify-ms', '0',
  ], env);

  const finished = await waitForDurableJournalEvent(runDir, {
    taskId: 'flaky',
    afterSeq: 0,
    fixtureBudgetMs: 2_000,
    timeoutMs: 10_000,
    predicate: (event) => event.to === 'completed',
  });
  const events = finished.journal;
  assert.ok(finished.manifest.seq >= finished.event.seq,
    'the manifest carries the matched terminal transition before the wait resolves');

  const relaunches = events.filter((event) => event.kind === 'launch_retry');
  assert.equal(relaunches.length, 2);
  assert.deepEqual(relaunches.map((event) => event.attempt), [1, 2]);
  assert.deepEqual(relaunches.map((event) => event.backoffMs), [30, 60]);
  assert.ok(relaunches.every((event) => event.exitCode === 78));
  assert.ok(relaunches.every((event) => isActionableEvent(event) === false));
  assert.equal(events.some((event) => event.to === 'failed'), false);

  const state = finished.task;
  assert.equal(state.launchRetries.length, 2);
  assert.deepEqual(state.launchRetries.map((entry) => entry.exitCode), [78, 78]);
  assert.equal(state.attempt, 1, 'a relaunch is the same attempt, not a new one');
  assert.match(runNode(SUPERVISOR, ['status', '--run', runDir, '--brief'], env), /launch-retries 2/);
});

test('an early launch-retry timer re-arms for the remaining backoff instead of forgetting the relaunch', async (t) => {
  const root = realpathSync(mkdtempSync(join(tmpdir(), 'delegate-launch-retry-test-')));
  const { createLauncher } = await import(
    join(SKILL, 'scripts', 'supervisor-worker', 'launcher.mjs')
  );
  const task = {
    id: 'early',
    workspace: root,
    spawnCwd: root,
    command: process.execPath,
    args: ['-e', 'process.exit(78)'],
  };
  const state = {
    id: 'early',
    status: 'queued',
    startedAt: new Date().toISOString(),
    stdoutPath: join(root, 'stdout.log'),
    stderrPath: join(root, 'stderr.log'),
    launchRetries: [],
  };
  const transitions = [];
  const ctx = {
    active: 0,
    children: new Map(),
    forceKillTimers: new Map(),
    timelineWatchers: new Map(),
    launchRetryTimers: new Map(),
    settled: new Set(),
    taskList: [task],
    taskMap: new Map([[task.id, task]]),
    manifest: { maxConcurrency: 1, tasks: { [task.id]: state } },
    maxConcurrency: 1,
    autoRetry: { launchMaxAttempts: 3, launchBackoffMs: 30 },
    notice: () => {},
    persist: () => {},
    observeTimeline: () => {},
    checkRunCompletion: () => {},
    transition: (_task, status, fields = {}) => {
      transitions.push(status);
      state.status = status;
      Object.assign(state, fields);
    },
  };

  // The retry timer is captured instead of scheduled, so the test fires it
  // exactly 1 ms before the deadline: a Node timer may fire up to a millisecond
  // early, and that early fire is the recorded defect (card 241). Only Date is
  // faked, because the deadline is wall-clock time and the test moves it to the
  // deadline without waiting.
  const armed = [];
  const realSetTimeout = globalThis.setTimeout;
  globalThis.setTimeout = (fn, delay) => {
    const handle = { fn, delay, unref() {} };
    armed.push(handle);
    return handle;
  };
  mock.timers.enable({ apis: ['Date'], now: Date.now() });
  t.after(() => {
    globalThis.setTimeout = realSetTimeout;
    mock.timers.reset();
  });

  const launcher = createLauncher(ctx);
  launcher.launchAvailable();
  await once(ctx.children.get('early'), 'exit');
  assert.equal(state.status, 'queued');
  assert.equal(state.launchRetries.length, 1);
  assert.deepEqual(armed.map((handle) => handle.delay), [30]);

  // 1 ms early: launchAvailable would still refuse the task, so the callback
  // must arm again for the remaining millisecond instead of being forgotten.
  mock.timers.tick(29);
  armed[0].fn();
  assert.equal(armed.length, 2, 'an early timer must re-arm for the remaining time');
  assert.equal(state.launchRetries.length, 1, 'an early fire is not a relaunch');
  assert.equal(state.status, 'queued');

  // At the deadline the re-armed timer relaunches the task.
  mock.timers.tick(1);
  armed[1].fn();
  assert.equal(transitions.filter((status) => status === 'running').length, 2);
  assert.equal(state.status, 'running');

  // The relaunched child exits 78 on its own; settling it drops the next retry
  // so the test leaves no timer or process behind.
  ctx.settled.add('early');
  await once(ctx.children.get('early'), 'exit');
});

test('cancel clears a pending launch-retry timer before eligibility and never relaunches', async () => {
  const root = realpathSync(mkdtempSync(join(tmpdir(), 'delegate-launch-cancel-test-')));
  const runDir = join(root, 'run');
  const logPath = join(root, 'mock.log');
  const clockPath = join(root, 'test-clock');
  writeTestClock(clockPath, Date.now());
  const env = {
    ...process.env,
    MOCK_LOG: logPath,
    SANAD_SUPERVISOR_TEST_CLOCK_FILE: clockPath,
  };
  writeBrief(root, 'brief.md', 'exit78x99');
  const specPath = writeSpec(root, [sanadTask(root, 'flaky')], 'tasks-cancel-queue.json');
  runNode(SUPERVISOR, [
    'start', '--spec', specPath, '--run-dir', runDir, '--max-concurrency', '1',
    '--launch-retry-backoff-ms', '800', '--queued-stall-ms', '10', '--verify-ms', '0',
  ], env);

  const manifestPath = join(runDir, 'manifest.json');
  const queued = await waitForDurableJournalEvent(runDir, {
    taskId: 'flaky',
    afterSeq: 0,
    fixtureBudgetMs: 2_000,
    timeoutMs: 10_000,
    predicate: (event) => event.to === 'queued' && Boolean(event.launchRetryAt),
  });
  const state = queued.task;
  assert.equal(state.launchRetries.length, 1);
  assert.equal(state.launchRetries[0].backoffMs, 800);
  const retryNotice = queued.journal.find((event) => event.taskId === 'flaky'
    && event.kind === 'launch_retry');
  assert.equal(retryNotice.backoffMs, 800);

  // While the fixture clock is frozen inside the backoff, a monitor/status read
  // sees a scheduled wait, not a queue stall.
  const duringBackoff = JSON.parse(runNode(SUPERVISOR, ['status', '--run', runDir, '--json'], env));
  assert.equal(duringBackoff.tasks.flaky.queue.reason, 'launch_backoff');
  assert.equal(duringBackoff.tasks.flaky.queue.stalled, false);
  assert.equal(readJournal(runDir).some((event) => event.taskId === 'flaky'
    && event.kind === 'queued_stall'), false);

  const ack = JSON.parse(runNode(SUPERVISOR, [
    'cancel', '--run', runDir, '--task', 'flaky', '--json',
  ], env));
  assert.equal(ack.status, 'aborted');
  assert.equal(ack.from, 'queued');
  const aborted = readJsonFile(manifestPath).tasks.flaky;
  assert.equal(aborted.status, 'aborted');
  assert.equal(aborted.launchRetryAt, null);

  // Release eligibility, then force a scheduler checkpoint: the cleared timer
  // must not fire a spawn into an aborted task.
  writeTestClock(clockPath, Date.parse(state.launchRetryAt) + 1_000);
  const checkpoint = schedulerCheckpoint(runDir, env);
  assert.deepEqual(checkpoint.started, []);
  const runs = readFileSync(logPath, 'utf8').split(/\r?\n/).filter(Boolean)
    .map((line) => JSON.parse(line)).filter((entry) => entry.kind === 'run');
  assert.equal(runs.length, 1);
  assert.equal(readJsonFile(manifestPath).tasks.flaky.status, 'aborted');
  runNode(SUPERVISOR, ['close', '--run', runDir, '--wait'], env);
});

test('a launch retry eligible while the only slot is busy waits and cancel aborts it', async () => {
  const root = realpathSync(mkdtempSync(join(tmpdir(), 'delegate-launch-barrier-test-')));
  const runDir = join(root, 'run');
  const logPath = join(root, 'mock.log');
  const clockPath = join(root, 'test-clock');
  writeTestClock(clockPath, Date.now());
  const env = {
    ...process.env,
    MOCK_LOG: logPath,
    MOCK_RUN_MS: '50',
    SANAD_SUPERVISOR_TEST_CLOCK_FILE: clockPath,
  };
  const flakyBrief = writeBrief(root, 'brief-flaky.md', 'exit78x99');
  const holderBrief = writeBrief(root, 'brief-holder.md', '30000');
  const specPath = writeSpec(root, [
    sanadTask(root, 'flaky', { briefFile: flakyBrief }),
    sanadTask(root, 'holder', { briefFile: holderBrief }),
  ], 'tasks-barrier.json');
  runNode(SUPERVISOR, [
    'start', '--spec', specPath, '--run-dir', runDir, '--max-concurrency', '1',
    '--launch-retry-backoff-ms', '150', '--verify-ms', '0',
  ], env);

  const manifestPath = join(runDir, 'manifest.json');
  const queued = await waitForDurableJournalEvent(runDir, {
    taskId: 'flaky',
    afterSeq: 0,
    fixtureBudgetMs: 2_000,
    timeoutMs: 10_000,
    predicate: (event) => event.to === 'queued' && Boolean(event.launchRetryAt),
  });
  const flakyQueued = queued.task;
  assert.equal(flakyQueued.launchRetries.length, 1);
  assert.equal(flakyQueued.launchRetries[0].backoffMs, 150);
  const retryNotice = queued.journal.find((event) => event.taskId === 'flaky'
    && event.kind === 'launch_retry');
  assert.equal(retryNotice.backoffMs, 150);

  // Fill the only slot while the clock-frozen relaunch is ineligible; the
  // control request calls launchAvailable synchronously and acknowledges it.
  const fill = schedulerCheckpoint(runDir, env);
  assert.deepEqual(fill.started, ['holder']);
  const holder = await waitForDurableJournalEvent(runDir, {
    taskId: 'holder',
    afterSeq: 0,
    fixtureBudgetMs: 2_000,
    timeoutMs: 10_000,
    predicate: (event) => event.to === 'running',
  });
  assert.equal(holder.task.status, 'running');

  // Acknowledge the holder before releasing the eligibility gate.
  writeTestClock(clockPath, Date.parse(flakyQueued.launchRetryAt) + 1_000);
  const checkpoint = schedulerCheckpoint(runDir, env);
  assert.deepEqual(checkpoint.started, []);

  const barrier = readJsonFile(manifestPath);
  assert.equal(barrier.tasks.flaky.status, 'queued');
  assert.equal(barrier.tasks.holder.status, 'running');
  assert.equal(barrier.tasks.flaky.launchRetries.length, 1);
  const status = JSON.parse(runNode(SUPERVISOR, ['status', '--run', runDir, '--json'], env));
  assert.equal(status.tasks.flaky.queue.reason, 'awaiting_slot');

  const ack = JSON.parse(runNode(SUPERVISOR, [
    'cancel', '--run', runDir, '--task', 'flaky', '--json',
  ], env));
  assert.equal(ack.status, 'aborted');
  assert.equal(ack.from, 'queued');
  assert.equal(readJsonFile(manifestPath).tasks.flaky.launchRetryAt, null);

  // Free the slot: the aborted relaunch must never start even though it is due.
  runNode(SUPERVISOR, ['cancel', '--run', runDir, '--task', 'holder', '--json'], env);
  await waitForDurableJournalEvent(runDir, {
    taskId: 'holder',
    afterSeq: holder.seq,
    fixtureBudgetMs: 2_000,
    timeoutMs: 10_000,
    predicate: (event) => TERMINAL_STATUSES.has(event.to),
  });
  const afterSlotFreed = schedulerCheckpoint(runDir, env);
  assert.deepEqual(afterSlotFreed.started, []);
  const runs = readFileSync(logPath, 'utf8').split(/\r?\n/).filter(Boolean)
    .map((line) => JSON.parse(line)).filter((entry) => entry.kind === 'run');
  const flakyRuns = runs.filter((entry) => Array.isArray(entry.argv)
    && entry.argv.includes(join(root, 'out-flaky')));
  assert.equal(flakyRuns.length, 1);
  assert.equal(readJsonFile(manifestPath).tasks.flaky.status, 'aborted');
  runNode(SUPERVISOR, ['close', '--run', runDir, '--wait'], env);
});

test('a supervisor death with non-terminal work is actionable, and a settled run is not', async () => {
  const root = realpathSync(mkdtempSync(join(tmpdir(), 'delegate-supervisor-dead-test-')));
  const deadPid = await reapedPid();

  // Non-terminal work: the run is repaired and the death is journaled once as an
  // actionable run-level event.
  const liveRun = join(root, 'run-live');
  mkdirSync(liveRun, { recursive: true });
  writeFileSync(join(liveRun, 'manifest.json'), JSON.stringify({
    version: 'delegate-supervisor.v1',
    runDir: liveRun,
    supervisorPid: deadPid,
    status: 'running',
    closed: false,
    seq: 4,
    active: 1,
    maxConcurrency: 2,
    tasks: {
      stuck: fixtureTask('stuck', { status: 'running' }),
      quiet: fixtureTask('quiet', { status: 'blocked', cause: 'provider_timeout' }),
    },
  }, null, 2));
  writeFileSync(join(liveRun, 'events.jsonl'), '');

  const repair = JSON.parse(runNode(SUPERVISOR, ['status', '--run', liveRun, '--json']));
  assert.equal(repair.status, 'stale');
  const dead = readJournal(liveRun).find((event) => event.kind === 'supervisor_dead');
  assert.ok(dead, 'supervisor_dead must be journaled');
  assert.deepEqual(dead.nonTerminal, ['stuck', 'quiet']);
  assert.equal(dead.supervisorPid, deadPid);
  assert.equal(isActionableEvent(dead), true);

  const watched = runNode(SUPERVISOR, [
    'watch', '--run', liveRun, '--cursor', join(root, 'cursor-dead.json'), '--once', '--json', '--timeout-sec', '5',
  ], process.env).trim().split('\n').filter(Boolean).map((line) => JSON.parse(line));
  const deadEvent = watched.find((entry) => entry.kind === 'supervisor_dead');
  assert.ok(deadEvent, 'watch must report the death');
  assert.equal(deadEvent.actionable, true);
  assert.match(deadEvent.line, /non-terminal task\(s\): stuck, quiet/);

  // watch-once, the single-run primitive, reports the same fact instead of
  // blocking on a run nothing will ever advance.
  const once = JSON.parse(runNode(WATCH_ONCE, ['--run', liveRun, '--since', '0'], process.env));
  assert.equal(once.kind, 'supervisor_dead');
  assert.deepEqual(once.nonTerminal, ['stuck', 'quiet']);

  // A read must not repeat the notice.
  runNode(SUPERVISOR, ['status', '--run', liveRun, '--json'], process.env);
  assert.equal(readJournal(liveRun).filter((event) => event.kind === 'supervisor_dead').length, 1);

  // Every task terminal: nothing can be advanced, so no death event is invented.
  const settledRun = join(root, 'run-settled');
  mkdirSync(settledRun, { recursive: true });
  writeFileSync(join(settledRun, 'manifest.json'), JSON.stringify({
    version: 'delegate-supervisor.v1',
    runDir: settledRun,
    supervisorPid: deadPid,
    status: 'running',
    closed: false,
    seq: 6,
    active: 0,
    maxConcurrency: 1,
    tasks: {
      done: fixtureTask('done', { status: 'completed', finishedAt: '2026-10-22T11:00:00.000Z' }),
    },
  }, null, 2));
  writeFileSync(join(settledRun, 'events.jsonl'), '');
  runNode(SUPERVISOR, ['status', '--run', settledRun, '--json'], process.env);
  assert.equal(readJournal(settledRun).filter((event) => event.kind === 'supervisor_dead').length, 0);
});

test('a late terminal result is adopted, and a later attempt\'s artifact never is', async () => {
  const root = realpathSync(mkdtempSync(join(tmpdir(), 'delegate-late-result-test-')));
  const runDir = join(root, 'run');
  const lateResult = join(root, 'late.result.json');
  const foreignResult = join(root, 'foreign.result.json');
  // `late` published its own terminal artifact while the supervisor was already
  // dead: its status is adopted instead of reported as a failure.
  writeFileSync(lateResult, JSON.stringify({
    status: 'completed',
    exit_code: 0,
    started_at: '2026-10-22T10:05:00.000Z',
    ended_at: '2026-10-22T10:20:00.000Z',
    text: 'finished after the supervisor died',
  }), 'utf8');
  // `foreign` failed on exit 78 at 10:10 and the *next* attempt reused the same
  // --out-dir; the artifact is newer than the task, so it belongs to the retry.
  writeFileSync(foreignResult, JSON.stringify({
    status: 'completed',
    exit_code: 0,
    started_at: '2026-10-22T10:20:00.000Z',
    ended_at: '2026-10-22T11:40:00.000Z',
    text: 'the continuation attempt',
  }), 'utf8');

  writeStaleRunFixture(runDir, {
    late: fixtureTask('late', { status: 'resuming', resultPath: lateResult }),
    foreign: fixtureTask('foreign', {
      status: 'failed',
      exitCode: 78,
      finishedAt: '2026-10-22T10:10:00.000Z',
      cause: null,
      resultPath: foreignResult,
    }),
  });

  const repaired = JSON.parse(runNode(SUPERVISOR, ['status', '--run', runDir, '--json']));
  assert.equal(repaired.tasks.late.status, 'completed');
  assert.equal(repaired.tasks.late.cause, 'result_recorded_after_exit');
  // The failed attempt keeps its own outcome and reports the other artifact.
  assert.equal(repaired.tasks.foreign.status, 'failed');
  assert.equal(repaired.tasks.foreign.result, undefined);
  assert.equal(repaired.tasks.foreign.laterResult.status, 'completed');
  assert.equal(readJournal(runDir).filter((event) => event.kind === 'recovered').length, 1);

  const brief = runNode(SUPERVISOR, ['status', '--run', runDir, '--brief'], process.env);
  assert.match(brief, /foreign {2}failed .*result failed/);
  assert.match(brief, /later-result completed/);
});

test('a run with no live tasks reports idle and can close itself when idle', async () => {
  const root = realpathSync(mkdtempSync(join(tmpdir(), 'delegate-idle-test-')));
  const runDir = join(root, 'run');
  const env = { ...process.env, MOCK_LOG: join(root, 'mock.log'), MOCK_RUN_MS: '200' };
  writeBrief(root, 'brief.md', 'brief');
  const specPath = writeSpec(root, [sanadTask(root, 'quick')]);
  runNode(SUPERVISOR, [
    'start', '--spec', specPath, '--run-dir', runDir, '--max-concurrency', '1', '--close-when-idle',
  ], env);

  const manifestPath = join(runDir, 'manifest.json');
  const completed = await waitForCondition(() => {
    const manifest = readJsonFile(manifestPath);
    return manifest.status === 'completed' ? manifest : null;
  });
  assert.equal(completed.closed, true);
  assert.equal(completed.tasks.quick.status, 'completed');

  // An open run with nothing left to do is idle, not running.
  const openRun = join(root, 'run-open');
  const openSpec = writeSpec(root, [sanadTask(root, 'idle')], 'tasks-open.json');
  // The self-closed run above may still be exiting; give this run its own seat.
  const openEnv = { ...env, XDG_CONFIG_HOME: join(root, 'config-open') };
  runNode(SUPERVISOR, ['start', '--spec', openSpec, '--run-dir', openRun, '--max-concurrency', '1'], openEnv);
  await waitForCondition(() => readJsonFile(join(openRun, 'manifest.json')).tasks.idle.status === 'completed');
  const brief = runNode(SUPERVISOR, ['status', '--run', openRun, '--brief'], openEnv);
  assert.match(brief, /running \(idle\)/);
  const json = JSON.parse(runNode(SUPERVISOR, ['status', '--run', openRun, '--brief', '--json'], openEnv));
  assert.equal(json.runs[0].idle, true);
  runNode(SUPERVISOR, ['close', '--run', openRun, '--wait'], openEnv);
});

// ---------------------------------------------------------------------------
// Following a daemon-owned turn after its worker exits (B16).
//
// The fixtures below reuse the Sanad mock: `MOCK_RUN_EXIT` makes the worker die
// while the turn is still live and write the contradictory early verdict run7
// produced, and `MOCK_SESSION_FILE` is the durable projection the follow poll
// reads, rewritten between polls exactly like the daemon would.
// ---------------------------------------------------------------------------
function writeSessionState(path, payload) {
  writeFileSync(path, `${JSON.stringify(payload)}\n`, 'utf8');
}

// The durable completion evidence `sanad session show --json` exposes: the CLI
// counts the persisted messages, so a turn that produced a final answer has one
// more `final_answers` row than it had user turns. A turn interrupted after its
// tool activity leaves `replies` at 0 — the 2026-10-23 shape.
function sessionSummary({ users = 1, replies = 0, tools = 1 } = {}) {
  return {
    message_count: users + replies + (tools * 2) + 1,
    user_messages: users,
    final_answers: replies,
    tool_calls: tools,
    tool_results: tools,
    reasoning_rows: 1,
    thought_rows: 0,
  };
}

function followEnv(root, extra = {}) {
  return {
    ...process.env,
    MOCK_LOG: join(root, 'mock.log'),
    MOCK_SESSION_FILE: join(root, 'session.json'),
    MOCK_RUN_EXIT: '1',
    MOCK_RUN_EARLY_RESULT: '1',
    MOCK_RUN_EARLY_CAUSE: 'provider_timeout',
    ...extra,
  };
}

function startFollowedRun(runDir, specPath, env, extraArgs = []) {
  return JSON.parse(runNode(SUPERVISOR, [
    'start', '--spec', specPath, '--run-dir', runDir, '--max-concurrency', '1',
    '--verify-ms', '0', '--follow-poll-ms', '100', '--follow-poll-max-ms', '400', '--follow-probe-timeout-ms', '5000',
    ...extraArgs,
  ], env));
}

function sleep(ms) {
  return new Promise((resolvePromise) => setTimeout(resolvePromise, ms));
}

function watchOnce(runDir, since, env) {
  return JSON.parse(runNode(WATCH_ONCE, ['--run', runDir, '--since', String(since)], env));
}

// ---------------------------------------------------------------------------
// A fake transport that behaves like `fvm` did on 2026-10-23.
//
// The wrapper is the direct child the supervisor spawns; the grandchild is the
// real worker it represents. The grandchild ignores SIGTERM, so a signal that
// reaches only the wrapper leaves it running — which is exactly how `kill <fvm
// pid>` orphaned the `dartvm … sanad_agent.dart run` process while the session
// stayed attached. `FAKE_WRAPPER_MODE` picks the shape:
//
// - `orphan`: the wrapper writes the timeline, its early result, exits 1, and
//   leaves the grandchild behind (a transport that died mid-turn).
// - `live`: the wrapper stays alive until it is signalled, forwards SIGTERM to
//   the grandchild, and exits — the shape `cancel` has to handle.
// ---------------------------------------------------------------------------
function writeFakeWrapperFixture(root) {
  const workerPath = join(root, 'fake_transport_child.mjs');
  const wrapperPath = join(root, 'fake_transport_wrapper.mjs');
  writeFileSync(workerPath, `
    import {appendFileSync, writeFileSync} from 'node:fs';
    const root = process.argv[2];
    // A signal a wrapper forwards is ignored: only a group signal can stop this.
    process.on('SIGTERM', () => { appendFileSync(root + '/child.log', 'sigterm-ignored ' + Date.now() + '\\n'); });
    writeFileSync(root + '/child.pid', String(process.pid));
    // A survivor that leaves on its own lets a test reach the state where the
    // group is gone but the forced-kill timer armed for it is still pending.
    // Only the orphan attempt does this: a live attempt must stay alive.
    const exitMs = process.argv[3] === 'orphan' ? Number(process.env.FAKE_WRAPPER_CHILD_EXIT_MS || 0) : 0;
    if (exitMs > 0) setTimeout(() => process.exit(0), exitMs);
    setInterval(() => appendFileSync(root + '/child.log', 'beat ' + Date.now() + '\\n'), 40);
  `, 'utf8');
  writeFileSync(wrapperPath, `
    import {spawn} from 'node:child_process';
    import {appendFileSync, mkdirSync, readFileSync, writeFileSync} from 'node:fs';
    const args = process.argv.slice(2);
    const root = process.env.FAKE_WRAPPER_ROOT;
    const readFlag = (flag) => { const i = args.indexOf(flag); return i === -1 ? null : args[i + 1]; };
    // The brief selects the mode so a continued attempt can behave differently
    // from the cancelled one that wrote the same task's first group.
    const briefFile = readFlag('--brief-file');
    const brief = briefFile ? readFileSync(briefFile, 'utf8').trim() : '';
    const mode = brief === 'live' ? 'live' : (process.env.FAKE_WRAPPER_MODE || 'orphan');
    // The follower observes the turn with 'sanad session show <id> --json' and a
    // cancel stops it with 'sanad session stop <id>'; both must answer like the
    // real CLI, and neither may start a transport.
    if (args[0] === 'session' && args[1] === 'show') {
      let body = null;
      try { body = JSON.parse(readFileSync(process.env.MOCK_SESSION_FILE, 'utf8')); } catch {}
      if (!body || body.__unreadable) {
        const transient = body && body.__unreadable === 'transient';
        const sessionId = (body && body.session_id) || 'ses_mock_1';
        const error = transient
          ? 'SocketException: Connection refused (errno = 61)'
          : 'Session ' + sessionId + ' was not found on this daemon.';
        process.stderr.write('Error: ' + (transient ? 'Failed to show session: ' : '') + error);
        process.stdout.write(JSON.stringify(transient
          ? {exit_code: 1, error}
          : {exit_code: 1, error_code: 'session_not_found', session_id: sessionId, error}));
        process.exit(1);
      }
      const payload = {...body};
      delete payload.__unreadable;
      const exitCode = Number(payload.__exit || 0);
      delete payload.__exit;
      process.stdout.write(JSON.stringify(payload) + '\\n');
      process.exit(exitCode);
    }
    if (args[0] === 'session' && args[1] === 'stop') process.exit(0);
    const child = spawn(process.execPath, [root + '/fake_transport_child.mjs', root, mode], {stdio: 'ignore'});
    writeFileSync(root + '/pids.json', JSON.stringify({wrapper: process.pid, child: child.pid}));
    const outDir = readFlag('--out-dir');
    const emit = (entry) => {
      if (!outDir) return;
      mkdirSync(outDir, {recursive: true});
      appendFileSync(outDir + '/events.jsonl', JSON.stringify({timestamp: new Date().toISOString(), ...entry}) + '\\n');
    };
    // A test that only watches process groups opts out of the session follow:
    // with no session id the supervisor settles the attempt on process exit.
    const sessionId = process.env.FAKE_WRAPPER_NO_SESSION ? null : (process.env.FAKE_SESSION || 'ses_mock_1');
    emit({type: 'running', ...(sessionId ? {session_id: sessionId} : {})});
    emit({type: 'tool_use', part: {type: 'tool', tool: 'read', state: {status: 'completed', input: {filePath: 'a'}}}});
    process.on('SIGTERM', () => {
      // A wrapper forwards the signal and exits; the tree is not its to end.
      child.kill('SIGTERM');
      appendFileSync(root + '/child.log', 'wrapper-forwarded ' + Date.now() + '\\n');
      process.exit(0);
    });
    if (mode === 'orphan') {
      if (outDir) {
        writeFileSync(outDir + '/result.json', JSON.stringify({
          status: 'failed',
          exit_code: 1,
          cause: 'provider_timeout',
          started_at: new Date(Date.now() - 60000).toISOString(),
          ended_at: new Date().toISOString(),
          text: 'the wrapper exited before the turn finished.',
        }));
      }
      emit({type: 'failed', data: {cause: 'provider_timeout'}});
      // Held until SIGTERM so a cancel can arrive while the wrapper is alive.
      if (!process.env.FAKE_WRAPPER_HOLD) setTimeout(() => process.exit(1), 30);
    } else {
      setInterval(() => {}, 1000);
    }
  `, 'utf8');
  chmodSync(wrapperPath, 0o755);
  // The spec validator only accepts a `sanad` (or `fvm … sanad_agent.dart`) entry,
  // so the fixture is installed under that name and forwards to the fake wrapper.
  return createNamedWrapper(root, 'sanad', wrapperPath);
}

function fakeWrapperTask(root, id, command, overrides = {}) {
  const outDir = join(root, `out-${id}`);
  return {
    id,
    implementer: 'sanad',
    workspace: root,
    command,
    args: [
      'run',
      '--brief-file', writeBrief(root, 'brief-group.md', 'brief'),
      '--workspace', 'ws-brief',
      '--execution-root', root,
      '--out-dir', outDir,
      '--events',
    ],
    ...overrides,
  };
}

function groupPids(root) {
  try {
    return JSON.parse(readFileSync(join(root, 'pids.json'), 'utf8'));
  } catch {
    return null;
  }
}

test('a worker that exits while the daemon owns the turn is followed and its question is reported', async () => {
  const root = realpathSync(mkdtempSync(join(tmpdir(), 'delegate-follow-input-test-')));
  const runDir = join(root, 'run');
  const env = followEnv(root);
  const sessionFile = env.MOCK_SESSION_FILE;
  writeSessionState(sessionFile, {
    session_id: 'ses_mock_1',
    status: 'running',
    execution_snapshot: { state: 'running' },
    summary: sessionSummary({ users: 1, replies: 0 }),
  });
  writeBrief(root, 'brief.md', 'brief');
  const specPath = writeSpec(root, [sanadTask(root, 'asking')], 'tasks-follow-input.json');

  const started = startFollowedRun(runDir, specPath, env);
  // The follow policy is part of the handshake, never a hidden default.
  assert.deepEqual(started.follow, {
    pollMs: 100,
    maxPollMs: 400,
    deadlineMs: 3_600_000,
    lostAfterPolls: 3,
    unreadableGraceMs: 300_000,
    probeTimeoutMs: 5_000,
  });

  const manifestPath = join(runDir, 'manifest.json');
  const following = await waitForCondition(() => {
    const state = readJsonFile(manifestPath).tasks.asking;
    return state?.follow?.confirmed === true ? state : null;
  }, 15_000);
  assert.equal(following.status, 'following');

  const followEvent = readJournal(runDir).find((event) => event.to === 'following');
  assert.equal(followEvent.reason, 'worker_exited_turn_in_flight');
  assert.equal(followEvent.workerExit.exitCode, 1);
  // Keeping the task non-terminal is not a decision for anyone else.
  assert.equal(isActionableEvent(followEvent), false);

  // The worker's early verdict is archived, never adopted as this turn's result.
  assert.equal(existsSync(join(root, 'out-asking', 'result.json')), false);
  assert.ok(following.follow.archived.length > 0);
  assert.equal(following.follow.lastSnapshot.kind, 'live');

  // The daemon asks its question after the worker is already gone.
  writeSessionState(sessionFile, {
    session_id: 'ses_mock_1',
    status: 'needs_input',
    updated_at: new Date().toISOString(),
    execution_snapshot: { state: 'waiting', updated_at: new Date().toISOString() },
    summary: sessionSummary({ users: 1, replies: 0 }),
    pending_permission_request: {
      request_id: 'req-question-1',
      tool_name: 'system_ask_user',
      tool_input: { secret: 'never-journaled' },
      questions: [{ question: 'Which provider should this run use?', options: ['alpha', 'beta'] }],
    },
  });

  const asked = await waitForCondition(
    () => readJournal(runDir).find((event) => event.to === 'needs_input'),
    15_000,
  );
  assert.equal(asked.kind, 'needs_input');
  assert.equal(asked.intervention.kind, 'needs_input');
  assert.equal(asked.intervention.request_id, 'req-question-1');
  assert.equal(asked.intervention.tool_name, 'system_ask_user');
  assert.deepEqual(asked.intervention.questions, [
    { question: 'Which provider should this run use?', options: ['alpha', 'beta'] },
  ]);
  // A tool input can carry a secret; the attached path never journals one either.
  assert.equal(asked.intervention.tool_input, undefined);
  assert.equal(JSON.stringify(asked).includes('never-journaled'), false);
  assert.equal(isActionableEvent(asked), true);

  const once = watchOnce(runDir, 0, env);
  assert.equal(once.to, 'needs_input');
  assert.equal(once.intervention.request_id, 'req-question-1');

  // The operator answers through the session CLI; the turn resumes and finishes.
  writeSessionState(sessionFile, {
    session_id: 'ses_mock_1',
    status: 'running',
    execution_snapshot: { state: 'running' },
    summary: sessionSummary({ users: 1, replies: 0 }),
  });
  await waitForCondition(() => readJsonFile(manifestPath).tasks.asking?.status === 'following', 15_000);
  writeSessionState(sessionFile, {
    session_id: 'ses_mock_1',
    status: 'idle',
    execution_snapshot: { state: 'idle' },
    // A final reply is the durable evidence the turn finished: without it an
    // idle session is an interrupted turn, not a completion.
    summary: sessionSummary({ users: 1, replies: 1 }),
  });

  const finished = await waitForCondition(() => {
    const state = readJsonFile(manifestPath).tasks.asking;
    return TERMINAL_STATUSES.has(state?.status) ? state : null;
  }, 15_000);
  assert.equal(finished.status, 'completed');
  // The outcome came from the durable session, not from the worker artifact.
  assert.equal(finished.resultSource, 'daemon_session');
  assert.match(finished.note, /daemon session/);
  assert.equal(finished.follow.active, false);
  assert.equal(readJournal(runDir).some((event) => event.to === 'failed'), false);
  runNode(SUPERVISOR, ['close', '--run', runDir, '--wait'], env);
});

test('follow polling backs off while idle, persists next-poll state, and resets on attention', async () => {
  const root = realpathSync(mkdtempSync(join(tmpdir(), 'delegate-follow-backoff-test-')));
  const runDir = join(root, 'run');
  const env = followEnv(root);
  const sessionFile = env.MOCK_SESSION_FILE;
  writeSessionState(sessionFile, {
    session_id: 'ses_mock_1',
    status: 'running',
    execution_snapshot: { state: 'running' },
    summary: sessionSummary({ users: 1, replies: 0 }),
  });
  writeBrief(root, 'brief.md', 'brief');
  const specPath = writeSpec(root, [sanadTask(root, 'backoff')], 'tasks-follow-backoff.json');
  const started = JSON.parse(runNode(SUPERVISOR, [
    'start', '--spec', specPath, '--run-dir', runDir, '--max-concurrency', '1',
    '--verify-ms', '0', '--follow-poll-ms', '80', '--follow-poll-max-ms', '320',
    '--follow-probe-timeout-ms', '5000',
  ], env));
  assert.equal(started.follow.pollMs, 80);
  assert.equal(started.follow.maxPollMs, 320);

  const manifestPath = join(runDir, 'manifest.json');
  const following = await waitForCondition(() => {
    const state = readJsonFile(manifestPath).tasks.backoff;
    // A poll writes its transitions before the backoff fields, so `nextPollAt`
    // means the poll finished and the values read below are its final ones.
    return state?.follow?.confirmed === true && state.follow.nextPollAt ? state : null;
  }, 15_000);
  assert.equal(following.follow.idlePolls, 0);
  assert.equal(following.follow.maxPollMs, 320);
  assert.ok(following.follow.nextPollAt, 'the next poll time is persisted');

  const backedOff = await waitForCondition(() => {
    const state = readJsonFile(manifestPath).tasks.backoff;
    return state?.follow?.idlePolls >= 3 ? state : null;
  }, 6_000);
  assert.equal(backedOff.follow.nextPollMs, 320, 'idle cadence is capped at maxPollMs');
  assert.ok(backedOff.follow.nextPollAt);

  const shows = readFileSync(env.MOCK_LOG, 'utf8').split(/\r?\n/).filter(Boolean)
    .map((line) => JSON.parse(line)).filter((entry) => entry.kind === 'show');
  assert.ok(shows.length >= 4, 'the immediate probe plus three idle polls');
  const secondGap = shows[2].time - shows[1].time;
  const thirdGap = shows[3].time - shows[2].time;
  assert.ok(secondGap >= 120, `expected the 160ms idle gap, saw ${secondGap}ms`);
  assert.ok(thirdGap >= 260, `expected the 320ms capped gap, saw ${thirdGap}ms`);
  const windowMs = shows.at(-1).time - shows[0].time;
  const fixedPollCount = 1 + Math.floor(windowMs / 80);
  assert.ok(shows.length < fixedPollCount, 'backoff polls fewer times than a fixed 80ms cadence');

  const briefJson = JSON.parse(runNode(SUPERVISOR, ['status', '--run', runDir, '--brief', '--json'], env));
  const followView = briefJson.runs[0].tasks.find((task) => task.id === 'backoff').follow;
  assert.ok(followView.idlePolls >= 3);
  assert.equal(followView.maxPollMs, 320);
  assert.equal(followView.nextPollMs, 320);
  assert.ok(followView.nextPollAt);
  const briefText = runNode(SUPERVISOR, ['status', '--run', runDir, '--brief'], env);
  assert.match(briefText, /next-poll /);

  // A pending question is still observed promptly after the idle cadence backed off.
  const askedAt = Date.now();
  writeSessionState(sessionFile, {
    session_id: 'ses_mock_1',
    status: 'needs_input',
    updated_at: new Date().toISOString(),
    execution_snapshot: { state: 'waiting', updated_at: new Date().toISOString() },
    summary: sessionSummary({ users: 1, replies: 0 }),
    pending_permission_request: {
      request_id: 'req-backoff-question',
      tool_name: 'system_ask_user',
      questions: [{ question: 'Continue after backoff?' }],
    },
  });
  const asked = await waitForCondition(
    () => readJournal(runDir).find((event) => event.to === 'needs_input'),
    3_000,
  );
  assert.ok(Date.now() - askedAt < 2_000, 'the pending question must not wait for the capped cadence');
  assert.equal(asked.intervention.request_id, 'req-backoff-question');
  const askedState = await waitForCondition(() => {
    const state = readJsonFile(manifestPath).tasks.backoff;
    return state?.follow?.nextPollMs === 80 ? state : null;
  }, 3_000);
  assert.equal(askedState.follow.idlePolls, 0, 'a transition resets idle backoff');
  assert.equal(askedState.follow.nextPollMs, 80, 'a transition restores base cadence');

  // An intervention also resets the cadence, so completion is observed promptly.
  writeSessionState(sessionFile, {
    session_id: 'ses_mock_1',
    status: 'idle',
    execution_snapshot: { state: 'idle' },
    summary: sessionSummary({ users: 1, replies: 1 }),
  });
  const finished = await waitForCondition(() => {
    const state = readJsonFile(manifestPath).tasks.backoff;
    return TERMINAL_STATUSES.has(state?.status) ? state : null;
  }, 3_000);
  assert.equal(finished.status, 'completed');
  runNode(SUPERVISOR, ['close', '--run', runDir, '--wait'], env);
});

test('a followed task blocked on a transient cause is auto-retried like an attached one', async () => {
  const root = realpathSync(mkdtempSync(join(tmpdir(), 'delegate-follow-retry-test-')));
  const runDir = join(root, 'run');
  const env = followEnv(root);
  const sessionFile = env.MOCK_SESSION_FILE;
  // The durable session publishes the block the daemon leaves behind after its
  // own retry budget is spent.
  writeSessionState(sessionFile, {
    session_id: 'ses_mock_1',
    status: 'idle',
    execution_snapshot: { state: 'blocked', updated_at: new Date().toISOString() },
    runtime_notice: { cause: 'provider_timeout' },
    summary: sessionSummary({ users: 1, replies: 0 }),
  });
  writeBrief(root, 'brief.md', 'brief');
  const specPath = writeSpec(root, [sanadTask(root, 'blocked-follow')], 'tasks-follow-retry.json');
  startFollowedRun(runDir, specPath, env, [
    '--auto-retry',
    '--auto-retry-grace-ms', '200',
    '--auto-retry-backoff-ms', '200',
    '--auto-retry-max-attempts', '2',
  ]);

  const manifestPath = join(runDir, 'manifest.json');
  const blocked = await waitForCondition(() => {
    const state = readJsonFile(manifestPath).tasks['blocked-follow'];
    return state?.status === 'blocked' ? state : null;
  }, 15_000);
  assert.equal(blocked.cause, 'provider_timeout');
  const blockedEvent = readJournal(runDir).find((event) => event.to === 'blocked');
  assert.equal(blockedEvent.cause, 'provider_timeout');
  assert.equal(isActionableEvent(blockedEvent), true);

  const retried = await waitForCondition(
    () => readJournal(runDir).find((entry) => entry.kind === 'auto_retry'),
    15_000,
  );
  assert.equal(retried.automatic, true);
  assert.equal(retried.attempt, 1);
  assert.equal(retried.cause, 'provider_timeout');
  assert.equal(retried.result, 'retrying');
  assert.equal(retried.sent, true);
  assert.equal(isActionableEvent(retried), false, 'a sent retry is never a wake-up');

  // The retry went to the same session the worker used, through the same
  // invocation form.
  const retryCalls = readFileSync(join(root, 'mock.log'), 'utf8')
    .split(/\r?\n/).filter(Boolean).map((line) => JSON.parse(line))
    .filter((entry) => entry.kind === 'retry');
  assert.ok(retryCalls.length >= 1);
  assert.equal(retryCalls[0].session, 'ses_mock_1');

  // The daemon resumes the turn and finishes it.
  writeSessionState(sessionFile, {
    session_id: 'ses_mock_1',
    status: 'running',
    execution_snapshot: { state: 'resuming' },
    summary: sessionSummary({ users: 1, replies: 0 }),
  });
  await waitForCondition(
    () => ['resuming', 'following'].includes(readJsonFile(manifestPath).tasks['blocked-follow']?.status),
    15_000,
  );
  writeSessionState(sessionFile, {
    session_id: 'ses_mock_1',
    status: 'idle',
    execution_snapshot: { state: 'idle' },
    // A final reply is the durable evidence the turn finished: without it an
    // idle session is an interrupted turn, not a completion.
    summary: sessionSummary({ users: 1, replies: 1 }),
  });
  const finished = await waitForCondition(() => {
    const state = readJsonFile(manifestPath).tasks['blocked-follow'];
    return TERMINAL_STATUSES.has(state?.status) ? state : null;
  }, 15_000);
  assert.equal(finished.status, 'completed');
  assert.equal(finished.resultSource, 'daemon_session');
  runNode(SUPERVISOR, ['close', '--run', runDir, '--wait'], env);
});

test('a followed turn ends completed or failed from the durable result, never from the worker artifact', async () => {
  // (a) The durable turn completes after the worker is gone.
  const completedRoot = realpathSync(mkdtempSync(join(tmpdir(), 'delegate-follow-completed-test-')));
  const completedRun = join(completedRoot, 'run');
  const completedEnv = followEnv(completedRoot);
  writeSessionState(completedEnv.MOCK_SESSION_FILE, {
    session_id: 'ses_mock_1',
    status: 'running',
    execution_snapshot: { state: 'running' },
    summary: sessionSummary({ users: 1, replies: 0 }),
  });
  writeBrief(completedRoot, 'brief.md', 'brief');
  startFollowedRun(
    completedRun,
    writeSpec(completedRoot, [sanadTask(completedRoot, 'done')], 'tasks-follow-done.json'),
    completedEnv,
  );
  const completedManifest = join(completedRun, 'manifest.json');
  await waitForCondition(() => readJsonFile(completedManifest).tasks.done?.follow?.confirmed === true, 15_000);
  writeSessionState(completedEnv.MOCK_SESSION_FILE, {
    session_id: 'ses_mock_1',
    status: 'idle',
    execution_snapshot: { state: 'idle' },
    // A final reply is the durable evidence the turn finished: without it an
    // idle session is an interrupted turn, not a completion.
    summary: sessionSummary({ users: 1, replies: 1 }),
  });
  const completed = await waitForCondition(() => {
    const state = readJsonFile(completedManifest).tasks.done;
    return TERMINAL_STATUSES.has(state?.status) ? state : null;
  }, 15_000);
  assert.equal(completed.status, 'completed');
  assert.equal(completed.resultSource, 'daemon_session');
  assert.equal(completed.cause, null);
  // The worker's contradictory `failed` never reaches the journal.
  assert.equal(readJournal(completedRun).some((event) => event.to === 'failed'), false);
  runNode(SUPERVISOR, ['close', '--run', completedRun, '--wait'], completedEnv);

  // (b) The durable session stops the turn instead of finishing it.
  const stoppedRoot = realpathSync(mkdtempSync(join(tmpdir(), 'delegate-follow-stopped-test-')));
  const stoppedRun = join(stoppedRoot, 'run');
  const stoppedEnv = followEnv(stoppedRoot);
  writeSessionState(stoppedEnv.MOCK_SESSION_FILE, {
    session_id: 'ses_mock_1',
    status: 'running',
    execution_snapshot: { state: 'running' },
    summary: sessionSummary({ users: 1, replies: 0 }),
  });
  writeBrief(stoppedRoot, 'brief.md', 'brief');
  startFollowedRun(
    stoppedRun,
    writeSpec(stoppedRoot, [sanadTask(stoppedRoot, 'stopped')], 'tasks-follow-stopped.json'),
    stoppedEnv,
  );
  const stoppedManifest = join(stoppedRun, 'manifest.json');
  await waitForCondition(() => readJsonFile(stoppedManifest).tasks.stopped?.follow?.confirmed === true, 15_000);
  writeSessionState(stoppedEnv.MOCK_SESSION_FILE, {
    session_id: 'ses_mock_1',
    status: 'idle',
    execution_snapshot: { state: 'stopping' },
    summary: sessionSummary({ users: 1, replies: 0 }),
  });
  const stopped = await waitForCondition(() => {
    const state = readJsonFile(stoppedManifest).tasks.stopped;
    return TERMINAL_STATUSES.has(state?.status) ? state : null;
  }, 15_000);
  assert.equal(stopped.status, 'failed');
  assert.equal(stopped.cause, 'stopped');
  assert.equal(stopped.resultSource, 'daemon_session');
  assert.match(stopped.error, /stopping/);
  const failedEvent = readJournal(stoppedRun).find((event) => event.to === 'failed');
  assert.equal(failedEvent.cause, 'stopped');
  assert.equal(isActionableEvent(failedEvent), true);
  runNode(SUPERVISOR, ['close', '--run', stoppedRun, '--wait'], stoppedEnv);
});

test('a followed turn the daemon is retrying reports retrying, never failed', async () => {
  // The 2026-10-23 defect: a retryable provider timeout with an attempt still
  // scheduled was published as `blocked`, so this supervisor recorded `failed`
  // while the daemon resumed the same turn seconds later. The correct reading is
  // `retrying (n/N)`: live, non-actionable progress.
  const root = realpathSync(mkdtempSync(join(tmpdir(), 'delegate-follow-retrying-test-')));
  const runDir = join(root, 'run');
  const env = followEnv(root);
  writeSessionState(env.MOCK_SESSION_FILE, {
    session_id: 'ses_mock_1',
    status: 'retrying',
    execution_snapshot: { state: 'waiting' },
    runtime_notice: {
      session_id: 'ses_mock_1',
      status: 'waiting',
      reason: 'timeout',
      title: 'Request timed out',
      message: 'The request took too long to complete. Retrying automatically in 2s (attempt 1 of 1).',
      retry_attempt: 1,
      retry_budget: 1,
      retry_after_ms: 2000,
    },
    summary: sessionSummary({ users: 1, replies: 0 }),
  });
  writeBrief(root, 'brief.md', 'brief');
  startFollowedRun(runDir, writeSpec(root, [sanadTask(root, 'retrying')], 'tasks-follow-retrying.json'), env);

  const manifestPath = join(runDir, 'manifest.json');
  const retrying = await waitForCondition(() => {
    const state = readJsonFile(manifestPath).tasks.retrying;
    return state?.status === 'retrying' ? state : null;
  }, 15_000);
  assert.equal(retrying.follow.active, true, 'the task is still live');
  assert.deepEqual(retrying.daemonRetry, { attempt: 1, budget: 1 });
  // The cause stays the worker's own transient classification: the retry
  // policy keys off it and a notice reason never rewrites it.
  assert.equal(retrying.cause, 'provider_timeout');

  const retryEvent = readJournal(runDir).find((event) => event.to === 'retrying');
  assert.equal(retryEvent.daemonRetry.attempt, 1);
  assert.equal(retryEvent.daemonRetry.budget, 1);
  // A scheduled retry needs no coordinator: it is progress, not a decision.
  assert.equal(isActionableEvent(retryEvent), false);

  const brief = runNode(SUPERVISOR, ['status', '--run', runDir, '--brief'], env);
  assert.match(brief, /retrying .*daemon-retry 1\/1/);

  // The retried attempt answers, so the turn completes from the durable counts.
  writeSessionState(env.MOCK_SESSION_FILE, {
    session_id: 'ses_mock_1',
    status: 'running',
    execution_snapshot: { state: 'running' },
    summary: sessionSummary({ users: 1, replies: 0 }),
  });
  writeSessionState(env.MOCK_SESSION_FILE, {
    session_id: 'ses_mock_1',
    status: 'idle',
    execution_snapshot: { state: 'idle' },
    summary: sessionSummary({ users: 1, replies: 1 }),
  });
  const completed = await waitForCondition(() => {
    const state = readJsonFile(manifestPath).tasks.retrying;
    return TERMINAL_STATUSES.has(state?.status) ? state : null;
  }, 15_000);
  assert.equal(completed.status, 'completed');
  assert.equal(completed.resultSource, 'daemon_session');
  runNode(SUPERVISOR, ['close', '--run', runDir, '--wait'], env);
});

test('a followed turn whose retry budget is exhausted ends blocked', async () => {
  const root = realpathSync(mkdtempSync(join(tmpdir(), 'delegate-follow-exhausted-test-')));
  const runDir = join(root, 'run');
  const env = followEnv(root);
  writeSessionState(env.MOCK_SESSION_FILE, {
    session_id: 'ses_mock_1',
    status: 'running',
    execution_snapshot: { state: 'running' },
    summary: sessionSummary({ users: 1, replies: 0 }),
  });
  writeBrief(root, 'brief.md', 'brief');
  startFollowedRun(runDir, writeSpec(root, [sanadTask(root, 'exhausted')], 'tasks-follow-exhausted.json'), env);

  const manifestPath = join(runDir, 'manifest.json');
  await waitForCondition(() => readJsonFile(manifestPath).tasks.exhausted?.follow?.confirmed === true, 15_000);

  // The daemon spent its budget: attempt 1 of 1 is already done and no resume is
  // scheduled, so the turn is genuinely parked on an operator decision.
  writeSessionState(env.MOCK_SESSION_FILE, {
    session_id: 'ses_mock_1',
    status: 'blocked',
    execution_snapshot: { state: 'blocked' },
    runtime_notice: {
      session_id: 'ses_mock_1',
      status: 'blocked',
      reason: 'timeout',
      title: 'Request timed out',
      message: 'The request took too long to complete. Automatic retry gave up after 1 attempt; retry manually or choose another provider.',
      retry_attempt: 1,
      retry_budget: 1,
    },
    summary: sessionSummary({ users: 1, replies: 0 }),
  });
  const blocked = await waitForCondition(() => {
    const state = readJsonFile(manifestPath).tasks.exhausted;
    return state?.status === 'blocked' ? state : null;
  }, 15_000);
  assert.equal(blocked.cause, 'provider_timeout');
  const blockedEvent = readJournal(runDir).find((event) => event.to === 'blocked');
  assert.equal(isActionableEvent(blockedEvent), true, 'an exhausted retry needs a coordinator');

  // The turn ends there: no final reply, so the verdict is a failure with the
  // daemon's own cause rather than a guessed completion.
  writeSessionState(env.MOCK_SESSION_FILE, {
    session_id: 'ses_mock_1',
    status: 'idle',
    execution_snapshot: { state: 'idle' },
    summary: sessionSummary({ users: 1, replies: 0 }),
  });
  const settled = await waitForCondition(() => {
    const state = readJsonFile(manifestPath).tasks.exhausted;
    return TERMINAL_STATUSES.has(state?.status) ? state : null;
  }, 15_000);
  assert.equal(settled.status, 'failed');
  assert.equal(settled.cause, 'provider_timeout');
  runNode(SUPERVISOR, ['close', '--run', runDir, '--wait'], env);
});

test('a followed session the daemon no longer knows ends follow_lost instead of blocking forever', async () => {
  const root = realpathSync(mkdtempSync(join(tmpdir(), 'delegate-follow-lost-test-')));
  const runDir = join(root, 'run');
  const env = followEnv(root);
  writeSessionState(env.MOCK_SESSION_FILE, {
    session_id: 'ses_mock_1',
    status: 'running',
    execution_snapshot: { state: 'running' },
  });
  writeBrief(root, 'brief.md', 'brief');
  startFollowedRun(runDir, writeSpec(root, [sanadTask(root, 'lost')], 'tasks-follow-lost.json'), env, [
    '--follow-lost-polls', '2',
  ]);

  const manifestPath = join(runDir, 'manifest.json');
  await waitForCondition(() => readJsonFile(manifestPath).tasks.lost?.follow?.confirmed === true, 15_000);
  // The session is gone for good: the CLI answers `session_not_found`, which is
  // the one failure that waits for nothing. A transport failure is the opposite
  // case and is covered by the restart scenario in incident_regression_test.mjs.
  writeSessionState(env.MOCK_SESSION_FILE, { __unreadable: true, session_id: 'ses_mock_1' });
  const lost = await waitForCondition(() => {
    const state = readJsonFile(manifestPath).tasks.lost;
    return state?.status === 'follow_lost' ? state : null;
  }, 15_000);
  assert.equal(lost.cause, 'session_not_found');
  assert.equal(lost.follow.active, false);
  assert.match(lost.error, /2 consecutive session reads failed/);
  const lostEvent = readJournal(runDir).find((event) => event.to === 'follow_lost');
  assert.equal(isActionableEvent(lostEvent), true, 'a lost follow needs a coordinator decision');
  const brief = runNode(SUPERVISOR, ['status', '--run', runDir, '--brief'], env);
  assert.match(brief, /lost  follow_lost/);
  runNode(SUPERVISOR, ['close', '--run', runDir, '--wait'], env);
});

test('watch-once wakes on attention states for attached and followed tasks and stays quiet on progress', async () => {
  // --- followed: plain progress is not a wake-up ---------------------------
  const root = realpathSync(mkdtempSync(join(tmpdir(), 'delegate-follow-watch-test-')));
  const followRun = join(root, 'run-follow');
  const followEnvVars = followEnv(root);
  writeSessionState(followEnvVars.MOCK_SESSION_FILE, {
    session_id: 'ses_mock_1',
    status: 'running',
    execution_snapshot: { state: 'running' },
  });
  writeBrief(root, 'brief.md', 'brief');
  startFollowedRun(followRun, writeSpec(root, [sanadTask(root, 'followed')], 'tasks-watch-follow.json'), followEnvVars);
  const followManifest = join(followRun, 'manifest.json');
  await waitForCondition(() => readJsonFile(followManifest).tasks.followed?.follow?.confirmed === true, 15_000);

  let woke = false;
  const quietWatcher = spawn(process.execPath, [WATCH_ONCE, '--run', followRun, '--since', '0'], { env: followEnvVars });
  quietWatcher.once('exit', () => { woke = true; });
  await sleep(1_200);
  assert.equal(woke, false, 'following a live turn is progress, not a wake-up');
  quietWatcher.kill('SIGTERM');
  await collectProcess(quietWatcher);

  // A permission request in the followed turn wakes the watcher it was waiting on.
  const waitingWatcher = spawn(process.execPath, [WATCH_ONCE, '--run', followRun, '--since', '0'], { env: followEnvVars });
  const waitingExit = collectProcess(waitingWatcher);
  await sleep(300);
  writeSessionState(followEnvVars.MOCK_SESSION_FILE, {
    session_id: 'ses_mock_1',
    status: 'needs_permission',
    execution_snapshot: { state: 'waiting' },
    pending_permission_request: { request_id: 'req-perm-1', tool_name: 'shell_execute' },
  });
  const permissionEvent = JSON.parse((await waitingExit).stdout.trim());
  assert.equal(permissionEvent.to, 'needs_permission');
  assert.equal(permissionEvent.intervention.request_id, 'req-perm-1');
  assert.equal(permissionEvent.intervention.tool_name, 'shell_execute');
  assert.equal(isActionableEvent(permissionEvent), true);

  // ... and a stopped followed turn reports a failure the same way.
  writeSessionState(followEnvVars.MOCK_SESSION_FILE, {
    session_id: 'ses_mock_1',
    status: 'idle',
    execution_snapshot: { state: 'stopping' },
  });
  const followFailed = watchOnce(followRun, permissionEvent.seq, followEnvVars);
  assert.equal(followFailed.to, 'failed');
  assert.equal(followFailed.cause, 'stopped');
  runNode(SUPERVISOR, ['close', '--run', followRun, '--wait'], followEnvVars);

  // --- attached: a block wakes, plain running does not ---------------------
  const attachedRun = join(root, 'run-attached');
  const attachedEnv = {
    ...process.env,
    MOCK_LOG: join(root, 'attached.log'),
    MOCK_BLOCK_CAUSE: 'provider_timeout',
    MOCK_BLOCK_MS: '3000',
  };
  writeBrief(root, 'brief-attached.md', 'brief');
  const attachedSpec = writeSpec(root, [sanadTask(root, 'attached', { briefFile: join(root, 'brief-attached.md') })], 'tasks-watch-attached.json');
  runNode(SUPERVISOR, [
    'start', '--spec', attachedSpec, '--run-dir', attachedRun, '--max-concurrency', '1', '--verify-ms', '0',
  ], attachedEnv);
  const attachedBlocked = watchOnce(attachedRun, 0, attachedEnv);
  assert.equal(attachedBlocked.to, 'blocked');
  assert.equal(attachedBlocked.taskId, 'attached');
  assert.equal(isActionableEvent(attachedBlocked), true);
  runNode(SUPERVISOR, ['close', '--run', attachedRun, '--wait'], attachedEnv);

  // An attached failure with no session to follow still reports `failed`.
  const failedRun = join(root, 'run-failed');
  const failedEnv = {
    ...process.env,
    MOCK_LOG: join(root, 'failed.log'),
    MOCK_SESSION: '',
    MOCK_RUN_EXIT: '1',
  };
  writeBrief(root, 'brief-failed.md', 'brief');
  runNode(SUPERVISOR, [
    'start', '--spec', writeSpec(root, [sanadTask(root, 'failed', { briefFile: join(root, 'brief-failed.md') })], 'tasks-watch-failed.json'),
    '--run-dir', failedRun, '--max-concurrency', '1', '--verify-ms', '0',
  ], failedEnv);
  const attachedFailed = watchOnce(failedRun, 0, failedEnv);
  assert.equal(attachedFailed.to, 'failed');
  assert.equal(isActionableEvent(attachedFailed), true);
  runNode(SUPERVISOR, ['close', '--run', failedRun, '--wait'], failedEnv);
});

test('following frees the worker slot, and cancelling a followed task stops its session', async () => {
  const root = realpathSync(mkdtempSync(join(tmpdir(), 'delegate-follow-slot-test-')));
  const runDir = join(root, 'run');
  // One shared session file, two tasks: the first exits while its turn is live
  // and is followed, the second is a normal short turn that must still get the
  // slot the first task released.
  const env = {
    ...process.env,
    MOCK_LOG: join(root, 'mock.log'),
    MOCK_SESSION_FILE: join(root, 'session.json'),
    MOCK_RUN_EARLY_RESULT: '1',
  };
  writeSessionState(env.MOCK_SESSION_FILE, {
    session_id: 'ses_mock_1',
    status: 'running',
    execution_snapshot: { state: 'running' },
  });
  const specPath = writeSpec(root, [
    sanadTask(root, 'first', { briefFile: writeBrief(root, 'first.md', 'exit1') }),
    sanadTask(root, 'second', { briefFile: writeBrief(root, 'second.md', '300') }),
  ], 'tasks-follow-slot.json');
  startFollowedRun(runDir, specPath, env);

  const manifestPath = join(runDir, 'manifest.json');
  await waitForCondition(() => readJsonFile(manifestPath).tasks.first?.follow?.confirmed === true, 15_000);
  const afterSecond = await waitForCondition(() => {
    const manifest = readJsonFile(manifestPath);
    return manifest.tasks.second?.status === 'completed' ? manifest : null;
  }, 15_000);
  assert.equal(afterSecond.tasks.first.status, 'following', 'the followed task stays live');

  // Cancelling a followed task cannot signal a process that no longer exists:
  // the daemon session is stopped and the task settles cancelled.
  const cancelled = JSON.parse(runNode(SUPERVISOR, ['cancel', '--run', runDir, '--task', 'first', '--json'], env));
  assert.equal(cancelled.status, 'cancelled');
  assert.equal(cancelled.followed, true);
  // The session stop is a separate CLI process, so it is awaited rather than
  // assumed: the acknowledgement only proves the request was accepted.
  const stops = await waitForCondition(() => {
    const entries = readFileSync(join(root, 'mock.log'), 'utf8').split(/\r?\n/).filter(Boolean)
      .map((line) => JSON.parse(line)).filter((entry) => entry.kind === 'stop');
    return entries.length >= 1 ? entries : null;
  }, 10_000);
  assert.equal(stops.length, 1);
  assert.equal(stops[0].argv.includes('ses_mock_1'), true);

  const finished = await waitForCondition(() => {
    const state = readJsonFile(manifestPath).tasks.first;
    return state?.status === 'cancelled' ? state : null;
  }, 15_000);
  assert.equal(finished.cause, 'cancelled');
  assert.equal(finished.resultSource, 'operator');
  const cancelEvents = readJournal(runDir).filter((event) => event.to === 'cancelled');
  assert.equal(cancelEvents.length, 1);
  assert.equal(isActionableEvent(cancelEvents[0]), true);
  runNode(SUPERVISOR, ['close', '--run', runDir, '--wait'], env);
});

test('an idle session with no final reply settles failed/turn_interrupted, not completed', async () => {
  // The 2026-10-23 shape, exactly: the worker is killed, its turn resumed after an
  // answered question, and the session goes idle holding user + thinking + the
  // `system_ask_user` call + its result, with 0 replies.
  const root = realpathSync(mkdtempSync(join(tmpdir(), 'delegate-follow-interrupted-test-')));
  const runDir = join(root, 'run');
  const env = followEnv(root);
  const sessionFile = env.MOCK_SESSION_FILE;
  writeSessionState(sessionFile, {
    session_id: 'ses_mock_1',
    status: 'running',
    execution_snapshot: { state: 'running' },
    summary: sessionSummary({ users: 1, replies: 0 }),
  });
  writeBrief(root, 'brief.md', 'brief');
  const specPath = writeSpec(root, [sanadTask(root, 'interrupted')], 'tasks-follow-interrupted.json');
  startFollowedRun(runDir, specPath, env);

  const manifestPath = join(runDir, 'manifest.json');
  await waitForCondition(() => readJsonFile(manifestPath).tasks.interrupted?.follow?.confirmed === true, 15_000);

  // The daemon asks its question, the operator answers it, and the turn resumes.
  writeSessionState(sessionFile, {
    session_id: 'ses_mock_1',
    status: 'needs_input',
    execution_snapshot: { state: 'waiting' },
    summary: sessionSummary({ users: 1, replies: 0 }),
    pending_permission_request: {
      request_id: 'req-live-1',
      tool_name: 'system_ask_user',
      questions: [{ question: 'Pick one', options: ['alpha', 'beta'] }],
    },
  });
  await waitForCondition(() => readJournal(runDir).some((event) => event.to === 'needs_input'), 15_000);
  writeSessionState(sessionFile, {
    session_id: 'ses_mock_1',
    status: 'running',
    execution_snapshot: { state: 'running' },
    summary: sessionSummary({ users: 1, replies: 0 }),
  });
  await waitForCondition(() => readJsonFile(manifestPath).tasks.interrupted?.status === 'following', 15_000);

  // Then the turn is interrupted: the session is idle, and it never answered.
  writeSessionState(sessionFile, {
    session_id: 'ses_mock_1',
    status: 'idle',
    execution_snapshot: { state: 'idle' },
    summary: sessionSummary({ users: 1, replies: 0 }),
  });

  const finished = await waitForCondition(() => {
    const state = readJsonFile(manifestPath).tasks.interrupted;
    return TERMINAL_STATUSES.has(state?.status) ? state : null;
  }, 15_000);
  assert.equal(finished.status, 'failed');
  assert.equal(finished.cause, 'turn_interrupted');
  assert.equal(finished.resultSource, 'daemon_session');
  assert.match(finished.error, /without a final assistant reply/);
  // The evidence is recorded, so a coordinator can see why this is not a success.
  assert.equal(finished.follow.evidence.reason, 'no_final_reply');
  assert.equal(finished.follow.evidence.finalAnswers, 0);
  assert.equal(finished.follow.evidence.userMessages, 1);
  const failedEvent = readJournal(runDir).find((event) => event.to === 'failed');
  assert.equal(failedEvent.cause, 'turn_interrupted');
  assert.equal(isActionableEvent(failedEvent), true, 'an interrupted turn needs a coordinator decision');

  // ... and the brief line never claims a completion next to it.
  const brief = runNode(SUPERVISOR, ['status', '--run', runDir, '--brief'], env);
  assert.match(brief, /interrupted  failed/);
  assert.match(brief, /result failed/);
  assert.match(brief, /result-source daemon_session/);
  assert.equal(/completed/.test(brief), false);
  runNode(SUPERVISOR, ['close', '--run', runDir, '--wait'], env);
});

test('the brief never prints a worker artifact next to a daemon-session verdict', async () => {
  const root = realpathSync(mkdtempSync(join(tmpdir(), 'delegate-follow-verdict-test-')));
  const runDir = join(root, 'run');
  const env = followEnv(root);
  // The turn's answer is already durable when the follow starts (the race the
  // count rule exists for): the session reports one reply for one user turn, so
  // the follow window adds no new reply and the counts themselves must decide.
  writeSessionState(env.MOCK_SESSION_FILE, {
    session_id: 'ses_mock_1',
    status: 'running',
    execution_snapshot: { state: 'running' },
    summary: sessionSummary({ users: 1, replies: 1 }),
  });
  writeBrief(root, 'brief.md', 'brief');
  startFollowedRun(runDir, writeSpec(root, [sanadTask(root, 'verdict')], 'tasks-follow-verdict.json'), env);

  const manifestPath = join(runDir, 'manifest.json');
  await waitForCondition(() => readJsonFile(manifestPath).tasks.verdict?.follow?.confirmed === true, 15_000);
  // The turn finishes normally: a final answer for the one user turn.
  writeSessionState(env.MOCK_SESSION_FILE, {
    session_id: 'ses_mock_1',
    status: 'idle',
    execution_snapshot: { state: 'idle' },
    summary: sessionSummary({ users: 1, replies: 1 }),
  });
  const completed = await waitForCondition(() => {
    const state = readJsonFile(manifestPath).tasks.verdict;
    return TERMINAL_STATUSES.has(state?.status) ? state : null;
  }, 15_000);
  assert.equal(completed.status, 'completed');
  assert.equal(completed.resultSource, 'daemon_session');
  assert.equal(completed.follow.evidence.reason, 'final_reply_for_last_turn');
  // The daemon verdict is the task's visible result.
  assert.equal(completed.result.status, 'completed');
  assert.equal(completed.result.source, 'daemon_session');

  // A killed transport can write its own `interrupted` artifact after the follow
  // settled. It is triage evidence, never a second verdict on the status line.
  const lateArtifact = join(root, 'out-verdict', 'result.json');
  mkdirSync(dirname(lateArtifact), { recursive: true });
  writeFileSync(lateArtifact, JSON.stringify({
    status: 'interrupted',
    exit_code: 143,
    started_at: new Date(Date.now() - 120_000).toISOString(),
    ended_at: new Date().toISOString(),
    text: 'the transport was interrupted.',
  }), 'utf8');

  const brief = runNode(SUPERVISOR, ['status', '--run', runDir, '--brief'], env);
  assert.match(brief, /verdict  completed/);
  assert.match(brief, /result completed/);
  assert.match(brief, /result-source daemon_session/);
  assert.match(brief, /later-result interrupted/);
  // `later-result interrupted` is triage; a `result interrupted` field next to a
  // completed verdict is the defect.
  assert.equal(/\sresult interrupted/.test(brief), false, 'a completed verdict never prints result interrupted');
  const json = JSON.parse(runNode(SUPERVISOR, ['status', '--run', runDir, '--brief', '--json'], env));
  assert.equal(json.runs[0].tasks[0].resultStatus, 'completed');
  assert.equal(json.runs[0].tasks[0].laterResult?.status, 'interrupted');
  runNode(SUPERVISOR, ['close', '--run', runDir, '--wait'], env);
});

test('cancel signals the process group, so a wrapper cannot orphan its worker', async () => {
  const root = realpathSync(mkdtempSync(join(tmpdir(), 'delegate-group-cancel-test-')));
  const runDir = join(root, 'run');
  const command = writeFakeWrapperFixture(root);
  const env = {
    ...process.env,
    FAKE_WRAPPER_ROOT: root,
    FAKE_WRAPPER_MODE: 'live',
  };
  const specPath = writeSpec(root, [fakeWrapperTask(root, 'tree', command)], 'tasks-group-cancel.json');
  runNode(SUPERVISOR, [
    'start', '--spec', specPath, '--run-dir', runDir, '--max-concurrency', '1', '--verify-ms', '0',
    // A compressed grace window: the cancel SIGTERM is followed by the forced
    // group SIGKILL, and the test must not wait the production ten seconds.
    '--cancel-force-kill-ms', '400',
  ], env);

  const manifestPath = join(runDir, 'manifest.json');
  const running = await waitForCondition(() => {
    const state = readJsonFile(manifestPath).tasks.tree;
    return state?.status === 'running' && groupPids(root) ? state : null;
  }, 15_000);
  const pids = groupPids(root);
  assert.ok(Number.isInteger(pids.wrapper));
  assert.ok(Number.isInteger(pids.child));
  // The group id is recorded, and it is the leader the supervisor spawned.
  assert.equal(running.pgid, pids.wrapper);
  assert.equal(running.pid, pids.wrapper);
  // Both processes are in the same group: this is what a group signal owns.
  assert.deepEqual(groupMembers(pids.wrapper).map((member) => member.pid).sort(), [pids.wrapper, pids.child].sort());

  const cancelled = JSON.parse(runNode(SUPERVISOR, ['cancel', '--run', runDir, '--task', 'tree', '--json'], env));
  assert.equal(cancelled.signalled, 'SIGTERM');
  assert.equal(cancelled.group, true, 'the cancel must name the group, not the wrapper');
  assert.equal(cancelled.pgid, pids.wrapper);

  // The wrapper forwards the signal and exits; the grandchild ignores it, so only
  // the forced group kill can end the tree. No member may survive the cancel.
  await waitForCondition(() => readJsonFile(manifestPath).tasks.tree?.status === 'cancelled', 15_000);
  const gone = await waitForCondition(() => (groupMembers(pids.wrapper).length === 0 ? true : null), 10_000);
  assert.equal(gone, true, 'a cancelled task leaves no surviving grandchild');
  assert.equal(processIsAlive(pids.child), false);
  assert.equal(processIsAlive(pids.wrapper), false);

  // The surviving tree was recorded at exit, and the cancellation is journaled as
  // a group operation.
  const settled = readJsonFile(manifestPath).tasks.tree;
  assert.equal(settled.cause, 'cancelled');
  assert.equal(settled.groupSurvivors.pgid, pids.wrapper);
  // One verdict on the status line: the operator's, with the signalled child's
  // own artifact kept as triage.
  assert.equal(settled.result.status, 'cancelled');
  const cancelBrief = runNode(SUPERVISOR, ['status', '--run', runDir, '--brief'], env);
  assert.match(cancelBrief, /tree  cancelled/);
  assert.match(cancelBrief, /result cancelled/);
  assert.equal(/\sresult interrupted/.test(cancelBrief), false);
  const cancelNotice = readJournal(runDir).find((event) => event.kind === 'cancel_requested');
  assert.equal(cancelNotice.group, true);
  assert.equal(cancelNotice.pgid, pids.wrapper);
  runNode(SUPERVISOR, ['close', '--run', runDir, '--wait'], env);
});

test('a follow after exit is not claimed while a group member is still alive', async () => {
  const root = realpathSync(mkdtempSync(join(tmpdir(), 'delegate-group-follow-test-')));
  const runDir = join(root, 'run');
  const command = writeFakeWrapperFixture(root);
  const env = {
    ...process.env,
    FAKE_WRAPPER_ROOT: root,
    FAKE_WRAPPER_MODE: 'orphan',
    MOCK_SESSION_FILE: join(root, 'session.json'),
    MOCK_SESSION: 'ses_mock_1',
  };
  // The daemon still owns the turn the orphaned grandchild is driving.
  writeSessionState(env.MOCK_SESSION_FILE, {
    session_id: 'ses_mock_1',
    status: 'running',
    execution_snapshot: { state: 'running' },
    summary: sessionSummary({ users: 1, replies: 0 }),
  });
  const specPath = writeSpec(root, [fakeWrapperTask(root, 'orphan', command)], 'tasks-group-follow.json');
  startFollowedRun(runDir, specPath, env);

  const manifestPath = join(runDir, 'manifest.json');
  const following = await waitForCondition(() => {
    const state = readJsonFile(manifestPath).tasks.orphan;
    return state?.follow?.confirmed === true ? state : null;
  }, 15_000);
  const pids = groupPids(root);
  assert.ok(processIsAlive(pids.child), 'the grandchild survives the wrapper, as fvm did');

  // The exit is reported for what it is: a transport died while part of its tree
  // is still alive. It is never described as a worker that exited and left a turn
  // in flight.
  const groupNotice = readJournal(runDir).find((event) => event.kind === 'worker_group_alive');
  assert.ok(groupNotice, 'a surviving group is reported');
  assert.equal(groupNotice.pgid, pids.wrapper);
  assert.equal(groupNotice.exitCode, 1);
  assert.equal(isActionableEvent(groupNotice), true, 'a surviving group needs a coordinator decision');
  assert.equal(following.follow.workerExit.groupAlive, true);
  assert.equal(following.follow.workerExit.groupSurvivors.pgid, pids.wrapper);
  const followingEvent = readJournal(runDir).find((event) => event.to === 'following');
  assert.equal(followingEvent.reason, 'worker_exited_group_alive');
  assert.notEqual(followingEvent.reason, 'worker_exited_turn_in_flight');
  assert.equal(following.status, 'following');

  // A group member that outlives its supervisor is exactly what the ownership-
  // proven sweep has to be able to clean up.
  const dryRun = sweepOrphanedFixtures({ root: tmpdir(), prefix: basename(root), dryRun: true });
  assert.equal(dryRun.reaped.some((entry) => entry.group === true && entry.pid === pids.wrapper), true);

  // The operator signals the group; the turn then finishes on the daemon. Every
  // member is proven to belong to this fixture before anything is signalled.
  const members = groupMembers(pids.wrapper);
  assert.ok(members.length >= 1);
  assert.ok(members.every((member) => member.command.includes(root)), 'every group member names this fixture');
  process.kill(-pids.wrapper, 'SIGKILL');
  await waitForCondition(() => groupMembers(pids.wrapper).length === 0, 10_000);
  writeSessionState(env.MOCK_SESSION_FILE, {
    session_id: 'ses_mock_1',
    status: 'idle',
    execution_snapshot: { state: 'idle' },
    summary: sessionSummary({ users: 1, replies: 1 }),
  });
  const finished = await waitForCondition(() => {
    const state = readJsonFile(manifestPath).tasks.orphan;
    return TERMINAL_STATUSES.has(state?.status) ? state : null;
  }, 15_000);
  assert.equal(finished.status, 'completed');
  // The reply appeared inside the follow window, so the durable counts prove the
  // turn finished after the wrapper died.
  assert.equal(finished.follow.evidence.finished, true);
  assert.equal(finished.follow.evidence.finalAnswers, 1);
  runNode(SUPERVISOR, ['close', '--run', runDir, '--wait'], env);
});

// A process group id is reusable once its last member exits. The attempt that
// recorded a group owns it only while a member can still be traced to that
// attempt's start time, so a finished task with a live owned group refuses the
// next round instead of starting a second attempt beside it.
test('continue is refused while the finished attempt still owns a verifiable group member', async () => {
  const root = realpathSync(mkdtempSync(join(tmpdir(), 'delegate-attempt-group-test-')));
  const runDir = join(root, 'run');
  const command = writeFakeWrapperFixture(root);
  const env = { ...process.env, FAKE_WRAPPER_ROOT: root, FAKE_WRAPPER_MODE: 'orphan' };
  const manifestPath = join(runDir, 'manifest.json');
  try {
    const specPath = writeSpec(root, [fakeWrapperTask(root, 'tree', command)], 'tasks-attempt-group.json');
    runNode(SUPERVISOR, [
      'start', '--spec', specPath, '--run-dir', runDir, '--max-concurrency', '1', '--verify-ms', '0',
      '--cancel-force-kill-ms', '2000',
    ], env);
    await waitForCondition(() => {
      const state = readJsonFile(manifestPath).tasks.tree;
      return state?.status === 'running' && groupPids(root) ? state : null;
    }, 15_000);
    const pids = groupPids(root);

    runNode(SUPERVISOR, ['cancel', '--run', runDir, '--task', 'tree', '--json'], env);
    const settled = await waitForCondition(() => {
      const state = readJsonFile(manifestPath).tasks.tree;
      return TERMINAL_STATUSES.has(state?.status) ? state : null;
    }, 15_000);
    assert.equal(settled.status, 'cancelled');
    assert.ok(processIsAlive(pids.child), 'the wrapper exited, its child is still alive');

    const delta = writeBrief(root, 'delta-group.md', 'Delta: a new round.');
    const refusal = runNodeThrows(SUPERVISOR, [
      'continue', '--run', runDir, '--task', 'tree', '--brief-file', delta,
    ], env);
    assert.match(refusal, /live process group/);
    assert.match(refusal, new RegExp(String(pids.wrapper)));
    assert.equal(readJsonFile(manifestPath).tasks.tree.attempt, 1, 'no second attempt started');
  } finally {
    // Ownership is proven from every member's command line before signalling.
    const pids = groupPids(root);
    if (pids) {
      assert.ok(groupMembers(pids.wrapper).every((member) => member.command.includes(root)));
      try { process.kill(-pids.wrapper, 'SIGKILL'); } catch {}
    }
    try { runNode(SUPERVISOR, ['close', '--run', runDir, '--abort-queued', '--wait'], env); } catch {}
  }
});

// The forced-kill timer belongs to the attempt that armed it. A timer left
// behind by a finished attempt must never read the task's current group and
// SIGKILL the attempt the operator continued into.
test('the forced-kill timer of an old attempt never signals the next attempt', async () => {
  const root = realpathSync(mkdtempSync(join(tmpdir(), 'delegate-attempt-group-test-')));
  const runDir = join(root, 'run');
  const command = writeFakeWrapperFixture(root);
  const env = {
    ...process.env,
    FAKE_WRAPPER_ROOT: root,
    FAKE_WRAPPER_MODE: 'orphan',
    // No session to follow: the attempt settles with its process group.
    FAKE_WRAPPER_NO_SESSION: '1',
    // The wrapper waits for the cancel, its child outlives it, then leaves on
    // its own: the group is gone while the escalation armed for it still waits.
    FAKE_WRAPPER_HOLD: '1',
    FAKE_WRAPPER_CHILD_EXIT_MS: '300',
  };
  const manifestPath = join(runDir, 'manifest.json');
  try {
    const specPath = writeSpec(root, [fakeWrapperTask(root, 'tree', command)], 'tasks-attempt-timer.json');
    runNode(SUPERVISOR, [
      'start', '--spec', specPath, '--run-dir', runDir, '--max-concurrency', '1', '--verify-ms', '0',
      '--cancel-force-kill-ms', '3000',
    ], env);
    // The wrapper exits on the cancel while its child survives it, which arms
    // the group escalation for the group attempt 1 recorded.
    const oldPids = await waitForCondition(() => groupPids(root), 15_000, 'the first attempt group');
    runNode(SUPERVISOR, ['cancel', '--run', runDir, '--task', 'tree', '--json'], env);
    await waitForCondition(
      () => TERMINAL_STATUSES.has(readJsonFile(manifestPath).tasks.tree?.status),
      15_000,
      'the cancelled first attempt',
    );
    await waitForCondition(() => groupMembers(oldPids.wrapper).length === 0, 10_000, 'the old group exit');

    // The new attempt stays alive when the old timer comes due.
    const delta = writeBrief(root, 'delta-live.md', 'live');
    runNode(SUPERVISOR, [
      'continue', '--run', runDir, '--task', 'tree', '--brief-file', delta, '--json', '--verify-sec', '5',
    ], env);
    const nextPids = await waitForCondition(() => {
      const pids = groupPids(root);
      return pids && pids.wrapper !== oldPids.wrapper ? pids : null;
    }, 15_000, 'the new attempt group');
    // Long enough that the escalation armed for attempt 1 (3s grace, plus its
    // verify delay) is due and has run.
    await new Promise((resolvePromise) => setTimeout(resolvePromise, 5000));

    const state = readJsonFile(manifestPath).tasks.tree;
    assert.equal(state.status, 'running', 'the old attempt timer never signals the new attempt');
    assert.equal(state.attempt, 2);
    assert.ok(processIsAlive(nextPids.wrapper), 'the new wrapper survives');
    assert.ok(processIsAlive(nextPids.child), 'the new child survives');
  } finally {
    const pids = groupPids(root);
    if (pids) {
      assert.ok(groupMembers(pids.wrapper).every((member) => member.command.includes(root)));
      try { process.kill(-pids.wrapper, 'SIGKILL'); } catch {}
    }
    try { runNode(SUPERVISOR, ['close', '--run', runDir, '--abort-queued', '--wait'], env); } catch {}
  }
});

test('an interrupted transport is followed while the daemon still holds its turn', async () => {
  // The live-check shape: SIGTERM ends the transport, which writes its own
  // `interrupted` artifact, while the daemon still holds the turn and the pending
  // question. Treating that exit as final is the same defect as settling a failed
  // transport — the question would be answered into a session nobody watches.
  const root = realpathSync(mkdtempSync(join(tmpdir(), 'delegate-follow-interrupted-exit-test-')));
  const runDir = join(root, 'run');
  const env = followEnv(root, {
    MOCK_RUN_EARLY_STATUS: 'interrupted',
    MOCK_RUN_EARLY_CAUSE: 'interrupted',
  });
  const sessionFile = env.MOCK_SESSION_FILE;
  writeSessionState(sessionFile, {
    session_id: 'ses_mock_1',
    status: 'needs_input',
    execution_snapshot: { state: 'waiting' },
    summary: sessionSummary({ users: 1, replies: 0 }),
    pending_permission_request: {
      request_id: 'req-after-signal',
      tool_name: 'system_ask_user',
      questions: [{ question: 'Which option?', options: ['alpha', 'beta'] }],
    },
  });
  writeBrief(root, 'brief.md', 'brief');
  startFollowedRun(runDir, writeSpec(root, [sanadTask(root, 'signalled')], 'tasks-signalled.json'), env);

  const manifestPath = join(runDir, 'manifest.json');
  const following = await waitForCondition(() => {
    const state = readJsonFile(manifestPath).tasks.signalled;
    // The poll writes its transitions before the backoff fields, so waiting for
    // `nextPollAt` means the poll finished and the status below is final.
    return state?.follow?.confirmed === true && state.follow.nextPollAt ? state : null;
  }, 15_000);
  assert.equal(following.status, 'needs_input', 'the pending question survived the signal');
  assert.equal(following.follow.workerExit.status, 'interrupted');
  assert.equal(following.follow.reason, 'worker_exited_turn_in_flight');
  assert.equal(readJournal(runDir).some((event) => event.to === 'interrupted'), false);

  // The operator answers, the daemon resumes, and the durable reply decides.
  writeSessionState(sessionFile, {
    session_id: 'ses_mock_1',
    status: 'running',
    execution_snapshot: { state: 'running' },
    summary: sessionSummary({ users: 1, replies: 0 }),
  });
  await waitForCondition(() => readJsonFile(manifestPath).tasks.signalled?.status === 'following', 15_000);
  writeSessionState(sessionFile, {
    session_id: 'ses_mock_1',
    status: 'idle',
    execution_snapshot: { state: 'idle' },
    summary: sessionSummary({ users: 1, replies: 1 }),
  });
  const finished = await waitForCondition(() => {
    const state = readJsonFile(manifestPath).tasks.signalled;
    return TERMINAL_STATUSES.has(state?.status) ? state : null;
  }, 15_000);
  assert.equal(finished.status, 'completed');
  assert.equal(finished.resultSource, 'daemon_session');
  assert.equal(finished.follow.evidence.finalAnswers, 1);
  runNode(SUPERVISOR, ['close', '--run', runDir, '--wait'], env);
});

test('a held task is already settled, so a take-over does not wait out the verify window', async () => {
  const runDir = mkdtempSync(join(tmpdir(), 'delegate-observe-held-'));
  writeFileSync(join(runDir, 'manifest.json'), JSON.stringify({
    version: 'delegate-supervisor.v1',
    supervisorPid: 999_999,
    status: 'running',
    tasks: { held: { id: 'held', status: 'held' } },
  }));

  const result = await observeLaunch(runDir, ['held'], { verifyMs: 500 });

  assert.equal(result.timedOut, false, 'a held task never waits for a launch that cannot happen');
  assert.equal(result.observed[0].status, 'held');
});
