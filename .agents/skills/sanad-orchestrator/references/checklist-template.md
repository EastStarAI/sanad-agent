mode: local            # local | tracker (D39)
cards-per-status: 15   # tracker mode only (D40)

# Orchestrator checklist

> Generic rules: `sanad-orchestrator` (`references/setup-modes-machines.md`). Archive: `archive/`.

## Configuration tables

_Change rules: `sanad-orchestrator` (`references/delegation-and-briefs.md` "Roles table")._

### Roles

| Role | Skills to load | Permission | Agent | Provider / model | Thinking |
|---|---|---|---|---|---|
| Study | `graphify`; `ponytail`; `sanad-reference-grounding` | read-only in the repository: no tracked file, commit or pull request; may write only its out-dir, the ignored evidence store and the tools root (D53) | `sanad` | `<provider-id>` / `<model>` | max |
| Writer | `graphify`; `ponytail`; `sanad-agentic-developer`; `sanad-pull-request-lifecycle` | own worktree; commit; open a pull request; no merge | `sanad` | `<provider-id>` / `<model>` | max |
| Reviewer | `graphify`; `ponytail`; `sanad-pull-request-review` | read; repairs a weight-1/2 blocking set itself (`review:` commit, small, clear, low-risk) under `sanad-pull-request-review` (D56) | `sanad` | `<provider-id>` / `<model>` | medium |
| Merge | `sanad-pull-request-lifecycle`; `sanad-repository-maintainer` | update the branch, resolve conflicts, run the landing sequence (`sanad-pull-request-lifecycle`), which removes the plan worktree | `sanad` | `<provider-id>` / `<model>` | max |
| Planner | `sanad-agentic-developer`; `sanad-planner` | shape cards and decisions on the tracker (in `local` mode the local work items); set rank; comment; never execute, touch a branch, or run an agent | `sanad` | `<provider-id>` / `<model>` | max |
| Coordinator | `delegate-task-supervisor`; `sanad-agentic-developer`; `sanad-delegate`; `sanad-orchestrator`; `sanad-planner`; `sanad-pull-request-lifecycle`; `sanad-repository-maintainer` | small simple edits; clean task→plan merges; task worktree cleanup; delegate the rest; never do task work | `sanad` | `<provider-id>` / `<model>` | max |
| Critic | `ponytail`; `sanad-agentic-developer`; `sanad-pull-request-review` | read-only review of the study or design; reports findings, never edits | `sanad` | `<provider-id>` / `<model>` | max |
| Tester | `agent-browser`; `jev-dual-brain-automation`; `ponytail`; `sanad-tester` | run tests and live environments it owns; start or stop only a runtime it started or one carrying its tag; no product edits | `sanad` | `<provider-id>` / `<model>` | max |
| Browser | `agent-browser` | its own browser profile; check for an existing signed-in session; the owner signs in; stop before Send or Submit; never type a password | `sanad` | `<provider-id>` / `<model>` | max |
| Issue writer | `sanad-contribution-triage`; `sanad-repository-maintainer` | draft Issues and comments; mutate nothing on the tracker without authorization | `sanad` | `<provider-id>` / `<model>` | max |

_A role not listed here keeps only the permission its own skill states; add it to this table with its permission before it runs._

_Sanad example — adapt with the user: keep only the roles you actually run; each role's row lists
every skill it loads and matches the recorded roles manifests (`agent/skill_roles.json`,
`agent/external_skills.json`); fix a difference before dispatching._

_Pinned-session routing: `sanad-delegate`._

### Agents

| Agent | How it runs | Status |
|---|---|---|
| `sanad` | supervisor `delegate-task-supervisor`; Home `~`; `--execution-root` only; spec templates `<delegate-root>/runs/<batch>/<task>/spec*.json` | in use |
| `<other agent>` | `<delegate skill or relay>`; model `<model>` | retired |

_Sanad example — adapt with the user: list every agent you have configured, and retire one
instead of leaving it ambiguous._

### Providers

| Provider | Instance id | Models | Status |
|---|---|---|---|
| `<provider>` | `<provider-id>` | `<model>` | the only provider for new delegation; at its limit, wait for the reset |
| `<provider>` | `<provider-id>` | `<model>` | no new delegation; old sessions may stay |

_Sanad example — adapt with the user: the providers you have, one row each, with the models your
plan uses._

### Environments (definitions only; running state is in Live state)

| Environment | Home / ports | Worktree | Notes |
|---|---|---|---|
| Primary | `~`; agent `<port>` | `<repo>` (primary checkout) | the owner's own |
| Test Home 1 | `~`; agent `<port>` | `<repo>/.agent/worktrees/<name>` | `<what this environment tests>` |
| Remote Agent | device `<device-id>`; workspace `<workspace-id>` | — | only through the remote client |

_Sanad example — adapt with the user: the number of environments follows the machine's cores and
memory, and each Test Home gets its own port and worktree._

## User & machine

- **Tracker account:** `<account>` and local profile `<path>`. **Coordinator tag:** `<tag>` (names the coordinator first, the machine second). Registry of coordinator tags in use: `<tag>` → `<coordinator> / <machine>`, one line each.
- **Language & refs:** `<owner's language; how references are cited>`.
- **Status form:** `<the owner's language and wording preferences for status reports>` (the form itself: coordinator skill §3).
- **Agents:** `<which agent each role runs on, and any agent that is forbidden or retired>`.
- **Attribution:** `<the owner's commit and pull-request attribution preference>`.
- **Private paths:** `<what is private, what must never be mutated, and which official command may
  restart it>`.
- **Binaries & credentials:** `<how agents run binaries, and how credentials or Keychain prompts
  are handled>`.
- **Disk:** `<where tests may write temporary files, and what to do when the internal disk runs
  low>`.
- **Remote devices:** `<when a remote device may be used, and with whose permission>`.
- **Reference projects:** `<when a reference project may be updated, and whether its name may
  appear in tracked files>`.

## Live state

_Rows describing this machine are runtime facts kept in both modes; the priority line is
local-mode work state._

- **`<MODE>` (owner `<date>`):** `<integration branch, backup remote, and what replaces the
  hosting service in this mode>`.
- **TOP PRIORITY: `<plan>`** → read `items/<plan>.md` FIRST, its STATE SNAPSHOT at the end. Plan
  `docs/plans/<plan>.md` on `<branch>` (worktree `<repo>/.agent/worktrees/<name>`). Board:
  `<board or project>`. Run `<run id>` with `<seats>` seats.
- **`<ENV>` `<RUNNING|STOPPED>`** (owner `<date>`; branch `<branch>` kept). `<what it proves and
  what the owner accepted>`.
- **Primary runtime** commit `<sha>` (`<ahead/behind>` main) — the owner's; not touched.

## Active tasks

_One line each; details in the PR / Issue / item file._

- `<plan>` running: `<task>` (`<state>`), `<task>` (`<state>`); next `<task>`.
- `<integration item>`: `<branch or pull request>` into main, then remove its worktree.

## Waiting on the owner

_The status form's `Decisions needed` mirrors this section; keep the detail here._

- `<question>` → `<what the owner must decide, and the proposed answer>`.
- `<deferred item>`: `<why it waits and what would restart it>`.

## Decisions in force (date · scope · decision · status)

| Date | Scope | Decision | Status |
|---|---|---|---|
| `<date>` | `<scope>` | `<one-line decision>`, conditions in the pointer | in force |
| `<date>` | `<scope>` | `<decision>` | pending (`<what it waits on>`) |

_Sanad example — adapt with the user: keep only decisions still in force, and move finished ones
to the archive. One line per decision plus a pointer to where its conditions live (card, item file,
or task file); never the full text._

## Queue (owner order)

1. `<task>`: `<one line and where its detail lives>`.
2. `<task>`: `<one line>`.
- **Open pull requests outside the list:** `<number>` · `<number>`.
- **Open Issues:** `<number>` · `<number>`.
- **Chores:** `<cleanup>` · `<archive>`.

## Finished (max 8; newest first; older → `archive/finished-tasks.md`)

1. `<date>` `<task>` (`<branch or pull request>`) — main `<sha>` (queue job `<n>`); `<how it was
   accepted>`.

## Items folder index (details of open tasks; archived only when the task is finished)

`<item>` (`<plan or issue>`) · `<item>` · `<item>`. Finished items: `archive/items-<date>/`.

## Work sections by mode

Both modes keep the configuration tables, `User & machine`, and the machine runtime facts in
`Live state`: the mode line, each environment's running or stopped state, and the primary runtime
commit. The priority line in `Live state` is work state, not a runtime fact.

`local` mode also keeps the work sections — `Active tasks`, `Waiting on the owner`, `Decisions in
force`, `Queue`, `Finished` — and the items folder index, with task detail in the items folder.

`tracker` mode drops those work sections and the items folder (the card is canonical). Its work
state is not stored in the checklist: the tracker view is transient, capped by `cards-per-status`
(D40). Mode rules: `sanad-orchestrator` (`references/setup-modes-machines.md`).

Owner commands around compaction: `sanad-orchestrator` (`references/setup-modes-machines.md`).
