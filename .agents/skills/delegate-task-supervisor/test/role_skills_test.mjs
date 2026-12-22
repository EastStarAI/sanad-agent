import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { mkdirSync, mkdtempSync, readFileSync, realpathSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join, resolve } from 'node:path';
import test from 'node:test';
import { fileURLToPath } from 'node:url';

// Role skills are the agreed roles table made executable: the supervisor reads
// one row per role, refuses a row it cannot honour, and requires the brief to
// carry the role's load-first block - it never writes a caller's brief.
import { missingRoleSkillsBlock, resolveRoleSkills } from '../scripts/supervisor-role-skills.mjs';
import { createWorkerContext } from '../scripts/supervisor-worker/context.mjs';

const SKILL = resolve(dirname(fileURLToPath(import.meta.url)), '..');
// The exact block is a contract with the coordinator, so the test spells it out.
const DIRECTIVE = 'Before any other step load every skill below (skill_load, or read the file when it is not listed) and follow it. Name the loaded skills in the report.';
const block = (role, skills) => [`## Skills for this role (${role})`, DIRECTIVE, ...skills.map((skill) => `- ${skill.id}: ${skill.path}`)].join('\n');
const skillAt = (workspace, id) => ({ id, path: join(workspace, '.agents', 'skills', id, 'SKILL.md') });

const fixture = (prefix) => realpathSync(mkdtempSync(join(tmpdir(), prefix)));
function write(path, content) {
  mkdirSync(dirname(path), { recursive: true });
  writeFileSync(path, content, 'utf8');
}
const install = (root, ids) => ids.forEach((id) => write(join(root, '.agents', 'skills', id, 'SKILL.md'), `# ${id}\n`));
const manifest = (workspace, relative, skills) => write(join(workspace, ...relative.split('/')), `${JSON.stringify({ schema_version: 1, skills })}\n`);
const rows = (entries) => new Map(entries.map(([role, ids]) => [role.trim().toLowerCase().replace(/[-_]+/g, ' '), [...ids].sort()]));

test('a role resolves workspace and Home skills, and agrees with the manifests', () => {
  const root = fixture('delegate-role-skills-resolve-');
  const workspace = join(root, 'workspace');
  const home = join(root, 'home');
  install(workspace, ['graphify']);
  write(join(home, 'skills', 'ponytail', 'SKILL.md'), '# ponytail\n');
  manifest(workspace, 'agent/skill_roles.json', [{ id: 'graphify', roles: ['writer'] }]);
  manifest(workspace, 'agent/external_skills.json', [{ id: 'ponytail', roles: ['writer'] }]);
  const table = rows([['writer', ['ponytail', 'graphify']]]);

  assert.deepEqual(resolveRoleSkills({ role: 'writer', workspace, home, rows: table }), {
    skills: [skillAt(workspace, 'graphify'), { id: 'ponytail', path: join(home, 'skills', 'ponytail', 'SKILL.md') }],
  });
  // Without a declared Home the Home skill is out of reach; a qualified row is the same role.
  assert.match(resolveRoleSkills({ role: 'writer', workspace, rows: table }).error, /^role writer skill ponytail not installed/);
  assert.match(resolveRoleSkills({ role: 'ops', workspace, rows: rows([['Ops (Production)', ['ops-kit']]]) }).error, /^role ops skill ops-kit not installed/);
  assert.match(resolveRoleSkills({ role: 'reviewer', workspace, rows: table }).error, /^role reviewer has no row/);
});

test('a malformed manifest entry is refused even when a valid entry matches', () => {
  const root = fixture('delegate-role-skills-manifest-');
  const workspace = join(root, 'workspace');
  install(workspace, ['graphify']);
  const table = rows([['writer', ['graphify']]]);
  const matching = { id: 'graphify', roles: ['writer'] };
  const cases = [
    ['{not json', /agent\/skill_roles\.json is not readable JSON/],
    ['{"skills": "graphify"}', /agent\/skill_roles\.json must contain a skills array/],
    [JSON.stringify({ skills: [{ id: 'graphify', roles: 'writer' }] }), /malformed entry for graphify/],
    [JSON.stringify({ skills: [matching, { id: null, roles: ['writer'] }] }), /malformed entry/],
    [JSON.stringify({ skills: [matching, { id: 'ponytail', roles: [] }] }), /malformed entry for ponytail/],
    [JSON.stringify({ skills: [matching, { id: 'ponytail', roles: [''] }] }), /malformed entry for ponytail/],
  ];
  for (const [content, expected] of cases) {
    write(join(workspace, 'agent', 'skill_roles.json'), content);
    assert.match(resolveRoleSkills({ role: 'writer', workspace, rows: table }).error, expected, content);
  }
  manifest(workspace, 'agent/skill_roles.json', [matching]);
  manifest(workspace, 'agent/external_skills.json', [{ id: 'ponytail', roles: ['writer'] }]);
  assert.match(
    resolveRoleSkills({ role: 'writer', workspace, rows: table }).error,
    /^role writer row differs from the manifests: table \[graphify\] manifests \[graphify, ponytail\]$/,
  );
});

test('the canonical block is accepted only as complete lines at the end of the brief', () => {
  const skills = [skillAt('/repo', 'graphify'), { id: 'ponytail', path: '/home/skills/ponytail/SKILL.md' }];
  const full = block('writer', skills);
  assert.equal(missingRoleSkillsBlock(`Task.\n\n${full}\n`, 'writer', skills), null);
  // CRLF is normalised before the check.
  assert.equal(missingRoleSkillsBlock(`Task.\r\n${full.replace(/\n/g, '\r\n')}\r\n`, 'writer', skills), null);
  assert.equal(missingRoleSkillsBlock(`Task.\n\n\`\`\`text\n${full}\n\`\`\`\n`, 'writer', skills), full);
  // Missing, partial, reordered, or id-only text is a miss, and the repair is exact.
  const [heading, directive, ...lines] = full.split('\n');
  for (const brief of ['Task.\n', `${heading}\n`, [heading, directive, ...lines.reverse()].join('\n'), 'Load graphify before work.\n']) {
    assert.equal(missingRoleSkillsBlock(brief, 'writer', skills), full);
  }
});

function specProbe(root) {
  const probe = join(root, 'validate.mjs');
  write(probe, `const { validateSpec } = await import(${JSON.stringify(join(SKILL, 'scripts', 'supervisor-spec.mjs'))});
    const tasks = validateSpec(JSON.parse(process.env.SPEC), process.env.EXISTING ? JSON.parse(process.env.EXISTING) : null, { rolesFile: process.env.ROLES || null });
    process.stdout.write(JSON.stringify(tasks.map((task) => ({ id: task.id, role: task.role, hasRoleSkills: 'roleSkills' in task }))));`);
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

const claudeTask = (id, brief, workspace, extra = {}) => ({
  id,
  implementer: 'claude',
  workspace,
  command: 'claude',
  args: ['--brief', brief, '--cd', workspace, '--out-dir', join(workspace, '..', `out-${id}`)],
  ...extra,
});

test('intake is read-only: the brief must already carry the block', () => {
  const root = fixture('delegate-role-skills-intake-');
  const workspace = join(root, 'workspace');
  const brief = join(root, 'brief.md');
  install(workspace, ['graphify']);
  const roles = join(root, 'checklist.md');
  write(roles, '### Roles\n\n| Role | Skills to load |\n|---|---|\n| Writer | `graphify` |\n');
  const task = claudeTask('a1', brief, workspace, { role: 'writer' });
  const skills = [skillAt(workspace, 'graphify')];
  const { run, fails } = specProbe(root);

  // A complete block is accepted and the brief is byte for byte unchanged.
  write(brief, `Task A.\n\n${block('writer', skills)}\n`);
  const before = readFileSync(brief, 'utf8');
  const admitted = JSON.parse(run({ tasks: [task] }, { roles }));
  assert.equal(admitted[0].hasRoleSkills, false);
  assert.equal(readFileSync(brief, 'utf8'), before);

  // A missing or partial block is refused with the exact repair, and no write.
  for (const content of ['Task A.\n', `Task A.\n\n${block('writer', skills).split('\n')[0]}\n`]) {
    write(brief, content);
    const message = fails({ tasks: [task] }, { roles });
    assert.match(message, /task a1 brief is missing the load-first block for role writer; add exactly /);
    assert.ok(message.includes(JSON.stringify(block('writer', skills))), message);
    assert.equal(readFileSync(brief, 'utf8'), content);
  }
});

test('boundaries: foreign brief, remote, opaque relay, opt-out, no read without a role', () => {
  const root = fixture('delegate-role-skills-boundary-');
  const workspace = join(root, 'workspace');
  const other = join(root, 'other');
  mkdirSync(other, { recursive: true });
  const brief = join(root, 'brief.md');
  install(workspace, ['graphify']);
  write(brief, 'Task.\n');
  const roles = join(root, 'checklist.md');
  write(roles, '### Roles\n\n| Role | Skills to load |\n|---|---|\n| Writer | `graphify` |\n');
  const { run, fails } = specProbe(root);

  // A brief already owned by another task is refused before the role check.
  const existing = { a1: { id: 'a1', workspace, spawnCwd: workspace, briefPath: brief, resultPath: join(root, 'out-a1', 'result.json'), timelinePath: join(root, 'out-a1', 'events.jsonl') } };
  assert.match(fails({ tasks: [claudeTask('a2', brief, other, { role: 'writer' })] }, { roles, existing }), /belongs to task a1 \(brief/);

  // The target device cannot see the caller's skill paths.
  const remote = {
    id: 'r1', implementer: 'sanad', workspace: root, command: 'sanad-client', role: 'writer',
    args: ['-d', 'device-1', 'run', '--workspace', 'ws-1', '--brief-file', brief, '--session', 's1', '--events', '--json'],
  };  assert.match(fails({ tasks: [remote] }, { roles }), /task r1 is remote: role skills are resolved on the caller's machine/);

  // An opaque relay has no readable brief to check.
  const opaque = { id: 'o1', implementer: 'opencode', workspace, command: process.execPath, args: [], role: 'writer' };
  assert.match(fails({ tasks: [opaque] }, { roles }), /task o1 opencode task has no readable brief/);

  // Without the option a role task is accepted, with no stored role skills.
  const plain = JSON.parse(run({ tasks: [{ ...claudeTask('a1', brief, workspace, { role: 'writer' }) }] }));
  assert.equal(plain[0].role, 'writer');
  assert.equal(plain[0].hasRoleSkills, false);

  // A role-less submission does not even read the roles file: this path is absent.
  assert.equal(JSON.parse(run({ tasks: [claudeTask('a1', brief, workspace)] }, { roles: join(root, 'absent.md') }))[0].role, null);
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
