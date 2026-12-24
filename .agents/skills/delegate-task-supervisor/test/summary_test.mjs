import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { chmodSync, mkdirSync, mkdtempSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';

import {
  behindOriginMain,
  buildWatchSummaries,
  buildWatchSummary,
  condenseSummaryOutput,
  formatNowLine,
  formatRoute,
  parseSizeCaps,
} from '../scripts/supervisor-summary.mjs';

function git(cwd, args) {
  return execFileSync('git', args, { cwd, encoding: 'utf8' }).trim();
}

// A repository whose local `origin/main` contains [behind] commits after base.
// Returns the base commit, which is the commit a lease/CLI reports as built.
function repoWithOriginBehind(root, behind) {
  mkdirSync(root, { recursive: true });
  git(root, ['init', '-q']);
  git(root, ['config', 'user.email', 'test@example.com']);
  git(root, ['config', 'user.name', 'Test']);
  writeFileSync(join(root, 'state.txt'), `${root}\n`, 'utf8');
  git(root, ['add', 'state.txt']);
  git(root, ['commit', '-qm', 'base']);
  const base = git(root, ['rev-parse', 'HEAD']);
  for (let index = 1; index <= behind; index += 1) {
    writeFileSync(join(root, 'state.txt'), `${index}\n`, 'utf8');
    git(root, ['commit', '-qam', `advance ${index}`]);
  }
  git(root, ['update-ref', 'refs/remotes/origin/main', 'HEAD']);
  return base;
}

function writeLease(home, port, { root, commit }) {
  const dev = join(home, 'dev');
  mkdirSync(dev, { recursive: true });
  writeFileSync(join(dev, `runtime-launcher-${port}.json`), JSON.stringify({
    launcher_pid: process.pid,
    source_root: root,
    source_commit: commit,
    sanad_home: home,
    agent_port: port,
  }), 'utf8');
}

test('formatRoute names provider instance, model, thinking mode, and revision', () => {
  assert.equal(
    formatRoute({ providerInstanceId: 'provider-a', model: 'model-b', thinkingMode: 'high', revision: 3 }),
    'provider=provider-a model=model-b thinking=high rev=3',
  );
  assert.equal(formatRoute({ model: 'm' }), 'provider=- model=m thinking=- rev=-');
  assert.equal(formatRoute(null), null);
});

test('parseSizeCaps accepts path:bytes entries and rejects malformed ones', () => {
  assert.deepEqual(parseSizeCaps(['notes.md:1024', '/tmp/a:b.txt:2048']), [
    { path: 'notes.md', capBytes: 1024 },
    { path: '/tmp/a:b.txt', capBytes: 2048 },
  ]);
  assert.throws(() => parseSizeCaps(['notes.md']), /<path>:<bytes>/);
  assert.throws(() => parseSizeCaps(['notes.md:0']), /positive bytes/);
});

test('condenseSummaryOutput reduces an inventory table to one short segment', () => {
  const output = [
    'Inventory (read-only) - 2026-12-18T00:00:00.000Z',
    'Worktrees (2)',
    '  wt-a  main  abcdef12  dirty=1 behind=2 remove=keep  home=x  runtime=stopped',
    '  wt-b  task  def45678  dirty=0 behind=0 remove=safe  home=y  runtime=stopped',
    'Test Homes (2)',
    '  wt-a  home=a  agent=1  state=running',
    '  wt-b  home=b  agent=-  state=stopped',
    'Orphans (1)',
    '  dev_home  stale  sanad-dev cleanup-orphans --dry-run',
    'Total: 2 worktrees, 0 live runtimes, 0 clients, 2 test homes, 1 orphans, 1 safe to remove.',
  ].join('\n');
  assert.equal(
    condenseSummaryOutput(output),
    'worktrees=2 safe=1 keep=1 dirty=1 orphans=1 test-env=1/2',
  );
});

test('condenseSummaryOutput also accepts the JSON inventory document', () => {
  const doc = {
    summary: { worktrees: 3, removal_safe: 2, removal_keep: 1, orphans: 1 },
    worktrees: [
      { dirty_count: 1, removal: 'safe' },
      { dirty_count: 0, removal: 'safe' },
      { dirty_count: 0, removal: 'keep' },
    ],
    test_homes: [{ state: 'running' }, { state: 'stopped' }],
  };
  assert.equal(
    condenseSummaryOutput(JSON.stringify(doc)),
    'worktrees=3 safe=2 keep=1 dirty=1 orphans=1 test-env=1/2',
  );
});

test('buildWatchSummary reports seats, disk, and configured file caps from local reads', () => {
  const root = mkdtempSync(join(tmpdir(), 'delegate-summary-test-'));
  const runDir = join(root, 'run');
  mkdirSync(runDir, { recursive: true });
  writeFileSync(join(runDir, 'manifest.json'), JSON.stringify({
    active: 2,
    maxConcurrency: 3,
    tasks: {
      a: { status: 'running' },
      b: { status: 'queued' },
    },
  }), 'utf8');
  writeFileSync(join(runDir, 'tasks.json'), JSON.stringify({ tasks: [] }), 'utf8');
  const capped = join(root, 'notes.md');
  writeFileSync(capped, 'x'.repeat(32), 'utf8');
  const summary = buildWatchSummary({
    runDirs: [runDir],
    manifests: [{
      active: 2,
      maxConcurrency: 3,
      tasks: { a: { status: 'running' }, b: { status: 'queued' } },
    }],
    options: { sizeCaps: [`${capped}:16`] },
    cache: {},
  });
  assert.match(summary, /^seats 2\/3 queued=1/);
  assert.match(summary, /behind cli=\S+ daemon=\S+ sup=\S+/);
  assert.match(summary, /disk \S+/);
  assert.match(summary, /caps notes\.md=32B\/16B OVER/);
});

test('behindOriginMain keeps failed comparisons unknown instead of coercing them to zero', () => {
  const root = mkdtempSync(join(tmpdir(), 'delegate-summary-git-'));
  const first = join(root, 'first');
  const second = join(root, 'second');
  const base = repoWithOriginBehind(first, 2);
  assert.equal(behindOriginMain(first, base), 2);
  repoWithOriginBehind(second, 1);
  // The commit exists in `first` but not in `second`: rev-list fails there and
  // must report unknown, never the zero Number(null) would produce.
  assert.equal(behindOriginMain(second, base), null);
});

test('the CLI build SHA is cached while its behind count follows the local ref', () => {
  const root = mkdtempSync(join(tmpdir(), 'delegate-summary-refresh-'));
  const repo = join(root, 'repo');
  const base = repoWithOriginBehind(repo, 1);
  const runDir = join(root, 'run');
  mkdirSync(runDir, { recursive: true });
  const task = {
    id: 'cli',
    implementer: 'sanad',
    command: 'fvm',
    sourceRoot: repo,
    spawnCwd: repo,
    workspace: repo,
    args: [],
  };
  writeFileSync(join(runDir, 'tasks.json'), JSON.stringify({ tasks: [task] }), 'utf8');
  const manifests = [{ active: 0, maxConcurrency: 1, tasks: {} }];
  const cache = {};
  // HEAD equals origin/main right now, so the cached SHA is zero commits behind.
  const first = buildWatchSummary({
    runDirs: [runDir], manifests, options: {}, cache, eventTask: task,
  });
  assert.match(first, /behind cli=0 /);
  // Advance origin/main locally: the same cached SHA is now one commit behind.
  writeFileSync(join(repo, 'state.txt'), '2\n', 'utf8');
  git(repo, ['commit', '-qam', 'advance origin/main']);
  git(repo, ['update-ref', 'refs/remotes/origin/main', 'HEAD']);
  const second = buildWatchSummary({
    runDirs: [runDir], manifests, options: {}, cache, eventTask: task,
  });
  assert.match(second, /behind cli=1 /);
  assert.ok(base);
});

test('a compiled CLI commit missing from the first checkout is still found in another', {
  skip: process.platform === 'win32',
}, () => {
  const root = mkdtempSync(join(tmpdir(), 'delegate-summary-cli-roots-'));
  const firstCheckout = join(root, 'first');
  const secondCheckout = join(root, 'second');
  repoWithOriginBehind(firstCheckout, 1);
  const base = repoWithOriginBehind(secondCheckout, 2);
  const command = join(root, 'sanad');
  writeFileSync(command, `#!/bin/sh\necho "Commit: ${base}"\n`, 'utf8');
  chmodSync(command, 0o755);
  const runDir = join(root, 'run');
  mkdirSync(runDir, { recursive: true });
  const task = {
    id: 'cli',
    implementer: 'sanad',
    command,
    sourceRoot: firstCheckout,
    spawnCwd: firstCheckout,
    workspace: firstCheckout,
    args: [],
  };
  writeFileSync(join(runDir, 'tasks.json'), JSON.stringify({ tasks: [task] }), 'utf8');
  const manifests = [{
    active: 0,
    maxConcurrency: 1,
    code: { root: secondCheckout },
    tasks: {},
  }];
  const summary = buildWatchSummary({
    runDirs: [runDir], manifests, options: {}, cache: {}, eventTask: task,
  });
  assert.match(summary, /behind cli=2 /);
});

test('buildWatchSummaries resolves the daemon per event Home and endpoint', () => {
  const root = mkdtempSync(join(tmpdir(), 'delegate-summary-runtime-'));
  const repoA = join(root, 'repo-a');
  const repoB = join(root, 'repo-b');
  const baseA = repoWithOriginBehind(repoA, 1);
  const baseB = repoWithOriginBehind(repoB, 3);
  const homeA = join(root, 'home-a');
  const homeB = join(root, 'home-b');
  const homeAmbiguous = join(root, 'home-ambiguous');
  writeLease(homeA, 5801, { root: repoA, commit: baseA });
  writeLease(homeB, 5999, { root: repoB, commit: baseB });
  writeLease(homeAmbiguous, 6001, { root: repoA, commit: baseA });
  writeLease(homeAmbiguous, 6002, { root: repoB, commit: baseB });
  const runDir = join(root, 'run');
  mkdirSync(runDir, { recursive: true });
  const tasks = [
    {
      id: 'a',
      implementer: 'sanad',
      command: 'fvm',
      home: homeA,
      sourceRoot: repoA,
      workspace: repoA,
      args: ['dart', 'run', 'agent/bin/sanad_agent.dart', 'run', '--gateway-url', 'http://127.0.0.1:5801'],
    },
    {
      id: 'b',
      implementer: 'sanad',
      command: 'fvm',
      home: homeB,
      sourceRoot: repoB,
      workspace: repoB,
      args: ['dart', 'run', 'agent/bin/sanad_agent.dart', 'run', '--gateway-url', 'http://127.0.0.1:5999'],
    },
    {
      id: 'no-lease-for-endpoint',
      implementer: 'sanad',
      command: 'fvm',
      home: homeA,
      sourceRoot: repoA,
      workspace: repoA,
      args: ['dart', 'run', 'agent/bin/sanad_agent.dart', 'run', '--gateway-url', 'http://127.0.0.1:7777'],
    },
    {
      id: 'ambiguous-home',
      implementer: 'sanad',
      command: 'fvm',
      home: homeAmbiguous,
      sourceRoot: repoA,
      workspace: repoA,
      args: ['dart', 'run', 'agent/bin/sanad_agent.dart', 'run'],
    },
  ];
  writeFileSync(join(runDir, 'tasks.json'), JSON.stringify({ tasks }), 'utf8');
  const manifests = [{ active: 0, maxConcurrency: 1, tasks: {} }];
  const entries = [
    { run: runDir, taskId: 'a' },
    { run: runDir, taskId: 'b' },
    { run: runDir, taskId: 'a' },
    { run: runDir, taskId: 'no-lease-for-endpoint' },
    { run: runDir, taskId: 'ambiguous-home' },
    { run: runDir, taskId: 'missing' },
  ];
  const summaries = buildWatchSummaries({
    runDirs: [runDir], manifests, options: {}, cache: {}, entries,
  });
  const daemonOf = (summary) => summary.match(/behind cli=\S+ daemon=(\S+) sup=/)?.[1];
  assert.equal(daemonOf(summaries[0]), '1');
  assert.equal(daemonOf(summaries[1]), '3');
  assert.equal(daemonOf(summaries[2]), '1', 'the same runtime reuses its batch result');
  assert.equal(daemonOf(summaries[3]), '?', 'an unmatched endpoint is unknown');
  assert.equal(daemonOf(summaries[4]), '?', 'an ambiguous Home without an endpoint is unknown');
  assert.equal(daemonOf(summaries[5]), '?', 'a run-level event has no runtime identity');
});

test('formatNowLine lists stopped tasks first, keeps them out of running, and counts only working tasks', () => {
  const root = mkdtempSync(join(tmpdir(), 'delegate-summary-now-'));
  const runDir = join(root, 'run');
  mkdirSync(runDir, { recursive: true });
  writeFileSync(join(runDir, 'tasks.json'), JSON.stringify({ tasks: [] }), 'utf8');
  const nowMs = Date.parse('2026-12-24T10:24:28.000Z');
  const clockFile = join(root, 'clock.txt');
  writeFileSync(clockFile, `${nowMs}\n`, 'utf8');
  const previousClock = process.env.SANAD_SUPERVISOR_TEST_CLOCK_FILE;
  process.env.SANAD_SUPERVISOR_TEST_CLOCK_FILE = clockFile;
  try {
    const line = formatNowLine({
      runDirs: [runDir],
      manifests: [{
        active: 5,
        maxConcurrency: 7,
        tasks: {
          'live-work': { id: 'live-work', status: 'running', stateSince: '2026-12-24T10:19:28.000Z' },
          'live-follow': { id: 'live-follow', status: 'following', stateSince: '2026-12-24T10:14:28.000Z' },
          'stopped-block': { id: 'stopped-block', status: 'blocked', cause: 'invalid_request', stateSince: '2026-12-24T10:00:00.000Z' },
          'stopped-input': { id: 'stopped-input', status: 'needs_input', stateSince: '2026-12-24T10:14:28.000Z' },
          'stopped-perm': { id: 'stopped-perm', status: 'needs_permission', stateSince: '2026-12-24T10:22:28.000Z' },
          'queued-1': { id: 'queued-1', status: 'queued' },
          'done-1': { id: 'done-1', status: 'completed' },
        },
      }],
      options: {},
      cache: {},
    });
    assert.match(line, /^now: STOPPED, needs you: /);
    assert.ok(line.includes('stopped-block (invalid_request, 24m 28s)'), line);
    assert.ok(line.includes('stopped-input (needs_input, 10m 0s)'), line);
    assert.ok(line.includes('stopped-perm (needs_permission, 2m 0s)'), line);
    assert.ok(line.includes('  seats 2/7 queued=1  '), line);
    assert.ok(line.includes('running: live-work (5m 0s), live-follow (10m 0s)'), line);
    const runningPart = line.split('running: ')[1];
    assert.doesNotMatch(runningPart, /stopped-/);

    const onlyStopped = formatNowLine({
      runDirs: [runDir],
      manifests: [{
        active: 1,
        maxConcurrency: 2,
        tasks: {
          'stopped-only': { id: 'stopped-only', status: 'blocked', cause: 'invalid_request', stateSince: '2026-12-24T10:00:00.000Z' },
        },
      }],
      options: {},
      cache: {},
    });
    assert.match(onlyStopped, /^now: STOPPED, needs you: stopped-only \(invalid_request, 24m 28s\)  seats 0\/2 queued=0  running: none/);

    const noneStopped = formatNowLine({
      runDirs: [runDir],
      manifests: [{
        active: 1,
        maxConcurrency: 2,
        tasks: {
          'live-work': { id: 'live-work', status: 'running', stateSince: '2026-12-24T10:23:28.000Z' },
        },
      }],
      options: {},
      cache: {},
    });
    assert.match(noneStopped, /^now: seats 1\/2 queued=0  running: live-work \(1m 0s\)/);
  } finally {
    if (previousClock == null) delete process.env.SANAD_SUPERVISOR_TEST_CLOCK_FILE;
    else process.env.SANAD_SUPERVISOR_TEST_CLOCK_FILE = previousClock;
  }
});
