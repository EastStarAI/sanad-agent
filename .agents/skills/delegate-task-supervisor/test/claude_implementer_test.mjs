// Claude Code as a supervised implementer (task 505).
//
// The implementer's own brief, permissions, and result contract belong to the
// upstream `claude-delegate` relay. What the supervisor owns — and what these
// tests pin — is the isolation boundary it validates (`--brief`, `--cd`,
// `--out-dir`), the artifact paths it derives from that boundary, and the
// workspace identity it remembers so a later continuation can name the exact
// Claude session.
//
// Validation exits the process on the first violation, so every case runs in a
// child process: an accepted spec is proven by the normalized task it prints,
// and a rejected spec is proven by its exit code plus the message it wrote.

import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { mkdirSync, mkdtempSync, realpathSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join, resolve } from 'node:path';
import test from 'node:test';
import { fileURLToPath, pathToFileURL } from 'node:url';

const HERE = dirname(fileURLToPath(import.meta.url));
const SKILL = resolve(HERE, '..');
const SPEC = pathToFileURL(join(SKILL, 'scripts', 'supervisor-spec.mjs')).href;

// The registry is file-backed under the user config directory. This file owns a
// throwaway one, so it can never read or rewrite the coordinator's registry.
const CONFIG_ROOT = mkdtempSync(join(tmpdir(), 'delegate-claude-config-'));
process.env.XDG_CONFIG_HOME = CONFIG_ROOT;

const VALIDATE_SCRIPT = `
const { validateSpec } = await import(${JSON.stringify(SPEC)});
const tasks = validateSpec(JSON.parse(process.env.CLAUDE_SPEC));
process.stdout.write(JSON.stringify(tasks));
`;

const root = mkdtempSync(join(tmpdir(), 'delegate-claude-test-'));
const workspace = join(root, 'workspace');
const otherWorkspace = join(root, 'other-workspace');
const outDir = join(root, 'out');
const brief = join(root, 'brief.txt');
mkdirSync(workspace, { recursive: true });
mkdirSync(otherWorkspace, { recursive: true });
mkdirSync(outDir, { recursive: true });
writeFileSync(brief, 'Bounded brief', 'utf8');
// `validateSpec` canonicalizes the workspace before a task exists, so every
// registry read and write is keyed by the realpath, never the raw temp path.
const canonicalWorkspace = realpathSync(workspace);

function claudeTask(overrides = {}) {
  return {
    id: 'claude-task',
    implementer: 'claude',
    workspace,
    command: 'node',
    args: [
      join(root, 'claude-delegate', 'scripts', 'relay.mjs'),
      '--brief', brief,
      '--cd', workspace,
      '--out-dir', outDir,
    ],
    ...overrides,
  };
}

function runValidate(task) {
  return spawnSync(process.execPath, ['--input-type=module', '-e', VALIDATE_SCRIPT], {
    encoding: 'utf8',
    env: { ...process.env, CLAUDE_SPEC: JSON.stringify({ tasks: [task] }) },
  });
}

function assertRejected(task, pattern) {
  const result = runValidate(task);
  assert.notEqual(result.status, 0, `expected rejection for ${JSON.stringify(task.args)}`);
  assert.match(result.stderr, pattern);
}

test('a claude task is accepted and its artifacts are derived from --out-dir', () => {
  const result = runValidate(claudeTask());
  assert.equal(result.status, 0, result.stderr);
  const [task] = JSON.parse(result.stdout);

  assert.equal(task.implementer, 'claude');
  assert.equal(task.workspace, realpathSync(workspace));
  // The relay's own artifact root is what the run observes, so the supervisor
  // must not accept a silent fallback to a temporary directory.
  assert.equal(task.resultPath, join(outDir, 'result.json'));
  assert.equal(task.timelinePath, join(outDir, 'events.jsonl'));
  assert.equal(task.timelineFormat, 'jsonl');
  // Sanad-only mechanisms never attach to a claude task.
  assert.equal(task.home, null);
  assert.equal(task.sourceRoot, null);
});

test('a claude task must declare the isolation boundary it edits', () => {
  assertRejected(
    claudeTask({ args: ['relay.mjs', '--cd', workspace, '--out-dir', outDir] }),
    /requires --brief/,
  );
  assertRejected(
    claudeTask({ args: ['relay.mjs', '--brief', join(root, 'missing.txt'), '--cd', workspace, '--out-dir', outDir] }),
    /--brief must be an existing absolute file path/,
  );
  assertRejected(
    claudeTask({ args: ['relay.mjs', '--brief', brief, '--out-dir', outDir] }),
    /requires --cd/,
  );
  assertRejected(
    claudeTask({ args: ['relay.mjs', '--brief', brief, '--cd', otherWorkspace, '--out-dir', outDir] }),
    /--cd must match task workspace/,
  );
  assertRejected(
    claudeTask({ args: ['relay.mjs', '--brief', brief, '--cd', workspace] }),
    /requires --out-dir/,
  );
  assertRejected(
    claudeTask({ args: ['relay.mjs', '--brief', brief, '--cd', workspace, '--out-dir', 'relative-out'] }),
    /--out-dir must be an absolute path/,
  );
});

test('a claude task cannot redirect its artifacts or its credentials', () => {
  assertRejected(
    claudeTask({ resultPath: join(root, 'elsewhere', 'result.json') }),
    /resultPath must match --out-dir result.json/,
  );
  assertRejected(
    claudeTask({ timelinePath: join(root, 'elsewhere', 'events.jsonl') }),
    /timelinePath must match --out-dir events.jsonl/,
  );
  assertRejected(
    claudeTask({ args: [...claudeTask().args, '--api-key=secret123'] }),
    /must not pass credentials via command args/,
  );
  // `home` on a relay only locates role skills: it is never injected as --home.
  const withHome = runValidate(claudeTask({ home: root }));
  assert.equal(withHome.status, 0, withHome.stderr);
  assert.deepEqual(JSON.parse(withHome.stdout)[0].effectiveArgs, claudeTask().args);
});

test('the workspace registry remembers the Claude session and defaults it to null', async () => {
  const { identityFor, recordIdentity } = await import(join(SKILL, 'scripts', 'supervisor-registry.mjs'));

  const before = identityFor(canonicalWorkspace);
  assert.equal(before.claude, null);
  // An entry written before this implementer existed still answers null.
  assert.equal(before.sanad, null);

  recordIdentity({ implementer: 'claude', workspace: canonicalWorkspace }, { sessionId: 'claude-session-42' });
  const after = identityFor(canonicalWorkspace);
  assert.equal(after.claude.sessionId, 'claude-session-42');
  assert.ok(after.claude.updatedAt);

  // A relay that observed no Claude session must not fabricate one.
  recordIdentity({ implementer: 'claude', workspace: canonicalWorkspace }, { resultSubtype: 'success' });
  assert.equal(identityFor(canonicalWorkspace).claude.sessionId, 'claude-session-42');
});
