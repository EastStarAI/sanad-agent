# Task 661 — Test Value Rules

Issue to be filed when GitHub access returns.

## Goal

Record the owner-approved test-value rules in the developer and reviewer skills plus the repository contract, so new tests must protect a named defect or contract and test pruning has a single procedure with recorded evidence.

## Locked Decisions and Scope

- `.agents/skills/sanad-agentic-developer/SKILL.md` gains a short "Test-writing rules" section (aim ≤ 15 lines): a test protects a named defect or contract no other test protects; search existing tests first and extend a table case instead of adding a file or test; reject a test that stays green when the production logic is deleted, a mock that asserts the value it returned, test-only production exports/hooks/flags, snapshot-as-oracle, and tests of deprecated paths; choose the smallest sufficient boundary; deletion or consolidation with recorded evidence is a valid outcome.
- `.agents/skills/sanad-agentic-developer/references/test-pruning.md` is read only for a pruning task: one area per change; dispositions Keep/Rewrite/Move/Delete with one line of evidence; every Delete names the stronger keeper (`file:line`) or a manual break proof (break the production line, the keeper turns red, restore); never delete incident-regression, contract, security/authorization, migration/storage-format, protocol, or release tests; a baseline-failing test is a finding, never a deletion. `SKILL.md` links it in one line.
- `.agents/skills/sanad-pull-request-review/SKILL.md` gains one "changed tests" review axis: regression protection, refactoring resilience, readable without reading the implementation, and flagging the rejected patterns above.
- `AGENTS.md` (public root) gains one law line under the global project rules: test value over volume.
- Bundled skill regeneration is required only if an edited skill is bundled; neither edited skill is in `agent/bundled_skills.json`, so no generated output changes. `docs/llms.txt` is updated only for the completed task plan and for a new indexed reference if needed.
- Docs only: no production code, no test deletions or additions, no new skill, no CI line, no ratio metric. Out of scope: the separate speed study (priority 2).
- Commits stay local; no GitHub access and no push to `origin`.

## Gates

### G0 — Plan
- [x] Write this task plan in `docs/plans/tasks/661-test-value-rules.md` and commit it first.

### G1 — Developer skill rules
- [x] Add the short "Test-writing rules" section to `.agents/skills/sanad-agentic-developer/SKILL.md`.
- [x] Add `.agents/skills/sanad-agentic-developer/references/test-pruning.md` and link it from `SKILL.md` in one line.

### G2 — Review skill axis
- [ ] Add the "changed tests" review axis to `.agents/skills/sanad-pull-request-review/SKILL.md`.

### G3 — Repository contract
- [ ] Add the one-line test-value-over-volume law to `AGENTS.md` under the global project rules.

### G4 — Verification and close
- [ ] Confirm the edited skills are not bundled in `agent/bundled_skills.json`, or regenerate and run the bundled skill tests if they are.
- [ ] Verify section length, formatting, and that no private paths or non-English artifacts were introduced.
- [ ] Move this task file to `docs/plans/tasks/done/` and index it in `docs/llms.txt`.

## Acceptance Criteria

- [ ] `sanad-agentic-developer/SKILL.md` contains a "Test-writing rules" section of at most 15 lines covering every locked rule, plus a one-line link to `references/test-pruning.md`.
- [ ] `references/test-pruning.md` covers scope, dispositions with one-line evidence, deletion proof (stronger keeper or manual break proof), protected categories, and baseline-failing tests as findings.
- [ ] `sanad-pull-request-review/SKILL.md` contains one "changed tests" review axis naming regression protection, refactoring resilience, readable without reading the implementation, and the rejected patterns.
- [ ] `AGENTS.md` contains one law line stating test value over volume.
- [ ] No generated bundled-skill file or production source changes; docs index updated on completion.

## Definition of Done

- [ ] All gates checked and committed.
- [ ] Task plan moved to `docs/plans/tasks/done/661-test-value-rules.md`.
- [ ] `docs/llms.txt` indexes the completed task.
- [ ] Branch backed up to `gitlab` after each gate commit; no GitHub access.

## Current Status

- Current gate: G1 — Developer skill rules complete
- Remaining: G2–G4
