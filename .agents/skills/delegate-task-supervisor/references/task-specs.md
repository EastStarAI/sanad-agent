# Task Specifications per Implementer

Read this before writing a task spec for an implementer or a derived review/test spec, or when a Sanad task crosses a daemon restart.

## Specification examples

### OpenCode Specification Example:

```json
{
  "tasks": [
    {
      "id": "task-01",
      "implementer": "opencode",
      "workspace": "<target-worktree-path>",
      "command": "node",
      "args": ["<path-to-opencode-relay>", "--brief", "<brief-file>", "--model", "provider/model", "--cd", "<target-worktree-path>", "--out-dir", "<task-result-dir>"],
      "resultPath": "<task-result-dir>/result.json",
      "timelinePath": "<task-result-dir>/events.jsonl",
      "timelineFormat": "jsonl"
    }
  ]
}
```

### Sanad Specification Example:

```json
{
  "tasks": [
    {
      "id": "task-02",
      "implementer": "sanad",
      "workspace": "<target-worktree-path>",
      "home": "<absolute-custom-sanad-home>",
      "command": "sanad",
      "args": [
        "run",
        "--brief-file", "<brief-file>",
        "--workspace", "<logical-workspace-id>",
        "--out-dir", "<task-result-dir>",
        "--events"
      ],
      "resultPath": "<task-result-dir>/result.json",
      "timelinePath": "<task-result-dir>/events.jsonl",
      "timelineFormat": "jsonl"
    }
  ]
}
```

For a temporary unregistered Sanad context, replace the `--workspace` pair with `"--execution-root", "<target-worktree-path>"`. For an isolated worktree that must retain an existing logical conversation owner, supply both; `--workspace` owns conversation continuity while `--execution-root` owns tools and runtime context. The supervisor requires at least one and validates every supplied execution root against the task's absolute `workspace` field.

For source development, use `command: "fvm"`, `args: ["dart", "run", "agent/bin/sanad_agent.dart", "run", ...]`, and optionally `sourceRoot: "<sanad-source-checkout>"` when that checkout differs from the target `workspace`. `sourceRoot` is accepted only for this FVM form, must contain the requested entry point, and is recorded with the effective spawn directory in the run manifest. Installed `sanad run` tasks and non-Sanad implementers must not declare it.

### Claude Specification Example:

```json
{
  "tasks": [
    {
      "id": "task-04",
      "implementer": "claude",
      "workspace": "<target-worktree-path>",
      "command": "node",
      "args": [
        "<~/.agents/skills/claude-delegate/scripts/relay.mjs>",
        "--brief", "<absolute-brief-file>",
        "--cd", "<target-worktree-path>",
        "--out-dir", "<task-result-dir>",
        "--timeout", "45m"
      ],
      "resultPath": "<task-result-dir>/result.json",
      "timelinePath": "<task-result-dir>/events.jsonl",
      "timelineFormat": "jsonl"
    }
  ]
}
```

The relay path comes from the installed `claude-delegate` skill, whose flags (`--read-only`, `--session`, `--resume-last`, `--max-turns`, `--max-budget-usd`) are forwarded unchanged. For tasks without sandbox additions the supervisor validates only `--brief`, `--cd`, and `--out-dir`; with `--out-dir` declared, `resultPath` and `timelinePath` default to that directory's `result.json` and `events.jsonl`, so the observed artifacts match what the relay writes. `implementer: "claude"` is never a Sanad task: `home` only locates role skills,
and `sourceRoot`, the session pin, and the daemon-turn follow stay Sanad-only;
the Claude Code session id is also remembered in the workspace registry. Claude tasks also require the `claude` CLI to be authenticated (`claude auth status`).

**Further attempts.** `continue --task <id> --brief-file <path> [--model <id>]` starts a new numbered attempt with `--session <id>`, read from the last attempt's own `result.json`, never from the registry; `--resume-last` is dropped. The earlier `result.json`, `events.jsonl`, `brief.txt`, `final.txt`, `stderr.txt`, and `profile.json` move to `<run-dir>/attempts/<task-id>/attempt-<n>/`. It is refused, with the run unchanged, when the attempt never ran or its result names no session (use `--new-session`), the worktree is missing or is another directory than the one the task ran in, the last attempt's processes still live, or another unfinished task of the run uses the worktree. A worktree swapped while the attempt waits for a seat fails the launch, and every attempt gets the canonical workspace as `--cd`. `retry` accepts a `failed`, `timeout`, `interrupted`, or `incomplete` attempt and runs the same brief file in a fresh session. `steer` is refused, because a print session takes no input.

**Sandbox additions.** The relay's sandbox writes only the worktree and refuses loopback ports. Two optional fields, valid only for a `claude` task, add to it:

- `sandboxWrite` - an array of absolute existing directories, for example an SDK cache and a package cache. Each must equal or lie inside a directory the machine owner lists in `<configRoot>/delegate-task-supervisor/claude-sandbox.json`, `{"writeRoots": ["/absolute/dir"]}`; without that file, or when it lists `/`, a home directory, or a parent of one, every path is refused. A grant authorizes the listed canonical path, not a directory inode. A path that contains, equals, or lies inside the task's out-dir, the run directory, or the supervisor's scripts is refused, and so is a `--read-only` task. The operating system's sandbox judges the real path, so a link inside an allowed directory opens nothing outside it.
- `sandboxLoopback` - `true` lets commands bind loopback ports.

Every attempt keeps them. At intake and at launch the supervisor refuses any real launch path within the writable worktree or a grant: the run directory, relay out-dir, brief, allow-list file, supervisor scripts, relay script (first command argument), and the resolved Claude executable. The supervisor puts a `claude` shim first on the relay's PATH and the shim executes the checked executable. It reads the relay's settings once and refuses to start unless the sandbox is enabled, `failIfUnavailable` is `true`, `allowUnsandboxedCommands` is `false`, and commit, push, and nested `claude` are denied; then it writes them with the additions to `<run-dir>/claude-shim/<task-id>/settings.json` and becomes the real CLI with that file, never with the copy in the out-dir. On continuation or retry, the effective `settings.json` is archived with the previous attempt. Without the fields nothing is added. Not supported on Windows.

### Remote Sanad (`sanad-client`) Specification Example:

```json
{
  "tasks": [
    {
      "id": "task-03",
      "implementer": "sanad",
      "workspace": "<caller-side-orchestration-root>",
      "command": "sanad-client",
      "args": [
        "-d", "<remote-device-id>",
        "run",
        "--workspace", "<remote-workspace-id>",
        "--brief-file", "<absolute-local-brief-file>",
        "--session", "<preallocated-session-id>",
        "--events",
        "--json"
      ]
    }
  ]
}
```

A remote task drives the same `run` machine contract on another machine through the loopback Client CLI relay. `command` is `sanad-client` or an explicit absolute path to a built binary. The supervisor requires the canonical prefix `-d|--device <device-id> run` (or `--device=<id> run`), plus `--brief-file`, `--session`, `--events`, and `--json`; it accepts `--workspace <remote-workspace-id>` or `--execution-root <remote-path>` and rejects `--out-dir`, a second device flag, and `timelinePath`.

Device ids, remote workspace ids, and remote execution roots describe the target machine and are never resolved, canonicalized, or compared with the local `workspace` field, which remains the supervisor's identity and spawn directory on the caller machine. `--brief-file` is the one caller-side path and must exist locally, because `sanad-client` reads it and relays only its content. Declaring `home` selects the caller-side Sanad Home whose Client owns the relay endpoint; it is injected as `--home` and exported exactly like a local task.

Remote tasks are streamed rather than file-tailed: the supervisor spawns them with stdin closed (`sanad-client` waits for stdin EOF), mirrors the relayed streams into the run directory, journals lifecycle events live, and captures the terminal `--json` envelope from stdout into `resultPath` (default `<run-dir>/<task-id>.result.json`). The observed timeline is the task's stdout log. Exit codes map to supervisor states instead of the generic success/failure split: `0` completed, `124` timeout, `130` cancelled, `69` blocked (`cause: client_unavailable`), `77` blocked (`cause: client_cli_disabled`), and exit `0` without an envelope `incomplete` (`cause: missing_result_envelope`), so a closed control socket never reads as success. The relay window is the relayed command's `--timeout` plus 30 seconds (300 seconds without one), so set `--timeout` to the expected run length; a run that outlives the window reports `timeout`.

A Sanad task running against a managed custom Home must declare `home: "<absolute-sanad-home>"`. The supervisor validates the path (absolute, existing directory), injects `--home` into the worker invocation, and spawns the worker with `SANAD_HOME` set to that Home and any inherited `SANAD_STATE_HOME` removed, so a detached worker and everything it starts never fall back to the caller's or the default Home (observed standalone/exit 78 and a migrated default Home). Declaring `--home` inside `args` is rejected as ambiguous. `home` is valid for
Sanad tasks and, as the role-skills root only, for the relay implementers
(`agy`, `opencode`, `claude`). Secrets and tokens never belong in `home`, briefs, arguments, or specs.

## Cards, roles, and the card hook

A task may name the card it belongs to and the role it runs as:

- `cards` - a positive integer or a list of them (deduplicated and sorted).
- `role` - one of `study`, `critic`, `writer`, `reviewer`, `tester`, `browser`,
  `issue-writer`, `merge`, `ops`; required when `cards` is set.

Both are optional: a spec without them behaves exactly as before, and `status`
shows them when present.

## Role skills

When the run was started with `--roles-file <path>` (the coordinator's checklist
file), every task that names a `role` is checked against the `### Roles` table
before it enters the run - at `start`, and at `add`/`enqueue --spec` for a live
run. The table is read once per submission, and only when a submitted task names
a role. Skill ids are the backticked names in that role's row, second cell; each
resolves to `<workspace>/.agents/skills/<id>/SKILL.md`, or to
`<task home>/skills/<id>/SKILL.md` when the task declares `home`. A relay task
(`agy`, `opencode`, `claude`) may declare `home` only for this lookup: it has no
managed Home of its own, so the Home is never injected as `--home` and never
exported as `SANAD_HOME`. The row must also agree with the union of the `roles` records in `agent/skill_roles.json` and
`agent/external_skills.json` when the workspace repository has either file.
Every manifest entry needs a nonblank id and a nonempty list of role names; a
malformed entry is refused, never skipped.

The spec is refused with one line when the role has no row, a listed skill is
not installed, the row differs from the manifests, or an entry is malformed.

**The supervisor never writes a caller's brief.** The coordinator appends the
canonical load-first block below as the last thing in the brief, with one
`- <id>: <path>` line per skill, sorted by ID. The block must match on complete
lines; CRLF and a trailing newline are allowed.

```text
## Skills for this role (<role>)
Before any other step load every skill below (skill_load, or read the file when it is not listed) and follow it. Name the loaded skills in the report.
- <id>: <path>
```

A brief without the exact final block is refused with the block to append as
one JSON-escaped string. The intake check assumes the brief and skill
installations stay unchanged until launch. A relay task's brief is its
`--brief <absolute-path>` argument (`agy`, `opencode`, `claude`); a Sanad
task's is `--brief-file`. A remote `sanad-client` task cannot receive role
skills - the paths are resolved on the caller's machine and the target agent
may not see them - and an implementer whose brief the supervisor cannot read
(`antigravity`) is refused too; both with one actionable line.

`continue` is out of scope: it cannot change the role and does not re-run the
intake check, so it adds nothing, after a compaction or with `--new-session`.
Without `--roles-file`, or without a role, nothing is read or checked.

The hook is run-level, configured once at `start --card-hook <command>` and
stored in the run manifest, so a restarted worker keeps it. At every real
attempt start - the first launch and every `continue` re-dispatch - the
supervisor runs it once, without a shell, as:

```
<command> --event started --task <task-id> --role <role> --card <n> [--card <n> ...]
```

The command string splits on whitespace and quotes; a backslash is literal
except `\"` and `\\` inside double quotes, so a Windows path passes through
unchanged (quote a path that contains spaces).

It is asynchronous: it never delays or fails the launch, it is bounded to 20
seconds and to bounded output, and on timeout only its direct child is killed.
The hook prints exactly one line per card - `card <n>: <old> -> <new>`,
`card <n>: unchanged <reason>`, or `card <n>: failed <reason>` - and exits 0 when
no card failed, 1 otherwise. The hook, not the supervisor, decides which status
a role means; the supervisor knows no tracker, status name, or address. Its
report is journaled as one `card_hook` event, and `watch` prints one actionable
line per failed card; a hook that cannot start, times out, or exits non-zero
without a failed line still prints one actionable line per named card with the
short cause. A failed or timed-out hook is retried in the background up to 3
times with exponential backoff (5 s, 10 s, 20 s) using
`unref()`'d timers so supervisor exit never waits for a pending retry; at most
one hook runs at a time per card, and a newer move for the same card voids any
older pending retry and filters overtaken cards out of stale reports without
disturbing sibling cards. Only the first failure (keeping its present wording)
and the final outcome (`succeeded after <n> tries` or `gave up after <n> tries`)
are journaled, with nothing in between. Collected lines are capped at 400
characters and the report at 8 KiB. Without a configured hook nothing runs.

## Derived specs for review and test tasks

A spec derived from the writer's task resets every task-specific path (`workspace`, execution root, out-dir, brief, result): the supervisor refuses a reviewer or tester task whose `workspace`, `spawnCwd` or `--execution-root` is the writer's worktree (`belongs to task <id>`, `--execution-root must match task workspace`). Set the reviewer's or tester's `workspace`, `spawnCwd` and `--execution-root` to its own out-dir, and name the writer worktree in its brief by absolute path to read and test; a D56 `review:` repair commits there.

## Starting after another task

A task may carry `startAfter: "<task-id>"`, the id of an earlier task of the same run. The allowed length is one hop - a writer, then one or two reviewers naming it - so the named task must not itself carry `startAfter`; an unknown id, a self reference, or a circle is refused when `start`, `add`, or `enqueue` validates the spec.

The waiter takes no concurrency seat until the named task is `completed` and the first line of its report is `READY`. The report is `REPORT.md` beside the latest brief (`briefPath`); its modification time must not predate that attempt's start. `status` and `enqueue` show `waits for <task>` before eligibility; after that, ordinary slot and stall rules apply.

Any other end - failed, cancelled, blocked, no report, or another first line - starts nothing. The waiter stays `queued` and one actionable `start_after_unmet` journal event names the reason; the coordinator continues the named task, or cancels the waiter and enqueues it under a fresh task id without `startAfter`. The gate is read from the persisted task list and manifest, so it survives a recorded `handover`; an unplanned supervisor death follows the ordinary recovery rules. A later `continue` of the named task is judged by its newest attempt, and the waiter starts once.

## Relay argument validation

Build relay arguments from the loaded delegate skill. The supervisor treats non-Sanad relay arguments as opaque, with one exception: a `claude` task must declare the isolation boundary it already models — `--brief` (an existing absolute file), `--cd` (absolute, canonical equal to the task workspace), and `--out-dir` (absolute) — so a supervised Claude task cannot edit a checkout the run does not own and always publishes `result.json` and `events.jsonl` inside its artifact root. Every other Claude relay flag stays opaque. For Sanad it validates only the required machine-contract flags and workspace boundary. Commands are spawned directly except that Windows `.cmd`/`.bat` wrappers require Node's shell mode after shell metacharacters have been rejected. Keep secrets out of briefs, arguments, specs, and logs.

## Sanad Runner Exit & Reason Codes across Restarts

When a Sanad task crosses an Agent daemon restart, `sanad run` reconnects within its reconnect window and follows the reclaimed turn. If failure occurs, it emits typed reason and exit codes:
- **`turn_in_flight` (exit code 3):** The target session is still owned by an active durable turn (`running`, `resuming`, `waiting`, or `stopping`). The supervisor must not immediately re-dispatch the same task or send another prompt to that session; inspect the session status or wait for the active turn to settle. A parked `blocked` turn and a `queued` turn never refuse a dispatch.
- **`reconnect_window_expired` (exit code 1):** Gateway connection was lost during execution and the daemon did not recover within the configured `--reconnect-timeout` (default 60s). The turn may still be running headless in the daemon; verify daemon health before retrying.
- **`turn_lost` (exit code 1):** Reconnection succeeded, but the restored session history no longer contains the original turn lineage.
- **`home_identity_mismatch` (exit code 78):** Reconnection discovered an endpoint belonging to a different Sanad Home. This is a fatal isolation error; do not retry against the same misconfigured endpoint.

While the run crosses the restart it stays alive and emits `reconnecting`, `reconnected`, and `re_attached` lifecycle records on its event stream. Treat those as liveness evidence and do not cancel or re-dispatch the task while they appear; a `blocked` cause still ends the run at once with exit 1.
