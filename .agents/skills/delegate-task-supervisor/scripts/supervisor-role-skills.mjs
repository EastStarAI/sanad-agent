// Role skills: the agreed roles table is the source of the skills a role loads.
//
// The brief is the only channel an agent reads its instructions from, so the
// resolved list is written into it once, idempotently, and the agreement with
// the repository manifests is checked here instead of in each caller. A run
// without the roles file never calls into this module: nothing changes for a
// project that does not keep a roles table.

import { existsSync, readFileSync, statSync } from 'node:fs';
import { join } from 'node:path';

import { writeTextAtomic } from './supervisor-core.mjs';

export const ROLE_SKILLS_HEADING = '## Skills for this role';
// The two tracked manifests that record which role loads which skill. Either
// may be absent outside Sanad; agreement is checked only when one exists.
export const ROLE_MANIFEST_PATHS = ['agent/skill_roles.json', 'agent/external_skills.json'];

// One role spelling for the table, the spec, and the manifests: `Issue writer`,
// `issue-writer`, and `issue_writer` are the same role.
function normalizeRoleName(value) {
  return String(value ?? '').trim().toLowerCase().replace(/[-_]+/g, ' ').replace(/\s+/g, ' ');
}

/**
 * The `### Roles` table: the role in the first cell and the skill ids as the
 * backticked names of the second. Only that section is read; the other tables
 * of the same file (agents, providers, environments) are not roles.
 */
export function parseRolesTable(text) {
  const rows = new Map();
  let inRoles = false;
  for (const line of String(text ?? '').split(/\r?\n/)) {
    const heading = /^(#{1,6})\s+(.*)$/.exec(line.trim());
    if (heading) {
      inRoles = heading[1].length === 3 && normalizeRoleName(heading[2]) === 'roles';
      continue;
    }
    if (!inRoles) continue;
    const trimmed = line.trim();
    if (!trimmed.startsWith('|') || !trimmed.endsWith('|')) continue;
    const cells = trimmed.slice(1, -1).split('|').map((cell) => cell.trim());
    if (cells.length < 2) continue;
    const role = normalizeRoleName(cells[0]);
    // Skip the header and the separator row.
    if (!role || role === 'role' || /^[-: ]+$/.test(cells[0])) continue;
    const ids = [...cells[1].matchAll(/`([^`]+)`/g)]
      .map((match) => match[1].trim())
      .filter(Boolean);
    rows.set(role, [...new Set(ids)]);
  }
  return rows;
}

/** The ids of one role's row: exact name first, then a qualified name such as `Ops (Production)`. */
export function roleRowIds(rows, role) {
  const name = normalizeRoleName(role);
  if (rows.has(name)) return rows.get(name);
  for (const [rowName, ids] of rows) {
    if (rowName.startsWith(`${name} (`)) return ids;
  }
  return null;
}

/**
 * Where a skill is installed for a task: the workspace repository first (the
 * project's own skills), then the task's declared Home (the user-installed
 * ones). A task that needs a Home skill declares its Home; the caller's
 * environment is never a hidden search path.
 */
export function skillPath({ id, workspace, home = null }) {
  const candidates = [join(workspace, '.agents', 'skills', id, 'SKILL.md')];
  if (home) candidates.push(join(home, 'skills', id, 'SKILL.md'));
  for (const candidate of candidates) {
    try {
      if (existsSync(candidate) && statSync(candidate).isFile()) return candidate;
    } catch {
      // Unreadable candidate: the next location is still tried.
    }
  }
  return null;
}

/**
 * The union of the `roles` records that name this role in the repository
 * manifests, or `null` when the repository has neither file. A malformed
 * manifest is reported as an error instead of crashing the spec validation.
 */
export function manifestRoleSkills({ workspace, role }) {
  const wanted = normalizeRoleName(role);
  const ids = new Set();
  let found = false;
  for (const relative of ROLE_MANIFEST_PATHS) {
    const path = join(workspace, ...relative.split('/'));
    if (!existsSync(path)) continue;
    found = true;
    let data;
    try {
      data = JSON.parse(readFileSync(path, 'utf8'));
    } catch (error) {
      return { ids, error: `${relative} is not valid JSON: ${error.message}` };
    }
    for (const skill of data?.skills ?? []) {
      const roles = (skill?.roles ?? []).map(normalizeRoleName);
      if (skill?.id && roles.includes(wanted)) ids.add(skill.id);
    }
  }
  return found ? { ids } : null;
}

/**
 * One task's role: the table row, every skill it names resolved to an installed
 * file, and the row's agreement with the manifests when the repository has
 * them. Returns `{ skills }` or `{ error }`; the caller prefixes the task id.
 */
export function resolveRoleSkills({ role, workspace, home = null, text }) {
  const row = roleRowIds(parseRolesTable(text), role);
  const ids = row ? [...new Set(row)].sort() : [];
  if (ids.length === 0) {
    return { error: `role ${role} has no row in the roles table` };
  }
  const missing = ids.filter((id) => !skillPath({ id, workspace, home }));
  if (missing.length) {
    const searched = [join(workspace, '.agents', 'skills')];
    if (home) searched.push(join(home, 'skills'));
    return {
      error: `skill${missing.length === 1 ? '' : 's'} ${missing.join(', ')} not installed`
        + ` (looked in ${searched.join(' and ')})`,
    };
  }
  const manifests = manifestRoleSkills({ workspace, role });
  if (manifests?.error) {
    return { error: `role ${role} cannot be checked against the manifests: ${manifests.error}` };
  }
  if (manifests) {
    const table = [...ids].sort();
    const recorded = [...manifests.ids].sort();
    if (table.length !== recorded.length || table.some((id, index) => id !== recorded[index])) {
      return {
        error: `role ${role} row differs from the manifests:`
          + ` table [${table.join(', ')}] manifests [${recorded.join(', ')}]`,
      };
    }
  }
  return { skills: ids.map((id) => ({ id, path: skillPath({ id, workspace, home }) })) };
}

/** The brief section: the list first, then the directive to load and report it. */
export function roleSkillsSection(role, skills) {
  return [
    `${ROLE_SKILLS_HEADING} (${role})`,
    'Before any other step load every skill below (skill_load, or read the file when it is not listed) and follow it. Name the loaded skills in the report.',
    ...skills.map(({ id, path }) => `- ${id}: ${path}`),
  ].join('\n');
}

/**
 * Inserts the section at the end of a brief, or replaces the section an earlier
 * attempt wrote (from its heading to the next top-level heading). Pure, so the
 * idempotence is testable without touching a file.
 */
export function withRoleSkills(brief, role, skills) {
  const text = String(brief);
  const section = roleSkillsSection(role, skills);
  const lines = text.split('\n');
  const start = lines.findIndex((line) => line.startsWith(`${ROLE_SKILLS_HEADING} (`));
  if (start === -1) return `${text.replace(/\s*$/, '')}\n\n${section}\n`;
  let end = lines.length;
  for (let index = start + 1; index < lines.length; index += 1) {
    if (/^##\s/.test(lines[index])) {
      end = index;
      break;
    }
  }
  const merged = [...lines.slice(0, start), ...section.split('\n')];
  if (end < lines.length) merged.push('', ...lines.slice(end));
  return `${merged.join('\n').replace(/\s*$/, '')}\n`;
}

/** Writes the section into the brief; returns false when it was already current. */
export function writeRoleSkills(briefPath, role, skills) {
  const before = readFileSync(briefPath, 'utf8');
  const after = withRoleSkills(before, role, skills);
  if (after === before) return false;
  writeTextAtomic(briefPath, after);
  return true;
}
