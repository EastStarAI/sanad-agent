---
base_branch: plan/142-agentic-workflow
merge_into: plan/142-agentic-workflow
estimate_lines: 200
estimate_time: 2h25m
---

# Task 142 T10 — Least effort and references

> Superseded by D59: a role's skills now come from the agreed roles table copied into its brief; the manifests only check agreement where a project tracks them. The evidence in this record is unchanged.

## Goal

Every role loads one external least-effort skill (`ponytail`) installed from a
tracked manifest entry and pinned to a commit, never copied into the repository;
the existing-path-first rule and the size-estimate-as-signal rule amend existing
skill sections; and an owner-curated tracked reference-project list replaces commit
pinning and branch tracking with a live resolver that records the inspected commit
instead of enforcing a pin.

## Similar-skill search record (D34 — complete, no repeat survey)

Adopt whole via the manifest (D20): `ponytail` (`DietrichGebert/ponytail`, MIT,
`v5.4.0` = `4b36f09c2754e7663f93afe1ee8b79b684e59356`, `skills/ponytail/SKILL.md`).
Adapt one idea only, nothing installed: the lock-file field set from
`vercel-skills` informs the manifest fields; one ownership line from
`addyosmani/agent-skills` is already owned by repository rules. Reference only:
`anthropic-skills` (its `skill-creator` is already bundled from a pinned upstream
revision; no least-effort skill). Ignore with reason: `production-grade`
(same ladder, far more text; anti-injection rule already repository law),
`agents-md-senior-engineer` (drop-in contract replacement, conflicts with contract
layering), ponytail mirrors (duplicate framing; upstream tag is canonical),
`caveman-token-optimizer` and the rest of `trending-skills` (token-trimming gimmick,
not change-size discipline), `openclaw` (plugin-scale manifest machinery, no
least-effort skill), `hermes-agent` (no least-effort or reference-list skill),
`opencode` sample skill (test fixture only). In-repo skills are amended in place,
never duplicated.

## Locked decisions and scope

- D20: `ponytail` (`github.com/DietrichGebert/ponytail`, MIT) is installed from
  the tracked manifest entry by the existing `sanad skills` installer and lives
  only in the machine Home; it is NOT tracked in this repository and NOT added to
  `agent/bundled_skills.json`. Roles study, critic, writer, reviewer and tester
  load it. Level `full` only.
- D20 manifest: `agent/external_skills.json` (`schema_version: 1`, `skills[]`:
  `id`, `source`, `tag`, `commit`, `sub_path`, `license`, `license_file`, `recipe`,
  `roles`) is the single source of the pinned skill. `ponytail` entry: `id:
  ponytail`, `source: DietrichGebert/ponytail`, `tag: v5.4.0`, `commit:
  4b36f09c2754e7663f93afe1ee8b79b684e59356`, `sub_path: skills/ponytail`,
  `license: MIT`, `license_file: LICENSE`, `recipe:
  docs/agent_engine/capability_runtime.md#external-least-effort-skill-manifest`,
  `roles: [study, critic, writer, reviewer, tester]`. The bundled manifest stays
  for compiled-in files only — its generator requires in-repo sources.
- D35 roles record: each manifest entry records its own roles, agreed with the
  owner; this task records `roles` only for the `ponytail` entry in
  `agent/external_skills.json` (`[study, critic, writer, reviewer, tester]`);
  roles records for other skills are out of scope. That entry is the single roles
  record for `ponytail`: the orchestrator roles table and every brief load a
  skill's roles from its manifest record where one exists, never write a role
  list of their own.
- D20 install: the one documented recipe lives in the skills section of
  `docs/agent_engine/capability_runtime.md` (near "Third-party skill installs");
  the manifest entry and the orchestrator directive point to that section and no
  other doc repeats the command. The recipe reads those values from the entry,
  verifies upstream tag `v5.4.0` resolves to the recorded commit, and passes the
  **commit** to the existing `sanad skills add` as `--ref`; it also retains the
  root `LICENSE` from the same commit beside the Home install as
  `<SANAD_HOME>/skills/<id>.<license_file>` (never inside the installed skill
  directory, so its digest is untouched). No new CLI, registry, bootstrap
  service, `--force` default, or scanner bypass. No `skills sync` command.
- D20 load: naming roles is not loading. One shared load directive in
  `sanad-orchestrator` §4 "Brief boilerplate" (historical; now `references/delegation-and-briefs.md` "Brief boilerplate") (the existing delegation/brief
  guidance) says that for the roles in a skill's manifest `roles` record (D35),
  the role's actual Home has the pinned skill from `agent/external_skills.json`
  (recipe in `docs/agent_engine/capability_runtime.md`) and `ponytail` is in the
  role's load list before work, for local and delegated runs, loaded only from
  that record. Upstream slash/session switching is ignored; the upstream
  reply-tail and dependency advice stay below repository rules; D20's guardrail —
  validation, security, data safety and accessibility are never cut — is stated
  explicitly because the upstream "Never cut" list does not name data safety. The
  upstream skill is never edited.
- D21: amend `sanad-orchestrator` §4 "Reference first" (historical; now `references/delegation-and-briefs.md` "Reference first") in place with the
  search-and-extend requirement (asking the user, notifications, storage); keep the
  written-reason check in §4 "Study only when it pays" (historical; now `references/delegation-and-briefs.md` "Study and critic") and the reviewer's existing
  procedure item 4. No neighboring new rule, no repeated rule.
- D22: `sanad-agentic-developer` §2 item 10 remains the one rule (estimate is a
  signal, never a cap). §5 item 3 is the writer's PR-report hook; the reviewer's
  existing procedure receives: report the deviation, review over-building, never
  fail on size alone, never conflate the estimate with the `size/*` label.
- D23: tracked owner-curated list at `docs/operations/reference_projects.md` ships
  EMPTY — one header-only `Name | Clone URL` table and an instruction that only the
  owner adds 3–5 entries. No dummy rows, Notes, tracked refresh dates, branch or
  SHA columns; freshness is local to the clone. Refresh when older than a week
  without checking out a branch; cite the inspected commit, never pin work to it;
  cloning outside the list needs the coordinator's approval.
- D23 active resolver: make the narrow correction in the existing resolver path
  for curated references — do not fetch or check out the cited SHA and do not block
  on a mismatch; record the actual inspected SHA as evidence. Preserve every
  unrelated resolver check. Leave historical records and shared evidence rows
  untouched. No new evidence system and no freshness scheduler.
- D34: reuse upstream verbatim and amend existing owners; local glue is needed to
  connect the manifest/role entry points and the curated-list workflow. The
  completed similar-skill search is recorded once above — no repeat survey.
- Bundled skill: only `sanad-orchestrator` is in `agent/bundled_skills.json`. G4
  edits its §4 and §8 and regenerates its artifact and focused test in the same
  gate; no other proposed skill is bundled.
- Out of scope: a `skills sync` command; pre-filling the owner's reference names; a
  general resolver redesign; roles records for skills other than `ponytail`;
  historical `docs/plans/**` records; anything under the ignored
  `refrence_projects/`; tracker, preference, or historical-doc cleanup.
- Changed active text names no tracker product, identifier or endpoint (say "the
  tracker" and point to the machine-local onboarding when relevant), chooses no
  owner locale, keeps agent-facing detail in English, and hard-codes no language.

## Gates

### G0 — Discovery evidence and task file (15m)
- [-] Similar-skill adopt/adapt/ignore summary recorded above (D34, complete —
      no repeat survey).
- [-] Branch cut from `plan/142-agentic-workflow`; this task file committed at
      `docs/plans/tasks/142-t10-least-effort.md` in the §2 format, including the
      summary.

### G1 — Commit-pinned Home install, licence and provenance (25m)
- [x] `agent/external_skills.json` added with the `ponytail` entry fields in Locked
      decisions and scope; no entry in `agent/bundled_skills.json`; no `ponytail`
      files under `.agents/skills/` or anywhere in the repository tree.
      **Review rework (finding 3):** reopened because the entry lacked the recipe
      pointer; added `recipe:
      docs/agent_engine/capability_runtime.md#external-least-effort-skill-manifest`
      to the `ponytail` entry (link only, no second recipe) and listed `recipe` in
      Locked decisions and in the capability-runtime manifest field list. Still no
      `agent/bundled_skills.json` entry and no vendored skill or notice.
- [x] Recipe added to the skills section of
      `docs/agent_engine/capability_runtime.md` (single location; the manifest entry
      and orchestrator directive point to it): reads the values from the entry,
      checks that upstream tag `v5.4.0` resolves to the recorded commit, and runs
      the existing `sanad skills add … --ref <commit> --skill ponytail --sub-path
      skills/ponytail` with no `--force` and no `--allow-flagged`; when the
      sub-path-scoped install has no root notice, it retains the `LICENSE` from the
      same commit beside the Home install.
      **Review rework (finding 1/3):** recipe now documents the scoped
      pinned-commit fetch (only the subtree, not the repository archive) and places
      the root licence beside the installed skill directory as
      `<SANAD_HOME>/skills/<id>.<license_file>` (`ponytail.LICENSE`), never inside
      it, so the post-install digest is untouched.
- [x] On a fresh throwaway Home (deleted at gate end): installed provenance
      (`.sanad-skills.json`) records the source, the commit as `ref`, the sub-path
      and the scanner verdict; the installed `SKILL.md` is the unmodified upstream
      file at that commit; the full MIT `LICENSE` notice is present; neither the
      skill nor the notice is vendored or bundled in the repository. If the fetch
      cannot run, leave this proof open and record why.
      **Review rework (finding 1):** reopened because the recipe could not install the
      skill at the existing installer's 5 MB archive cap (upstream tarball
      10,965,710 bytes, mostly `assets/` outside `skills/ponytail`).
      `skill_install_service.dart` now fetches only the `--sub-path` subtree from a
      pinned commit (GitHub contents API listings + raw.githubusercontent.com file
      bytes; unscoped installs and non-commit refs unchanged; same safe-path,
      entry-count and extracted-byte bounds). Focused mocked-remote tests added to
      `agent/test/capabilities/skills/skill_install_service_test.dart` (scoped install
      succeeds without the codeload archive and records pin/sub-path/scan provenance;
      oversized scoped content refused before writing; directory-heavy listing past
      the entry bound refused before further fetch): 25 tests passed, analyzer
      clean. **Review re-check (r2):** reopened because directory entries bypassed
      `SkillArchive.maxEntries`; every listing entry now counts toward the bound
      before branching on type and fails closed, with the focused directory-heavy
      test asserting no further fetch occurs. The one recipe rerun on a fresh
      throwaway Home with `SANAD_HOME` under
      external `TMPDIR` (deleted): `Installed ponytail (user)`. Provenance
      `.sanad-skills.json` records source `DietrichGebert/ponytail/skills/ponytail`,
      `ref` `4b36f09c2754e7663f93afe1ee8b79b684e59356`, `subPath` `skills/ponytail`,
      `scan` `clean`. Installed `SKILL.md` sha256
      `9badd22a32e19cb884e46dfa8d3aae82bb81dfa5484105b8b4f0262df823a509` (3,496 bytes,
      unmodified upstream); root `LICENSE` kept beside the skill as
      `skills/ponytail.LICENSE` (1,071 bytes, sha256
      `fb1bc6909ac3ef82d5c22106e32ef682b0cff66788fa915fb9b53b15c9d2f3ab`), not inside
      the skill directory; nothing vendored or bundled (`git ls-files` clean).

### G2 — Empty reference list and grounding inventory (15m)
- [x] `docs/operations/reference_projects.md` created with frontmatter, one
      header-only `Name | Clone URL` table and the line that only the owner adds
      3–5 entries; the rule text (list is the first source; refresh older than a
      week without branches; cite the inspected commit, never pin; coordinator
      approval outside the list); indexed in `docs/operations/MOC.md` and
      `docs/llms.txt`.
- [-] Inventory the exact grounding and resolver lines that still state or enforce
      pinning (`sanad-reference-grounding/SKILL.md`,
      `references/evidence-packet-authoring.md` §2.5/§3/§5,
      `scripts/resolve_packet.sh`, `sanad-orchestrator` §4 "Reference first" (historical; now `references/delegation-and-briefs.md` "Reference first")) and
      record the inventory in this task file or the gate report. Do not publish
      behavior-facing instructions that contradict the still-active resolver; those
      land with G3.
      **Inventory (pre-G3):** `sanad-reference-grounding/SKILL.md:3` description
      "pinned external reference evidence"; `:28` `refresh_required` status;
      `references/evidence-packet-authoring.md:52` "per-packet lock",
      `:96–98` clone + "check out the pinned revision", `:119–120` "pinned sources",
      `:133–143` `refresh_required` + "old pin"/"update the pin to current `HEAD`";
      `scripts/resolve_packet.sh:76,130–137,147–155` expected-revision checkout/fetch
      and `refresh_required` mismatch block; `sanad-orchestrator/SKILL.md:57`
      "clean branch-tracking clone".

### G3 — Resolver correction and grounding doctrine (30m)
- [x] Narrow resolver amendment in `scripts/resolve_packet.sh` for curated
      references: no fetch or checkout of the cited SHA and no mismatch block;
      record the actual inspected `HEAD` as evidence. Preserve unrelated checks
      (evidence-store ignore, public credential-free clone URL, non-repo path
      refusal, dirty warning, packet fingerprint). Recorded scratch-fixture command
      evidence under `$TMPDIR` (fixture deleted at gate end) for three scenarios: a
      stale clone refreshes without a branch checkout; a different cited SHA neither
      forces checkout nor blocks; an empty list does not authorize an outside clone.
      Historical records and shared evidence rows untouched.
      **Fixture evidence (deleted):** scratch sanad repo with ignored
      `refrence_projects/`, stale clone of a local origin on branch `main` at commit
      A, origin advanced to B. (1) resolver on stale clone: `status=ready`,
      `inspected_revision=A`, exit 0; local `pull --ff-only` (no branch checkout,
      branch stays `main`) then rerun: `status=ready`,
      `inspected_revision=B`, `warning=source_revision_differs`,
      `cited_revision=A`. (2) packet cites `deadbeef…` while clone is at B:
      `status=ready`, `inspected_revision=B`, `warning=source_revision_differs`, exit
      0, branch still `main`, HEAD still B. (3) catalog has no entry for cited
      `outside-one`: `status=authoring_required`,
      `reason=source_catalog_entry_missing`, exit 10, no outside directory created.
      Preserved checks: path outside `refrence_projects/` → `blocked`
      `source_path_outside_reference_directory` exit 4; URL with credentials →
      `source_unavailable` `automatic_clone_requires_public_credential_free_url` exit
      12; dirty clone → `warning=source_worktree_dirty` with `status=ready` exit 0;
      unignored evidence store → `blocked` `evidence_store_not_ignored` exit 4;
      `fingerprint=sha256:…` emitted; `bash -n` clean.
- [x] `sanad-reference-grounding/SKILL.md` (Resolve/refresh/hygiene wording:
      curated list first, refresh older than a week without a branch, cite the
      inspected commit and never pin, coordinator approval outside the list, the
      tracked list is the one tracked exception) and
      `references/evidence-packet-authoring.md` §2.5/§3/§5 updated to match the
      amended resolver.

### G4 — `sanad-orchestrator` amendments and regeneration (25m)
- [x] `sanad-orchestrator` §4 (historical; now `references/delegation-and-briefs.md`): replace "Reference first" in place with "Start with
      the curated list; refresh a clone older than seven days without checking out
      a branch; cite the inspected commit, never pin work to it. Get coordinator
      approval before cloning outside the list." plus the D21 search-and-extend
      requirement (asking the user, notifications, storage; a new competing path
      needs a written reason in the task file). §4 "Study only when it pays" gains
      the critic's written-reason check. §4 "Brief boilerplate" gains the one
      shared load directive: for the roles in a skill's manifest `roles` record
      (D35), the role's actual Home has the pinned skill from
      `agent/external_skills.json` (recipe in
      `docs/agent_engine/capability_runtime.md`) and `ponytail` is in the role's
      load list before work, local and delegated; the roles table and briefs load
      skills only from that recorded `roles` list; level `full`; ignore upstream
      slash/session switching; subordinate its reply format and dependency advice
      to repository rules; keep D20's guardrail that validation, security, data
      safety and accessibility are never cut. §8 "On-demand skill inheritance"
      gains the direct tester load pointer as a new line (`sanad-tester` is new
      from T8/T11 and has no `ponytail` pointer today).
      **Review rework (finding 2):** reopened because the boilerplate repeated the
      manifest's role list inline; removed the enumeration (kept the `ponytail`
      name and the `agent/external_skills.json` entry pointer), pointed the recipe
      link at `docs/agent_engine/capability_runtime.md#external-least-effort-skill-manifest`,
      regenerated `generated_bundled_skills.dart` (8 skills, 63 files), focused
      generator test `+12: All tests passed!`, analyzer `No issues found!`.
- [x] Regenerate the bundled skill in the same commit:
      `cd agent && fvm dart run tool/generate_bundled_skills.dart`; focused
      `fvm dart test test/tool/generate_bundled_skills_test.dart` passes, plus
      bounded `fvm dart analyze`.
      **Evidence:** generator wrote `lib/capabilities/skills/generated_bundled_skills.dart`
      (8 skills, 63 files); focused test `+12: All tests passed!`; `fvm dart analyze`
      `No issues found!`.

### G5 — Direct-role pointers, D21/D22 checks, five-role load evidence (20m)
- [x] `sanad-agentic-developer` (§5 item 3: the writer's PR report includes any
      large deviation from the size estimate), `sanad-subagent-developer` and
      `sanad-pull-request-review` each carry a one-line direct-entry pointer to
      `ponytail` / the shared load directive, with no copied rule.
- [x] `sanad-pull-request-review` Review Procedure item 4 flags a new competing
      path lacking the task file's written reason; a separate bullet treats the
      size estimate as a signal (large deviation reported and over-building
      reviewed, never a defect by size alone, never conflated with `size/*`).
      **Edit:** Review Procedure item 4 gains the competing-path clause; new item 10
      carries the size-estimate signal rule.
- [x] Five-role route walkthrough recorded with evidence: a study brief, a critic
      brief, writer direct entry, reviewer direct entry, and tester entry (via
      `sanad-orchestrator` §8 "On-demand skill inheritance" (historical; now `SKILL.md` §5) and `sanad-tester`)
      each resolves the provisioned Home skill and **loads** the same installed
      `ponytail`, not merely lists it.
      **Evidence:** throwaway Home (deleted) provisioned with the unmodified
      `skills/ponytail/SKILL.md` (3,496 bytes) and root `LICENSE` (1,071 bytes) from
      the pinned commit `4b36f09c…` (round-1 walkthrough; the round-2 recipe install
      proof is in G1).
      Walkthrough checked the manifest `roles` record
      `[study, critic, writer, reviewer, tester]`; each role's route text (study and
      critic: `sanad-orchestrator` §4 "Brief boilerplate" (historical; now `references/delegation-and-briefs.md` "Brief boilerplate"); writer:
      `sanad-agentic-developer` and `sanad-subagent-developer` pointers plus §4 (historical; now `references/delegation-and-briefs.md`);
      reviewer: `sanad-pull-request-review` pointer plus §4 (historical; now `references/delegation-and-briefs.md`); tester:
      `sanad-orchestrator` §8 route (historical; now `SKILL.md` §5) plus `sanad-tester`) resolves `ponytail` and
      loads `<Home>/skills/ponytail/SKILL.md` from the role's actual Home —
      bytes 3496, sha256 `9badd22a32e19cb884e46dfa8d3aae82bb81dfa5484105b8b4f0262df823a509`
      identical for all five roles; the full MIT notice is present.

### G6 — Changed-text check and delivery (15m)
- [x] `git diff --check` clean; changed active text scanned for tracker product
      names, identifiers, and endpoints (refer to "the tracker" and the machine-
      local onboarding where relevant), no owner locale choice, no non-English
      agent-facing detail, no language hard-code.
      **Evidence:** `git diff --check` exit 0. Added-line scan over the full task
      diff found only the two public `github.com` recipe/evidence URLs; no tracker
      product name, identifier or endpoint, no owner-locale text, no non-English
      agent-facing detail, no language hard-code.
- [x] Final `--check` evidence for the regenerated bundled skill (local or CI),
      task file moved to `docs/plans/tasks/done/` and `docs/llms.txt` updated.
      **Evidence:** after merging latest `plan/142-agentic-workflow` (`7d54ed39`, no
      conflicts, no regeneration needed), `fvm dart run
      tool/generate_bundled_skills.dart --check` printed `Bundled skills valid: 8
      skills, 63 files, 657a2bca…`; `fvm dart test
      test/tool/generate_bundled_skills_test.dart` `+12: All tests passed!`;
      `fvm dart analyze` `No issues found!`; task file moved to
      `docs/plans/tasks/done/` and indexed in `docs/llms.txt`.

## Acceptance Criteria
- [x] Given the manifest entry, when the recipe verifies tag `v5.4.0` and runs
      `sanad skills add` with the recorded commit, then the fresh Home provenance
      records source, commit and sub-path, the unmodified skill and full MIT notice
      are present in Home, and neither is vendored or bundled in the repository.
      (Round-2 G1 review-rework proof: tag→commit verified, scoped pinned-commit
      install succeeded on a fresh throwaway Home, provenance/unchanged `SKILL.md`/
      full MIT notice beside the skill verified; nothing vendored or bundled.)
- [x] Given the `ponytail` entry's manifest `roles` record (D35: study, critic,
      writer, reviewer, tester), when a listed role starts work locally or
      delegated, then the role's Home has the pinned skill and `ponytail` is
      loaded from that recorded `roles` list, resolving and loading that same
      installed skill; the orchestrator roles table and briefs load skills only
      from manifest `roles` records where one exists.
      (Five-role route walkthrough evidence in G5; the round-2 G1 proof now
      provisions the same pinned skill through the recipe itself.)
- [x] Given a task file proposing a new path for asking the user, notifications, or
      storage, when the critic or reviewer checks it, then the existing-path search
      is applied and a missing written reason is flagged.
- [x] Given a change far above its task file's size estimate, when the writer
      reports and the reviewer inspects, then the deviation is reported as a signal,
      over-building is reviewed, and size alone never fails the change.
- [x] Given a curated reference clone, when the resolver runs, then a stale clone
      refreshes without a branch checkout, a different cited SHA does not force
      checkout or block, the actual inspected SHA is recorded as evidence, and an
      empty list does not authorize an outside clone.
- [x] Coverage evidence: recorded resolver scratch-fixture commands for the three
      scenarios above; the bundled-skill focused test and generator check for the
      orchestrator edit; installer scoped-fetch focused tests for the recipe
      install (finding 1).

## Definition of Done
- [x] Gate evidence exists for G0–G6 (the G1 Home proof, G3 resolver fixtures and
      G4 generator test, G5 five-role walkthrough, G6 diff/scan; round-2 review
      reworks recorded in G1 and G4), with no duplicate restated command lists here.
- [x] Only `sanad-orchestrator` (bundled) required regeneration; its generated
      artifact and focused test are in the same commit, and CI's bundled-skill
      `--check` stays green.
- [x] Owning docs updated (`docs/agent_engine/capability_runtime.md` recipe,
      `docs/operations/reference_projects.md`, `docs/operations/MOC.md`,
      `docs/llms.txt`); changed active text names no tracker product and hard-codes
      no language.
- [x] Task plan moved to `docs/plans/tasks/done/` and `docs/llms.txt` updated.

## Critique applied (critic-142-t10-least-effort r1 + r2)

| Finding | Edit |
| --- | --- |
| r1-1 BLOCKER — install from the manifest, not a duplicate | Locked D20 manifest entry gains `tag`, `commit`, `license_file`, `roles`; one documented recipe reads the entry, verifies tag→commit, passes the commit as `--ref`, retains the MIT `LICENSE` from the same commit; G1 proof rewritten; acceptance criterion 1 rewritten. |
| r1-2 BLOCKER — naming roles does not make them load | D20 load directive placed in the orchestrator's existing delegation/brief guidance; roles loaded from the manifest `roles` record (D35); G5 five-role route walkthrough with resolve-and-load evidence; D20 data-safety guardrail stated explicitly; `full`, upstream slash/session and reply/dependency advice subordinated. |
| r1-3 BLOCKER — remove the active pin, not just its docs | Narrow `scripts/resolve_packet.sh` amendment for curated references in G3 (no fetch/checkout of cited SHA, no mismatch block, record actual inspected SHA; preserve unrelated checks; historical/shared rows untouched); G3 updates grounding SKILL/§2.5/§3/§5 and orchestrator "Reference first" in place; acceptance and fixture evidence added. |
| r1-4 SHOULD-FIX — fold into existing owners; D34 auditable | D21 folded into §4 "Reference first" in place plus the existing §4 "Study only when it pays" and reviewer procedure item 4; D22 keeps developer §2 item 10 as the one rule with §5 item 3 and the existing reviewer procedure; G0 records the adopt/adapt/ignore search summary above; D34 wording replaced with "reuse upstream verbatim and amend existing owners; local glue…". |
| r1-5 SHOULD-FIX — gate order and independently checkable outcomes | Gates reordered and time-boxed with regeneration and focused test beside the orchestrator edit; duplicate DoD command lists replaced by references to gate evidence; single install instruction location. |
| r1-6 NIT — empty list and neutrality | `reference_projects.md` ships EMPTY with a header-only two-column `Name / Clone URL` table, no dummy rows/Notes/refresh dates/branch/SHA columns; freshness local to clones; G6 uses changed-active-text neutrality scan. |
| r1 owner decisions + D35 | Empty list shipped; no `skills sync`; narrow resolver correction done now, no redesign; D35 roles record added. |
| r2-1 SHOULD-FIX — stale orchestrator section anchors | Locked decisions, G3, G4 and G5 name rules and branch sections instead of old numbers: `sanad-orchestrator` §4 "Reference first" / "Study only when it pays" / "Brief boilerplate", and §8 "On-demand skill inheritance" (historical; now `references/delegation-and-briefs.md` and `SKILL.md` §5) for the tester pointer; G4 notes `sanad-tester` is new from T8/T11 and needs a new §8 line plus the walkthrough. |
| r2-2 SHOULD-FIX — D35 roles record scope overstated | D35 states each manifest entry records its own roles; this task records `roles` for `ponytail` only in `agent/external_skills.json`; other skills' roles records are out of scope; the roles table and briefs load a skill's roles from its manifest record where one exists; the roles sentence dropped from G2's `reference_projects.md` item. |
| r2-3 SHOULD-FIX — resolver "automated fixture tests" | Resolver coverage is recorded scratch-fixture command evidence under `$TMPDIR` (three scenarios, fixture deleted at gate end) in G3/Acceptance; automated coverage stays only for the bundled generator (`generate_bundled_skills_test.dart` + `--check`). |
| r2-4 SHOULD-FIX — G3 over-full gate | Split into G3 — Resolver correction and grounding doctrine (30m) and G4 — `sanad-orchestrator` amendments and regeneration (25m); old G4/G5 renumbered G5/G6; time boxes 15+25+15+30+25+20+15 = 2h25m (`estimate_time` updated). |
| r2-5 NIT — recipe location unnamed | Recipe lives in the skills section of `docs/agent_engine/capability_runtime.md`; the manifest entry and orchestrator directive point to it; no other doc repeats the command. |

> Archived before the closed-gates guard. Items marked `[-]` were not ticked when this file was
> archived; the mark records that, not that they were done.
