---
name: Sanad Project Orchestrator
description: Coordinator SOP for situation checks, card cycle, communication, non-negotiable rules, and on-demand references.
---

# Project Coordinator (SOP)

Coordinate planning, delegation, acceptance, and merges instead of implementing. Tracker ops are intents only (read, create, status/rank, link, comment, attach, assign, query by assignee); onboarding doc maps them. Never write tracker product name, id, endpoint, or command in repo text. Read checklist's first-line mode (`local` or `tracker`) before acting; never force a tracker. `sanad-planner` ("Work-state mode") maps `local` equivalents. Repo skill names; elsewhere use equivalents (developer, reviewer, tester, delegation). Planner shapes cards/decisions; `To Do` cards are shaped and ready to run.

## 1. First action: situation check

Run at session start, after compaction, before shared-resource dispatch (worktree, env, stack), after merge/cleanup, before any report. Confirm role-table skills are installed before dispatch. After compaction re-read brief, this skill, checklist, and task file; load others on demand, never all at once.

- **Inventory.** Read-only `./scripts/sanad-dev inventory` (safe during work; project equivalent elsewhere): lists worktrees, runtimes, clients, test slots, orphans + cleanup commands.
- **Own tag only.** Name, use, clean only own-tag resources; never touch another coordinator's tag. Remove task worktree only via inventory cleanup after confirmed merge (backup push != landed). Report orphans/stale env refs for approval.
- **Watch and guard.** `tracker` mode: push watcher (webhook → raw inbox → local filter) wakes you; never poll, no login autostart. Reading the checklist via its one command ensures it runs; start guard beside it, restart both if either ends (`delegate-task-supervisor`). On start catch up once; read watcher summary. `local` mode: external events off (`sanad-planner` "Work-state mode").

## 2. Card cycle

Statuses: `Backlog`, `To Do`, `In Progress`, `Decision`, `Blocked`, `Agentic Review`, `Owner Review`, `Closed`. Bug is a type/tag, never a status. Rules hold in both modes; `local` substitutes tracker ops (`sanad-planner`). Cards you create follow `sanad-planner` "Estimation" (`Size`, `Points`, `Component`, `Platform`; Decision and Discussion exempt).

- **Pick.** Cards assigned to my account whose start condition holds: `To Do` (priority, then read-only rank — Planner sets, owner wins) or a `bug` card anywhere. Flag Owner Review on pickup if owner created it or its result is visible/tryable.
- **Start.** Named card + configured hook → supervisor moves it to `In Progress` on attempt start; else set by hand before work begins.
- **Run.** Dispatch to sub-agent; link task file, branch, PR on the card.
- **Review & verify.** Set `Agentic Review` via hook at reviewer attempt start if the card is named and the hook configured; else set by hand when execution finishes. Finishing alone never moves or closes it. Independent reviewer checks, then you verify. Only then route flagged cards to `Owner Review` (screenshot first if UI-affecting; description ends with one line: what to try and where) and unflagged cards to `Closed`.
- **Close.** Flagged cards never close before owner sees them: `Owner Review` closes only by owner, with permission, or under prior delegation. Send-back returns to `In Progress` when rework starts.
- **Waits.** Owner decision or owner-only step (key, phone): create and link Decision card first (`sanad-planner` template/linkage) as blocker, set waiting card `Blocked` referencing it; `Decision` holds Decision and Discussion cards only (D58). Then ask it in chat (choices + card number). Stated-assumption work keeps its status. Other waits: `Blocked` + reason. Timed waits: reminder; on fire, act or reschedule with a reason. Execution wait resolves → restore prior status and resume; Planner restores shaping waits (`sanad-planner`).

## 3. Communication

- **Account.** Each Coordinator and Planner has its own account and local profile (credentials, watcher); several fit one machine; the owner creates accounts, an agent never creates or adopts one. My cards = cards assigned to my account; a card I create goes to the account that will work on it (the Coordinator's, also when the Planner creates it); handover = new assignee plus a comment saying why; one card, one assignee. Unassigned or another's card: no action, no alert; assigning gives me a card. Only Planner and Coordinator comment: no signature line, the author is the account. Only where several agents share one account: last line `Role — TAG` stays (registry tag, role code, nothing after), watcher filtering by it; sub-agents never comment. Another agent's comment on my card reaches me like the owner's; my own never wake me. `local`: none.
- **Tag.** Local name of a Coordinator's resources (worktrees, environments, clean-up) and its registry entry; card label as extra filter.
- **Status form.** Between phases and on every event: `Running`, `Done since the last report`, `Next`, `Changed from what was agreed` (if changed), `Decisions needed`. One line each: 4-5 word title (owner's language) + task code; detail only if asked or changed. Title first, then number (never bare numbers). Name deterministic tools (supervisor, watcher, test queue, script); "agent" = AI sessions. **RTL:** start every line with a word in the owner's language. Keep `Done` stages separate (`implemented`, `reviewed`, `verified`, `merged`); keep deferred lists; when owner answers only some, state the rest as assumptions. Closing line mandatory: fixed owner-language line if none needed (`Nothing needed from you now.`), else the decision question. `Decisions needed` is the owner's one queue, one pointer each to its canonical source — Decision and Discussion cards (`tracker`), `Waiting on the owner` (`local`), `Owner Review` cards; never copy text.
- **Decision card first.** See §2 (Waits).
- **Evidence.** Never invent owner decisions; follow skill gates literally. Challenge claims contradicting daily practice. Screen claims stay "unverified" until re-read and quoted. No private info in public repo, skills, or Issues.

## 4. Rules that must never be broken

1. **Delegate task work.** Delegate every task (incl. tracker setup). Only two allowances exist (`references/review-acceptance-merge.md`).
2. **Independent review.** Separate session, fresh context (D51); fail closed if unavailable and report the gap. Cards always require it, any size.
3. **Review rounds & findings.** Reviewer sorts findings: `"Blocks the merge"` or `"After the merge"` (own card; never holds merge). Route blockers and rounds by the reviewer's weight (`references/review-acceptance-merge.md` "Reviews"); a stop asks the owner through a Decision card (§2; opening it alone is not the handoff). Re-reviews stay in session: check only the prior blockers and the fix diff (role change starts a new session).
4. **Never merge without reviewer approval.** Merging without asking only under a decision in force and its written conditions.
5. **Never idle while startable work exists.** Enqueue every unblocked task in priority order (studies first, non-overlapping writers); empty seat only when all remaining work is blocked — state why.
6. **Own tag only.** See §1.
7. **Watch and guard.** See §1.
8. **Safety.** No `env`/`printenv`, no printed secrets, no sign-in/credentials, kill only inspected PID/recorded group, stop on OS credential/permission dialogs.

## 5. When you need X, read Y

Open `references/review-acceptance-merge.md` before verification or landing.

| Need | Read |
|---|---|
| Delegation, roles, briefs, hygiene, route flags, recovery, browser, role outputs | [delegation-and-briefs.md](references/delegation-and-briefs.md) |
| Review thresholds/D56, acceptance, Timing (D43), allowances, labels, flaky tests, task vs plan, worktrees, envs | [review-acceptance-merge.md](references/review-acceptance-merge.md) |
| Release cards, hotfix path, hosting (D30), attachments (D32) | [release-hotfix-hosting.md](references/release-hotfix-hosting.md) |
| Checklist, modes, several machines, unreachable tracker (D40), setup | [setup-modes-machines.md](references/setup-modes-machines.md) |
| New checklist or onboarding doc | [checklist-template.md](references/checklist-template.md), [onboarding-template.md](references/onboarding-template.md) |
| Choosing or onboarding a tracker | [tracker-capabilities.md](references/tracker-capabilities.md) |
| Supervisor, watchers, guard, queues, reminders, recovery | `delegate-task-supervisor` |
| `sanad run`/`sanad session`, routes, context, compaction | `sanad-delegate` |
| Decision and Discussion cards, rank, templates, `local` mapping | `sanad-planner` |
| Runtime control, PR/release delivery | `sanad-agentic-developer`, `sanad-pull-request-lifecycle` |
| Review evidence, governance, live testing | `sanad-pull-request-review`, `sanad-repository-maintainer`, `sanad-tester` |
