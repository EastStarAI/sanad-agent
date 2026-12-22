import assert from 'node:assert/strict';
import { execFileSync, spawnSync } from 'node:child_process';
import { existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join, resolve } from 'node:path';
import test from 'node:test';
import { fileURLToPath } from 'node:url';

const HERE = dirname(fileURLToPath(import.meta.url));
const SUPERVISOR = resolve(HERE, '..', 'scripts', 'supervisor.mjs');

function runNode(script, args, env) {
  return execFileSync(process.execPath, [script, ...args], { encoding: 'utf8', env });
}

function runNodeThrows(script, args, env) {
  try {
    execFileSync(process.execPath, [script, ...args], {
      encoding: 'utf8',
      env,
      stdio: ['ignore', 'pipe', 'pipe'],
    });
    assert.fail('command expected to fail');
  } catch (error) {
    return { code: error.status, output: `${error.stdout || ''}\n${error.stderr || ''}` };
  }
}

function seatPath(configRoot) {
  return join(configRoot, 'delegate-task-supervisor', 'supervisor-seat.json');
}

function writeSeat(configRoot, record) {
  const path = seatPath(configRoot);
  mkdirSync(dirname(path), { recursive: true });
  writeFileSync(path, `${JSON.stringify(record, null, 2)}\n`, 'utf8');
}

function fixture() {
  const root = mkdtempSync(join(tmpdir(), 'delegate-single-instance-test-'));
  const config = join(root, 'config');
  mkdirSync(config, { recursive: true });
  const emptySpec = join(root, 'empty.json');
  writeFileSync(emptySpec, JSON.stringify({ tasks: [] }), 'utf8');
  const env = { ...process.env, XDG_CONFIG_HOME: config };
  return { root, config, emptySpec, env };
}

// A watcher that never delivers an event is the deterministic stand-in for a
// dropped filesystem event, which the acknowledgement wait must survive.
function blindWatchEnv(root, env) {
  const hook = join(root, 'no-watch.cjs');
  writeFileSync(hook, "require('node:fs').watch = () => ({ on() {}, once() {}, close() {} });\n", 'utf8');
  return { ...env, NODE_OPTIONS: `${env.NODE_OPTIONS ?? ''} --require ${hook}`.trim() };
}

test('start refuses while another supervisor pid is alive and names it', () => {
  const { root, config, emptySpec, env } = fixture();
  const runDir = join(root, 'new-run');
  const liveRunDir = join(root, 'live-run');
  try {
    writeSeat(config, {
      version: 'delegate-supervisor-seat.v1',
      pid: process.pid,
      runDir: liveRunDir,
      startedAt: new Date().toISOString(),
    });
    const refused = runNodeThrows(SUPERVISOR, ['start', '--spec', emptySpec, '--run-dir', runDir], env);
    assert.notEqual(refused.code, 0);
    assert.match(refused.output, new RegExp(String(process.pid)));
    assert.match(refused.output, new RegExp(liveRunDir.replace(/[/\\]/g, '.')));
    assert.equal(existsSync(join(runDir, 'manifest.json')), false);
    const seat = JSON.parse(readFileSync(seatPath(config), 'utf8'));
    assert.equal(seat.pid, process.pid);
    assert.equal(seat.runDir, liveRunDir);
  } finally {
    rmSync(root, { recursive: true, force: true });
  }
});

test('start replaces a stale record whose pid is dead', () => {
  const { root, config, emptySpec, env } = fixture();
  const runDir = join(root, 'run');
  try {
    const dead = spawnSync(process.execPath, ['-e', 'process.exit(0)']);
    writeSeat(config, {
      version: 'delegate-supervisor-seat.v1',
      pid: dead.pid,
      runDir: join(root, 'dead-run'),
      startedAt: new Date().toISOString(),
    });
    const started = JSON.parse(runNode(SUPERVISOR, ['start', '--spec', emptySpec, '--run-dir', runDir], env));
    try {
      const seat = JSON.parse(readFileSync(seatPath(config), 'utf8'));
      assert.equal(seat.pid, started.supervisorPid);
      assert.equal(seat.runDir, runDir);
    } finally {
      runNode(SUPERVISOR, ['close', '--run', runDir, '--wait'], env);
    }
  } finally {
    rmSync(root, { recursive: true, force: true });
  }
});

test('start records its supervisor when no record exists', () => {
  const { root, config, emptySpec, env } = fixture();
  const runDir = join(root, 'run');
  try {
    assert.equal(existsSync(seatPath(config)), false);
    const started = JSON.parse(runNode(SUPERVISOR, ['start', '--spec', emptySpec, '--run-dir', runDir], env));
    try {
      const seat = JSON.parse(readFileSync(seatPath(config), 'utf8'));
      assert.equal(seat.pid, started.supervisorPid);
      assert.equal(seat.runDir, runDir);
    } finally {
      runNode(SUPERVISOR, ['close', '--run', runDir, '--wait'], env);
    }
  } finally {
    rmSync(root, { recursive: true, force: true });
  }
});

test('close is acknowledged and waited out when the requests watcher delivers nothing', () => {
  const { root, env } = fixture();
  const runDir = join(root, 'run');
  const workspace = join(root, 'workspace');
  mkdirSync(workspace, { recursive: true });
  // The task outlives the acknowledgement, so `--wait` also has to observe a
  // completion that no watcher event can announce.
  const worker = join(root, 'worker.mjs');
  writeFileSync(worker, `
    import { mkdirSync, writeFileSync } from 'node:fs';
    import { dirname } from 'node:path';
    const [delay, resultPath] = process.argv.slice(2);
    mkdirSync(dirname(resultPath), { recursive: true });
    setTimeout(() => {
      writeFileSync(resultPath, JSON.stringify({ status: 'completed', exitCode: 0 }));
      process.exit(0);
    }, Number(delay));
  `, 'utf8');
  const resultPath = join(root, 'out', 'result.json');
  const specPath = join(root, 'tasks.json');
  writeFileSync(specPath, JSON.stringify({ tasks: [{
    id: 'slow',
    implementer: 'opencode',
    workspace,
    command: process.execPath,
    args: [worker, '1500', resultPath],
    resultPath,
    timelinePath: join(root, 'out', 'events.jsonl'),
    timelineFormat: 'jsonl',
  }] }), 'utf8');
  const blindEnv = blindWatchEnv(root, env);
  try {
    runNode(SUPERVISOR, ['start', '--spec', specPath, '--run-dir', runDir], blindEnv);
    runNode(SUPERVISOR, ['close', '--run', runDir, '--wait'], blindEnv);
    assert.equal(JSON.parse(readFileSync(join(runDir, 'manifest.json'), 'utf8')).status, 'completed');
  } finally {
    rmSync(root, { recursive: true, force: true });
  }
});

test('run-scoped commands keep working while the seat is held', () => {
  const { root, emptySpec, env } = fixture();
  const runDir = join(root, 'run');
  try {
    runNode(SUPERVISOR, ['start', '--spec', emptySpec, '--run-dir', runDir], env);
    try {
      const status = JSON.parse(runNode(SUPERVISOR, ['status', '--run', runDir, '--json'], env));
      assert.equal(status.runDir, resolve(runDir));
      const heldSpec = join(root, 'held.json');
      writeFileSync(heldSpec, JSON.stringify({ tasks: [] }), 'utf8');
      const added = JSON.parse(runNode(SUPERVISOR, ['add', '--run', runDir, '--spec', heldSpec, '--json'], env));
      assert.equal(added.added, true);
    } finally {
      runNode(SUPERVISOR, ['close', '--run', runDir, '--wait'], env);
    }
  } finally {
    rmSync(root, { recursive: true, force: true });
  }
});
