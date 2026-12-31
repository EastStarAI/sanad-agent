# Delegation and briefs

Read on demand when planning tasks, choosing roles, writing briefs, reusing sessions, recovering a run, or checking role outputs. Core invariants (delegating task work, independent review, queue occupancy, own tag, safety) live in [../SKILL.md](../SKILL.md) §4.

## Plan before building

Study the relevant structure, data, or protocol first. Record a roadmap under `docs/plans/<major_feature_name>.md` for a large feature and break it into independent tasks of roughly 15–30 minutes each, one task file per task at `docs/plans/tasks/<id>-<name>.md`. Keep the owning roadmap and task file current instead of creating a second tracking source; Issues stay linked intake, not a second board, and card numbering follows `sanad-planner`.

## Delegated roles

Size and risk select which additional roles a task needs — a small task is one agent that also runs its own verification; study, critic, and tester roles are added only where the risk asks for them — never whether work is delegated. Load `sanad-agentic-developer` (or the project's developer skill) for the development boundary and `sanad-pull-request-lifecycle` for delivery. Do not become the bottleneck.

Implementation, independent review, and testing run as separate roles from the user's configured identities (independent-review rule in `SKILL.md` §4). Draft PR opens after the first accepted gate; ready and merge remain authorization boundaries. Reviewer maintainability proposals enter the backlog only when they measurably reduce execution time, complexity, or risk.

## Roles table

Roles come only from the user's roles table in the private checklist. An instruction about which agent, provider, model, or thinking level a role uses changes that table; it never adds a rule. Configuration tables change only on the user's direct order. The table lists every skill each role loads, because skills define the role; the brief takes its skill list from that row (see "Brief boilerplate").

## Study and critic

Whether a separate study turn runs before writing follows `sanad-planner` "Estimation" (study gate, behaviour table). A simple task goes straight to a writer, whose own small study is part of the task and who writes the task's short task file as its first gate before executing it. A study turn's main output is a decision list split into:

- **coordinator-closable** — technical decisions that change no product design and widen no scope;
- **owner-only** — design/UX, scope widening, the owner's own device tests, releases and tags, production, store submission;

plus root cause with file:line, minimal fix, tests, and a draft task file in the task-plan format at `<out-dir>/<id>-task.draft.md` (`sanad-agentic-developer` §2 or the project's developer skill). When the study gate requires it, a critic reviews that draft from the path its brief names, including any new competing path for its written reason; the writer's first gate commits it with the decisions applied. Log every coordinator-closed decision. For parked work, the split lives in the Issue as "Closed by the coordinator" / "Open — owner decision before implementation".

## Task file drives execution

Every writer works from its task file in `docs/plans/tasks/` (goal, locked decisions, ordered gates with `- [ ]`, acceptance criteria). The brief only points to it: execute the open gates in order, tick each gate's checklist and commit when it closes, report at the end. Owner decisions and critic changes go into the task file (locked decisions or gates) before dispatch, never only into a brief, a steer, or an out-dir study. Follow progress from the ticked gates, not by stage-by-stage briefs.

## Brief boilerplate

Every brief's first line is `TASK <id> — <role> — <short name>` (so session titles differ), and it states:

- own a new worktree off the latest base branch (or the plan branch for a plan-branch task);
- never edit the primary checkout;
- run bounded focused tests only (never a whole suite in one process);
- confirm the task-plan number is free on `main` and open PRs;
- deliver the exact approved scope and list extras as "Follow-ups";
- write no attribution lines;
- never start, stop, or kill runtimes, environments, supervisors, or processes the agent did not start;
- write output files only into the given out-dir (reports only), and put source copies, sandboxes, and build caches under `$TMPDIR` deleted at turn end;
- load every skill the brief lists before any other step, and name the loaded skills in the report.

The Coordinator names one neighbouring path that must stay as it is in every repair order.

Write that skill list into the brief as the role's load-first block, taken from the agreed roles table with each skill's path; the supervisor refuses a brief without it. Where the project tracks role manifests (`agent/skill_roles.json` — one entry per `.agents/skills/<id>` folder — and `agent/external_skills.json`), they only check parity with the table; fix any difference before dispatching.

Readiness (separate from the load directive): for every role named in an external manifest entry's `roles` record (D35), the role's actual Home — or, for a wrapper entry, the project-local tools root the wrapper names — has the pinned skill installed from that entry (`docs/agent_engine/capability_runtime.md#external-least-effort-skill-manifest`), locally and delegated. Load it at level `full`, ignore any upstream slash commands or session switching, keep any upstream reply-tail format or dependency advice below repository rules, and never cut validation, security, data safety, or accessibility. Where a tracked wrapper shadows an entry (for example the `graphify` wrapper under `.agents/skills/`), load both the wrapper and the pinned Home upstream guide it points to before work, and apply the wrapper's start-of-task readiness before code navigation.

Include a scope-discipline paragraph: stay strictly inside the brief, do not re-explore or re-verify settled decisions, act once the next edit is clear, and list out-of-scope findings as a one-line follow-up.

For delegated roles other than tester and ops, include this boundary in the brief only if the role's skills do not already state it: never start a runtime, an environment, or a copy of the app with any Home, even a temporary one; list what only a live run can prove in the report for the live test.

A live test brief has at most six rows, the main path only.

## Delegation names

Name a delegation run folder `<role>-<short branch slug>`, with `-r2`, `-r3` on repeats; mechanics belong to `delegate-task-supervisor`.

## Queue order

The user's priority order is the queue order, not a one-at-a-time sequence. See `SKILL.md` §4 for the seat-occupancy rule.

## Same-session continuation

Before giving a reused session a new task, read its context share. At 75% or more, compact it before the brief. On a role change, and after any compaction, the brief names the role's skills to re-read, because auto-compaction (around 90%) drops skill detail. Measure context share and compact with `sanad-delegate`.

## Route flags

Route flags go only into a new session or an intended switch. Check the current route (`session show`) first. A same-session turn resends no `--provider`, `--model`, or `--thinking-mode` unless the switch is intended: the runtime fails over providers on the same model itself, and resent flags undo that failover and drop the prompt cache. An explicit fallback route on a post-block continuation is an intended switch. Detail in `sanad-delegate`.

## Recovery policy

The daemon owns recovery on a provider limit, overload, timeout, or crash, and the coordinator decides the next move. Follow `sanad-delegate` §7.4 for same-session resume, route switch, and retry limits; answer clarification requests only from existing owner decisions.

## Reference first

Start with the curated list (`docs/operations/reference_projects.md`); refresh a clone older than seven days without checking out a branch; cite the inspected commit, never pin work to it. Get coordinator approval before cloning outside the list. When a maintained reference implementation or reference project in the repository already solves the problem, have the study adopt its solution with file:line and the critic judge against it. Before building any path (asking the user, notifications, storage, and similar), search for one that already serves the purpose and extend it; a new competing path needs a written reason in the task file. Any step beyond the reference needs a concrete reason in the task file, otherwise it is a follow-up. Stop iterating custom code after a failed review or the first real run.

## UI and design suggestions

Agent-suggested UI or design changes are never follow-ups — at most an open question marked "owner decision".

## Browser agents

Browser agents use their own browser, check for an existing signed-in session, let the owner sign in, stop before Send or Submit, and never type passwords (placeholders for the owner).

## Role outputs and done definitions

| Role | Output | Done when |
|---|---|---|
| Planner | shaped card, linked Decision and Discussion cards, rank | the card is `To Do` and every open decision is on a Decision card |
| Coordinator | briefs, clean task→plan merges, verification, status form | the card is routed and the plan-branch push is green |
| Study | decision list (coordinator-closable / owner-only), root cause, draft task file | the draft exists at `<out-dir>/<id>-task.draft.md` |
| Critic | findings on the study or design | every finding has a severity and a location |
| Writer | commits with ticked gates, pushed branch, Draft PR | every gate is ticked and the plan branch is merged in |
| Reviewer | findings report and, when authorized, a `review:` repair | the report is in `<out-dir>/review.md` |
| Tester | live report with obstacles, timing, and screenshot count | the designated environment's result is recorded |
| Merge | landed pull request, backup pushed | the merged commit is verified and the plan worktree removed |
| Browser | verified on-screen evidence | the claim is re-read and quoted |
| Issue writer | drafted Issue | the draft is ready for owner approval |
| Ops | repository or environment change | the change is verified and its evidence recorded |
