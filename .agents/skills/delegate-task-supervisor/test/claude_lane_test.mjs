// The Claude lane's second round and its optional sandbox additions (card 825).
//
// The real relay and the real CLI are third party and never run here. A fake
// relay publishes the artifacts the supervisor reads (`result.json`, `brief.txt`,
// `final.txt`), and a fake `claude` binary records the settings it was started
// with. The worker's owners run in process, so every refusal can be compared
// with the exact run record before and after it.

import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import {
  chmodSync, existsSync, mkdirSync, mkdtempSync, readFileSync, realpathSync, renameSync, rmSync, symlinkSync, writeFileSync,
} from 'node:fs';
import { homedir, tmpdir } from 'node:os';
import { delimiter, dirname, join, resolve } from 'node:path';
import test from 'node:test';
import { fileURLToPath, pathToFileURL } from 'node:url';

import { runPaths } from '../scripts/supervisor-core.mjs';
import { validateSpec } from '../scripts/supervisor-spec.mjs';
import { createWorkerContext } from '../scripts/supervisor-worker/context.mjs';
import { createLauncher } from '../scripts/supervisor-worker/launcher.mjs';
import { createRequestHandler } from '../scripts/supervisor-worker/requests.mjs';
import { createSessionSupport } from '../scripts/supervisor-worker/session.mjs';

process.env.XDG_CONFIG_HOME = mkdtempSync(join(tmpdir(), 'delegate-claude-lane-config-'));

const ROOTS_FILE = join(process.env.XDG_CONFIG_HOME, 'delegate-task-supervisor', 'claude-sandbox.json');
mkdirSync(dirname(ROOTS_FILE));
const allowRoots = (...writeRoots) => writeFileSync(ROOTS_FILE, JSON.stringify({ writeRoots }));

const SCRIPTS = resolve(dirname(fileURLToPath(import.meta.url)), '..', 'scripts');
const SUPERVISOR = join(SCRIPTS, 'supervisor.mjs');

// The first word of the brief selects the outcome; a fresh session gets a new id.
const RELAY = `
import { appendFileSync, readFileSync, writeFileSync } from 'node:fs';
import { spawnSync } from 'node:child_process';
import { join } from 'node:path';
const args = process.argv.slice(2);
const value = (flag) => (args.includes(flag) ? args[args.indexOf(flag) + 1] : null);
const out = value('--out-dir');
const brief = readFileSync(value('--brief'), 'utf8');
appendFileSync(process.env.LANE_LOG, JSON.stringify({ args, brief, cwd: process.cwd() }) + '\\n');
const runs = readFileSync(process.env.LANE_LOG, 'utf8').trim().split('\\n').length;
writeFileSync(join(out, 'brief.txt'), brief);
writeFileSync(join(out, 'final.txt'), 'final of: ' + brief);
if (process.env.LANE_PROFILE) {
  const profile = join(out, 'profile.json');
  writeFileSync(profile, process.env.LANE_PROFILE);
  const child = spawnSync('claude', ['-p', '--settings', profile], { input: 'the prompt', encoding: 'utf8' });
  if (child.status !== 0) { process.stderr.write(String(child.stderr || child.error)); process.exit(9); }
}
if (brief.startsWith('hang')) setInterval(() => {}, 1000);
else {
  const failed = brief.startsWith('fail');
  if (!brief.startsWith('die')) {
    writeFileSync(join(out, 'result.json'), JSON.stringify({
      status: failed ? 'failed' : 'completed',
      model: 'full-model-id',
      ...(brief.startsWith('nameless') ? {} : { sessionId: value('--session') ?? 'session-' + runs }),
    }));
  }
  process.exit(failed || brief.startsWith('die') ? 1 : 0);
}
`;

function fixture() {
  const root = realpathSync(mkdtempSync(join(tmpdir(), 'delegate-claude-lane-')));
  writeFileSync(join(root, 'relay.mjs'), RELAY);
  process.env.LANE_LOG = join(root, 'relay.log');
  return { root, runDir: join(root, 'run') };
}

function brief(root, name, text) {
  const path = join(root, name);
  writeFileSync(path, text);
  return path;
}

function specTask(root, id = 'write', { text = 'first', args = [], workspace = join(root, `tree-${id}`), ...extra } = {}) {
  const out = join(root, `out-${id}`);
  mkdirSync(workspace, { recursive: true });
  mkdirSync(out, { recursive: true });
  return {
    id,
    implementer: 'claude',
    workspace,
    command: process.execPath,
    args: [join(root, 'relay.mjs'), '--brief', brief(root, `${id}.md`, text), '--cd', workspace, '--out-dir', out, ...args],
    ...extra,
  };
}

// A failed assertion must not leave a hanging relay behind this file.
const workers = [];
test.afterEach(() => {
  for (const ctx of workers.splice(0)) for (const child of ctx.children.values()) child.kill('SIGKILL');
});

function worker(runDir, items, options = {}) {
  mkdirSync(runPaths(runDir).requests, { recursive: true });
  if (items) {
    writeFileSync(runPaths(runDir).tasks, JSON.stringify({ tasks: validateSpec({ tasks: items }) }));
    writeFileSync(runPaths(runDir).manifest, JSON.stringify({ version: 'delegate-supervisor.v1', seq: 0, tasks: {} }));
  }
  const ctx = createWorkerContext({ run: runDir, 'max-concurrency': '2', ...options });
  Object.assign(ctx, createSessionSupport(ctx), createLauncher(ctx), createRequestHandler(ctx));
  ctx.observeTimeline = () => {};
  ctx.checkRunCompletion = () => {};
  ctx.isFollowing = () => false;
  workers.push(ctx);
  return ctx;
}

async function until(check, timeoutMs = 10_000) {
  const deadline = Date.now() + timeoutMs;
  while (!check()) {
    if (Date.now() > deadline) throw new Error(`condition not met: ${check}`);
    await new Promise((done) => setTimeout(done, 20));
  }
}

let requests = 0;
async function send(ctx, payload) {
  requests += 1;
  const file = join(ctx.paths.requests, `r${requests}`);
  writeFileSync(`${file}.req.json`, JSON.stringify(payload));
  ctx.processPendingRequests();
  await until(() => existsSync(`${file}.ack.json`));
  return JSON.parse(readFileSync(`${file}.ack.json`, 'utf8'));
}

const settled = (ctx, id, status, attempt = 1) => until(() => {
  const state = ctx.manifest.tasks[id];
  return state.status === status && state.attempt === attempt;
});
const relayRuns = () => readFileSync(process.env.LANE_LOG, 'utf8').trim().split('\n').map((line) => JSON.parse(line));
const flag = (args, name) => (args.includes(name) ? args[args.indexOf(name) + 1] : null);

// A refusal must leave the run record, the task list, and the journal alone.
async function refused(ctx, payload, pattern) {
  const record = () => [ctx.paths.manifest, ctx.paths.tasks, ctx.paths.journal].map((path) => readFileSync(path, 'utf8'));
  const before = record();
  const ack = await send(ctx, payload);
  assert.equal(ack.ok, false);
  assert.match(ack.error, pattern);
  assert.deepEqual(record(), before);
}

test('continue resumes the finished attempt session and keeps the earlier artifacts', async () => {
  const { root, runDir } = fixture();
  const ctx = worker(runDir, [specTask(root, 'write', { args: ['--resume-last', '--model', 'one'] })]);
  ctx.launchAvailable();
  await settled(ctx, 'write', 'completed');

  const next = brief(root, 'delta.md', 'second');
  const ack = await send(ctx, { type: 'continue', taskId: 'write', briefPath: next, model: 'two' });
  assert.equal(ack.ok, true, ack.error);
  assert.equal(ack.attempt, 2);
  await settled(ctx, 'write', 'completed', 2);

  const [, second] = relayRuns();
  assert.equal(second.brief, 'second');
  assert.equal(flag(second.args, '--session'), 'session-1');
  assert.equal(flag(second.args, '--model'), 'two');
  assert.equal(second.args.includes('--resume-last'), false);
  assert.equal(second.args.filter((arg) => arg === '--brief').length, 1);
  assert.equal(second.cwd, join(root, 'tree-write'));

  const old = join(runDir, 'attempts', 'write', 'attempt-1');
  assert.equal(JSON.parse(readFileSync(join(old, 'result.json'), 'utf8')).sessionId, 'session-1');
  assert.equal(readFileSync(join(old, 'brief.txt'), 'utf8'), 'first');
  assert.equal(readFileSync(join(old, 'final.txt'), 'utf8'), 'final of: first');
  assert.equal(readFileSync(join(root, 'out-write', 'final.txt'), 'utf8'), 'final of: second');
  assert.deepEqual(ctx.manifest.tasks.write.attempts.map((entry) => entry.sessionId), ['session-1', 'session-1']);
  // A model alias against the full id a result reports is not a route switch.
  assert.equal(ctx.manifest.tasks.write.routeChange, undefined);

  // --new-session drops the pin instead of carrying it into a fresh round.
  await send(ctx, { type: 'continue', taskId: 'write', briefPath: next, newSession: true });
  await settled(ctx, 'write', 'completed', 3);
  assert.equal(flag(relayRuns()[2].args, '--session'), null);
});

test('every round starts the relay in the canonical workspace, whatever the spec called it', async () => {
  const { root, runDir } = fixture();
  const tree = join(root, 'tree');
  const alias = join(root, 'alias');
  mkdirSync(tree);
  symlinkSync(tree, alias);
  const equals = specTask(root, 'equals', { workspace: alias });
  equals.args.splice(equals.args.indexOf('--cd'), 2, `--cd=${alias}`);
  const ctx = worker(runDir, [specTask(root, 'write', { workspace: alias, args: ['--session', 'given:1'] }), equals]);
  ctx.launchAvailable();
  await settled(ctx, 'write', 'completed');
  await settled(ctx, 'equals', 'completed');

  rmSync(alias);
  mkdirSync(join(root, 'other'));
  symlinkSync(join(root, 'other'), alias);
  const ack = await send(ctx, { type: 'continue', taskId: 'write', briefPath: brief(root, 'delta.md', 'second') });
  assert.equal(ack.ok, true, ack.error);
  await settled(ctx, 'write', 'completed', 2);
  const runs = relayRuns();
  const entered = runs.map(({ args }) => flag(args, '--cd') ?? args.find((arg) => arg.startsWith('--cd=')));
  assert.deepEqual(entered.sort(), [`--cd=${tree}`, tree, tree].sort());
  assert.equal(flag(runs.at(-1).args, '--session'), 'given:1');
});

test('continue refuses a session it cannot prove and leaves the run untouched', async () => {
  const { root, runDir } = fixture();
  const ctx = worker(runDir, [
    specTask(root, 'nameless', { text: 'nameless' }), specTask(root, 'dead', { text: 'die' }), specTask(root, 'other'),
  ], { 'max-concurrency': '3' });
  ctx.launchAvailable();
  await settled(ctx, 'nameless', 'completed');
  await settled(ctx, 'dead', 'failed');
  await settled(ctx, 'other', 'completed');
  const briefPath = brief(root, 'delta.md', 'second');
  for (const taskId of ['nameless', 'dead']) {
    await refused(ctx, { type: 'continue', taskId, briefPath }, /no session id .*--new-session/);
  }
  // An attempt that never ran owns no result, whatever an earlier run left there.
  const idle = worker(join(root, 'run-idle'), [specTask(root, 'idle', { args: ['--session', 'given'] })]);
  brief(join(root, 'out-idle'), 'result.json', JSON.stringify({ status: 'completed', sessionId: 'stale' }));
  await send(idle, { type: 'cancel', taskIds: ['idle'] });
  await refused(idle, { type: 'continue', taskId: 'idle', briefPath }, /no session id/);
  // A result replaced after the attempt ended names somebody else's session.
  writeFileSync(join(root, 'out-other', 'result.json'), JSON.stringify({ status: 'completed', sessionId: 'foreign' }));
  await refused(ctx, { type: 'continue', taskId: 'other', briefPath }, /names session foreign/);
  await refused(ctx, { type: 'continue', taskId: 'other', briefPath, provider: 'x' }, /--provider/);
});

test('continue refuses a missing or changed worktree', async () => {
  const { root, runDir } = fixture();
  const ctx = worker(runDir, [specTask(root)]);
  ctx.launchAvailable();
  await settled(ctx, 'write', 'completed');
  const request = { type: 'continue', taskId: 'write', briefPath: brief(root, 'delta.md', 'second') };
  const tree = join(root, 'tree-write');

  renameSync(tree, join(root, 'moved'));
  await refused(ctx, request, /worktree .* is missing/);
  mkdirSync(tree);
  await refused(ctx, request, /worktree .* changed/);
  rmSync(tree, { recursive: true });
  symlinkSync(join(root, 'moved'), tree);
  await refused(ctx, request, /worktree .* changed/);

  rmSync(tree);
  renameSync(join(root, 'moved'), tree);
  // A record written before the worktree identity existed still continues.
  delete ctx.manifest.tasks.write.worktreeId;
  const ack = await send(ctx, request);
  assert.equal(ack.ok, true, ack.error);
  await settled(ctx, 'write', 'completed', 2);
});

test('one worktree never holds two attempts, and a queued second round keeps its session', async () => {
  const { root, runDir } = fixture();
  const shared = join(root, 'tree-shared');
  const ctx = worker(runDir, [
    specTask(root, 'write', { workspace: shared }),
    specTask(root, 'peer', { workspace: shared, text: 'hang' }),
  ], { 'max-concurrency': '1' });
  ctx.launchAvailable();
  await settled(ctx, 'write', 'completed');
  await settled(ctx, 'peer', 'running');
  const request = { type: 'continue', taskId: 'write', briefPath: brief(root, 'delta.md', 'second') };
  await refused(ctx, { ...request, taskId: 'peer' }, /is running; continue needs a finished task/);
  await refused(ctx, request, /worktree .* in use by task peer/);
  await send(ctx, { type: 'cancel', taskIds: ['peer'] });
  await settled(ctx, 'peer', 'cancelled');

  // No seat is free, so the round waits. A crash here must leave a record that
  // already names the attempt, its brief, and the session to resume.
  ctx.maxConcurrency = 0;
  assert.equal((await send(ctx, request)).status, 'queued');
  const task = JSON.parse(readFileSync(ctx.paths.tasks, 'utf8')).tasks.find((entry) => entry.id === 'write');
  const state = JSON.parse(readFileSync(ctx.paths.manifest, 'utf8')).tasks.write;
  assert.equal(flag(task.effectiveArgs, '--session'), 'session-1');
  assert.equal(flag(task.effectiveArgs, '--brief'), request.briefPath);
  assert.deepEqual([state.status, state.attempt, state.pinnedSessionId], ['queued', 2, 'session-1']);
  assert.equal(state.attempts[0].sessionId, 'session-1');
  await refused(ctx, request, /is queued; continue needs a finished task/);

  // A new supervisor takes the queued round over and launches the same session.
  writeFileSync(ctx.paths.manifest, JSON.stringify({ ...ctx.manifest, handover: { fromPid: 1 } }));
  const next = worker(runDir, null, { 'take-over': true });
  next.launchAvailable();
  await settled(next, 'write', 'completed', 2);
  assert.equal(flag(relayRuns().at(-1).args, '--session'), 'session-1');

  // A round cancelled before it ran has no result of its own, only its pin.
  next.maxConcurrency = 0;
  await send(next, request);
  await send(next, { type: 'cancel', taskIds: ['write'] });
  await refused(next, request, /no session id .*--new-session/);
});

test('a worktree swapped while the round waits is not entered', async () => {
  const { root, runDir } = fixture();
  const ctx = worker(runDir, [specTask(root)]);
  ctx.launchAvailable();
  await settled(ctx, 'write', 'completed');
  ctx.maxConcurrency = 0;
  await send(ctx, { type: 'continue', taskId: 'write', briefPath: brief(root, 'delta.md', 'second') });
  renameSync(join(root, 'tree-write'), join(root, 'moved'));
  mkdirSync(join(root, 'tree-write'));
  ctx.maxConcurrency = 1;
  ctx.launchAvailable();
  await settled(ctx, 'write', 'failed', 2);
  assert.match(ctx.manifest.tasks.write.error, /worktree .* changed/);
  assert.equal(relayRuns().length, 1);
});

test('retry runs a failed attempt again with the same brief in a fresh session', async () => {
  const { root, runDir } = fixture();
  const ctx = worker(runDir, [specTask(root, 'write', { text: 'fail', args: ['--session', 'given'] })]);
  ctx.launchAvailable();
  await settled(ctx, 'write', 'failed');
  const ack = await send(ctx, { type: 'retry', taskId: 'write' });
  assert.equal(ack.ok, true, ack.error);
  await settled(ctx, 'write', 'failed', 2);
  const [first, second] = relayRuns();
  assert.equal(flag(first.args, '--session'), 'given');
  assert.equal(flag(second.args, '--session'), null);
  assert.equal(second.brief, first.brief);

  await send(ctx, { type: 'continue', taskId: 'write', briefPath: brief(root, 'delta.md', 'fine') });
  await settled(ctx, 'write', 'completed', 3);
  await refused(ctx, { type: 'retry', taskId: 'write' }, /is completed; retry needs a failed/);
});

const cli = (...args) => spawnSync(process.execPath, [SUPERVISOR, ...args], { encoding: 'utf8' });

test('steer names why a claude task cannot take a message, in the command and in the worker', async () => {
  const { root, runDir } = fixture();
  const ctx = worker(runDir, [specTask(root, 'live', { text: 'hang' })]);
  ctx.launchAvailable();
  await settled(ctx, 'live', 'running');
  const expected = /claude task.*takes no input.*continue/;
  await refused(ctx, { type: 'steer', taskId: 'live', message: 'hello' }, expected);
  const steer = cli('steer', '--run', runDir, '--task', 'live', '--message', 'hello');
  assert.notEqual(steer.status, 0);
  assert.match(steer.stderr, expected);
  assert.match(cli('retry', '--run', runDir, '--task', 'live').stderr, /is running; retry needs a failed claude attempt/);
});

test('the retry and continue commands drive a claude task in a live run', async () => {
  const { root, runDir } = fixture();
  const tasks = () => JSON.parse(readFileSync(runPaths(runDir).manifest, 'utf8')).tasks;
  const spec = brief(root, 'spec.json', JSON.stringify({
    tasks: [specTask(root, 'write', { text: 'fail' })],
  }));
  const started = cli('start', '--spec', spec, '--run-dir', runDir);
  assert.equal(started.status, 0, started.stderr);
  try {
    await until(() => tasks().write.status === 'failed');
    const retried = cli('retry', '--run', runDir, '--task', 'write', '--json');
    assert.equal(retried.status, 0, retried.stderr);
    assert.equal(JSON.parse(retried.stdout).attempt, 2);
    await until(() => tasks().write.status === 'failed' && tasks().write.attempt === 2);
    const next = cli('continue', '--run', runDir, '--task', 'write', '--brief-file', brief(root, 'delta.md', 'done'));
    assert.equal(next.status, 0, next.stderr);
    await until(() => tasks().write.status === 'completed' && tasks().write.attempt === 3);
  } finally {
    cli('close', '--run', runDir, '--abort-queued', '--wait');
  }
});

// Validation exits the process on the first violation, so it runs in a child.
function specError(task, env = {}, runDir = null) {
  const script = `const { validateSpec } = await import(${JSON.stringify(pathToFileURL(join(SCRIPTS, 'supervisor-spec.mjs')).href)});
    validateSpec({ tasks: [JSON.parse(process.env.LANE_TASK)] }, null, { runDir: ${JSON.stringify(runDir)} });`;
  const result = spawnSync(process.execPath, ['--input-type=module', '-e', script], {
    encoding: 'utf8', env: { ...process.env, ...env, LANE_TASK: JSON.stringify(task) },
  });
  return result.status === 0 ? null : result.stderr;
}

test('sandboxWrite is accepted only inside a root the machine owner listed', () => {
  const { root } = fixture();
  const home = join(root, 'home');
  const listed = join(root, 'listed');
  const cache = join(listed, 'cache');
  for (const path of [cache, join(root, 'listed-not'), home]) mkdirSync(path, { recursive: true });
  symlinkSync(home, join(listed, 'escape'));
  symlinkSync(listed, join(root, 'alias'));
  const file = brief(listed, 'file.txt', 'x');
  const task = specTask(root);
  // A CI host has no real claude CLI.
  const bin = join(root, 'bin');
  mkdirSync(bin);
  chmodSync(brief(bin, 'claude', '#!/bin/sh\nexit 0\n'), 0o755);
  const error = (fields) => specError({ ...task, ...fields }, { HOME: home, PATH: bin }) ?? 'accepted';

  rmSync(ROOTS_FILE, { force: true });
  assert.match(error({ sandboxWrite: [cache] }), /claude-sandbox\.json/);
  assert.equal(error({ sandboxLoopback: true }), 'accepted');
  for (const text of ['{', '{}', '{"writeRoots":["relative"]}']) {
    writeFileSync(ROOTS_FILE, text);
    assert.match(error({ sandboxWrite: [cache] }), /claude-sandbox\.json/, text);
  }
  for (const open of ['/', home, homedir()]) {
    allowRoots(open, listed);
    assert.match(error({ sandboxWrite: [cache] }), /claude-sandbox\.json.*home directory/, open);
  }

  allowRoots(join(root, 'alias'), join(root, 'out-write'), SCRIPTS);
  for (const path of [listed, cache, join(root, 'alias', 'cache')]) {
    assert.equal(error({ sandboxWrite: [path] }), 'accepted', path);
  }
  for (const [value, pattern] of [
    ['cache', /must be an array/],
    [['cache'], /must be absolute/],
    [[join(listed, 'absent')], /existing directory/],
    [[file], /existing directory/],
    [[root], /claude-sandbox\.json/],
    [[join(root, 'listed-not')], /claude-sandbox\.json/],
    [[join(listed, 'escape')], /claude-sandbox\.json/],
    // The relay's settings and the supervisor's own code stay out of reach.
    [[join(root, 'out-write')], /must not overlap/],
    [[SCRIPTS], /must not overlap/],
    [[join(SCRIPTS, 'supervisor-worker')], /must not overlap/],
  ]) assert.match(error({ sandboxWrite: value }), pattern, JSON.stringify(value));
  // An out-dir the relay has yet to create, spelled through a link.
  const later = [...task.args];
  later[later.indexOf('--out-dir') + 1] = join(root, 'alias', 'later', 'out');
  assert.match(error({ sandboxWrite: [listed], args: later }), /must not overlap/);
  assert.match(error({ sandboxLoopback: 'yes' }), /sandboxLoopback must be a boolean/);
  assert.match(error({ sandboxWrite: [cache], args: [...task.args, '--read-only'] }), /--read-only/);
  assert.match(error({ implementer: 'agy', sandboxLoopback: true }), /only valid for claude/);
});

test('sandbox additions refuse any launch input inside the writable worktree', () => {
  const { root, runDir } = fixture();
  const bin = join(root, 'bin');
  mkdirSync(bin);
  chmodSync(brief(bin, 'claude', '#!/bin/sh\nexit 0\n'), 0o755);
  const env = { PATH: bin };
  const base = specTask(root, 'write', { sandboxLoopback: true });
  const inside = (name) => join(base.workspace, name);
  const withFlag = (flag, path) => ({ ...base, args: base.args.map((arg, i) => base.args[i - 1] === flag ? path : arg) });
  const script = brief(base.workspace, 'local-relay.mjs', '');
  const cli = brief(base.workspace, 'local-claude', '#!/bin/sh\nexit 0\n');
  chmodSync(cli, 0o755);
  const aliasBin = join(root, 'alias-bin');
  mkdirSync(aliasBin);
  symlinkSync(cli, join(aliasBin, 'claude'));
  for (const [label, task, expected, context = env, run = runDir] of [
    ['run folder', base, inside('run'), env, inside('run')],
    ['out-dir', withFlag('--out-dir', inside('out')), inside('out')],
    ['brief', withFlag('--brief', brief(base.workspace, 'brief.md', 'brief')), inside('brief.md')],
    ['allow list', base, inside('delegate-task-supervisor/claude-sandbox.json'), { ...env, XDG_CONFIG_HOME: base.workspace }],
    ['supervisor scripts', withFlag('--cd', SCRIPTS), SCRIPTS],
    ['relay script', { ...base, args: [script, ...base.args.slice(1)] }, script],
    ['CLI target', base, cli, { PATH: aliasBin }],
  ]) {
    const error = specError(label === 'supervisor scripts' ? { ...task, workspace: SCRIPTS } : task, context, run);
    assert.match(error ?? '', /must not overlap/, label);
    assert.ok(error.includes(expected), `${label}: ${error}`);
  }
});

test('a claude sandbox gains only the declared paths, and nothing changes without them', async () => {
  const { root, runDir } = fixture();
  const bin = join(root, 'bin');
  const cache = join(root, 'cache');
  mkdirSync(bin);
  mkdirSync(cache);
  allowRoots(root);
  const seen = join(root, 'seen.json');
  const fake = brief(root, 'claude.mjs', `import { readFileSync, writeFileSync } from 'node:fs';
    const args = process.argv.slice(2);
    const at = args.findIndex((arg) => arg.startsWith('--settings'));
    writeFileSync(${JSON.stringify(seen)}, JSON.stringify({
      args,
      path: process.env.PATH,
      stdin: readFileSync(0, 'utf8'),
      settings: JSON.parse(readFileSync(args[at].split('=')[1] ?? args[at + 1], 'utf8')),
    }));`);
  chmodSync(brief(bin, 'claude', `#!/bin/sh\nexec '${process.execPath}' '${fake}' "$@"\n`), 0o755);
  const profile = {
    permissions: { deny: ['Bash(git commit *)', 'Bash(git push *)', 'Bash(claude *)'] },
    sandbox: { enabled: true, failIfUnavailable: true, allowUnsandboxedCommands: false, filesystem: { allowWrite: ['/kept'] }, network: { allowedDomains: [] } },
  };
  const path = process.env.PATH;
  process.env.PATH = `${bin}${delimiter}${path}`;
  process.env.LANE_PROFILE = JSON.stringify(profile);
  const observed = () => JSON.parse(readFileSync(seen, 'utf8'));
  try {
    const ctx = worker(runDir, [
      specTask(root, 'plain'),
      specTask(root, 'wide', { sandboxWrite: [cache], sandboxLoopback: true, startAfter: 'plain' }),
    ]);
    ctx.launchAvailable();
    await settled(ctx, 'plain', 'completed');
    assert.deepEqual(observed().settings, profile);
    assert.equal(observed().path, process.env.PATH);

    brief(root, 'REPORT.md', 'READY\n');
    ctx.launchAvailable();
    await settled(ctx, 'wide', 'completed');
    const wide = observed();
    assert.deepEqual(wide.settings, {
      ...profile,
      sandbox: {
        ...profile.sandbox,
        filesystem: { allowWrite: ['/kept', cache] },
        network: { allowedDomains: [], allowLocalBinding: true },
      },
    });
    // It starts from the supervisor's copy; the relay's file stays as written.
    const effective = join(runDir, 'claude-shim', 'wide', 'settings.json');
    assert.deepEqual(wide.args, ['-p', '--settings', effective]);
    assert.deepEqual(JSON.parse(readFileSync(join(root, 'out-wide', 'profile.json'), 'utf8')), profile);
    // The real CLI is reached with its own arguments, stdin, and a clean PATH.
    assert.equal(wide.stdin, 'the prompt');
    assert.equal(wide.path, process.env.PATH);

    // The second round keeps the declared sandbox.
    await send(ctx, { type: 'continue', taskId: 'wide', briefPath: brief(root, 'delta.md', 'second') });
    await settled(ctx, 'wide', 'completed', 2);
    assert.deepEqual(observed().settings, wide.settings);
    const archived = join(runDir, 'attempts', 'wide', 'attempt-1', 'settings.json');
    assert.deepEqual(JSON.parse(readFileSync(archived, 'utf8')), wide.settings);

    // Without the relay's strict baseline the real CLI never starts.
    const shim = (...args) => spawnSync(join(runDir, 'claude-shim', 'wide', 'claude'), args, { encoding: 'utf8' });
    const changed = (change) => {
      const copy = structuredClone(profile);
      change(copy);
      return brief(root, 'changed.json', JSON.stringify(copy));
    };
    const refuses = (...args) => {
      rmSync(seen, { force: true });
      const refusal = shim(...args);
      assert.equal(refusal.status, 2);
      assert.match(refusal.stderr, /cannot apply/);
      assert.equal(existsSync(seen), false);
    };
    refuses('-p');
    refuses('-p', '--settings', join(root, 'absent.json'));
    for (const change of [
      (copy) => { delete copy.sandbox; },
      (copy) => { copy.sandbox.enabled = false; },
      (copy) => { delete copy.sandbox.failIfUnavailable; },
      (copy) => { copy.sandbox.allowUnsandboxedCommands = true; },
      (copy) => { delete copy.permissions; },
      ...profile.permissions.deny.map((_, index) => (copy) => { copy.permissions.deny.splice(index, 1); }),
    ]) refuses('-p', '--settings', changed(change));
    assert.equal(shim('-p', `--settings=${changed(() => {})}`).status, 0);
    assert.deepEqual(observed().args, ['-p', `--settings=${effective}`]);

    // The run folder holds the settings and the shim, so no task may write it.
    const inside = worker(join(root, 'run-inside'), [
      specTask(root, 'inside', { sandboxWrite: [join(root, 'run-inside')] }),
    ]);
    inside.launchAvailable();
    await settled(inside, 'inside', 'failed');
    assert.match(inside.manifest.tasks.inside.error, /must not overlap/);

    rmSync(cache, { recursive: true });
    await send(ctx, { type: 'continue', taskId: 'wide', briefPath: brief(root, 'third.md', 'third') });
    await settled(ctx, 'wide', 'failed', 3);
    assert.match(ctx.manifest.tasks.wide.error, /sandboxWrite/);
  } finally {
    process.env.PATH = path;
    delete process.env.LANE_PROFILE;
  }
});
