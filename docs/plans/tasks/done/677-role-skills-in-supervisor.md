---
base_branch: docs/189-roles-table
merge_into: main
size: M
weight: 3
estimate_lines: 250
estimate_time: 2h
estimate_rationale: "M: one supervisor module plus wiring, focused tests, and text rules across four skills; weight 3: one run option, one refusal path, one tracker CLI rule, no live runtime."
---

# Role Skills in the Supervisor

Card 189, part 2 of the roles-table work. Five writers ran without `ponytail`
because the coordinator forgot it in the brief and it was not installed; nothing
in code noticed. The roles table is now the agreed source of a role's skills
(D59), so the supervisor must read it, refuse a task it cannot satisfy, and put
the list into what the agent receives.

## Goal

A supervisor run started with the coordinator's checklist file gives every task
with a `role` that role's skill list, refuses the task when the list cannot be
honoured, and leaves runs without the option exactly as they are today.

## Locked decisions

- **Run option:** `start --roles-file <absolute path>` names the checklist file
  that holds the `### Roles` table, in the same style as `--card-hook`; it is
  stored in the run manifest and kept by a restarted worker. No option means no
  change.
- **Where the check runs:** when a spec enters the run (`start`, `add`,
  `enqueue --spec`), through `validateSpec`, the one place a spec is accepted.
  A held task added under a run with the option is therefore already checked;
  `enqueue --task` moves a checked task.
- **Table read:** the row whose first cell is the task's role (case and
  punctuation normalised, a parenthetical suffix such as `Ops (Production)`
  allowed); skill ids are the backticked names in the second cell.
- **Path resolution:** `<workspace>/.agents/skills/<id>/SKILL.md` first, then
  `<task home>/skills/<id>/SKILL.md` when the task declares `home`. No
  environment fallback: a task that needs a Home skill declares its Home.
- **Refusals (one clear line, task-prefixed):** the role has no row or an empty
  row; a listed skill is not installed; the row differs from the union of the
  `roles` records in `agent/skill_roles.json` and `agent/external_skills.json`
  when the workspace repository has either file. A malformed manifest is a
  difference, not a crash.
- **What the agent receives:** for a task whose brief the supervisor owns
  (Sanad and Claude), the resolved list is written into the brief as the last
  section, `## Skills for this role (<role>)`, with the load-first directive and
  one `- <id>: <path>` line per skill. The write is idempotent: an existing
  section is replaced, never duplicated. The list is also kept as
  `roleSkills` on the task record.
- **Follow-up, not in this change:** re-sending the list on a `continue` that
  follows a compaction. A `continue` cannot change the role (no role flag), and
  the delta brief is written after the initial check, so it is listed in the
  report as a follow-up.
- **Docs rule (one rule, stated once):** an agent loads the skills its brief
  lists; the brief copies them from the agreed roles table; manifests only check
  agreement where the project has them. The on-demand sections are pointers,
  not a second rule.

## Gates

### G0 - Discovery and task record

- [x] Read the owning contracts: root `AGENTS.md`, the supervisor skill, the
      orchestrator skill, both role manifests, and the existing card-hook tests.
- [x] Confirm task-plan number 677 is free in `docs/plans/tasks/` and
      `docs/plans/tasks/done/`.
- [x] Keep this task file tracked with its `docs/llms.txt` line.

### G1 - Supervisor role skills

- [x] `supervisor-role-skills.mjs` owns table parsing, path resolution,
      manifest agreement, and the idempotent brief section.
- [x] `--roles-file` is validated at `start`, stored in the manifest, and kept
      across a worker restart.
- [x] `validateSpec` applies the check to every task with a role and records
      `roleSkills`; the brief-owning implementers receive the section.
- [x] Focused tests: table parsing, each refusal, manifest parity, and the
      idempotent/replacing brief write.

### G1b - One load rule and the superseded wording (coordinator review)

- [x] `sanad-orchestrator` §4 states the one operational rule; §8 keeps plain
      on-demand pointers with no second rule.
- [x] `graphify`, `sanad-agentic-developer`, and `sanad-pull-request-review`
      say to load every skill the brief lists and keep only readiness guidance.
- [x] `docs/llms.txt` line for the T20 record is corrected; the three finished
      task files carry one "superseded by D59" note each with their evidence
      untouched.

### G1c - Role sentences

- [x] `sanad-orchestrator` §1: one sentence that the roles table's skills are
      installed.
- [x] `sanad-orchestrator` §2: one sentence that a card sent back from
      `Owner Review` returns to `In Progress` when the rework attempt starts.
- [x] `sanad-agentic-developer`: one sentence that a writer runs the guard
      suites of BOTH agent and client when a shared contract (CLI grammar,
      protocol, size limits) is touched.

### G1d - Tracker CLI rework move

- [x] Branch `feat/189-owner-review-rework` in the tracker CLI repository.
- [x] A started `writer` attempt moves `Owner Review` to `In Progress`;
      `Closed` and every other role keep today's behaviour.
- [x] Tracker CLI tests green and committed; nothing installed, board untouched.

### G1e - Review round 2 (coordinator decisions)

- [x] Validation stays read-only: the brief is written only after every task of
      the batch passed admission and path-ownership checks. Regression: a
      rejected submission leaves the brief byte for byte unchanged.
- [x] A malformed manifest (syntactically valid JSON, wrong shape) gives the same
      one-line refusal; the missing-skill line also names the role.
- [x] A remote task with `--roles-file` is refused with one clear line; the
      boundary is documented in one sentence. No remote resolution.
- [x] No separate timing-sensitive fixture: the start lifecycle test is dropped
      and its unit-level parts are covered without a live supervisor; the whole
      supervisor suite is green beside the other suites.
- [x] Apply the reviewer's cuts: parse the table once per intake, resolve each
      path once, sort once, private helpers, one place for the option contract,
      no null fields when the option is not given; the module ends clearly below
      187 lines.
- [x] `continue` (including after compaction or with `--new-session`) does not
      add the list; it stays the listed follow-up and the docs say so plainly.

### G2 - Verification and delivery

- [x] Regenerate the bundled skills once at the end.
- [x] Supervisor suite, bundle tests, and tracker CLI tests green with
      durations (independent suites in parallel).
- [x] Latest local `main` merged into the branch.
- [x] Tree clean and the branch pushed to `gitlab`.
- [x] `REPORT.md` written outside the worktree.

## Acceptance Criteria

- [x] Given a run started with `--roles-file` and a task naming role `writer`,
      when the spec enters the run, then the task's brief contains the role's
      skills once, each with a resolved path.
- [x] Given a roles row naming a skill that is installed nowhere the task can
      see, when the spec is submitted, then the supervisor refuses with one
      line naming the role, the skill, and where it looked.
- [x] Given a roles row that disagrees with the repository manifests, when the
      spec is submitted, then the refusal names both lists.
- [x] Given no `--roles-file`, when a task with a role runs, then nothing new
      happens and no brief is written.
- [x] Given the same spec submitted twice, then the brief keeps exactly one
      role-skills section.
- [x] Given a `writer` started attempt on an `Owner Review` card, then the card
      is `In Progress`; a `Closed` card and another role's `Owner Review` card
      do not move.

## Definition of Done

- [x] `node --test test/*_test.mjs` from the supervisor skill directory passes.
- [x] The bundled-skills Dart tests pass after regeneration.
- [x] The tracker CLI tests pass in its own repository.
- [x] Every changed skill and reference is updated in the same change.
- [x] No live supervisor, queue, or runtime was started, stopped, or signalled.
- [x] Task file and `docs/llms.txt` are consistent; landing moves this file to
      `docs/plans/tasks/done/`.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---|---|---|---|

Estimate vs actual: time -; lines -; weight -; review rounds -
