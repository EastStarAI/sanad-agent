// The watch line names the model and the provider's usage limits.
//
// These tests drive the real watch command against fixture run directories and
// a fake `sanad` command (a node script named `sanad`); no real provider or
// daemon is ever called.

import assert from 'node:assert/strict';
import { spawn, spawnSync } from 'node:child_process';
import { chmodSync, mkdirSync, mkdtempSync, readFileSync, realpathSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join, resolve } from 'node:path';
import test from 'node:test';
import { fileURLToPath } from 'node:url';

const HERE = dirname(fileURLToPath(import.meta.url));
const SKILL = resolve(HERE, '..');
const SUPERVISOR = join(SKILL, 'scripts', 'supervisor.mjs');
const BASE_NOW_MS = Date.parse('2026-12-23T10:00:00.000Z');
const PROVIDER_ID = '00000000-1111-2222-3333-444444444444';
const MISSING_PROVIDER_ID = 'abcdef12-9999-8888-7777-666666666666';

function createFixture(name) {
  const root = realpathSync(mkdtempSync(join(tmpdir(), name)));
  const config = join(root, 'config');
  mkdirSync(join(config, 'delegate-task-supervisor'), { recursive: true });
  const env = {
    ...process.env,
    XDG_CONFIG_HOME: config,
    APPDATA: config,
    SANAD_WATCH_FAKE_LOG: join(root, 'calls.log'),
  };
  delete env.SANAD_STATE_HOME;
  delete env.SANAD_HOME;
  const fake = join(root, 'sanad');
  writeFileSync(fake, `#!/usr/bin/env node
const fs = require('fs');
const path = require('path');
const args = process.argv.slice(2);
const dir = ${JSON.stringify(root)};
const log = process.env.SANAD_WATCH_FAKE_LOG;
const record = () => { if (log) fs.appendFileSync(log, JSON.stringify(args) + '\\n'); };
if (args[0] === '--version') { process.stdout.write('Sanad 0.0.0\\nCommit: 0000000\\n'); process.exit(0); }
if (args[0] === 'providers' && args[1] === 'usage') {
  record();
  const mode = fs.readFileSync(path.join(dir, 'usage-mode'), 'utf8').trim();
  if (mode === 'hang') { setTimeout(() => {}, 30000); return; }
  if (mode === 'stubborn') {
    process.on('SIGTERM', () => {});
    require('child_process').spawn(process.execPath, [
      '-e', 'process.on("SIGTERM", () => {}); setTimeout(() => {}, 15000);',
    ], { stdio: 'inherit' });
    setTimeout(() => {}, 15000);
    return;
  }
  if (mode === 'notice') {
    process.stderr.write('notice: account limits follow\\n');
    process.stdout.write('notice: usage' + String.fromCharCode(10));
  }
  process.stdout.write(fs.readFileSync(path.join(dir, 'usage.json'), 'utf8'));
  process.exit(0);
}
if (args[0] === 'providers') {
  record();
  if (fs.existsSync(path.join(dir, 'providers.json'))) {
    process.stdout.write(fs.readFileSync(path.join(dir, 'providers.json'), 'utf8'));
  }
  process.exit(0);
}
process.exit(1);
`, 'utf8');
  chmodSync(fake, 0o755);
  return {
    root,
    fake,
    env,
    setUsageMode(mode) { writeFileSync(join(root, 'usage-mode'), `${mode}\n`, 'utf8'); },
    setUsage(json) { writeFileSync(join(root, 'usage.json'), `${JSON.stringify(json)}\n`, 'utf8'); },
    setProviders(json) {
      writeFileSync(join(root, 'providers.json'), `${JSON.stringify(json)}\n`, 'utf8');
    },
    calls() {
      try {
        const lines = readFileSync(join(root, 'calls.log'), 'utf8').split(/\r?\n/).filter(Boolean);
        return lines.map((line) => JSON.parse(line));
      } catch {
        return [];
      }
    },
    cleanup() { rmSync(root, { recursive: true, force: true }); },
  };
}

function writeRun(root, { tasks = {}, events = [], specTasks = [] }) {
  const runDir = join(root, 'run');
  mkdirSync(runDir, { recursive: true });
  writeFileSync(join(runDir, 'manifest.json'), JSON.stringify({
    version: 'delegate-supervisor.v1',
    runDir,
    supervisorPid: process.pid,
    status: 'running',
    closed: false,
    seq: events.length,
    startedAt: new Date(BASE_NOW_MS).toISOString(),
    active: 0,
    maxConcurrency: 2,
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

function specTask(fx, runDir, id, { implementer = 'sanad', provider, model } = {}) {
  const args = ['run', '--brief-file', join(runDir, `${id}-brief.md`), '--out-dir', join(runDir, id)];
  if (provider) args.push('--provider', provider);
  if (model) args.push('--model', model);
  return {
    id,
    implementer,
    workspace: fx.root,
    spawnCwd: fx.root,
    command: fx.fake,
    args,
    resultPath: join(runDir, `${id}.result.json`),
  };
}

function watchOnce(fx, runDir) {
  return spawnSync(process.execPath, [
    SUPERVISOR, 'watch', '--run', runDir, '--cursor', join(fx.root, 'cursor.json'), '--once',
  ], { encoding: 'utf8', env: fx.env, timeout: 30_000 });
}

test('a completed sanad task prints its model, provider display name, and usage limits', () => {
  const fx = createFixture('delegate-watch-route-normal-');
  try {
    fx.setUsageMode('normal');
    fx.setProviders({ providers: [{ id: PROVIDER_ID, display_name: 'OpenCodeGo' }] });
    fx.setUsage({
      status: 'available',
      provider_template_id: 'opencode-go',
      windows: [
        { type: 'session', used_percent: 24.0, reset_at: '2026-12-23T14:00:00.000Z' },
        { type: 'weekly', used_percent: 41.0, reset_at: '2026-12-28T00:00:00.000Z' },
        { type: 'monthly', used_percent: 5.0, reset_at: '2027-01-01T00:00:00.000Z' },
      ],
    });
    const runDir = writeRun(fx.root, {
      tasks: { 'task-a': { status: 'completed' } },
      events: [transition(fx.root, 1, 'task-a', 'running', 'completed')],
      specTasks: [specTask(fx, join(fx.root, 'run'), 'task-a', {
        provider: PROVIDER_ID,
        model: 'deepseek-v4.1-flash',
      })],
    });
    const result = watchOnce(fx, runDir);
    assert.equal(result.status, 0, result.stderr);
    assert.match(result.stdout, /  ROUTE  deepseek-v4\.1-flash on OpenCodeGo  limits session 24% weekly 41% monthly 5%/);
    assert.doesNotMatch(result.stdout, /reset /, 'no reset time below 80%');
  } finally {
    fx.cleanup();
  }
});

test('a notice line before the JSON is ignored and a window at 80% or more names its reset time', () => {
  const fx = createFixture('delegate-watch-route-notice-');
  try {
    fx.setUsageMode('notice');
    fx.setProviders({ providers: [{ id: PROVIDER_ID, display_name: 'OpenCodeGo' }] });
    fx.setUsage({
      status: 'available',
      provider_template_id: 'opencode-go',
      windows: [
        { type: 'session', used_percent: 54.0, reset_at: '2026-12-23T14:00:00.000Z' },
        { type: 'weekly', used_percent: 82.5, reset_at: '2026-12-28T00:00:00.000Z' },
        { type: 'monthly', used_percent: 5.0, reset_at: '2027-01-01T00:00:00.000Z' },
      ],
    });
    const runDir = writeRun(fx.root, {
      tasks: {
        'task-a': {
          status: 'completed',
          sessionId: 'ses-1',
          route: { sessionId: 'ses-1', providerInstanceId: PROVIDER_ID, model: 'observed-model' },
        },
      },
      events: [transition(fx.root, 1, 'task-a', 'running', 'completed')],
      specTasks: [specTask(fx, join(fx.root, 'run'), 'task-a', {
        provider: 'spec-provider',
        model: 'spec-model',
      })],
    });
    const result = watchOnce(fx, runDir);
    assert.equal(result.status, 0, result.stderr);
    assert.match(
      result.stdout,
      /  ROUTE  observed-model on OpenCodeGo  limits session 54% weekly 82\.5% reset 2026-12-28T00:00:00\.000Z monthly 5%/,
      result.stdout,
    );
  } finally {
    fx.cleanup();
  }
});

test('a continued task with no route flags uses the event result-file for its route and usage', () => {
  const fx = createFixture('delegate-watch-route-continued-');
  try {
    fx.setUsageMode('normal');
    fx.setProviders({ providers: [{ id: PROVIDER_ID, display_name: 'OpenCodeGo' }] });
    fx.setUsage({ status: 'available', windows: [{ type: 'weekly', used_percent: 41 }] });
    const resultPath = join(fx.root, 'run', 'task-a.result.json');
    const spec = specTask(fx, join(fx.root, 'run'), 'task-a');
    spec.args = ['continue', 'ses-1'];
    const runDir = writeRun(fx.root, {
      tasks: { 'task-a': { status: 'completed', result: { status: 'completed', path: resultPath } } },
      events: [transition(fx.root, 1, 'task-a', 'running', 'completed')],
      specTasks: [spec],
    });
    writeFileSync(resultPath, JSON.stringify({
      status: 'completed', provider_instance_id: PROVIDER_ID, provider: 'opencode-go', model: 'continued-model',
    }));
    const result = watchOnce(fx, runDir);
    assert.equal(result.status, 0, result.stderr);
    assert.ok(result.stdout.includes(`result-file ${resultPath}`), result.stdout);
    assert.match(result.stdout, /  ROUTE  continued-model on OpenCodeGo  limits weekly 41%/, result.stdout);
    assert.deepEqual(fx.calls().filter((args) => args[1] === 'usage'), [['providers', 'usage', PROVIDER_ID, '--json']]);
  } finally {
    fx.cleanup();
  }
});

test('an unsupported usage response prints limits unknown and keeps the event exit code', () => {
  const fx = createFixture('delegate-watch-route-unsupported-');
  try {
    fx.setUsageMode('normal');
    fx.setProviders({ providers: [{ id: PROVIDER_ID, display_name: 'OpenCodeGo' }] });
    fx.setUsage({
      status: 'unsupported',
      provider_template_id: 'opencode-go',
      reason: 'no_usage_adapter_for_template',
    });
    const runDir = writeRun(fx.root, {
      tasks: { 'task-a': { status: 'failed' } },
      events: [transition(fx.root, 1, 'task-a', 'running', 'failed')],
      specTasks: [specTask(fx, join(fx.root, 'run'), 'task-a', {
        provider: PROVIDER_ID,
        model: 'deepseek-v4.1-flash',
      })],
    });
    const result = watchOnce(fx, runDir);
    assert.equal(result.status, 0, result.stderr);
    assert.match(result.stdout, /  ROUTE  deepseek-v4\.1-flash on OpenCodeGo  limits unknown/);
  } finally {
    fx.cleanup();
  }
});

test('a hanging usage read never delays the event and prints limits unknown within the bound', async () => {
  const fx = createFixture('delegate-watch-route-timeout-');
  try {
    fx.setUsageMode('hang');
    fx.setProviders({ providers: [] });
    const runDir = writeRun(fx.root, {
      tasks: { 'task-a': { status: 'blocked' } },
      events: [transition(fx.root, 1, 'task-a', 'running', 'blocked')],
      specTasks: [specTask(fx, join(fx.root, 'run'), 'task-a', {
        provider: MISSING_PROVIDER_ID,
        model: 'deepseek-v4.1-flash',
      })],
    });
    const startedAt = Date.now();
    const child = spawn(process.execPath, [
      SUPERVISOR, 'watch', '--run', runDir, '--cursor', join(fx.root, 'cursor.json'), '--once',
    ], { env: fx.env, stdio: ['ignore', 'pipe', 'pipe'] });
    let stdout = '';
    let stderr = '';
    child.stdout.setEncoding('utf8');
    child.stderr.setEncoding('utf8');
    child.stdout.on('data', (chunk) => { stdout += chunk; });
    child.stderr.on('data', (chunk) => { stderr += chunk; });
    const exit = new Promise((resolvePromise) => {
      child.once('close', (status) => resolvePromise(status));
    });
    const eventDeadline = Date.now() + 3_000;
    while (!stdout.includes('running -> blocked') && Date.now() < eventDeadline) {
      await new Promise((resolvePromise) => setTimeout(resolvePromise, 25));
    }
    assert.ok(stdout.includes('running -> blocked'), `the event is not delayed (out: ${stdout} err: ${stderr})`);
    const eventSeenMs = Date.now() - startedAt;
    assert.ok(eventSeenMs < 3_000, `the event printed after ${eventSeenMs}ms`);
    const status = await exit;
    const totalMs = Date.now() - startedAt;
    assert.equal(status, 0, stderr);
    assert.ok(totalMs >= 4_000 && totalMs < 12_000, `the limits read stays bounded (took ${totalMs}ms)`);
    assert.match(
      stdout,
      /  ROUTE  deepseek-v4\.1-flash on abcdef12  limits unknown/,
      stdout,
    );
  } finally {
    fx.cleanup();
  }
});

test('two tasks on one provider make one usage read and both print the limits', () => {
  const fx = createFixture('delegate-watch-route-shared-');
  try {
    fx.setUsageMode('normal');
    fx.setProviders({ providers: [{ id: PROVIDER_ID, display_name: 'OpenCodeGo' }] });
    fx.setUsage({
      status: 'available',
      provider_template_id: 'opencode-go',
      windows: [
        { type: 'session', used_percent: 24.0, reset_at: '2026-12-23T14:00:00.000Z' },
        { type: 'weekly', used_percent: 41.0, reset_at: '2026-12-28T00:00:00.000Z' },
        { type: 'monthly', used_percent: 5.0, reset_at: '2027-01-01T00:00:00.000Z' },
      ],
    });
    const runDir = writeRun(fx.root, {
      tasks: {
        'task-a': { status: 'completed' },
        'task-b': { status: 'completed' },
      },
      events: [
        transition(fx.root, 1, 'task-a', 'running', 'completed'),
        transition(fx.root, 2, 'task-b', 'running', 'completed'),
      ],
      specTasks: [
        specTask(fx, join(fx.root, 'run'), 'task-a', { provider: PROVIDER_ID, model: 'model-a' }),
        specTask(fx, join(fx.root, 'run'), 'task-b', { provider: PROVIDER_ID, model: 'model-b' }),
      ],
    });
    const result = watchOnce(fx, runDir);
    assert.equal(result.status, 0, result.stderr);
    assert.match(result.stdout, /  ROUTE  model-a on OpenCodeGo  limits session 24% weekly 41% monthly 5%/);
    assert.match(result.stdout, /  ROUTE  model-b on OpenCodeGo  limits session 24% weekly 41% monthly 5%/);
    const calls = fx.calls();
    const usageCalls = calls.filter((argv) => argv[0] === 'providers' && argv[1] === 'usage');
    const providerCalls = calls.filter((argv) => argv[0] === 'providers' && argv[1] !== 'usage');
    assert.equal(usageCalls.length, 1, `one usage read per provider per batch: ${JSON.stringify(calls)}`);
    assert.equal(providerCalls.length, 1, `one provider-name read per batch: ${JSON.stringify(calls)}`);
  } finally {
    fx.cleanup();
  }
});

test('an agy task prints its model and limits unknown without any call', () => {
  const fx = createFixture('delegate-watch-route-agy-');
  try {
    fx.setUsageMode('normal');
    const runDir = writeRun(fx.root, {
      tasks: { 'task-a': { implementer: 'agy', status: 'completed' } },
      events: [transition(fx.root, 1, 'task-a', 'running', 'completed', { implementer: 'agy' })],
      specTasks: [specTask(fx, join(fx.root, 'run'), 'task-a', {
        implementer: 'agy',
        model: 'gemini-3-pro',
      })],
    });
    const result = watchOnce(fx, runDir);
    assert.equal(result.status, 0, result.stderr);
    assert.match(result.stdout, /  ROUTE  gemini-3-pro on agy  limits unknown/);
    assert.deepEqual(fx.calls(), [], 'no command was called for an agy task');
  } finally {
    fx.cleanup();
  }
});

test('a usage command that ignores SIGTERM and leaves a descendant on its pipes cannot keep watch --once alive', async () => {
  const fx = createFixture('delegate-watch-route-stubborn-');
  try {
    fx.setUsageMode('stubborn');
    fx.setProviders({ providers: [] });
    const runDir = writeRun(fx.root, {
      tasks: { 'task-a': { status: 'completed' } },
      events: [transition(fx.root, 1, 'task-a', 'running', 'completed')],
      specTasks: [specTask(fx, join(fx.root, 'run'), 'task-a', {
        provider: MISSING_PROVIDER_ID,
        model: 'deepseek-v4.1-flash',
      })],
    });
    const startedAt = Date.now();
    const child = spawn(process.execPath, [
      SUPERVISOR, 'watch', '--run', runDir, '--cursor', join(fx.root, 'cursor.json'), '--once',
    ], { env: fx.env, stdio: ['ignore', 'pipe', 'pipe'] });
    let stdout = '';
    child.stdout.setEncoding('utf8');
    child.stdout.on('data', (chunk) => { stdout += chunk; });
    let deadlineHandle = null;
    const exit = await Promise.race([
      new Promise((resolvePromise) => child.once('close', (status) => resolvePromise(status))),
      new Promise((resolvePromise) => {
        deadlineHandle = setTimeout(() => {
          try { child.kill('SIGKILL'); } catch {}
          resolvePromise('timeout');
        }, 12_000);
      }),
    ]);
    clearTimeout(deadlineHandle);
    const totalMs = Date.now() - startedAt;
    assert.equal(exit, 0, `watch --once exited with ${exit} after ${totalMs}ms: ${stdout}`);
    assert.ok(totalMs < 9_000, `watch --once must end at the 5 s bound, took ${totalMs}ms`);
    assert.match(stdout, /  ROUTE  deepseek-v4\.1-flash on abcdef12  limits unknown/, stdout);
  } finally {
    fx.cleanup();
  }
});
