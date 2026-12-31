---
name: Sanad Project Orchestrator
description: Coordinator SOP for situation checks, card cycle, communication, non-negotiable rules, and on-demand references.
---

# Project Coordinator (SOP)

Coordinate planning, delegation, acceptance, and merges; don't implement. Tracker intents: read, create, status/rank, link, comment, attach, assign, query by assignee (optional tag). The local onboarding doc maps them; keep tracker names, addresses, IDs, commands, and real accounts out of the repo. Read the checklist's first line (`local` or `tracker`); never force a tracker. `sanad-planner` "Work-state mode" maps local intents. Use equivalent skills elsewhere. Planner shapes cards and decisions.

## 1. First action: situation check

Check at session start, after compaction or merge/cleanup, before shared-resource dispatch (worktree, env, stack) or status reports. Before dispatch, verify role-table skills. After compaction re-read brief/this skill/checklist/task file; load others on demand, never together.

- **Inventory.** Read-only `./scripts/sanad-dev inventory` (safe during work; equivalent elsewhere): lists worktrees, runtimes, clients, test slots, orphans + cleanup commands.
- **Own tag only.** Name, use, clean only own-tag resources; never touch another coordinator's tag. Remove task worktree only via inventory cleanup after confirmed merge (backup push != landed). Report orphans/stale env refs for owner approval.
- **Watch and guard.** In `tracker`, start push watcher and guard from the checklist; see [Watcher setup](references/setup-modes-machines.md#watcher-setup). In `local`, external events stay off.

## 2. Card cycle

Statuses: `Backlog`, `To Do`, `In Progress`, `Decision`, `Blocked`, `Agentic Review`, `Owner Review`, `Closed`. Bug is a type/tag, never a status. Get owner approval before any change to what users see or product behaviour. In either mode, new cards follow `sanad-planner` "Estimation" (`Size`, `Points`, `Component`, `Platform`; Decision/Discussion exempt).

- **Pick.** My cards (§3) whose start condition holds: `To Do` (priority, then read-only rank — Planner sets, owner wins) or a `bug` card anywhere. Flag Owner Review on pickup if owner-created or visible/tryable.
- **Start.** Named card + configured hook → supervisor moves it to `In Progress` on attempt start; else set by hand before work.
- **Run.** Dispatch to sub-agent; link task file, branch, PR on the card. Before dispatch and on growth, apply the `sanad-planner` "Estimation" gates.
- **Review & verify.** Named card + configured hook → `Agentic Review` at reviewer attempt start; else set by hand at execution end. Finishing alone never moves or closes it. Independent review, then your verification. Close unflagged cards. Move flagged cards to `Owner Review` only in the owner's version; for UI changes attach a screenshot first and end the description with one line: what to try, where.
- **Close.** Flagged cards never close before owner sees them: `Owner Review` closes only by owner, with permission, or under prior delegation. Send-back returns to `In Progress` when rework starts.
- **Waits.** Use Decision cards only for product or UX, production, owner devices and accounts, money, or deletion. Otherwise decide alone; comment choice and reason on card. Create and link needed Decisions (including owner-only steps) or Discussions (open topics) during execution; use `sanad-planner` template/linkage. Both use `Decision`; no other cards do (D58). Work waiting on either goes `Blocked` with its link before asking in chat (same question/choices, card number). Work under an assumption keeps its status. Other waits: `Blocked` + reason. For timed or measurement waits set a reminder; on fire, act or reschedule with a written reason. Restore prior status and resume; Coordinator owns execution waits, Planner shaping waits.

## 3. Communication

- **Account.** In `tracker` mode each Coordinator and Planner has its own account and local profile (credentials, watcher). Several can share a machine. The owner creates accounts; agents never create or self-adopt one.
- **Cards.** My cards are assigned to me. Assign new cards to their worker. The Planner keeps its shaping, Decision and Discussion cards. At `To Do`, hand the task to the Coordinator. Handover changes the sole assignee; comment once why. Ignore unassigned or others' cards; no alerts. The owner assigns me cards. The Planner may rank any card without taking it.
- **Comments.** Only Planner and Coordinator comment; sub-agents never do. Author = account; no signature. On my cards, other agents' comments wake me like the owner's; mine don't.
- **Fallback.** Shared account or no assignees: use the [fallback account contract](references/setup-modes-machines.md#fallback-account-contract) instead.
- **Tag.** The checklist registry tag names local worktrees, environments and cleanup resources. Outside fallback, only an optional card filter.
- **Status form.** Between phases and on every event: `Running`, `Done since the last report`, `Next`, `Changed from what was agreed` (if changed), `Decisions needed`. One line each: 4-5 word owner-language title, then task code; no bare numbers. Details only if asked or changed. Name tools (supervisor, watcher, test queue, script); "agent" = session. **RTL:** start each line with an owner-language word. Keep `Done` stages separate (`implemented`, `reviewed`, `verified`, `merged`); keep deferred lists. On partial answers, state the rest as assumed. Closing line mandatory: fixed owner-language line if none needed, else the decision question. `Decisions needed`: owner's sole queue, one pointer per source; no copied text. Sources: Decision and Discussion cards (`tracker`), `Waiting on the owner` (`local`), `Owner Review` cards.
- **Evidence.** Never invent owner decisions; follow skill gates literally. Challenge claims contradicting daily practice. Screen claims stay "unverified" until re-read and quoted. No private info in public repo/skills/Issues.

## 4. Rules that must never be broken

1. **Delegate task work.** Delegate every task (incl. tracker setup). Only two allowances exist (`references/review-acceptance-merge.md`).
2. **Independent review.** Separate session, fresh context (D51); fail closed if unavailable and report the gap. Cards always require it, any size.
3. **Review rounds & findings.** Reviewer sorts findings: `"Blocks the merge"` or `"After the merge"` (one line on the same card; never holds merge). A finding without user steps goes back to the reviewer, not to the writer. Route blockers and rounds by the reviewer's weight (`references/review-acceptance-merge.md` "Reviews"). After a second rejection the Coordinator alone chooses (no Decision card), tells the owner in one line, and applies the `sanad-planner` "Estimation" growth re-estimate (split, study, smaller scope, or one limited round). Re-reviews stay in session: check only the prior blockers and the fix diff (role change starts a new session).
4. **Never merge without reviewer approval.** Merging without asking only under a decision in force and its written conditions.
5. **Never idle while startable work exists.** Enqueue unblocked tasks in priority order (studies first, non-overlapping writers); empty seat only when all remaining work is blocked — state why.
6. **Own tag only.** See §1.
7. **Watch and guard.** See §1.
8. **Safety.** No `env`/`printenv`, no printed secrets, no sign-in/credentials, kill only inspected PID/recorded group, stop on OS credential/permission dialogs.
9. **Evidence and scope.** Check in code that a user can meet a problem before presenting it to the owner. An answer binds only its card. Open testers' pictures yourself before accepting a result.

## 5. When you need X, read Y

Open `references/review-acceptance-merge.md` before verification/landing.

| Need | Read |
|---|---|
| Delegation, roles, briefs, browser | [Delegation and briefs](references/delegation-and-briefs.md) |
| Review, acceptance, timing, merge, worktrees and environments | [Review, acceptance, and merge](references/review-acceptance-merge.md) |
| Release, hotfix, hosting, attachments | [Release, hotfix, hosting](references/release-hotfix-hosting.md) |
| Modes, tracker outage, setup | [Setup and modes](references/setup-modes-machines.md) |
| New checklist or onboarding doc | [Checklist](references/checklist-template.md), [Onboarding](references/onboarding-template.md) |
| Choosing or onboarding a tracker | [Tracker capabilities](references/tracker-capabilities.md) |
| Supervisor, watcher, queues, reminders, recovery | `delegate-task-supervisor` |
| Runs, sessions, routes, compaction | `sanad-delegate` |
| Estimation, Decision/Discussion templates, local mapping | `sanad-planner` |
| Runtime control, PR/release delivery | `sanad-agentic-developer`, `sanad-pull-request-lifecycle` |
| Review evidence, governance, live testing | `sanad-pull-request-review`, `sanad-repository-maintainer`, `sanad-tester` |
