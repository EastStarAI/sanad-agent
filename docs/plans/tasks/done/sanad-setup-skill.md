---
id: sanad-setup-skill
title: Sanad Setup Bundled Skill
status: done
gate: G2
created: 2026-12-18
branch: feat/sanad-setup-skill
---

# Sanad Setup Bundled Skill

## Goal

Ship `sanad-setup` as a product-bundled skill that guides an installed Sanad
Agent through installation/update, first-run personalization, durable user and
memory records, the agent's own browser profile and dedicated Google account,
connectors and MCP servers, skills installation, and end-to-end verification
of a newly configured capability.

## Locked Decisions and Scope

- Skill id is `sanad-setup`; source is `.agents/skills/sanad-setup`; it is
  added to `agent/bundled_skills.json` and embedded through
  `agent/tool/generate_bundled_skills.dart`, so every Agent Home reconciles it
  into `SANAD_HOME/skills`.
- The skill is written assuming the Connectors surface and its reviewed
  catalog exist in the installed product. It adds no runtime probing for
  whether connectors are present; a TODO comment at the top of `SKILL.md`
  asks for a review after the connectors feature (issue 546) merges.
- The skill owns installation and first-run setup for the installed product and
  does not refer to any developer installation skill.
- Both Connectors (user-driven directory with one-consent connection) and MCP
  servers are presented as the two setup routes; the user decides whether to
  act in the Client or ask the Agent. The Agent's direct executable capability
  is configuring MCP through the daemon.
- Connector suggestions are derived from the live catalog (or verified
  provider documentation) against the user's stated needs; the skill embeds
  no static connector list and never auto-installs or auto-connects.
- `SKILL.md` stays lean; detailed procedures live in bundled `references/`,
  including a reusable platform-playbook template, a complete Firecrawl
  worked example, and an appendable lessons list. Repository documentation is
  referenced by path and version, never copied.
- No secret value, account email, or private user data appears in the skill or
  its references.

## Gates

### G0 — Discovery
- [x] Confirm the bundled-skill pipeline: manifest validation, source
  directory rules, generated Dart output, bundle reconciliation, and release
  smoke expectations.
- [x] Confirm the connector catalog, deferred tool discovery, tool group,
  secret-vault, and MCP command contracts from the connector feature
  documentation.
- [x] Confirm which existing tests and QA documents assume exactly three
  bundled skills.

### G1 — Author the Skill
- [x] Write `SKILL.md` with triggers, boundaries, setup flows, next-turn
  semantics, verification steps, and deep-reference map.
- [x] Write `references/mcp-setup.md`, the playbook template and Firecrawl
  playbook, and `references/lessons.md`.
- [x] Add the license file and the `sanad-setup` manifest entry.
- [x] Regenerate `agent/lib/capabilities/skills/generated_bundled_skills.dart`.

### G2 — Verification and Documentation
- [x] Update bundled-skill tests and QA/release smoke expectations.
- [x] `fvm dart run tool/generate_bundled_skills.dart --check` passes.
- [x] Focused bundled-skill generator and manager tests pass.
- [x] `fvm dart analyze` passes for the touched agent package.
- [x] Review the final diff for secrets, stale references, and TODO placement.

## Acceptance Criteria

- [x] The manifest contains `sanad-setup` with `LICENSE.txt`, and the generator
  check reports the bundle in sync.
- [x] The generated bundle contains `sanad-setup/SKILL.md`, all reference
  files, and `LICENSE.txt`, and its file hashes match the repository sources.
- [x] Bundled-skill tests assert four bundled ids including `sanad-setup`.
- [x] The skill states the two setup routes, the daemon-owned MCP route, the
  next-turn activation rule, the same-turn caveat, and the verification rule
  that a real tool call is required.
- [x] The Firecrawl playbook covers account creation, key creation, secret
  handling, MCP installation, inspection, a real tool call, and cleanup.
- [x] No secret value, email address, or machine-specific runtime path is
  present in the tracked skill files.

## Definition of Done

- [x] Focused tests and analyzer pass with bounded output.
- [x] Owning QA documentation and release smoke checks reflect the new skill.
- [x] Work is committed on `feat/sanad-setup-skill` in the isolated worktree;
  nothing is pushed.
