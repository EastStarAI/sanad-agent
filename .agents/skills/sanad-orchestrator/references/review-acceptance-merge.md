# Review, acceptance, and merge

Read on demand when scoping reviews, accepting finished work, recording timing, merging tasks or plans, or managing worktrees and environments. Core invariants (delegate rule, independent review, weight-bounded rounds, never merge without approval, own tag) live in [../SKILL.md](../SKILL.md) §4.

## Reviews

- **Threshold.** For repository PRs outside a tracker card, review applies above roughly 300 product lines or in risk areas (concurrency/isolates, FFI/native, security/auth, install/upgrade, data loss). For tracker cards, see `SKILL.md` §2 and §4.
- **Repair weight.** A blocking set that weighs 1 or 2, needs no design or owner decision, and can be tested is repaired by the reviewer itself in the same round (`sanad-pull-request-review`, D56); the coordinator never re-judges that weight. Finding classes and routing live in `SKILL.md` §4 (`sanad-pull-request-review` defines the sort criteria).
- **Weight left.** A rejecting report states one fixed line, `Weight left: <n>`: the reviewer's weight of all blocking repairs together, over the whole card, all tasks, and live repairs. After a rejected second round, 3 or less runs a third round without asking, limited to those repairs and only reported to the owner; 5 or more, or no stated weight, stops the card and asks the owner through a Decision card (`SKILL.md` §2). After a third rejected round the owner is always asked. On a stop, a critic may prepare the choices for the Decision card.
- **Finished, live-tested cards.** A card that arrives finished and live-tested gets the same review, limited to what the merge itself changed.
- **Design critic.** A design critic reviews performance, concurrency, and security studies before implementation.

## Acceptance and timing

Completed is not accepted. Read the result, review the diff, rerun focused gates, and confirm exact-head CI. Stage order:

`implement → review → coordinator verification → live acceptance on a designated test environment (or a simple change fully provable by tests — say which) → exact-head CI → merge`

Card state and closure follow `SKILL.md` §2. At landing, fill the task file's Timing table from the supervisor run and test-queue records with the timing command in `delegate-task-supervisor` (D43), and record estimate versus actual. In `tracker` mode append the same Markdown table to the end of the card's description — never a comment — with the same columns, headings in the owner's language, and the rest of the description unchanged. Executors never type those values.

After each live test, read `Obstacles` and decide: small fix, existing card, or new card.

## Coordinator allowances

The only two exceptions to delegating task work (`SKILL.md` §4):

1. A small, simple edit — a few lines with no design or logic decision, such as keeping both entries of an index-line conflict or fixing one documentation line — verified like any other change.
2. The clean merge of a delivered task branch into a plan branch the coordinator owns.

Delegate all other product, test, docs, and CI work, branch updates, large or logic-bearing conflict resolutions, and merges.

## Protected review labels

Apply protected review labels only when a decision in force covers them, after your own review of the diff, with an evidence comment and the re-verification dispatch the owning repository skill defines.

## Flaky tests and CI plans

Fix a blocking flaky test at its cause; never rerun and forget it. CI or release-speed work starts only after every decision is agreed, as one bundled plan.

## Task versus plan

Work is one task when it is one write-and-review cycle, and a plan when its parts each need their own; a weight of 8 or more is split or becomes a plan (`sanad-agentic-developer` §2). Merge safety is never the criterion: tasks merge into the plan branch, and `main` receives only the finished plan.

- A task with gates is one branch, one worktree, one PR.
- A plan with several tasks uses one plan branch in a worktree the coordinator owns and closes with one PR into `main`, squash-merged by default (`sanad-pull-request-lifecycle` owns the landing sequence; a checklist decision may choose another method, D54).
- Each task gets its own worktree and branch cut from the plan branch. The executor's last delivery step merges the latest plan branch into its task branch, resolves conflicts, reruns its focused tests, and pushes; the coordinator performs only the clean merge into the plan branch, then removes the task worktree and branch as "Worktrees" below requires.
- `main` changes reach a plan branch by merging `main` into it, never rebasing.
- The plan PR merges only after every task is merged, verified, and the latest plan-branch CI is green.
- The plan branch takes no per-task PRs and no `plan/**` ruleset or separate CI trigger; plan CI never gates a task start. Push one task at a time; a red run goes back to the same executor.

### Merge ownership

| Merge | Owner | Worktree cleanup |
|---|---|---|
| task branch → plan branch | Coordinator (clean merge only) | Coordinator removes the task worktree and branch ("Worktrees" below) |
| plan branch → `main` | Merge role via `sanad-pull-request-lifecycle` landing sequence | the landing sequence removes the plan worktree and branch |

Each worktree has exactly one remover; never remove a worktree another owner still uses.

## Worktrees

One task, one worktree, one writer. File overlap never delays a start: each brief names the shared files and ends with merging the latest base, resolving conflicts, and rerunning tests before delivery. Remove the task worktree and branch only after the task's merge into the plan branch is confirmed and the plan-branch push is green (a red run goes back to the same executor), saving any uncommitted durable content first; follow the inventory cleanup, own-tag, and confirmed-landing rules in `SKILL.md` §1. Confirm the primary checkout is clean on every event.

## Environment lifecycle

Environment lifecycle is the coordinator's. Start an environment only when a test task needs it, keep it only while the next task uses it, otherwise stop it, and check on every event and completion. Never create a new environment without the user's approval. Clean up after each merge or cancel, touching only environments carrying your own tag (`SKILL.md` §1, §4).
