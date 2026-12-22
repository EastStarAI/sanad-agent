import assert from 'node:assert/strict';
import { execFileSync, spawn } from 'node:child_process';
import { existsSync, mkdirSync, mkdtempSync, readFileSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join, resolve } from 'node:path';
import test from 'node:test';
import { fileURLToPath } from 'node:url';

// The card hook is the only bridge between a delegated task and the card it
// names: the supervisor stays generic, so this file owns the contract facts a
// tracker-side implementation may rely on - the role vocabulary, the argument
// line, the one-line-per-card report, the bounded asynchronous call, and the
// running-card file `watch` reads.
import {
  CARD_HOOK_TIMEOUT_MS,
  CARD_ROLES,
  cardHookArguments,
  normalizeCards,
  normalizeRole,
  parseCardHookLine,
  runningCardNumbers,
  splitHookCommand,
  startCardHook,
  writeRunningCards,
} from '../scripts/supervisor-cards.mjs';

const HERE = dirname(fileURLToPath(import.meta.url));
const SKILL = resolve(HERE, '..');
const SUPERVISOR = join(SKILL, 'scripts', 'supervisor.mjs');
const WATCH = join(SKILL, 'scripts', 'supervisor.mjs');

function fixture(prefix) {
  return mkdtempSync(join(tmpdir(), prefix));
}

function runNode(script, args, env = process.env) {
  return execFileSync(process.execPath, [script, ...args], { encoding: 'utf8', env });
}

function runNodeFails(script, args, env = process.env) {
  try {
    execFileSync(process.execPath, [script, ...args], { encoding: 'utf8', env, stdio: ['ignore', 'pipe', 'pipe'] });
    assert.fail('command expected to fail');
  } catch (error) {
    return `${error.stdout || ''}\n${error.stderr || ''}`;
  }
}

function waitForCondition(predicate, timeoutMs = 10_000, intervalMs = 25) {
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
        // A partially written file is transient; keep waiting.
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

function readJournal(runDir) {
  const path = join(runDir, 'events.jsonl');
  if (!existsSync(path)) return [];
  return readFileSync(path, 'utf8')
    .split(/\r?\n/)
    .filter(Boolean)
    .map((line) => JSON.parse(line));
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

// The hook command is one shell-free string: a path containing whitespace must
// be quoted, exactly as a human would type it.
function hookCommand(...parts) {
  return parts.map((part) => (/\s/.test(part) ? `"${part}"` : part)).join(' ');
}

// A fast implementer fixture: it publishes a completed result after a delay,
// so the supervisor has a real attempt with a real running window.
function writeImplementer(root, delayMs = 400) {
  const path = join(root, 'implementer.mjs');
  writeFileSync(path, `
    import {mkdirSync, writeFileSync} from 'node:fs';
    import {dirname} from 'node:path';
    const [delay, resultPath] = process.argv.slice(2);
    mkdirSync(dirname(resultPath), {recursive:true});
    setTimeout(() => {
      writeFileSync(resultPath, JSON.stringify({status:'completed', exitCode:0}));
      process.exit(0);
    }, Number(delay));
  `, 'utf8');
  return path;
}

function writeTaskSpec(root, { cards, role, implementer, delayMs = 400, id = 't1' } = {}) {
  const out = join(root, `out-${id}`);
  const brief = join(root, `${id}-brief.md`);
  writeFileSync(brief, 'first brief\n', 'utf8');
  const specPath = join(root, 'tasks.json');
  const task = {
    id,
    implementer: 'opencode',
    workspace: root,
    command: process.execPath,
    args: [implementer, String(delayMs), join(out, 'result.json'), '--brief-file', brief],
    resultPath: join(out, 'result.json'),
    timelinePath: join(out, 'events.jsonl'),
    timelineFormat: 'jsonl',
  };
  if (cards !== undefined) task.cards = cards;
  if (role !== undefined) task.role = role;
  writeFileSync(specPath, JSON.stringify({ tasks: [task] }), 'utf8');
  return specPath;
}

test('the role vocabulary is exactly the joint contract roles', () => {
  assert.deepEqual([...CARD_ROLES].sort(), [
    'browser', 'critic', 'issue-writer', 'merge', 'ops', 'reviewer', 'study', 'tester', 'writer',
  ]);
  assert.deepEqual(normalizeRole('writer'), { role: 'writer' });
  assert.ok(normalizeRole('coordinator').error);
  assert.deepEqual(normalizeRole(null), { role: null });
});

test('cards accept a positive integer or a list, deduplicated and sorted', () => {
  assert.deepEqual(normalizeCards(7), { cards: [7] });
  assert.deepEqual(normalizeCards([5, 3, 5]), { cards: [3, 5] });
  assert.deepEqual(normalizeCards(null), { cards: null });
  for (const bad of [0, -1, 1.5, '5', [], [3, 0], [true]]) {
    assert.ok(normalizeCards(bad).error, `expected ${JSON.stringify(bad)} to be rejected`);
  }
});

test('the hook command is split without a shell', () => {
  assert.deepEqual(splitHookCommand('node /tmp/hook.mjs'), ['node', '/tmp/hook.mjs']);
  assert.deepEqual(splitHookCommand('node "/tmp/a b/hook.mjs" --flag'), ['node', '/tmp/a b/hook.mjs', '--flag']);
  assert.deepEqual(splitHookCommand("hook 'one two'"), ['hook', 'one two']);
  // No expansion, no operators: they are ordinary argument text.
  assert.deepEqual(splitHookCommand('hook $HOME ; rm -rf /'), ['hook', '$HOME', ';', 'rm', '-rf', '/']);
  assert.throws(() => splitHookCommand('hook "unterminated'));
  assert.throws(() => splitHookCommand('   '));
});

test('the argument line is the joint contract order', () => {
  assert.deepEqual(
    cardHookArguments({ taskId: 'write-171', role: 'writer', cards: [171] }),
    ['--event', 'started', '--task', 'write-171', '--role', 'writer', '--card', '171'],
  );
  assert.deepEqual(
    cardHookArguments({ taskId: 't1', role: 'reviewer', cards: [3, 5] }),
    ['--event', 'started', '--task', 't1', '--role', 'reviewer', '--card', '3', '--card', '5'],
  );
});

test('a hook report line is classified by its contract shape', () => {
  assert.deepEqual(parseCardHookLine('card 5: To Do -> In Progress'), {
    card: 5, outcome: 'moved', from: 'To Do', to: 'In Progress', line: 'card 5: To Do -> In Progress',
  });
  assert.equal(parseCardHookLine('card 5: unchanged already there').outcome, 'unchanged');
  assert.equal(parseCardHookLine('card 5: failed offline').outcome, 'failed');
  assert.equal(parseCardHookLine('card 5: failed offline').reason, 'offline');
  assert.equal(parseCardHookLine('not a card line'), null);
  assert.equal(parseCardHookLine('card 5: something else').outcome, 'unknown');
});

test('the running-card file is the union of running and queued task cards', () => {
  const tasks = [
    { id: 'a', status: 'running', cards: [3, 5] },
    { id: 'b', status: 'queued', cards: [5] },
    { id: 'c', status: 'held', cards: [9] },
    { id: 'd', status: 'completed', cards: [3] },
    { id: 'e', status: 'following', cards: [11] },
    { id: 'f', status: 'running' },
  ];
  assert.deepEqual(runningCardNumbers(tasks), [3, 5, 11]);

  const root = fixture('delegate-card-running-test-');
  const path = join(root, 'run', 'running-cards.txt');
  writeRunningCards(path, tasks);
  assert.equal(readFileSync(path, 'utf8'), '3\n5\n11\n');
  writeRunningCards(path, [{ id: 'a', status: 'completed', cards: [3, 5] }]);
  assert.equal(readFileSync(path, 'utf8'), '');
});

test('the hook call is asynchronous and bounded, and kills the direct child on timeout', async () => {
  const root = fixture('delegate-card-hook-timeout-test-');
  const hook = join(root, 'hanging-hook.mjs');
  writeFileSync(hook, `
    process.stdout.write('card 5: unchanged still working\\n');
    setInterval(() => {}, 1000);
  `, 'utf8');
  let pid = null;
  const started = Date.now();
  const outcome = await new Promise((resolvePromise) => {
    const handle = startCardHook({
      hook: hookCommand(process.execPath, hook),
      taskId: 't1',
      role: 'writer',
      cards: [5],
      timeoutMs: 400,
      onDone: resolvePromise,
    });
    pid = handle.pid;
  });
  const elapsed = Date.now() - started;
  assert.equal(outcome.timedOut, true);
  assert.ok(elapsed < 5_000, `timeout took ${elapsed}ms`);
  await waitForCondition(() => !processIsAlive(pid), 5_000);
});

test('a hook whose inherited pipe outlives the child does not hold the worker', async () => {
  const root = fixture('delegate-card-hook-pipe-test-');
  const hook = join(root, 'pipe-hook.mjs');
  writeFileSync(hook, `
    import {spawn} from 'node:child_process';
    // The grandchild inherits stdout; the hook itself exits at once.
    const grandchild = spawn(process.execPath, ['-e', 'setTimeout(() => {}, 1500)'], {stdio: 'inherit'});
    grandchild.unref();
    process.stdout.write('card 5: To Do -> In Progress\\n');
    process.exit(0);
  `, 'utf8');
  const started = Date.now();
  const outcome = await new Promise((resolvePromise) => {
    startCardHook({
      hook: hookCommand(process.execPath, hook),
      taskId: 't1',
      role: 'writer',
      cards: [5],
      timeoutMs: CARD_HOOK_TIMEOUT_MS,
      onDone: resolvePromise,
    });
  });
  assert.ok(Date.now() - started < 1_500, 'the inherited pipe must not hold the call open');
  assert.deepEqual(outcome.lines, ['card 5: To Do -> In Progress']);
});

test('a spec with cards requires a known role, and an unchanged spec keeps working', () => {
  const root = fixture('delegate-card-spec-test-');
  const env = { ...process.env, XDG_CONFIG_HOME: join(root, 'config') };
  const implementer = writeImplementer(root);
  const runDir = join(root, 'run');

  const missingRole = writeTaskSpec(root, { cards: 5, implementer });
  assert.match(runNodeFails(SUPERVISOR, ['start', '--spec', missingRole, '--run-dir', runDir], env), /role is required when cards is set/);
  const badRole = writeTaskSpec(root, { cards: 5, role: 'coordinator', implementer });
  assert.match(runNodeFails(SUPERVISOR, ['start', '--spec', badRole, '--run-dir', runDir], env), /invalid role/);
  const badCards = writeTaskSpec(root, { cards: 0, role: 'writer', implementer });
  assert.match(runNodeFails(SUPERVISOR, ['start', '--spec', badCards, '--run-dir', runDir], env), /cards/);

  // No cards, no role: the pre-existing spec shape still starts.
  const plain = writeTaskSpec(root, { implementer });
  const started = JSON.parse(runNode(SUPERVISOR, ['start', '--spec', plain, '--run-dir', runDir, '--verify-sec', '5'], env));
  assert.ok(started.supervisorPid > 0);
  runNode(SUPERVISOR, ['close', '--run', runDir, '--wait'], env);
});

test('a real attempt start calls the configured hook once and keeps running-cards current', async () => {
  const root = fixture('delegate-card-hook-run-test-');
  const env = { ...process.env, XDG_CONFIG_HOME: join(root, 'config') };
  const implementer = writeImplementer(root, 600);
  const hookLog = join(root, 'hook.log');
  const hook = join(root, 'hook.mjs');
  writeFileSync(hook, `
    import {appendFileSync} from 'node:fs';
    appendFileSync(process.env.HOOK_LOG, JSON.stringify(process.argv.slice(2)) + '\\n');
    process.stdout.write('card 3: To Do -> In Progress\\ncard 5: unchanged already there\\n');
  `, 'utf8');
  const spec = writeTaskSpec(root, { cards: [3, 5], role: 'writer', implementer });
  const runDir = join(root, 'run');
  const started = JSON.parse(runNode(SUPERVISOR, [
    'start', '--spec', spec, '--run-dir', runDir,
    '--card-hook', hookCommand(process.execPath, hook), '--verify-sec', '5',
  ], { ...env, HOOK_LOG: hookLog }));
  assert.ok(started.supervisorPid > 0);
  // The hook is run-level state of the manifest, not just a launch flag.
  assert.equal(JSON.parse(readFileSync(join(runDir, 'manifest.json'), 'utf8')).cardHook, hookCommand(process.execPath, hook));

  const runningCardsPath = join(runDir, 'running-cards.txt');
  await waitForCondition(() => existsSync(runningCardsPath)
    && readFileSync(runningCardsPath, 'utf8') === '3\n5\n');
  const hookEvent = await waitForCondition(
    () => readJournal(runDir).find((event) => event.kind === 'card_hook'),
  );
  assert.deepEqual(hookEvent.cards, [3, 5]);
  assert.equal(hookEvent.role, 'writer');
  assert.deepEqual(hookEvent.lines, ['card 3: To Do -> In Progress', 'card 5: unchanged already there']);
  assert.deepEqual(hookEvent.failed, []);

  const calls = readFileSync(hookLog, 'utf8').trim().split('\n').map((line) => JSON.parse(line));
  assert.equal(calls.length, 1);
  assert.deepEqual(calls[0], ['--event', 'started', '--task', 't1', '--role', 'writer', '--card', '3', '--card', '5']);

  await waitForCondition(() => readJournal(runDir).some((event) => event.to === 'completed'));
  await waitForCondition(() => readFileSync(runningCardsPath, 'utf8') === '');

  // A `continue` is a new attempt, so the hook runs again for it: the card is
  // moved on every real start, not only on the first one.
  const delta = join(root, 'delta.md');
  writeFileSync(delta, 'second brief\n', 'utf8');
  runNode(SUPERVISOR, ['continue', '--run', runDir, '--task', 't1', '--brief-file', delta, '--verify-sec', '5'], env);
  await waitForCondition(() => readJournal(runDir).filter((event) => event.kind === 'card_hook').length === 2);
  assert.equal(readFileSync(hookLog, 'utf8').trim().split('\n').length, 2);
  await waitForCondition(() => readJournal(runDir).filter((event) => event.to === 'completed').length === 2);
  await waitForCondition(() => readFileSync(runningCardsPath, 'utf8') === '');

  const status = JSON.parse(runNode(SUPERVISOR, ['status', '--run', runDir, '--json'], env));
  assert.deepEqual(status.tasks.t1.cards, [3, 5]);
  assert.equal(status.tasks.t1.role, 'writer');
  const brief = runNode(SUPERVISOR, ['status', '--run', runDir, '--brief'], env);
  assert.match(brief, /cards 3,5/);
  assert.match(brief, /role writer/);
  runNode(SUPERVISOR, ['close', '--run', runDir, '--wait'], env);
});

test('without a configured hook nothing runs and no card event is written', async () => {
  const root = fixture('delegate-card-no-hook-test-');
  const env = { ...process.env, XDG_CONFIG_HOME: join(root, 'config') };
  const implementer = writeImplementer(root, 200);
  const spec = writeTaskSpec(root, { cards: [3], role: 'writer', implementer });
  const runDir = join(root, 'run');
  runNode(SUPERVISOR, ['start', '--spec', spec, '--run-dir', runDir, '--verify-sec', '5'], env);
  await waitForCondition(() => readJournal(runDir).some((event) => event.to === 'completed'));
  assert.equal(readJournal(runDir).some((event) => event.kind === 'card_hook'), false);
  runNode(SUPERVISOR, ['close', '--run', runDir, '--wait'], env);
});

test('watch stays quiet on success and prints one actionable line per failed card', () => {
  const root = fixture('delegate-card-watch-test-');
  const runDir = join(root, 'run');
  mkdirSync(runDir, { recursive: true });
  writeFileSync(join(runDir, 'manifest.json'), JSON.stringify({
    version: 'delegate-supervisor.v1',
    runDir,
    supervisorPid: process.pid,
    status: 'running',
    closed: false,
    seq: 3,
    maxConcurrency: 1,
    active: 1,
    tasks: {},
  }), 'utf8');
  const at = new Date().toISOString();
  const records = [
    { seq: 1, taskId: 't1', kind: 'card_hook', to: 'card_hook', at, lines: ['card 5: To Do -> In Progress'], failed: [] },
    { seq: 2, taskId: 't1', kind: 'card_hook', to: 'card_hook', at, lines: ['card 6: unchanged done'], failed: [] },
    { seq: 3, taskId: 't2', kind: 'card_hook', to: 'card_hook', at, lines: ['card 7: failed offline'], failed: ['card 7: failed offline'] },
  ];
  writeFileSync(join(runDir, 'events.jsonl'), records.map((record) => JSON.stringify(record)).join('\n') + '\n', 'utf8');
  const output = runNode(WATCH, ['watch', '--run', runDir, '--cursor', join(root, 'cursor.json'), '--once', '--json']);
  const entries = output.split('\n').filter(Boolean).map((line) => JSON.parse(line));
  assert.equal(entries.length, 1);
  assert.equal(entries[0].cardHookLine, 'card 7: failed offline');
  assert.match(entries[0].line, /card 7: failed offline/);
  assert.equal(entries[0].actionable, true);
});
