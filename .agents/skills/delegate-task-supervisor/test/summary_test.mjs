import assert from 'node:assert/strict';
import { mkdirSync, mkdtempSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';

import {
  buildWatchSummary,
  condenseSummaryOutput,
  formatRoute,
  parseSizeCaps,
} from '../scripts/supervisor-summary.mjs';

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
