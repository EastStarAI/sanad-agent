# First setup, modes, and several machines

Read on demand when creating or restructuring the private coordinator checklist, switching or checking work-state modes, working across machines, handling an unreachable tracker, or onboarding a new machine with the user.

## Private checklist

The coordinator keeps one private checklist outside the public repository. Generic standing rules live in `sanad-orchestrator` and change through a pull request; the checklist repeats no rule and states no rule of its own — a generic standing rule that needs permission says "unless a decision in force covers it". Owner-changeable operating choices (for example the plan merge method) live in the checklist's Decisions in force; a permanent generic rule lives in this skill, and a decision is never moved into the skill (D54). The owner's language and reply preferences (for example replying in Arabic) live in the checklist's user section.

## Work-state modes

Read the mode as directed in the [skill intro](../SKILL.md).

- In `tracker` mode the checklist holds only this machine's runtime facts, the owner's standing permissions, and the configuration tables; it keeps neither the local work sections nor the work-items folder, and the card is canonical for work state.
- In `local` mode it keeps both: active tasks, the queue, owner waits, and work decisions live in the checklist, and task detail lives in the local work-items folder.

The owner's two commands are the same in both modes: update the checklist before compaction, and read `../SKILL.md` and the checklist after it. In `local` mode only the tracker operations of `../SKILL.md` §2 are substituted through the mapping in `sanad-planner` ("Work-state mode"); its rules still hold, and that mapping owns the switch between modes.

## Several machines

The work state follows the mode: `tracker` shares one board across machines, while `local` keeps one machine's work-items folder.

- **Shared across machines:** the tracker board (`tracker` mode) and the plan branch (one coordinator owns its worktree at a time).
- **Per machine:** environments and runtimes, the supervisor seat, the test-runner settings, and each coordinator's or planner's checklist, account profile, and tag.
- **Per repository clone:** the worktrees and the local test queue (`<git-common-dir>/sanad-test-queue`), shared by that clone's worktrees and not across machines.

Each coordinator and planner has its own tracker account and local profile (`../SKILL.md` §3), so several of them — several coordinators, or a coordinator and a planner — can work on one machine. Two coordinators that run tasks on one machine must also divide supervisor seats and environments, which these skills do not solve. A Remote Agent environment is an execution location, not a second work state: it stays usable when the owner's checklist authorizes the device.

## Tracker unreachable (D40)

When the tracker is unreachable, the one-command checklist returns the last snapshot marked stale; report that and ask the owner whether to continue or wait.

## First setup with the user

In both modes, agree the configuration tables between the coordinator and the user before the first delegation:

1. Read the Sanad roles, agents, providers, and environments in [checklist-template.md](checklist-template.md) as a reference.
2. Propose the set that fits this project and machine — each role with its skills, permission, agent, provider, and model, and each environment with its purpose.
3. Check that every listed skill is installed.
4. Write the tables only after the user accepts or corrects them. Later changes follow [delegation-and-briefs.md](delegation-and-briefs.md) ("Roles table").

When creating a new checklist or onboarding a machine with the user, read [checklist-template.md](checklist-template.md) for the checklist and [onboarding-template.md](onboarding-template.md) for the machine-local onboarding document when missing.
