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
  const queueDir = path.join(root, 'queue');
  writeJson(path.join(queueDir, 'v2', 'jobs', '1.json'), {
    id: 1,
    branch: 'feat/demo',
    status: 'done',
    enqueued_at: '2026-01-01T10:10:00.000Z',
    started_at: '2026-01-01T10:12:00.000Z',
    finished_at: '2026-01-01T10:22:00.000Z',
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
  return { runDir, queueDir, taskFile: path.join(root, 'task.md'), root };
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
      '--queue-dir',
      fixture.queueDir,
      '--task-file',
      fixture.taskFile,
    ]);
    assert.equal(snapshot(root), before, 'the command must not write to its inputs');
    assert.match(output, /^\| Role \| Model \| Active min \| Waiting min \| Wait reason \| Note \|$/m);
    // Writer: 14m + 5m active, 4m seat + 5m rework + 1m provider retry.
    assert.match(output, /\| writer \| opencode-go\/deepseek-v4\.1-flash \| 19\.0 \| 10\.0 \|/);
    assert.match(output, /provider limit or slowness/);
    assert.match(output, /seat wait/);
    assert.match(output, /rework round/);
    // Each review attempt is one round.
    assert.match(output, /\| reviewer r1 .* \| 3\.0 \|/);
    assert.match(output, /\| reviewer r2 .* \| 2\.0 \| 8\.0 \|/);
    // The queue job overlaps the writer window and is matched by time.
    assert.match(output, /\| test queue \| - \| 10\.0 \| 2\.0 \| test-queue wait \|/);
    assert.match(output, /matched by time overlap/);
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
    const output = run(['task', '--run', fixture.runDir, '--task', 'write-100-demo', '--queue-dir', fixture.queueDir]);
    assert.match(output, /unclassified/);
    assert.match(output, /cause something_new/);
    assert.doesNotMatch(output, /provider limit or slowness/);
  } finally {
    fs.rmSync(root, { recursive: true, force: true });
  }
});

test('task mode reports a task with no records instead of inventing one', () => {
  const root = tempRoot();
  try {
    const fixture = buildRun(root);
    const output = run(['task', '--run', fixture.runDir, '--task', 'study-999-absent', '--queue-dir', fixture.queueDir]);
    assert.match(output, /no task record in this run/);
    assert.match(output, /review rounds 0/);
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
      '--queue-dir',
      fixture.queueDir,
      '--json',
    ]);
    const record = JSON.parse(output);
    assert.equal(record.mode, 'task');
    const writer = record.rows.find((row) => row.role === 'writer');
    assert.equal(writer.activeMin, 19);
    assert.deepEqual(writer.waitReasons, ['provider limit or slowness', 'seat wait', 'rework round']);
    assert.equal(record.rows.filter((row) => row.role.startsWith('reviewer')).length, 2);
  } finally {
    fs.rmSync(root, { recursive: true, force: true });
  }
});

function buildCalibration(root) {
  const dir = path.join(root, 'done');
  const taskFile = (name, weight, estimate, rows) =>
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
        'Estimate vs actual: time -; lines -; weight -; review rounds -',
      ].join('\n'),
    );
  taskFile('a.md', 3, '60m', [
    '| writer | m | 20.0 | 5.0 | seat wait | - |',
    '| reviewer r1 | m | 5.0 | 1.0 | rework round | - |',
  ]);
  taskFile('b.md', 3, '30m', [
    '| writer | m | 10.0 | 0.0 | - | - |',
    '| reviewer r1 | m | 2.0 | 0.0 | - | - |',
  ]);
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
