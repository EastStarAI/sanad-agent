---
base_branch: plan/142-agentic-workflow
merge_into: plan/142-agentic-workflow
estimate_lines: 120
estimate_time: 2h
---

# Task 142 T19 — Graphify refresh

## Goal

Agents use a current, worktree-local Graphify code graph before they start work: the
outdated tracked skill copy is replaced by a small tracked Sanad wrapper that loads the
pinned, unmodified upstream skill installed from the manifest, the stale `AGENTS.md`
graphify section is removed, a worktree reuses its parent branch's graph through an APFS
copy plus one incremental code-only update, and the pinned tool installs itself when missing
so work proceeds as planned.

## Locked decisions and scope

- Owner 2026-12-20: keep and adopt Graphify; roles = study, writer, reviewer; a missing
  tool means install the pinned version and proceed (no skip-and-continue); our own wrapper
  skill carries Sanad rules (Direction 2); reuse the parent branch's graph instead of
  per-branch cold builds; document-indexing decision follows the STUDY-DELTA recommendation.
  Adopt/ignore conclusion recorded once: adopt the unmodified upstream `skills/graphify`
  from the manifest into each role's Sanad Home; a tracked Sanad wrapper is the only
  repository copy; no `AGENTS.md` section and no shared writable graph.
- Prerequisite: T10 is landed on the plan branch. The `graphify` row in
  `agent/external_skills.json` is added by T19 (T10 created the manifest and the single
  install recipe; no second recipe or installer): `id: graphify`,
  `source: Graphify-Labs/graphify`, `tag: v0.9.131`,
  `commit: 05849b4d4fca94a4cba8b70501346720246106ed`, `sub_path: skills/graphify`,
  `license: Apache-2.0`, `license_file: LICENSE`,
  `recipe: docs/agent_engine/capability_runtime.md#external-least-effort-skill-manifest`,
  `roles: [study, writer, reviewer]`. T10's recipe verifies the tag resolves to that
  commit. The `graphify` row is the single roles record for both the Home upstream skill
  and the tracked wrapper (D35): the wrapper shares that row's `roles` record and invents
  no second roles list; T20 records repository-skill roles in its own file, which T19 does
  not create. No schema field, `--force`, or `--allow-flagged`; the upstream skill is never
  edited and never installed with `graphify install`; nothing is added to
  `agent/bundled_skills.json`.
- Legal files: T10's recipe and installer are extended in this branch so every legal file
  declared by an entry (`license_file` as one path or a list) is fetched from the same
  pinned commit and kept beside the skill (`<skillsRoot>/<id>.<file>`): for Graphify
  `LICENSE`, `NOTICE`, and `LICENSE-MIT`. Existing entries such as `ponytail` with one
  `license_file` path remain valid; T19 does not copy legal files manually.
- Wrapper skill: tracked `.agents/skills/graphify/SKILL.md` (the only tracked file under
  that directory; the old tracked `references/*.md` ×8, `.graphify_version`, and old
  `SKILL.md` content are removed). Modeled on `.agents/skills/agent-browser/SKILL.md`: a
  short Sanad stub whose frontmatter name is `graphify`, pointing at the upstream usage
  guide installed from the pinned commit in the project's untracked tools directory
  `<sanad root>/refrence_projects/.tools/graphify-home/skills/graphify/SKILL.md` and its
  `references/`, because Graphify 0.9.131 has no CLI command that prints its skill text.
  `<sanad root>` comes from the shared resolver
  `.agents/skills/sanad-reference-grounding/scripts/resolve_sanad_root.sh` (extracted from
  `resolve_packet.sh`: git common dir → primary checkout → `sanad-agent` root when nested),
  shared by all worktrees of the checkout. Workspace skill precedence makes this wrapper
  the active `graphify`; the wrapper never copies upstream text. The wrapper carries only
  Sanad overrides: pinned version check/install; start-of-task graph readiness, parent-copy
  guard and incremental refresh; code-only policy (no semantic pipeline); roles loaded only
  from the manifest `roles` record (D35); and the missing-guide and missing-tool fallback
  instructions. It includes one Sanad authority sentence only ("source and tests decide;
  direct `rg` remains authoritative for exact text"), no generic graph-vs-search usage
  text, and no query command recipes. No graphify text is restored to `AGENTS.md`.
- Missing upstream guide: if the pinned upstream guide
  (`<sanad root>/refrence_projects/.tools/graphify-home/skills/graphify/SKILL.md`) is
  absent, report and save the missing prerequisite together with T10's recipe pointer, do
  not run `graphify install`, do not use another checkout's copy, and continue with direct
  source search; never treat the wrapper alone as loaded upstream usage. Never create any
  Graphify file under the user's home.
- Pinned tool: `graphify --version` must equal exactly `graphify 0.9.131`. Use a verified
  executable only after its own `--version` prints that exact line; exact match is a no-op
  (idempotent). Otherwise build the isolated pinned venv at
  `<sanad root>/refrence_projects/.tools/graphify-venv` (shared by all worktrees of the
  checkout, untracked under `refrence_projects/`) with a supported Python interpreter:
  graphifyy 0.9.131 requires 3.11.5–3.14, so select an installed supported `python3.1x`
  first (`python3.14`, `python3.13`, `python3.12`, `python3.11`) and use plain `python3`
  only when its version is in range (on this host `python3` is 3.15 while `python3.13`
  is available). Build in a temp dir with `<python> -m venv <temp>` and
  `<temp>/bin/python -m pip install --disable-pip-version-check --no-input
  "graphifyy==0.9.131"`, verify `<temp>/bin/graphify --version` prints the exact line, then
  publish by renaming the temp dir to `graphify-venv`; when an old env exists, move it
  aside to a unique temp name, rename the new env into place, then remove the moved-aside
  env (restore the old env and remove the temp dir if the rename fails). Between moving
  the old env aside and the rename a concurrent role sees no env and fails closed (or
  rebuilds), never a half-built env. Every later command calls that verified executable.
  On install failure, a still-wrong version, or missing `graphify` after install, remove
  the temp dir, record the reason and install hint, mark the prerequisite missing, and
  continue with direct source search (no graph query). Never an unpinned upgrade, never the
  upstream skill's Step 1 installer, never `graphify install`, and never anything under the
  user's home for Graphify. Self-install is allowed only from the wrapper. The coordinator
  pre-provisions the pinned tool and guide for rollout; an unavailable prerequisite leaves
  the affected proof open, not passed.
- Graph readiness in a worktree: resolve the worktree root
  (`git rev-parse --show-toplevel`), `cd` there for every write, and unset any inherited
  `GRAPHIFY_OUT`. Write only to a fresh, non-linked `graphify-out/` inside that root; fail
  closed when `graphify-out`, any artifact, or any nested `cache/` entry is a symlink or
  resolves outside the root. Copy the base-branch checkout's `graphify-out/` artifacts
  (`graph.json`, `manifest.json`, `.graphify_labels.json`, `.graphify_root`,
  `GRAPH_REPORT.md`, `cache/`) only when the destination is absent or an empty real
  directory (never merge into a partial destination and never write another checkout's
  graph); reject redirected source artifacts (including nested cache entries), copy into a
  fresh temp directory inside the verified task root with `cp -cRp` on macOS APFS or
  `cp -Rp` otherwise, reject any symlink in the copy, verify its realpath is inside the
  root, then require the destination absent: remove an empty real `graphify-out/` first
  and fail closed if it is non-empty or not a real directory; rename the temp directory
  into place and verify the destination exists and the temp name is gone (renaming onto an
  existing directory would nest inside it). A plain copy is the fallback where cloning is
  unavailable; a copy or rename failure deletes the temp directory and fails closed to
  direct source search. Then run
  `GRAPHIFY_NO_BACKUP=1 GRAPHIFY_NO_AUTO_REFRESH=1 <verified-graphify> update .` from the
  task root at task entry and after code edits. A task branch copies the graph only from
  the exact branch it was cut from (its parent/base) and only if that parent graph is
  current for the parent's commit (verify `built_at_commit` in the parent graph's
  `graph.json` equals the parent commit, and/or the non-query freshness check); if the
  parent has no graph or its graph is not current, it
  builds its own graph with code-only `extract`, never copying another branch's or an older
  graph. A parent graph is portable because node
  `source_file` and manifest keys are repo-relative and the AST cache is keyed by relative
  path (versioned by release, so the first 0.9.131 update re-extracts code once, free).
  `graphify extract . --code-only` is only the no-parent bootstrap; a failed refresh on a
  copied parent graph never falls back to extraction. Time-box each graph invocation to two
  minutes initially; never force-overwrite (`--force` on a refresh).
- Freshness before query: query only after the update (or bootstrap) exits 0 and a
  non-query check passes from the task root: `graphify-out/graph.json` and
  `manifest.json` are real files inside the root, and every code file edited in the task
  has a manifest entry whose `mtime` equals the file's current mtime with an `ast_hash`.
  A docs-only change does not prove code freshness. If the update exits nonzero, the shrink
  guard refuses, the two-minute time-box expires, or freshness cannot be established, record
  the reason and switch to direct source search — never query the copied, failed, or stale
  graph.
- Document indexing: task graphs stay code-only. Reusing a parent graph keeps any existing
  document layer only as an unverified byproduct for free and code-only `update` preserves
  semantic nodes; no full semantic build, no LLM pipeline, no backend/API key in task runs.
  Docs are read directly. (Owner accepts the cost if useful; STUDY-DELTA quantifies it and
  recommends not building it now; fresh doc concepts would be one explicit, budgeted
  operator run outside task gates with `docs/plans/**` and binaries excluded.)
- D35: the orchestrator's shared load directive (T10) covers every manifest row: roles in
  the `roles` record load the listed skills before work; Graphify's start-of-task readiness
  lives in the wrapper, not duplicated in the brief. Direct role entries
  (`sanad-agentic-developer`, `sanad-pull-request-review`) reuse T10's pointer pattern.
- Out of scope: hosted MCP/`graphify-mcp`, git hooks, a full semantic doc rebuild, pruning
  the primary checkout's `graphify-out/`, rewriting historical `docs/plans/tasks/**`, any
  new installer service or unrelated CLI feature beyond the T10 recipe/installer extension
  for declared legal files and the shared resolver extraction, and the T20 repository-skill
  roles file. Changed active text names no tracker product, identifier, or endpoint; no
  owner locale choice; English agent-facing detail; no language hard-code.

## Gates

### G0 — Task file (10m, writer)
- [x] Branch cut from the plan branch with T10 landed; this task file committed at
      `docs/plans/tasks/142-t19-graphify-refresh.md` in the §2 format, including the
      study's adopt/ignore conclusion recorded once (adopt upstream `skills/graphify` from
      the manifest; tracked wrapper only; no AGENTS.md section; no shared writable graph),
      with every critique edit applied.

### G1 — Repo migration and wrapper stub (20m, writer)
- [x] `.agents/skills/graphify/` contains only the new tracked wrapper `SKILL.md`; the old
      upstream-derived `SKILL.md`, 8 `references/*.md`, and `.graphify_version` are removed
      (`git ls-files -- .agents/skills/graphify` lists only the wrapper). No dangling
      tracked reference to the removed paths or to stale `/graphify` routing; valid CLI
      mentions such as "Graphify update" stay.
- [x] Wrapper carries the Sanad rules in Locked decisions and a "Start here" pointer to the
      project-local untracked upstream guide and `references/` (resolved through the shared
      resolver); no upstream text is copied and `graphify install` is forbidden. A
      diff/byte comparison shows no extended upstream prose copied and no edits to the
      guide.
      **Evidence:** old upstream-derived 99-line file replaced by the 170-line Sanad-only
      wrapper; zero upstream section headings remain (`Routing`, `Context budget`,
      `Build and maintenance`, `Integrity`), no `/graphify` route or upstream reference
      links, `graphify install` appears only as a prohibition, and the description is a
      short Sanad-specific line (no inherited prose); the guide path
      (`<sanad root>/refrence_projects/.tools/graphify-home/skills/graphify/SKILL.md`) is
      absent on this machine and nothing was created in the user's home.
- [x] Root `AGENTS.md` `## graphify` section is absent in full; `grep -n -i graphify AGENTS.md`
      is empty (exit 1); the file now ends after the §7 notes.
- [x] `agent/external_skills.json` gains the `graphify` row from Locked decisions per T10's
      schema, including `recipe`; `agent/bundled_skills.json` unchanged. JSON parses
      (`python3 -m json.tool` succeeded).

### G2 — Load directive, direct-entry pointers, bundled skill (20m, writer)
- [x] `sanad-orchestrator` shared load directive ("Brief boilerplate") covers every
      `agent/external_skills.json` row whose `roles` record names the role, including
      `graphify`: the wrapper and the pinned project-local upstream guide are loaded before
      work, and the wrapper's own start-of-task readiness applies before code navigation. No
      Graphify query or startup rule is duplicated in the brief.
- [x] T10's direct-entry pointers in `sanad-agentic-developer` and
      `sanad-pull-request-review` resolve the wrapper and the same shared directive at
      writer and reviewer direct entry; widen the pointer wording only if necessary; no new
      Graphify-specific rule copy and no router/mechanism change.
      **Edit:** the same pointer wording also covers the existing pointer in
      `sanad-subagent-developer` (implementer/writer entry) so all local writer entries
      match; no new rule was copied.
- [x] Regenerate the bundled orchestrator in the same commit:
      `cd agent && fvm dart run tool/generate_bundled_skills.dart`; focused
      `fvm dart test test/tool/generate_bundled_skills_test.dart` passes, plus bounded
      `fvm dart analyze`.
      **Evidence:** generator wrote `lib/capabilities/skills/generated_bundled_skills.dart`
      (8 skills, 63 files); `--check` printed `Bundled skills valid: 8 skills, 63 files,
      b78fda8bb5f8e09b05fb0e5df5870ca2ae104a12f09d81c9e9e8936c1d325efc`; focused test
      `+12: All tests passed!`; `fvm dart analyze` `No issues found!`.

### Coordinator prerequisite (outside writer gates)
- [x] Provision `graphifyy==0.9.131` explicitly in the project-local untracked venv
      (`<sanad root>/refrence_projects/.tools/graphify-venv`, built with a compatible
      `python3 -m venv` + `pip install 'graphifyy==0.9.131'`; `<sanad root>` from the shared
      resolver); record package provenance and the verified
      `graphify-venv/bin/graphify --version` = `graphify 0.9.131`. Provision the pinned guide
      and legal files under `<sanad root>/refrence_projects/.tools/graphify-home` using
      T10's recipe with `--home` (never under the user's home). Never install from a role
      outside the isolated G4 self-heal proof. Unavailable prerequisites leave the affected
      proof open.
      **Writer dry-check state (not provisioned):** this machine's `graphify --version`
      prints `graphify 0.9.13`; the shared resolver prints the primary checkout root; the
      project-local venv and guide are absent; system `python3` is 3.15.2 (outside
      graphifyy 0.9.131's 3.11.5–3.14 range) while `python3.13` is available. Per the brief
      the writer did not install or upgrade anything; the proof stays open for the
      coordinator.
      **Live state (2026-12-20):** project-local venv provisioned at
      `<sanad root>/refrence_projects/.tools/graphify-venv` with `python3.14` (3.14.7) and
      `graphifyy==0.9.131`; `graphify-venv/bin/graphify --version` prints `graphify 0.9.131`
      (package venv 161M). The temp-build-then-rename recipe initially published a broken
      executable because pip bakes the temp path into console-script shebangs; the wrapper
      now rewrites script shebangs to the final path before rename (finding recorded in G4).
      The pinned guide and three legal files were provisioned under `graphify-home` after
      the scanner rule was narrowed (see G3 live); box closed. Finding 4 observation accepted:
      CLI-created bundled skills and home metadata under the authorized tools root.

### G3 — Home install proof (15–20m, coordinator verification; fixture/live split)
- [x] T10's single recipe/installer extension retains all three legal files from the
      same pinned commit beside the installed skill (`LICENSE`, `NOTICE`, `LICENSE-MIT`):
      manifest `license_file` accepts one path or a list, the installer fetches each
      `--license-file` from the pinned commit and writes `<skillsRoot>/<id>.<file>` (never
      inside the skill directory), provenance records `license_files`, and existing
      `ponytail` (`license_file: LICENSE`) stays valid. T19 does not copy them manually.
      **Evidence:** `agent/external_skills.json` has the three-file list for Graphify;
      `docs/agent_engine/capability_runtime.md` recipe passes one `--license-file` per
      declared path; `agent/lib/cli/runner/commands/skills_command.dart` exposes repeatable
      `--license-file`; `agent/lib/capabilities/skills/skill_install_service.dart` fetches
      from `raw.githubusercontent.com` at the pinned commit, writes beside the skill, keeps
      existing ponytail rows valid, and fails closed before writing on a 404. Tag check:
      `git ls-remote` returns `refs/tags/v0.9.131` at
      `05849b4d4fca94a4cba8b70501346720246106ed`; upstream has all three legal files and
      `skills/graphify/SKILL.md` at that commit. No live install was run per the brief.
- [x] Record installer provenance and byte parity in the focused fixture: the scoped
      installer test proves provenance records source, commit as `ref`, sub-path, scanner
      verdict, and `license_files`; the mock bytes for the unmodified `SKILL.md` and all
      three legal files are written where expected and not inside the skill directory; a
      404 legal file fails closed with no skill/provenance written; neither skill nor legal
      files are vendored or bundled in the repository. Roles come from the manifest.
      **Evidence:** `agent/test/capabilities/skills/skill_install_service_test.dart` new
      tests `scoped pinned install keeps declared legal files beside the skill` and
      `scoped pinned install fails closed when a legal file cannot be fetched`; focused
      test suite `+27: All tests passed!`; `fvm dart analyze` `No issues found!`.
- [x] Live verification: on a fresh throwaway Home, run T10's single recipe against the Graphify row
      with `--home <sanad root>/refrence_projects/.tools/graphify-home` and record the
      installed provenance, full byte parity of `SKILL.md` and `references/` with upstream
      at `05849b4d4fca94a4cba8b70501346720246106ed`, scanner verdict, all three legal files
      beside the skill, and actual role loads.
      **Live verification attempt (blocked, 2026-12-20):** tag `refs/tags/v0.9.131` resolved
      via `git ls-remote` to `05849b4d4fca94a4cba8b70501346720246106ed`. Ran T10's recipe
      with the source CLI (`fvm dart run bin/sanad_agent.dart`, 1.0.29, commit `7be05046`)
      from `agent/`: `--home <sanad root>/refrence_projects/.tools/graphify-home skills add
      Graphify-Labs/graphify --skill graphify --ref
      05849b4d4fca94a4cba8b70501346720246106ed --sub-path skills/graphify --license-file
      LICENSE --license-file NOTICE --license-file LICENSE-MIT --json`. The installer refused
      (exit 1) with scanner finding `references/query.md:29 [secret-harvest]`; upstream line
      29 at the pinned commit is `1. Extract the token vocabulary from node labels:`, a false
      positive of the `secret-harvest` regex matching `Extract the token vocabulary`. T10's
      recipe and the locked decisions forbid `--allow-flagged` and `--force`. Result: fail
      closed with no `skills/graphify`, no `.sanad-skills.json`, and no
      `graphify.LICENSE`/`graphify.NOTICE`/`graphify.LICENSE-MIT`; `graphify-home` contains
      only CLI-created bundled skills and no guide. Upstream `LICENSE`, `NOTICE`,
      `LICENSE-MIT`, and `skills/graphify/SKILL.md` all return HTTP 200 at the pinned commit;
      byte parity, provenance, legal-file placement, and role loads remain unproven until the
      scanner false positive or recipe decision is resolved. Resolved after the scanner rule
      fix below.
      **Live verification (passed, 2026-12-20):** the `secret-harvest` rule in
      `agent/lib/capabilities/skills/skill_scanner.dart` keeps the original pattern and
      exempts only the anchored whole-line documentation sentence `[N.] Extract (the) token
      vocabulary (from node labels):` with nothing after it; any continuation stays flagged.
      `agent/test/capabilities/skills/skill_scanner_test.dart` keeps the upstream
      `Extract the token vocabulary from node labels:` line negative, keeps reveal/extract
      positives, and flags all ten prior review bypass strings, all seven r2 continuation
      strings, plus two extra cue/secret-noun cases; focused scanner+installer tests
      `+57: All tests passed!`;
      `fvm dart analyze` `No issues found!`. The r2 live install at
      `<sanad root>/refrence_projects/.tools/graphify-home/skills/graphify` (9 files, 120K)
      remains with provenance in `skills/.sanad-skills.json`:
      `source=Graphify-Labs/graphify/skills/graphify`, `ref=05849b4d4fca94a4cba8b70501346720246106ed`,
      `subPath=skills/graphify`, `scan=clean`, `license_files=[LICENSE, NOTICE, LICENSE-MIT]`;
      after the r3 scanner change, scanning all 9 installed upstream files with the fixed
      scanner reported `files=9 verdict=clean` (re-running `skills add` refused as already
      installed without `--force`).
      Full byte parity confirmed for `SKILL.md` (sha256
      `1f6ebb5c412624a19b7447bed0c9d2ee4f29a104be307cb90819c8ffcc2bf902`) and all 8
      `references/*.md` (9/9 upstream files match, no missing/extra); `query.md` sha256
      `314e98daa21478e697643ec5b7cef5a35d04c4eb410037b37e22ac457610a147`. Three legal files
      beside the skill (`graphify.LICENSE` sha256
      `cfc7749b96f63bd31c3c42b5c471bf756814053e847c10f3eb003417bc523d30`, `graphify.NOTICE`
      `3448ea175bba09f6fed8a743000139fb4c7112de83f164355b5540b158576621`, `graphify.LICENSE-MIT`
      `36ecff6bbb97aca1be64e95f42538cf796adde5864edac583e620643c096931a`) and none inside the
      skill directory. CLI-created bundled skills and home metadata under the authorized tools
      root accepted as finding 4. Role loads recorded in G4 item 1.

### G4 — Route and graph proof (20–25m, verification after provisioning)
- [x] Bounded walkthrough in a fresh linked task worktree using that process's actual
      `SANAD_HOME`: a study brief and the direct writer and reviewer entries resolve and load
      the wrapper and the project-local upstream guide; record the paths and skill entries
      actually loaded and the resolved absolute guide path, and assert it is under the
      shared untracked tools root (`<sanad root>/refrence_projects/.tools/graphify-home`),
      not an unrelated `~/.sanad`. A role not in the manifest `roles` record does not
      receive the Graphify directive.
      **Live verification (passed, 2026-12-20):** fresh linked worktree
      `.agent/worktrees/142-t19-r2-role` using the project-local tools home
      `<sanad root>/refrence_projects/.tools/graphify-home`; source CLI `skills list --json`
      returned 56 entries: active `graphify` wrapper at
      `<worktree>/.agents/skills/graphify/SKILL.md` (`scope=workspace`, `active=true`), primary
      old `.agents/skills/graphify/SKILL.md` shadowed (`active=false`), and installed upstream
      guide at `<sanad root>/refrence_projects/.tools/graphify-home/skills/graphify/SKILL.md`
      (`scope=user`, `active=false`, `shadowed_by` the wrapper). Shared resolver resolved the
      absolute guide path to `<sanad root>/refrence_projects/.tools/graphify-home/skills/graphify/SKILL.md`
      under the shared untracked tools root (`guide_exists=yes`,
      `guide_under_shared_tools_root=yes`, `unrelated_user_sanad=no`). Manifest `roles` is
      `[study, writer, reviewer]` and `agent/skill_roles.json` records the same `graphify`
      roles; `tester` is not named and has no direct Graphify pointer; writer and reviewer
      direct entries plus the orchestrator directive carry the pointer. Wrapper and upstream
      guide are both available for study/writer/reviewer loads; box closed.
- [x] Isolated-`SANAD_HOME` case with the guide missing and the tools root empty: the
      wrapper records the missing prerequisite with T10's recipe pointer, does not run
      `graphify install`, does not use another checkout's copy, creates nothing under the
      user's home, and continues with direct source search; the wrapper alone is never
      treated as loaded upstream usage.
      **Evidence:** isolated temp tools root and isolated `SANAD_HOME` both empty; guide
      path absent (`guide_present=no`); wrapper's missing-guide branch names recipe pointer
      `docs/agent_engine/capability_runtime.md#external-least-effort-skill-manifest`
      (`docs/agent_engine/capability_runtime.md:283`); `graphify install` was not run;
      `refrence_projects/graphify` reference checkout was not copied/used; no new Graphify
      file under the user's home (`find $HOME -maxdepth 4 -iname '*graphify*' -newermt
      '2026-12-20 07:22:00'` outside `/Volumes` was empty); direct source search via `grep`
      succeeded. Wrapper alone recorded as not loaded upstream usage. At test time the shared
      tools-root guide was absent (the same G3 scanner refusal); it is now installed per G3
      live.
- [x] In one fresh linked scratch worktree (clearing `GRAPHIFY_OUT`): resolve the worktree
      root and run the realpath guard (refuse writes when `graphify-out` resolves outside
      it); prove refusal for a symlinked `graphify-out`, a symlinked source artifact, and a
      nested symlinked `cache/` entry; copy the base-branch checkout's graph artifacts only
      into a fresh temp dir inside the task root with `cp -cRp` on macOS APFS, or `cp -Rp`
      otherwise, recording the actual copy mode and whether clonefile was used; verify the
      destination is absent before rename (remove an empty real `graphify-out/` first and
      fail closed if non-empty or not a real directory), rename the temp dir to
      `graphify-out`, and verify the destination exists and the temp name is gone; run
      `GRAPHIFY_NO_BACKUP=1 GRAPHIFY_NO_AUTO_REFRESH=1
      <verified-graphify> update .` from the task root; execute a controlled code edit;
      confirm the non-query freshness check (manifest entry mtime matches the current file
      plus `ast_hash`) and a graph lookup reflects the change; record elapsed times and
      local output size; confirm the primary checkout's graph fingerprint is unchanged and
      `git status` adds only the edit; when no parent graph exists, confirm the
      `graphify extract . --code-only` bootstrap and that it is not treated as refresh
      proof.
      **Evidence:** scratch worktree `.agent/worktrees/142-t19-scratch-copy` created fresh
      from `plan/142-agentic-workflow` with `GRAPHIFY_OUT` unset. Realpath guards refused
      (a) symlinked `graphify-out` pointing outside root, (b) symlinked source `graph.json`
      artifact, (c) nested symlinked `cache/` entry, and (d) non-empty destination; an empty
      real `graphify-out/` was removed before rename. The plan-branch checkout
      `.agent/worktrees/plan-142-workflow` had no `graphify-out/`, so under the exact-parent
      rule this task branch cannot copy another branch's graph; the primary checkout graph
      was only a mechanics check and is stale for `main` (`built_at_commit`
      `e1aabbf50ea020be969afcc9d2f1b6d62e5c259f` vs `main` `1bfff1d75dcd43d00c1bbba1493c2dd6c5f2ee16`;
      manifest 635 mtime mismatches / 28 missing), not parent-copy proof. Exact-parent fixture
      proof in `$TMPDIR` (tiny git fixture, removed after): parent current (`head=f180f24c...`
      equals `built_at_commit`, manifest fresh) → child copy `cp -cRp` (0.022s, 4 artifacts,
      df delta 4 KB) then incremental `update .` 0.39s and after edit 0.35s (manifest mtime
      equals file, `ast_hash` present, node `beta_child()` present); parent stale after commit
      `e7b18372...` (`built_at_commit` old, manifest mtime mismatch) → copy skipped, fresh
      `extract . --code-only` 0.34s with child `built_at_commit` matching HEAD; parent graph
      missing → copy skipped, fresh extract 0.35s with child `built_at_commit` matching HEAD.
      Source artifacts validated real/no symlinks/inside source. Copied only `graph.json`, `manifest.json`,
      `.graphify_labels.json`, `.graphify_root`, `GRAPH_REPORT.md`, and `cache/` into a fresh
      temp directory inside the task root with `cp -cRp` (APFS): exit 0, elapsed 1.463s,
      262M, filesystem free-space delta 5,712 KB confirming clonefile; no symlinks in copy,
      realpath inside root, destination absent before rename, destination present and temp
      name absent after rename. `GRAPHIFY_NO_BACKUP=1 GRAPHIFY_NO_AUTO_REFRESH=1
      <verified-graphify> update .` exited 0 in 21.64s (57,386 nodes, 86,609 edges, 1,649
      communities); local output 95M (`graph.json` 51M, `cache` 36M, `graph.html` 2.4M).
      Controlled edit added `graphifyT19Probe` to `agent/bin/cli.dart`; refresh exited 0 in
      12.77s (57,387 nodes, 86,611 edges, 1,710 communities); non-query freshness passed
      (`manifest.json` entry mtime `1797744569.1456602` equals file mtime, `ast_hash`
      `b26c646cb509700a5032b06743906027`); `graphify query "graphifyT19Probe" --budget 300`
      returned node `graphifyT19Probe` at `agent/bin/cli.dart` L54; `git status` showed only
      `M agent/bin/cli.dart`. Primary checkout fingerprint unchanged: `graph.json` sha256
      `6206b7ee164667fe53e763627f9790c6e9f5ac228b54982fa64706a8bf3e7a8f`, `manifest.json`
      sha256 `66eef2357cb6bf189873f9953b76608988dc07536cca4c1684d65bb08fed8f67`, `GRAPH_REPORT.md`
      sha256 `873dcdd719a1dbffd9188f56035701d1249e7f16f67db60d0d36ba568d578f20` (match
      baseline). No-parent bootstrap in fresh linked `.agent/worktrees/142-t19-scratch-bootstrap`
      (no `graphify-out/`) with `extract . --code-only`: exit 0 in 16.18s, 48,020 nodes,
      77,297 edges, 1,140 communities, 104M output; recorded as bootstrap only, never as
      refresh proof. Scratch worktrees and temp dirs removed.
- [x] Update-failure case: make the refresh fail or be refused (nonzero update, shrink
      guard refusal, or two-minute time-box expiry) and verify the wrapper records the
      reason, switches to direct source search, does not run `extract` over the failed
      refresh, and runs no query against the copied, failed, or stale graph; a successful
      update is never overwritten with `--force`.
      **Evidence:** in the scratch worktree after the successful refresh, made
      `graphify-out/` read-only (`chmod 555`) and ran the same `update .`; exited 1 in 0.17s
      with `PermissionError: [Errno 13] Permission denied: 'graphify-out/.rebuild.lock'`;
      `graph.json` and `manifest.json` sha256 unchanged and permissions restored. Wrapper
      recorded the nonzero reason and switched to direct source search; no `extract`, no
      graph query, and no `--force` were run.
- [x] Missing/wrong-version route with an isolated tools root and fake `PATH`: the
      wrapper's atomic project-local venv route provisions `0.9.131`, verifies the temp
      executable before renaming, and work proceeds; a wrong version is replaced by the
      same pinned venv; exact match is a no-op (idempotent); in a failing/still-wrong case
      (install fails, or the verified binary is missing/wrong) the wrapper records the reason
      and install hint, removes the temp dir, runs no query, performs no unpinned upgrade,
      and never runs `graphify install`, falling back to direct source search, with nothing
      created under the user's home. Self-install is allowed only from the wrapper. No live
      model suite or benchmark required.
      **Status — OPEN (coordinator provisioning required):** writer bounded dry checks only:
      manifest `roles` is `[study, writer, reviewer]`; only the wrapper, the shared
      orchestrator directive, and the writer/reviewer direct pointers name Graphify (plus
      the consistent implementer pointer), with no duplicated role list; the shared
      resolver prints the primary checkout's `sanad-agent` root from this worktree, and a
      bounded `$TMPDIR` fixture proved the resolver from repo root, subdirectory, linked
      worktree, and nested `sanad-agent` layouts plus unchanged `resolve_packet.sh`
      `status=authoring_required`/exit 10; `bash -n` passed for both scripts; the
      project-local guide/venv are absent and the installed CLI is `graphify 0.9.13`, so the
      missing-guide and wrong-version fallbacks apply today. Primary-checkout graph baseline
      recorded read-only (`graphify-out` 1.4G, `cache` 214M; `graph.json` 49,758,139 bytes
      sha256 `6206b7ee164667fe53e763627f9790c6e9f5ac228b54982fa64706a8bf3e7a8f`;
      `manifest.json` sha256 `66eef2357cb6bf189873f9953b76608988dc07536cca4c1684d65bb08fed8f67`;
      `GRAPH_REPORT.md` sha256 `873dcdd719a1dbffd9188f56035701d1249e7f16f67db60d0d36ba568d578f20`).
      No copy, update, install, or query was run; the walkthrough, graph copy/update,
      failure, and self-heal proofs were later verified in the live verification paragraph
      below.
      **Live verification (2026-12-20):** isolated temp tools roots and fake `PATH`
      (`/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin`, `command -v graphify` none,
      `python3.14` 3.14.7 selected; system `python3` 3.15 excluded). Missing tool: temp venv
      built 19.34s, temp `graphify --version` printed `graphify 0.9.131`, shebang rewrite
      applied, rename published, final `graphify-venv/bin/graphify --version` printed
      `graphify 0.9.131`, temp absent. Exact match: no-op in 0.072s, mtime and inode
      unchanged. Wrong version (`graphify 0.9.13` fake): replaced via old-aside rename in
      4.83s, old and temp dirs removed, final printed `graphify 0.9.131`. Install failure
      (`PIP_NO_INDEX=1` empty find-links): pip exit 1, temp removed, no final env, fallback
      to direct source search. Local fake wheel with wrong binary (`graphify 0.9.13`): temp
      executable check failed, temp removed; local fake wheel with missing binary: missing
      executable detected, temp removed. No query, no unpinned upgrade, no `graphify
      install`, and no Graphify entry under the user's home. Wrapper recipe now rewrites
      temp venv script shebangs to the final path before publishing; the rewrite now
      replaces the temp interpreter path in both short `#!` scripts and pip/distlib
      long-path `/bin/sh` `'''exec' ...` wrappers (fixture verified short and long-path
      lines contain only the final path), and the published `graphify --version` is checked
      after rename.

### G5 — Delivery (15m, writer)
- [x] `git diff --check`; generator `--check`; changed-text neutrality scan (no tracker
      product/IDs/endpoints, no locale choice, English agent-facing, no language hard-code);
      `scripts/lint_wiki.dart` if docs changed.
      **Evidence:** `git diff --check` exit 0; generator `--check` printed `Bundled skills
      valid: 8 skills, 63 files, b78fda8bb5f8e09b05fb0e5df5870ca2ae104a12f09d81c9e9e8936c1d325efc`;
      `test/cli/cli_relay_grammar_contract_test.dart` `+4: All tests passed!` after
      regenerating `agent/test/fixtures/cli_relay_grammar.json` for the new `--license-file`
      option; installer test `+27: All tests passed!`; added-line scan over the branch diff
      found no tracker product, identifier, endpoint, or URL; `fvm dart scripts/lint_wiki.dart`
      reports 6 pre-existing errors in unrelated
      docs (missing frontmatter in `docs/qa_maintenance/windows_client_tls_trust_troubleshooting.md`,
      `windows_stt_production_crash_reproduction.md`, `mobile_new_account_onboarding_qa.md`,
      `docs/technical/context_window_resolution.md`, and broken links in
      `docs/qa_maintenance/release_verification.md` and `docs/technical/update_architecture.md`);
      none is in a changed file.
- [x] Task file moved to `docs/plans/tasks/done/` and `docs/llms.txt` updated once; record
      pass/open with evidence for every gate; never mark an unrun proof passed.
      **Evidence:** G0–G5 passed; G3 fixture and live verification passed after narrowing
      the `secret-harvest` scanner rule (provenance clean, 9/9 byte parity, three legal
      files); G4 all five items passed (role walkthrough, missing-guide fallback, graph
      copy/refresh/freshness/bootstrap, failure fallback, self-heal route) with the
      exact-parent current-graph rule and fixture proof recorded in the wrapper and locked
      decision; `docs/llms.txt` entry added and updated; file moved to
      `docs/plans/tasks/done/`.

## Acceptance Criteria
- [-] Given the manifest row, when T10's recipe runs in a fresh Home, then the tag resolves
      to the recorded commit, provenance records source/commit/sub-path/verdict and
      `license_files`, the unmodified upstream skill tree and all three legal files from the
      same commit are present beside the skill, and nothing Graphify is tracked as an
      upstream copy or bundled. (Fixture proof in G3; live run is coordinator verification.)
- [-] Given a fresh task worktree cut from a parent whose exact checkout has a current
      graph, when a role in the `roles` record starts work, then it resolves/loads the
      wrapper and project-local guide, refuses symlinked/redirected artifacts, copies that
      parent graph into a fresh destination with the guarded copy (APFS clone where
      supported, plain copy otherwise), and refreshes incrementally; after a code edit the
      non-query freshness check passes and a graph lookup reflects the change only after a
      successful update, the primary graph is untouched, and no Git status noise appears;
      when the parent has no graph or its graph is not current, it builds its own graph with
      `graphify extract . --code-only`, never copies another branch's or an older graph, and
      does not treat extraction as refresh proof.
- [-] Given a missing or wrong-version CLI, when a role starts, then the wrapper uses a
      verified exact-version executable or atomically builds the project-local
      `<sanad root>/refrence_projects/.tools/graphify-venv` with `python3 -m venv` + pinned
      `pip install 'graphifyy==0.9.131'`, verifies `graphify --version`, and proceeds using
      that executable; exact match is a no-op; a failed or still-wrong install removes the
      temp dir, records the reason, and uses direct source search without a stale query; no
      unpinned upgrade, `graphify install`, or user-home Graphify file occurs.
- [-] Given a missing project-local upstream guide, when a role starts, then the wrapper
      records the missing prerequisite with T10's recipe pointer, does not run
      `graphify install` or use another checkout's copy, creates nothing under the user's
      home, and continues with direct source search.
- [-] Given a failed or unverifiable refresh, when the role would query the graph, then it
      records the reason, does not run extraction over the failed refresh, and queries
      nothing; source and tests decide.
- [-] Given the repository after the change, when active text is scanned, then `AGENTS.md`
      has no graphify section, only the small wrapper is tracked under
      `.agents/skills/graphify/`, no upstream skill files or router exist there, and the
      wrapper carries the Sanad rules and project-local guide pointer.
- [-] Automated coverage: focused scoped-installer tests for declared legal files, the
      existing focused bundled-skill generator test and `--check` for the orchestrator edit,
      and shared resolver syntax/output check; no new suite for deleted files or Markdown
      wording.

## Definition of Done
- [-] Gate evidence exists for G0–G5 with pass/open recorded per gate, no duplicate command
      lists here.
- [-] Only `sanad-orchestrator` (bundled) required regeneration; artifact and focused test
      in the same commit; CI bundled `--check` green.
- [-] Owning docs updated only where needed (`docs/llms.txt`, task file); historical plans
      untouched; no tracked upstream copy, router, or AGENTS.md graphify text.
- [-] Task plan moved to `docs/plans/tasks/done/`.

> Archived before the closed-gates guard. Items marked `[-]` were not ticked when this file was
> archived; the mark records that, not that they were done.
