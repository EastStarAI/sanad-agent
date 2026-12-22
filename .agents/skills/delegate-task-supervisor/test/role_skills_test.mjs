import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { existsSync, mkdirSync, mkdtempSync, readFileSync, realpathSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join, resolve } from 'node:path';
import test from 'node:test';
import { fileURLToPath } from 'node:url';

// Role skills are the agreed roles table made executable: the supervisor reads
// one row per role, refuses a row it cannot honour, and writes the list into the
// brief once, after the batch is admitted. These tests own that contract; the
// table format itself belongs to the coordinator's checklist.
import {
  ROLE_SKILLS_HEADING,
  resolveRoleSkills,
  withRoleSkills,
} from '../scripts/supervisor-role-skills.mjs';
import { createWorkerContext } from '../scripts/supervisor-worker/context.mjs';

const HERE = dirname(fileURLToPath(import.meta.url));
const SKILL = resolve(HERE, '..');

function fixture(prefix) {
  return realpathSync(mkdtempSync(join(tmpdir(), prefix)));
}

function write(path, content) {
  mkdirSync(dirname(path), { recursive: true });
  writeFileSync(path, content, 'utf8');
}

function install(root, ids) {
  for (const id of ids) write(join(root, '.agents', 'skills', id, 'SKILL.md'), `# ${id}\n`);
}

function installHome(home, ids) {
  for (const id of ids) write(join(home, 'skills', id, 'SKILL.md'), `# ${id}\n`);
}

function manifest(workspace, relative, skills) {
  write(join(workspace, ...relative.split('/')), `${JSON.stringify({ schema_version: 1, skills })}\n`);
}

function rows(entries) {
  return new Map(entries.map(([role, ids]) => [
    role.trim().toLowerCase().replace(/[-_]+/g, ' '),
    [...ids].sort(),
  ]));
}

test('a role resolves workspace and Home skills and agrees with the manifests', () => {
  const root = fixture('delegate-role-skills-resolve-');
  const workspace = join(root, 'workspace');
  const home = join(root, 'home');
  install(workspace, ['graphify']);
  installHome(home, ['ponytail']);
  manifest(workspace, 'agent/skill_roles.json', [{ id: 'graphify', roles: ['writer'] }]);
  manifest(workspace, 'agent/external_skills.json', [{ id: 'ponytail', roles: ['writer'] }]);

  const table = rows([['writer', ['ponytail', 'graphify']]]);
  assert.deepEqual(resolveRoleSkills({ role: 'writer', workspace, home, rows: table }), {
    skills: [
      { id: 'graphify', path: join(workspace, '.agents', 'skills', 'graphify', 'SKILL.md') },
      { id: 'ponytail', path: join(home, 'skills', 'ponytail', 'SKILL.md') },
    ],
  });
  // Without a declared Home the Home skill is outside the task's reach.
  assert.match(
    resolveRoleSkills({ role: 'writer', workspace, rows: table }).error,
    /role writer skill ponytail not installed \(looked in .*\.agents\/skills\)/,
  );
  // A qualified row name is the same role.
  assert.equal(
    resolveRoleSkills({ role: 'ops', workspace, rows: rows([['Ops (Production)', ['sanad-deployment-operator']]]) }).error,
    'role ops skill sanad-deployment-operator not installed (looked in ' + join(workspace, '.agents', 'skills') + ')',
  );
});

test('a role with no row, a missing skill, or a bad manifest is refused in one line', () => {
  const root = fixture('delegate-role-skills-refuse-');
  const workspace = join(root, 'workspace');
  install(workspace, ['graphify']);
  const table = rows([['writer', ['graphify']]]);

  assert.match(
    resolveRoleSkills({ role: 'reviewer', workspace, rows: table }).error,
    /^role reviewer has no row in the roles table$/,
  );
  assert.match(
    resolveRoleSkills({ role: 'writer', workspace, rows: rows([['writer', ['graphify', 'ponytail']]]) }).error,
    /^role writer skill ponytail not installed/,
  );

  for (const [content, expected] of [
    ['{not json', /agent\/skill_roles\.json is not readable JSON/],
    ['{"skills": "graphify"}', /agent\/skill_roles\.json must contain a skills array/],
    ['{"skills": [{"id": "graphify", "roles": "writer"}]}', /non-list roles record for graphify/],
  ]) {
    write(join(workspace, 'agent', 'skill_roles.json'), content);
    assert.match(resolveRoleSkills({ role: 'writer', workspace, rows: table }).error, expected);
  }

  manifest(workspace, 'agent/skill_roles.json', [{ id: 'graphify', roles: ['writer'] }]);
  manifest(workspace, 'agent/external_skills.json', [{ id: 'ponytail', roles: ['writer'] }]);
  assert.match(
    resolveRoleSkills({ role: 'writer', workspace, rows: table }).error,
    /^role writer row differs from the manifests: table \[graphify\] manifests \[graphify, ponytail\]$/,
  );
});

test('the brief section is appended once and then replaced, never duplicated', () => {
  const skills = [{ id: 'graphify', path: '/repo/.agents/skills/graphify/SKILL.md' }];
  const first = withRoleSkills('Do the work.\n', 'writer', skills);
  assert.match(first, /^Do the work\.\n\n## Skills for this role \(writer\)\n/);
  assert.match(first, /Before any other step load every skill below/);
  assert.match(first, /- graphify: \/repo\/\.agents\/skills\/graphify\/SKILL\.md/);
  assert.equal(withRoleSkills(first, 'writer', skills), first);

  const changed = [...skills, { id: 'ponytail', path: '/home/skills/ponytail/SKILL.md' }];
  const second = withRoleSkills(first, 'writer', changed);
  assert.equal(second.match(new RegExp(ROLE_SKILLS_HEADING, 'g')).length, 1);
  assert.match(second, /- ponytail: \/home\/skills\/ponytail\/SKILL\.md/);

  // A later top-level section stays after the generated one.
  const withTail = withRoleSkills(`${first}\n## Notes\nkeep me\n`, 'writer', skills);
  assert.match(withTail, /## Skills for this role \(writer\)[\s\S]*## Notes\nkeep me\n$/);
  assert.equal(withTail.match(new RegExp(ROLE_SKILLS_HEADING, 'g')).length, 1);
});

function specProbe(root) {
  const probe = join(root, 'validate.mjs');
  write(probe, `
    const { validateSpec } = await import(${JSON.stringify(join(SKILL, 'scripts', 'supervisor-spec.mjs'))});
    const tasks = validateSpec(
      JSON.parse(process.env.SPEC),
      process.env.EXISTING ? JSON.parse(process.env.EXISTING) : null,
      { rolesFile: process.env.ROLES || null },
    );
    process.stdout.write(JSON.stringify(tasks.map((task) => ({ id: task.id, roleSkills: task.roleSkills }))));
  `);
  const run = (spec, { existing = null, roles = null } = {}) => execFileSync(process.execPath, [probe], {
    encoding: 'utf8',
    env: { ...process.env, SPEC: JSON.stringify(spec), EXISTING: existing ? JSON.stringify(existing) : '', ROLES: roles ?? '' },
  });
  const fails = (spec, context) => {
    try {
      run(spec, context);
      assert.fail('spec expected to be refused');
    } catch (error) {
      return `${error.stdout || ''}${error.stderr || ''}`;
    }
  };
  return { run, fails };
}

test('a spec is admitted as a whole before any brief is written', () => {
  const root = fixture('delegate-role-skills-spec-');
  const workspaceA = join(root, 'workspace-a');
  const workspaceB = join(root, 'workspace-b');
  mkdirSync(workspaceB, { recursive: true });
  const briefA = join(root, 'brief-a.md');
  const briefB = join(root, 'brief-b.md');
  write(briefA, 'Task A.\n');
  write(briefB, 'Task B.\n');
  install(workspaceA, ['graphify']);
  install(workspaceB, ['graphify']);
  const roles = join(root, 'checklist.md');
  write(roles, '### Roles\n\n| Role | Skills to load |\n|---|---|\n| Writer | `graphify` |\n');
  const out = (name) => join(root, `out-${name}`);
  const claudeTask = (id, workspace, brief) => ({
    id,
    implementer: 'claude',
    workspace,
    command: 'claude',
    args: ['--brief', brief, '--cd', workspace, '--out-dir', out(id)],
    role: 'writer',
  });
  const { run, fails } = specProbe(root);
  const accepted = claudeTask('a1', workspaceA, briefA);

  // A later invalid task rejects the batch: the earlier brief stays byte for byte.
  const beforeA = readFileSync(briefA, 'utf8');
  assert.match(
    fails({ tasks: [accepted, { ...claudeTask('a2', workspaceB, briefB), role: 'reviewer' }] }, { roles }),
    /task a2 role reviewer has no row in the roles table/,
  );
  assert.equal(readFileSync(briefA, 'utf8'), beforeA);

  // A path already owned by another task rejects the batch too.
  assert.match(
    fails({ tasks: [claudeTask('a2', workspaceB, briefA)] }, {
      roles,
      existing: { a1: { id: 'a1', workspace: workspaceA, spawnCwd: workspaceA, briefPath: briefA, resultPath: join(out('a1'), 'result.json'), timelinePath: join(out('a1'), 'events.jsonl') } },
    }),
    /belongs to task a1 \(brief/,
  );
  assert.equal(readFileSync(briefA, 'utf8'), beforeA);

  // Admission writes the section once; a retry is idempotent.
  const admitted = JSON.parse(run({ tasks: [accepted] }, { roles }));
  assert.deepEqual(admitted[0].roleSkills.map((skill) => skill.id), ['graphify']);
  const afterWrite = readFileSync(briefA, 'utf8');
  assert.equal(afterWrite.match(new RegExp(ROLE_SKILLS_HEADING, 'g')).length, 1);
  run({ tasks: [accepted] }, { roles });
  assert.equal(readFileSync(briefA, 'utf8'), afterWrite);

  // No roles file: no list, no brief write, no null field on the task.
  write(briefA, 'Task A.\n');
  const plain = JSON.parse(run({ tasks: [accepted] }));
  assert.equal('roleSkills' in plain[0], false);
  assert.equal(readFileSync(briefA, 'utf8'), 'Task A.\n');

  // Remote tasks cannot verify the list on the target, so they are refused.
  const remoteBrief = join(root, 'remote-brief.md');
  write(remoteBrief, 'Remote.\n');
  const remote = {
    id: 'r1',
    implementer: 'sanad',
    workspace: root,
    command: 'sanad-client',
    args: ['-d', 'device-1', 'run', '--workspace', 'ws-1', '--brief-file', remoteBrief, '--session', 's1', '--events', '--json'],
    role: 'writer',
  };
  assert.match(
    fails({ tasks: [remote] }, { roles }),
    /task r1 is remote: role skills are resolved on the caller's machine/,
  );
});

test('start refuses an unsatisfiable row without starting a run', () => {
  const root = fixture('delegate-role-skills-start-');
  const spec = join(root, 'tasks.json');
  write(spec, JSON.stringify({
    tasks: [{
      id: 't1',
      implementer: 'opencode',
      workspace: root,
      command: process.execPath,
      args: [],
      role: 'writer',
    }],
  }));
  install(root, ['graphify']);
  const roles = join(root, 'checklist.md');
  write(roles, '### Roles\n\n| Role | Skills to load |\n|---|---|\n| Writer | `graphify`; `ponytail` |\n');
  const runDir = join(root, 'run');
  let message = '';
  try {
    execFileSync(process.execPath, [
      join(SKILL, 'scripts', 'supervisor.mjs'), 'start', '--spec', spec, '--run-dir', runDir, '--roles-file', roles,
    ], { encoding: 'utf8', env: { ...process.env, XDG_CONFIG_HOME: join(root, 'config') }, stdio: ['ignore', 'pipe', 'pipe'] });
    assert.fail('start expected to refuse');
  } catch (error) {
    message = `${error.stdout || ''}${error.stderr || ''}`;
  }
  assert.match(message, /task t1 role writer skill ponytail not installed/);
  assert.equal(existsSync(join(runDir, 'manifest.json')), false);
});

test('a restarted worker keeps the run roles file, and omits it when absent', () => {
  const root = fixture('delegate-role-skills-worker-');
  const runDir = join(root, 'run');
  const roles = join(root, 'checklist.md');
  write(roles, '### Roles\n');
  write(join(runDir, 'tasks.json'), JSON.stringify({ version: 'delegate-task-spec.v1', tasks: [] }));
  const context = (manifest) => {
    write(join(runDir, 'manifest.json'), JSON.stringify({ version: 'delegate-supervisor.v1', tasks: {}, ...manifest }));
    return createWorkerContext({ run: runDir, 'max-concurrency': '1' });
  };
  assert.equal(context({ rolesFile: roles }).manifest.rolesFile, roles);
  assert.equal('rolesFile' in context({}).manifest, false);
});
