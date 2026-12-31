// The Claude lane: what the supervisor owns around the `claude-delegate` relay.
//
// The relay owns the brief, the permissions, and the result. Two things are
// decided here and nowhere else:
//
// 1. A further attempt of a finished task: which conversation it may resume, and
//    whether the worktree is still the one that conversation worked in.
// 2. The optional sandbox additions of a task (`sandboxWrite`,
//    `sandboxLoopback`). The relay offers no flag for them, so a launch that
//    declares them puts a `claude` shim first on PATH; it adds them to the
//    settings the relay wrote and then becomes the real CLI. A task without
//    these fields is launched exactly as before.

import { chmodSync, existsSync, mkdirSync, readFileSync, realpathSync, statSync, writeFileSync } from 'node:fs';
import { homedir, userInfo } from 'node:os';
import { delimiter, dirname, isAbsolute, join, relative, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

import { sessionPin, stripSessionArguments } from './supervisor-core.mjs';
import { TERMINAL_STATUSES } from './supervisor-events.mjs';
import { groupHasLiveMembers } from './supervisor-worker/child-process.mjs';

const SANDBOX_SCRIPT = join(dirname(fileURLToPath(import.meta.url)), 'claude-sandbox.mjs');

// `retry` repeats an attempt that ended without doing its job. A finished or a
// deliberately cancelled one is the `continue` path.
export const CLAUDE_RETRYABLE_STATUSES = new Set(['failed', 'timeout', 'interrupted', 'incomplete']);

export function claudeRetryRefusal(id, status) {
  return `task ${id} is ${status}; retry needs a failed claude attempt (use continue for a finished one)`;
}

export function claudeSteerRefusal(id) {
  return `task ${id} is a claude task: its print session takes no input while it runs; wait for it to finish and use continue`;
}

// ---------------------------------------------------------------------------
// A further attempt
// ---------------------------------------------------------------------------

// The files the relay writes beside `result.json` and `events.jsonl`. Every
// attempt shares one out-dir, so they are archived with the attempt.
const RELAY_FILES = ['brief.txt', 'final.txt', 'stderr.txt', 'profile.json'];

export function claudeAttemptFiles(state) {
  return state.resultPath ? RELAY_FILES.map((name) => join(dirname(state.resultPath), name)) : [];
}

// The directory itself, not its path: a worktree removed and created again under
// the same name is another tree, and the session's memory of it is wrong.
function worktreeProblem(workspace, recordedId) {
  let info;
  try {
    info = statSync(workspace);
    if (!info.isDirectory()) throw new Error('not a directory');
  } catch {
    return { error: `worktree ${workspace} is missing` };
  }
  const id = `${info.dev}:${info.ino}`;
  // A run recorded before this field existed can only prove the path.
  if (realpathSync(workspace) !== workspace || (recordedId && recordedId !== id)) {
    return { error: `worktree ${workspace} changed since the task last ran in it; its session must not continue there` };
  }
  return { id };
}

// The session comes from the finished attempt's own result, never from the
// workspace registry, which remembers whichever task ran there last.
function finishedSession(task, state) {
  let sessionId = null;
  if (!state.startedAt || state.cause === 'spawn_failed') {
    // An attempt that never ran left its session as it was, so its pin still
    // holds; a result on its path belongs to somebody else.
    sessionId = sessionPin(task.args).id;
  } else {
    try {
      const written = statSync(state.resultPath).mtimeMs >= Date.parse(state.startedAt);
      if (written) sessionId = JSON.parse(readFileSync(state.resultPath, 'utf8'))?.sessionId ?? null;
    } catch {
      // A missing or malformed result proves no session.
    }
  }
  if (typeof sessionId !== 'string' || !/^[A-Za-z0-9][\w.-]*$/.test(sessionId)) {
    return { error: `the last attempt recorded no session id in ${state.resultPath}; use --new-session or retry` };
  }
  if (state.sessionId && state.sessionId !== sessionId) {
    return { error: `${state.resultPath} names session ${sessionId}, but the attempt ended in session ${state.sessionId}` };
  }
  return { sessionId };
}

function withBrief(args, briefPath) {
  const next = [...args];
  const index = next.findIndex((arg) => arg === '--brief' || arg === '-b');
  if (index !== -1) next[index + 1] = briefPath;
  else next[next.findIndex((arg) => /^(--brief|-b)=/.test(arg))] = `--brief=${briefPath}`;
  return next;
}

/**
 * The arguments of the next attempt, or the reason it is refused. Nothing is
 * written here, so a refusal leaves the run as it was.
 */
export function planClaudeAttempt({ task, state, states, request, briefPath }) {
  const refuse = (reason) => ({ error: `cannot continue claude task ${task.id}: ${reason}` });
  if (request.provider != null || request.thinkingMode != null) {
    return refuse('--provider and --thinking-mode do not apply; only --model does');
  }
  if (groupHasLiveMembers(state.pgid)) {
    return refuse(`process group ${state.pgid} of the last attempt is still alive; stop it first`);
  }
  const worktree = worktreeProblem(task.workspace, state.worktreeId);
  if (worktree.error) return refuse(worktree.error);
  // A task waiting for this one starts only after it, so it is not a second user.
  const user = Object.values(states).find((other) => other.id !== task.id
    && other.workspace === task.workspace
    && other.startAfter !== task.id
    && !TERMINAL_STATUSES.has(other.status));
  if (user) return refuse(`worktree ${task.workspace} is in use by task ${user.id} (${user.status})`);

  const args = stripSessionArguments(withBrief(task.args, briefPath)).filter((arg) => arg !== '--resume-last');
  if (request.newSession) return { args };
  const session = finishedSession(task, state);
  if (session.error) return refuse(session.error);
  return { args: [...args, '--session', session.sessionId] };
}

// ---------------------------------------------------------------------------
// Sandbox additions
// ---------------------------------------------------------------------------

const HOME_CREDENTIALS = [
  '.ssh', '.aws', '.azure', '.gnupg', '.kube', '.docker', '.password-store', '.claude', '.codex', '.gemini', '.sanad',
  '.config/gh', '.config/gcloud', '.config/opencode', '.local/share/keyrings', '.local/share/opencode',
  'Library/Keychains', 'Library/Application Support',
];

const contains = (parent, child) => {
  const path = relative(parent, child);
  return path === '' || (path !== '..' && !path.startsWith('../') && !isAbsolute(path));
};

const real = (path) => {
  try { return realpathSync.native(path); } catch { return resolve(path); }
};

function protectedPath(path) {
  // HOME may be redirected, so the account's own home is protected as well.
  const homes = [...new Set([homedir(), userInfo().homedir].map(real))];
  const credentials = [
    ...homes.flatMap((home) => HOME_CREDENTIALS.map((name) => real(join(home, name)))),
    ...[process.env.CLAUDE_CONFIG_DIR, process.env.SANAD_HOME].filter(Boolean).map(real),
    '/Library/Keychains',
  ];
  return homes.some((home) => contains(path, home))
    || credentials.some((folder) => contains(path, folder) || contains(folder, path));
}

/** Canonical `sandboxWrite` paths, or the reason one of them is refused. */
function sandboxWritePaths(value) {
  if (!Array.isArray(value) || value.some((path) => typeof path !== 'string')) {
    return { error: 'sandboxWrite must be an array of absolute directories' };
  }
  const paths = [];
  for (const path of value) {
    if (!isAbsolute(path)) return { error: `sandboxWrite path must be absolute: ${path}` };
    if (!existsSync(path) || !statSync(path).isDirectory()) {
      return { error: `sandboxWrite path must be an existing directory: ${path}` };
    }
    const canonical = realpathSync.native(path);
    if (protectedPath(canonical)) {
      return { error: `sandboxWrite path must not open a home or credentials folder: ${path}` };
    }
    paths.push(canonical);
  }
  return { paths };
}

/** The normalized sandbox fields of one spec item; `{}` when it declares none. */
export function claudeSandboxFields(item) {
  const { sandboxWrite, sandboxLoopback } = item;
  if (sandboxWrite == null && sandboxLoopback == null) return { fields: {} };
  if (item.implementer !== 'claude') return { error: 'sandboxWrite and sandboxLoopback are only valid for claude tasks' };
  if (sandboxLoopback != null && typeof sandboxLoopback !== 'boolean') return { error: 'sandboxLoopback must be a boolean' };
  const { paths, error } = sandboxWritePaths(sandboxWrite ?? []);
  if (error) return { error };
  if (paths.length && item.args.includes('--read-only')) return { error: 'sandboxWrite cannot be combined with --read-only' };
  if ((paths.length || sandboxLoopback) && process.platform === 'win32') {
    return { error: 'sandboxWrite and sandboxLoopback are not supported on Windows' };
  }
  return {
    fields: {
      ...(paths.length ? { sandboxWrite: paths } : {}),
      ...(sandboxLoopback ? { sandboxLoopback: true } : {}),
    },
  };
}

const shellQuote = (value) => `'${value.replaceAll("'", "'\\''")}'`;

// `exec` keeps the pid the relay started, so its timeout and kill reach the real
// CLI. The shim directory leaves PATH first, or it would start itself again.
function shimScript(directory, policyPath) {
  return `#!/bin/sh
${[process.execPath, SANDBOX_SCRIPT, policyPath].map(shellQuote).join(' ')} "$@" </dev/null || exit 2
shim=${shellQuote(directory)}
rest=":$PATH:"
while :; do
  case "$rest" in
    *":$shim:"*) rest="\${rest%%":$shim:"*}:\${rest#*":$shim:"}" ;;
    *) break ;;
  esac
done
rest="\${rest#:}"
PATH="\${rest%:}"
export PATH
# Git's file monitor needs a socket the sandbox refuses.
if [ -z "\${GIT_CONFIG_COUNT:-}" ]; then
  export GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=core.fsmonitor GIT_CONFIG_VALUE_0=false
fi
exec claude "$@"
`;
}

/**
 * The environment one Claude attempt starts with. Throws when the attempt must
 * not start: its worktree was swapped while it waited, or a declared directory
 * is no longer the one that was accepted.
 */
export function prepareClaudeLaunch(task, state, runDir, env) {
  const worktree = worktreeProblem(task.workspace, state.worktreeId);
  if (worktree.error) throw new Error(worktree.error);
  state.worktreeId = worktree.id;
  const write = task.sandboxWrite ?? [];
  if (!write.length && !task.sandboxLoopback) return env;

  const checked = sandboxWritePaths(write);
  if (checked.error) throw new Error(checked.error);
  const directory = join(runDir, 'claude-shim', task.id);
  mkdirSync(directory, { recursive: true });
  const shimRoot = real(directory);
  for (const [index, path] of checked.paths.entries()) {
    if (path !== write[index]) throw new Error(`sandboxWrite path changed since it was accepted: ${write[index]}`);
    // The shim runs outside the sandbox, so a sandboxed command must not reach it.
    if (contains(path, shimRoot)) throw new Error(`sandboxWrite path must not contain the run directory: ${path}`);
  }
  const policyPath = join(directory, 'policy.json');
  writeFileSync(policyPath, JSON.stringify({ write, loopback: task.sandboxLoopback === true }));
  const shim = join(directory, 'claude');
  writeFileSync(shim, shimScript(directory, policyPath));
  chmodSync(shim, 0o755);
  return { ...env, PATH: `${directory}${delimiter}${env.PATH ?? ''}` };
}
