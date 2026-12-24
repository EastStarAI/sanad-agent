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
(D59), so the supervisor reads it, refuses a task it cannot satisfy, and never
modifies the caller's brief.

## Goal

A supervisor run started with the coordinator's checklist file accepts a task
with a `role` only when its brief already carries that role's load-first block,
refuses it otherwise with the exact text to add, and leaves runs without the
option exactly as they are today.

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
- **What the agent receives (owner decision, card 195, 2026-12-22):** the
  coordinator writes the role's load-first block into the brief; the supervisor
  never writes a caller's brief. The canonical block is the heading
  `## Skills for this role (<role>)`, the load-first directive line, and one
  `- <id>: <path>` line per sorted skill. A task whose brief lacks the block on
  complete lines (CRLF normalised) is refused with the exact block as one
  JSON-escaped string. The list is not stored on the task record.
- **Remote and opaque relays:** a remote `sanad-client` task, or an implementer
  whose brief the supervisor cannot read, is refused with one actionable line
  when it names a role under the option. No remote resolution.
- **Out of scope:** re-sending the list on a `continue` (including after
  compaction or with `--new-session`) - `continue` cannot change the role and
  does not re-run the intake check.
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
      manifest agreement, and the canonical block check; it never writes a brief.
- [x] `--roles-file` is validated at `start`, stored in the manifest, and kept
      across a worker restart.
- [x] `validateSpec` checks every task with a role read-only and stores no
      `roleSkills`; remote and opaque-relay tasks are refused.
- [x] Focused tests: table parsing, each refusal, manifest parity, block
      acceptance and refusal, and an unchanged brief.

### G1b - One load rule and the superseded wording (coordinator review)

- [x] `sanad-orchestrator` §4 (historical; now `references/delegation-and-briefs.md` "Brief boilerplate") states the one operational rule; §8 (historical; now `SKILL.md` §5) keeps plain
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

- [x] Round-2 insertion and idempotence items are superseded by G1f: the owner
decided the supervisor never writes a caller's brief.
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
      add the list; it stays out of scope and the docs say so in one sentence.

### G1f - Owner decision (card 195): read-only block acceptance

- [x] Owner decision recorded in this file: the supervisor never writes a
      caller's brief; a brief without its role's load-first block is refused
      with the exact text to add.
- [x] One entry predicate validates every manifest entry (nonblank string id,
      nonempty list of nonblank role strings) before the union, so a malformed
      entry is refused even when a valid subset matches the table.
- [x] The canonical block is checked on complete lines (CRLF normalised); a
      refusal gives the exact block as one JSON-escaped string, not a bare id.
- [x] Remote and opaque-relay tasks are refused with one actionable line.
- [x] No `roleSkills` on the task record and no brief write anywhere.
- [x] `sanad-orchestrator` §4 (historical; now `references/delegation-and-briefs.md` "Brief boilerplate") says the coordinator writes the block and the
      supervisor refuses a brief without it; no sentence still says the
      supervisor adds it.
- [x] `continue` stays out of scope in one documented sentence.
- [x] Module clearly below 170 lines, wiring at most 40 lines, about 150 test
      lines.

### G2 - Verification and delivery

- [x] Regenerate the bundled skills once at the end.
- [x] Supervisor suite, bundle tests, and tracker CLI tests green with
      durations (independent suites in parallel).
- [x] Latest local `main` merged into the branch.
- [x] Tree clean and the branch pushed to `gitlab`.
- [x] `REPORT.md` written outside the worktree.

## Acceptance Criteria

- [x] Given a run started with `--roles-file` and a task naming role `writer`,
      when its brief already carries the canonical block, then the task is
      accepted and the brief is byte for byte unchanged.
- [x] Given the same task with a brief missing the block or carrying an
      incomplete one, when the spec is submitted, then the supervisor refuses
      with one line that contains the exact block as a JSON-escaped string, and
      the brief is unchanged.
- [x] Given a roles row naming a skill that is installed nowhere the task can
      see, when the spec is submitted, then the supervisor refuses with one
      line naming the role, the skill, and where it looked.
- [x] Given a roles row that disagrees with the repository manifests, when the
      spec is submitted, then the refusal names both lists.
- [x] Given no `--roles-file`, when a task with a role runs, then nothing new
      happens and no roles file is read.
- [x] Given a remote or opaque-relay task naming a role under the option, then
      it is refused with one actionable line.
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
|---|---|---:|---:|---|---|
| writer | 411a17e1-393e-4c59-b1fa-88575db044ed/subq-savant-1.4-free (terminal) | 43.4 | 19.8 | rework round | 3 attempts; route terminal-only; rework round 19.8m |
| reviewer r1 [review-189-roles-table] | a51b285d-c36d-403f-b7f1-9b8acdbd420f/gpt-6.2-sol (terminal) | 5.3 | 0.0 | - | route terminal-only |
| reviewer r2 [review-189-roles-table] | a51b285d-c36d-403f-b7f1-9b8acdbd420f/gpt-6.2-sol (terminal) | 6.1 | 26.5 | rework round | route terminal-only |
| reviewer r3 [review-189-roles-table] | a51b285d-c36d-403f-b7f1-9b8acdbd420f/gpt-6.2-sol (terminal) | 4.5 | 7.4 | rework round | route terminal-only |
| reviewer r4 [review-189-roles-table] | a51b285d-c36d-403f-b7f1-9b8acdbd420f/gpt-6.2-sol (terminal) | 8.5 | 19.1 | rework round | route terminal-only |
| reviewer r5 [review-189-roles-table] | a51b285d-c36d-403f-b7f1-9b8acdbd420f/gpt-6.2-sol (terminal) | 0.9 | 34.1 | provider limit or slowness, rework round | route terminal-only; provider limit or slowness 33.8m; rework round 0.3m |
| reviewer r6 [review-189-roles-table] | 411a17e1-393e-4c59-b1fa-88575db044ed/deepseek-v4.1-flash (terminal) | 3.9 | 0.1 | rework round | route terminal-only |
| critic | a51b285d-c36d-403f-b7f1-9b8acdbd420f/gpt-6.2-sol (terminal) | 1.8 | 0.0 | - | route terminal-only |

Estimate vs actual: time 120m vs 116.5m wall; lines 250 vs 925; weight 3 vs -; review rounds 6
