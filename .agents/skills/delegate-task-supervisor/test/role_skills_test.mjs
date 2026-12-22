import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { mkdirSync, mkdtempSync, readFileSync, realpathSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join, resolve } from 'node:path';
import test from 'node:test';
import { fileURLToPath } from 'node:url';

// Role skills are the agreed roles table made executable: the supervisor reads
// one row per role, refuses a row it cannot honour, and writes the list into the
// brief once. These tests own that contract; the table format itself belongs to
// the coordinator's checklist.
import {
  ROLE_SKILLS_HEADING,
  manifestRoleSkills,
  parseRolesTable,
  resolveRoleSkills,
  withRoleSkills,
} from '../scripts/supervisor-role-skills.mjs';

const HERE = dirname(fileURLToPath(import.meta.url));
const SKILL = resolve(HERE, '..');

function fixture(prefix) {
  return realpathSync(mkdtempSync(join(tmpdir(), prefix)));
}

function write(path, content) {
  mkdirSync(dirname(path), { recursive: true });
  writeFileSync(path, content, 'utf8');
}

function rolesTable(rows) {
  return [
    '## Configuration tables',
    '',
    '### Roles',
    '',
    '| Role | Skills to load | Permission |',
    '|---|---|---|',
    ...rows.map(([role, ids]) => `| ${role} | ${ids.map((id) => `\`${id}\``).join('; ')} | own |`),
    '',
    '### Agents',
    '',
    '| Agent | How it runs |',
    '|---|---|',
    '| sanad | supervisor |',
    '',
  ].join('\n');
}

function install(skills) {
  for (const [root, id] of skills) write(join(root, '.agents', 'skills', id, 'SKILL.md'), `# ${id}\n`);
}

function installHome(home, ids) {
  for (const id of ids) write(join(home, 'skills', id, 'SKILL.md'), `# ${id}\n`);
}

function manifest(workspace, relative, skills) {
  write(
    join(workspace, ...relative.split('/')),
    `${JSON.stringify({ schema_version: 1, skills }, null, 1)}\n`,
  );
}

test('only the Roles table is read, with the backticked ids of its second cell', () => {
  const rows = parseRolesTable(rolesTable([
    ['Writer', ['graphify', 'ponytail', 'graphify']],
    ['Issue writer', ['sanad-contribution-triage']],
    ['Ops (Production)', ['sanad-deployment-operator']],
  ]));
  assert.deepEqual(rows.get('writer'), ['graphify', 'ponytail']);
  assert.deepEqual(rows.get('issue writer'), ['sanad-contribution-triage']);
  assert.deepEqual(rows.get('ops (production)'), ['sanad-deployment-operator']);
  // The Agents table below is not a roles table.
  assert.equal(rows.has('sanad'), false);
  assert.equal(rows.has('agent'), false);
});

test('a role resolves its workspace and Home skills and agrees with the manifests', () => {
  const root = fixture('delegate-role-skills-resolve-');
  const workspace = join(root, 'workspace');
  const home = join(root, 'home');
  install([[workspace, 'graphify']]);
  installHome(home, ['ponytail']);
  manifest(workspace, 'agent/skill_roles.json', [{ id: 'graphify', roles: ['writer'] }]);
  manifest(workspace, 'agent/external_skills.json', [{ id: 'ponytail', roles: ['writer'] }]);

  const text = rolesTable([['Writer', ['ponytail', 'graphify']]]);
  const resolved = resolveRoleSkills({ role: 'writer', workspace, home, text });
  assert.equal(resolved.error, undefined);
  assert.deepEqual(resolved.skills, [
    { id: 'graphify', path: join(workspace, '.agents', 'skills', 'graphify', 'SKILL.md') },
    { id: 'ponytail', path: join(home, 'skills', 'ponytail', 'SKILL.md') },
  ]);
  // Without a declared Home the Home skill is outside the task's reach.
  const noHome = resolveRoleSkills({ role: 'writer', workspace, text });
  assert.match(noHome.error, /ponytail not installed/);
  assert.match(noHome.error, /looked in .*\.agents\/skills\)$/);
});

test('a role with no row, an uninstalled skill, or a disagreeing row is refused', () => {
  const root = fixture('delegate-role-skills-refuse-');
  const workspace = join(root, 'workspace');
  install([[workspace, 'graphify']]);
  const text = rolesTable([['Writer', ['graphify']]]);

  assert.match(
    resolveRoleSkills({ role: 'reviewer', workspace, text }).error,
    /role reviewer has no row in the roles table/,
  );
  assert.match(
    resolveRoleSkills({ role: 'writer', workspace, text: rolesTable([['Writer', ['graphify', 'ponytail']]]) }).error,
    /skill ponytail not installed/,
  );

  manifest(workspace, 'agent/skill_roles.json', [{ id: 'graphify', roles: ['writer'] }]);
  manifest(workspace, 'agent/external_skills.json', [{ id: 'ponytail', roles: ['writer'] }]);
  assert.match(
    resolveRoleSkills({ role: 'writer', workspace, text }).error,
    /role writer row differs from the manifests: table \[graphify\] manifests \[graphify, ponytail\]/,
  );
  // A malformed manifest is a reported difference, not a crash.
  write(join(workspace, 'agent', 'external_skills.json'), '{not json');
  assert.match(
    resolveRoleSkills({ role: 'writer', workspace, text }).error,
    /cannot be checked against the manifests: agent\/external_skills\.json is not valid JSON/,
  );
});

test('manifests are read only when the repository has them', () => {
  const root = fixture('delegate-role-skills-manifests-');
  const workspace = join(root, 'workspace');
  mkdirSync(workspace, { recursive: true });
  assert.equal(manifestRoleSkills({ workspace, role: 'writer' }), null);
  manifest(workspace, 'agent/skill_roles.json', [{ id: 'graphify', roles: ['writer'] }]);
  assert.deepEqual([...manifestRoleSkills({ workspace, role: 'writer' }).ids], ['graphify']);
});

test('the brief section is appended once and then replaced, never duplicated', () => {
  const skills = [{ id: 'graphify', path: '/repo/.agents/skills/graphify/SKILL.md' }];
  const first = withRoleSkills('Do the work.\n', 'writer', skills);
  assert.match(first, /^Do the work\.\n\n## Skills for this role \(writer\)\n/);
  assert.match(first, /Before any other step load every skill below/);
  assert.match(first, /- graphify: \/repo\/\.agents\/skills\/graphify\/SKILL\.md/);
  assert.equal(withRoleSkills(first, 'writer', skills), first);

  const changed = [{ id: 'graphify', path: '/repo/.agents/skills/graphify/SKILL.md' }, { id: 'ponytail', path: '/home/skills/ponytail/SKILL.md' }];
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
    const tasks = validateSpec(JSON.parse(process.env.SPEC), null, { rolesFile: process.env.ROLES || null });
    process.stdout.write(JSON.stringify(tasks.map((task) => ({ id: task.id, roleSkills: task.roleSkills }))));
  `);
  const env = (spec, rolesFile) => ({ ...process.env, SPEC: JSON.stringify(spec), ROLES: rolesFile ?? '' });
  const run = (spec, rolesFile) => execFileSync(process.execPath, [probe], { encoding: 'utf8', env: env(spec, rolesFile) });
  const fails = (spec, rolesFile) => {
    try {
      run(spec, rolesFile);
      assert.fail('spec expected to be refused');
    } catch (error) {
      return `${error.stdout || ''}${error.stderr || ''}`;
    }
  };
  return { run, fails };
}

test('validating a spec writes the role list into the brief exactly once', () => {
  const root = fixture('delegate-role-skills-spec-');
  const workspace = join(root, 'workspace');
  const brief = join(root, 'brief.md');
  write(brief, 'Do the work.\n');
  install([[workspace, 'graphify'], [workspace, 'sanad-agentic-developer']]);
  manifest(workspace, 'agent/skill_roles.json', [
    { id: 'graphify', roles: ['writer'] },
    { id: 'sanad-agentic-developer', roles: ['writer'] },
  ]);
  const rolesFile = join(root, 'checklist.md');
  write(rolesFile, rolesTable([['Writer', ['graphify', 'sanad-agentic-developer']]]));
  const spec = {
    tasks: [{
      id: 't1',
      implementer: 'claude',
      workspace,
      command: 'claude',
      args: ['--brief', brief, '--cd', workspace, '--out-dir', join(root, 'out')],
      role: 'writer',
    }],
  };
  const { run, fails } = specProbe(root);
  const first = JSON.parse(run(spec, rolesFile));
  assert.deepEqual(first[0].roleSkills.map((skill) => skill.id), ['graphify', 'sanad-agentic-developer']);
  const briefAfterFirst = readFileSync(brief, 'utf8');
  assert.equal(briefAfterFirst.match(new RegExp(ROLE_SKILLS_HEADING, 'g')).length, 1);

  // Submitting the same spec again is a retry, not a second section.
  run(spec, rolesFile);
  assert.equal(readFileSync(brief, 'utf8'), briefAfterFirst);

  // No roles file: no list, no brief write, today's behaviour.
  write(brief, 'Do the work.\n');
  assert.deepEqual(JSON.parse(run(spec, null))[0].roleSkills, null);
  assert.equal(readFileSync(brief, 'utf8'), 'Do the work.\n');

  assert.match(
    fails({ tasks: [{ ...spec.tasks[0], role: 'reviewer' }] }, rolesFile),
    /task t1 role reviewer has no row in the roles table/,
  );
});

test('start keeps the roles file in the manifest and refuses an unsatisfiable row', (t) => {
  const root = fixture('delegate-role-skills-start-');
  const env = { ...process.env, XDG_CONFIG_HOME: join(root, 'config') };
  const implementer = join(root, 'implementer.mjs');
  write(implementer, `
    import {mkdirSync, writeFileSync} from 'node:fs';
    import {dirname} from 'node:path';
    const [delay, resultPath] = process.argv.slice(2);
    mkdirSync(dirname(resultPath), {recursive:true});
    setTimeout(() => {
      writeFileSync(resultPath, JSON.stringify({status:'completed', exitCode:0}));
      process.exit(0);
    }, Number(delay));
  `);
  const brief = join(root, 'brief.md');
  write(brief, 'first brief\n');
  const spec = join(root, 'tasks.json');
  write(spec, JSON.stringify({
    tasks: [{
      id: 't1',
      implementer: 'opencode',
      workspace: root,
      command: process.execPath,
      args: [implementer, '100', join(root, 'out', 'result.json'), '--brief-file', brief],
      resultPath: join(root, 'out', 'result.json'),
      timelinePath: join(root, 'out', 'events.jsonl'),
      timelineFormat: 'jsonl',
      role: 'writer',
    }],
  }));
  install([[root, 'graphify']]);
  const rolesFile = join(root, 'checklist.md');
  write(rolesFile, rolesTable([['Writer', ['graphify']]]));
  const runDir = join(root, 'run');
  const supervisor = join(SKILL, 'scripts', 'supervisor.mjs');

  // A row naming a skill installed nowhere the task can see refuses the whole
  // spec before a run exists (and before the brief is touched).
  const badSpec = join(root, 'bad-tasks.json');
  write(badSpec, readFileSync(spec, 'utf8'));
  write(rolesFile, rolesTable([['Writer', ['graphify', 'ponytail']]]));
  let message = '';
  try {
    execFileSync(process.execPath, [
      supervisor, 'start', '--spec', badSpec, '--run-dir', join(root, 'bad-run'), '--roles-file', rolesFile,
    ], { encoding: 'utf8', env, stdio: ['ignore', 'pipe', 'pipe'] });
    assert.fail('start expected to refuse');
  } catch (error) {
    message = `${error.stdout || ''}${error.stderr || ''}`;
  }
  assert.match(message, /task t1 skill ponytail not installed/);
  assert.equal(readFileSync(brief, 'utf8'), 'first brief\n');

  write(rolesFile, rolesTable([['Writer', ['graphify']]]));
  const start = JSON.parse(execFileSync(process.execPath, [
    supervisor, 'start', '--spec', spec, '--run-dir', runDir, '--roles-file', rolesFile, '--verify-sec', '5',
  ], { encoding: 'utf8', env }));
  assert.ok(start.supervisorPid > 0);
  t.after(() => {
    execFileSync(process.execPath, [supervisor, 'close', '--run', runDir, '--wait'], {
      encoding: 'utf8', env, timeout: 10_000, stdio: ['ignore', 'pipe', 'pipe'],
    });
  });
  // The worker rewrites the manifest from scratch; the run-level option survives it.
  assert.equal(JSON.parse(readFileSync(join(runDir, 'manifest.json'), 'utf8')).rolesFile, rolesFile);
});
