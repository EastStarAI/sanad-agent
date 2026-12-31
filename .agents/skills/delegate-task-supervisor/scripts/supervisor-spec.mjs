// Task specification validation.
//
// A spec is untrusted input: it decides what runs, where, with which arguments,
// and under which home. Validation is the one place that decides whether a
// submission is acceptable, so `add`, `enqueue`, and `start` all call it and
// none of them re-checks a field afterwards.
//
// The rules are deliberately strict about paths (absolute workspace, execution
// root inside the workspace, source checkout only for the FVM form) and about
// the argument surface each implementer owns.

import { existsSync, readFileSync, realpathSync, statSync } from 'node:fs';
import { basename, dirname, isAbsolute, relative, resolve } from 'node:path';

import { effectiveTaskArgs, fail, getArgValue } from './supervisor-core.mjs';
import { normalizeCards, normalizeRole } from './supervisor-cards.mjs';
import { claudeSandboxFields } from './supervisor-claude.mjs';
import { canonicalWorkspace, identityFor } from './supervisor-registry.mjs';
import { missingRoleSkillsBlock, parseRolesTable, resolveRoleSkills } from './supervisor-role-skills.mjs';

const SUPPORTED_IMPLEMENTERS = new Set(['opencode', 'agy', 'antigravity', 'sanad', 'claude']);
// Relays that carry their brief as `--brief` (Claude requires it; agy and
// opencode fall back to stdin). A Home declared for one of them only locates
// the user skills a role block may name.
const RELAY_IMPLEMENTERS = new Set(['agy', 'opencode', 'claude']);
export const SANAD_CLIENT_COMMAND = /^sanad-client(\.(exe|cmd|bat))?$/;
const TASK_ID = /^[A-Za-z0-9][A-Za-z0-9._-]{0,79}$/;
const SHELL_META = /[|;&<>$`]/;
const WINDOWS_BATCH_META = /[|;&<>$`%^!]/;
function validateTask(item, existingIds = new Set(), runDir) {
  if (!item || typeof item !== 'object') fail('each task must be an object');
  if (!TASK_ID.test(item.id || '')) fail(`invalid task id: ${item.id}`);
  if (existingIds.has(item.id)) fail(`duplicate task id: ${item.id}`);
  if (!SUPPORTED_IMPLEMENTERS.has(item.implementer)) {
    fail(`unsupported implementer: ${item.implementer}`);
  }
  if (typeof item.command !== 'string' || item.command.length === 0) {
    fail(`task ${item.id} requires command`);
  }
  if (!Array.isArray(item.args) || item.args.some((arg) => typeof arg !== 'string')) {
    fail(`task ${item.id} args must be an array of strings`);
  }
  if (SHELL_META.test(item.command) || item.args.some((arg) => SHELL_META.test(arg))) {
    fail(`task ${item.id} command and args must not contain shell metacharacters`);
  }
  const isWindowsBatchCommand = process.platform === 'win32' && /\.(cmd|bat)$/i.test(item.command);
  if (isWindowsBatchCommand && (
    WINDOWS_BATCH_META.test(item.command) ||
    item.args.some((arg) => WINDOWS_BATCH_META.test(arg)) ||
    (typeof item.home === 'string' && WINDOWS_BATCH_META.test(item.home))
  )) {
    fail(`task ${item.id} Windows batch command, args, and home must not contain cmd metacharacters`);
  }

  const workspace = canonicalWorkspace(item.workspace);
  const normalizeOptionalPath = (value, field) => {
    if (value == null) return null;
    if (typeof value !== 'string' || !isAbsolute(value)) {
      fail(`task ${item.id} ${field} must be an absolute path`);
    }
    return resolve(value);
  };
  let spawnCwd = workspace;
  // The brief the task reads, recorded so a later `add` can prove that a
  // derived spec no longer points at another task's brief.
  let briefPath = null;

  // The card a delegated attempt belongs to, and the role it runs as: the
  // machine's card hook decides what the role means, so the supervisor only
  // carries them. A task that names cards must name its role too.
  const { cards, error: cardsError } = normalizeCards(item.cards);
  if (cardsError) fail(`task ${item.id} ${cardsError}`);
  const { role, error: roleError } = normalizeRole(item.role);
  if (roleError) fail(`task ${item.id} ${roleError}`);
  if (cards && !role) fail(`task ${item.id} role is required when cards is set`);

  // Per-task opt-in/opt-out of the run's automatic retry policy. A task that
  // says nothing inherits the run default; `null` is what records that.
  let autoRetry = null;
  if (item.autoRetry != null) {
    if (typeof item.autoRetry !== 'boolean') fail(`task ${item.id} autoRetry must be a boolean`);
    autoRetry = item.autoRetry;
  }

  // A task may start only after an earlier task of the same run. The id is
  // checked against the whole submission (and the run) in validateSpec.
  const startAfter = item.startAfter ?? null;
  if (startAfter != null && (typeof startAfter !== 'string' || !TASK_ID.test(startAfter))) {
    fail(`task ${item.id} startAfter must be a task id`);
  }

  // `sourceRoot` is the Sanad source/spawn-root contract: it separates the
  // source checkout that provides the development CLI from the delegated
  // execution root (task.workspace / --execution-root). It is valid only for
  // the fvm source-development invocation and never changes the logical task
  // workspace or CLI targeting mode.
  if (item.sourceRoot != null && item.implementer !== 'sanad') {
    fail(`task ${item.id} sourceRoot is only valid for sanad source-development invocations`);
  }

  // `home` is the explicit custom Sanad Home contract. A detached Sanad worker
  // must never fall back to a default Home (observed standalone/exit 78 when
  // the managed custom Home was not reachable). Valid for sanad tasks and, as
  // the role-skills root only, for relay tasks; a Sanad task's value is
  // injected as `--home` and duplicate/malformed declarations fail closed.
  // Credentials never belong in this field.
  const customHome = item.home ?? null;
  if (customHome != null && item.implementer !== 'sanad' && !RELAY_IMPLEMENTERS.has(item.implementer)) {
    fail(`task ${item.id} home is only valid for sanad and relay tasks`);
  }
  if (customHome != null) {
    if (typeof customHome !== 'string' || !isAbsolute(customHome)) {
      fail(`task ${item.id} home must be an absolute path`);
    }
    if (!existsSync(customHome) || !statSync(customHome).isDirectory()) {
      fail(`task ${item.id} home must be an existing directory: ${customHome}`);
    }
  }

  let resultPath = normalizeOptionalPath(item.resultPath, 'resultPath');
  let timelinePath = normalizeOptionalPath(item.timelinePath, 'timelinePath');
  let timelineFormat = item.timelineFormat ?? (item.implementer === 'sanad' ? 'jsonl' : 'text');
  // Per-task silence threshold. The run default comes from
  // `start --progress-stall-sec`; a spec may override it for one task.
  let progressStallMs = null;
  if (item.progressStallSec != null || item.progressStallMs != null) {
    const requested = Number(item.progressStallMs ?? Number(item.progressStallSec) * 1000);
    if (!Number.isFinite(requested) || requested <= 0) {
      fail(`task ${item.id} progressStallSec must be a positive number`);
    }
    progressStallMs = Math.round(requested);
  }
  // Remote `sanad-client` tasks record the validated target device so the run
  // manifest shows which device a task was dispatched to.
  let remoteDevice = null;

  if (!['text', 'jsonl'].includes(timelineFormat)) {
    fail(`task ${item.id} timelineFormat must be text or jsonl`);
  }

  if (item.implementer === 'sanad') {
    const cmdBase = basename(item.command).toLowerCase();
    const isInstalledSanad = /^(sanad)(\.(exe|cmd|bat))?$/.test(cmdBase) && item.args[0] === 'run';
    // The source-development entry may live under nested/private-consumer
    // layouts (e.g. `sanad-agent/agent/bin/sanad_agent.dart`), so match the
    // entry suffix rather than a fixed relative path while still requiring
    // `dart run <entry> run` and the fvm executable.
    const isFvmSanad = /^(fvm)(\.(exe|cmd|bat))?$/.test(cmdBase)
      && item.args[0] === 'dart'
      && item.args[1] === 'run'
      && item.args[3] === 'run'
      && typeof item.args[2] === 'string'
      && /sanad_agent\.dart$/.test(item.args[2]);
    // Remote delegation drives the `sanad-client` relay at the live Client of a
    // Sanad Home. A built binary may be addressed by an explicit absolute path.
    const isRemoteClient = SANAD_CLIENT_COMMAND.test(cmdBase);
    if (!isInstalledSanad && !isFvmSanad && !isRemoteClient) {
      fail(`task ${item.id} sanad invocation must be 'sanad run', 'fvm dart run <entry>/sanad_agent.dart run', or 'sanad-client -d <device-id> run'`);
    }

    if (isRemoteClient) {
      if (/[\\/]/.test(item.command) && !isAbsolute(item.command)) {
        fail(`task ${item.id} sanad-client command path must be absolute: ${item.command}`);
      }
      // Accept only the documented prefix `-d|--device <device-id> run` (or the
      // `--device=<id>` form). Requiring `run` as the relayed subcommand keeps
      // the target inside the one-shot surface, exactly like `sanad run`.
      const [first] = item.args;
      let device = null;
      let runIndex = -1;
      if (first === '-d' || first === '--device') {
        const value = item.args[1];
        if (!value || value.startsWith('-')) fail(`task ${item.id} ${first} requires a value`);
        device = value;
        runIndex = 2;
      } else if (typeof first === 'string' && first.startsWith('--device=')) {
        device = first.slice('--device='.length);
        if (!device) fail(`task ${item.id} --device requires a value`);
        runIndex = 1;
      }
      if (runIndex === -1 || item.args[runIndex] !== 'run') {
        fail(`task ${item.id} sanad-client invocation must be 'sanad-client -d <device-id> run ...'`);
      }
      // A later device flag would silently retarget the relayed command away
      // from the device this task validated (the Client CLI keeps the last one).
      if (item.args.slice(runIndex + 1).some(
        (arg) => arg === '-d' || arg === '--device' || (typeof arg === 'string' && arg.startsWith('--device=')),
      )) {
        fail(`task ${item.id} contains duplicate --device values`);
      }
      remoteDevice = device;
    }

    if (item.sourceRoot != null) {
      if (!isFvmSanad) {
        fail(`task ${item.id} sourceRoot is only valid for the fvm source-development invocation`);
      }
      if (typeof item.sourceRoot !== 'string' || !isAbsolute(item.sourceRoot)) {
        fail(`task ${item.id} sourceRoot must be an absolute path`);
      }
      if (!existsSync(item.sourceRoot) || !statSync(item.sourceRoot).isDirectory()) {
        fail(`task ${item.id} sourceRoot must be an existing directory: ${item.sourceRoot}`);
      }
      spawnCwd = resolve(item.sourceRoot);
    }

    if (isFvmSanad) {
      // Fail closed when the spawn root does not contain the requested source
      // entry point; this replaces the external batch-wrapper workaround that
      // previously hid which checkout provided the CLI.
      const entryPath = resolve(spawnCwd, item.args[2]);
      if (!existsSync(entryPath) || !statSync(entryPath).isFile()) {
        fail(`task ${item.id} source entry point not found: ${item.args[2]} (relative to ${spawnCwd})`);
      }
    }

    // Requiring `run` as the first Sanad subcommand structurally prevents this
    // invocation from reaching any `workspace create/add/select/switch` command.
    // Do not scan flag values for those words: they are valid workspace IDs.
    if (item.args.some((a) => /^--(api-key|secret|token|password)/i.test(a))) {
      fail(`task ${item.id} must not pass credentials via command args`);
    }

    // Explicit custom-Home propagation (97x): a detached worker must attach to
    // the declared managed Home instead of falling back to a default that may
    // conflict with an active daemon (observed standalone/exit 78). The value
    // is injected as `--home`; a relative, missing, or duplicated declaration
    // fails closed so delegation never runs against the wrong Home.
    const hasHomeArg = item.args.some(
      (arg) => arg === '--home' || (typeof arg === 'string' && arg.startsWith('--home=')),
    );
    if (hasHomeArg) {
      fail(`task ${item.id} declare the custom Home via task.home, not a --home argument`);
    }
    if (isRemoteClient) {
      // Remote delegation: the brief file is the only caller-side path. Device
      // ids, remote workspace ids, and remote execution roots describe the
      // target machine, so they are never resolved, canonicalized, or compared
      // with the local workspace here.
      const remoteWorkspace = getArgValue(item.args, item.id, '--workspace', '-w');
      const remoteExecutionRoot = getArgValue(item.args, item.id, '--execution-root');
      if (!remoteWorkspace && !remoteExecutionRoot) {
        fail(`task ${item.id} sanad-client task requires --workspace (remote workspace id) or --execution-root`);
      }
      const remoteBriefFile = getArgValue(item.args, item.id, '--brief-file', '-b');
      if (!remoteBriefFile) {
        fail(`task ${item.id} sanad-client task requires --brief-file`);
      }
      // `sanad-client` reads the brief locally and relays only its content, so
      // this path is genuinely caller-side and must exist before dispatch.
      if (!isAbsolute(remoteBriefFile) || !existsSync(remoteBriefFile) || !statSync(remoteBriefFile).isFile()) {
        fail(`task ${item.id} --brief-file must be an existing absolute file path`);
      }
      briefPath = resolve(remoteBriefFile);
      if (!getArgValue(item.args, item.id, '--session', '-s')) {
        fail(`task ${item.id} sanad-client task requires --session`);
      }
      if (!item.args.includes('--json')) {
        fail(`task ${item.id} sanad-client task requires --json so the result envelope can be captured`);
      }
      if (!item.args.includes('--events')) {
        fail(`task ${item.id} sanad-client task requires --events so relayed lifecycle events stay observable`);
      }
      if (getArgValue(item.args, item.id, '--out-dir', '-o')) {
        fail(`task ${item.id} sanad-client task must not pass --out-dir; remote artifacts are written on the target device`);
      }
      if (item.timelinePath != null) {
        fail(`task ${item.id} sanad-client task relays its timeline on stdout; do not declare timelinePath`);
      }
      // The relayed stdout carries the NDJSON lifecycle events, so it becomes
      // the observed timeline, and the terminal `--json` envelope captured from
      // that same stream becomes the task result.
      timelinePath = null;
      timelineFormat = 'jsonl';
    } else {
      const logicalWorkspace = getArgValue(item.args, item.id, '--workspace', '-w');

      const execRoot = getArgValue(item.args, item.id, '--execution-root');
      if (!logicalWorkspace && !execRoot) {
        fail(`task ${item.id} sanad task requires --workspace or --execution-root`);
      }
      // A logical workspace may own the conversation while an explicit
      // execution root targets this task's isolated worktree. Whenever present,
      // validate that filesystem boundary even when --workspace is also present.
      if (execRoot) {
        if (!isAbsolute(execRoot)) {
          fail(`task ${item.id} --execution-root must be an absolute path`);
        }
        if (canonicalWorkspace(execRoot) !== workspace) {
          fail(`task ${item.id} --execution-root must match task workspace`);
        }
      }

      const briefFile = getArgValue(item.args, item.id, '--brief-file', '-b');
      if (!briefFile) {
        fail(`task ${item.id} sanad task requires --brief-file`);
      }
      if (!isAbsolute(briefFile) || !existsSync(briefFile) || !statSync(briefFile).isFile()) {
        fail(`task ${item.id} --brief-file must be an existing absolute file path`);
      }
      briefPath = resolve(briefFile);

      const outDir = getArgValue(item.args, item.id, '--out-dir', '-o');
      if (!outDir) {
        fail(`task ${item.id} sanad task requires --out-dir`);
      }
      if (!isAbsolute(outDir)) {
        fail(`task ${item.id} --out-dir must be an absolute path`);
      }

      const expectedResultPath = resolve(outDir, 'result.json');
      const expectedTimelinePath = resolve(outDir, 'events.jsonl');
      if (resultPath && resolve(resultPath) !== expectedResultPath) {
        fail(`task ${item.id} resultPath must match --out-dir result.json`);
      }
      if (timelinePath && resolve(timelinePath) !== expectedTimelinePath) {
        fail(`task ${item.id} timelinePath must match --out-dir events.jsonl`);
      }
      resultPath = expectedResultPath;
      timelinePath = expectedTimelinePath;
      timelineFormat = 'jsonl';
    }
  }

  // Claude Code is delegated through the upstream `claude-delegate` relay, which
  // owns the brief, permissions, result semantics, and resumption. The
  // supervisor therefore validates only the isolation boundary it already
  // models for every implementer — the brief the relay reads, the tree it edits,
  // and the artifact root the run is observed from — and forwards every other
  // relay flag unchanged. Claude is not a Sanad task: `home` only locates role
  // skills, and `sourceRoot`, the session pin, and the daemon-turn follow remain
  // Sanad-only.
  if (item.implementer === 'claude') {
    const briefFile = getArgValue(item.args, item.id, '--brief', '-b');
    if (!briefFile) fail(`task ${item.id} claude task requires --brief`);
    if (!isAbsolute(briefFile) || !existsSync(briefFile) || !statSync(briefFile).isFile()) {
      fail(`task ${item.id} --brief must be an existing absolute file path`);
    }
    briefPath = resolve(briefFile);

    // `--cd` is the tree the separate Claude session edits. Allowing it to
    // diverge from the declared workspace would let one task mutate a checkout
    // the run does not own, so it is compared canonically.
    const claudeCwd = getArgValue(item.args, item.id, '--cd');
    if (!claudeCwd) fail(`task ${item.id} claude task requires --cd`);
    if (!isAbsolute(claudeCwd)) fail(`task ${item.id} --cd must be an absolute path`);
    if (canonicalWorkspace(claudeCwd) !== workspace) {
      fail(`task ${item.id} --cd must match task workspace`);
    }

    // The relay falls back to a temporary directory when no artifact root is
    // declared, which would leave the run observing nothing. Requiring
    // `--out-dir` keeps `result.json` and `events.jsonl` inside the run.
    const outDir = getArgValue(item.args, item.id, '--out-dir');
    if (!outDir) fail(`task ${item.id} claude task requires --out-dir`);
    if (!isAbsolute(outDir)) fail(`task ${item.id} --out-dir must be an absolute path`);

    const expectedResultPath = resolve(outDir, 'result.json');
    const expectedTimelinePath = resolve(outDir, 'events.jsonl');
    if (resultPath && resolve(resultPath) !== expectedResultPath) {
      fail(`task ${item.id} resultPath must match --out-dir result.json`);
    }
    if (timelinePath && resolve(timelinePath) !== expectedTimelinePath) {
      fail(`task ${item.id} timelinePath must match --out-dir events.jsonl`);
    }
    resultPath = expectedResultPath;
    timelinePath = expectedTimelinePath;
    timelineFormat = 'jsonl';

    // The relay authenticates through the CLI's own credential store, so a key
    // in argv is either a leak or a mistake; both fail closed.
    if (item.args.some((a) => /^--(api-key|secret|token|password)/i.test(a))) {
      fail(`task ${item.id} must not pass credentials via command args`);
    }
  }

  // Optional additions to the relay's sandbox. Without them nothing is recorded
  // and the task launches exactly as before.
  const sandbox = claudeSandboxFields({ ...item, workspace, briefPath }, runDir);
  if (sandbox.error) fail(`task ${item.id} ${sandbox.error}`);

  // These relays accept the separated flag, not --brief=<file>.
  if ((item.implementer === 'agy' || item.implementer === 'opencode') && item.args.includes('--brief')) {
    const briefFile = getArgValue(item.args, item.id, '--brief');
    if (!isAbsolute(briefFile)) fail(`task ${item.id} --brief must be an absolute path`);
    // Resolve the file the relay actually opens, without collapsing symlink/.. lexically.
    if (existsSync(briefFile) && statSync(briefFile).isFile()) briefPath = realpathSync.native(briefFile);
  }

  return {
    id: item.id,
    implementer: item.implementer,
    workspace,
    // The card hook's inputs: forwarded verbatim, never interpreted here.
    cards,
    role,
    sourceRoot: item.sourceRoot != null ? resolve(item.sourceRoot) : null,
    home: customHome != null ? resolve(customHome) : null,
    spawnCwd,
    command: item.command,
    args: item.args,
    // A Sanad task's declared Home is injected once, after validation, so the
    // worker always attaches to the managed custom Home. Nothing else may
    // pass --home (duplicates fail closed during validation). A relay Home is
    // a role-skills root only, so it is never injected.
    effectiveArgs: effectiveTaskArgs(
      item.args,
      item.implementer === 'sanad' && customHome != null ? resolve(customHome) : null,
    ),
    briefPath,
    resultPath,
    timelinePath,
    timelineFormat,
    // A per-task silence threshold overrides the run default. `progressStallMs`
    // is accepted directly so compressed-time tests do not need fractional
    // seconds.
    progressStallMs,
    // `null` inherits the run's auto-retry default; `false` opts one task out
    // of a run that enabled it.
    autoRetry,
    ...(startAfter ? { startAfter } : {}),
    ...sandbox.fields,
    // Remote `sanad-client` tasks capture their result envelope from the relayed
    // stdout and derive both artifact paths inside the run directory.
    remote: remoteDevice != null,
    remoteDevice,
    knownIdentity: identityFor(workspace),
  };
}

export function validateSpec(raw, existingTasks = null, runContext = {}) {
  if (!raw || !Array.isArray(raw.tasks)) {
    fail('spec must contain a tasks array');
  }
  // The table is read and parsed once per submission, and only when a task
  // names a role: a role-less submission reads nothing.
  let roleRows = null;
  if (runContext.rolesFile && raw.tasks.some((item) => item?.role != null)) {
    try {
      roleRows = parseRolesTable(readFileSync(runContext.rolesFile, 'utf8'));
    } catch (error) {
      fail(`cannot read the roles file ${runContext.rolesFile}: ${error.message}`);
    }
  }
  const owners = new Map(Object.entries(existingTasks ?? {}));
  const ids = new Set(owners.keys());
  const tasks = raw.tasks.map((item) => {
    const task = validateTask(item, ids, runContext.runDir);
    // A delta added to a run is where a copied spec bites: every task-specific
    // path must be reset. A whole `start` spec is composed deliberately (and
    // may share one checkout), so the guard applies only when a run already
    // has tasks.
    if (existingTasks) {
      assertNoForeignPaths(task, owners);
    }
    owners.set(task.id, task);
    ids.add(task.id);
    return task;
  });
  const dependents = new Map();
  for (const { startAfter } of owners.values()) {
    if (startAfter) dependents.set(startAfter, (dependents.get(startAfter) ?? 0) + 1);
  }
  for (const task of tasks) {
    const id = task.startAfter;
    if (!id) continue;
    const named = owners.get(id);
    if (!named) fail(`task ${task.id} startAfter names unknown task ${id}`);
    if (named.startAfter) fail(`task ${task.id} startAfter names a task that itself waits (chains and circles are not allowed)`);
    if (dependents.get(id) > 2) fail(`task ${id} cannot have more than two startAfter dependents`);
  }
  // Admission is complete and this stays read-only: the caller's brief must
  // already carry its role's load-first block, and the supervisor never writes
  // one. A refusal leaves every brief byte for byte unchanged.
  if (roleRows) {
    for (const task of tasks) {
      if (!task.role) continue;
      if (task.remote) {
        fail(`task ${task.id} is remote: role skills are resolved on the caller's machine and are not supported for a sanad-client task; drop the role or the run's --roles-file`);
      }
      if (!task.briefPath) {
        fail(`task ${task.id} ${task.implementer} task has no readable brief: role skills cannot be checked; drop the role or the run's --roles-file`);
      }
      const resolved = resolveRoleSkills({ role: task.role, workspace: task.workspace, home: task.home, rows: roleRows });
      if (resolved.error) fail(`task ${task.id} ${resolved.error}`);
      let brief;
      try {
        brief = readFileSync(task.briefPath, 'utf8');
      } catch (error) {
        fail(`task ${task.id} cannot read its brief ${task.briefPath}: ${error.message}`);
      }
      const missing = missingRoleSkillsBlock(brief, task.role, resolved.skills);
      if (missing) {
        fail(`task ${task.id} brief is missing the load-first block for role ${task.role}; add exactly ${JSON.stringify(missing)}`);
      }
    }
  }
  return tasks;
}

// A task owns its workspace/execution root and its artifact folder. The guard
// compares every task-specific path of a new task with every path of the tasks
// already in the run (and of earlier tasks of the same batch): equality always
// fails, and a path inside another task's out-dir fails too. Workspace
// containment is deliberately not checked, because one checkout may hold
// several tasks of a single deliberate run.
const OWNED_PATH_FIELDS = [
  ['workspace', (task) => task.workspace],
  ['execution root', (task) => task.spawnCwd ?? task.workspace],
  ['out-dir', (task) => (task.resultPath ? dirname(task.resultPath) : null)],
  ['brief', (task) => task.briefPath ?? null],
  ['result', (task) => task.resultPath ?? null],
];

function ownedPaths(task) {
  return OWNED_PATH_FIELDS
    .map(([field, value]) => [field, value(task)])
    .filter(([, path]) => typeof path === 'string' && path.length > 0)
    .map(([field, path]) => [field, resolve(path)]);
}

function isInside(parent, child) {
  const rel = relative(parent, child);
  return rel !== '' && !rel.startsWith('..') && !isAbsolute(rel);
}

function assertNoForeignPaths(task, owners) {
  const own = ownedPaths(task);
  for (const [otherId, other] of owners) {
    if (otherId === task.id) continue;
    for (const [field, path] of own) {
      for (const [otherField, otherPath] of ownedPaths(other)) {
        const same = path === otherPath;
        const insideForeignOutDir = otherField === 'out-dir' && isInside(otherPath, path);
        const ownsForeignPath = field === 'out-dir' && isInside(path, otherPath);
        if (!same && !insideForeignOutDir && !ownsForeignPath) continue;
        fail(
          `task ${task.id} ${field} ${path} belongs to task ${otherId} (${otherField} ${otherPath});`
          + ' reset every task-specific path of a derived spec',
        );
      }
    }
  }
}
