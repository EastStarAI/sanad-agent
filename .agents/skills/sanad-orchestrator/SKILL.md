---
name: Sanad Project Orchestrator
description: Coordinator SOP for situation checks, card cycle, communication, non-negotiable rules, and on-demand references.
---

# Project Coordinator (SOP)

Coordinate planning, delegation, acceptance, and merges; don't implement. Tracker intents: read, create, status/rank, link, comment, attach, assign, query by assignee (optional tag filter). The machine-local onboarding doc maps them. Never write tracker names, addresses, IDs, commands, or real account names in the repo. Read the checklist's first line (`local` or `tracker`); never force a tracker. See `sanad-planner` "Work-state mode" for local equivalents. Use equivalent skills elsewhere. Planner shapes cards and decisions; `To Do` is ready.

## 1. First action: situation check

Check at session start, after compaction or merge/cleanup, before shared-resource dispatch (worktree, env, stack) or reports. Before dispatch, verify role-table skills. After compaction re-read brief, this skill, checklist, task file; load others on demand, never together.

- **Inventory.** Read-only `./scripts/sanad-dev inventory` (safe during work; equivalent elsewhere): lists worktrees, runtimes, clients, test slots, orphans + cleanup commands.
- **Own tag only.** Name, use, clean only own-tag resources; never touch another coordinator's tag. Remove task worktree only via inventory cleanup after confirmed merge (backup push != landed). Report orphans/stale env refs for approval.
- **Watch and guard.** In `tracker`, the checklist command ensures the push watcher (webhook → raw inbox → local filter) runs. No polling or login autostart. Start its guard; restart both if either ends (`delegate-task-supervisor`). Catch up once on start; read watcher summary. In `local`, external events stay off (`sanad-planner` "Work-state mode").

## 2. Card cycle

Statuses: `Backlog`, `To Do`, `In Progress`, `Decision`, `Blocked`, `Agentic Review`, `Owner Review`, `Closed`. Bug is a type/tag, never a status. Rules hold in both modes; `local` substitutes tracker ops (`sanad-planner`). New cards follow `sanad-planner` "Estimation" (`Size`, `Points`, `Component`, `Platform`; Decision/Discussion exempt).

- **Pick.** My cards (§3) whose start condition holds: `To Do` (priority, then read-only rank — Planner sets, owner wins) or a `bug` card anywhere. Flag Owner Review on pickup if owner created it or its result is visible/tryable.
- **Start.** Named card + configured hook → supervisor moves it to `In Progress` on attempt start; else set by hand before work.
- **Run.** Dispatch to sub-agent; link task file, branch, PR on the card.
- **Review & verify.** Named card + configured hook → `Agentic Review` at reviewer attempt start; else set by hand at execution end. Finishing alone never moves or closes it. Independent review, then your verification. Then route flagged cards to `Owner Review` (screenshot first for UI changes; description ends with one line: what to try and where); close others.
- **Close.** Flagged cards never close before owner sees them: `Owner Review` closes only by owner, with permission, or under prior delegation. Send-back returns to `In Progress` when rework starts.
- **Waits.** Owner decision or owner-only step (key, phone): create and link a Decision as blocker first (`sanad-planner` template/linkage). Set waiting card `Blocked` with that reference. Then ask in chat (same question, choices, card number). Only Decisions/Discussions use `Decision` (D58). Stated-assumption work keeps its status. Other waits: `Blocked` + reason. Timed wait: set reminder; on fire, act or reschedule with a written reason. Restore prior status and resume after execution waits; Planner restores shaping waits.

## 3. Communication

- **Account.** In `tracker` mode each Coordinator and Planner has its own account and local profile (credentials, watcher). Several can share a machine. The owner creates accounts; agents never create or self-adopt one.
- **Cards.** My cards are cards assigned to my account. A new card goes to its worker: the Planner keeps what it shapes and the Decision or Discussion it opens, then hands the shaped card to the Coordinator (assignee, status `To Do`, one comment); a Decision the Coordinator opens stays the Coordinator's. One assignee; handover comments why. Unassigned or another's: no action or alert; the owner assigns me a card. Rank is planning work on any card, not taking it.
- **Comments.** Only Planner and Coordinator comment; sub-agents never do. Author = account; no signature. On my cards, other agents' comments wake me like the owner's; mine don't.
- **Fallback.** Shared account or no assignees: own-tag cards and final `Role — TAG` line, nothing after. Registry machine code (4 uppercase chars), `-`, then `PLNR` or `CRD1`. Watcher matches case-insensitively, skips signed comments and wakes on unsigned owner comments on my cards.
- **Tag.** The checklist registry tag names local worktrees, environments and cleanup resources. Outside fallback it is only an optional card filter.
- **Status form.** Between phases and on every event: `Running`, `Done since the last report`, `Next`, `Changed from what was agreed` (if changed), `Decisions needed`. One line each: 4-5 word owner-language title, then task code; no bare numbers. Details only if asked or changed. Name tools (supervisor, watcher, test queue, script); "agent" = AI session. **RTL:** start each line with an owner-language word. Keep `Done` stages separate (`implemented`, `reviewed`, `verified`, `merged`); keep deferred lists. On partial answers, state the rest as assumptions. Closing line mandatory: fixed owner-language line if none needed (e.g. `Nothing needed from you now.`), else the decision question. `Decisions needed`: owner's sole queue, one pointer per source; no copied text. Sources: Decision and Discussion cards (`tracker`), `Waiting on the owner` (`local`), `Owner Review` cards.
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
