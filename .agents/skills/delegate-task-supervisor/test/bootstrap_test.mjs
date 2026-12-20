import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { chmodSync, copyFileSync, mkdtempSync, mkdirSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { delimiter, dirname, join, resolve } from 'node:path';
import test from 'node:test';
import { fileURLToPath } from 'node:url';

const HERE = dirname(fileURLToPath(import.meta.url));
const SKILL = resolve(HERE, '..');
const BOOTSTRAP = join(SKILL, 'scripts', 'bootstrap.mjs');

function runBootstrap(args, env = process.env, bootstrap = BOOTSTRAP) {
  return execFileSync(process.execPath, [bootstrap, ...args], {
    encoding: 'utf8',
    env,
  });
}

function tempDir(t, prefix) {
  const directory = mkdtempSync(join(tmpdir(), prefix));
  t.after(() => rmSync(directory, { recursive: true, force: true }));
  return directory;
}

test('bootstrap reports a validated source-development fallback with the sanad-setup hint', (t) => {
  const root = tempDir(t, 'delegate-bootstrap-path-');
  // Points out to a dir with no implementer CLIs. Prerequisite probes will
  // report missing, which is informational state, not a failure.
  const emptyDir = join(root, 'empty');
  mkdirSync(emptyDir, { recursive: true });
  const launcherDir = join(root, 'bin');
  mkdirSync(launcherDir, { recursive: true });
  const isWin = process.platform === 'win32';
  const fvmPath = join(launcherDir, isWin ? 'fvm.cmd' : 'fvm');
  writeFileSync(fvmPath, isWin ? '@echo off\r\n' : '#!/bin/sh\n', 'utf8');
  if (!isWin) chmodSync(fvmPath, 0o755);
  const env = { ...process.env, PATH: launcherDir, SANAD_DELEGATE_BOOTSTRAP_PATH: emptyDir };

  const state = JSON.parse(runBootstrap(['check', '--json'], env)).state;
  const sanad = state.implementers.sanad;

  assert.equal(sanad.installed, false);
  // The repo checkout itself is the validated source-development fallback.
  assert.equal(sanad.sourceFallback.entryFound, true);
  assert.equal(sanad.sourceFallback.launcher, 'fvm');
  assert.equal(sanad.sourceFallback.available, true);
  assert.equal(
    resolve(sanad.sourceFallback.entryPath),
    resolve(SKILL, '..', '..', '..', 'agent', 'bin', 'sanad_agent.dart'),
  );

  const text = runBootstrap(['check'], env);
  assert.match(text, /validated source-development fallback/);
  assert.match(text, /install the packaged CLI with sanad-setup only when a release binary is required/);
  assert.doesNotMatch(text, /install-sanad/);
});

test('bootstrap asks for fvm when the source entry exists but no launcher is on PATH', (t) => {
  const root = tempDir(t, 'delegate-bootstrap-nolauncher-');
  const emptyDir = join(root, 'empty');
  mkdirSync(emptyDir, { recursive: true });
  const env = { ...process.env, PATH: emptyDir, SANAD_DELEGATE_BOOTSTRAP_PATH: emptyDir };

  const state = JSON.parse(runBootstrap(['check', '--json'], env)).state;
  const sanad = state.implementers.sanad;
  assert.equal(sanad.sourceFallback.entryFound, true);
  assert.equal(sanad.sourceFallback.launcher, null);
  assert.equal(sanad.sourceFallback.available, false);

  const text = runBootstrap(['check'], env);
  assert.match(text, /source entry found but no fvm\/dart launcher on PATH — install fvm for the source workflow/);
  assert.doesNotMatch(text, /install with sanad-setup skill/);
  assert.doesNotMatch(text, /install-sanad/);
});

test('bootstrap points a missing source checkout at the sanad-setup skill', (t) => {
  const root = tempDir(t, 'delegate-bootstrap-nosource-');
  const scripts = join(root, '.agents', 'skills', 'delegate-task-supervisor', 'scripts');
  mkdirSync(scripts, { recursive: true });
  const fixtureBootstrap = join(scripts, 'bootstrap.mjs');
  copyFileSync(BOOTSTRAP, fixtureBootstrap);
  const emptyDir = join(root, 'empty');
  mkdirSync(emptyDir, { recursive: true });
  const env = { ...process.env, PATH: emptyDir, SANAD_DELEGATE_BOOTSTRAP_PATH: emptyDir };

  const state = JSON.parse(runBootstrap(['check', '--json'], env, fixtureBootstrap)).state;
  const sanad = state.implementers.sanad;
  assert.equal(sanad.installed, false);
  assert.equal(sanad.sourceFallback.entryFound, false);
  assert.equal(sanad.sourceFallback.available, false);

  const text = runBootstrap(['check'], env, fixtureBootstrap);
  assert.match(text, /sanad: missing \(install with sanad-setup skill\); skill=/);
  assert.doesNotMatch(text, /validated source-development fallback/);
  assert.doesNotMatch(text, /install fvm for the source workflow/);
  assert.doesNotMatch(text, /install-sanad/);
});

test('bootstrap reports an installed sanad CLI found on the scanned path', (t) => {
  const isolatedPath = tempDir(t, 'delegate-bootstrap-fake-');
  const isWin = process.platform === 'win32';
  const fakeName = isWin ? 'sanad.cmd' : 'sanad';
  const fakePath = join(isolatedPath, fakeName);
  if (isWin) {
    writeFileSync(fakePath, '@echo off\r\necho 1.2.3-test\r\n', 'utf8');
  } else {
    writeFileSync(fakePath, '#!/bin/sh\necho 1.2.3-test\n', 'utf8');
    chmodSync(fakePath, 0o755);
  }
  const env = { ...process.env, SANAD_DELEGATE_BOOTSTRAP_PATH: isolatedPath };

  const state = JSON.parse(runBootstrap(['check', '--json'], env)).state;
  const sanad = state.implementers.sanad;
  assert.equal(sanad.installed, true);
  assert.equal(sanad.version, '1.2.3-test');
  // The source fallback remains reported but an installed CLI is preferred.
  assert.equal(typeof sanad.sourceFallback.available, 'boolean');
  assert.equal(typeof sanad.sourceFallback.entryFound, 'boolean');
});

test('bootstrap reports the optional Claude Code lane without making it a prerequisite', (t) => {
  const isolatedPath = tempDir(t, 'delegate-bootstrap-claude-');
  const isWin = process.platform === 'win32';
  const fakePath = join(isolatedPath, isWin ? 'claude.cmd' : 'claude');
  // Both probes read the same output: the version probe takes the first line,
  // the auth probe looks for Claude Code's `loggedIn` field.
  if (isWin) {
    writeFileSync(fakePath, '@echo off\r\necho 9.9.9-test\r\necho {"loggedIn": true}\r\n', 'utf8');
  } else {
    writeFileSync(fakePath, '#!/bin/sh\necho 9.9.9-test\necho \'{"loggedIn": true}\'\n', 'utf8');
    chmodSync(fakePath, 0o755);
  }
  const env = { ...process.env, SANAD_DELEGATE_BOOTSTRAP_PATH: isolatedPath };

  const state = JSON.parse(runBootstrap(['check', '--json'], env)).state;
  const claude = state.implementers.claude;
  assert.equal(claude.installed, true);
  assert.equal(claude.version, '9.9.9-test');
  assert.equal(claude.authenticated, true);
  assert.equal(typeof claude.skillInstalled, 'boolean');

  // Its delegate skill belongs to the lane, not to the machine prerequisites: a
  // coordinator that never delegates to Claude must not be told it is unready.
  assert.equal(state.skills['claude-delegate'], undefined);
  assert.match(runBootstrap(['check'], env), /^claude: .*skill=/m);
});