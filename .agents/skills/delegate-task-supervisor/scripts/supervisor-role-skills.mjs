// Role skills: the agreed roles table is the source of the skills a role loads.
// The brief is the only channel the agent reads, so the list is written there
// once, after the whole batch is admitted; manifest agreement is checked here
// instead of by each caller. Without the roles file nothing here is called.

import { readFileSync, statSync } from 'node:fs';
import { join } from 'node:path';

import { writeTextAtomic } from './supervisor-core.mjs';

export const ROLE_SKILLS_HEADING = '## Skills for this role';
// Either may be absent outside Sanad: agreement is checked only when one exists.
const ROLE_MANIFESTS = ['agent/skill_roles.json', 'agent/external_skills.json'];

// `Issue writer`, `issue-writer`, and `issue_writer` are the same role.
function normalizeRoleName(value) {
  return String(value ?? '').trim().toLowerCase().replace(/[-_]+/g, ' ').replace(/\s+/g, ' ');
}

/** The `### Roles` table: role in the first cell, sorted backticked skill ids in the second. */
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
    const role = normalizeRoleName(cells[0]);
    if (cells.length < 2 || !role || role === 'role' || /^[-: ]+$/.test(cells[0])) continue;
    const ids = new Set([...cells[1].matchAll(/`([^`]+)`/g)].map((match) => match[1].trim()).filter(Boolean));
    rows.set(role, [...ids].sort());
  }
  return rows;
}

/** One role's ids: exact name first, then a qualified name such as `Ops (Production)`. */
function roleRowIds(rows, role) {
  const name = normalizeRoleName(role);
  if (rows.has(name)) return rows.get(name);
  for (const [rowName, ids] of rows) {
    if (rowName.startsWith(`${name} (`)) return ids;
  }
  return null;
}

// The workspace repository first (project skills), then the task's declared
// Home (user skills); the caller's environment is never a hidden search path.
function installedSkill(id, workspace, home) {
  const candidates = [join(workspace, '.agents', 'skills', id, 'SKILL.md')];
  if (home) candidates.push(join(home, 'skills', id, 'SKILL.md'));
  for (const candidate of candidates) {
    try {
      if (statSync(candidate).isFile()) return candidate;
    } catch {
      // Missing or unreadable: the next location still applies.
    }
  }
  return null;
}

// The union of the `roles` records naming this role, or null when the
// repository has neither manifest. A malformed shape is an error, never a
// crash: the one-line refusal is the contract.
function manifestRoleSkills(workspace, role) {
  const wanted = normalizeRoleName(role);
  const ids = new Set();
  let found = false;
  for (const relative of ROLE_MANIFESTS) {
    let data;
    try {
      data = JSON.parse(readFileSync(join(workspace, ...relative.split('/')), 'utf8'));
    } catch (error) {
      if (error?.code === 'ENOENT') continue;
      return { error: `${relative} is not readable JSON: ${error.message}` };
    }
    found = true;
    if (!Array.isArray(data?.skills)) return { error: `${relative} must contain a skills array` };
    for (const skill of data.skills) {
      if (skill?.roles != null && !Array.isArray(skill.roles)) {
        return { error: `${relative} has a non-list roles record for ${skill?.id ?? 'a skill'}` };
      }
      if (skill?.id && (skill.roles ?? []).map(normalizeRoleName).includes(wanted)) ids.add(skill.id);
    }
  }
  return found ? { ids: [...ids].sort() } : null;
}

/**
 * One task's role: the table row, each named skill resolved once, and the
 * row's agreement with the manifests. Returns `{ skills }` or `{ error }`;
 * the caller prefixes the task id.
 */
export function resolveRoleSkills({ role, workspace, home = null, rows }) {
  const ids = roleRowIds(rows, role);
  if (!ids || ids.length === 0) return { error: `role ${role} has no row in the roles table` };
  const skills = ids.map((id) => ({ id, path: installedSkill(id, workspace, home) }));
  const missing = skills.filter((skill) => !skill.path).map((skill) => skill.id);
  if (missing.length) {
    const searched = [join(workspace, '.agents', 'skills')];
    if (home) searched.push(join(home, 'skills'));
    const plural = missing.length === 1 ? '' : 's';
    return {
      error: `role ${role} skill${plural} ${missing.join(', ')} not installed`
        + ` (looked in ${searched.join(' and ')})`,
    };
  }
  const manifests = manifestRoleSkills(workspace, role);
  if (manifests?.error) {
    return { error: `role ${role} cannot be checked against the manifests: ${manifests.error}` };
  }
  const differs = manifests && (ids.length !== manifests.ids.length
    || ids.some((id, index) => id !== manifests.ids[index]));
  if (differs) {
    return {
      error: `role ${role} row differs from the manifests:`
        + ` table [${ids.join(', ')}] manifests [${manifests.ids.join(', ')}]`,
    };
  }
  return { skills };
}

/** The brief section: the list first, then the directive to load and report it. */
export function roleSkillsSection(role, skills) {
  return [
    `${ROLE_SKILLS_HEADING} (${role})`,
    'Before any other step load every skill below (skill_load, or read the file when it is not listed) and follow it. Name the loaded skills in the report.',
    ...skills.map(({ id, path }) => `- ${id}: ${path}`),
  ].join('\n');
}

// Replaces the section an earlier attempt wrote (heading to the next top-level
// heading) or appends it. Pure, so idempotence is testable without a file.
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
