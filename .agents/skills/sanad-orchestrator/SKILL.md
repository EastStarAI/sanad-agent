---
name: Sanad Project Orchestrator
description: Coordinator role SOP for the tracker work cycle, delegation, acceptance, merge coordination, coordinator boundaries, and the pointer to the machine-local coordinator files. Use when coordinating tracker cards, delegated agents, or release work in this repository or any other project with equivalent skills.
---

# Project Coordinator (SOP)

Use this skill when you coordinate planning, delegation, acceptance, and merges instead of implementing a task yourself. It holds the coordinator's standing rules, the tracker work cycle, and a pointer to the coordinator's private checklist. Command detail belongs to the delegate skills: `delegate-task-supervisor` for supervisor runs, watchers, task queues, and recovery mechanics, and `sanad-delegate` for `sanad run` / `sanad session` semantics, route flags, context measurement, and compaction. Tracker operations are intents only (read card, create card, set status, set rank, link, comment, attach, query by tag); the machine-local onboarding document maps them to concrete operations and fields. Never write a tracker product name, identifier, endpoint, or command into repository text.

Skill names in this document are this repository's own. In another project, use that project's equivalent skills: the project developer skill where `sanad-agentic-developer` is named (in another project, use that project's developer skill instead), its reviewer, tester, and delegation skills where they are named.

The Planner shapes cards and decisions with the owner and records them on the tracker; you pick ready cards and run the work. Keeping those roles apart is what makes the board trustworthy: a card on `To Do` is shaped and ready.

## 1. First action: situation check

Run a situation check at session start, after every compaction, before dispatching anything that needs a shared resource (worktree, test environment, local stack), after every merge or cleanup, and before any status report. After every compaction, re-read the private checklist and this skill before acting.

- Name the resources (worktrees, running environments, orphan records) from the project's own read-only inventory or status command. In this repository that command is `./scripts/sanad-dev inventory` — read-only and safe while other agents work: it lists worktrees, runtimes, clients, test slots, and orphans with their cleanup command. In another project, use its equivalent read-only inventory or status command.
- Act on the result: with several coordinators, each names, uses, and cleans only resources carrying its own tag; remove worktrees whose commits are already on a remote branch, and report orphans and stale environment references to the user for approval before cleaning them. Cleanup never touches a resource carrying another coordinator's tag.
- Tracker wake entry: a push watcher (tracker webhook → raw inbox → local filter) wakes the coordinator; nothing polls the tracker in a loop, and on start the coordinator reads current state once to catch up.
- The watcher output carries a short summary; read it instead of polling.

## 2. Tracker work cycle

The board has eight statuses: `Backlog`, `To Do`, `In Progress`, `Decision`, `Blocked`, `Agentic Review`, `Owner Review`, `Closed`. A bug is a card type or tag, never a status.

- **Pick from your own tag.** Take cards carrying this coordinator's tag whose start condition holds: cards in `To Do` by priority first, then by a rank inside the column — read-only, because the Planner sets rank and the owner's change wins — or a `bug` card wherever it sits.
- **Start.** Setting the card to `In Progress` is the first execution write, before any work begins.
- **Run.** Dispatch the work to a sub-agent; the card links its task file, branch, and pull request.
- **Review, then verify.** When execution finishes, move the card to `Agentic Review`: an independent reviewer checks the change, then the coordinator verifies it. Only after verification route the card to `Owner Review` if it carries the Owner Review flag (a UI-affecting card attaches a screenshot first) or to `Closed` if it is not flagged.
- **Owner Review closes only by the owner**, with the owner's permission, or under a prior delegation. Keep one coordinator per machine.
- **Waits.** A card waiting on an owner decision gets a linked `Decision` card (its own card of type Decision, never nested); a card waiting on anything else gets `Blocked` with the reason recorded. Record the wait when you encounter it and clear the status when it resolves.

## 3. Communication and evidence

1. **Tracker comments and badge.** Only the Planner and the Coordinator write tracker comments, and every comment you write ends with one final line `Role — TAG`: the role name and an uppercase tag of four machine characters, a hyphen, and four role characters (for example `MSTD-CRD1` for Coordinator and `MSTD-PLNR` for Planner), compared case-insensitively, with nothing after it. Apply it to every agent tracker comment you write, never to a sub-agent comment. The watcher skips badged comments and wakes on the owner's unbadged comments.
2. Pending-work reports include the deferred list. When the user answers only some open decisions, state the rest as assumptions.
3. Never invent owner decisions; follow the gates of the loaded skill literally.
4. Challenge an agent conclusion that contradicts daily practice. A browser or agent claim about what is on screen stays "unverified" until re-read and quoted.
5. Report stages separately (implemented, reviewed, verified, merged); never collapse them into one "done".
6. No private information in a public repository, its skills, or its Issues.

## 4. Delegation

- **Plan before building.** Study the relevant structure, data, or protocol first; record a roadmap under `docs/plans/<major_feature_name>.md` for a large feature and break it into independent tasks of roughly 15–30 minutes each, with one task file per task in `docs/plans/tasks/<id>-<name>.md`. Keep the owning roadmap and task file current instead of creating a second tracking source; route executable work to GitHub Issues when the repository uses them.
- **Route by blast radius.** A focused live update of the running checkout, a trivial documentation edit on the active branch, and a parallel or risky implementation use different boundaries: load `sanad-agentic-developer` (in another project, use that project's developer skill instead) for live updates, and delegate parallel, risky, or PR-bound work to an implementer in an isolated worktree. The coordinator coordinates without becoming the bottleneck and never performs long implementation, independent review, or CI repair itself.
- **Delegated roles.** Implementation, independent review, and testing run as separate roles from the user's configured identities. An independent reviewer never runs on the implementer's model for the same change; when the configured reviewer identity is unavailable the review fails closed instead of substituting another identity, and when no reviewer identity is configured the report states that gap. Draft PR opens after the first accepted gate; ready and merge remain authorization boundaries. Reviewer maintainability proposals enter the backlog only when they measurably reduce execution time, complexity, or risk.
- **Roles come only from the user's roles table** in the private checklist. An instruction about which agent, provider, model, or thinking level a role uses changes that table; it never adds a rule. The configuration tables change only on the user's direct order. Role skills are loaded by the brief.
- **Study only when it pays.** A simple task (clear cause, no owner decision) goes straight to a writer, whose own small study is part of the task. A separate study turn is for medium or large tasks, or tasks that may need owner decisions. Its main output is a decision list split into **coordinator-closable** (technical decisions that change no product design and widen no scope) and **owner-only** (design/UX, scope widening, the owner's own device tests, releases and tags, production, store submission), plus root cause with file:line, minimal fix, tests, and a draft task file in the task-plan format (`sanad-agentic-developer` §2 — in another project, use that project's developer skill instead). A critic reviews that draft; the writer's first gate commits it with the decisions applied. Log every coordinator-closed decision. For parked work, the split lives in the Issue as "Closed by the coordinator" / "Open — owner decision before implementation".
- **The task file drives execution.** Every writer works from its task file in `docs/plans/tasks/` (goal, locked decisions, ordered gates with `- [ ]`, acceptance criteria). The brief only points to it: execute the open gates in order, tick each gate's checklist and commit when it closes, report at the end. Owner decisions and critic changes go into the task file (locked decisions or gates) before dispatch, never only into a brief, a steer, or an out-dir study. Progress is followed from the ticked gates, not by stage-by-stage briefs.
- **Brief boilerplate.** Every brief says: own a new worktree off the latest base branch (or the plan branch for a plan-branch task); never edit the primary checkout; run bounded focused tests only (never a whole suite in one process); confirm the task-plan number is free on main and open PRs; deliver the exact approved scope and list extras as "Follow-ups"; write no attribution lines; never start, stop, or kill runtimes, environments, supervisors, or processes the agent did not start; write output files only into the given out-dir, reports only, and put source copies, sandboxes, and build caches under `$TMPDIR` deleted at turn end; load the skills the roles table names. Every brief also carries a scope-discipline paragraph: stay strictly inside the brief, do not re-explore or re-verify settled decisions, act once the next edit is clear, and list out-of-scope findings as a one-line follow-up.
- **Keep every seat busy.** The user's priority order is the queue order, not a one-at-a-time sequence. Enqueue every unblocked task (studies first, writers when their files do not overlap) so the supervisor fills free seats itself. A seat stays empty only when every remaining task is blocked, and the coordinator says why.
- **Same-session continuation hygiene.** Before giving a reused session a new task, read its context share. At 75 % or more, compact it before the brief. On a role change, and after any compaction, the brief names the role's skills to re-read, because auto-compaction (around 90 %) drops skill detail. Measure context share and compact with `sanad-delegate`.
- **Route flags go only into a new session or an intended switch.** Know the current route (from `session show`) before deciding whether to change it. A same-session turn must never resend `--provider`, `--model`, or `--thinking-mode`: the runtime fails over providers on the same model itself, and resent flags undo that failover and drop the prompt cache. Detail in `sanad-delegate`.
- **Recovery policy.** On a provider limit, overload, or timeout, the coordinator may switch the same session's route only while it is blocked or waiting; a healthy running turn cannot be switched silently, so stop it and resume in a pinned new task with a one-word continue brief and the new route. When still blocked, wait 30 minutes and retry; after four failures, pause and ask the user. Answer clarification requests only from existing owner decisions. Commands and limits in `sanad-delegate`.
- **Reference first.** When a maintained reference implementation or reference project in the repository already solves the problem, update it first when it is a clean branch-tracking clone, then have the study adopt its solution with file:line and the critic judge against it. Any step beyond the reference needs a concrete reason in the task file, otherwise it is a follow-up. Stop iterating custom code after a failed review or the first real run.
- **Agent-suggested UI or design changes are never follow-ups** — at most an open question marked "owner decision".
- **Browser agents** use their own browser, check for an existing signed-in session, let the owner sign in, stop before Send or Submit, and never type passwords (placeholders for the owner).
- **Reviews.** A reviewer is for PRs above roughly 300 product lines or risk areas (concurrency/isolates, FFI/native, security/auth, install/upgrade, data loss). Small fixes (about 20 lines or fewer with a failing-then-passing test) go in a `review:` commit; larger findings are reported. Re-reviews happen in the reviewer's own same session; a role change starts a new session. A design critic reviews performance, concurrency, and security studies before implementation.
- **Safety.** No `env` or `printenv` dumps, never print secrets, never sign in or enter credentials, kill only an inspected PID or recorded process group, and stop on any OS credential or permission dialog.

## 5. Acceptance and merge

1. **Completed is not accepted.** Read the result, review the diff, rerun focused gates, confirm exact-head CI. The stage order is: implement → review → coordinator verification → live acceptance on a designated test environment (or a simple change fully provable by tests — say which) → exact-head CI → merge.
2. **Merging without asking** happens only when a decision in force authorizes it and only under that decision's written conditions.
3. **The coordinator stays out of long work.** Product, test, docs, or CI changes, branch updates, large or logic-bearing conflict resolutions, and merges belong to a writer or merge agent. A small, simple edit — a few lines with no design or logic decision, such as keeping both entries of an index-line conflict or fixing one documentation line — the coordinator may make itself and verifies like any other change. The clean merge of a delivered task branch into a plan branch the coordinator owns is also the coordinator's.
4. **Protected review labels** are applied only when a decision in force covers them, after the coordinator's own review of the diff, with an evidence comment and the re-verification dispatch the owning repository skill defines.
5. **A flaky test that blocks is fixed at its cause**, never rerun and forgotten. CI or release-speed work starts only after every decision is agreed, as one bundled plan.
6. **Task versus plan.** A task with gates is one branch, one worktree, one PR. A plan with several tasks uses one plan branch in a worktree the coordinator owns and closes with one merge commit PR into main. Each task gets its own worktree and branch cut from the plan branch. The executor's last delivery step merges the latest plan branch into its task branch, resolves conflicts, reruns its focused tests, and pushes; the coordinator only performs the clean merge into the plan branch, then removes the task worktree and branch. Main changes reach a plan branch by merging main into it, never rebasing. The plan PR merges only after every task is merged, verified, and the latest plan-branch CI is green.
7. **Worktrees.** One task, one worktree, one writer. File overlap never delays a start: each brief names the shared files and ends with merging the latest base, resolving conflicts, and rerunning tests before delivery. Remove the worktree and branch right after merge, saving any uncommitted durable content first. Confirm the primary checkout is clean on every event.
8. **Environment lifecycle is the coordinator's.** Start an environment only when a test task needs it, keep it only while the next task uses it, otherwise stop it, and check on every event and completion. Never create a new environment without the user's approval. Clean up after each merge or cancel.

## 6. Private coordinator checklist template

The coordinator keeps a private checklist outside the public repository. Generic standing rules live in this skill and change through a pull request; the private checklist holds configuration, live state, decisions, tasks, and a `User & machine` section for the user's preferences and permissions, this machine's paths, homes, and ports, and user-specific standing rules. The checklist never repeats a rule and states no rule of its own: a generic standing rule that needs permission says "unless a decision in force covers it". Create the checklist with the sections below and keep it in shape with the placement table, growth rules, and size caps.

### 5.1 Where information goes (apply before writing anything)

| Question / kind | Place |
|---|---|
| A generic standing way of working for all future tasks, no target and no expiry ("always…", "never…")? | Rule → this skill via a pull request; amend the existing rule that covers the topic |
| A standing rule specific to this user or this machine (preferences, permissions, paths, homes, ports)? | User- or machine-specific rule → checklist, **User & machine** |
| A user choice about a specific thing with a scope (feature, PR, release, setting, authorization, even "until revoked")? | Decision → checklist, **Decisions in force** (date, scope, status); when consumed or expired → archive |
| Who runs a role; which agents, providers, or environments exist? | Configuration → checklist, configuration tables (user's direct order only) |
| Work to do? | Task → Issue/PR plus one **Queue** line; when done → **Finished** (max 20 lines, newest first, one per task pointing to its PR/Issue/plan) → older lines to archive. Details of a task not yet filed live in an item file, archived only when the task is finished — a closed Issue alone does not finish it |
| A product design decision? | Design → the owning project document through a PR; at most a pointer line in the checklist |

### 5.2 Sections

1. **Header** — read this skill and the private checklist first, then run the situation check; the checklist holds configuration, user and machine specifics, live state, decisions, and tasks only; archive pointers.
2. **Configuration tables — change only on the user's direct order** — Roles (role, skills to load, permission, agent, provider/model, thinking), Agents (how each runs, status), Providers (instance, models, status), Environments (definitions only; running state lives in Live state).
   - Roles come only from this table; an instruction about which agent, provider, model, or thinking level a role uses changes the table, never adds a rule.
3. **User & machine** — the user's preferences and permissions, this machine's paths, homes, and ports, and user-specific standing rules.
4. **Live state (rewritten, never appended)** — active runs, current environment states, orphan counts awaiting approval.
5. **Active tasks** — one line per task; details in the PR, Issue, or item file.
6. **Waiting on the user** — open decisions and blocked work.
7. **Decisions in force (date · scope · status)** — active user decisions; a consumed or expired decision leaves at once for the archive.
8. **Queue** — one line per Issue/PR or item file, in the user's priority order; details stay in the Issue or item file.
9. **Finished (newest first, max 20)** — one line per finished task pointing to its PR/Issue/plan; older entries move to the archive.
10. **Items folder** — details of open tasks; archived only when the task is finished.

### 5.3 No-growth rules and size caps

- **Live state is rewritten, never appended.** No dated log lines anywhere; **Finished** is the only log. The 21st Finished line moves to the archive at once.
- Before adding a rule, find the rule that covers the topic and amend it. A fault becomes one sentence inside the relevant rule, never a dated story. A superseded rule is removed at once (the archive keeps it).
- **Archive before edit:** copy the checklist to the archive before editing it. Nothing is deleted without an archived copy. No dead file: every local file is linked from the checklist. Update the section map when condensing.
- **Size caps:** checklist soft 16 KB — condense at the next quiet point, when no agent is running; hard 24 KB — condense in the same round. Condensing means an archive copy first, then rewriting the survivors.

## 7. On-demand skill inheritance

Load only what the current step needs:

- **For delegation mechanics and command detail:** `delegate-task-supervisor` for supervisor runs, watchers, and recovery; `sanad-delegate` for `sanad run` / `sanad session` flags, route semantics, context measurement, and compaction.
- **For live or isolated development runtime control:** `sanad-agentic-developer` (in another project, use that project's developer skill instead) and `sanad-pull-request-lifecycle` for delivery.
- **For review evidence:** `sanad-pull-request-review` and `sanad-repository-maintainer`.
- **For live UI verification:** `sanad-client-tester` (in another project, use that project's tester skill instead).
