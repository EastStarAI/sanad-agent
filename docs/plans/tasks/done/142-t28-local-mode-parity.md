---
title: "Task 142-T28: Local-mode parity in the Planner and Coordinator skills"
status: done
current_gate: complete
remaining_estimate: 0%
base_branch: plan/142-agentic-workflow
merge_into: plan/142-agentic-workflow
estimate_lines: 70
estimate_time: 90m
---

# Task 142-T28: Local-mode parity

## Goal

Both role skills follow the checklist's mode line, and every tracker intent they use has one
documented local-mode equivalent, so the Planner and the Coordinator run the same workflow on one
machine without a tracker.

## Locked decisions and scope

- Plan 142: D1 (tracker neutral: no product name, identifier, endpoint, or command), D27 (a decision
  given in chat is recorded at once; the card is canonical), D33 (owner language from machine-local
  preferences; agent-facing detail English), D39 (one machine-local checklist whose first line is the
  mode line `local` | `tracker`; `local` keeps active tasks, queue, owner waits and work decisions,
  and the local work-items folder holds task detail), D40 (tracker-mode one-command checklist; no
  new command here), D42 (the mapping this task lands).
- The number `142-t28` is free: `docs/plans/tasks/` holds no file with it.
- Scope is `.agents/skills/sanad-planner/SKILL.md` and `.agents/skills/sanad-orchestrator/SKILL.md`
  only. Neither skill owns a reference file yet, so no reference file is created (T27 owns the
  orchestrator's checklist reference).
- One mapping, written once in `sanad-planner` ("Work-state mode"): that skill is loaded by both the
  `planner` and the `coordinator` role (`agent/skill_roles.json`), so both roles can read it.
  `sanad-orchestrator` points to it from the tracker sections and from §7 (historical; now `references/setup-modes-machines.md`).
- `sanad-orchestrator` §7 (historical; now `references/setup-modes-machines.md`) keeps one checklist: mode line first, the D39 `tracker`/`local` contents,
  no second checklist, no template (T27 owns the template).
- No new rule competing with existing text: every tracker section keeps its current rule and gains
  only the local-mode pointer; the mapping states the equivalence once.
- Out of scope: the checklist template (T27), the machine-local checklist itself (T14), the watcher
  (T4), the tracker backup tool (T6), the live end-to-end trial (T18).

## Edit map (G0)

| File | Section | Edit |
|---|---|---|
| `sanad-planner` | after the intro | New "Work-state mode" section: both roles read the mode line; `local` is one machine; the compact intent → local equivalent table; switching modes (bulk import or tracker backup). |
| `sanad-planner` | Comment badge | Local mode writes no badge. |
| `sanad-planner` | Recording decisions | Local mode records the decision in the owner-waits entry / work decisions, see the mapping. |
| `sanad-planner` | Card template, Decision template | Local mode: work-items file; owner-waits entry; see the mapping. |
| `sanad-planner` | Links and numbering | Local mode: links on the task line or in the task entry; see the mapping. |
| `sanad-planner` | Status writes | Local mode: status is a field on the task line; see the mapping. |
| `sanad-planner` | Bulk import | Same batch rule moves `local` work into the tracker on a mode switch. |
| `sanad-orchestrator` | intro | Work-state mode comes from the checklist's first line; mapping in `sanad-planner`. |
| `sanad-orchestrator` | §1 wake entry | Local mode: owner messages and supervisor events wake you; external event source off. |
| `sanad-orchestrator` | §2 work cycle | The cycle's rules hold in both modes; in `local` mode only its tracker operations are substituted through the mapping. |
| `sanad-orchestrator` | §3 comment/badge | Local mode has no tracker comment or badge; see the mapping. |
| `sanad-orchestrator` | §7 checklist (historical; now `references/setup-modes-machines.md`) | One checklist, mode line first, D39 contents per mode, a pointer to the mapping for the mode switch, no template. |

## Gates

### G0 — Evidence and edit map (15m)
- [x] Read D1, D27, D33, D39, D40, D42 and the T28 row; they are settled, so re-decide nothing.
- [x] Confirm `142-t28` is free in `docs/plans/tasks/` and record the edit map above.
- [x] Commit this task file and back up the branch to `gitlab`.

### G1 — Planner skill (20m)
- [x] Add "Work-state mode" to `.agents/skills/sanad-planner/SKILL.md`: read the mode line before acting, never force a mode, `local` serves one machine, local work-items folder holds detail.
- [x] Add the compact mapping table covering every intent the two skills use (read/query, create card, Decision card, rank, status, link, comment, attach, badge/tag, watcher wake-up, owner decision) with the D42 equivalents; add the mode-switch lines (local → tracker bulk import, tracker → local tracker backup). Review r1 BLOCKER 1: the mapping lacked the local decision write and declared the text tracker-only — reopened, added the owner-decision row and "the rules below hold in both modes", re-ticked.
- [x] Add the local-mode pointer to each tracker section without restating or replacing its rule. Review r1 BLOCKER 1: the blanket "everything below describes tracker mode" wording excluded the rules — reopened, removed it, re-ticked.

### G2 — Coordinator skill (20m)
- [x] Rewrite `sanad-orchestrator` §7 (historical; now `references/setup-modes-machines.md`) for D39: one checklist, first line the mode line, `tracker` mode contents (runtime facts, standing permissions, configuration tables), `local` mode contents (plus active tasks, queue, owner waits, work decisions; work-items folder for detail), the owner's two commands unchanged, no second checklist, no template. Review r1 BLOCKER 2: the opening listed contents and the mode paragraph did not retire the work-items folder in tracker mode — reopened, opening keeps only ownership and standing rules, the mode paragraph is the sole contents rule (tracker keeps neither the local work sections nor the work-items folder; local keeps both), re-ticked.
- [x] Point §1's wake entry, §2's work cycle, §3's comment rule, and §7 to the mapping; in `local` mode the coordinator wakes on owner messages and supervisor events and the external event source stays off. Review r1 BLOCKER 1: §2 and §7 told local mode to bypass the cycle — reopened, both now say only the tracker operations are substituted while the rules hold, re-ticked.
- [x] Keep D1 neutrality and make no rule that competes with the existing text.

### G3 — Regeneration and bounded verification (20m)
- [x] From `agent/`: `fvm dart run tool/generate_bundled_skills.dart`, then `TMPDIR=<external dir> fvm dart test test/tool/generate_bundled_skills_test.dart` with bounded output.
- [x] `LANG=en_US.UTF-8 ruby scripts/community/validate_governance.rb`.
- [x] D1/D33 neutrality grep on the changed text (no tracker product, identifier, endpoint, command, fixed language, or Arabic literal), no private path, and `git diff --check`.
- [x] Tick the gates, commit, and back up to `gitlab`.

#### Verification evidence

- `cd agent && fvm dart run tool/generate_bundled_skills.dart` → `Generated lib/capabilities/skills/generated_bundled_skills.dart: 8 skills, 63 files.`
- `cd agent && TMPDIR=<external dir> fvm dart test test/tool/generate_bundled_skills_test.dart` → 12 tests passed.
- `cd agent && fvm dart analyze` → no issues found.
- `LANG=en_US.UTF-8 ruby scripts/community/validate_governance.rb` → `Governance artifacts valid: 43 labels, 27 YAML files, 3 contribution skills, 1 repository maintainer skill, 17 skill role records.`
- Diff scan for tracker product names, URLs, absolute or home paths, and emails → none; Arabic-literal scan → none; `git diff --check` → clean.

#### Review r1 evidence

- BLOCKER 1: `.agents/skills/sanad-planner/SKILL.md:20–30` now says the rules hold in both modes and only tracker operations change through the mapping; the table adds the "Record an owner decision" row (resolve the owner-waits entry and record at once, entry canonical). `.agents/skills/sanad-orchestrator/SKILL.md:25` and `:89` say only the tracker operations of §2 are substituted; its rules still hold.
- BLOCKER 2: `.agents/skills/sanad-orchestrator/SKILL.md:83–85` opening keeps only ownership and standing rules, names the mode paragraph as the sole contents rule, and the mode paragraph states tracker mode keeps neither the local work sections nor the work-items folder while local mode keeps both; one checklist, first-line mode, and the two compaction instructions unchanged.
- Rerun after r1: generator `8 skills, 63 files`, generator test 12 passed, governance valid, `git diff --check` clean.

### G4 — Delivery (15m)
- [x] Merge the latest `plan/142-agentic-workflow` and resolve conflicts, rerunning the G3 checks after.
- [x] Move this file with `git mv` to `docs/plans/tasks/done/` and update `docs/llms.txt`.
- [x] Commit, push the branch to `gitlab`, and write `REPORT.md` in the out-dir.

### G5 — Fix-forward after independent re-check (r3)

The independent re-check returned REQUEST-CHANGES (2 blockers, 1 warning) and the coordinator agreed
with all three. The task is already merged into the plan branch, so this gate is recorded here and
the record stays in `done/`.

- [x] Shared mapping (`sanad-planner` "Work-state mode") now covers parent/subtask links, waiting-on/blocking links (an owner-waits entry `W<n>` linked as a task's blocker through `blocked-by:`), and the local numbering rule for a task with no Issue (`T<n>` from one counter, never reused, the Issue number becoming the task number once it exists).
- [x] Replaced this record's absolute `TMPDIR` with the symbolic external test directory (`TMPDIR=<external dir>`); other Plan 142 records carrying the same leak are only listed in `REPORT.md`.
- [x] Wake-up and mode-switch rules stay only in the shared mapping: `sanad-orchestrator` §1 and §7 (historical; now `references/setup-modes-machines.md`) point to it, the watcher-output instruction is `tracker`-only, and the stale §2 edit-map row above is corrected.

#### Fix-forward evidence

- `.agents/skills/sanad-planner/SKILL.md` mapping rows: parent/subtask, waiting-on/blocking, task number without an Issue; the Decision-card row names the `W<n>` id.
- `.agents/skills/sanad-orchestrator/SKILL.md` §1 points to the mapping for the `local` wake-up and qualifies the watcher summary with `tracker` mode; §7 (historical; now `references/setup-modes-machines.md`) says the mapping owns the mode switch.
- `cd agent && fvm dart run tool/generate_bundled_skills.dart` → generated bundled skills updated in the same commit.
- `cd agent && TMPDIR=<external dir> fvm dart test test/tool/generate_bundled_skills_test.dart` → 12 tests passed.
- `LANG=en_US.UTF-8 ruby scripts/community/validate_governance.rb` → governance artifacts valid.
- Neutrality scan of the changed text → no tracker product, identifier, endpoint, command, fixed language, private path, or Arabic literal; `git diff --check` → clean.

## Acceptance Criteria

- [-] Given the checklist's mode line, when either role reads its skill, then it knows the mode, and in `local` mode it finds every tracker intent it uses mapped to a local artifact (work-items file, owner-waits entry, queue order, task-line field, no badge/tag, owner messages and supervisor events).
- [-] Given `local` mode, when the coordinator starts, then no tracker watcher is expected and the external event source stays off.
- [-] Given `local` mode, when work moves into the tracker, then the documented path is the D28 bulk import, and the reverse is the tracker backup.
- [-] Given the orchestrator §7 (historical; now `references/setup-modes-machines.md`), when read, then it describes one checklist with the mode line, not two checklists and not a template.
- [-] Given any changed file, when scanned, then it names no tracker product, identifier, endpoint, command, private path, or fixed owner-facing language.
- [-] Given the bundled skills, when the generator and its test run, then generated data matches the two edited sources.

## Definition of Done

- [-] Both skills edited; bundled skills regenerated in the same change; generator test and governance validation pass.
- [-] Bounded evidence recorded in this file; `git diff --check` clean.
- [-] Task file moved to `docs/plans/tasks/done/`, `docs/llms.txt` updated, branch backed up to `gitlab`.

> Archived before the closed-gates guard. Items marked `[-]` were not ticked when this file was
> archived; the mark records that, not that they were done.
