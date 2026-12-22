// Incident regression suite: one named scenario per past supervisor incident.
//
// The rest of this directory tests mechanisms — `following` works, `retrying`
// works, `follow_lost` works — and passed while a live coordinator round failed
// on 2026-11-09. A mechanism suite cannot prove the composition that actually
// broke, so every scenario here is named after the incident that produced it and
// states the user-visible promise it protects:
//
//   2026-11-09/outage-block-alerts            a stopped turn wakes the watcher
//   2026-11-09/daemon-restart-survives-follow  a restart is not a lost session
//   2026-11-09/restart-window-expires          an endless outage still alerts
//   2026-11-09/follow-lost-wakes-a-watcher     a lost follow is actionable
//   2026-10-23/gone-vs-unreachable             the two failure classes differ
//   2026-11-08/scheduled-retry-not-a-stall     a served wait is not silence
//   2026-11-09/continue-session-pin            --new-session keeps its pin
//   2026-11-09/stale-supervisor-code           merged but not deployed is visible
//   2026-11-09/watcher-keeps-consuming         alerts after the first batch arrive
//   2026-11-09/block-reaches-the-journal-early  a block is recorded when it happens
//   2026-11-09/blocked-artifact-is-followed     a parked artifact is not a dead end
//   2026-12-15/provider-rejection-with-final-reply  a rejected turn that replied completes
//   2026-12-15/provider-rejection-without-reply     a rejected turn with no reply still fails
//   2026-12-18/continue-keeps-session-route        a pinned continue keeps the session route
//   2026-12-18/route-changes-reach-the-watcher     a failover emits route_changed with both routes
//   2026-12-22/handover-reattaches                 a new supervisor settles the turn once
//   2026-12-22/handover-unconfirmed                an ended session is read from its counts
//   2026-12-22/card-253-last-attempt               a last-cycle event is a success
//   2026-12-22/card-280-reused-pid                 a reused pid never blocks a new round
//
// Modules introduced by these fixes are imported dynamically inside the scenario
// that needs them, so running this file against older scripts yields a failing
// scenario per missing behaviour instead of one load error for the whole suite.

import assert from 'node:assert/strict';
import { execFileSync, spawn, spawnSync } from 'node:child_process';
import { appendFileSync, chmodSync, existsSync, mkdirSync, mkdtempSync, readFileSync, realpathSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join, resolve } from 'node:path';
import test, { beforeEach } from 'node:test';
import { fileURLToPath } from 'node:url';

// The only sanctioned way for a test to signal a process. Selected by a fixture
// pid, never by a name or a pattern.
import { sweepOrphanedFixtures } from './process_guard.mjs';

const HERE = dirname(fileURLToPath(import.meta.url));
const SKILL = resolve(HERE, '..');
const SUPERVISOR = join(SKILL, 'scripts', 'supervisor.mjs');
// Supervisor seat state lives under the user config directory; this file owns a
// throwaway one so parallel test files and a real local supervisor never share a
// seat record.
process.env.XDG_CONFIG_HOME = mkdtempSync(join(tmpdir(), 'delegate-config-incident-test-'));
// A fresh config root per scenario keeps a supervisor one scenario left alive
// from holding the single-instance seat against the next.
beforeEach(() => {
  process.env.XDG_CONFIG_HOME = mkdtempSync(join(tmpdir(), 'delegate-config-incident-test-'));
});

const { isActionableEvent, TERMINAL_STATUSES } = await import(join(SKILL, 'scripts', 'supervisor-events.mjs'));

// ---------------------------------------------------------------------------
// Bounded teardown
//
// A supervisor worker is detached on purpose, so a failing scenario can leave it
// behind. The sweep proves ownership from the command line and the fixture
// directory name before anything is signalled.
// ---------------------------------------------------------------------------
test.after(() => {
  // Only this file's fixtures. A sweep that names a family this file does not
  // create can signal a live fixture of a test file that is still running, which
  // `node --test test/*_test.mjs` does concurrently (2026-11-10).
  const { reaped } = sweepOrphanedFixtures({ root: tmpdir(), prefixes: ['delegate-incident-'] });
  if (reaped.length > 0) {
    const detail = reaped.map((entry) => `${entry.pid}@${dirname(entry.needle)}`).join(', ');
    process.stderr.write(`[teardown] reaped ${reaped.length} leftover supervisor process(es): ${detail}\n`);
  }
});

function sleep(ms) {
  return new Promise((resolvePromise) => setTimeout(resolvePromise, ms));
}

async function waitForCondition(predicate, timeoutMs = 20_000, label = 'condition') {
  const deadline = Date.now() + timeoutMs;
  while (Date.now() < deadline) {
    const value = predicate();
    if (value) return value;
    await sleep(40);
  }
  throw new Error(`timed out after ${timeoutMs}ms waiting for ${label}`);
}

function runNode(script, args, env = process.env) {
  return execFileSync(process.execPath, [script, ...args], { env, encoding: 'utf8' });
}

function runNodeThrows(script, args, env = process.env) {
  try {
    runNode(script, args, env);
  } catch (error) {
    return `${error.stdout ?? ''}${error.stderr ?? ''}`;
  }
  throw new Error('expected command to fail');
}

function readJsonFile(path) {
  return JSON.parse(readFileSync(path, 'utf8'));
}

// Signal 0 asks the kernel whether a pid exists; nothing is delivered.
function processIsAlive(pid) {
  if (!Number.isInteger(pid) || pid <= 0) return false;
  try {
    process.kill(pid, 0);
    return true;
  } catch {
    return false;
  }
}

function readJournal(runDir) {
  const path = join(runDir, 'events.jsonl');
  if (!existsSync(path)) return [];
  return readFileSync(path, 'utf8')
    .split(/\r?\n/)
    .filter(Boolean)
    .map((line) => JSON.parse(line));
}

function writeBrief(root, name, content) {
  const path = join(root, name);
  writeFileSync(path, content, 'utf8');
  return path;
}

function writeSpec(root, tasks, name = 'tasks.json') {
  const path = join(root, name);
  writeFileSync(path, JSON.stringify({ tasks }), 'utf8');
  return path;
}

function writeSessionState(path, state) {
  writeFileSync(path, JSON.stringify(state), 'utf8');
}

// ---------------------------------------------------------------------------
// The fixture implementer
//
// One `sanad` stand-in that answers the two calls the supervisor makes into a
// session (`show`, `stop`) and the one call it makes to run a turn (`run`). The
// session file is the whole daemon: a test rewrites it to move the durable turn
// through a restart, a recovery, or a completion, and `__unreadable` selects the
// CLI's two failure shapes:
//
// - `__unreadable: true`      the daemon says it does not know the session
//                             (`session_not_found`, exit 1, JSON payload);
// - `__unreadable: 'transient'` the daemon cannot be reached at all (a restart).
//
// Nothing here can fail a specific number of times: the test owns the timing, so
// a scenario states "the daemon is down, then it is back" explicitly instead of
// hiding it in a counter.
// ---------------------------------------------------------------------------
function writeFixtureImplementer(root) {
  const scriptPath = join(root, 'fixture_sanad.mjs');
  writeFileSync(scriptPath, `
    import {appendFileSync, mkdirSync, readFileSync, writeFileSync} from 'node:fs';
    import {join} from 'node:path';

    const args = process.argv.slice(2);
    // sanad run answers SIGTERM with a daemon stop request. With this opt-in the
    // fixture records it instead of stopping anything, so a test can prove which
    // signal a handover sent: SIGKILL runs no handler and records nothing.
    if (process.env.MOCK_SIGTERM_LOG === '1') {
      process.on('SIGTERM', () => { record({kind: 'sigterm'}); process.exit(143); });
    }
    if (args[0] === '--version') {
      process.stdout.write('Sanad Agent\\nVersion: 1.0.0\\nCommit: 0123456789abcdef0123456789abcdef01234567\\n');
      process.exit(0);
    }
    const sessionFile = process.env.MOCK_SESSION_FILE;
    const log = process.env.MOCK_LOG;
    const record = (entry) => {
      if (log) appendFileSync(log, JSON.stringify({...entry, time: Date.now()}) + '\\n');
    };
    const readFlag = (flag) => {
      const index = args.indexOf(flag);
      return index === -1 ? null : args[index + 1];
    };

    if (args[0] === 'session' && args[1] === 'show') {
      record({kind: 'show', session: args[2], home: readFlag('--home')});
      let body = null;
      try { body = JSON.parse(readFileSync(sessionFile, 'utf8')); } catch {}
      if (!body || body.__unreadable) {
        const transient = body && body.__unreadable === 'transient';
        const sessionId = (body && body.session_id) || 'ses_mock_1';
        const error = transient
          ? 'SocketException: Connection refused (OS Error: Connection refused, errno = 61)'
          : 'Session ' + sessionId + ' was not found on this daemon.';
        process.stderr.write('Error: ' + (transient ? 'Failed to show session: ' : '') + error);
        process.stdout.write(JSON.stringify(transient
          ? {exit_code: 1, error}
          : {exit_code: 1, error_code: 'session_not_found', session_id: sessionId, error}));
        process.exit(1);
      }
      process.stdout.write(JSON.stringify(body));
      process.exit(Number(body.__exit || 0));
    }
    if (args[0] === 'session' && (args[1] === 'stop' || args[1] === 'retry')) {
      record({kind: args[1]});
      process.exit(0);
    }

    // One turn. The default shape is the 2026-11-09 outage: the provider fails,
    // the daemon schedules a retry, the budget is spent, and the transport exits
    // 1 with cause blocked while the daemon still owns the turn.
    const outDir = readFlag('--out-dir');
    const briefFile = readFlag('--brief-file');
    const pinned = readFlag('--session');
    const priorRuns = (() => {
      if (!log) return 0;
      try {
        return readFileSync(log, 'utf8').split(String.fromCharCode(10)).filter(Boolean)
          .map((line) => JSON.parse(line)).filter((entry) => entry.kind === 'run').length;
      } catch { return 0; }
    })();
    const briefText = briefFile ? readFileSync(briefFile, 'utf8').trim() : '';
    // Each attempt can report a different provider/model in its result artifact.
    // The sequence is per attempt so a test can prove the supervisor names a
    // route switch that happened between two same-session turns.
    const routeSequence = (process.env.MOCK_ROUTE_SEQUENCE || '')
      .split(',').map((entry) => entry.trim()).filter(Boolean)
      .map((entry) => {
        const parts = entry.split('|').map((part) => part.trim());
        return {model: parts[0], adapter: parts[1], instance: parts[2]};
      });
    const mockRoute = routeSequence.length
      ? routeSequence[Math.min(priorRuns, routeSequence.length - 1)]
      : null;
    const routeFields = mockRoute
      ? {provider: mockRoute.adapter, provider_instance_id: mockRoute.instance, model: mockRoute.model}
      : {};
    const exit78Prefix = 'exit78x';
    const exit78Count = briefText.startsWith(exit78Prefix)
      && /^[0-9]+$/.test(briefText.slice(exit78Prefix.length))
      ? briefText.slice(exit78Prefix.length)
      : null;
    const exit78Directive = exit78Count ? [briefText, exit78Count] : null;
    const prior78 = exit78Directive ? (() => {
      if (!log) return 0;
      try {
        return readFileSync(log, 'utf8').split(String.fromCharCode(10)).filter(Boolean)
          .map((line) => JSON.parse(line))
          .filter((entry) => entry.kind === 'run' && entry.exit78 === true && entry.brief === briefText).length;
      } catch { return 0; }
    })() : 0;
    const exit78Now = Boolean(exit78Directive && prior78 < Number(exit78Directive[1]));
    const sessionId = pinned || 'ses_mock_' + (priorRuns + 1);
    record({
      kind: 'run',
      session: sessionId,
      pinned,
      brief: briefText,
      argv: args,
      ...(exit78Directive ? {exit78: exit78Now} : {}),
    });
    mkdirSync(outDir, {recursive: true});
    const startedAt = new Date(Date.now() - 1000).toISOString();
    const emit = (entry) => appendFileSync(
      join(outDir, 'events.jsonl'),
      JSON.stringify({timestamp: new Date().toISOString(), ...entry}) + String.fromCharCode(10),
    );
    emit({type: 'running', session_id: sessionId});
    // A transport that stays alive with a daemon-owned turn: the supervisor can
    // be handed over while this process is still the only thing attached to it.
    if (briefText === 'hold') {
      await new Promise((resolveHold) => setTimeout(resolveHold, Number(process.env.MOCK_HOLD_MS || 0)));
    }
    if (exit78Now) process.exit(78);
    if (process.env.MOCK_RUN_RESULT === 'completed') {      writeFileSync(join(outDir, 'result.json'), JSON.stringify({
        status: 'completed',
        exit_code: 0,
        session_id: sessionId,
        ...routeFields,
        started_at: startedAt,
        ended_at: new Date().toISOString(),
        text: 'done',
      }));
      emit({type: 'completed', session_id: sessionId});
      process.exit(0);
    }
    if (process.env.MOCK_RUN_RESULT === 'blocked-artifact') {
      // A transport killed between the parked record and its terminal write: the
      // artifact is blocked, which the daemon still owns. The supervisor must
      // follow it instead of leaving a non-terminal task with no process.
      emit({type: 'blocked', session_id: sessionId, data: {cause: 'network_error'}});
      writeFileSync(join(outDir, 'result.json'), JSON.stringify({
        status: 'blocked',
        exit_code: 1,
        cause: 'network_error',
        session_id: sessionId,
        started_at: startedAt,
        ended_at: new Date().toISOString(),
        text: '',
        error: 'blocked: the provider is unreachable',
      }));
      process.exit(1);
    }
    emit({type: 'retrying', session_id: sessionId, data: {cause: 'network_error'}});
    if (process.env.MOCK_BLOCK_NOTICE === '1') {
      // What sanad run publishes when the daemon states it will not continue,
      // emitted while the transport is still attached. The hold is what lets a
      // test prove the supervisor journaled the block before the exit instead of
      // inferring it from a follow probe afterwards.
      emit({type: 'blocked', session_id: sessionId, data: {
        status: 'blocked',
        code: 'network_error',
        cause: 'network_error',
        message: 'Automatic retry gave up after 2 attempts',
        session_id: sessionId,
        retry_after_ms: 120000,
      }});
      await new Promise((resolveHold) => setTimeout(resolveHold, 1500));
    }
    writeFileSync(join(outDir, 'result.json'), JSON.stringify({
      status: 'failed',
      exit_code: 1,
      cause: 'blocked',
      session_id: sessionId,
      started_at: startedAt,
      ended_at: new Date().toISOString(),
      text: '',
      error: 'blocked: the provider is unreachable',
    }));
    emit({type: 'failed', session_id: sessionId, data: {cause: 'blocked'}});
    process.exit(1);
  `, 'utf8');

  const wrapperPath = join(root, process.platform === 'win32' ? 'sanad.cmd' : 'sanad');
  if (process.platform === 'win32') {
    writeFileSync(wrapperPath, `@echo off\r\n"${process.execPath}" "${scriptPath}" %*\r\n`, 'utf8');
  } else {
    writeFileSync(wrapperPath, `#!/bin/sh\nexec "${process.execPath}" "${scriptPath}" "$@"\n`, 'utf8');
    chmodSync(wrapperPath, 0o755);
  }
  return wrapperPath;
}

function incidentRoot(prefix) {
  return realpathSync(mkdtempSync(join(tmpdir(), prefix)));
}

function fixtureEnv(root, extra = {}) {
  const sessionFile = join(root, 'session.json');
  return {
    ...process.env,
    MOCK_SESSION_FILE: sessionFile,
    MOCK_LOG: join(root, 'mock.log'),
    ...extra,
  };
}

function outageTask(root, id, command, brief = 'brief') {
  return {
    id,
    implementer: 'sanad',
    workspace: root,
    command,
    args: [
      'run',
      '--brief-file', writeBrief(root, `brief-${id}.md`, brief),
      '--workspace', 'ws-brief',
      '--execution-root', root,
      '--out-dir', join(root, `out-${id}`),
      '--events',
    ],
  };
}

function startRun(runDir, specPath, env, extraArgs = []) {
  return JSON.parse(runNode(SUPERVISOR, [
    'start', '--spec', specPath, '--run-dir', runDir, '--max-concurrency', '1',
    '--verify-ms', '0', '--follow-poll-ms', '100', '--follow-poll-max-ms', '400', '--follow-probe-timeout-ms', '5000',
    ...extraArgs,
  ], env));
}

function closeRun(runDir, env) {
  try {
    runNode(SUPERVISOR, ['close', '--run', runDir, '--wait'], env);
  } catch {
    // A scenario that already settled a run may have nothing left to close.
  }
}

// ===========================================================================
// 2026-11-09 — provider outage (run13)
//
// Four tasks were stopped by a network outage. The daemon published `blocked`,
// and the supervisor had to turn that into a wake-up a coordinator reads. The
// promise: a stopped turn is an alerting transition, and its line names no file
// that does not exist.
// ===========================================================================
test('2026-11-09/outage-block-alerts: a stopped turn wakes the watcher with a usable line', async () => {
  const root = incidentRoot('delegate-incident-outage-');
  const runDir = join(root, 'run');
  const env = fixtureEnv(root);
  const command = writeFixtureImplementer(root);
  writeSessionState(env.MOCK_SESSION_FILE, {
    session_id: 'ses_mock_1',
    status: 'blocked',
    updated_at: new Date().toISOString(),
    execution_snapshot: { state: 'blocked', updated_at: new Date().toISOString(), cause: 'network_error' },
    summary: { message_count: 3, user_messages: 1, final_answers: 0, tool_calls: 1, tool_results: 1 },
  });
  const spec = writeSpec(root, [outageTask(root, 'stopped', command)]);

  startRun(runDir, spec, env);
  const blocked = await waitForCondition(
    () => readJournal(runDir).find((event) => event.to === 'blocked'),
    20_000,
    'a blocked transition',
  );
  assert.equal(blocked.cause, 'network_error');
  assert.equal(isActionableEvent(blocked), true, 'a stopped turn is a coordinator decision');
  // It is not a stall: the daemon stated the reason, and a stall notice would be
  // a different (false) claim about the same task.
  assert.equal(readJournal(runDir).some((event) => event.kind === 'progress_stall'), false);

  // The wake-up a coordinator actually reads. Before the fix this printed
  // `result-file undefined`, because a followed verdict has no artifact path.
  const cursor = join(root, 'cursor.json');
  const printed = runNode(SUPERVISOR, ['watch', '--run', runDir, '--cursor', cursor, '--once'], env);
  assert.match(printed, /stopped\s+following -> blocked/);
  assert.equal(printed.includes('undefined'), false, 'no line may name an artifact that does not exist');
  // The turn is still the daemon's, so ending it is a coordinator action: cancel
  // stops the session (the fixture answers `session stop`), which settles the task
  // and keeps the teardown bounded instead of waiting out the follow window.
  runNode(SUPERVISOR, ['cancel', '--run', runDir, '--task', 'stopped', '--json'], env);
  await waitForCondition(
    () => TERMINAL_STATUSES.has(readJsonFile(join(runDir, 'manifest.json')).tasks.stopped?.status),
    20_000,
    'the cancelled task',
  );
  closeRun(runDir, env);
});

// ===========================================================================
// 2026-11-09 — the daemon restart that ended four follows
//
// While the owner restarted the primary daemon, `sanad session show` failed for
// every followed task. Three failures ended the follow for good, although the
// sessions were alive and `resuming` minutes later. The promise: a transport
// outage is survived, and the same follow resumes the same session.
// ===========================================================================
test('2026-11-09/daemon-restart-survives-follow: an unreachable daemon never ends a live follow', async () => {
  const root = incidentRoot('delegate-incident-restart-');
  const runDir = join(root, 'run');
  const env = fixtureEnv(root);
  const command = writeFixtureImplementer(root);
  writeSessionState(env.MOCK_SESSION_FILE, {
    session_id: 'ses_mock_1',
    status: 'running',
    execution_snapshot: { state: 'running', updated_at: new Date().toISOString() },
    summary: { message_count: 3, user_messages: 1, final_answers: 0, tool_calls: 1, tool_results: 1 },
  });
  const spec = writeSpec(root, [outageTask(root, 'followed', command)]);
  const started = startRun(runDir, spec, env, [
    '--follow-lost-polls', '2',
    '--follow-unreadable-grace-ms', '60000',
  ]);
  // The restart window travels with the run and is reported by the handshake.
  assert.equal(started.follow.unreadableGraceMs, 60_000);

  const manifestPath = join(runDir, 'manifest.json');
  await waitForCondition(
    () => readJsonFile(manifestPath).tasks.followed?.follow?.confirmed === true,
    20_000,
    'the follow to be confirmed',
  );

  // The daemon goes away: the CLI answers a transport failure, not "not found".
  writeSessionState(env.MOCK_SESSION_FILE, { __unreadable: 'transient', session_id: 'ses_mock_1' });
  const firstFailure = await waitForCondition(
    () => readJsonFile(manifestPath).tasks.followed?.follow?.firstFailureAt,
    20_000,
    'the first unreadable read',
  );
  assert.ok(firstFailure);
  // More failed reads than the poll floor: three is already past `lostAfterPolls`.
  await waitForCondition(
    () => readJsonFile(manifestPath).tasks.followed?.follow?.unreadablePolls >= 3,
    20_000,
    'three unreadable reads',
  );
  const degraded = readJsonFile(manifestPath).tasks.followed;
  assert.notEqual(degraded.status, 'follow_lost', 'a restart must not end the follow');
  assert.equal(degraded.follow.active, true);
  // The degradation is journaled once, and it is not a wake-up: the task is alive.
  const notices = readJournal(runDir).filter((event) => event.kind === 'follow_unreadable');
  assert.equal(notices.length, 1, 'one record per outage, not one per poll');
  assert.equal(isActionableEvent(notices[0]), false);
  assert.equal(notices[0].failures, 1);

  // The daemon comes back. The same follow picks it up: no re-follow command, no
  // new attempt, and the outage window is cleared.
  writeSessionState(env.MOCK_SESSION_FILE, {
    session_id: 'ses_mock_1',
    status: 'resuming',
    execution_snapshot: { state: 'resuming', updated_at: new Date().toISOString() },
    summary: { message_count: 3, user_messages: 1, final_answers: 0, tool_calls: 1, tool_results: 1 },
  });
  const recovered = await waitForCondition(() => {
    const task = readJsonFile(manifestPath).tasks.followed;
    return task?.follow?.unreadablePolls === 0 ? task : null;
  }, 20_000, 'the follow to recover');
  assert.equal(recovered.follow.firstFailureAt, null);
  assert.equal(recovered.follow.degradedAt, null);
  assert.equal(readJsonFile(manifestPath).tasks.followed.attempt, 1);

  // And the turn's real outcome still settles the task from the durable session.
  writeSessionState(env.MOCK_SESSION_FILE, {
    session_id: 'ses_mock_1',
    status: 'idle',
    execution_snapshot: { state: 'idle', updated_at: new Date().toISOString() },
    summary: { message_count: 4, user_messages: 1, final_answers: 1, tool_calls: 1, tool_results: 1 },
  });
  const settled = await waitForCondition(() => {
    const task = readJsonFile(manifestPath).tasks.followed;
    return TERMINAL_STATUSES.has(task?.status) ? task : null;
  }, 20_000, 'the durable outcome');
  assert.equal(settled.status, 'completed');
  assert.equal(settled.result.source, 'daemon_session');
  closeRun(runDir, env);
});

// ===========================================================================
// 2026-11-09 — an outage that never ends
//
// Patience is bounded. When the window expires the task must end in a state a
// coordinator can act on, with the reason the wait failed, and the wait itself
// must be described instead of the old "session show exited 1".
// ===========================================================================
test('2026-11-09/restart-window-expires: an endless outage still alerts, with a cause worth reading', async () => {
  const root = incidentRoot('delegate-incident-window-');
  const runDir = join(root, 'run');
  const env = fixtureEnv(root);
  const command = writeFixtureImplementer(root);
  writeSessionState(env.MOCK_SESSION_FILE, {
    session_id: 'ses_mock_1',
    status: 'running',
    execution_snapshot: { state: 'running', updated_at: new Date().toISOString() },
    summary: { message_count: 3, user_messages: 1, final_answers: 0, tool_calls: 1, tool_results: 1 },
  });
  const spec = writeSpec(root, [outageTask(root, 'gone', command)]);
  startRun(runDir, spec, env, ['--follow-lost-polls', '2', '--follow-unreadable-grace-ms', '400']);

  const manifestPath = join(runDir, 'manifest.json');
  await waitForCondition(
    () => readJsonFile(manifestPath).tasks.gone?.follow?.confirmed === true,
    20_000,
    'the follow to be confirmed',
  );
  // An unreachable daemon, forever.
  writeSessionState(env.MOCK_SESSION_FILE, { __unreadable: 'transient', session_id: 'ses_mock_1' });

  const lost = await waitForCondition(() => {
    const task = readJsonFile(manifestPath).tasks.gone;
    return task?.status === 'follow_lost' ? task : null;
  }, 20_000, 'the expired restart window');
  assert.equal(lost.cause, 'session_unreadable');
  assert.equal(lost.follow.active, false);
  assert.match(lost.error, /consecutive session reads failed over/);
  // The CLI's own diagnosis survives into the report instead of "exited 1".
  assert.match(lost.error, /Connection refused|SocketException/);

  const lostEvent = readJournal(runDir).find((event) => event.to === 'follow_lost');
  assert.equal(isActionableEvent(lostEvent), true);

  const cursor = join(root, 'cursor.json');
  const printed = runNode(SUPERVISOR, ['watch', '--run', runDir, '--cursor', cursor, '--once'], env);
  assert.match(printed, /follow_lost/);
  assert.equal(printed.includes('undefined'), false);
  closeRun(runDir, env);
});

// ===========================================================================
// 2026-10-23 — the transport death that started all of this
//
// `follow_lost` is the one state where nothing can report the turn's outcome any
// more, so it must wake a coordinator rather than wait for one.
// ===========================================================================
test('2026-11-09/follow-lost-wakes-a-watcher: a lost follow is an alerting transition', async () => {
  const root = incidentRoot('delegate-incident-lost-alert-');
  const runDir = join(root, 'run');
  mkdirSync(runDir, { recursive: true });
  // A journal-only fixture: the contract under test is the watch vocabulary, not
  // a live daemon.
  writeFileSync(join(runDir, 'manifest.json'), JSON.stringify({
    version: 'delegate-supervisor.v1',
    runDir,
    supervisorPid: process.pid,
    status: 'running',
    closed: false,
    seq: 1,
    startedAt: new Date().toISOString(),
    tasks: {
      'lost-task': {
        id: 'lost-task',
        implementer: 'sanad',
        workspace: root,
        status: 'follow_lost',
        cause: 'session_unreadable',
        sessionId: 'ses_1',
        // A followed verdict is not a file: this digest has no `path`, which is
        // exactly the shape that printed `result-file undefined`.
        result: { status: 'follow_lost', source: 'daemon_session', cause: 'session_unreadable' },
      },
    },
  }), 'utf8');
  appendFileSync(join(runDir, 'events.jsonl'), `${JSON.stringify({
    seq: 1,
    taskId: 'lost-task',
    implementer: 'sanad',
    workspace: root,
    from: 'blocked',
    to: 'follow_lost',
    cause: 'session_unreadable',
    at: new Date().toISOString(),
  })}\n`, 'utf8');

  const printed = runNode(SUPERVISOR, ['watch', '--run', runDir, '--cursor', join(root, 'cursor.json'), '--once']);
  assert.match(printed, /lost-task\s+blocked -> follow_lost \(session_unreadable\)/);
  assert.equal(printed.includes('undefined'), false, 'a followed verdict names no artifact');
});

// ===========================================================================
// 2026-10-23 — "the session is gone" and "the daemon is not answering" are
// different facts. Only one of them may end a follow.
// ===========================================================================
test('2026-10-23/gone-vs-unreachable: the two failure classes are classified differently', async () => {
  const { parseSessionShowOutput } = await import(join(SKILL, 'scripts', 'supervisor-follow.mjs'));
  const { followReadFailure } = await import(join(SKILL, 'scripts', 'supervisor-follow.mjs'));

  const gone = parseSessionShowOutput(JSON.stringify({
    session_id: 'ses_1',
    exit_code: 1,
    error_code: 'session_not_found',
    error: 'Session ses_1 was not found on this daemon.',
  }));
  assert.equal(gone.ok, false);
  assert.equal(gone.errorCode, 'session_not_found');

  const unreachable = parseSessionShowOutput(JSON.stringify({
    exit_code: 1,
    error: 'SocketException: Connection refused (errno = 61)',
  }));
  assert.equal(unreachable.ok, false);
  assert.equal(unreachable.errorCode, null, 'a transport failure is not a verdict');

  // Definitive: the poll floor is the only bound, a large grace changes nothing.
  const definitive = followReadFailure({
    failures: 3,
    firstFailureAtMs: 0,
    nowMs: 1,
    minPolls: 3,
    graceMs: 300_000,
    definitive: true,
  });
  assert.equal(definitive.lost, true);
  assert.equal(definitive.cause, 'session_not_found');

  // Transient: not lost until the window has actually elapsed, whatever the count.
  const justAfter = followReadFailure({
    failures: 3,
    firstFailureAtMs: 1_000,
    nowMs: 1_500,
    minPolls: 3,
    graceMs: 300_000,
  });
  assert.equal(justAfter.lost, false);
  assert.equal(justAfter.cause, 'session_unreadable');
  const afterWindow = followReadFailure({
    failures: 12,
    firstFailureAtMs: 1_000,
    nowMs: 301_000,
    minPolls: 3,
    graceMs: 300_000,
  });
  assert.equal(afterWindow.lost, true);
});

// ===========================================================================
// 2026-11-08 — `progress_stall` fired on a wait the daemon was serving
//
// A scheduled retry is progress: the stream is silent for exactly as long as the
// daemon waits. The rule is `max(last signal, stated retry deadline)`.
// ===========================================================================
test('2026-11-08/scheduled-retry-not-a-stall: a served wait is not silence, an overdue promise is', async () => {
  const { evaluateProgress } = await import(join(SKILL, 'scripts', 'supervisor-stalls.mjs'));
  const manifest = { progressStallMs: 900_000 };
  const now = Date.parse('2026-11-09T05:40:00.000Z');
  const state = {
    status: 'running',
    startedAt: '2026-11-09T05:00:00.000Z',
    stateSince: '2026-11-09T05:25:00.000Z',
    lastProgressAt: '2026-11-09T05:25:00.000Z',
    daemonRetry: { attempt: 1, budget: 3, resumeAt: '2026-11-09T05:41:00.000Z' },
  };
  // Guard the premise: without the stated deadline this task looks silent.
  const withoutDeadline = evaluateProgress({ state: { ...state, daemonRetry: {} }, manifest, now });
  assert.equal(withoutDeadline.stalled, true, 'silence alone would be reported');
  assert.equal(evaluateProgress({ state, manifest, now }).stalled, false);

  // A deadline that came and went is exactly what a coordinator must hear: once
  // the silence measured from that deadline passes the threshold, it stalls.
  const overdue = evaluateProgress({
    state: { ...state, daemonRetry: { attempt: 1, budget: 3, resumeAt: '2026-11-09T05:20:00.000Z' } },
    manifest,
    now,
  });
  assert.equal(overdue.stalled, true);
  assert.equal(overdue.retryDeadlineAt, '2026-11-09T05:20:00.000Z');
});

// ===========================================================================
// 2026-11-09 — `continue --new-session` lost the conversation
//
// The fresh session an attempt opened was never written back, so the next plain
// `continue` opened yet another one. The promise: the pin follows the attempt.
// ===========================================================================
test('2026-11-09/continue-session-pin: a new session becomes the task pin a plain continue reuses', async () => {
  const root = incidentRoot('delegate-incident-pin-');
  const runDir = join(root, 'run');
  const env = { ...fixtureEnv(root), MOCK_RUN_RESULT: 'completed' };
  const command = writeFixtureImplementer(root);
  const spec = writeSpec(root, [outageTask(root, 'pinned', command)]);
  runNode(SUPERVISOR, ['start', '--spec', spec, '--run-dir', runDir, '--max-concurrency', '1'], env);

  const manifestPath = join(runDir, 'manifest.json');
  const tasksPath = join(runDir, 'tasks.json');
  const pinOf = () => {
    const args = readJsonFile(tasksPath).tasks.find((task) => task.id === 'pinned').args;
    const index = args.indexOf('--session');
    return index === -1 ? null : args[index + 1];
  };
  await waitForCondition(() => (readJsonFile(manifestPath).tasks.pinned.status === 'completed' ? true : null));
  assert.equal(readJsonFile(manifestPath).tasks.pinned.pinnedSessionId, 'ses_mock_1');
  assert.equal(pinOf(), 'ses_mock_1');

  const delta = writeBrief(root, 'delta.md', 'Delta: also cover the pin.');
  runNode(SUPERVISOR, [
    'continue', '--run', runDir, '--task', 'pinned', '--brief-file', delta,
    '--new-session', '--json', '--verify-sec', '5',
  ], env);
  await waitForCondition(() => {
    const task = readJsonFile(manifestPath).tasks.pinned;
    return task.attempt === 2 && task.status === 'completed' ? task : null;
  });
  // The fresh session is now the pin, and a later plain continue resumes it.
  assert.equal(readJsonFile(manifestPath).tasks.pinned.pinnedSessionId, 'ses_mock_2');
  assert.equal(pinOf(), 'ses_mock_2');
  runNode(SUPERVISOR, [
    'continue', '--run', runDir, '--task', 'pinned', '--brief-file', delta,
    '--json', '--verify-sec', '5',
  ], env);
  await waitForCondition(() => (readJsonFile(manifestPath).tasks.pinned.attempt === 3 ? true : null));
  // The third attempt's own invocation, not just the manifest's attempt counter:
  // the mock writes that record as the process starts, so the assertion waits for
  // the log line instead of assuming the manifest beat the fixture to it (the
  // Linux runner lost that race).
  const runs = await waitForCondition(() => {
    const entries = readFileSync(env.MOCK_LOG, 'utf8').split('\n').filter(Boolean)
      .flatMap((line) => {
        try { return [JSON.parse(line)]; } catch { return []; }
      })
      .filter((entry) => entry.kind === 'run');
    return entries.length >= 3 ? entries : null;
  }, 20_000, 'the third attempt invocation');
  assert.equal(runs[2].pinned, 'ses_mock_2', 'the third attempt resumes the pinned session');
  closeRun(runDir, env);
});

// ===========================================================================
// 2026-11-09 — "merged but not deployed"
//
// run13 executed code two merged fixes behind, and nothing said so. The promise:
// a run records the commit it executes, and `status` says when it is behind.
// ===========================================================================
test('2026-11-09/stale-supervisor-code: a run names its commit and status reports staleness', async () => {
  const { codeIdentity, codeStaleness, codeStalenessLine } = await import(
    join(SKILL, 'scripts', 'supervisor-provenance.mjs')
  );
  const repo = incidentRoot('delegate-incident-provenance-');
  const git = (...args) => execFileSync('git', ['-c', 'user.email=test@example.com', '-c', 'user.name=test', ...args], {
    cwd: repo,
    encoding: 'utf8',
  }).trim();
  git('init', '-q');
  writeFileSync(join(repo, 'a.txt'), 'a', 'utf8');
  git('add', '.');
  git('commit', '-q', '-m', 'first');
  const first = git('rev-parse', 'HEAD');
  writeFileSync(join(repo, 'b.txt'), 'b', 'utf8');
  git('add', '.');
  git('commit', '-q', '-m', 'second');
  const second = git('rev-parse', 'HEAD');
  // The checkout runs the first commit; origin/main already has the second.
  git('update-ref', 'refs/remotes/origin/main', second);
  git('checkout', '-q', '--detach', first);

  const code = codeIdentity(repo);
  assert.equal(code.commit, first);
  assert.equal(code.shortCommit, first.slice(0, 8));
  const staleness = codeStaleness(code);
  assert.equal(staleness.behind, 1);
  assert.equal(staleness.stale, true);
  assert.match(codeStalenessLine(code, staleness), /BEHIND origin\/main .* by 1 commit/);

  // A run on origin/main is current, and says only that.
  git('checkout', '-q', '--detach', second);
  const current = codeIdentity(repo);
  const currentStaleness = codeStaleness(current);
  assert.equal(currentStaleness.stale, false);
  assert.match(codeStalenessLine(current, currentStaleness), /current with origin\/main/);

  // The run records the code it executes, and `status` reports it.
  const runRoot = incidentRoot('delegate-incident-stale-run-');
  const runDir = join(runRoot, 'run');
  const env = fixtureEnv(runRoot);
  const command = writeFixtureImplementer(runRoot);
  writeSessionState(env.MOCK_SESSION_FILE, { session_id: 'ses_mock_1', status: 'idle', execution_snapshot: { state: 'idle' } });
  const spec = writeSpec(runRoot, [outageTask(runRoot, 'probe', command)]);
  const started = JSON.parse(runNode(SUPERVISOR, [
    'start', '--spec', spec, '--run-dir', runDir, '--max-concurrency', '1', '--verify-ms', '0',
    '--follow-poll-ms', '100',
  ], env));
  assert.ok(started.code?.commit, 'the handshake names the code being executed');
  const status = runNode(SUPERVISOR, ['status', '--run', runDir], env);
  assert.match(status, /^CODE\s+\w+\s/m);
  const brief = runNode(SUPERVISOR, ['status', '--run', runDir, '--brief'], env);
  assert.match(brief, new RegExp(`code=${started.code.shortCommit}`));
  closeRun(runDir, env);
});

// ===========================================================================
// 2026-11-09 — the watcher that stopped consuming
//
// `watch --once` printed the first alert and exited, so three more `blocked`
// transitions and four `follow_lost` records sat unread until a human re-ran it.
// The promise: one invocation can consume every later alert too.
// ===========================================================================
test('2026-11-09/watcher-keeps-consuming: an alert arriving after the first batch is still printed', async () => {
  const root = incidentRoot('delegate-incident-linger-');
  const runDir = join(root, 'run');
  mkdirSync(runDir, { recursive: true });
  const journal = join(runDir, 'events.jsonl');
  const cursorPath = join(root, 'cursor.json');
  writeFileSync(join(runDir, 'manifest.json'), JSON.stringify({
    version: 'delegate-supervisor.v1',
    runDir,
    supervisorPid: process.pid,
    status: 'running',
    closed: false,
    seq: 1,
    startedAt: new Date().toISOString(),
    tasks: {},
  }), 'utf8');
  const append = (seq, taskId, from, to) => appendFileSync(journal, `${JSON.stringify({
    seq,
    taskId,
    implementer: 'sanad',
    workspace: root,
    from,
    to,
    at: new Date().toISOString(),
  })}\n`, 'utf8');
  append(1, 'first-task', 'following', 'blocked');

  // The test owns the watcher's lifetime: a long fail-safe linger (well past
  // the condition budget) means only the test's own SIGTERM ends the watcher,
  // so a slow or loaded host can no longer race a fixed 5 s linger. The second
  // append is synchronized on the durable cursor, which flushes only after the
  // first batch is printed, so the two batches are genuinely separate.
  const watcher = spawn(process.execPath, [
    SUPERVISOR, 'watch', '--run', runDir, '--cursor', cursorPath,
    '--once', '--linger-sec', '120',
  ], { env: process.env, stdio: ['ignore', 'pipe', 'pipe'] });
  let printed = '';
  let exited = false;
  watcher.stdout.setEncoding('utf8');
  watcher.stdout.on('data', (chunk) => { printed += chunk; });
  const exit = new Promise((resolvePromise) => watcher.once('exit', () => {
    exited = true;
    resolvePromise();
  }));

  try {
    await waitForCondition(() => (printed.includes('first-task') ? true : null), 20_000, 'the first batch');
    await waitForCondition(() => {
      if (!existsSync(cursorPath)) return null;
      try {
        return readJsonFile(cursorPath).runs?.[runDir]?.seq === 1 ? true : null;
      } catch {
        return null;
      }
    }, 20_000, 'the durable cursor after the first batch');
    assert.equal(exited, false, 'the watcher is still consuming while the test owns its lifetime');
    // The alert that the one-shot watcher never saw, because it had already exited.
    append(2, 'second-task', 'following', 'blocked');
    await waitForCondition(() => (printed.includes('second-task') ? true : null), 20_000, 'the later alert');
    assert.match(printed, /first-task\s+following -> blocked/);
    assert.match(printed, /second-task\s+following -> blocked/);
    const cursor = readJsonFile(cursorPath);
    assert.equal(cursor.runs[runDir].seq, 2, 'the cursor advanced only for what was printed');
  } finally {
    if (!exited) watcher.kill('SIGTERM');
    await exit;
  }
});

// ===========================================================================
// 2026-11-09 — the block that arrived one CLI exit late
//
// `sanad run` exited on a parked turn without publishing it, so the only
// observer of the block was the supervisor's probe after the worker left: the
// alert arrived one transport-exit late (1–7 s on the observable tasks, and
// never at all when the probe itself failed during a daemon restart, where the
// block was then reported as `failed`). The promise: a block reaches the journal
// when it happens, from the task's own timeline, while the worker is attached.
// ===========================================================================
test('2026-11-09/block-reaches-the-journal-early: a block is journaled before the worker exits', async () => {
  const root = incidentRoot('delegate-incident-block-early-');
  const runDir = join(root, 'run');
  const env = fixtureEnv(root, { MOCK_BLOCK_NOTICE: '1' });
  const command = writeFixtureImplementer(root);
  writeSessionState(env.MOCK_SESSION_FILE, {
    session_id: 'ses_mock_1',
    status: 'blocked',
    updated_at: new Date().toISOString(),
    execution_snapshot: { state: 'blocked', updated_at: new Date().toISOString(), cause: 'network_error' },
    summary: { message_count: 3, user_messages: 1, final_answers: 0, tool_calls: 1, tool_results: 1 },
  });
  const spec = writeSpec(root, [outageTask(root, 'parked', command)]);

  startRun(runDir, spec, env);
  // The block is journaled while the transport is still attached. Waiting on the
  // manifest condition (blocked **and** still owning a pid) is what proves the
  // record came from the task's own timeline: a probe after the exit can only
  // ever report the block for a task that no longer has a process.
  await waitForCondition(() => {
    const parked = readJsonFile(join(runDir, 'manifest.json')).tasks.parked;
    return parked?.status === 'blocked' && parked.pid ? true : null;
  }, 20_000, 'a block recorded while the worker is still attached');
  const blocked = readJournal(runDir).find((event) => event.taskId === 'parked' && event.to === 'blocked');
  assert.equal(blocked.cause, 'network_error');
  assert.equal(blocked.retryAfterMs, 120_000, 'the wait the daemon stated travels with the block');
  assert.equal(isActionableEvent(blocked), true, 'a parked turn is a coordinator decision');

  // The wake-up a coordinator reads, printed by the watcher with the transition
  // that actually happened: the daemon scheduled a retry, spent its budget, and
  // parked the turn — never a synthetic `following` invented after the exit.
  const cursor = join(root, 'cursor.json');
  const printed = runNode(SUPERVISOR, ['watch', '--run', runDir, '--cursor', cursor, '--once'], env);
  assert.match(printed, /parked\s+retrying -> blocked/);

  // Once the worker exits, the follow mirrors the same block. The entry record
  // carries the durable cause the probe just read — never the transport's own
  // terminal `blocked` — so the entry transition (`following`) sits between two
  // records that make one claim about the same parked turn, and the early record
  // is what a coordinator acts on.
  const following = await waitForCondition(
    () => readJournal(runDir).find((event) => event.taskId === 'parked' && event.kind === 'following'),
    20_000,
    'the follow of the parked turn',
  );
  assert.equal(following.cause, 'network_error', 'the entry record names the durable cause');

  // The mirror is a second write of the same composition, so its record and the
  // manifest it persists are awaited rather than assumed: reading between the two
  // writes is what a preempted worker turned into a `blocked` cause on the merge
  // queue (2026-11-10, 1 of 134). A transition journals before it persists, so a
  // manifest that already says `network_error` proves the mirrored record is on
  // disk too.
  await waitForCondition(() => {
    const mirrored = readJournal(runDir)
      .filter((event) => event.taskId === 'parked' && event.to === 'blocked')
      .find((event) => event.seq > following.seq);
    const manifestCause = readJsonFile(join(runDir, 'manifest.json')).tasks.parked.cause;
    return mirrored && manifestCause === 'network_error' ? mirrored : null;
  }, 20_000, 'the mirrored block the follow applies after its entry record');

  const blockedRecords = readJournal(runDir).filter((event) => event.taskId === 'parked' && event.to === 'blocked');
  assert.ok(blockedRecords.length >= 1, 'the block must stay journaled');
  assert.ok(
    blockedRecords[0].seq < following.seq,
    'the first block record precedes the follow, so it came from the timeline and not from a probe',
  );
  for (const record of blockedRecords) {
    assert.equal(record.cause, 'network_error', 'one block, one cause');
  }
  assert.equal(readJsonFile(join(runDir, 'manifest.json')).tasks.parked.cause, 'network_error');

  // The turn is still the daemon's, so ending it is a coordinator action.
  runNode(SUPERVISOR, ['cancel', '--run', runDir, '--task', 'parked', '--json'], env);
  await waitForCondition(
    () => TERMINAL_STATUSES.has(readJsonFile(join(runDir, 'manifest.json')).tasks.parked?.status),
    20_000,
    'the cancelled task',
  );
  closeRun(runDir, env);
});

// ===========================================================================
// 2026-11-09 — the parked artifact that must not become a dead end
//
// Once the block is published before the exit, a transport killed between that
// record and its terminal write leaves `result.json` at `blocked`. The launcher
// never takes a non-terminal artifact as its verdict (it normalizes it to
// `failed` for a non-zero exit), which is what makes such an exit a follow
// candidate at all. The promise: a parked artifact is followed like any other
// unfinished turn, so the durable state — including a later Retry in a client —
// stays observable. Nothing here needs a new follow-candidate entry; the
// scenario guards the composition, not a list.
// ===========================================================================
test('2026-11-09/blocked-artifact-is-followed: a parked artifact is still followed', async () => {
  const root = incidentRoot('delegate-incident-blocked-artifact-');
  const runDir = join(root, 'run');
  const env = fixtureEnv(root, { MOCK_RUN_RESULT: 'blocked-artifact' });
  const command = writeFixtureImplementer(root);
  writeSessionState(env.MOCK_SESSION_FILE, {
    session_id: 'ses_mock_1',
    status: 'blocked',
    updated_at: new Date().toISOString(),
    execution_snapshot: { state: 'blocked', updated_at: new Date().toISOString(), cause: 'network_error' },
    summary: { message_count: 3, user_messages: 1, final_answers: 0, tool_calls: 1, tool_results: 1 },
  });
  const spec = writeSpec(root, [outageTask(root, 'parked-exit', command)]);

  startRun(runDir, spec, env);
  const following = await waitForCondition(
    () => readJournal(runDir).find((event) => event.taskId === 'parked-exit' && event.kind === 'following'),
    10_000,
    'a follow for the parked artifact',
  );
  assert.equal(following.to, 'following');
  assert.equal(following.pid, null, 'no process is left to own the turn');
  // The durable state is still mirrored, so the task keeps reporting the block a
  // coordinator must act on rather than a status nobody can explain.
  const blocked = await waitForCondition(
    () => readJournal(runDir).find((event) => event.taskId === 'parked-exit' && event.to === 'blocked'),
    10_000,
    'the mirrored block',
  );
  assert.equal(blocked.cause, 'network_error');
  runNode(SUPERVISOR, ['cancel', '--run', runDir, '--task', 'parked-exit', '--json'], env);
  await waitForCondition(
    () => TERMINAL_STATUSES.has(readJsonFile(join(runDir, 'manifest.json')).tasks['parked-exit']?.status),
    20_000,
    'the cancelled task',
  );
  closeRun(runDir, env);
});

// ===========================================================================
// 2026-12-17 — a continued task inherited an exhausted launch-retry budget
//
// A task whose attempt 1 exited 78 four times spent its three lifetime relaunches
// and settled failed. `continue` re-dispatched attempt 2 without resetting the
// relaunch budget, so the very first exit 78 of the new attempt settled as failed
// instead of relaunching. The promise: only an accepted continue starts a fresh
// launch-retry budget (ordinal resets to 1) while attempt history and the journal
// stay intact.
// ===========================================================================
test('2026-12-17/continue-restores-launch-budget: a continued attempt gets three fresh relaunches', async () => {
  const root = incidentRoot('delegate-incident-continue-budget-');
  const runDir = join(root, 'run');
  const env = { ...fixtureEnv(root), MOCK_RUN_RESULT: 'completed' };
  const command = writeFixtureImplementer(root);
  const initialBrief = writeBrief(root, 'brief-first.md', 'exit78x4');
  const task = outageTask(root, 'relaunch', command);
  task.args[task.args.indexOf('--brief-file') + 1] = initialBrief;
  const spec = writeSpec(root, [task], 'tasks-continue-budget.json');
  const manifestPath = join(runDir, 'manifest.json');
  const readRuns = () => {
    if (!existsSync(env.MOCK_LOG)) return [];
    return readFileSync(env.MOCK_LOG, 'utf8').split(/\r?\n/).filter(Boolean)
      .flatMap((line) => {
        try { return [JSON.parse(line)]; } catch { return []; }
      })
      .filter((entry) => entry.kind === 'run');
  };

  startRun(runDir, spec, env, ['--launch-retry-backoff-ms', '80']);
  const exhausted = await waitForCondition(() => {
    const state = readJsonFile(manifestPath).tasks.relaunch;
    return state?.status === 'failed' && state.attempt === 1 && state.launchRetries?.length === 3
      ? state
      : null;
  }, 20_000, 'attempt 1 launch budget exhaustion');
  assert.equal(exhausted.exitCode, 78);
  assert.equal(readRuns().length, 4, 'one initial spawn plus three relaunches');

  const firstJournal = readJournal(runDir);
  const firstRetries = firstJournal.filter((event) => event.taskId === 'relaunch' && event.kind === 'launch_retry');
  assert.deepEqual(firstRetries.map((event) => event.attempt), [1, 2, 3]);
  assert.deepEqual(firstRetries.map((event) => event.backoffMs), [80, 160, 320]);
  assert.ok(firstRetries.every((event) => event.exitCode === 78));

  // A rejected continue is not an accepted transition and must keep the spent budget.
  const refusal = runNodeThrows(SUPERVISOR, [
    'continue', '--run', runDir, '--task', 'relaunch',
    '--brief-file', join(root, 'missing-brief.md'),
  ], env);
  assert.match(refusal, /does not exist/);
  assert.equal(readJsonFile(manifestPath).tasks.relaunch.launchRetries.length, 3);

  const deltaBrief = writeBrief(root, 'brief-second.md', 'exit78x1');
  const continued = JSON.parse(runNode(SUPERVISOR, [
    'continue', '--run', runDir, '--task', 'relaunch',
    '--brief-file', deltaBrief, '--json', '--verify-sec', '10',
  ], env));
  assert.equal(continued.attempt, 2);

  const completed = await waitForCondition(() => {
    const state = readJsonFile(manifestPath).tasks.relaunch;
    return state?.attempt === 2 && state.status === 'completed' ? state : null;
  }, 20_000, 'the continued attempt to complete');
  const journal = readJournal(runDir);
  const continueEvent = journal.find((event) => event.taskId === 'relaunch'
    && event.kind === 'continue_requested' && event.attempt === 2);
  assert.ok(continueEvent, 'the accepted continue is journaled');
  const secondRetries = journal.filter((event) => event.taskId === 'relaunch'
    && event.kind === 'launch_retry' && event.seq > continueEvent.seq);
  assert.equal(secondRetries.length, 1);
  assert.equal(secondRetries[0].attempt, 1, 'relaunch ordinal resets for the new attempt');
  assert.equal(secondRetries[0].backoffMs, 80);
  assert.equal(secondRetries[0].exitCode, 78);

  assert.equal(completed.launchRetries.length, 1);
  assert.deepEqual(completed.launchRetries.map((entry) => entry.exitCode), [78]);
  assert.deepEqual(completed.attempts.map((entry) => entry.attempt), [1, 2]);
  assert.equal(completed.attempts[0].status, 'failed');
  assert.equal(completed.attempts[1].status, 'completed');
  assert.equal(readRuns().length, 6, 'attempt 2 spawned once with 78 and once after its relaunch');
  closeRun(runDir, env);
});

// ===========================================================================
// 2026-12-18 — `continue` resent the original route to an existing session
//
// A pinned task's stored `--provider`, `--model`, and `--thinking-mode` were
// re-sent on every same-session continue, silently switching the conversation
// back to its original provider and dropping the provider prompt cache after a
// legitimate failover. The promise: a pinned continue keeps the daemon's route,
// explicit route options on `continue` apply to that attempt, and `--new-session`
// still sends the task's route.
// ===========================================================================
function routeValue(argv, flag) {
  for (let index = 0; index < argv.length; index += 1) {
    if (argv[index] === flag) return argv[index + 1] ?? null;
    if (typeof argv[index] === 'string' && argv[index].startsWith(`${flag}=`)) {
      return argv[index].slice(flag.length + 1);
    }
  }
  return null;
}

function readRunEntries(env) {
  if (!existsSync(env.MOCK_LOG)) return [];
  return readFileSync(env.MOCK_LOG, 'utf8').split(/\r?\n/).filter(Boolean)
    .flatMap((line) => {
      try { return [JSON.parse(line)]; } catch { return []; }
    })
    .filter((entry) => entry.kind === 'run');
}

async function waitForRunCount(env, count, label) {
  return waitForCondition(() => {
    const runs = readRunEntries(env);
    return runs.length >= count ? runs : null;
  }, 20_000, label);
}

test('2026-12-18/continue-keeps-session-route: a pinned continue omits route flags unless --new-session', async () => {
  const root = incidentRoot('delegate-incident-route-');
  const runDir = join(root, 'run');
  const env = {
    ...fixtureEnv(root),
    MOCK_RUN_RESULT: 'completed',
    MOCK_ROUTE_SEQUENCE: 'model-orig|Adapter Orig|prov-orig,model-failover|Adapter Failover|prov-failover',
  };
  const command = writeFixtureImplementer(root);
  const task = outageTask(root, 'routed', command);
  task.args.push(
    '--session', 'ses_route_1',
    '--provider=provider-orig',
    '--model', 'model-orig',
    '--thinking-mode=high',
  );
  const spec = writeSpec(root, [task], 'tasks-route.json');
  const manifestPath = join(runDir, 'manifest.json');
  startRun(runDir, spec, env);
  await waitForCondition(() => (readJsonFile(manifestPath).tasks.routed.status === 'completed' ? true : null));

  const first = await waitForRunCount(env, 1, 'the first attempt invocation');
  assert.equal(routeValue(first[0].argv, '--provider'), 'provider-orig');
  assert.equal(routeValue(first[0].argv, '--model'), 'model-orig');
  assert.equal(routeValue(first[0].argv, '--thinking-mode'), 'high');

  const delta = writeBrief(root, 'delta.md', 'Delta: leave the route alone.');
  const plain = JSON.parse(runNode(SUPERVISOR, [
    'continue', '--run', runDir, '--task', 'routed', '--brief-file', delta,
    '--json', '--verify-sec', '10',
  ], env));
  assert.equal(plain.attempt, 2);
  assert.equal(plain.routeKept, true, 'a pinned continue reports the session route kept');
  await waitForCondition(() => {
    const state = readJsonFile(manifestPath).tasks.routed;
    return state.attempt === 2 && state.status === 'completed' ? state : null;
  }, 20_000, 'the plain continued attempt to complete');
  const afterPlain = await waitForRunCount(env, 2, 'the plain continue invocation');
  assert.equal(routeValue(afterPlain[1].argv, '--provider'), null);
  assert.equal(routeValue(afterPlain[1].argv, '--model'), null);
  assert.equal(routeValue(afterPlain[1].argv, '--thinking-mode'), null);
  assert.equal(routeValue(afterPlain[1].argv, '--session'), 'ses_route_1');

  const plainContinue = readJournal(runDir).find((event) => event.taskId === 'routed'
    && event.kind === 'continue_requested' && event.attempt === 2);
  assert.ok(plainContinue, 'the plain continue is journaled');
  assert.equal(plainContinue.routeKept, true);
  assert.deepEqual(plainContinue.routeFlags, { provider: null, model: null, thinkingMode: null });

  // The route-kept attempt resent no flags, so the supervisor can only learn a
  // route switch from the result: it must name both ends instead of trusting
  // the previous attempt's route.
  const routeChanged = readJournal(runDir).find((event) => event.taskId === 'routed'
    && event.kind === 'route_changed' && event.attempt === 2);
  assert.ok(routeChanged, 'a differing result on a route-kept attempt is journaled');
  assert.equal(routeChanged.routeKept, true);
  assert.deepEqual(routeChanged.fromRoute, {
    provider: 'Adapter Orig', providerInstanceId: 'prov-orig', model: 'model-orig',
  });
  assert.deepEqual(routeChanged.toRoute, {
    provider: 'Adapter Failover', providerInstanceId: 'prov-failover', model: 'model-failover',
  });
  assert.deepEqual(routeChanged.changed, ['provider', 'model']);
  const routeStatus = runNode(SUPERVISOR, ['status', '--run', runDir, '--task', 'routed'], env);
  assert.match(routeStatus, /route changed at attempt 2/);
  assert.match(routeStatus, /prov-failover/);

  // An explicit route switch on continue is passed through for that attempt.
  const explicit = JSON.parse(runNode(SUPERVISOR, [
    'continue', '--run', runDir, '--task', 'routed', '--brief-file', delta,
    '--provider', 'provider-alt', '--model', 'model-alt', '--thinking-mode', 'max',
    '--json', '--verify-sec', '10',
  ], env));
  assert.equal(explicit.attempt, 3);
  assert.equal(explicit.routeKept, false);
  assert.deepEqual(explicit.routeFlags, {
    provider: 'provider-alt',
    model: 'model-alt',
    thinkingMode: 'max',
  });
  await waitForCondition(() => {
    const state = readJsonFile(manifestPath).tasks.routed;
    return state.attempt === 3 && state.status === 'completed' ? state : null;
  }, 20_000, 'the explicit-route attempt to complete');
  const afterExplicit = await waitForRunCount(env, 3, 'the explicit-route invocation');
  assert.equal(routeValue(afterExplicit[2].argv, '--provider'), 'provider-alt');
  assert.equal(routeValue(afterExplicit[2].argv, '--model'), 'model-alt');
  assert.equal(routeValue(afterExplicit[2].argv, '--thinking-mode'), 'max');
  assert.equal(afterExplicit[2].argv.includes('provider-orig'), false);
  assert.equal(afterExplicit[2].argv.includes('model-orig'), false);
  assert.equal(routeValue(afterExplicit[2].argv, '--session'), 'ses_route_1');
  const explicitContinue = readJournal(runDir).find((event) => event.taskId === 'routed'
    && event.kind === 'continue_requested' && event.attempt === 3);
  assert.equal(explicitContinue.routeKept, false);
  assert.deepEqual(explicitContinue.routeFlags, {
    provider: 'provider-alt',
    model: 'model-alt',
    thinkingMode: 'max',
  });
  closeRun(runDir, env);

  // `--new-session` starts a fresh conversation, so the task's route still goes.
  const freshRoot = incidentRoot('delegate-incident-route-new-');
  const freshRunDir = join(freshRoot, 'run');
  const freshEnv = { ...fixtureEnv(freshRoot), MOCK_RUN_RESULT: 'completed' };
  const freshCommand = writeFixtureImplementer(freshRoot);
  const freshTask = outageTask(freshRoot, 'fresh', freshCommand);
  freshTask.args.push(
    '--session', 'ses_fresh_1',
    '--provider', 'provider-fresh',
    '--model', 'model-fresh',
    '--thinking-mode', 'medium',
  );
  const freshSpec = writeSpec(freshRoot, [freshTask], 'tasks-route-new.json');
  const freshManifest = join(freshRunDir, 'manifest.json');
  startRun(freshRunDir, freshSpec, freshEnv);
  await waitForCondition(() => (readJsonFile(freshManifest).tasks.fresh.status === 'completed' ? true : null));
  const freshDelta = writeBrief(freshRoot, 'delta-new.md', 'Start a fresh session.');
  runNode(SUPERVISOR, [
    'continue', '--run', freshRunDir, '--task', 'fresh', '--brief-file', freshDelta,
    '--new-session', '--json', '--verify-sec', '10',
  ], freshEnv);
  await waitForCondition(() => {
    const state = readJsonFile(freshManifest).tasks.fresh;
    return state.attempt === 2 && state.status === 'completed' ? state : null;
  }, 20_000, 'the new-session attempt to complete');
  const freshRuns = await waitForRunCount(freshEnv, 2, 'the new-session invocation');
  assert.equal(routeValue(freshRuns[1].argv, '--provider'), 'provider-fresh');
  assert.equal(routeValue(freshRuns[1].argv, '--model'), 'model-fresh');
  assert.equal(routeValue(freshRuns[1].argv, '--thinking-mode'), 'medium');
  assert.equal(routeValue(freshRuns[1].argv, '--session'), null);
  closeRun(freshRunDir, freshEnv);
});

// ===========================================================================
// 2026-12-15 — the rejected provider request that had already replied
//
// A turn whose request the provider rejected (`invalid_request`) was observed
// blocked by the follow, then the daemon published the durable reply and went
// `idle`. `followOutcome` treated `blocked` as an unconditional failure, and the
// runtime notice reason never reached it at all, so the task ended `failed`
// although the turn had finished. The promise: a blocked turn whose provider
// request rejection has a durable final reply settles `completed` with a
// structured warning, while a blocked rejection with no reply still fails.
// ===========================================================================
async function runProviderRejectionFixture({ prefix, finalAnswers }) {
  const root = incidentRoot(prefix);
  const runDir = join(root, 'run');
  const env = fixtureEnv(root);
  const command = writeFixtureImplementer(root);
  const summary = {
    message_count: 3 + finalAnswers,
    user_messages: 1,
    final_answers: finalAnswers,
    tool_calls: 1,
    tool_results: 1,
  };
  writeSessionState(env.MOCK_SESSION_FILE, {
    session_id: 'ses_mock_1',
    status: 'blocked',
    updated_at: new Date().toISOString(),
    execution_snapshot: { state: 'blocked', updated_at: new Date().toISOString() },
    runtime_notice: {
      session_id: 'ses_mock_1',
      status: 'blocked',
      reason: 'invalid_request',
      message: 'The provider rejected the request.',
    },
    summary,
  });
  const spec = writeSpec(root, [outageTask(root, 'rejected', command)]);
  startRun(runDir, spec, env);
  const manifestPath = join(runDir, 'manifest.json');
  await waitForCondition(() => {
    const task = readJsonFile(manifestPath).tasks.rejected;
    return task?.follow?.confirmed === true && task.follow.lastLive === 'blocked' ? task : null;
  }, 20_000, 'a blocked provider-rejection follow');
  // The daemon finishes the turn: the durable session goes idle with the same
  // message accounting.
  writeSessionState(env.MOCK_SESSION_FILE, {
    session_id: 'ses_mock_1',
    status: 'idle',
    execution_snapshot: { state: 'idle', updated_at: new Date().toISOString() },
    summary,
  });
  const settled = await waitForCondition(() => {
    const task = readJsonFile(manifestPath).tasks.rejected;
    return TERMINAL_STATUSES.has(task?.status) ? task : null;
  }, 20_000, 'the settled provider-rejection task');
  closeRun(runDir, env);
  return { runDir, settled, journal: readJournal(runDir) };
}

test('2026-12-15/provider-rejection-with-final-reply: a blocked rejection that already replied completes with a warning', async () => {
  const { settled, journal } = await runProviderRejectionFixture({
    prefix: 'delegate-incident-provider-reply-',
    finalAnswers: 1,
  });
  assert.equal(settled.status, 'completed');
  assert.equal(settled.resultSource, 'daemon_session');
  assert.equal(settled.cause, null);
  const warning = { kind: 'provider_request_rejection', reason: 'invalid_request', status: 'blocked' };
  assert.deepEqual(settled.follow.warning, warning);
  assert.equal(settled.result.status, 'completed');
  assert.deepEqual(settled.result.warning, warning);
  assert.equal(settled.follow.evidence.finished, true);
  const completed = journal.find((event) => event.taskId === 'rejected' && event.to === 'completed');
  assert.ok(completed, 'the completion is journaled');
  assert.deepEqual(completed.follow?.warning, warning);
});

test('2026-12-15/provider-rejection-without-reply: a blocked rejection with no final reply still fails', async () => {
  const { settled } = await runProviderRejectionFixture({
    prefix: 'delegate-incident-provider-noreply-',
    finalAnswers: 0,
  });
  assert.equal(settled.status, 'failed');
  assert.equal(settled.cause, 'blocked');
  assert.equal(settled.follow.lastNoticeReason, 'invalid_request');
  assert.equal(settled.follow.warning, undefined);
  assert.equal(settled.result.warning, undefined);
});

// ===========================================================================
// 2026-12-18 — Sanad switched a session's route on its own
//
// The coordinator learned about a provider failover only by running an extra
// `sanad session show` after every event, and the watcher printed a bare
// transition with no route at all. The promise: the route the follower already
// reads is carried on event lines, and a rising route revision becomes its own
// actionable `route_changed` event naming the old and new route.
// ===========================================================================
test('2026-12-18/route-changes-reach-the-watcher: a followed session failing over emits route_changed with old and new route', async () => {
  const root = incidentRoot('delegate-incident-route-change-');
  const runDir = join(root, 'run');
  const env = fixtureEnv(root);
  const command = writeFixtureImplementer(root);
  const withRoute = (revision) => ({
    provider_instance_id: `provider-${revision}`,
    model: `model-${revision}`,
    thinking_mode: revision === 1 ? 'high' : 'max',
    route_revision: revision,
  });
  const liveSession = (revision, state = 'running', cause = undefined) => ({
    session_id: 'ses_mock_1',
    status: state === 'blocked' ? 'blocked' : 'running',
    updated_at: new Date().toISOString(),
    execution_snapshot: {
      state,
      updated_at: new Date().toISOString(),
      ...(cause ? { cause } : {}),
    },
    summary: { message_count: 3, user_messages: 1, final_answers: 0, tool_calls: 1, tool_results: 1 },
    ...withRoute(revision),
  });
  writeSessionState(env.MOCK_SESSION_FILE, liveSession(1));
  const spec = writeSpec(root, [outageTask(root, 'routed', command)]);
  startRun(runDir, spec, env);
  const manifestPath = join(runDir, 'manifest.json');
  await waitForCondition(
    () => readJsonFile(manifestPath).tasks.routed?.follow?.confirmed === true,
    20_000,
    'the follow to be confirmed',
  );
  assert.equal(readJsonFile(manifestPath).tasks.routed.route?.revision, 1);

  // The daemon fails the session over on its own: the projection's revision rises.
  writeSessionState(env.MOCK_SESSION_FILE, liveSession(2));
  const changed = await waitForCondition(
    () => readJournal(runDir).find((event) => event.kind === 'route_changed'),
    20_000,
    'the route_changed event',
  );
  assert.equal(changed.fromRoute.revision, 1);
  assert.equal(changed.toRoute.revision, 2);
  assert.equal(changed.fromRoute.model, 'model-1');
  assert.equal(changed.toRoute.providerInstanceId, 'provider-2');
  assert.equal(isActionableEvent(changed), true, 'a failover is a coordinator decision');

  // A normal transition after the failover carries the current route compactly.
  writeSessionState(env.MOCK_SESSION_FILE, liveSession(2, 'blocked', 'network_error'));
  await waitForCondition(
    () => readJournal(runDir).find((event) => event.taskId === 'routed' && event.to === 'blocked'),
    20_000,
    'the blocked transition',
  );

  const cursor = join(root, 'cursor.json');
  const printed = runNode(SUPERVISOR, ['watch', '--run', runDir, '--cursor', cursor, '--once'], env);
  assert.match(
    printed,
    /routed\s+route_changed\s+provider=provider-1 model=model-1 thinking=high rev=1 -> provider=provider-2 model=model-2 thinking=max rev=2/,
  );
  assert.match(
    printed,
    /routed\s+following -> blocked \(network_error\).*route provider=provider-2 model=model-2 thinking=max rev=2/,
  );
  assert.match(printed, /summary\s+seats \d+\/\d+ queued=\d+/);
  assert.equal(printed.includes('undefined'), false, 'route and summary lines name no undefined value');

  const jsonEvents = runNode(SUPERVISOR, [
    'watch', '--run', runDir, '--cursor', join(root, 'cursor-json.json'), '--once', '--json',
  ], env).trim().split('\n').filter(Boolean).map((line) => JSON.parse(line));
  const routeEvent = jsonEvents.find((entry) => entry.kind === 'route_changed');
  assert.equal(routeEvent.route.revision, 2);
  assert.equal(routeEvent.fromRoute.revision, 1);
  assert.equal(routeEvent.attempt, 1);
  assert.equal(routeEvent.routeKept, false);
  assert.match(routeEvent.summary, /seats \d+\/\d+/);

  // The same change is readable from the task state and from status, so a
  // coordinator does not need the journal to see it.
  const routeChangeState = readJsonFile(manifestPath).tasks.routed.routeChange;
  assert.equal(routeChangeState.attempt, 1);
  assert.equal(routeChangeState.toRoute.providerInstanceId, 'provider-2');
  const routeStatus = runNode(SUPERVISOR, ['status', '--run', runDir, '--task', 'routed'], env);
  assert.match(
    routeStatus,
    /route changed at attempt 1: provider=provider-1 model=model-1 -> provider=provider-2 model=model-2/,
  );

  runNode(SUPERVISOR, ['cancel', '--run', runDir, '--task', 'routed', '--json'], env);
  await waitForCondition(
    () => TERMINAL_STATUSES.has(readJsonFile(manifestPath).tasks.routed?.status),
    20_000,
    'the cancelled task',
  );
  closeRun(runDir, env);
});

// ===========================================================================
// 2026-12-19 — route attribution across a fresh continuation
//
// A task followed session A on one route. `continue --new-session` replaced
// the session with B, but the manifest kept A's route and revision baseline, so
// B's first event could print A's route and a higher B revision could journal a
// false A -> B failover. The promise: route attribution and the revision
// baseline belong to one session id; replacing the session starts a new
// baseline and prints no route_changed.
// ===========================================================================
test('2026-12-19/continue-new-session-resets-route-baseline: a fresh session never inherits the old route', async () => {
  const root = incidentRoot('delegate-incident-route-continue-');
  const runDir = join(root, 'run');
  const env = fixtureEnv(root);
  const command = writeFixtureImplementer(root);
  const sessionState = (sessionId, revision, { completed = false } = {}) => ({
    session_id: sessionId,
    status: completed ? 'idle' : 'running',
    updated_at: new Date().toISOString(),
    execution_snapshot: {
      state: completed ? 'idle' : 'running',
      updated_at: new Date().toISOString(),
    },
    summary: {
      message_count: 3,
      user_messages: 1,
      final_answers: completed ? 1 : 0,
      tool_calls: 1,
      tool_results: 1,
    },
    provider_instance_id: `provider-${sessionId}`,
    model: `model-${sessionId}`,
    thinking_mode: 'high',
    route_revision: revision,
  });
  writeSessionState(env.MOCK_SESSION_FILE, sessionState('ses_mock_1', 1));
  const spec = writeSpec(root, [outageTask(root, 'continued', command)]);
  startRun(runDir, spec, env);
  const manifestPath = join(runDir, 'manifest.json');
  await waitForCondition(
    () => {
      const task = readJsonFile(manifestPath).tasks.continued;
      return task?.follow?.confirmed === true && task.route?.sessionId === 'ses_mock_1' ? task : null;
    },
    20_000,
    'the first followed session route',
  );

  // Finish turn A legitimately so the task can accept a continuation.
  writeSessionState(env.MOCK_SESSION_FILE, sessionState('ses_mock_1', 1, { completed: true }));
  await waitForCondition(
    () => (readJsonFile(manifestPath).tasks.continued?.status === 'completed' ? true : null),
    20_000,
    'the first attempt to complete',
  );

  // Session B is already at a higher revision than A. Its first observation is
  // a baseline, not a failover from session A's route.
  writeSessionState(env.MOCK_SESSION_FILE, sessionState('ses_mock_2', 5));
  const delta = writeBrief(root, 'delta.md', 'Delta: fresh session.');
  const continued = JSON.parse(runNode(SUPERVISOR, [
    'continue', '--run', runDir, '--task', 'continued', '--brief-file', delta,
    '--new-session', '--json', '--verify-sec', '5',
  ], env));
  assert.equal(continued.attempt, 2);

  const nextRoute = await waitForCondition(
    () => {
      const task = readJsonFile(manifestPath).tasks.continued;
      return task?.attempt === 2 && task.route?.sessionId === 'ses_mock_2' ? task.route : null;
    },
    20_000,
    'the second session route',
  );
  assert.equal(nextRoute.revision, 5);
  assert.equal(nextRoute.providerInstanceId, 'provider-ses_mock_2');
  assert.equal(
    readJournal(runDir).some((event) => event.kind === 'route_changed'),
    false,
    'a replaced session starts a fresh revision baseline instead of a false failover',
  );

  // A normal transition on B carries B's route, never A's.
  writeSessionState(env.MOCK_SESSION_FILE, {
    ...sessionState('ses_mock_2', 5),
    status: 'blocked',
    execution_snapshot: {
      state: 'blocked',
      updated_at: new Date().toISOString(),
      cause: 'network_error',
    },
  });
  await waitForCondition(
    () => readJournal(runDir).find((event) => event.taskId === 'continued' && event.to === 'blocked'),
    20_000,
    'the blocked transition on the second session',
  );
  const printed = runNode(SUPERVISOR, [
    'watch', '--run', runDir, '--cursor', join(root, 'cursor-json.json'), '--once', '--json',
  ], env).trim().split('\n').filter(Boolean).map((line) => JSON.parse(line));
  const blocked = printed.find((entry) => entry.taskId === 'continued' && entry.to === 'blocked');
  assert.equal(blocked.route?.sessionId, 'ses_mock_2');
  assert.match(blocked.line, /route provider=provider-ses_mock_2 model=model-ses_mock_2/);

  runNode(SUPERVISOR, ['cancel', '--run', runDir, '--task', 'continued', '--json'], env);
  await waitForCondition(
    () => TERMINAL_STATUSES.has(readJsonFile(manifestPath).tasks.continued?.status),
    20_000,
    'the cancelled second session',
  );
  closeRun(runDir, env);
});

// ===========================================================================
// 2026-12-22 - a running run changed supervisor
//
// A coordinator stops one supervisor and starts another on the same run
// directory. The `sanad run` transport is not the turn: the handover must kill
// it without stopping the daemon session, the new supervisor must follow the
// same session and settle the attempt once, and a queued task must still launch
// exactly once.
// ===========================================================================
test('2026-12-22/handover-reattaches: a new supervisor settles the handed-over turn once', async () => {
  const root = incidentRoot('delegate-incident-handover-');
  const runDir = join(root, 'run');
  const env = fixtureEnv(root, { MOCK_HOLD_MS: '30000', MOCK_SIGTERM_LOG: '1' });
  const command = writeFixtureImplementer(root);
  const session = {
    session_id: 'ses_mock_1',
    status: 'running',
    execution_snapshot: { state: 'running' },
    summary: { message_count: 3, user_messages: 1, final_answers: 0, tool_calls: 1, tool_results: 1 },
  };
  writeSessionState(env.MOCK_SESSION_FILE, session);
  const spec = writeSpec(root, [
    outageTask(root, 'turn', command, 'hold'),
    outageTask(root, 'next', command),
  ]);
  const manifestPath = join(runDir, 'manifest.json');
  const mockRuns = (brief) => readFileSync(env.MOCK_LOG, 'utf8')
    .split(String.fromCharCode(10))
    .filter(Boolean)
    .map((line) => JSON.parse(line))
    .filter((entry) => entry.kind === 'run' && (entry.argv ?? []).some((arg) => String(arg).endsWith(brief)));

  startRun(runDir, spec, env);
  const before = await waitForCondition(() => {
    const task = readJsonFile(manifestPath).tasks.turn;
    return task?.sessionId && task.status === 'running' ? task : null;
  }, 15_000, 'the running turn with a session id');

  const handed = JSON.parse(runNode(SUPERVISOR, ['handover', '--run', runDir, '--json'], env));
  assert.deepEqual(handed.tasks, ['turn']);
  const record = readJsonFile(manifestPath);
  assert.equal(typeof record.handover.at, 'string');
  assert.equal(record.tasks.turn.follow.active, true, 'the follow record is the handover record');
  assert.equal(record.tasks.next.status, 'queued', 'a queued task is not rebuilt');
  // SIGTERM would have made the transport stop the daemon turn; SIGKILL runs no
  // handler, so the fixture records nothing.
  assert.equal(readFileSync(env.MOCK_LOG, 'utf8').includes('"sigterm"'), false);

  const takeover = JSON.parse(runNode(
    SUPERVISOR,
    ['start', '--run-dir', runDir, '--take-over', '--verify-ms', '0'],
    env,
  ));
  assert.equal(takeover.tookOver, true);
  await waitForCondition(
    () => readJsonFile(manifestPath).tasks.turn?.follow?.confirmed === true,
    15_000,
    'the restored follow',
  );
  const delta = writeBrief(root, 'delta.md', 'Do not start a second turn.');
  const refusedContinue = runNodeThrows(SUPERVISOR, [
    'continue', '--run', runDir, '--task', 'turn', '--brief-file', delta,
  ], env);
  assert.match(refusedContinue, /is following; continue needs a finished task/);
  assert.equal(mockRuns('delta.md').length, 0);
  // The daemon turn ends while nobody is attached: the restored follow reports it.
  writeSessionState(env.MOCK_SESSION_FILE, {
    ...session,
    status: 'idle',
    execution_snapshot: { state: 'idle' },
    summary: { ...session.summary, message_count: 4, final_answers: 1 },
  });
  const settled = await waitForCondition(() => {
    const task = readJsonFile(manifestPath).tasks.turn;
    return TERMINAL_STATUSES.has(task?.status) ? task : null;
  }, 20_000, 'the settled turn');
  assert.equal(settled.status, 'completed');
  const terminal = readJournal(runDir).filter((event) => event.taskId === 'turn' && TERMINAL_STATUSES.has(event.to));
  assert.equal(terminal.length, 1, 'one terminal record for the attempt');
  assert.equal(settled.attempts.length, 1);
  assert.equal(settled.attempts[0].startedAt, before.startedAt, 'the attempt spans both supervisors');

  await waitForCondition(() => mockRuns('brief-next.md').length === 1, 15_000, 'the queued task launch');
  assert.equal(mockRuns('brief-next.md').length, 1, 'the queued task was launched once');

  await waitForCondition(
    () => TERMINAL_STATUSES.has(readJsonFile(manifestPath).tasks.next?.status),
    20_000,
    'the next task outcome',
  );
  closeRun(runDir, env);
  // One coordinator sends one command at a time: once the first take-over
  // completed there is no handover left, so a second one is refused and
  // nothing is launched again.
  const refused = runNodeThrows(
    SUPERVISOR,
    ['start', '--run-dir', runDir, '--take-over', '--verify-ms', '0'],
    env,
  );
  assert.match(refused, /--take-over needs a run that was handed over/);
  assert.equal(mockRuns('brief-next.md').length, 1, 'the second take-over launched nothing');
});

// A session that ended while nobody supervised it is reported as the worker's
// verdict, never as a completion: only a confirmed follow with a baseline can
// prove a final reply belongs to this turn.
test('2026-12-22/handover-unconfirmed: an ended session is read from its durable counts', async () => {
  const root = incidentRoot('delegate-incident-handover-ended-');
  const runDir = join(root, 'run');
  const env = fixtureEnv(root, { MOCK_HOLD_MS: '30000' });
  const command = writeFixtureImplementer(root);
  writeSessionState(env.MOCK_SESSION_FILE, {
    session_id: 'ses_mock_1',
    status: 'running',
    execution_snapshot: { state: 'running' },
    summary: { message_count: 3, user_messages: 1, final_answers: 0, tool_calls: 1, tool_results: 1 },
  });
  const spec = writeSpec(root, [outageTask(root, 'turn', command, 'hold')]);
  const manifestPath = join(runDir, 'manifest.json');

  startRun(runDir, spec, env);
  await waitForCondition(() => {
    const task = readJsonFile(manifestPath).tasks.turn;
    return task?.sessionId && task.status === 'running';
  }, 15_000, 'the running turn with a session id');
  runNode(SUPERVISOR, ['handover', '--run', runDir, '--json'], env);
  // The daemon turn ends before any supervisor observes it again.
  writeSessionState(env.MOCK_SESSION_FILE, {
    session_id: 'ses_mock_1',
    status: 'idle',
    execution_snapshot: { state: 'idle' },
    summary: { message_count: 4, user_messages: 1, final_answers: 1, tool_calls: 1, tool_results: 1 },
  });
  runNode(SUPERVISOR, ['start', '--run-dir', runDir, '--take-over', '--verify-ms', '0'], env);

  const settled = await waitForCondition(() => {
    const task = readJsonFile(manifestPath).tasks.turn;
    return TERMINAL_STATUSES.has(task?.status) ? task : null;
  }, 20_000, 'the unconfirmed follow outcome');
  assert.equal(settled.status, 'completed', 'a durable final reply decides, not the missing baseline');
  assert.equal(settled.follow.outcome, 'completed');
  assert.equal(settled.follow.evidence.finalAnswers, 1);
  assert.equal(settled.resultSource, 'daemon_session');
  const terminal = readJournal(runDir).filter((event) => event.taskId === 'turn' && TERMINAL_STATUSES.has(event.to));
  assert.equal(terminal.length, 1);
  closeRun(runDir, env);
});

// ===========================================================================
// 2026-12-22 - card 253: what a watcher prints describes what happened
//
// Two faces of one promise. An event flushed by the final cycle was printed
// and then declared "watch timed out" (exit 4), so the reader discarded an
// event the cursor had already consumed. And a task whose cancelled attempt
// was continued printed "result cancelled" for the completed attempt, because
// the previous attempt's visible result survived the re-dispatch.
// ===========================================================================
test('2026-12-22/card-253-last-attempt: a last-cycle event is a success and a continued attempt prints its own result', async () => {
  // Part 1 - the timeout branch. A full seat plus a steady local stream keeps
  // the external line held, so only the forced final cycle can flush it.
  const heldRoot = incidentRoot('delegate-incident-last-cycle-');
  const heldRun = join(heldRoot, 'run');
  mkdirSync(heldRun, { recursive: true });
  const journal = join(heldRun, 'events.jsonl');
  writeFileSync(join(heldRun, 'manifest.json'), JSON.stringify({
    version: 'delegate-supervisor.v1',
    runDir: heldRun,
    supervisorPid: process.pid,
    status: 'running',
    closed: false,
    seq: 1,
    startedAt: new Date().toISOString(),
    active: 1,
    maxConcurrency: 1,
    tasks: {},
  }), 'utf8');
  const inbox = join(heldRoot, 'inbox.log');
  writeFileSync(inbox, 'op: #9 arrived at the last moment\n', 'utf8');
  // One local event makes the first cycle hold the external line (a full seat
  // plus local work). The summary command is slower than the timeout and
  // appends the next cycle's local event before sleeping, so every cycle that
  // can run before the deadline holds the line too; it can only leave in the
  // forced final cycle. No timing race between an appender and the watcher.
  appendFileSync(journal, `${JSON.stringify({
    seq: 1,
    taskId: 'noise',
    implementer: 'sanad',
    workspace: heldRoot,
    from: 'running',
    to: 'completed',
    at: new Date().toISOString(),
  })}\n`, 'utf8');
  const slowSummary = join(heldRoot, 'slow-summary.mjs');
  writeFileSync(slowSummary, `
    import {appendFileSync, readFileSync} from 'node:fs';
    const journal = process.argv[2];
    let seq = 0;
    try {
      for (const line of readFileSync(journal, 'utf8').split(String.fromCharCode(10))) {
        if (!line.trim()) continue;
        try { seq = Math.max(seq, JSON.parse(line).seq ?? 0); } catch {}
      }
    } catch {}
    appendFileSync(journal, JSON.stringify({
      seq: seq + 1,
      taskId: 'noise',
      implementer: 'sanad',
      workspace: process.argv[3],
      from: 'running',
      to: 'completed',
      at: new Date().toISOString(),
    }) + String.fromCharCode(10));
    setTimeout(() => {}, 1200);
  `, 'utf8');
  const outcome = await new Promise((resolvePromise) => {
    const child = spawn(process.execPath, [
      SUPERVISOR, 'watch',
      '--run', heldRun,
      '--cursor', join(heldRoot, 'cursor.json'),
      '--external', `file:${inbox}`,
      '--summary-command', `"${process.execPath}" "${slowSummary}" "${journal}" "${heldRoot}"`,
      '--timeout-sec', '1',
      '--json',
    ], { stdio: ['ignore', 'pipe', 'pipe'] });
    let stdout = '';
    let stderr = '';
    child.stdout.setEncoding('utf8');
    child.stderr.setEncoding('utf8');
    child.stdout.on('data', (chunk) => { stdout += chunk; });
    child.stderr.on('data', (chunk) => { stderr += chunk; });
    child.on('close', (code, signal) => resolvePromise({ code, signal, stdout, stderr }));
  });
  assert.equal(outcome.code, 0, `a last-cycle event is a success, not a timeout: ${outcome.stderr}`);
  assert.doesNotMatch(outcome.stderr, /watch timed out/);
  const printed = outcome.stdout.trim().split('\n').filter(Boolean).map((line) => JSON.parse(line));
  assert.equal(
    printed.filter((entry) => String(entry.text ?? '').includes('#9 arrived at the last moment')).length,
    1,
    'the held event is printed exactly once',
  );

  const replay = spawnSync(process.execPath, [
    SUPERVISOR, 'watch', '--external', `file:${inbox}`,
    '--cursor', join(heldRoot, 'cursor.json'), '--once', '--timeout-sec', '1', '--json',
  ], { encoding: 'utf8', timeout: 5_000 });
  assert.equal(replay.status, 4, replay.stderr);
  assert.match(replay.stderr, /watch timed out/);
  assert.equal(replay.stdout, '', 'an external event must not replay from the saved cursor');

  // Part 2 - a continued attempt's line. Attempt 1 holds until it is cancelled;
  // attempt 2 completes, and its event must not repeat attempt 1's verdict.
  const root = incidentRoot('delegate-incident-continued-result-');
  const runDir = join(root, 'run');
  const env = fixtureEnv(root, { MOCK_HOLD_MS: '30000', MOCK_RUN_RESULT: 'completed' });
  const command = writeFixtureImplementer(root);
  const spec = writeSpec(root, [outageTask(root, 'ladder', command, 'hold')]);
  const manifestPath = join(runDir, 'manifest.json');
  startRun(runDir, spec, env);
  await waitForCondition(() => {
    const task = readJsonFile(manifestPath).tasks.ladder;
    return task?.sessionId && task.status === 'running' ? task : null;
  }, 20_000, 'the running first attempt');
  runNode(SUPERVISOR, ['cancel', '--run', runDir, '--task', 'ladder', '--json'], env);
  await waitForCondition(() => {
    const task = readJsonFile(manifestPath).tasks.ladder;
    return TERMINAL_STATUSES.has(task?.status) ? task : null;
  }, 20_000, 'the cancelled first attempt');
  // One session per task: the daemon stop must settle before a re-dispatch.
  await waitForCondition(
    () => readJournal(runDir).find((event) => event.kind === 'session_stop'),
    20_000,
    'the session stop of the cancelled attempt',
  );

  const delta = writeBrief(root, 'delta.md', 'Delta: the next attempt completes.');
  runNode(SUPERVISOR, [
    'continue', '--run', runDir, '--task', 'ladder', '--brief-file', delta, '--json', '--verify-sec', '5',
  ], env);
  await waitForCondition(() => {
    const task = readJsonFile(manifestPath).tasks.ladder;
    return task?.attempt === 2 && TERMINAL_STATUSES.has(task.status) ? task : null;
  }, 20_000, 'the completed second attempt');

  const events = runNode(SUPERVISOR, [
    'watch', '--run', runDir, '--cursor', join(root, 'cursor.json'), '--once', '--json',
  ], env).trim().split('\n').filter(Boolean).map((line) => JSON.parse(line));
  const completedEvent = events.find((entry) => entry.to === 'completed');
  assert.ok(completedEvent, 'the completed attempt is printed');
  assert.equal(completedEvent.result?.status, 'completed', 'the line carries the completed attempt result');
  assert.doesNotMatch(completedEvent.line, /result cancelled/);
  closeRun(runDir, env);
});

// ===========================================================================
// 2026-12-22 - card 280: a finished task's pid is not its worker
//
// The OS reuses process numbers. A finished task kept its old pid in the
// manifest, that number became an unrelated process (a browser page in the
// live report), and the next round was refused as if its worker were alive.
// The promise: only a worker this supervisor still owns can refuse, and the
// unrelated process is never signalled.
// ===========================================================================
test('2026-12-22/card-280-reused-pid: a finished task is never blocked by a number that now belongs to another process', async () => {
  const root = incidentRoot('delegate-incident-reused-pid-');
  const runDir = join(root, 'run');
  const env = fixtureEnv(root, { MOCK_RUN_RESULT: 'completed' });
  const command = writeFixtureImplementer(root);
  const spec = writeSpec(root, [outageTask(root, 'reused', command)]);
  const manifestPath = join(runDir, 'manifest.json');
  const started = startRun(runDir, spec, env);
  const finished = await waitForCondition(() => {
    const task = readJsonFile(manifestPath).tasks.reused;
    return TERMINAL_STATUSES.has(task?.status) ? task : null;
  }, 20_000, 'the finished task');
  assert.ok(Number.isInteger(finished.pid), 'the finished task records the worker pid it owned');

  // Hand the idle run over and let this test process inherit the old number:
  // it is the harmless "other" process whose pid the next round must ignore.
  runNode(SUPERVISOR, ['handover', '--run', runDir, '--json'], env);
  await waitForCondition(() => !processIsAlive(started.supervisorPid), 10_000, 'the handed-over supervisor exit');
  const previous = readJsonFile(manifestPath);
  previous.tasks.reused.pid = process.pid;
  writeFileSync(manifestPath, JSON.stringify(previous, null, 2), 'utf8');

  runNode(SUPERVISOR, ['start', '--run-dir', runDir, '--take-over', '--verify-ms', '0'], env);
  // The start handshake returns before the new worker rewrites the manifest;
  // a control request sent at the old pid would find a dead supervisor.
  await waitForCondition(() => {
    const record = readJsonFile(manifestPath);
    return record.status === 'running'
      && record.supervisorPid !== started.supervisorPid
      && processIsAlive(record.supervisorPid)
      ? record
      : null;
  }, 10_000, 'the new supervisor');
  const delta = writeBrief(root, 'delta.md', 'Delta: the next round starts.');
  const continued = JSON.parse(runNode(SUPERVISOR, [
    'continue', '--run', runDir, '--task', 'reused', '--brief-file', delta, '--json', '--verify-sec', '5',
  ], env));
  assert.equal(continued.attempt, 2, 'the new round starts');

  const next = await waitForCondition(() => {
    const task = readJsonFile(manifestPath).tasks.reused;
    return task?.attempt === 2 && TERMINAL_STATUSES.has(task.status) ? task : null;
  }, 20_000, 'the completed second round');
  assert.equal(next.status, 'completed');
  assert.notEqual(next.pid, process.pid, 'the inherited number is cleared, never kept as the worker');
  // This test process is the "other" process: reaching this line proves it was
  // neither killed nor signalled.
  assert.equal(processIsAlive(process.pid), true);
  closeRun(runDir, env);
});
