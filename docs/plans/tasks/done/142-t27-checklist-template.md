---
base_branch: plan/142-agentic-workflow
merge_into: plan/142-agentic-workflow
estimate_lines: 260
estimate_time: 1h30m
---

> Superseded by D59: a role's skills now come from the agreed roles table copied into its brief; the manifests only check agreement where a project tracks them. The evidence in this record is unchanged.

## Goal

The coordinator skill ships the real checklist as an on-demand reference template
(`references/checklist-template.md`) covering both work-state modes with symbolic values only, the
skill points to it, and the governance validator rejects personal data in it.

## Locked decisions and scope

- Plan 142 decisions, read and not reopened: D1 (never name the tracker product), D26 (fixed
  headings and tables), D33 (owner language for card text; English for agent-facing detail), D39
  (optional `local`/`tracker` mode), D40 (tracker-mode one-command live state; `cards-per-status`
  cap), D41 (this task).
- Source of structure only: the live private checklist `~/.sanad-delegate/orchestrator-checklist.md`
  (restructured by T14). Never copy its private values, and never write a real host, path, home,
  port, provider, model instance, device or workspace identifier.
- Allowed example values are symbolic: `~`, `<repo>`, `<delegate-root>`, `<provider-id>`,
  `<device-id>`, `<port>`, `<model>`, plus generic `<name>`/`<task>`/`<item>`/`<env>`/`<date>`
  placeholders.
- Same headings and tables in the same order as the source: mode block; Configuration tables
  (Roles, Agents, Providers, Environments); User & machine; Live state; Active tasks; Waiting on
  the owner; Decisions in force; Queue; Finished; Items folder index; Work sections by mode. Both
  mode variants are described.
- Every table carries the mark "Sanad example — adapt with the user" and one hint line.
- `sanad-orchestrator/SKILL.md` §7 (historical; now `references/setup-modes-machines.md`) gains exactly ONE pointer line. The stale "T14 performs the
  move ... until then keep the current checklist" sentences are removed only if T28 has not
  already changed them on the plan branch when merging; otherwise T28's text stays.
- Governance: extend `scripts/community/validate_governance.rb` (the validator that already scans
  skill text). It rejects absolute user paths (`/Users/`, `/home/`, `C:\Users`), email addresses,
  UUIDs, IPv4 addresses and `*.duckdns.org` hosts in the template. A fixture proves a bad line
  fails and the real template passes.
- Bundled: `sanad-orchestrator` is bundled, so regenerate with
  `fvm dart run tool/generate_bundled_skills.dart` from `agent/` and commit the generated file.
- Local mode: no `gh`, no push to `origin`; back up this branch to `gitlab` after each gate commit.

## Gates

### G0 — Preflight and task record (15 min)
- [x] Read D1, D26, D33, D39, D40, D41 and the T27 row in `docs/plans/142-agentic-workflow.md`;
  read the live checklist for structure only.
- [x] Confirm `docs/plans/tasks/142-t27-checklist-template.md` is free (no task file, no branch).
- [x] Record the plan in this file and commit it; back up to `gitlab`.

### G1 — Checklist template reference (25 min)
- [x] Create `.agents/skills/sanad-orchestrator/references/checklist-template.md` with the source's
  headings and tables in order, both mode variants, symbolic example rows only.
  - Reopened (review r1 SHOULD-FIX): the mode instructions must say which runtime facts stay in
    both modes and which work sections (including `Finished` and the items folder) are local-only,
    and that the tracker work-state view is transient, not stored. Fixed in `8f00d98f`.
- [x] Mark every table "Sanad example — adapt with the user" with a one-line hint.
  - Reopened (review r1 SHOULD-FIX): the Roles example cells must reference the roles manifests
    instead of per-role skill lists a new coordinator could copy and follow. Fixed in `8f00d98f`.
- [x] Scan the file: no tracker product name (D1), no real path, host, email, UUID, IPv4, duckdns
  host, device/provider identifier.

### G2 — Skill pointer (15 min)
- [x] Add one pointer line in `sanad-orchestrator/SKILL.md` §7 (historical; now `references/setup-modes-machines.md`): read the template on demand when
  creating a new checklist with the user.
- [x] Leave T28's concurrent edits alone; resolve the stale T14 sentences only at the final merge.

### G3 — Governance scan and fixture (25 min)
- [x] Extend `scripts/community/validate_governance.rb` with the template scan and its patterns.
  - Reopened (review r1 BLOCKER): the Windows home-path expression must match drive letters and
    the `Users` component case-insensitively, with a directory boundary. Fixed in `8f00d98f`.
- [x] Add the bad-line fixture and assert in the validator that it is rejected while the real
  template is accepted.
  - Reopened (review r1 BLOCKER): a separate lowercase Windows-path assertion must exist so the
    uppercase fixture line cannot mask a regression. Fixed in `8f00d98f`.

### G4 — Verification (20 min)
- [x] From `agent/`: `fvm dart run tool/generate_bundled_skills.dart`, then
  `set -o pipefail; TMPDIR=/Volumes/Storage/development/.tmp-tests fvm dart test test/tool/generate_bundled_skills_test.dart 2>&1 | tail -5`.
- [x] `LANG=en_US.UTF-8 ruby scripts/community/validate_governance.rb` passes and the fixture check
  runs.
- [x] `git diff --check` clean; review the full diff.

### G5 — Delivery (20 min)
- [x] Merge the latest `plan/142-agentic-workflow`, resolve conflicts (SKILL.md §7), rerun G4.
- [x] Move this file to `docs/plans/tasks/done/`, update `docs/llms.txt`, commit and push to
  `gitlab`.

### G6 — Fix-forward after independent re-check (30 min)

> Note: the independent re-check of the merged template returned REQUEST-CHANGES with one
> BLOCKER (the mode line must be the first line, literal and unfenced, with the heading and text
> below it) and one WARNING (the template duplicated the compaction commands instead of pointing
> to `sanad-orchestrator` §7 (historical; now `references/setup-modes-machines.md`)). The coordinator agreed. This gate closes both findings and the
> same restatement scan across the rest of the template.

- [x] `.agents/skills/sanad-orchestrator/references/checklist-template.md` starts with the
  literal, unfenced `mode:` line; the heading and explanatory text follow it.
- [x] Restated generic rules are pointers instead of duplicates: the compaction commands, the
  configuration-table change rule, and pinned-session routing.
  - Reopened (review r2 WARNING): the scan missed the header blockquote's live-state rule, the
    language and reference formatting prescriptions, and the D40 refresh/grouping/staleness
    procedure. Closed in G7.
- [x] Regenerate the bundled skill from `agent/`, run its test, run the governance validator
  (including the template fixture), and keep `git diff --check` clean.
- [x] Merge the latest `plan/142-agentic-workflow`, rerun the checks, and push the branch to
  `gitlab`.

### G7 — Review round 2 fix-forward (20 min)

> Review r2 and the coordinator agreed: the template keeps only the symbolic preference fields,
> the tracker-only `cards-per-status` setting, and the transient-vs-stored distinction; every
> restated rule becomes a pointer to its owning skill section.

- [x] The header blockquote points to `sanad-orchestrator` §7 (historical; now `references/setup-modes-machines.md`) instead of restating what the
  checklist holds and how live state is written.
- [x] `Language & refs` records only the owner's preference field, not language or reference
  formatting rules.
- [x] The tracker-mode paragraph keeps the transient-vs-stored distinction and the
  `cards-per-status` cap; the refresh, grouping, and staleness mechanics stay with D40 and the
  mode rules with `sanad-orchestrator` §7 (historical; now `references/setup-modes-machines.md`).
- [x] Regenerate the bundled skill from `agent/`, run its test, run the governance validator, and
  keep `git diff --check` clean.
- [x] Merge the latest `plan/142-agentic-workflow`, rerun the checks, and push the branch to
  `gitlab`.

## Acceptance Criteria

- [x] Given the template file, when read, then it has the source's headings and tables in the same
  order, both mode variants, and only symbolic values; every table is marked as the Sanad example
  with a hint.
  - Reopened (review r1 SHOULD-FIX): both mode variants and the Roles example cells. Fixed in
    `8f00d98f`.
- [x] Given the governance validator, when the fixture with a bad line runs, then it fails naming
  the pattern; when the real template runs, then it passes.
  - Reopened (review r1 BLOCKER): lowercase Windows drive form and directory boundary. Fixed in
    `8f00d98f`.
- [x] Given `sanad-orchestrator/SKILL.md`, when read, then §7 (historical; now `references/setup-modes-machines.md`) has exactly one pointer line to the
  template.
- [x] Given the bundled skill output, when regenerated, then it matches the committed file and its
  test passes.
- [x] Given the final branch, when merged into the latest plan branch, then conflicts are resolved
  with T28's text preserved where it changed §7.

## Definition of Done

- [x] Checks above green; `git diff --check` clean.
- [x] Documentation: the template and the §7 pointer (historical; now `references/setup-modes-machines.md`) are the documentation; `docs/llms.txt` updated
  for the moved task file.
- [x] Task file moved to `docs/plans/tasks/done/`.
- [x] Branch backed up to `gitlab`.
