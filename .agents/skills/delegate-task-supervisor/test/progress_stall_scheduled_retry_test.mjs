// Stall policy for a turn the daemon is retrying on its own.
//
// 2026-11-09: the daemon was legitimately rate-limited, the Client rendered
// `retrying automatically in 30s (attempt 1 of 3)`, and `status` reported a
// `progress_stall` ~17 minutes into a wait the daemon was still honouring. A
// scheduled retry is progress no worker can publish as output, so the silence
// clock must start at the deadline the daemon itself stated.
//
// The rule under test is one rule: `evaluateProgress` is what `status` renders
// and what the worker journal records, so a read-only surface can never disagree
// with the journal. A deadline that has *passed* still stalls — the daemon
// promised an attempt and none arrived — which is the half of the rule that
// keeps a lost wake-up reportable.

import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';
import { fileURLToPath } from 'node:url';

const { evaluateProgress, retryDeadlineMs } = await import(
  new URL('../scripts/supervisor-stalls.mjs', import.meta.url)
);
const { interpretSessionSnapshot } = await import(
  new URL('../scripts/supervisor-follow.mjs', import.meta.url)
);
const { createReconciler } = await import(
  new URL('../scripts/supervisor-worker/reconcile.mjs', import.meta.url)
);
const { createWorkerContext } = await import(
  new URL('../scripts/supervisor-worker/context.mjs', import.meta.url)
);
const { isActionableEvent, isWatchableEvent } = await import(
  new URL('../scripts/supervisor-events.mjs', import.meta.url)
);
const { TEST_CLOCK_ENV } = await import(
  new URL('../scripts/supervisor-test-clock.mjs', import.meta.url)
);

const NOW = Date.parse('2026-11-09T00:00:00.000Z');
const isoAt = (offsetMs) => new Date(NOW + offsetMs).toISOString();

const manifestOf = (overrides = {}) => ({
  maxConcurrency: 1,
  active: 1,
  progressStallMs: 60_000,
  ...overrides,
});

const rateLimitNotice = (overrides = {}) => ({
  session_id: 'sess-rate-limited',
  request_id: 'req-turn-1',
  status: 'waiting',
  reason: 'upstream_rate_limit',
  severity: 'warning',
  title: 'OpenCodeGo Rate limit reached',
  message:
    'Too many requests to OpenCodeGo. Wait or switch provider. Retrying '
    + 'automatically in 30s (attempt 1 of 3).',
  retry_attempt: 1,
  retry_budget: 3,
  retry_after_ms: 30_000,
  resume_at: isoAt(30_000),
  ...overrides,
});

/** The `session show --json` projection the daemon publishes for that turn. */
const rateLimitedProjection = (overrides = {}) => ({
  session_id: 'sess-rate-limited',
  status: 'retrying',
  execution_state: 'resuming',
  execution_snapshot: { state: 'resuming', request_id: 'req-turn-1' },
  runtime_notice: rateLimitNotice(),
  retry: {
    pending: true,
    stopped: false,
    notice_status: 'waiting',
    reason: 'upstream_rate_limit',
    attempt: 1,
    budget: 3,
    resume_in_ms: 30_000,
    label: 'retrying (1/3)',
  },
  ...overrides,
});

// ---------------------------------------------------------------------------
// The projected snapshot names the cause and the deadline.
// ---------------------------------------------------------------------------

test('the projection names the daemon cause and the stated resume deadline', () => {
  const snapshot = interpretSessionSnapshot(rateLimitedProjection());

  assert.equal(snapshot.kind, 'retrying');
  assert.equal(snapshot.status, 'retrying');
  assert.equal(
    snapshot.retry.reason,
    'upstream_rate_limit',
    'a scheduled retry must name its cause, not leave the coordinator guessing',
  );
  assert.equal(snapshot.retry.label, 'retrying (1/3)');
  assert.equal(snapshot.retry.attempt, 1);
  assert.equal(snapshot.retry.budget, 3);
  assert.equal(snapshot.retryAfterMs, 30_000);
  assert.equal(
    snapshot.retryResumeAt,
    isoAt(30_000),
    'the snapshot must carry the deadline the daemon itself stated',
  );
});

test('a worker-classified cause is never overwritten by the notice reason', () => {
  const snapshot = interpretSessionSnapshot(
    rateLimitedProjection({ cause: 'provider_timeout' }),
  );

  assert.equal(snapshot.kind, 'retrying');
  assert.equal(snapshot.cause, 'provider_timeout');
  assert.equal(snapshot.retry.reason, 'upstream_rate_limit');
});

// ---------------------------------------------------------------------------
// The stall clock is max(lastSignal, retryDeadline).
// ---------------------------------------------------------------------------

test('a stated resume_at is the deadline, and it is measured from the daemon', () => {
  assert.equal(
    retryDeadlineMs({ daemonRetry: { attempt: 1, budget: 3, resumeAt: isoAt(30_000) } }),
    NOW + 30_000,
  );
});

test('a retry_after_ms wait is measured from the state that published it', () => {
  assert.equal(
    retryDeadlineMs({ status: 'retrying', stateSince: isoAt(-5_000), retryAfterMs: 30_000 }),
    NOW + 25_000,
  );
  assert.equal(
    retryDeadlineMs({ status: 'retrying', stateSince: isoAt(-5_000) }),
    null,
    'no stated wait is no deadline, never a manufactured one',
  );
});

test('a live retry is never silent before its deadline', () => {
  const verdict = evaluateProgress({
    state: {
      status: 'resuming',
      stateSince: isoAt(-120_000),
      lastProgressAt: isoAt(-120_000),
      daemonRetry: { attempt: 1, budget: 3, resumeAt: isoAt(30_000) },
    },
    manifest: manifestOf(),
    now: NOW,
  });

  assert.equal(verdict.stalled, false);
  assert.equal(verdict.silentForMs, 0);
  assert.equal(verdict.retryDeadlineAt, isoAt(30_000));
  assert.equal(verdict.thresholdMs, 60_000);
});

test('a passed retry deadline stalls, because no attempt arrived', () => {
  const verdict = evaluateProgress({
    state: {
      status: 'running',
      stateSince: isoAt(-600_000),
      lastProgressAt: isoAt(-600_000),
      daemonRetry: { attempt: 1, budget: 3, resumeAt: isoAt(-120_000) },
    },
    manifest: manifestOf(),
    now: NOW,
  });

  assert.equal(
    verdict.stalled,
    true,
    'a promise the daemon did not keep is exactly what a coordinator must hear',
  );
  assert.equal(verdict.silentForMs, 120_000);
  assert.equal(verdict.retryDeadlineAt, isoAt(-120_000));
});

test('the latest signal still wins over a deadline already overtaken', () => {
  const verdict = evaluateProgress({
    state: {
      status: 'running',
      stateSince: isoAt(-600_000),
      lastProgressAt: isoAt(-10_000),
      daemonRetry: { attempt: 1, budget: 3, resumeAt: isoAt(-300_000) },
    },
    manifest: manifestOf(),
    now: NOW,
  });

  assert.equal(verdict.stalled, false);
  assert.equal(verdict.silentForMs, 10_000);
});

test('plain silence with no retry evidence still stalls at its threshold', () => {
  const verdict = evaluateProgress({
    state: { status: 'running', startedAt: isoAt(-600_000) },
    manifest: manifestOf(),
    now: NOW,
  });

  assert.equal(verdict.stalled, true);
  assert.equal(verdict.silentForMs, 600_000);
  assert.equal(verdict.retryDeadlineAt, null);
});

// ---------------------------------------------------------------------------
// The worker journal applies the same rule the read-only view renders.
// ---------------------------------------------------------------------------

function makeReconciler(taskState) {
  const notices = [];
  const task = { id: 'task-1' };
  const manifest = { tasks: { 'task-1': taskState }, progressStallMs: 60_000 };
  const ctx = {
    taskMap: new Map([['task-1', task]]),
    manifest,
    settled: new Set(),
    children: new Map(),
    persist: () => {},
    notice: (_task, kind, data) => notices.push({ kind, data }),
    isFollowing: () => false,
    transition: () => {},
    checkRunCompletion: () => {},
    launchAvailable: () => {},
  };
  return { reconciler: createReconciler(ctx), notices, taskState };
}

test('the journal never flags a stall before the daemon deadline', () => {
  const now = Date.now();
  const { reconciler, notices, taskState } = makeReconciler({
    id: 'task-1',
    status: 'running',
    stateSince: new Date(now - 600_000).toISOString(),
    lastProgressAt: new Date(now - 600_000).toISOString(),
    daemonRetry: {
      attempt: 1,
      budget: 3,
      resumeAt: new Date(now + 30_000).toISOString(),
    },
  });

  reconciler.flagProgressStall('task-1');

  assert.deepEqual(notices, []);
  assert.equal(taskState.progressStall ?? null, null);
});

test('the journal flags the stall once the deadline passes', () => {
  const now = Date.now();
  const { reconciler, notices, taskState } = makeReconciler({
    id: 'task-1',
    status: 'running',
    stateSince: new Date(now - 600_000).toISOString(),
    lastProgressAt: new Date(now - 600_000).toISOString(),
    daemonRetry: {
      attempt: 1,
      budget: 3,
      resumeAt: new Date(now - 120_000).toISOString(),
    },
  });

  reconciler.flagProgressStall('task-1');

  assert.equal(notices[0]?.kind, 'progress_stall');
  assert.ok(
    notices[0]?.data.silentForMs >= 120_000,
    'the stall is measured from the deadline the daemon did not keep',
  );
  assert.ok(
    notices[0]?.data.silentForMs < 300_000,
    'not from the last signal ten minutes ago: the deadline is the later clock',
  );
  assert.equal(notices[0]?.data.silentForMs, taskState.progressStall?.silentForMs);
});

// ---------------------------------------------------------------------------
// A long provider wait is one event, and a second wait is another.
// ---------------------------------------------------------------------------

function makeWaitContext() {
  const runDir = mkdtempSync(join(tmpdir(), 'delegate-provider-wait-test-'));
  writeFileSync(
    join(runDir, 'tasks.json'),
    JSON.stringify({ version: 'delegate-task-spec.v1', tasks: [] }),
  );
  // A worker reads the previous manifest for run-level state; a missing one is
  // fatal, so the fixture starts from an empty valid record.
  writeFileSync(
    join(runDir, 'manifest.json'),
    JSON.stringify({ version: 'delegate-supervisor.v1', tasks: {} }),
  );
  const ctx = createWorkerContext({ run: runDir, 'max-concurrency': 1 });
  const task = { id: 'task-1', implementer: 'sanad', workspace: runDir, args: [] };
  ctx.taskMap.set(task.id, task);
  ctx.manifest.tasks[task.id] = { status: 'running' };
  const notices = [];
  ctx.notice = (_task, kind, data) => notices.push({ kind, data });
  return { ctx, task, notices, runDir };
}

test('one wait keeps its start across attempts and a later wait is a new episode', () => {
  const { ctx, task, runDir } = makeWaitContext();
  try {
    ctx.transition(task, 'retrying', { stateSince: '2026-12-22T04:13:57.000Z' });
    assert.equal(ctx.manifest.tasks['task-1'].providerWait.since, '2026-12-22T04:13:57.000Z');
    // A repeated automatic attempt is the same wait, not a new one.
    ctx.transition(task, 'retrying', { stateSince: '2026-12-22T04:14:57.000Z' });
    assert.equal(ctx.manifest.tasks['task-1'].providerWait.since, '2026-12-22T04:13:57.000Z');
    ctx.transition(task, 'resuming', {});
    assert.equal(ctx.manifest.tasks['task-1'].providerWait, null);
    // After the turn resumed, the next wait starts over.
    ctx.transition(task, 'retrying', { stateSince: '2026-12-22T05:00:00.000Z' });
    assert.equal(ctx.manifest.tasks['task-1'].providerWait.since, '2026-12-22T05:00:00.000Z');
  } finally {
    rmSync(runDir, { recursive: true, force: true });
  }
});

test('a long provider wait is journaled once and wakes a watcher', () => {
  const waitAt = Date.parse('2026-12-22T04:13:57.000Z');
  const clockDir = mkdtempSync(join(tmpdir(), 'delegate-provider-clock-test-'));
  const clockPath = join(clockDir, 'clock');
  writeFileSync(clockPath, String(waitAt));
  const previousClock = process.env[TEST_CLOCK_ENV];
  process.env[TEST_CLOCK_ENV] = clockPath;
  const { ctx, task, notices, runDir } = makeWaitContext();
  try {
    ctx.transition(task, 'retrying', {
      stateSince: new Date(waitAt).toISOString(),
      cause: 'rate_limit',
      route: { providerInstanceId: 'inst-1', model: 'model-1' },
      daemonRetry: { attempt: 1, budget: 3 },
    });
    const reconciler = createReconciler(ctx);
    reconciler.flagProviderWait('task-1');
    assert.deepEqual(notices, [], 'a wait that just started is not reported');

    writeFileSync(clockPath, String(waitAt + 180_000));
    reconciler.flagProviderWait('task-1');
    assert.equal(notices.length, 1);
    assert.equal(notices[0].kind, 'provider_wait');
    assert.equal(notices[0].data.provider, 'inst-1');
    assert.equal(notices[0].data.model, 'model-1');
    assert.equal(notices[0].data.cause, 'rate_limit');
    assert.equal(notices[0].data.waitedMs, 180_000);
    assert.equal(notices[0].data.retryAttempt, 1);
    // The record is a wake-up for both watcher surfaces, like route_changed.
    const record = { kind: 'provider_wait', to: 'provider_wait' };
    assert.equal(isActionableEvent(record), true);
    assert.equal(isWatchableEvent(record), true);

    // A repeated attempt inside the same wait stays quiet.
    ctx.transition(task, 'retrying', { stateSince: new Date(waitAt + 240_000).toISOString() });
    writeFileSync(clockPath, String(waitAt + 300_000));
    reconciler.flagProviderWait('task-1');
    assert.equal(notices.length, 1);

    // A separate wait after the turn resumed reports its own event, at once
    // when the daemon states a deadline beyond the window.
    ctx.transition(task, 'running', {});
    const resumeAt = new Date(waitAt + 400_000 + 180_001).toISOString();
    ctx.transition(task, 'retrying', {
      stateSince: new Date(waitAt + 400_000).toISOString(),
      daemonRetry: { attempt: 1, budget: 3, resumeAt },
    });
    reconciler.flagProviderWait('task-1');
    assert.equal(notices.length, 2);
    assert.equal(notices[1].data.resumeAt, resumeAt);
  } finally {
    if (previousClock == null) delete process.env[TEST_CLOCK_ENV];
    else process.env[TEST_CLOCK_ENV] = previousClock;
    rmSync(runDir, { recursive: true, force: true });
    rmSync(clockDir, { recursive: true, force: true });
  }
});

test('a provider wait watch line names the resume time when the daemon stated one', () => {
  const root = mkdtempSync(join(tmpdir(), 'delegate-provider-wait-watch-'));
  try {
    const runDir = join(root, 'run');
    mkdirSync(runDir, { recursive: true });
    const resumeAt = '2026-12-22T04:20:00.000Z';
    writeFileSync(join(runDir, 'manifest.json'), JSON.stringify({
      version: 'delegate-supervisor.v1',
      status: 'completed',
      seq: 1,
      tasks: { 'task-1': { id: 'task-1', status: 'completed' } },
    }));
    writeFileSync(join(runDir, 'events.jsonl'), `${JSON.stringify({
      seq: 1,
      taskId: 'task-1',
      implementer: 'sanad',
      workspace: root,
      from: 'retrying',
      to: 'provider_wait',
      kind: 'provider_wait',
      at: '2026-12-22T04:17:00.000Z',
      provider: 'inst-1',
      model: 'model-1',
      cause: 'rate_limit',
      waitedMs: 180_000,
      resumeAt,
    })}\n`);
    const config = join(root, 'config');
    mkdirSync(join(config, 'delegate-task-supervisor'), { recursive: true });
    const env = { ...process.env, XDG_CONFIG_HOME: config, APPDATA: config };
    delete env.SANAD_STATE_HOME;
    delete env.SANAD_HOME;
    const output = execFileSync(process.execPath, [
      fileURLToPath(new URL('../scripts/supervisor.mjs', import.meta.url)),
      'watch', '--run', runDir, '--cursor', join(root, 'cursor.json'), '--once', '--json', '--timeout-sec', '5',
    ], { encoding: 'utf8', env });
    const printed = output.trim().split('\n').filter(Boolean).map((line) => JSON.parse(line));
    const watched = printed.find((entry) => entry.kind === 'provider_wait');
    assert.ok(watched, 'watch must print the provider wait');
    assert.equal(watched.actionable, true);
    assert.equal(watched.resumeAt, resumeAt);
    assert.match(watched.line, /provider_wait {2}inst-1\/model-1 \(rate_limit\)/);
    assert.match(watched.line, /resume 2026-12-22T04:20:00\.000Z/);
  } finally {
    rmSync(root, { recursive: true, force: true });
  }
});
