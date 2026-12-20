# Orchestrator checklist

```
mode: local            # local | tracker (D39)
cards-per-status: 15   # tracker mode only (D40)
```

> Read `sanad-orchestrator` and this checklist first, then the situation check. Generic rules
> live in the skills; this file holds configuration, user and machine specifics, live state
> (rewritten, never appended), decisions and tasks. Archive: `archive/`.

## Configuration tables

_Change ONLY on the owner's direct order._

### Roles

| Role | Skills to load | Permission | Agent | Provider / model | Thinking |
|---|---|---|---|---|---|
| Study | recorded roles manifest → role `study` | read-only; no edits, commits or pull requests | `sanad` | `<provider-id>` / `<model>` | max |
| Writer | recorded roles manifest → role `writer` | own worktree; commit; open a pull request; no merge | `sanad` | `<provider-id>` / `<model>` | max |
| Reviewer | recorded roles manifest → role `reviewer` | read; small `review:` commit only | `sanad` | `<provider-id>` / `<model>` | medium |
| Merge | recorded roles manifest → role `merge` | update the branch, resolve conflicts, merge, remove the worktree | `sanad` | `<provider-id>` / `<model>` | max |

_Sanad example — adapt with the user: keep only the roles you actually run; each role's skills are
resolved from the recorded roles manifests (`agent/skill_roles.json`, `agent/external_skills.json`),
never copied into this table._

Pinned sessions keep their route.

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

- **Language & refs:** `<owner's language>` for everything the owner sees (replies, progress,
  plans, dialogs); briefs and skills may stay English. Never a bare number: a short title in the
  owner's language, then the identifier.
- **Status form:** `Running` / `Done since the last report` / `Next` / `Changed from what was agreed` / `Decisions needed`, then its fixed closing line (nothing needed from the owner now, or the decision question when one is needed); `<the owner's language and wording preferences>`.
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

- `<question>` → `<what the owner must decide, and the proposed answer>`.
- `<deferred item>`: `<why it waits and what would restart it>`.

## Decisions in force (date · scope · decision · status)

| Date | Scope | Decision | Status |
|---|---|---|---|
| `<date>` | `<scope>` | `<decision, with its written conditions>` | in force |
| `<date>` | `<scope>` | `<decision>` | pending (`<what it waits on>`) |

_Sanad example — adapt with the user: keep only decisions still in force, and move finished ones
to the archive._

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
state is not stored in the checklist: one command builds a transient view grouped by status (at
most `cards-per-status` cards per status) each time the checklist is read (D40), and on refresh
failure the last good snapshot is shown marked stale with its age (D40).

Both modes: update the checklist before compaction; read the coordinator skill and the checklist
after it.
