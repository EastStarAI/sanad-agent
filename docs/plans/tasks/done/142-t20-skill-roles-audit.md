---
base_branch: plan/142-agentic-workflow
merge_into: plan/142-agentic-workflow
estimate_lines: 100
estimate_time: 90m
---

# Task 142 T20 — Skill roles audit

> Superseded by D59: a role's skills now come from the agreed roles table copied into its brief; the manifests only check agreement where a project tracks them. The evidence in this record is unchanged.

## Goal

Every skill in the repository records, once and agreed with the owner, which roles load it; that record is the
single source the roles table and role briefs load skills from; and the skill(s) no role loads are removed with
no dangling references.

## Locked decisions and scope

- Plan 142: D3 (Planner and Coordinator roles), D20 (role skills and least effort), D24 (general tester),
  D29 (coordinator boundary), D35 (every repository skill names its roles; a skill no role loads is removed;
  roles table and briefs load only from that record), T20; D1 (no tracker product, identifier or endpoint in
  repository text), D33 (no hard-coded language), D34 (reuse before writing).
- Depends on T10 (already on the base branch before G0): reuse T10's roles-record location — a skill's roles are
  recorded once in a tracked manifest entry's `roles` list. T10 records `ponytail` in
  `agent/external_skills.json` (`roles: [study, critic, writer, reviewer, tester]`). T20 records repository
  skills in the same manifest-entry shape: one tracked manifest `agent/skill_roles.json` (`schema_version: 1`,
  `skills[]` entries `id`, `source`, `roles`), one entry per skill folder in `.agents/skills/`.
  `agent/bundled_skills.json` stays product-only (no `roles` field).
- Bundled skills are product features for end users and carry a user-facing role; they are never removed or
  moved because no development role loads them. Bundled (`agent/bundled_skills.json`): `skill-creator`,
  `find-skills`, `agent-browser`, `sanad-orchestrator`, `sanad-planner`, `sanad-delegate`,
  `delegate-task-supervisor`, `sanad-setup`.
- Roles vocabulary (owner-approved table values): `study`, `critic`, `writer`, `reviewer`, `tester`,
  `planner`, `coordinator`, `merge`, `browser`, `issue writer`, `user-facing`, `operator/user`. Recorded roles
  are a subset of that approved table; no role is invented in G1.
- **Owner approval (2026-12-20, closes the G0 approval gate):** the audit table below is approved as written;
  delete `.agents/skills/sanad-subagent-developer` (plus every active reference to it; leave historical
  `docs/plans/**` records untouched; record the private parent symlink for later cleanup, do not edit the
  parent repo); `graphify`'s recorded roles are `study`, `writer`, `reviewer` (T19 runs in parallel and rewrites
  the graphify skill folder — do not edit its files; mirror the external-manifest shape T10 landed).
- Removal: only the owner-approved skill `sanad-subagent-developer`; delete it, leave no stub, redirect skill,
  or compatibility copy, and leave historical `docs/plans/**` records untouched. A whole-tree scan for its
  slug and display name (`Sanad Subagent Developer`) must update every active reference found to the retained
  owner (`sanad-agentic-developer` / `sanad-pull-request-lifecycle`).
- Orchestrator skill: the load directive is updated to say the roles table and briefs load skills only from the
  recorded roles lists (repository `agent/skill_roles.json` and T10's `agent/external_skills.json`) and never
  write a role list of their own; point to the record, do not copy the table into every skill.
- Extra owner scope (2026-12-20): in the supervisor tool, the bootstrap hint that says to install with
  `install-sanad` points to `sanad-setup` instead —
  `.agents/skills/delegate-task-supervisor/scripts/bootstrap.mjs` (the `check` hint texts),
  `.agents/skills/delegate-task-supervisor/SKILL.md` (the `check`/bootstrap guidance), and
  `.agents/skills/delegate-task-supervisor/test/bootstrap_test.mjs` (the hint assertions). `delegate-task-supervisor`
  is bundled, so regenerate `agent/lib/capabilities/skills/generated_bundled_skills.dart` and run its focused
  tests in the same gate. Do not rewrite `install-sanad` itself (G4 owner-approved exit supersedes this hint
  retarget).
- New owner-approved scope (2026-12-20): `install-sanad` skill leaves the repository (an owner copy already
  exists outside it). Move only these two pieces into their owners: safe developer-checkout update (fetch,
  `pull --ff-only`, stop on dirty work, never `sanad update` on a checkout) → `docs/operations/developer_guide.md`;
  safety lines (Add-device complete command = single-use token, consent wording; never scan the whole home
  directory; never reset/clean/stash a dirty repo) → `.agents/skills/sanad-setup/SKILL.md` Boundaries. Do NOT
  move the Google Cloud free-tier route (owner rejected it) and drop evals/openai.yaml. Retarget every active
  reference to `sanad-setup` (README.md:60-64, README.ar.md:70-73, supervisor SKILL.md/bootstrap/test, any other
  hit); delete `.agents/skills/install-sanad/` and its `agent/skill_roles.json` entry; leave `grep -rn
  install-sanad` outside `docs/plans/**` at zero.
- Machine roles table (`coordinator/config.md`) and briefs are not repository files: the coordinator syncs them
  on the owner's direct order after G1. Sync the machine roles table naming (`sanad-client-tester` →
  `sanad-tester`, critic row) only where it lives in this repository; the machine roles table itself is
  outside the repository (no tracked copy exists). Update the stale tracked naming found in active docs
  (`docs/qa_maintenance/MOC.md` "Client Tester-owned" → "Sanad Tester-owned") and record the machine-table
  sync as a follow-up.
- Out of scope: private parent-repo local skills (deployment operator, local-stack operator, project manager,
  server maintenance, n8n updater); companion-repository symlink cleanup (T15); T19 Graphify refresh (this task
  only records Graphify's owner roles and does not edit the graphify skill folder); `install-sanad` rewrite;
  other skill content changes; installing or updating external skills.
- A bundled skill changed by this task (`sanad-orchestrator`, `delegate-task-supervisor`, and `sanad-setup` in
  G4) regenerates `agent/lib/capabilities/skills/generated_bundled_skills.dart` with
  `agent/tool/generate_bundled_skills.dart` and passes
  `agent/test/tool/generate_bundled_skills_test.dart` in the same gate.

## Owner-approved audit table (2026-12-20)

Bundled skills (8) are shipped product features for end users; they carry a **user-facing** role and are never
removed merely because no development role loads them. Rows marked "(owner)" use the owner's choice; other
rows are approved as proposed.

| Skill | Path | Bundled to users? | Who/what references it today (file:line, briefs, roles table) | Approved roles | Keep / remove / merge | Reason |
|---|---|---|---|---|---|---|
| agent-browser | `.agents/skills/agent-browser` | yes | `agent/bundled_skills.json:30`; roles table Browser row (`coordinator/config.md:17`); `jev-dual-brain-automation/SKILL.md:87`; `sanad-setup/SKILL.md:90`; `sanad-agentic-developer/references/local-macos-auth-login.md:31` | browser; tester (on demand); user-facing (bundled) | keep | Bundled product feature + Browser role skill; tester's Jev path names it. |
| delegate-task-supervisor | `.agents/skills/delegate-task-supervisor` | yes | `agent/bundled_skills.json:62`; roles table Agents row (`config.md:24`); `sanad-orchestrator/SKILL.md:8,52,92`; `sanad-delegate/SKILL.md:12,37,202,375`; `docs/operations/user_guide.md:551`; `docs/agent_engine/capability_runtime.md:209` | coordinator (delegation mechanics); user-facing (bundled) | keep | Coordinator's delegation mechanics owner; also bundled. |
| find-skills | `.agents/skills/find-skills` | yes | `agent/bundled_skills.json:22`; `.github/workflows/release.yml:728,995`; `agent/test/capabilities/skills/bundled_skill_manager_test.dart:213`; `docs/operations/user_guide.md:550`; `docs/agent_engine/capability_runtime.md:208` | user-facing (bundled) | keep | Bundled product feature for end users; no development role needed. |
| graphify | `.agents/skills/graphify` | no | `AGENTS.md:187-199`; task-file graph maintenance (`graphify update .`); kept/updated by T19 | study, writer, reviewer (owner) | keep | Owner choice 2026-12-20; T19 updates the tool/skill and guidance. |
| install-sanad | `.agents/skills/install-sanad` | no | `delegate-task-supervisor/scripts/bootstrap.mjs:268` (bootstrap hint; owner-directed to `sanad-setup`); `delegate-task-supervisor/SKILL.md:33`; `delegate-task-supervisor/test/bootstrap_test.mjs:44` | operator/user (install, update); coordinator on demand (bootstrap hint) | keep | Public user-facing install/update guide. |
| jev-dual-brain-automation | `.agents/skills/jev-dual-brain-automation` | no | `sanad-tester/SKILL.md:35`; `sanad-tester/references/jev-conversation-automation.md:3,55`; `decision-layer-routing.md:87`; `sanad-tester/scripts/sanad_conversation_workflow.py:27`; `scripts/decision_layer/bridge.py:35`; `tests/test_skill_contract.py:114,185` | tester (on demand) | keep | Tester's Jev automation dependency; tester scripts import its `scripts/` directly. |
| sanad-agentic-developer | `.agents/skills/sanad-agentic-developer` | no | roles table Writer row (`config.md:13`); writer brief (`write-142-t11-general-tester/brief.md:5`); `sanad-orchestrator/SKILL.md:10,46,93`; `sanad-subagent-developer/SKILL.md:17`; `sanad-planner/SKILL.md:86`; `sanad-tester/references/agent-cli.md:5` | writer; coordinator (on demand, §8; historical — now `SKILL.md` §5); planner (§2 reference) | keep | Writer's development SOP and owner of the task-plan contract (§2). |
| sanad-contribution-triage | `.agents/skills/sanad-contribution-triage` | no | roles table Issue writer row (`config.md:18`); `scripts/community/validate_governance.rb:103`; `docs/operations/community_governance.md:71`; `docs/qa_maintenance/community_governance_qa.md:17` | issue writer | keep | Role skill for the Issue writer role; governance validation checks it. |
| sanad-delegate | `.agents/skills/sanad-delegate` | yes | `agent/bundled_skills.json:54`; `config.md:68` (Coordinator); `sanad-orchestrator/SKILL.md:8,54,92`; `docs/operations/user_guide.md:551`; `docs/agent_engine/capability_runtime.md:209` | coordinator (CLI semantics, compaction); user-facing (bundled) | keep | Coordinator's `sanad run`/session semantics; also bundled. |
| sanad-orchestrator | `.agents/skills/sanad-orchestrator` | yes | `agent/bundled_skills.json:38`; `config.md:65` (Coordinator); `config.md:7`, `README.md:7` (read first); `sanad-planner/SKILL.md:40,98` (badge/link contract cross-ref) | coordinator (owner) | keep | Coordinator role SOP; bundled; planner references its §3 badge contract. |
| sanad-planner | `.agents/skills/sanad-planner` | yes | `agent/bundled_skills.json:46`; `sanad-orchestrator/SKILL.md:91`; `config.md:66`; `README.md:7` (read when creating a Decision card) | planner (owner); coordinator (reference, §8; historical — now `SKILL.md` §5) | keep | Planner role skill; bundled; coordinator reuses its card/Decision templates. |
| sanad-pull-request-lifecycle | `.agents/skills/sanad-pull-request-lifecycle` | no | roles table Writer + Merge rows (`config.md:13,15`); writer brief (`write-142-t11-general-tester/brief.md:5`); `sanad-orchestrator/SKILL.md:46,76,93`; `sanad-repository-maintainer/SKILL.md:58`; `sanad-subagent-developer/SKILL.md:50`; `validate_governance.rb:103` | writer; merge; coordinator (on demand, §8; historical — now `SKILL.md` §5) | keep | Delivery SOP for writer and merge roles. |
| sanad-pull-request-review | `.agents/skills/sanad-pull-request-review` | no | roles table Reviewer row (`config.md:14`); reviewer brief (`review-142-t11-general-tester/brief.md:4`); critic briefs (`critic-142-t11-tester/brief.md:1`); `sanad-orchestrator/SKILL.md:94`; `validate_governance.rb:103` | reviewer; critic | keep | Review SOP; design critics load it for rigor. |
| sanad-reference-grounding | `.agents/skills/sanad-reference-grounding` | no | roles table Study row (`config.md:12`, "when references help"); own `agents/openai.yaml:4`; T10 draft G3 amends it in place | study (when references help) | keep | Study's reference-evidence workflow; T10 amends it rather than replacing it. |
| sanad-repository-maintainer | `.agents/skills/sanad-repository-maintainer` | no | roles table Merge + Issue writer rows (`config.md:15,18`); `sanad-orchestrator/SKILL.md:94`; `sanad-pull-request-lifecycle/references/release-delivery.md:9`; `docs/operations/community_governance.md:71`; `docs/qa_maintenance/community_governance_qa.md:17`; `validate_governance.rb:112-120` | merge; issue writer; coordinator (on demand, §8; historical — now `SKILL.md` §5) | keep | Maintainer/merge procedure; governance validation checks its boundaries. |
| sanad-setup | `.agents/skills/sanad-setup` | yes | `agent/bundled_skills.json:71`; `.github/workflows/release.yml:736-738,1003-1005`; `agent/test/capabilities/skills/bundled_skill_manager_test.dart:219`; `docs/agent_engine/capability_runtime.md:208`; `docs/qa_maintenance/bundled_product_skills_qa.md:19` | user-facing (bundled) | keep | Bundled product feature: first-run setup, connectors, MCP, memory. |
| sanad-subagent-developer | `.agents/skills/sanad-subagent-developer` | no | No active slug reference; display-name reference at `delegate-task-supervisor/SKILL.md:19` ("Sanad Subagent Developer", removed in G2); private parent symlink `desktop-agent/.agent/skills/sanad-subagent-developer`; historical `docs/plans/**` records | none | remove | No role loads it; content duplicates `sanad-agentic-developer` isolated-worktree mode + `sanad-pull-request-lifecycle` delivery, and its "three-role workflow" is superseded by Plan 142 roles. |
| sanad-tester | `.agents/skills/sanad-tester` | no | roles table Live tester row as `sanad-client-tester` (`config.md:16`, note at `:64` for the general `sanad-tester`); `sanad-orchestrator/SKILL.md:95`; `sanad-subagent-developer/SKILL.md:41`; `docs/qa_maintenance/jev_sanad_ui_automation.md:13`; `docs/qa_maintenance/mobile_session_resume_recovery_qa.md:32-33` | tester (owner) | keep | Owner choice; the D24 general tester role skill. |
| skill-creator | `.agents/skills/skill-creator` | yes | `agent/bundled_skills.json:5`; `.github/workflows/release.yml:726-727,993-994`; `agent/test/capabilities/skills/bundled_skill_manager_test.dart:212`; `docs/operations/user_guide.md:550`; `docs/agent_engine/capability_runtime.md:208` | user-facing (bundled) | keep | Bundled product feature: end users create/improve skills. |

## Skills proposed for removal

Only **`sanad-subagent-developer`** (`.agents/skills/sanad-subagent-developer`, 56 lines, not bundled).

Evidence that nothing loads it:
- No entry in either roles table (`coordinator/config.md:8-19` and
  `orchestrator-checklist.md:7-18`) and no role in `sanad-orchestrator` §8 (historical; now `SKILL.md` §5) (`SKILL.md:87-95`).
- No active slug reference in the repository: grep for `sanad-subagent-developer` over `.agents`, `agent`,
  `client`, `scripts`, `.github`, `docs` (excluding `docs/plans`) and `AGENTS.md` finds only its own directory.
  A whole-tree display-name scan finds one active reference (`Sanad Subagent Developer` at
  `delegate-task-supervisor/SKILL.md:19`), which G2 updates to the retained `sanad-agentic-developer`.
- No brief under `runs/live-tooling/batch-20261215-p1/*/brief.md` names it; writers load `sanad-agentic-developer`
  and `sanad-pull-request-lifecycle` instead.
- Not in `agent/bundled_skills.json`, so no generated bundle, release-workflow or bundled-test reference.
- Its content duplicates retained owners: §1 points to `sanad-agentic-developer` isolated-worktree mode;
  §2/§3 repeat that skill's coding/verification rules; §4 points to `sanad-pull-request-lifecycle`; §5 is task
  bookkeeping. Its only unique frame ("three-role workflow: orchestrator / implementer / independent reviewer")
  is superseded by Plan 142 roles (D3, D20, D24, D29).

Dangling references a removal would leave:
- Private parent symlink `../.agent/skills/sanad-subagent-developer`
  → `../../sanad-agent/.agents/skills/sanad-subagent-developer` (outside the repository; becomes dangling when the
  removal reaches the primary checkout/main; coordinator removes it on the owner's machine, or T15 companion-repo
  cleanup handles it).
- Historical records only: `docs/plans/tasks/done/142-t11-general-tester.md:74`,
  `docs/plans/done/refresh-self-development-skills.md:21,29`,
  `docs/plans/done/14-restructure_agent_workflow_sop.md:29,43`,
  `docs/plans/tasks/97x-workflow-obstacle-removal.md:29,158`. Left untouched as history.
- No skill, doc, llms.txt, script, test, eval, bundled artifact or workflow reference remains after G2.

## Gates

### G0 — Task file, audit table and owner approval
- [x] Branch cut from `plan/142-agentic-workflow` (with T10 landed); task file committed at
      `docs/plans/tasks/142-t20-skill-roles-audit.md` in the §2 format, including the audit table (skill, path,
      bundled, references today with file:line/briefs/roles table, proposed roles, keep/remove/merge, reason), the
      removal proposal with the evidence that nothing uses it, and the dangling references a removal would leave.
- [x] Owner approves or amends the table and the removal list; record the approval date, amendments and final
      approved rows in the task file. No skill edit, manifest entry, or removal before this record exists.
      **Owner approval (2026-12-20):** table approved as written; delete `sanad-subagent-developer` plus every
      active reference; leave historical `docs/plans/**` records untouched; record the private parent symlink
      for later cleanup and do not edit the parent repo; `graphify` roles = study, writer, reviewer (T19 runs
      in parallel — do not edit graphify files; mirror the external-manifest shape); extra scope: supervisor
      bootstrap hint points to `sanad-setup`, and machine roles table naming sync only where it lives in this
      repository.

### G1 — Record roles in the T10 location
- [x] Add `agent/skill_roles.json` in T10's manifest-entry `roles` shape (`schema_version: 1`, `skills[]` entries
      `id`, `source`, `roles`) with one entry per kept `.agents/skills/*` folder and the owner-approved roles;
      every kept skill appears exactly once, the removed skill does not; no `roles` field added to
      `agent/bundled_skills.json`.
      **Evidence:** 18 kept folders recorded once each; `sanad-subagent-developer` has no entry; bundled manifest
      unchanged and product-only (validator rejects a `roles` key there).
- [x] Update the `sanad-orchestrator` load directive ("Brief boilerplate" and §8 skill inheritance; historical — now `references/delegation-and-briefs.md` and `SKILL.md` §5) so the roles
      table and briefs load skills only from the recorded roles lists (repository `agent/skill_roles.json`; T10's
      `agent/external_skills.json` for `ponytail`) and never write a role list of their own; no copied table.
      **Evidence:** `sanad-orchestrator` §4 "Brief boilerplate" and §8 "On-demand skill inheritance" (historical; now `references/delegation-and-briefs.md` and `SKILL.md` §5) point to
      both manifests; §4 role-skills line and §8 tester line updated; no table copied.
- [x] Supervisor bootstrap hint points to `sanad-setup`: `.agents/skills/delegate-task-supervisor/scripts/bootstrap.mjs`,
      its `SKILL.md`, and `test/bootstrap_test.mjs`; `install-sanad` itself is not rewritten.
      **Evidence:** `bootstrap.mjs` fallback and missing-CLI hints, `SKILL.md` `check` notes, and
      `bootstrap_test.mjs` assertions now name `sanad-setup`; `SKILL.md` line 19 also updated from the removed
      `Sanad Subagent Developer` to `Sanad Agentic Developer` (G2 reference update); `install-sanad` untouched.
- [x] Same commit: regenerate bundled skills and run the focused generator test (both `sanad-orchestrator` and
      `delegate-task-supervisor` are bundled: `cd agent && fvm dart run tool/generate_bundled_skills.dart`;
      bounded `TMPDIR=<external dir> fvm dart test
      test/tool/generate_bundled_skills_test.dart`); validate the manifest JSON and that every recorded role is in
      the owner-approved vocabulary.
      **Evidence:** generator wrote `lib/capabilities/skills/generated_bundled_skills.dart` (8 skills, 63 files);
      generator test `+12: All tests passed!`; `fvm dart analyze` `No issues found!`; supervisor bootstrap tests
      `3 pass`; `validate_governance.rb` validates the roles JSON, approved vocabulary and bundled no-`roles`
       rule (its folder-equality check stays red until G2 removes the approved skill); `ruby
       scripts/community/validate_governance.rb` also runs in the CI governance job.

### G2 — Remove an approved unused skill with no dangling references
- [x] Remove only the owner-approved skill (`git rm -r .agents/skills/sanad-subagent-developer`); no other skill
      removed and no bundled skill touched for removal.
      **Evidence:** only `.agents/skills/sanad-subagent-developer` removed; `agent/skill_roles.json` and
      `agent/bundled_skills.json` unchanged.
- [x] Whole-tree scan for the slug and display name (`sanad-subagent-developer`, `Sanad Subagent Developer`)
      excluding historical `docs/plans/**` finds no active reference in `.agents`, `AGENTS.md`, `docs` (active
      pages, `llms.txt`), `scripts`, `tests`/`evals`, generated bundled output or workflows; update any active
      reference found to the retained owner (`sanad-agentic-developer` / `sanad-pull-request-lifecycle`) —
      including `delegate-task-supervisor/SKILL.md:19` ("Sanad Subagent Developer" → "Sanad Agentic Developer"),
      regenerating the bundle for that bundled skill edit.
      **Evidence:** `git grep` and whole-tree grep for both spellings excluding `docs/plans/` return no matches;
      the only active reference found (`delegate-task-supervisor/SKILL.md:19`) was updated to
      `Sanad Agentic Developer` and its bundle regenerated in G1. Governance validator clean: `43 labels, 27
      YAML files, 3 contribution skills, 1 repository maintainer skill, 18 skill role records`.
- [x] Record in the task file the private parent symlink `desktop-agent/.agent/skills/sanad-subagent-developer`
      dangling note for the coordinator on the owner's machine (outside the repository; not a writer edit).
      **Note for coordinator:** `../.agent/skills/sanad-subagent-developer` (in the private parent
      `desktop-agent/.agent/skills/`) points to `../../sanad-agent/.agents/skills/sanad-subagent-developer`; it becomes
      dangling once this branch reaches the primary checkout/main and must be removed on the owner's machine (not
      edited here).

### G3 — Verification, docs and delivery
- [x] `git diff --check`; changed active text scanned for tracker product names/identifiers/endpoints (say "the
      tracker"), no owner-locale choice, English agent-facing detail, no language hard-code. Sync stale tracked
      naming (`docs/qa_maintenance/MOC.md` "Client Tester-owned" → "Sanad Tester-owned"); no tracked roles table
      exists to sync (machine-local table is a follow-up).
      **Evidence:** `git diff --check` clean; added-line scan over the branch diff (excluding this task record)
      finds no tracker product, identifier or endpoint, no absolute local paths, no Arabic or owner-locale text,
      and no language hard-code. `docs/qa_maintenance/MOC.md` naming updated; whole-tree search confirms the
      machine-local roles table has no tracked copy in this repository.
- [x] Focused checks: manifest consistency (every kept skill has exactly one entry; removed skill absent; roles in
      the approved vocabulary); removed-skill scan clean; bundled generator test green (bundled skills changed).
      **Evidence:** `ruby scripts/community/validate_governance.rb` → `Governance artifacts valid: 43 labels, 27
      YAML files, 3 contribution skills, 1 repository maintainer skill, 18 skill role records`; removed-skill
      slug/display scan (excluding `docs/plans/`) clean; `generate_bundled_skills.dart --check` →
      `Bundled skills valid: 8 skills, 63 files, 653fbea4…`; `generate_bundled_skills_test.dart` `+12: All tests
      passed!`; `fvm dart analyze` `No issues found!`; supervisor `bootstrap_test.mjs` `3 pass`.
- [x] Owning docs updated in the same change (`docs/agent_engine/capability_runtime.md` roles manifest record and
      skill inventory if it lists changed skills, `docs/llms.txt` index); final gate moves this task file with
      `git mv` to `docs/plans/tasks/done/142-t20-skill-roles-audit.md` and updates `docs/llms.txt`.
      **Evidence:** `docs/agent_engine/capability_runtime.md` gained "Repository skill roles manifest" and the
      bundle list now includes `sanad-setup`; `docs/llms.txt` indexes the completed T20 task; task file moved to
      `docs/plans/tasks/done/142-t20-skill-roles-audit.md`. Merged the latest `plan/142-agentic-workflow`
      (`94f4e071`, already up to date) and reran the focused checks above; no regeneration was needed.

### G4 — Owner-approved `install-sanad` skill exit (2026-12-20)
- [x] Owner approval recorded 2026-12-20: `install-sanad` leaves the repository (owner copy already exists
      outside it); move only the safe developer-checkout update and the Add-device token/consent, inspection-
      scope, and dirty-repo safety lines into their owning docs/skill; do not move the Google Cloud free-tier
      route (owner rejected); drop evals/openai.yaml; retarget active references to `sanad-setup`; delete the
      skill folder and its `agent/skill_roles.json` entry.
- [x] Developer-checkout update section added to `docs/operations/developer_guide.md`; `sanad-setup` Boundaries
      gains the Add-device single-use-token/consent, never-scan-whole-home, and never-clean-dirty-repo lines;
      Google Cloud free-tier route is not moved; `sanad-setup` bundled output regenerated.
      **Evidence:** `docs/operations/developer_guide.md` "Update a developer checkout" (fetch, `pull --ff-only`,
      dirty stop, never `sanad update`); `sanad-setup` Boundaries adds the single-use Add-device token/consent
      wording, inspection-scope rule, and dirty-repository rule; `references/google-cloud-free-tier.md` was
      deleted with the skill and not moved; generator wrote `generated_bundled_skills.dart` (8 skills, 63 files).
- [x] README.md and README.ar.md retargeted to `sanad-setup`; `.agents/skills/install-sanad/` deleted and its
      `agent/skill_roles.json` entry removed; `grep -rn install-sanad` outside `docs/plans/**` returns zero.
      **Evidence:** README links point to `.agents/skills/sanad-setup/SKILL.md` with equivalent Arabic label;
      `.agents/skills/install-sanad/` removed with its evals and `agents/openai.yaml`; `agent/skill_roles.json`
      now has 17 records; whole-tree `grep -rn install-sanad` excluding `docs/plans/` returned no matches.
- [x] Bounded checks rerun: governance validator, generator `--check` + focused test, supervisor `node --test`,
      `git diff --check`; committed, merged with latest `plan/142-agentic-workflow`, and pushed to gitlab.
      **Evidence:** validator `43 labels, 27 YAML files, 3 contribution skills, 1 repository maintainer skill,
      17 skill role records`; generator `--check` `8 skills, 63 files, f6118fde…`; focused test `+12: All tests
      passed!`; supervisor `tests 5, pass 5`; `fvm dart analyze` `No issues found!`; `git diff --check` clean.

## Acceptance Criteria

- [x] Given the owner-approved audit table, when the roles manifest is written, then every kept skill in
      `.agents/skills/` has exactly one entry with its approved roles, no skill lacks a record, and no bundled
      product skill is removed for lacking a development role.
- [x] Given a role brief or the roles table, when a role loads its skills, then it resolves them only from the
      recorded roles list (repository `agent/skill_roles.json`, and T10's `agent/external_skills.json` for
      external skills) and writes no role list of its own.
- [x] Given the owner-approved removal, when the tree is scanned excluding historical `docs/plans/**`, then the
      approved skill directory is gone and no active reference remains.
- [x] Given changed active text, when scanned, then it names no tracker product, identifier or endpoint, chooses
      no owner locale, keeps agent-facing detail in English, and hard-codes no language.
- [x] Given the supervisor bootstrap hint, when the Sanad CLI is missing, then the hint points to `sanad-setup`
      and its test asserts that wording; bundled skills are regenerated and the focused generator test passes.
- [x] Automated coverage: the manifest/roles consistency check runs against the owner-approved table; a bundled
      skill change regenerates the bundle and passes the focused generator test.

## Definition of Done

- [x] G0–G4 gate evidence recorded in the task file (owner approval records, manifest check, removal scans,
      generator tests when applicable), with no duplicate command lists.
- [x] Every kept skill's roles recorded once in the T10 location; the orchestrator skill loads them from that
      record; the approved unused skill removed with no active dangling reference; bundled skills retained as
      user-facing product features.
- [x] Owning docs updated; no tracker product names, owner-locale choice or language hard-code in changed active
      text; task plan moved to `docs/plans/tasks/done/` and `docs/llms.txt` updated.

## Follow-ups

- Private parent-repo local skills (`sanad-deployment-operator`, `sanad-local-stack-operator`,
  `sanad-project-manager`, `sanad-server-maintenance`, `n8n-updater`) are not in this repository (T15 / owner).
- Machine-local roles table (`coordinator/config.md`) and briefs: coordinator syncs `sanad-client-tester` →
  `sanad-tester` and the critic row on the owner's machine (outside the repository).
- Private parent symlink `desktop-agent/.agent/skills/sanad-subagent-developer` becomes dangling after this
  branch reaches the primary checkout — coordinator removes it on the owner's machine (or T15).
- `install-sanad` skill content now lives only in the owner's external copy outside this repository.
