// The Claude lane: what the supervisor owns around the `claude-delegate` relay.
//
// The relay owns the brief, the permissions, and the result. Two things are
// decided here and nowhere else:
//
// 1. A further attempt of a finished task: which conversation it may resume, and
//    whether the worktree is still the one that conversation worked in.
// 2. The optional sandbox additions of a task (`sandboxWrite`,
//    `sandboxLoopback`). The relay offers no flag for them, so a launch that
//    declares them puts a `claude` shim first on PATH; it adds them to a copy of
//    the relay's settings in the run folder and then becomes the real CLI with
//    that copy. A task without these fields gets no shim.

import { accessSync, chmodSync, constants, existsSync, mkdirSync, readFileSync, realpathSync, statSync, writeFileSync } from 'node:fs';
import { homedir, userInfo } from 'node:os';
import { basename, delimiter, dirname, isAbsolute, join, relative, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

import { getArgValue, stripSessionArguments } from './supervisor-core.mjs';
import { TERMINAL_STATUSES } from './supervisor-events.mjs';
import { watchConfigPath } from './supervisor-watch-config.mjs';
import { groupHasLiveMembers } from './supervisor-worker/child-process.mjs';

const SCRIPTS = dirname(fileURLToPath(import.meta.url));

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

export function claudeAttemptFiles(state, runDir) {
  const files = state.resultPath ? RELAY_FILES.map((name) => join(dirname(state.resultPath), name)) : [];
  return [...files, join(runDir, 'claude-shim', state.id, 'settings.json')];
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
function finishedSession(state) {
  let sessionId = null;
  try {
    // An attempt that never ran owns no result; a file on its path is not its own.
    const own = state.cause !== 'spawn_failed' && statSync(state.resultPath).mtimeMs >= Date.parse(state.startedAt);
    if (own) sessionId = JSON.parse(readFileSync(state.resultPath, 'utf8'))?.sessionId;
  } catch {
    // A missing or malformed result proves no session.
  }
  if (typeof sessionId !== 'string' || !/^[A-Za-z0-9][\w.:-]*$/.test(sessionId)) {
    return { error: `the last attempt recorded no session id in ${state.resultPath}; use --new-session or retry` };
  }
  if (state.sessionId && state.sessionId !== sessionId) {
    return { error: `${state.resultPath} names session ${sessionId}, but the attempt ended in session ${state.sessionId}` };
  }
  return { sessionId };
}

// Validation already proved the flag is there exactly once, in either form.
function withFlagValue(args, value, ...flags) {
  const next = [...args];
  const index = next.findIndex((arg) => flags.some((flag) => arg === flag || arg.startsWith(`${flag}=`)));
  if (flags.includes(next[index])) next[index + 1] = value;
  else next[index] = `${flags[0]}=${value}`;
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

  const args = stripSessionArguments(withFlagValue(task.args, briefPath, '--brief', '-b')).filter((arg) => arg !== '--resume-last');
  if (request.newSession) return { args };
  const session = finishedSession(state);
  if (session.error) return refuse(session.error);
  return { args: [...args, '--session', session.sessionId] };
}

// ---------------------------------------------------------------------------
// Sandbox additions
// ---------------------------------------------------------------------------

const contains = (parent, child) => {
  const path = relative(parent, child);
  return path === '' || (path !== '..' && !path.startsWith('../') && !isAbsolute(path));
};

// The real path, also of a directory the relay has yet to create.
const real = (path) => {
  try { return realpathSync.native(path); } catch { return join(real(dirname(path)), basename(path)); }
};

// The directories the machine owner lets tasks open. Anything unclear refuses.
function allowedRoots(file) {
  const homes = [homedir(), userInfo().homedir].map(real);
  return JSON.parse(readFileSync(file, 'utf8')).writeRoots.map((entry) => {
    if (!isAbsolute(entry)) throw new Error(`writeRoots entry must be absolute: ${entry}`);
    const root = realpathSync.native(entry);
    if (homes.some((home) => contains(root, home))) throw new Error(`writeRoots entry opens a home directory: ${entry}`);
    return root;
  });
}

/**
 * Canonical `sandboxWrite` paths, or the reason one of them is refused.
 */
function sandboxWritePaths(value, file) {
  if (!Array.isArray(value) || value.some((path) => typeof path !== 'string')) {
    return { error: 'sandboxWrite must be an array of absolute directories' };
  }
  if (!value.length) return { paths: [] };
  let roots;
  try {
    roots = allowedRoots(file);
  } catch (error) {
    return { error: `sandboxWrite needs the allowed directories in ${file}: ${error.message}` };
  }
  const paths = [];
  for (const path of value) {
    if (!isAbsolute(path)) return { error: `sandboxWrite path must be absolute: ${path}` };
    if (!existsSync(path) || !statSync(path).isDirectory()) {
      return { error: `sandboxWrite path must be an existing directory: ${path}` };
    }
    const canonical = realpathSync.native(path);
    if (!roots.some((root) => contains(root, canonical))) {
      return { error: `sandboxWrite path is not inside a writeRoots directory of ${file}: ${path}` };
    }
    paths.push(canonical);
  }
  return { paths };
}

function sandboxLaunchInputs(task, write, runDir, env) {
  const file = join(dirname(watchConfigPath()), 'claude-sandbox.json');
  const checked = sandboxWritePaths(write, file);
  if (checked.error) return checked;
  const candidate = env.PATH?.split(delimiter).map((entry) => join(resolve(task.workspace, entry.replace(/^"(.*)"$/, '$1')), 'claude')).find((path) => {
    try { accessSync(path, constants.X_OK); return statSync(path).isFile(); } catch { return false; }
  });
  if (!candidate) return { error: 'sandbox additions require a claude executable on PATH' };
  const launcher = realpathSync.native(candidate);
  const dirs = [runDir, getArgValue(task.args, task.id, '--out-dir'), SCRIPTS].filter(Boolean).map(real);
  const inputs = [...dirs, ...[task.briefPath, file, resolve(task.workspace, task.args[0])].map(real), launcher];
  const workspace = real(task.workspace);
  const overlap = inputs.find((path) => contains(workspace, path)
    || checked.paths.some((root) => contains(root, path) || (dirs.includes(path) && contains(path, root))));
  return overlap ? { error: `sandbox launch inputs must not overlap writable directories: ${overlap}` } : { ...checked, launcher };
}

/** The normalized sandbox fields of one spec item; `{}` when it declares none. */
export function claudeSandboxFields(item, runDir) {
  const { sandboxWrite, sandboxLoopback } = item;
  if (sandboxWrite == null && sandboxLoopback == null) return { fields: {} };
  if (item.implementer !== 'claude') return { error: 'sandboxWrite and sandboxLoopback are only valid for claude tasks' };
  if (sandboxLoopback != null && typeof sandboxLoopback !== 'boolean') return { error: 'sandboxLoopback must be a boolean' };
  const write = sandboxWrite ?? [];
  if (Array.isArray(write) && !write.length && !sandboxLoopback) return { fields: {} };
  if (process.platform === 'win32') return { error: 'sandboxWrite and sandboxLoopback are not supported on Windows' };
  const { paths, error } = sandboxLaunchInputs(item, write, runDir, process.env);
  if (error) return { error };
  if (paths.length && item.args.includes('--read-only')) return { error: 'sandboxWrite cannot be combined with --read-only' };
  return {
    fields: {
      ...(paths.length ? { sandboxWrite: paths } : {}),
      ...(sandboxLoopback ? { sandboxLoopback: true } : {}),
    },
  };
}

const shellQuote = (value) => `'${value.replaceAll("'", "'\\''")}'`;

// `exec` keeps the pid the relay started, so its timeout and kill reach the real
// CLI. The shim removes itself from the PATH the real CLI inherits.
function shimScript(directory, policyPath, settingsPath, launcher) {
  return `#!/bin/sh
${[process.execPath, join(SCRIPTS, 'claude-sandbox.mjs'), policyPath, settingsPath].map(shellQuote).join(' ')} "$@" </dev/null || exit 2
settings=${shellQuote(settingsPath)}
last=
for arg do
  shift
  [ "$last" != --settings ] || arg=$settings
  case "$arg" in --settings=*) arg="--settings=$settings" ;; esac
  set -- "$@" "$arg"
  last=$arg
done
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
exec ${shellQuote(launcher)} "$@"
`;
}

/**
 * The arguments and environment one Claude attempt starts with. Throws when the
 * attempt must not start: its worktree was swapped while it waited, or a declared
 * directory is no longer the one that was accepted.
 */
export function prepareClaudeLaunch(task, state, runDir, env) {
  const worktree = worktreeProblem(task.workspace, state.worktreeId);
  if (worktree.error) throw new Error(worktree.error);
  state.worktreeId = worktree.id;
  // The relay enters the tree checked above, not a link that may point elsewhere.
  const args = withFlagValue(task.effectiveArgs || task.args, task.workspace, '--cd');
  const write = task.sandboxWrite ?? [];
  if (!write.length && !task.sandboxLoopback) return { args, env };

  const checked = sandboxLaunchInputs(task, write, runDir, env);
  if (checked.error) throw new Error(checked.error);
  const moved = write.find((path, index) => path !== checked.paths[index]);
  if (moved) throw new Error(`sandboxWrite path changed since it was accepted: ${moved}`);
  const directory = join(runDir, 'claude-shim', task.id);
  mkdirSync(directory, { recursive: true });
  const policyPath = join(directory, 'policy.json');
  writeFileSync(policyPath, JSON.stringify({ write, loopback: task.sandboxLoopback === true }));
  const shim = join(directory, 'claude');
  writeFileSync(shim, shimScript(directory, policyPath, join(directory, 'settings.json'), checked.launcher));
  chmodSync(shim, 0o755);
  return { args, env: { ...env, PATH: `${directory}${delimiter}${env.PATH ?? ''}` } };
}
