// Focused tests for scripts/timing-report.mjs.
//
// Every fixture is a synthetic supervisor run and test-queue record set built
// in a temporary directory, so the tests protect the record parsing, the wait
// mapping, the queue association and the calibration aggregation without any
// live run.

import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { execFileSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';

const script = path.join(path.dirname(fileURLToPath(import.meta.url)), '..', 'scripts', 'timing-report.mjs');

function write(file, content) {
  fs.mkdirSync(path.dirname(file), { recursive: true });
  fs.writeFileSync(file, content);
}

function writeJson(file, value) {
  write(file, `${JSON.stringify(value, null, 2)}\n`);
}

function writeRunRecord(file, record) {
  fs.mkdirSync(path.dirname(file), { recursive: true });
  fs.appendFileSync(file, `${JSON.stringify(record)}\n`);
}

function event(seq, taskId, from, to, at, extra = {}) {
  return JSON.stringify({ seq, taskId, from, to, at, ...extra });
}

function buildRun(root) {
  const runDir = path.join(root, 'run');
  const outDir = path.join(root, 'out');
  writeJson(path.join(outDir, 'write', 'result.json'), {
    provider: 'opencode-go',
    model: 'deepseek-v4.1-flash',
    status: 'completed',
  });
  writeJson(path.join(outDir, 'review', 'result.json'), {
    provider: 'opencode-go',
    model: 'deepseek-v4.1-flash',
    status: 'completed',
  });
  writeJson(path.join(runDir, 'manifest.json'), {
    version: 'delegate-supervisor.v1',
    tasks: {
      'write-100-demo': {
        id: 'write-100-demo',
        workspace: path.join(root, 'missing-worktree'),
        status: 'completed',
        startedAt: '2026-01-01T10:05:00.000Z',
        finishedAt: '2026-01-01T10:30:00.000Z',
        attempts: [
          {
            attempt: 1,
            startedAt: '2026-01-01T10:05:00.000Z',
            finishedAt: '2026-01-01T10:20:00.000Z',
            status: 'completed',
            result: { path: path.join(outDir, 'write', 'result.json') },
          },
          {
            attempt: 2,
            startedAt: '2026-01-01T10:25:00.000Z',
            finishedAt: '2026-01-01T10:30:00.000Z',
            status: 'completed',
            result: { path: path.join(outDir, 'write', 'result.json') },
          },
        ],
      },
      'review-100-demo': {
        id: 'review-100-demo',
        workspace: path.join(root, 'missing-worktree'),
        status: 'completed',
        startedAt: '2026-01-01T10:21:00.000Z',
        finishedAt: '2026-01-01T11:02:00.000Z',
        attempts: [
          {
            attempt: 1,
            startedAt: '2026-01-01T10:21:00.000Z',
            finishedAt: '2026-01-01T10:24:00.000Z',
            status: 'completed',
            result: { path: path.join(outDir, 'review', 'result.json') },
          },
          {
            attempt: 2,
            startedAt: '2026-01-01T10:32:00.000Z',
            finishedAt: '2026-01-01T10:34:00.000Z',
            status: 'completed',
            result: { path: path.join(outDir, 'review', 'result.json') },
          },
        ],
      },
    },
  });
  writeJson(path.join(runDir, 'tasks.json'), {
    version: 'delegate-task-spec.v1',
    tasks: [
      {
        id: 'write-100-demo',
        args: ['run', '--provider', 'opencode-go', '--model', 'deepseek-v4.1-flash'],
      },
      { id: 'review-100-demo', args: ['run'] },
    ],
  });
  write(
    path.join(runDir, 'events.jsonl'),
    [
      event(1, 'write-100-demo', 'held', 'held', '2026-01-01T10:00:00.000Z'),
      event(2, 'write-100-demo', 'held', 'queued', '2026-01-01T10:01:00.000Z'),
      event(3, 'write-100-demo', 'queued', 'running', '2026-01-01T10:05:00.000Z'),
      event(4, 'write-100-demo', 'running', 'session_pinned', '2026-01-01T10:05:01.000Z', { kind: 'session_pinned' }),
      event(5, 'write-100-demo', 'running', 'completed', '2026-01-01T10:20:00.000Z'),
      event(6, 'write-100-demo', 'completed', 'continue_requested', '2026-01-01T10:25:00.000Z', { kind: 'continue_requested' }),
      event(7, 'write-100-demo', 'completed', 'queued', '2026-01-01T10:25:00.000Z'),
      event(8, 'write-100-demo', 'queued', 'running', '2026-01-01T10:25:00.000Z'),
      event(9, 'write-100-demo', 'running', 'retrying', '2026-01-01T10:27:00.000Z', { cause: 'rate_limit' }),
      event(10, 'write-100-demo', 'retrying', 'running', '2026-01-01T10:28:00.000Z'),
      event(11, 'write-100-demo', 'running', 'completed', '2026-01-01T10:30:00.000Z'),
      event(12, 'review-100-demo', 'held', 'queued', '2026-01-01T10:20:30.000Z'),
      event(13, 'review-100-demo', 'queued', 'running', '2026-01-01T10:21:00.000Z'),
      event(14, 'review-100-demo', 'running', 'completed', '2026-01-01T10:24:00.000Z'),
      event(15, 'review-100-demo', 'completed', 'continue_requested', '2026-01-01T10:32:00.000Z', {
        kind: 'continue_requested',
      }),
      event(16, 'review-100-demo', 'completed', 'queued', '2026-01-01T10:32:00.000Z'),
      event(17, 'review-100-demo', 'queued', 'running', '2026-01-01T10:32:00.000Z'),
      event(18, 'review-100-demo', 'running', 'completed', '2026-01-01T10:34:00.000Z'),
    ].join('\n'),
  );
  const runsFile = path.join(root, 'runs.jsonl');
  const worktree = path.join(root, 'missing-worktree');
  writeRunRecord(runsFile, {
    ts_start: '2026-01-01T10:10:00.000Z',
    ts_slot: '2026-01-01T10:12:00.000Z',
    ts_end: '2026-01-01T10:22:00.000Z',
    wait_ms: 120000,
    duration_ms: 600000,
    package: 'dart',
    worktree,
    branch: 'feat/demo',
    tests: 'test/a_test.dart',
  });
  write(
    path.join(root, 'task.md'),
    [
      '---',
      'weight: 3',
      'size: M',
      'estimate_time: 60m',
      'estimate_lines: 100',
      'merge_into: main',
      '---',
      '',
      '# Task',
      '',
      '## Timing',
      '',
      '| Role | Model | Active min | Waiting min | Wait reason | Note |',
      '|---|---|---:|---:|---|---|',
      '',
      'Estimate vs actual: time -; lines -; weight -; review rounds -',
    ].join('\n'),
  );
  return { runDir, runsFile, worktree, taskFile: path.join(root, 'task.md'), root };
}

function run(args) {
  return execFileSync(process.execPath, [script, ...args], { encoding: 'utf8' });
}

function tempRoot() {
  return fs.mkdtempSync(path.join(os.tmpdir(), 'timing-report-'));
}

function snapshot(root) {
  const entries = [];
  const walk = (dir) => {
    for (const name of fs.readdirSync(dir).sort()) {
      const file = path.join(dir, name);
      const stat = fs.statSync(file);
      if (stat.isDirectory()) walk(file);
      else entries.push(`${path.relative(root, file)}:${fs.readFileSync(file, 'utf8')}`);
    }
  };
  walk(root);
  return entries.join('\n');
}

test('task mode maps waits, aggregates the writer and keeps review rounds', () => {
  const root = tempRoot();
  try {
    const fixture = buildRun(root);
    const before = snapshot(root);
    const output = run([
      'task',
      '--run',
      fixture.runDir,
      '--task',
      'write-100-demo',
      '--task',
      'review-100-demo',
      '--runs-file',
      fixture.runsFile,
      '--task-file',
      fixture.taskFile,
    ]);
    assert.equal(snapshot(root), before, 'the command must not write to its inputs');
    assert.match(output, /^\| Role \| Model \| Active min \| Waiting min \| Wait reason \| Note \|$/m);
    // Writer: 14m + 5m active, 4m seat + 5m rework + 1m provider retry.
    // The result file is terminal evidence only, and it says so.
    assert.match(output, /\| writer \| opencode-go\/deepseek-v4\.1-flash \(terminal\) \| 19\.0 \| 10\.0 \|/);
    assert.match(output, /provider limit or slowness/);
    assert.match(output, /seat wait/);
    assert.match(output, /rework round/);
    // Each review attempt is one round.
    assert.match(output, /\| reviewer r1 .* \| 3\.0 \|/);
    assert.match(output, /\| reviewer r2 .* \| 2\.0 \| 8\.0 \|/);
    // The run record lies inside the attempts window and matches the worktree.
    assert.match(output, /\| test queue \| - \| 10\.0 \| 2\.0 \| test-queue wait \|/);
    assert.match(output, /1 test, slowest 10\.0m \(test\/a_test\.dart\)/);
    assert.match(output, /matched by worktree/);
    assert.match(output, /Estimate vs actual: time 60m vs 33m wall/);
    assert.match(output, /lines 100 vs -; weight 3 vs -; review rounds 2/);
  } finally {
    fs.rmSync(root, { recursive: true, force: true });
  }
});

test('task mode never guesses an unmapped gap', () => {
  const root = tempRoot();
  try {
    const fixture = buildRun(root);
    const events = fs
      .readFileSync(path.join(fixture.runDir, 'events.jsonl'), 'utf8')
      .replace(
        '{"seq":9,"taskId":"write-100-demo","from":"running","to":"retrying","at":"2026-01-01T10:27:00.000Z","cause":"rate_limit"}',
        '{"seq":9,"taskId":"write-100-demo","from":"running","to":"blocked","at":"2026-01-01T10:27:00.000Z","cause":"something_new"}',
      );
    fs.writeFileSync(path.join(fixture.runDir, 'events.jsonl'), events);
    const output = run(['task', '--run', fixture.runDir, '--task', 'write-100-demo', '--runs-file', fixture.runsFile]);
    assert.match(output, /unclassified/);
    assert.match(output, /cause something_new/);
    assert.doesNotMatch(output, /provider limit or slowness/);
  } finally {
    fs.rmSync(root, { recursive: true, force: true });
  }
});

test('task mode keeps an unknown wait and a later attempt without queue evidence honest', () => {
  const root = tempRoot();
  try {
    const fixture = buildRun(root);
    const reviewEvents = fs
      .readFileSync(path.join(fixture.runDir, 'events.jsonl'), 'utf8')
      .split('\n')
      .filter((line) => line && !line.includes('write-100-demo'));
    const writeEvents = [
      event(1, 'write-100-demo', 'held', 'running', '2026-01-01T10:05:00.000Z'),
      event(2, 'write-100-demo', 'running', 'blocked', '2026-01-01T10:10:00.000Z', { cause: 'something_new' }),
      event(3, 'write-100-demo', 'blocked', 'retrying', '2026-01-01T10:12:00.000Z', { cause: 'rate_limit' }),
      event(4, 'write-100-demo', 'retrying', 'resuming', '2026-01-01T10:15:00.000Z'),
      event(5, 'write-100-demo', 'resuming', 'running', '2026-01-01T10:16:00.000Z'),
      event(6, 'write-100-demo', 'running', 'completed', '2026-01-01T10:20:00.000Z'),
      // Attempt 2 has no fresh queue entry or continuation marker of its own.
      event(7, 'write-100-demo', 'completed', 'running', '2026-01-01T10:25:00.000Z'),
      event(8, 'write-100-demo', 'running', 'completed', '2026-01-01T10:30:00.000Z'),
    ];
    fs.writeFileSync(path.join(fixture.runDir, 'events.jsonl'), [...reviewEvents, ...writeEvents].join('\n'));
    const output = run(['task', '--run', fixture.runDir, '--task', 'write-100-demo', '--runs-file', fixture.runsFile]);
    // 2m unknown wait (never relabeled by the next event) + 5m unexplained inter-attempt gap.
    assert.match(output, /unclassified 7m/);
    // The provider wait ends at `resuming`: 10:12 to 10:15, not to 10:16.
    assert.match(output, /provider limit or slowness 3m/);
    // No queue entry precedes either attempt, so no seat wait is invented.
    assert.doesNotMatch(output, /seat wait/);
  } finally {
    fs.rmSync(root, { recursive: true, force: true });
  }
});

test('task mode attributes the model per attempt from attempt evidence only', () => {
  const root = tempRoot();
  try {
    const fixture = buildRun(root);
    const writeA1 = path.join(fixture.root, 'out', 'write-a1', 'result.json');
    const writeA2 = path.join(fixture.root, 'out', 'write-a2', 'result.json');
    const reviewA1 = path.join(fixture.root, 'out', 'review-a1', 'result.json');
    writeJson(writeA1, { provider: 'provider-a', model: 'model-a' });
    writeJson(writeA2, { provider: 'provider-b', model: 'model-b' });
    writeJson(reviewA1, { provider: 'provider-c', model: 'model-c' });
    const manifestPath = path.join(fixture.runDir, 'manifest.json');
    const manifest = JSON.parse(fs.readFileSync(manifestPath, 'utf8'));
    // A conflicting latest task-level snapshot and requested args must not win.
    manifest.tasks['write-100-demo'].route = { provider: 'latest', model: 'snapshot' };
    manifest.tasks['write-100-demo'].attempts[0].result.path = writeA1;
    manifest.tasks['write-100-demo'].attempts[1].result.path = writeA2;
    manifest.tasks['review-100-demo'].attempts[0].result.path = reviewA1;
    fs.writeFileSync(manifestPath, JSON.stringify(manifest, null, 2));
    const tasksPath = path.join(fixture.runDir, 'tasks.json');
    const tasks = JSON.parse(fs.readFileSync(tasksPath, 'utf8'));
    tasks.tasks[0].args = ['run', '--provider', 'requested', '--model', 'requested-model'];
    fs.writeFileSync(tasksPath, JSON.stringify(tasks, null, 2));
    fs.appendFileSync(
      path.join(fixture.runDir, 'events.jsonl'),
      `\n${event(19, 'review-100-demo', 'running', 'route_changed', '2026-01-01T10:22:00.000Z', {
        kind: 'route_changed',
        fromRoute: { provider: 'provider-a', model: 'model-a' },
        toRoute: { provider: 'provider-c', model: 'model-c' },
      })}`,
    );
    const args = ['task', '--run', fixture.runDir, '--task', 'write-100-demo', '--task', 'review-100-demo', '--runs-file', fixture.runsFile];
    const output = run(args);
    // Two different attempt results are both kept, in attempt order.
    assert.match(output, /writer \| provider-a\/model-a \(terminal\) → provider-b\/model-b \(terminal\)/);
    // A recorded in-attempt route transition is the actual sequence.
    assert.match(output, /reviewer r1 \| provider-a\/model-a → provider-c\/model-c \|/);
    assert.doesNotMatch(output, /snapshot|requested-model/);
    const writer = JSON.parse(run([...args, '--json'])).rows.find((row) => row.role === 'writer');
    assert.deepEqual(
      writer.attempts.map((attempt) => [attempt.attempt, attempt.model, attempt.evidence]),
      [
        [1, 'provider-a/model-a (terminal)', 'terminal'],
        [2, 'provider-b/model-b (terminal)', 'terminal'],
      ],
    );
    // An attempt with no observation reports unknown instead of borrowing another route.
    fs.rmSync(writeA2);
    assert.match(run(args), /provider-a\/model-a \(terminal\) → unknown/);
  } finally {
    fs.rmSync(root, { recursive: true, force: true });
  }
});

test('each round keeps its own model when every attempt shares one result file', () => {
  const root = tempRoot();
  try {
    const fixture = buildRun(root);
    // The defect: every attempt of a task writes the same result.json, so the
    // file holds the last attempt's route by the time the report runs.
    const shared = path.join(fixture.root, 'out', 'shared', 'result.json');
    writeJson(shared, { provider: 'provider-last', model: 'model-last' });
    const manifestPath = path.join(fixture.runDir, 'manifest.json');
    const manifest = JSON.parse(fs.readFileSync(manifestPath, 'utf8'));
    const write = manifest.tasks['write-100-demo'];
    // Each attempt stored its own route when it ended.
    write.attempts[0].result = { path: shared, provider: 'provider-a', model: 'model-a' };
    write.attempts[1].result = { path: shared, provider: 'provider-b', model: 'model-b' };
    fs.writeFileSync(manifestPath, JSON.stringify(manifest, null, 2));

    const args = ['task', '--run', fixture.runDir, '--task', 'write-100-demo', '--runs-file', fixture.runsFile];
    const output = run(args);
    assert.match(output, /writer \| provider-a\/model-a \(terminal\) → provider-b\/model-b \(terminal\)/);
    assert.doesNotMatch(output, /provider-last|model-last/);

    // An attempt recorded before the route was stored keeps today's read.
    delete write.attempts[1].result.provider;
    delete write.attempts[1].result.model;
    fs.writeFileSync(manifestPath, JSON.stringify(manifest, null, 2));
    assert.match(run(args), /provider-a\/model-a \(terminal\) → provider-last\/model-last \(terminal\)/);
  } finally {
    fs.rmSync(root, { recursive: true, force: true });
  }
});

test('run matching keeps branch first, worktree fallback and the attempts window', () => {
  const root = tempRoot();
  try {
    const fixture = buildRun(root);
    const workspace = path.join(fixture.root, 'missing-worktree');
    fs.mkdirSync(workspace, { recursive: true });
    execFileSync('git', ['init', '-q', '-b', 'feat/demo'], { cwd: workspace });
    execFileSync('git', ['-c', 'user.email=t@t', '-c', 'user.name=t', 'commit', '-q', '--allow-empty', '-m', 'init'], {
      cwd: workspace,
    });
    const addRecord = (overrides) =>
      writeRunRecord(fixture.runsFile, {
        ts_start: '2026-01-01T10:11:00.000Z',
        ts_slot: '2026-01-01T10:12:00.000Z',
        ts_end: '2026-01-01T10:13:00.000Z',
        wait_ms: 0,
        duration_ms: 60000,
        worktree: workspace,
        branch: 'feat/demo',
        tests: 'test/other_test.dart',
        ...overrides,
      });
    // Concurrent run on another known branch: out of scope even in the same worktree.
    addRecord({ branch: 'other/feature', tests: 'test/other_branch_test.dart' });
    // Same branch, but from an earlier run: out of scope.
    addRecord({
      branch: 'feat/demo',
      ts_start: '2025-12-30T10:00:00.000Z',
      ts_slot: '2025-12-30T10:01:00.000Z',
      ts_end: '2025-12-30T10:02:00.000Z',
      tests: 'test/stale_test.dart',
    });
    // Same branch, after the last attempt finished: outside the window.
    addRecord({
      branch: 'feat/demo',
      ts_start: '2026-01-01T10:40:00.000Z',
      ts_slot: '2026-01-01T10:41:00.000Z',
      ts_end: '2026-01-01T10:50:00.000Z',
      tests: 'test/landing_test.dart',
    });
    // No branch recorded (an old line): falls back to the matching worktree.
    addRecord({
      branch: null,
      wait_ms: 4000,
      duration_ms: 120000,
      tests: 'test/worktree_test.dart',
    });
    // Branch matches even in another worktree: branch wins first.
    addRecord({
      worktree: path.join(fixture.root, 'other-worktree'),
      duration_ms: 30000,
      tests: 'test/branch_first_test.dart',
    });
    const args = [
      'task',
      '--run',
      fixture.runDir,
      '--task',
      'write-100-demo',
      '--task',
      'review-100-demo',
      '--runs-file',
      fixture.runsFile,
    ];
    const output = run(args);
    // The pair shares one branch and worktree: the default record counts once.
    assert.match(output, /3 tests, slowest 10\.0m \(test\/a_test\.dart\)/);
    assert.match(output, /matched by branch, worktree/);
    const parsed = JSON.parse(run([...args, '--json']));
    const row = parsed.rows.find((entry) => entry.role === 'test queue');
    assert.equal(row.count, 3);
    assert.equal(row.runningMs, 750000);
    assert.equal(row.waitingMs, 124000);
    assert.equal(row.slowestMs, 600000);
    assert.equal(row.slowestTest, 'test/a_test.dart');
  } finally {
    fs.rmSync(root, { recursive: true, force: true });
  }
});

test('a review task whose workspace is a plain out-dir matches the writer branch', () => {
  const root = tempRoot();
  try {
    const fixture = buildRun(root);
    // The live supervisor gives a reviewer an out-dir workspace (not a Git
    // checkout) while its tests run in the writer's worktree and branch.
    const workspace = path.join(fixture.root, 'worktree');
    fs.mkdirSync(workspace, { recursive: true });
    execFileSync('git', ['init', '-q', '-b', 'feat/demo'], { cwd: workspace });
    execFileSync('git', ['-c', 'user.email=t@t', '-c', 'user.name=t', 'commit', '-q', '--allow-empty', '-m', 'init'], {
      cwd: workspace,
    });
    const outDir = path.join(fixture.root, 'review-200-demo');
    fs.mkdirSync(outDir, { recursive: true });
    const manifestPath = path.join(fixture.runDir, 'manifest.json');
    const manifest = JSON.parse(fs.readFileSync(manifestPath, 'utf8'));
    manifest.tasks['write-100-demo'].workspace = workspace;
    const review = manifest.tasks['review-100-demo'];
    review.workspace = outDir;
    review.startedAt = '2026-01-01T10:31:00.000Z';
    review.finishedAt = '2026-01-01T10:35:00.000Z';
    review.attempts = [
      {
        attempt: 1,
        startedAt: '2026-01-01T10:31:00.000Z',
        finishedAt: '2026-01-01T10:35:00.000Z',
        status: 'completed',
      },
    ];
    fs.writeFileSync(manifestPath, JSON.stringify(manifest, null, 2));
    fs.rmSync(fixture.runsFile, { force: true });
    // The reviewer's run happens after the writer's last attempt finished and
    // lies only inside the review window.
    writeRunRecord(fixture.runsFile, {
      ts_start: '2026-01-01T10:32:00.000Z',
      ts_slot: '2026-01-01T10:32:05.000Z',
      ts_end: '2026-01-01T10:33:00.000Z',
      wait_ms: 5000,
      duration_ms: 55000,
      worktree: workspace,
      branch: 'feat/demo',
      tests: 'test/developer/reviewer_test.dart',
    });
    const args = [
      'task',
      '--run',
      fixture.runDir,
      '--task',
      'write-100-demo',
      '--task',
      'review-100-demo',
      '--runs-file',
      fixture.runsFile,
      '--json',
    ];
    const row = JSON.parse(run(args)).rows.find((entry) => entry.role === 'test queue');
    assert.equal(row.count, 1);
    assert.equal(row.runningMs, 55000);
    assert.equal(row.waitingMs, 5000);
    assert.equal(row.slowestTest, 'test/developer/reviewer_test.dart');
  } finally {
    fs.rmSync(root, { recursive: true, force: true });
  }
});

test('task mode reports a task with no records instead of inventing one', () => {
  const root = tempRoot();
  try {
    const fixture = buildRun(root);
    const output = run(['task', '--run', fixture.runDir, '--task', 'study-999-absent', '--runs-file', fixture.runsFile]);
    assert.match(output, /no task record in this run/);
    assert.match(output, /review rounds 0/);
    assert.match(output, /\| test queue \| - \| - \| - \| - \| no matching run records \|/);
  } finally {
    fs.rmSync(root, { recursive: true, force: true });
  }
});

test('task mode prints the table when the runs file has no records', () => {
  const root = tempRoot();
  try {
    const fixture = buildRun(root);
    const missing = path.join(root, 'absent-runs.jsonl');
    const args = ['task', '--run', fixture.runDir, '--task', 'write-100-demo', '--runs-file', missing];
    const output = run(args);
    assert.match(output, /^\| Role \| Model \| Active min \| Waiting min \| Wait reason \| Note \|$/m);
    assert.match(output, /\| test queue \| - \| - \| - \| - \| no run records found \|/);
    const record = JSON.parse(run([...args, '--json']));
    const row = record.rows.find((entry) => entry.role === 'test queue');
    assert.equal(row.count, 0);
    assert.equal(row.slowestMs, null);
    assert.equal(row.activeMin, null);
  } finally {
    fs.rmSync(root, { recursive: true, force: true });
  }
});

test('task mode prints a machine-readable record', () => {
  const root = tempRoot();
  try {
    const fixture = buildRun(root);
    const output = run([
      'task',
      '--run',
      fixture.runDir,
      '--task',
      'write-100-demo',
      '--task',
      'review-100-demo',
      '--runs-file',
      fixture.runsFile,
      '--json',
    ]);
    const record = JSON.parse(output);
    assert.equal(record.mode, 'task');
    const writer = record.rows.find((row) => row.role === 'writer');
    assert.equal(writer.activeMin, 19);
    assert.deepEqual(writer.waitReasons, ['provider limit or slowness', 'seat wait', 'rework round']);
    assert.deepEqual(writer.attempts.map((attempt) => attempt.attempt), [1, 2]);
    assert.equal(record.rows.filter((row) => row.role.startsWith('reviewer')).length, 2);
  } finally {
    fs.rmSync(root, { recursive: true, force: true });
  }
});

test('task mode keeps provider-instance identity and flags review route changes', () => {
  const root = tempRoot();
  try {
    const fixture = buildRun(root);
    const reviewA1 = path.join(fixture.root, 'out', 'review-a1', 'result.json');
    const reviewA2 = path.join(fixture.root, 'out', 'review-a2', 'result.json');
    const reviewA3 = path.join(fixture.root, 'out', 'review-a3', 'result.json');
    // Attempt 1: terminal-only evidence on instance b with the same model.
    writeJson(reviewA1, { provider_instance_id: 'inst-b', model: 'same-model' });
    // Attempt 2: the producer's notice shape switches the instance, not the model.
    writeJson(reviewA2, { provider_instance_id: 'inst-a', model: 'same-model' });
    // Attempt 3: terminal-only again, on the route attempt 2 already reached.
    writeJson(reviewA3, { provider_instance_id: 'inst-a', model: 'same-model' });
    const manifestPath = path.join(fixture.runDir, 'manifest.json');
    const manifest = JSON.parse(fs.readFileSync(manifestPath, 'utf8'));
    manifest.tasks['review-100-demo'].finishedAt = '2026-01-01T10:42:00.000Z';
    manifest.tasks['review-100-demo'].attempts[0].result.path = reviewA1;
    manifest.tasks['review-100-demo'].attempts[1].result.path = reviewA2;
    manifest.tasks['review-100-demo'].attempts.push({
      attempt: 3,
      startedAt: '2026-01-01T10:40:00.000Z',
      finishedAt: '2026-01-01T10:42:00.000Z',
      status: 'completed',
      result: { path: reviewA3 },
    });
    fs.writeFileSync(manifestPath, JSON.stringify(manifest, null, 2));
    fs.appendFileSync(
      path.join(fixture.runDir, 'events.jsonl'),
      `\n${event(19, 'review-100-demo', 'running', 'route_changed', '2026-01-01T10:33:00.000Z', {
        kind: 'route_changed',
        fromRoute: { providerInstanceId: 'inst-b', model: 'same-model', thinkingMode: 'low', revision: 3 },
        toRoute: { providerInstanceId: 'inst-a', model: 'same-model', thinkingMode: 'low', revision: 4 },
        route: { providerInstanceId: 'inst-a', model: 'same-model', thinkingMode: 'low', revision: 4 },
      })}`,
    );
    const args = ['task', '--run', fixture.runDir, '--task', 'review-100-demo', '--runs-file', fixture.runsFile];
    const output = run(args);
    // The instance switch survives even though the model is unchanged.
    assert.match(output, /reviewer r1 \| inst-b\/same-model \(terminal\) \|/);
    assert.match(output, /reviewer r2 \| inst-b\/same-model → inst-a\/same-model \|/);
    // r2 names the change; r1 has no earlier round, and r3 only differs in its
    // evidence label (terminal) so it is not a change.
    assert.match(output, /reviewer r2 .*route changed from inst-b\/same-model to inst-a\/same-model/);
    assert.doesNotMatch(output, /reviewer r1 .*route changed/);
    assert.match(output, /reviewer r3 \| inst-a\/same-model \(terminal\) \|/);
    assert.doesNotMatch(output, /reviewer r3 .*route changed/);
    const record = JSON.parse(run([...args, '--json']));
    const rounds = record.rows.filter((row) => row.role.startsWith('reviewer'));
    assert.deepEqual(rounds.map((row) => row.routeChanged), [false, true, false]);
    assert.deepEqual(rounds[1].routeChange, { from: 'inst-b/same-model', to: 'inst-a/same-model' });
  } finally {
    fs.rmSync(root, { recursive: true, force: true });
  }
});

test('task mode never reads a queued launch retry as a seat wait', () => {
  const root = tempRoot();
  try {
    const fixture = buildRun(root);
    const manifestPath = path.join(fixture.runDir, 'manifest.json');
    const manifest = JSON.parse(fs.readFileSync(manifestPath, 'utf8'));
    // One attempt only: this test is about the queued interval before it.
    manifest.tasks['write-100-demo'].attempts = [manifest.tasks['write-100-demo'].attempts[0]];
    manifest.tasks['write-100-demo'].finishedAt = '2026-01-01T10:20:00.000Z';
    fs.writeFileSync(manifestPath, JSON.stringify(manifest, null, 2));
    fs.writeFileSync(
      path.join(fixture.runDir, 'events.jsonl'),
      [
        event(1, 'write-100-demo', 'held', 'queued', '2026-01-01T10:01:00.000Z'),
        event(2, 'write-100-demo', 'queued', 'running', '2026-01-01T10:02:00.000Z'),
        // The launcher re-queues after a spawn that never reached a healthy daemon.
        event(3, 'write-100-demo', 'running', 'queued', '2026-01-01T10:02:30.000Z', {
          cause: 'daemon_unavailable',
          launchRetryAt: '2026-01-01T10:04:00.000Z',
        }),
        event(4, 'write-100-demo', 'queued', 'running', '2026-01-01T10:05:00.000Z'),
        event(5, 'write-100-demo', 'running', 'completed', '2026-01-01T10:20:00.000Z'),
      ].join('\n'),
    );
    const output = run(['task', '--run', fixture.runDir, '--task', 'write-100-demo', '--runs-file', fixture.runsFile]);
    assert.doesNotMatch(output, /seat wait/);
    assert.match(output, /\| 15\.0 \| 2\.5 \| unclassified \|/);
  } finally {
    fs.rmSync(root, { recursive: true, force: true });
  }
});

test('task mode correlates the journal start with the manifest start', () => {
  const root = tempRoot();
  try {
    const fixture = buildRun(root);
    const eventsPath = path.join(fixture.runDir, 'events.jsonl');
    // The manifest startedAt and the journal `running` record are sampled
    // independently: a sub-second difference is still the same start.
    fs.writeFileSync(
      eventsPath,
      fs.readFileSync(eventsPath, 'utf8').replace('2026-01-01T10:05:00.000Z', '2026-01-01T10:04:59.600Z'),
    );
    const output = run(['task', '--run', fixture.runDir, '--task', 'write-100-demo', '--runs-file', fixture.runsFile]);
    assert.match(output, /seat wait 4m/);
    assert.doesNotMatch(output, /unclassified/);
  } finally {
    fs.rmSync(root, { recursive: true, force: true });
  }
});

function buildCalibration(root) {
  const dir = path.join(root, 'done');
  const taskFile = (name, weight, estimate, rows, wall = '-') =>
    write(
      path.join(dir, name),
      [
        '---',
        `weight: ${weight}`,
        'size: M',
        `estimate_time: ${estimate}`,
        '---',
        '',
        '## Timing',
        '',
        '| Role | Model | Active min | Waiting min | Wait reason | Note |',
        '|---|---|---:|---:|---|---|',
        ...rows,
        '',
        `Estimate vs actual: time ${estimate} vs ${wall} wall; lines -; weight -; review rounds -`,
      ].join('\n'),
    );
  taskFile('a.md', 3, '60m', [
    '| writer | m | 20.0 | 5.0 | seat wait | - |',
    '| reviewer r1 | m | 5.0 | 1.0 | rework round | - |',
  ], '31m');
  taskFile('b.md', 3, '30m', [
    '| writer | m | 10.0 | 0.0 | - | - |',
    '| reviewer r1 | m | 2.0 | 0.0 | - | - |',
  ], '12m');
  taskFile('c.md', 1, '15m', ['| writer | m | 10.0 | 0.0 | - | - |']);
  taskFile('empty.md', 2, '20m', []);
  return dir;
}

test('calibrate aggregates per weight and flags a repeated over-estimate', () => {
  const root = tempRoot();
  try {
    const dir = buildCalibration(root);
    const output = run(['calibrate', '--tasks-dir', dir]);
    assert.match(output, /3 task files with timing tables/);
    // Weight 3: totals 31 and 12, median 21.5; role medians writer 17.5, reviewer 4.
    assert.match(output, /\| 3 \| 2 \| 21\.5m \| 12–31m \| 0\.5 \|/);
    assert.match(output, /\| 3 \| writer \| 17\.5m \| 10–25m \|/);
    assert.match(output, /\| 3 \| reviewer \| 4m \| 2–6m \|/);
    assert.match(output, /Over-estimated: weight 3 \(0\.5x\)/);
    assert.match(output, /Under-estimated: none with enough samples/);
    // Weight 1 has a single sample, so it is never flagged.
    assert.doesNotMatch(output, /Over-estimated:.*weight 1/);
  } finally {
    fs.rmSync(root, { recursive: true, force: true });
  }
});

test('calibrate classifies by the recorded wall time, not summed role minutes', () => {
  const root = tempRoot();
  try {
    const dir = path.join(root, 'done');
    fs.mkdirSync(dir, { recursive: true });
    // Concurrent roles sum to 40m while the task itself took the estimated 30m.
    for (const name of ['x.md', 'y.md']) {
      write(
        path.join(dir, name),
        [
          '---',
          'weight: 5',
          'estimate_time: 30m',
          '---',
          '',
          '## Timing',
          '',
          '| Role | Model | Active min | Waiting min | Wait reason | Note |',
          '|---|---|---:|---:|---|---|',
          '| writer | m | 25.0 | 0.0 | - | - |',
          '| reviewer r1 | m | 15.0 | 0.0 | - | - |',
          '',
          'Estimate vs actual: time 30m vs 30m wall; lines -; weight -; review rounds 1',
        ].join('\n'),
      );
    }
    const output = run(['calibrate', '--tasks-dir', dir]);
    assert.match(output, /\| 5 \| 2 \| 30m \| 30–30m \| 1 \|/);
    assert.match(output, /\| 5 \| writer \| 25m \| 25–25m \|/);
    assert.match(output, /\| 5 \| reviewer \| 15m \| 15–15m \|/);
    assert.doesNotMatch(output, /Under-estimated:.*weight 5/);
  } finally {
    fs.rmSync(root, { recursive: true, force: true });
  }
});

test('calibrate applies thresholds before rounding and needs two comparable pairs', () => {
  const root = tempRoot();
  try {
    const dir = path.join(root, 'done');
    fs.mkdirSync(dir, { recursive: true });
    const taskFile = (name, weight, estimate, wall, row) =>
      write(
        path.join(dir, name),
        [
          '---',
          `weight: ${weight}`,
          `estimate_time: ${estimate}`,
          '---',
          '',
          '## Timing',
          '',
          '| Role | Model | Active min | Waiting min | Wait reason | Note |',
          '|---|---|---:|---:|---|---|',
          row,
          '',
          `Estimate vs actual: time ${estimate} vs ${wall} wall; lines -; weight -; review rounds 1`,
        ].join('\n'),
      );
    // 39.8/50 = 0.796: over-estimated although it displays as 0.8x.
    taskFile('p.md', 2, '50m', '39.8m', '| writer | m | 30.0 | 0.0 | - | - |');
    taskFile('q.md', 2, '50m', '39.8m', '| writer | m | 30.0 | 0.0 | - | - |');
    // Weight 4 has one wall/estimate pair only: a huge summed total is not a label.
    taskFile('single.md', 4, '10m', '-', '| writer | m | 100.0 | 0.0 | - | - |');
    taskFile('single2.md', 4, '10m', '10m', '| writer | m | 100.0 | 0.0 | - | - |');
    const output = run(['calibrate', '--tasks-dir', dir]);
    assert.match(output, /Over-estimated: .*weight 2 \(0\.8x\)/);
    assert.doesNotMatch(output, /Under-estimated:.*weight 4/);
  } finally {
    fs.rmSync(root, { recursive: true, force: true });
  }
});

test('calibrate finds no timing tables and says so', () => {
  const root = tempRoot();
  try {
    const dir = path.join(root, 'done');
    fs.mkdirSync(dir, { recursive: true });
    write(path.join(dir, 'plain.md'), '# Task\n\nNo timing here.\n');
    const output = run(['calibrate', '--tasks-dir', dir]);
    assert.match(output, /No timing tables found/);
  } finally {
    fs.rmSync(root, { recursive: true, force: true });
  }
});

test('calibrate prints a machine-readable record', () => {
  const root = tempRoot();
  try {
    const dir = buildCalibration(root);
    const record = JSON.parse(run(['calibrate', '--tasks-dir', dir, '--json']));
    assert.equal(record.mode, 'calibrate');
    assert.equal(record.samples, 3);
    assert.deepEqual(record.overEstimatedWeights, [3]);
    assert.equal(record.mostVariableRole, 'writer');
  } finally {
    fs.rmSync(root, { recursive: true, force: true });
  }
});
