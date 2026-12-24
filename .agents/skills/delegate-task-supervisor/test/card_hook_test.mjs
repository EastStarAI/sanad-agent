import assert from 'node:assert/strict';
import { execFileSync, spawn } from 'node:child_process';
import { existsSync, mkdirSync, mkdtempSync, readFileSync, realpathSync, writeFileSync } from 'node:fs';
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
  CARD_HOOK_MAX_OUTPUT_BYTES,
  CARD_HOOK_TIMEOUT_MS,
  CARD_ROLES,
  cardHookArguments,
  createCardHookRunner,
  normalizeCards,
  normalizeRole,
  parseCardHookLine,
  runningCardNumbers,
  splitHookCommand,
  startCardHook,
  writeRunningCards,
} from '../scripts/supervisor-cards.mjs';
import { isActionableEvent } from '../scripts/supervisor-events.mjs';
import { reconcileRun } from '../scripts/supervisor-watch.mjs';

const HERE = dirname(fileURLToPath(import.meta.url));
const SKILL = resolve(HERE, '..');
const SUPERVISOR = join(SKILL, 'scripts', 'supervisor.mjs');
const WATCH = join(SKILL, 'scripts', 'supervisor.mjs');

function fixture(prefix) {
  return mkdtempSync(join(tmpdir(), prefix));
}

function isolatedEnv(root) {
  const config = join(root, 'config');
  mkdirSync(join(config, 'delegate-task-supervisor'), { recursive: true });
  const env = { ...process.env, XDG_CONFIG_HOME: config, APPDATA: config };
  delete env.SANAD_STATE_HOME;
  delete env.SANAD_HOME;
  return env;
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

// A failing assertion must never leave a detached worker behind: every run a
// test starts is closed from `t.after`, and a cleanup timeout names the run.
function closeRunAfter(t, runDir, env) {
  t.after(() => {
    try {
      execFileSync(process.execPath, [SUPERVISOR, 'close', '--run', runDir, '--wait'], {
        encoding: 'utf8',
        env,
        timeout: 10_000,
        stdio: ['ignore', 'pipe', 'pipe'],
      });
    } catch (error) {
      t.diagnostic(`run cleanup failed for ${runDir}: ${error.message}`);
    }
  });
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

function writeTaskSpec(root, {
  cards, role, implementer, delayMs = 400, id = 't1',
  implementerName = 'opencode', briefContent = 'first brief\n', briefArgs, extra = {},
} = {}) {
  const out = join(root, `out-${id}`);
  const brief = join(root, `${id}-brief.md`);
  writeFileSync(brief, briefContent, 'utf8');
  const specPath = join(root, 'tasks.json');
  const task = {
    id,
    implementer: implementerName,
    workspace: root,
    command: process.execPath,
    args: [implementer, String(delayMs), join(out, 'result.json'), ...(briefArgs ?? ['--brief-file', brief])],
    resultPath: join(out, 'result.json'),
    timelinePath: join(out, 'events.jsonl'),
    timelineFormat: 'jsonl',
    ...extra,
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
  // Windows paths: backslashes are literal except \" and \\ inside double quotes.
  assert.deepEqual(splitHookCommand('C:\\tools\\hook.exe --x'), ['C:\\tools\\hook.exe', '--x']);
  assert.deepEqual(
    splitHookCommand('"C:\\Program Files\\Card Hook\\hook.exe" --event started'),
    ['C:\\Program Files\\Card Hook\\hook.exe', '--event', 'started'],
  );
  assert.deepEqual(
    splitHookCommand('"C:\\tools\\hook.exe" --quote "a\\"b" --slash "c\\\\d"'),
    ['C:\\tools\\hook.exe', '--quote', 'a"b', '--slash', 'c\\d'],
  );
  assert.deepEqual(splitHookCommand("hook 'C:\\tools\\x'"), ['hook', 'C:\\tools\\x']);
  // A path starting with two backslashes keeps both; inside double quotes a
  // literal pair is written as an escaped pair.
  assert.deepEqual(
    splitHookCommand('\\\\server\\share\\hook.exe --x'),
    ['\\\\server\\share\\hook.exe', '--x'],
  );
  assert.deepEqual(
    splitHookCommand('"\\\\\\\\server\\share\\hook.exe" --x'),
    ['\\\\server\\share\\hook.exe', '--x'],
  );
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
  assert.deepEqual(parseCardHookLine('card 5: old state -> new state'), {
    card: 5, outcome: 'moved', from: 'old state', to: 'new state', line: 'card 5: old state -> new state',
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
  writeRunningCards(path, [{ id: 'a', status: 'cancelled', cards: [3] }]);
  assert.equal(readFileSync(path, 'utf8'), '');

  // A run that names no cards leaves an existing file untouched.
  const handWritten = '# hand-written by coordinator\n42\n';
  writeFileSync(path, handWritten, 'utf8');
  assert.equal(writeRunningCards(path, [{ id: 'a', status: 'running' }]), null);
  assert.equal(readFileSync(path, 'utf8'), handWritten);
});

test('reconcileRun leaves a no-card run hand-written running-card file untouched', () => {
  const root = fixture('delegate-card-reconcile-nocard-test-');
  const runDir = join(root, 'run');
  mkdirSync(runDir, { recursive: true });
  const cardsPath = join(runDir, 'running-cards.txt');
  writeFileSync(cardsPath, '# hand-written by coordinator\n42\n', 'utf8');
  writeFileSync(join(runDir, 'manifest.json'), JSON.stringify({
    version: 'delegate-supervisor.v1',
    runDir,
    supervisorPid: 0,
    status: 'running',
    closed: false,
    seq: 1,
    maxConcurrency: 1,
    active: 1,
    tasks: { t1: { id: 't1', status: 'running', pid: 0 } },
  }), 'utf8');
  const outcome = reconcileRun(runDir);
  assert.equal(outcome.changed, true);
  assert.equal(readFileSync(cardsPath, 'utf8'), '# hand-written by coordinator\n42\n');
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
    process.stdout.write('card 5: old state -> new state\\n');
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
  assert.deepEqual(outcome.lines, ['card 5: old state -> new state']);
});

test('a hook report is bounded by bytes and each line by 400 characters', async () => {
  const root = fixture('delegate-card-hook-bound-test-');
  const longLine = join(root, 'long-line-hook.mjs');
  writeFileSync(longLine, `
    process.stdout.write('card 5: failed ' + 'x'.repeat(200000) + '\\n');
  `, 'utf8');
  const longOutcome = await new Promise((resolvePromise) => {
    startCardHook({
      hook: hookCommand(process.execPath, longLine),
      taskId: 't1',
      role: 'writer',
      cards: [5],
      timeoutMs: CARD_HOOK_TIMEOUT_MS,
      onDone: resolvePromise,
    });
  });
  assert.equal(longOutcome.truncated, true);
  assert.equal(longOutcome.lines.length, 1);
  assert.ok(longOutcome.lines[0].length <= 400, `line has ${longOutcome.lines[0].length} characters`);
  assert.ok(Buffer.byteLength(longOutcome.lines.join('\n'), 'utf8') <= CARD_HOOK_MAX_OUTPUT_BYTES);

  const multi = join(root, 'multibyte-hook.mjs');
  writeFileSync(multi, `
    for (let index = 0; index < 60; index += 1) {
      process.stdout.write('card ' + (index + 1) + ': failed ' + '\u{1F600}'.repeat(300) + '\\n');
    }
  `, 'utf8');
  const multiOutcome = await new Promise((resolvePromise) => {
    startCardHook({
      hook: hookCommand(process.execPath, multi),
      taskId: 't1',
      role: 'writer',
      cards: [5],
      timeoutMs: CARD_HOOK_TIMEOUT_MS,
      onDone: resolvePromise,
    });
  });
  assert.equal(multiOutcome.truncated, true);
  const bytes = Buffer.byteLength(multiOutcome.lines.join('\n'), 'utf8');
  assert.ok(bytes <= CARD_HOOK_MAX_OUTPUT_BYTES, `report is ${bytes} bytes`);
  assert.equal(multiOutcome.lines.some((line) => line.includes('\uFFFD')), false);
  for (const line of multiOutcome.lines) {
    assert.ok([...line].length <= 400, `line has ${[...line].length} characters`);
  }
});

test('a spec with cards requires a known role, and an unchanged spec keeps working', async (t) => {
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
  closeRunAfter(t, runDir, env);
});

test('a real attempt start calls the configured hook once and keeps running-cards current', async (t) => {
  const root = fixture('delegate-card-hook-run-test-');
  const env = { ...process.env, XDG_CONFIG_HOME: join(root, 'config') };
  const implementer = writeImplementer(root, 600);
  const hookLog = join(root, 'hook.log');
  const hook = join(root, 'hook.mjs');
  writeFileSync(hook, `
    import {appendFileSync} from 'node:fs';
    appendFileSync(process.env.HOOK_LOG, JSON.stringify(process.argv.slice(2)) + '\\n');
    process.stdout.write('card 3: old state -> new state\\ncard 5: unchanged already there\\n');
  `, 'utf8');
  const spec = writeTaskSpec(root, { cards: [3, 5], role: 'writer', implementer });
  const runDir = join(root, 'run');
  const started = JSON.parse(runNode(SUPERVISOR, [
    'start', '--spec', spec, '--run-dir', runDir,
    '--card-hook', hookCommand(process.execPath, hook), '--verify-sec', '5',
  ], { ...env, HOOK_LOG: hookLog }));
  assert.ok(started.supervisorPid > 0);
  closeRunAfter(t, runDir, env);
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
  assert.deepEqual(hookEvent.lines, ['card 3: old state -> new state', 'card 5: unchanged already there']);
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
});

test('an agy task with a role and a card fires the hook at its attempt start', async (t) => {
  const root = realpathSync(fixture('delegate-card-agy-role-test-'));
  const callerHome = join(root, 'caller-home');
  const env = { ...process.env, XDG_CONFIG_HOME: join(root, 'config'), SANAD_HOME: callerHome };
  const workspace = root;
  const home = join(root, 'home');
  mkdirSync(join(workspace, '.agents', 'skills', 'graphify'), { recursive: true });
  writeFileSync(join(workspace, '.agents', 'skills', 'graphify', 'SKILL.md'), '# graphify\n', 'utf8');
  mkdirSync(join(home, 'skills', 'ponytail'), { recursive: true });
  writeFileSync(join(home, 'skills', 'ponytail', 'SKILL.md'), '# ponytail\n', 'utf8');
  const roles = join(root, 'checklist.md');
  writeFileSync(roles, '### Roles\n\n| Role | Skills to load |\n|---|---|\n| Writer | `graphify` `ponytail` |\n', 'utf8');
  const skills = [
    { id: 'graphify', path: join(workspace, '.agents', 'skills', 'graphify', 'SKILL.md') },
    { id: 'ponytail', path: join(home, 'skills', 'ponytail', 'SKILL.md') },
  ];
  const brief = [
    'Task.',
    '',
    '## Skills for this role (writer)',
    'Before any other step load every skill below (skill_load, or read the file when it is not listed) and follow it. Name the loaded skills in the report.',
    ...skills.map((skill) => `- ${skill.id}: ${skill.path}`),
    '',
  ].join('\n');
  const envProbe = join(root, 'env.txt');
  const implementer = join(root, 'implementer.mjs');
  writeFileSync(implementer, `
    import {mkdirSync, writeFileSync} from 'node:fs';
    import {dirname} from 'node:path';
    const [delay, resultPath] = process.argv.slice(2);
    mkdirSync(dirname(resultPath), {recursive:true});
    writeFileSync(${JSON.stringify(envProbe)}, process.env.SANAD_HOME ?? '');
    setTimeout(() => {
      writeFileSync(resultPath, JSON.stringify({status:'completed', exitCode:0}));
      process.exit(0);
    }, Number(delay));
  `, 'utf8');
  const hookLog = join(root, 'hook.log');
  const hook = join(root, 'hook.mjs');
  writeFileSync(hook, `
    import {appendFileSync} from 'node:fs';
    appendFileSync(process.env.HOOK_LOG, JSON.stringify(process.argv.slice(2)) + '\\n');
    process.stdout.write('card 5: old state -> new state\\n');
  `, 'utf8');
  const spec = writeTaskSpec(root, {
    cards: [5], role: 'writer', implementer, implementerName: 'agy',
    briefContent: brief, briefArgs: ['--brief', join(root, 't1-brief.md')],
    extra: { home },
  });
  const runDir = join(root, 'run');
  const started = JSON.parse(runNode(SUPERVISOR, [
    'start', '--spec', spec, '--run-dir', runDir, '--roles-file', roles,
    '--card-hook', hookCommand(process.execPath, hook), '--verify-sec', '5',
  ], { ...env, HOOK_LOG: hookLog }));
  assert.ok(started.supervisorPid > 0);
  closeRunAfter(t, runDir, env);

  const hookEvent = await waitForCondition(() => readJournal(runDir).find((event) => event.kind === 'card_hook'));
  assert.deepEqual(hookEvent.cards, [5]);
  assert.equal(hookEvent.role, 'writer');
  const calls = readFileSync(hookLog, 'utf8').trim().split('\n').map((line) => JSON.parse(line));
  assert.deepEqual(calls[0], ['--event', 'started', '--task', 't1', '--role', 'writer', '--card', '5']);
  // The relay Home is a skills root only: the relay never receives --home and
  // never inherits it as SANAD_HOME.
  const persisted = JSON.parse(readFileSync(join(runDir, 'tasks.json'), 'utf8'));
  assert.equal(persisted.tasks[0].effectiveArgs.includes('--home'), false);
  await waitForCondition(() => existsSync(envProbe));
  assert.equal(readFileSync(envProbe, 'utf8'), callerHome);
  await waitForCondition(() => readJournal(runDir).some((event) => event.to === 'completed'));
});

test('without a configured hook nothing runs and no card event is written', async (t) => {
  const root = fixture('delegate-card-no-hook-test-');
  const env = { ...process.env, XDG_CONFIG_HOME: join(root, 'config') };
  const implementer = writeImplementer(root, 200);
  const spec = writeTaskSpec(root, { cards: [3], role: 'writer', implementer });
  const runDir = join(root, 'run');
  const started = JSON.parse(runNode(SUPERVISOR, ['start', '--spec', spec, '--run-dir', runDir, '--verify-sec', '5'], env));
  assert.ok(started.supervisorPid > 0);
  closeRunAfter(t, runDir, env);
  await waitForCondition(() => readJournal(runDir).some((event) => event.to === 'completed'));
  assert.equal(readJournal(runDir).some((event) => event.kind === 'card_hook'), false);
});

test('a worker run with no cards leaves an existing running-card file untouched', async (t) => {
  const root = fixture('delegate-card-nocard-run-test-');
  const env = { ...process.env, XDG_CONFIG_HOME: join(root, 'config') };
  const implementer = writeImplementer(root, 200);
  const spec = writeTaskSpec(root, { implementer });
  const runDir = join(root, 'run');
  mkdirSync(runDir, { recursive: true });
  const cardsPath = join(runDir, 'running-cards.txt');
  writeFileSync(cardsPath, '# hand-written by coordinator\n42\n', 'utf8');
  const started = JSON.parse(runNode(SUPERVISOR, ['start', '--spec', spec, '--run-dir', runDir, '--verify-sec', '5'], env));
  assert.ok(started.supervisorPid > 0);
  closeRunAfter(t, runDir, env);
  await waitForCondition(() => readJournal(runDir).some((event) => event.to === 'completed'));
  assert.equal(readFileSync(cardsPath, 'utf8'), '# hand-written by coordinator\n42\n');
});

test('a hook that cannot start is one actionable line naming the card', async (t) => {
  const root = fixture('delegate-card-hook-spawn-test-');
  const env = isolatedEnv(root);
  const implementer = writeImplementer(root, 300);
  const spec = writeTaskSpec(root, { cards: [9], role: 'writer', implementer });
  const runDir = join(root, 'run');
  const started = JSON.parse(runNode(SUPERVISOR, [
    'start', '--spec', spec, '--run-dir', runDir,
    '--card-hook', join(root, 'no-such-hook'), '--verify-sec', '5',
  ], env));
  assert.ok(started.supervisorPid > 0);
  closeRunAfter(t, runDir, env);
  const hookEvent = await waitForCondition(() => readJournal(runDir).find((event) => event.kind === 'card_hook'));
  assert.match(hookEvent.error, /ENOENT/);
  await waitForCondition(() => readJournal(runDir).some((event) => event.to === 'completed'));
  const output = runNode(WATCH, ['watch', '--run', runDir, '--cursor', join(root, 'cursor.json'), '--once', '--json'], env);
  const entries = output.split('\n').filter(Boolean).map((line) => JSON.parse(line))
    .filter((entry) => entry.kind === 'card_hook');
  assert.equal(entries.length, 1);
  assert.match(entries[0].cardHookLine, /^card 9: failed spawn .*ENOENT$/);
  assert.equal(entries[0].actionable, true);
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
    { seq: 1, taskId: 't1', kind: 'card_hook', to: 'card_hook', at, lines: ['card 5: old state -> new state'], failed: [] },
    { seq: 2, taskId: 't1', kind: 'card_hook', to: 'card_hook', at, lines: ['card 6: unchanged done'], failed: [] },
    { seq: 3, taskId: 't2', kind: 'card_hook', to: 'card_hook', at, lines: ['card 7: failed offline'], failed: ['card 7: failed offline'] },
  ];
  writeFileSync(join(runDir, 'events.jsonl'), records.map((record) => JSON.stringify(record)).join('\n') + '\n', 'utf8');
  const output = runNode(WATCH, ['watch', '--run', runDir, '--cursor', join(root, 'cursor.json'), '--once', '--json'], isolatedEnv(root));
  const entries = output.split('\n').filter(Boolean).map((line) => JSON.parse(line));
  assert.equal(entries.length, 1);
  assert.equal(entries[0].cardHookLine, 'card 7: failed offline');
  assert.match(entries[0].line, /card 7: failed offline/);
  assert.equal(entries[0].actionable, true);
});

test('watch names every card when a hook fails without a failed line', () => {
  const root = fixture('delegate-card-watch-failure-test-');
  const runDir = join(root, 'run');
  mkdirSync(runDir, { recursive: true });
  writeFileSync(join(runDir, 'manifest.json'), JSON.stringify({
    version: 'delegate-supervisor.v1',
    runDir,
    supervisorPid: process.pid,
    status: 'running',
    closed: false,
    seq: 5,
    maxConcurrency: 1,
    active: 1,
    tasks: {},
  }), 'utf8');
  const at = new Date().toISOString();
  const longReason = 'card 9: failed ' + 'y'.repeat(800);
  const records = [
    { seq: 1, taskId: 't1', kind: 'card_hook', to: 'card_hook', at, cards: [9], role: 'writer',
      exitCode: null, timedOut: false, lines: [], failed: [], error: 'spawn /nonexistent/hook-xyz ENOENT' },
    { seq: 2, taskId: 't2', kind: 'card_hook', to: 'card_hook', at, cards: [4, 6], role: 'tester',
      exitCode: null, timedOut: true, lines: [], failed: [] },
    { seq: 3, taskId: 't3', kind: 'card_hook', to: 'card_hook', at, cards: [8], role: 'reviewer',
      exitCode: 2, timedOut: false, lines: [], failed: [] },
    { seq: 4, taskId: 't4', kind: 'card_hook', to: 'card_hook', at, cards: [2], role: 'writer',
      exitCode: 0, timedOut: false, lines: ['card 2: unchanged already there'], failed: [] },
    { seq: 5, taskId: 't5', kind: 'card_hook', to: 'card_hook', at, cards: [9], role: 'writer',
      exitCode: 1, timedOut: false, lines: [longReason], failed: [longReason] },
  ];
  writeFileSync(join(runDir, 'events.jsonl'), records.map((record) => JSON.stringify(record)).join('\n') + '\n', 'utf8');
  const output = runNode(WATCH, ['watch', '--run', runDir, '--cursor', join(root, 'cursor.json'), '--once', '--json'], isolatedEnv(root));
  const entries = output.split('\n').filter(Boolean).map((line) => JSON.parse(line));
  const lines = entries.map((entry) => entry.cardHookLine);
  assert.equal(entries.every((entry) => entry.actionable === true), true);
  assert.equal(lines.filter((line) => line.startsWith('card 9: failed spawn /nonexistent/hook-xyz ENOENT')).length, 1);
  assert.equal(lines.filter((line) => line === 'card 4: failed timeout').length, 1);
  assert.equal(lines.filter((line) => line === 'card 6: failed timeout').length, 1);
  assert.equal(lines.filter((line) => line === 'card 8: failed exit 2').length, 1);
  assert.equal(entries.length, 5);
  const longEntry = entries.find((entry) => entry.taskId === 't5');
  assert.ok(longEntry);
  assert.ok(longEntry.cardHookLine.length <= 400, `line has ${longEntry.cardHookLine.length} characters`);
  assert.ok(longEntry.line.length <= 480, `watch line has ${longEntry.line.length} characters`);
});

test('a card hook that fails twice then succeeds emits first failure and final success only', async () => {
  const root = fixture('delegate-card-hook-retry-succeed-');
  const callsPath = join(root, 'calls.jsonl');
  const hook = join(root, 'flaky-hook.mjs');
  writeFileSync(hook, `
    import {appendFileSync, existsSync, readFileSync} from 'node:fs';
    const callsPath = ${JSON.stringify(callsPath)};
    const prev = existsSync(callsPath) ? readFileSync(callsPath, 'utf8').trim().split('\\n').filter(Boolean).length : 0;
    const call = prev + 1;
    appendFileSync(callsPath, JSON.stringify({ call, at: Date.now(), args: process.argv.slice(2) }) + '\\n');
    if (call === 1) {
      setInterval(() => {}, 1000);
    } else if (call === 2) {
      process.stdout.write('card 5: failed offline\\n');
      process.exit(1);
    } else {
      process.stdout.write('card 5: old state -> new state\\n');
      process.exit(0);
    }
  `, 'utf8');

  const events = [];
  let firstFailureAt = null;
  const runner = createCardHookRunner({
    timeoutMs: 250,
    maxRetries: 3,
    backoffMs: 120,
  });
  const callStarted = Date.now();
  runner.run({
    hook: hookCommand(process.execPath, hook),
    taskId: 't1',
    role: 'writer',
    cards: [5],
    onEvent: (report) => {
      if (firstFailureAt == null) firstFailureAt = Date.now();
      events.push(report);
    },
  });
  assert.ok(Date.now() - callStarted < 100, 'run must not wait for the hook or retries');

  await waitForCondition(() => events.length === 2, 10_000);
  // Confirm no extra retry fires after success.
  await new Promise((r) => setTimeout(r, 300));
  assert.equal(events.length, 2);

  const calls = readFileSync(callsPath, 'utf8').trim().split('\n').map((line) => JSON.parse(line));
  assert.equal(calls.length, 3);
  const pause1 = calls[1].at - firstFailureAt;
  const pause2 = calls[2].at - calls[1].at;
  assert.ok(pause2 > pause1, `expected growing pause, got pause1=${pause1}ms pause2=${pause2}ms`);

  // Event 1: exact present failure shape (no retryOutcome).
  assert.equal(events[0].timedOut, true);
  assert.equal(events[0].retryOutcome, undefined);
  // Event 2: final success after 3 tries.
  assert.equal(events[1].retryOutcome, 'succeeded');
  assert.equal(events[1].tries, 3);
  assert.deepEqual(events[1].cards, [5]);

  const at = new Date().toISOString();
  const records = events.map((ev, index) => ({
    seq: index + 1, taskId: 't1', kind: 'card_hook', to: 'card_hook', at, ...ev,
  }));
  assert.equal(isActionableEvent(records[0]), true);
  assert.equal(isActionableEvent(records[1]), true);

  const runDir = join(root, 'run');
  mkdirSync(runDir, { recursive: true });
  writeFileSync(join(runDir, 'manifest.json'), JSON.stringify({
    version: 'delegate-supervisor.v1', runDir, supervisorPid: process.pid,
    status: 'running', closed: false, seq: 2, maxConcurrency: 1, active: 1, tasks: {},
  }), 'utf8');
  writeFileSync(join(runDir, 'events.jsonl'), records.map((r) => JSON.stringify(r)).join('\n') + '\n', 'utf8');
  const output = runNode(WATCH, ['watch', '--run', runDir, '--cursor', join(root, 'cursor.json'), '--once', '--json'], isolatedEnv(root));
  const entries = output.split('\n').filter(Boolean).map((line) => JSON.parse(line));
  assert.equal(entries.length, 2);
  assert.equal(entries[0].cardHookLine, 'card 5: failed timeout');
  assert.equal(entries[1].cardHookLine, 'card 5: succeeded after 3 tries');
  assert.equal(entries[1].actionable, true);
});

test('a card hook that always fails stops after bounded retries and emits first failure and given up only', async () => {
  const root = fixture('delegate-card-hook-retry-exhaust-');
  const callsPath = join(root, 'calls.jsonl');
  const hook = join(root, 'always-fail-hook.mjs');
  writeFileSync(hook, `
    import {appendFileSync} from 'node:fs';
    appendFileSync(${JSON.stringify(callsPath)}, JSON.stringify({ at: Date.now(), args: process.argv.slice(2) }) + '\\n');
    setInterval(() => {}, 1000);
  `, 'utf8');

  const events = [];
  const runner = createCardHookRunner({
    timeoutMs: 200,
    maxRetries: 2,
    backoffMs: 60,
  });
  runner.run({
    hook: hookCommand(process.execPath, hook),
    taskId: 't1',
    role: 'writer',
    cards: [7],
    onEvent: (report) => events.push(report),
  });

  await waitForCondition(() => events.length === 2, 10_000);
  await new Promise((r) => setTimeout(r, 350));
  assert.equal(events.length, 2);

  const calls = readFileSync(callsPath, 'utf8').trim().split('\n').map((line) => JSON.parse(line));
  assert.equal(calls.length, 3); // 1 initial + 2 retries

  assert.equal(events[0].timedOut, true);
  assert.equal(events[0].retryOutcome, undefined);
  assert.equal(events[1].timedOut, true);
  assert.equal(events[1].retryOutcome, 'given_up');
  assert.equal(events[1].tries, 3);

  const at = new Date().toISOString();
  const records = events.map((ev, index) => ({
    seq: index + 1, taskId: 't1', kind: 'card_hook', to: 'card_hook', at, ...ev,
  }));
  const runDir = join(root, 'run');
  mkdirSync(runDir, { recursive: true });
  writeFileSync(join(runDir, 'manifest.json'), JSON.stringify({
    version: 'delegate-supervisor.v1', runDir, supervisorPid: process.pid,
    status: 'running', closed: false, seq: 2, maxConcurrency: 1, active: 1, tasks: {},
  }), 'utf8');
  writeFileSync(join(runDir, 'events.jsonl'), records.map((r) => JSON.stringify(r)).join('\n') + '\n', 'utf8');
  const output = runNode(WATCH, ['watch', '--run', runDir, '--cursor', join(root, 'cursor.json'), '--once', '--json'], isolatedEnv(root));
  const entries = output.split('\n').filter(Boolean).map((line) => JSON.parse(line));
  assert.equal(entries.length, 2);
  assert.equal(entries[0].cardHookLine, 'card 7: failed timeout');
  assert.equal(entries[1].cardHookLine, 'card 7: gave up after 3 tries (timeout)');
  assert.equal(entries[1].actionable, true);
});

test('a newer card move for the same card voids an older pending retry without affecting siblings', async () => {
  const root = fixture('delegate-card-hook-overtake-');
  const callsPath = join(root, 'calls.jsonl');
  const hook = join(root, 'overtake-hook.mjs');
  writeFileSync(hook, `
    import {appendFileSync, existsSync, readFileSync} from 'node:fs';
    const args = process.argv.slice(2);
    const task = args[args.indexOf('--task') + 1];
    const role = args[args.indexOf('--role') + 1];
    const cards = [];
    for (let i = 0; i < args.length; i += 1) {
      if (args[i] === '--card') cards.push(Number(args[i + 1]));
    }
    const callsPath = ${JSON.stringify(callsPath)};
    const prev = existsSync(callsPath) ? readFileSync(callsPath, 'utf8').trim().split('\\n').filter(Boolean).map((l) => JSON.parse(l)) : [];
    const attemptForTask = prev.filter((c) => c.task === task).length + 1;
    appendFileSync(callsPath, JSON.stringify({ task, role, cards, attempt: attemptForTask, at: Date.now() }) + '\\n');
    if (task === 't1' && attemptForTask === 1) {
      for (const c of cards) process.stdout.write('card ' + c + ': failed offline\\n');
      process.exit(1);
    }
    for (const c of cards) process.stdout.write('card ' + c + ': old -> new\\n');
    process.exit(0);
  `, 'utf8');

  const events = [];
  const runner = createCardHookRunner({
    timeoutMs: 2_000,
    maxRetries: 3,
    backoffMs: 250,
  });
  runner.run({
    hook: hookCommand(process.execPath, hook),
    taskId: 't1',
    role: 'writer',
    cards: [3, 5],
    onEvent: (report) => events.push({ taskId: 't1', ...report }),
  });

  // Wait for t1's first failure so its retry for [3, 5] is pending.
  await waitForCondition(() => events.length === 1, 5_000);
  // Start a newer move for card 5 only while t1's retry is still pending.
  runner.run({
    hook: hookCommand(process.execPath, hook),
    taskId: 't2',
    role: 'reviewer',
    cards: [5],
    onEvent: (report) => events.push({ taskId: 't2', ...report }),
  });

  await waitForCondition(() => events.some((e) => e.taskId === 't1' && e.retryOutcome === 'succeeded'), 5_000);
  await waitForCondition(() => events.some((e) => e.taskId === 't2'), 5_000);
  await new Promise((r) => setTimeout(r, 400));

  const calls = readFileSync(callsPath, 'utf8').trim().split('\n').map((line) => JSON.parse(line));
  assert.equal(calls.length, 3);
  assert.deepEqual(calls[0].cards, [3, 5]);
  assert.equal(calls[0].task, 't1');
  assert.deepEqual(calls[1].cards, [5]);
  assert.equal(calls[1].task, 't2');
  // t1's retry ran for card 3 only; card 5 was voided.
  assert.deepEqual(calls[2].cards, [3]);
  assert.equal(calls[2].task, 't1');

  const t1Final = events.find((e) => e.taskId === 't1' && e.retryOutcome === 'succeeded');
  assert.deepEqual(t1Final.cards, [3]);
  assert.equal(t1Final.tries, 2);
});

test('an older in-flight hook never completes its move after a newer move for the same card', async () => {
  const root = fixture('delegate-card-hook-inflight-overtake-');
  const orderPath = join(root, 'order.jsonl');
  const statePath = join(root, 'state.txt');
  const hook = join(root, 'inflight-hook.mjs');
  writeFileSync(hook, `
    import {appendFileSync, writeFileSync} from 'node:fs';
    const args = process.argv.slice(2);
    const task = args[args.indexOf('--task') + 1];
    const finish = () => {
      writeFileSync(${JSON.stringify(statePath)}, task, 'utf8');
      appendFileSync(${JSON.stringify(orderPath)}, JSON.stringify({ task, at: Date.now() }) + '\\n');
      process.stdout.write('card 5: old -> ' + task + '\\n');
      process.exit(0);
    };
    if (task === 't1') setTimeout(finish, 200);
    else finish();
  `, 'utf8');

  const events = [];
  const runner = createCardHookRunner({ timeoutMs: 2_000, maxRetries: 3, backoffMs: 80 });
  runner.run({
    hook: hookCommand(process.execPath, hook),
    taskId: 't1',
    role: 'writer',
    cards: [5],
    onEvent: (report) => events.push({ taskId: 't1', ...report }),
  });
  await new Promise((r) => setTimeout(r, 40));
  const secondCallStarted = Date.now();
  runner.run({
    hook: hookCommand(process.execPath, hook),
    taskId: 't2',
    role: 'reviewer',
    cards: [5],
    onEvent: (report) => events.push({ taskId: 't2', ...report }),
  });
  assert.ok(Date.now() - secondCallStarted < 50, 'second run must not block waiting for the older hook');

  await waitForCondition(() => events.some((e) => e.taskId === 't2'), 5_000);
  await new Promise((r) => setTimeout(r, 300));

  const order = readFileSync(orderPath, 'utf8').trim().split('\n').map((line) => JSON.parse(line));
  assert.deepEqual(order.map((c) => c.task), ['t1', 't2']);
  assert.equal(readFileSync(statePath, 'utf8'), 't2');
  assert.equal(events.length, 1);
  assert.equal(events[0].taskId, 't2');
});

test('overtaken cards are omitted from stale first-failure and given-up reports and non-batch failures finalize', async () => {
  const root = fixture('delegate-card-hook-stale-filter-');
  const hook = join(root, 'stale-hook.mjs');
  writeFileSync(hook, `
    const args = process.argv.slice(2);
    const task = args[args.indexOf('--task') + 1];
    const cards = [];
    for (let i = 0; i < args.length; i += 1) {
      if (args[i] === '--card') cards.push(Number(args[i + 1]));
    }
    if (task === 't1') {
      const delay = cards.includes(5) ? 150 : 0;
      setTimeout(() => {
        if (cards.includes(3)) process.stdout.write('card 3: failed a\\n');
        if (cards.includes(5)) process.stdout.write('card 5: failed b\\n');
        process.exit(1);
      }, delay);
    } else if (task === 't3') {
      if (cards.includes(3)) process.stdout.write('card 3: old -> new\\n');
      if (cards.includes(5)) process.stdout.write('card 5: failed b\\n');
      setTimeout(() => process.exit(1), 150);
    } else if (task === 't5') {
      process.stdout.write('card 99: failed other\\n');
      process.exit(1);
    } else {
      for (const c of cards) process.stdout.write('card ' + c + ': old -> new\\n');
      process.exit(0);
    }
  `, 'utf8');

  // Case 1: t1 fails both [3, 5] while card 5 is overtaken by t2.
  const events = [];
  const runner = createCardHookRunner({ timeoutMs: 2_000, maxRetries: 1, backoffMs: 40 });
  runner.run({
    hook: hookCommand(process.execPath, hook),
    taskId: 't1',
    role: 'writer',
    cards: [3, 5],
    onEvent: (report) => events.push({ taskId: 't1', ...report }),
  });
  await new Promise((r) => setTimeout(r, 30));
  runner.run({
    hook: hookCommand(process.execPath, hook),
    taskId: 't2',
    role: 'reviewer',
    cards: [5],
    onEvent: (report) => events.push({ taskId: 't2', ...report }),
  });
  await waitForCondition(() => events.filter((e) => e.taskId === 't1').length === 2, 5_000);
  await waitForCondition(() => events.some((e) => e.taskId === 't2'), 5_000);
  const t1Events = events.filter((e) => e.taskId === 't1');
  assert.deepEqual(t1Events[0].cards, [3]);
  assert.deepEqual(t1Events[0].lines, ['card 3: failed a']);
  assert.deepEqual(t1Events[0].failed, ['card 3: failed a']);
  assert.equal(t1Events[1].retryOutcome, 'given_up');
  assert.equal(t1Events[1].tries, 2);
  assert.deepEqual(t1Events[1].cards, [3]);
  assert.deepEqual(t1Events[1].lines, ['card 3: failed a']);
  assert.deepEqual(t1Events[1].failed, ['card 3: failed a']);

  const runDir = join(root, 'run');
  mkdirSync(runDir, { recursive: true });
  const at = new Date().toISOString();
  const records = t1Events.map((ev, index) => ({
    seq: index + 1, kind: 'card_hook', to: 'card_hook', at, ...ev,
  }));
  writeFileSync(join(runDir, 'manifest.json'), JSON.stringify({
    version: 'delegate-supervisor.v1', runDir, supervisorPid: process.pid,
    status: 'running', closed: false, seq: 2, maxConcurrency: 1, active: 1, tasks: {},
  }), 'utf8');
  writeFileSync(join(runDir, 'events.jsonl'), records.map((r) => JSON.stringify(r)).join('\n') + '\n', 'utf8');
  const output = runNode(WATCH, ['watch', '--run', runDir, '--cursor', join(root, 'cursor.json'), '--once', '--json'], isolatedEnv(root));
  const watched = output.split('\n').filter(Boolean).map((line) => JSON.parse(line));
  assert.equal(watched.length, 2);
  assert.equal(watched[0].cardHookLine, 'card 3: failed a');
  assert.equal(watched[1].cardHookLine, 'card 3: gave up after 2 tries (a)');

  // Case 2: only overtaken card 5 failed; sibling card 3 stays quiet with no retry.
  const events2 = [];
  runner.run({
    hook: hookCommand(process.execPath, hook),
    taskId: 't3',
    role: 'writer',
    cards: [3, 5],
    onEvent: (report) => events2.push({ taskId: 't3', ...report }),
  });
  await new Promise((r) => setTimeout(r, 30));
  runner.run({
    hook: hookCommand(process.execPath, hook),
    taskId: 't4',
    role: 'reviewer',
    cards: [5],
    onEvent: (report) => events2.push({ taskId: 't4', ...report }),
  });
  await waitForCondition(() => events2.some((e) => e.taskId === 't3'), 5_000);
  await new Promise((r) => setTimeout(r, 150));
  const t3Events = events2.filter((e) => e.taskId === 't3');
  assert.equal(t3Events.length, 1);
  assert.deepEqual(t3Events[0].cards, [3]);
  assert.deepEqual(t3Events[0].failed, []);
  assert.equal(t3Events[0].exitCode, 0);

  // Case 3: failed line names a card outside the batch -> first failure + final given_up.
  const events3 = [];
  runner.run({
    hook: hookCommand(process.execPath, hook),
    taskId: 't5',
    role: 'writer',
    cards: [5],
    onEvent: (report) => events3.push(report),
  });
  await waitForCondition(() => events3.length === 2, 5_000);
  assert.deepEqual(events3[0].cards, [5]);
  assert.deepEqual(events3[0].failed, []);
  assert.equal(events3[0].exitCode, 1);
  assert.equal(events3[1].retryOutcome, 'given_up');
  assert.equal(events3[1].tries, 1);
  assert.deepEqual(events3[1].cards, [5]);
});

test('task starts without waiting for a slow or failing hook and supervisor exits without waiting for pending retry', async (t) => {
  const root = fixture('delegate-card-hook-nonblock-');
  const env = { ...process.env, XDG_CONFIG_HOME: join(root, 'config') };
  const implementer = writeImplementer(root, 200);
  const hookLog = join(root, 'hook.log');
  const hookDone = join(root, 'hook-done.txt');
  const hook = join(root, 'slow-fail-hook.mjs');
  writeFileSync(hook, `
    import {appendFileSync, writeFileSync} from 'node:fs';
    appendFileSync(${JSON.stringify(hookLog)}, JSON.stringify({ pid: process.pid, at: Date.now() }) + '\\n');
    setTimeout(() => {
      writeFileSync(${JSON.stringify(hookDone)}, String(Date.now()), 'utf8');
      process.stdout.write('card 9: failed offline\\n');
      process.exit(1);
    }, 1200);
  `, 'utf8');
  const spec = writeTaskSpec(root, { cards: [9], role: 'writer', implementer });
  const runDir = join(root, 'run');
  const startMs = Date.now();
  const started = JSON.parse(runNode(SUPERVISOR, [
    'start', '--spec', spec, '--run-dir', runDir,
    '--card-hook', hookCommand(process.execPath, hook),
    '--close-when-idle', '--verify-sec', '5',
  ], env));
  assert.ok(started.supervisorPid > 0);
  t.after(() => {
    try {
      const lines = existsSync(hookLog) ? readFileSync(hookLog, 'utf8').trim().split('\n').filter(Boolean) : [];
      for (const line of lines) {
        const { pid } = JSON.parse(line);
        if (pid > 1) try { process.kill(pid, 'SIGKILL'); } catch {}
      }
    } catch {}
    try {
      execFileSync(process.execPath, [SUPERVISOR, 'close', '--run', runDir, '--wait'], {
        encoding: 'utf8', env, timeout: 10_000, stdio: ['ignore', 'pipe', 'pipe'],
      });
    } catch {}
  });

  await waitForCondition(() => readJournal(runDir).some((event) => event.to === 'completed'), 5_000);
  await waitForCondition(() => readJournal(runDir).some((event) => event.kind === 'run_completed'), 5_000);
  await waitForCondition(() => !processIsAlive(started.supervisorPid), 3_000);
  const elapsedMs = Date.now() - startMs;
  // Supervisor exited before the 1200ms slow hook even finished, and far before any 5s retry.
  assert.equal(existsSync(hookDone), false, 'supervisor must exit before the slow hook completes');
  assert.ok(elapsedMs < 1_800, `supervisor took ${elapsedMs}ms to exit with slow hook and pending retry`);
  const calls = readFileSync(hookLog, 'utf8').trim().split('\n').filter(Boolean);
  assert.equal(calls.length, 1);

  // Also prove a fast-failing hook leaves a pending retry that never delays supervisor exit.
  const root2 = fixture('delegate-card-hook-exit-retry-');
  const hookLog2 = join(root2, 'hook.log');
  const hook2 = join(root2, 'fast-fail-hook.mjs');
  writeFileSync(hook2, `
    import {appendFileSync} from 'node:fs';
    appendFileSync(${JSON.stringify(hookLog2)}, JSON.stringify({ at: Date.now() }) + '\\n');
    process.stdout.write('card 10: failed offline\\n');
    process.exit(1);
  `, 'utf8');
  const spec2 = writeTaskSpec(root2, { cards: [10], role: 'writer', implementer: writeImplementer(root2, 300) });
  const runDir2 = join(root2, 'run');
  const startMs2 = Date.now();
  const started2 = JSON.parse(runNode(SUPERVISOR, [
    'start', '--spec', spec2, '--run-dir', runDir2,
    '--card-hook', hookCommand(process.execPath, hook2),
    '--close-when-idle', '--verify-sec', '5',
  ], env));
  t.after(() => {
    try {
      execFileSync(process.execPath, [SUPERVISOR, 'close', '--run', runDir2, '--wait'], {
        encoding: 'utf8', env, timeout: 10_000, stdio: ['ignore', 'pipe', 'pipe'],
      });
    } catch {}
  });
  await waitForCondition(() => readJournal(runDir2).some((event) => event.kind === 'card_hook'), 5_000);
  await waitForCondition(() => readJournal(runDir2).some((event) => event.kind === 'run_completed'), 5_000);
  await waitForCondition(() => !processIsAlive(started2.supervisorPid), 3_000);
  const elapsedMs2 = Date.now() - startMs2;
  assert.ok(elapsedMs2 < 1_800, `supervisor took ${elapsedMs2}ms to exit with pending 5s retry`);
  assert.equal(readFileSync(hookLog2, 'utf8').trim().split('\n').filter(Boolean).length, 1);
});
