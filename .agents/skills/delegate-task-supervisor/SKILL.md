---
name: delegate-task-supervisor
description: Bootstrap and orchestrate one or many delegated coding-agent CLI tasks through installed delegate-skills, preserve workspace/project/session identity, expose live task timelines, follow a Sanad daemon session after its worker process exits, and wait event-first for the next meaningful transition. Use whenever work is handed to OpenCode, Antigravity/agy, or Sanad Agent either locally or remotely through `sanad-client`, especially for parallel, long-running, resumable, or human-observable delegation. Do not replace the implementer-specific delegate skill; load and follow it.
license: MIT
compatibility: Requires Node.js 18+ and git. The bootstrap helper can install delegate-skills and supported implementer CLIs with explicit approval. Runtime scripts use Node built-ins only and support macOS, Linux, and Windows.
metadata:
  version: 0.4.2
---

# Delegate Task Supervisor

Coordinate external implementers without duplicating their own delegation contracts. This skill owns bootstrap, workspace identity, concurrency, durable task state, human observability, dynamic task queuing, and event-driven wake-up. The selected `*-delegate` skill continues to own briefs, permissions, relay flags, result semantics, review, and resumption.

## Boundaries

- Supported implementers are `opencode`, `agy`/`antigravity`, `sanad`, and `claude`.
- Load and follow `agy-delegate` for Antigravity, `opencode-delegate` for OpenCode, `sanad-delegate` for Sanad Agent, and `claude-delegate` for Claude Code. Do not copy or reinterpret their operational instructions.
- Use `delegate-setup` only when the user wants reusable fleet lanes. Direct one-off dispatch does not require a lane.
- For Sanad implementation, also load `Sanad Agentic Developer`; use an isolated worktree for every parallel write task.
- Never run two tasks concurrently in the same OpenCode session, Antigravity conversation, or Sanad session.
- Never commit, push, merge, or open a pull request unless the user explicitly authorizes that delivery action.

`<skill-dir>` below means the directory containing this file.

## 1. Bootstrap once per machine

Check prerequisites and installed integrations:

```bash
node "<skill-dir>/scripts/bootstrap.mjs" check
```

`check` distinguishes the installed Sanad CLI from the source workflow. Developer mode (a Sanad source checkout is present): a validated source-development fallback is accepted, and an entry found without `fvm`/`dart` on PATH asks to install fvm for the source workflow. End-user mode (no source checkout): the packaged CLI is installed via the `sanad-setup` skill. An installed `sanad` command always remains the preferred delegation path.

If anything is missing, show the complete planned changes and obtain explicit approval. Then run:

```bash
node "<skill-dir>/scripts/bootstrap.mjs" install --yes
```

The installer adds only missing dependencies. Authentication remains user-owned: after installation, complete any browser/keyring login requested by the implementer CLI, then rerun `check`. The bootstrap script does not attempt automatic Sanad installation. Claude Code is an optional implementer lane: `check` reports its CLI, version, and auth state, and its `claude-delegate` skill is planned for installation only when that CLI exists, so a coordinator that never delegates to Claude is never told its machine is unprepared.

## 2. Choose workspace and continuity

Every task must declare an absolute `workspace` for supervisor identity and as the delegated execution boundary. It is also the default process spawn directory. A Sanad source-development task may additionally declare an absolute `sourceRoot`; the supervisor then spawns the validated `fvm dart run <entry>/sanad_agent.dart run` command from that checkout while preserving `workspace` as the target execution root. For Sanad, neither field overrides the CLI targeting contract: choose either a registered `--workspace` or an unregistered temporary `--execution-root` in the task arguments.

Inspect the remembered identity for that workspace:

```bash
node "<skill-dir>/scripts/supervisor.mjs" identity --workspace <absolute-path>
```

Use identity deliberately:

- **Independent task:** start a fresh session/conversation. OpenCode still associates it with the workspace-derived project. For Antigravity, use the remembered `projectId` with `--project` when the user wants the same logical project but a new conversation. For Sanad, use `--workspace` for registered project continuity or `--execution-root` alone for a temporary unregistered filesystem context.
- **Continuation or repair:** pass the exact remembered `sessionId`/`conversationId` to the owning delegate relay.
- **Parallel work:** use separate sessions/conversations. Parallel write tasks also require separate worktrees.

The supervisor records project/session/conversation identifiers from completed relay results in the user config directory. It does not silently resume them.

A task is one conversation across its attempts. When an attempt starts without a `--session` pin, the session id the run reports — from a lifecycle event or from the terminal `result.json` — is pinned back into that task's own arguments and persisted, so every later `continue` resumes the conversation the attempt opened instead of starting another one. `continue --new-session` drops the pin for the next attempt and that attempt's own session is pinned the same way; an attempt that never reports an id pins nothing, and a task that already pins a session is never rewritten. `status` and `inspect` name the pin (`Pinned Session` / `pinnedSessionId`) and the journal records it once as `session_pinned`. The pin belongs to Sanad tasks, whose invocation contract the supervisor validates; another implementer's relay arguments stay opaque.

A `continue` that resumes a pinned session does not resend `--provider`, `--model`, or `--thinking-mode`, so the daemon keeps the route the session already holds; pass those flags explicitly to switch the route for that attempt, and `--new-session` keeps the task's stored route for a fresh conversation. The journal and task status name the route flags that were sent, or that the session route was kept. When an attempt starts without a `--session` pin, the session id the run reports — from a lifecycle event or from the terminal `result.json` — is pinned back into that task's own arguments and persisted, so every later `continue` resumes the conversation the attempt opened instead of starting another one. `continue --new-session` drops the pin for the next attempt and that attempt's own session is pinned the same way; an attempt that never reports an id pins nothing, and a task that already pins a session is never rewritten. `status` and `inspect` name the pin (`Pinned Session` / `pinnedSessionId`) and the journal records it once as `session_pinned`. The pin belongs to Sanad tasks, whose invocation contract the supervisor validates; another implementer's relay arguments stay opaque.

## 3. Prepare tasks

Write one self-contained brief per task according to the owning delegate skill. Prepare a JSON specification.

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

The relay path comes from the installed `claude-delegate` skill, whose flags (`--read-only`, `--session`, `--resume-last`, `--max-turns`, `--max-budget-usd`) are forwarded unchanged. The supervisor validates only `--brief`, `--cd`, and `--out-dir`; with `--out-dir` declared, `resultPath` and `timelinePath` default to that directory's `result.json` and `events.jsonl`, so the observed artifacts match what the relay writes. `implementer: "claude"` is never a Sanad task: `home`, `sourceRoot`, the session pin, and the daemon-turn follow stay Sanad-only, and the Claude Code session id is remembered in the workspace registry for a later `--session <id>` continuation. Claude tasks also require the `claude` CLI to be authenticated (`claude auth status`).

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

A Sanad task running against a managed custom Home must declare `home: "<absolute-sanad-home>"`. The supervisor validates the path (absolute, existing directory), injects `--home` into the worker invocation, and spawns the worker with `SANAD_HOME` set to that Home and any inherited `SANAD_STATE_HOME` removed, so a detached worker and everything it starts never fall back to the caller's or the default Home (observed standalone/exit 78 and a migrated default Home). Declaring `--home` inside `args` is rejected as ambiguous, and `home` is valid only for Sanad tasks. Secrets and tokens never belong in `home`, briefs, arguments, or specs.

Build relay arguments from the loaded delegate skill. The supervisor treats non-Sanad relay arguments as opaque, with one exception: a `claude` task must declare the isolation boundary it already models — `--brief` (an existing absolute file), `--cd` (absolute, canonical equal to the task workspace), and `--out-dir` (absolute) — so a supervised Claude task cannot edit a checkout the run does not own and always publishes `result.json` and `events.jsonl` inside its artifact root. Every other Claude relay flag stays opaque. For Sanad it validates only the required machine-contract flags and workspace boundary. Commands are spawned directly except that Windows `.cmd`/`.bat` wrappers require Node's shell mode after shell metacharacters have been rejected. Keep secrets out of briefs, arguments, specs, and logs.

### Sanad Runner Exit & Reason Codes across Restarts
When a Sanad task crosses an Agent daemon restart, `sanad run` reconnects within its reconnect window and follows the reclaimed turn. If failure occurs, it emits typed reason and exit codes:
- **`turn_in_flight` (exit code 3):** The target session is still owned by an active durable turn (`running`, `resuming`, `waiting`, or `stopping`). The supervisor must not immediately re-dispatch the same task or send another prompt to that session; inspect the session status or wait for the active turn to settle. A parked `blocked` turn and a `queued` turn never refuse a dispatch.
- **`reconnect_window_expired` (exit code 1):** Gateway connection was lost during execution and the daemon did not recover within the configured `--reconnect-timeout` (default 60s). The turn may still be running headless in the daemon; verify daemon health before retrying.
- **`turn_lost` (exit code 1):** Reconnection succeeded, but the restored session history no longer contains the original turn lineage.
- **`home_identity_mismatch` (exit code 78):** Reconnection discovered an endpoint belonging to a different Sanad Home. This is a fatal isolation error; do not retry against the same misconfigured endpoint.

While the run crosses the restart it stays alive and emits `reconnecting`, `reconnected`, and `re_attached` lifecycle records on its event stream. Treat those as liveness evidence and do not cancel or re-dispatch the task while they appear; a `blocked` cause still ends the run at once with exit 1.

## 4. Run Topology: Start, Add, Enqueue, and Close

The supervisor maintains one long-lived run per reviewing orchestrator. The worker process remains active even when initial tasks settle, allowing dynamic task registration and queueing.

### 4.1. Start a supervisor run

```bash
node "<skill-dir>/scripts/supervisor.mjs" start \
  --spec <tasks.json> \
  --run-dir <absolute-run-directory> \
  [--max-concurrency <n>]
```

The command returns after the detached supervisor publishes a startup handshake. Record its JSON output (`runDir`, `supervisorPid`, and `cursor`). One supervisor runs per user: while another live supervisor holds the per-user seat (`<configRoot>/delegate-task-supervisor/supervisor-seat.json`), `start` refuses with that pid and run directory and a non-zero exit, and replaces a stale dead-pid record silently; run-scoped commands (`add`, `enqueue`, `status`, `steer`, `watch`) never consult the seat. Artifacts remain outside the source workspace so relay bookkeeping does not dirty the repository. On Windows, the launcher uses the existing Explorer shell as a broker so an Agent-owned kill-on-close Job does not terminate the supervisor when the initiating tool call returns; a missing broker handshake is a launch failure, never a reported running task.

Register tasks in `held` state without immediately launching them:

```bash
node "<skill-dir>/scripts/supervisor.mjs" add \
  --run <run-directory> \
  --spec <additional-tasks.json>
```

### 4.3. Queue tasks dynamically (`enqueue`)

Move previously held tasks into the execution queue:

```bash
node "<skill-dir>/scripts/supervisor.mjs" enqueue \
  --run <run-directory> \
  --task <task-id>
```

Or append a new specification and queue its tasks immediately in one operation:

```bash
node "<skill-dir>/scripts/supervisor.mjs" enqueue \
  --run <run-directory> \
  --spec <additional-tasks.json>
```

### 4.4. Explicit close (`close`)

When all implementation and review tasks are finished, explicitly close the run. Closing stops accepting new tasks and drains running/queued tasks before the worker completes:

```bash
node "<skill-dir>/scripts/supervisor.mjs" close \
  --run <run-directory> \
  [--wait]
```

### 4.5. One session per task, and recovery after an outage

- A task is one conversation across its attempts. A re-dispatch after an attempt stopped ends the old daemon session first (`sanad session stop <id>`) and confirms it is idle; never run two turns in one session.
- Continue the same task with `continue --task <id> --brief-file <short delta>`. Never resend a brief into a session that already holds it.
- After a daemon or host outage, start ONE new run instead of reusing dead runs, and re-add only tasks whose last turn did not finish. Check both the session state and the task's result and gates: a finished session with its final answer and satisfied gates is never re-added. Re-add under a new task id pinned to the SAME `--session` with a one-word continue brief; the re-add carries NO route flags (`--provider`, `--model`, `--thinking-mode`; a pinned `continue` sends none unless given explicitly — see `sanad-delegate` §7.3). A busy session refuses dispatch with `turn_in_flight`, which the supervisor surfaces so the coordinator follows the active turn instead of re-dispatching; an idle session starts a new turn. A merged supervisor fix needs a new run, so the run executes the fixed scripts.

## 5. Wait for intervention without scheduling or polling

Wait event-first for one meaningful transition:

```bash
node "<skill-dir>/scripts/watch-once.mjs" \
  --run <run-directory> \
  --since <last-sequence>
```

This command is event-driven. By default, it blocks until a task enters an intervention status (`needs_input`, `needs_permission`) or a terminal status (`completed`, `failed`, `blocked`, `timeout`, `aborted`, `interrupted`, `cancelled`, `incomplete`, `needs_review`, `follow_lost`), prints one JSON event, and exits. It does not wake on routine `running` or `resumed` transitions unless `--all` is passed. A stall wake-up is a real stall (see §6), never a task that is busy or merely waiting for a free slot. It also returns a synthetic `supervisor_stale` intervention event when a manifest says `running` but its supervisor PID is dead, using filesystem events first and a one-second bounded liveness fallback so callers cannot block forever on stale state. Review that task or intervention, update the cursor from the returned `seq`, then invoke `watch-once` again.

A watcher can be interrupted and restarted without stopping workers or losing already-journaled events.

**Watcher discipline.** Launch the watcher in the background (never a shell `&`), keep exactly one watcher per run, and never add a parallel polling loop beside it. Read every event as it arrives, act on `blocked`, `follow_lost`, `failed`, and `needs_input` at once, and re-arm in the SAME turn. When no task is active, pause the watcher and re-arm on the next enqueue. A session that left supervisor tracking (after a follow deadline or a manual session retry) is stopped and re-entered with `continue`, or as a new task id pinned to the same session when the provider must change — never watched by an extra poller. After any outage or daemon restart, run `status --brief` and `session show` for every running task before acting.

**External event source.** `watch --external <command|file:path>` adds one generic source to the same stream (D38: the supervisor holds no tracker code). Each physical line is one event and its first `#<number>` is its card number; `file:<path>` reads an appended file instead of running a command. The coordinator writes the cards that are running work, one per line (`123` or `#123`), to the file given by `--running-cards`, and D49 orders the merge: level 1 at once (local action-needed events first, then external lines touching a running card), level 2 the other local events (`--all`), level 3 the remaining external lines, batched until a seat is free or local events are quiet and never held past ten minutes. A source that fails or exits prints one clear notice and is restarted with bounded exponential backoff; after the bound it stops and local events keep flowing. A file source resumes from the offset recorded in the cursor. In local mode no external source is configured (D42).

**A one-shot watcher is not a daemon.** `supervisor.mjs watch --once` prints the current batch and returns by design: everything journaled after it exits stays unread until it is invoked again. On 2026-11-09 (run13) that cost three `blocked` transitions and four `follow_lost` records, which sat unread for 17 minutes after the run had already stopped. For a coordinator that wants to be told, keep the watcher running with an additive linger window instead of re-invoking it by hand:

```bash
node "<skill-dir>/scripts/supervisor.mjs" watch \
  --run <run-directory> \
  --cursor <cursor-file> \
  --once --linger-sec 3600 \
  --summary-command "./scripts/sanad-dev inventory --no-size --no-pr --no-remote"
```

`--linger-sec <n>` keeps consuming for `n` seconds after the first batch and prints every later alerting transition as it arrives; with it set, `--timeout-sec` measures "no new actionable event for n seconds" from the last printed batch instead of from the start. Omitting the flag keeps the documented one-shot contract exactly. `--cursor` still advances only after a line is flushed, so a killed watcher replays rather than loses. The optional `--summary-command` above uses the cheap read-only inventory path (no disk scan, no pull-request lookup) to compute the worktree/orphan/test-environment segment once per event batch.

**Caller timeout does not mean worker failure.** If an agent tool call that blocks on `watch-once` times out, the worker and the supervised tasks keep running; a watcher timeout only ends the caller's wait. Re-enter with the cursor from the last returned event (or `supervisor status --run <dir> --json` to read the current `seq`), then resume with `--since <seq>`. Use only bounded `status`/`inspect` reads between waits; never schedule polling or stop the worker because a watcher call timed out.

### 5.1. Keep watching after a worker exits

A `sanad run` process is only the transport for one daemon turn. When it exits while the daemon still owns that turn — a transient provider timeout, a daemon restart that reclaims the turn, or a signal that ended the transport — the supervisor keeps the task non-terminal as `following` and polls `sanad session show <session-id> --json` instead of reporting a failure. That default `session show` path uses the bounded `get_session_status` query with zero full-history reads (old daemons fall back once per process to history, inside one startup/status/history probe budget under the 20s probe timeout), and each probe's socket/command/response logs stay at FINE for an anonymous probe. Nothing is required in the specification: the behaviour is on by default for every Sanad task whose session id is known.

The poll journals the same events an attached worker produces: `needs_input` and `needs_permission` (with request id, tool name, and questions), `blocked` and `waiting` (with their cause), `retrying`, `resuming`, and the terminal outcome. `watch-once` wakes on every attention state exactly as it does for an attached task, and the automatic retry policy applies to a followed block with the same grace, attempts, and transient-cause set. `following` itself is progress, never a wake-up.

**The route rides along with the projection.** The same `sanad session show --json` probe already carries `provider_instance_id`, `model`, `thinking_mode`, and `route_revision`, so the follower stores the latest route on the task instead of running another command. The route and its revision baseline are bound to the session id: a replaced session (for example `continue --new-session`) clears the old route and starts a fresh baseline, so the new session never prints the old route or a false failover. Every `watch` event line for a task carries the route compactly (`route provider=… model=… thinking=… rev=…`), and when `route_revision` rises within the same session — Sanad failing a session over on its own, for example after a provider usage limit — the follower journals one actionable `route_changed` event naming the old and new route. A coordinator reading the watcher therefore never needs `session show` after an event to learn whether the route changed.

**An attached task reports a block when it happens, not when its transport leaves.** `sanad run` appends one `blocked` timeline record the moment the daemon states it will not continue the turn — the same record shape it already publishes for `retrying`, carrying the daemon's `code`, `cause`, `message`, and `retry_after_ms` — and only then exits. The worker journals that record as an actionable `blocked` transition, so the alert no longer waits for the exit plus the first follow probe, and a probe that fails during a daemon restart can no longer report the block as `failed` or unreadable. When the follow then mirrors the same durable block it repeats the same cause: one parked turn, one claim. The entry `following` transition already carries that durable cause — never the transport's own terminal `blocked` — so the exit means the transport left, not that a second cause appeared. A notice that still promises an automatic attempt never becomes that record — it stays `retrying (n/N)` progress.

**A retry in progress is not a failure.** The daemon owns recovery, and it tells observers what it is doing: a retryable failure it schedules is a `waiting` notice carrying `retry_attempt`/`retry_budget`, and the runtime notice stays on the projection while it retries. The supervisor reports such a task as `retrying (n/N)` — live, non-actionable progress — and only reports `blocked` when the daemon will not continue on its own: a non-retryable reason, a spent budget, or a cancelled resume. The same rule applies to `sanad run`, which prints `retrying (n/N)` and keeps following instead of exiting, including when a re-attached turn reads the wait from its durable projection rather than from a live broadcast. Evidence for the reading lives in `session show <id> --json`: `execution_state`, `runtime_notice`, and the derived `retry` object (`pending`, `stopped`, `attempt`, `budget`, `label`). The daemon's structured reason is recorded with the retry (`daemonRetryReason`) and is the task `cause` when the worker's own artifact named none, so a retry that never produced an artifact still reports `upstream_rate_limit` instead of an unnamed cause; `status --brief` prints it as `daemon-retry n/N <reason>`. `retry --task` still accepts a `retrying` task, because a manual retry shortens the scheduled wait; a route-changing retry (`--provider`/`--model`) is refused there, because it would cancel the daemon's recovery, so the caller waits for it to end: a finished task then continues with the fallback route and a one-word brief, while a task still parked `blocked` takes the route switch directly or is cancelled and continued (procedures in `sanad-delegate` §7.4); an unknown session id is a `session_not_found` error from the CLI, never an `idle` session. A durable `idle` snapshot ends the turn, so a notice it left behind never reads as `retrying`: the follow settles instead of waiting for a retry that will never arrive.

| Control | Default | Meaning |
|---|---|---|
| `--follow-poll-ms` | `30000` | Base cadence; one-shot follow polling doubles the interval while the live snapshot is unchanged |
| `--follow-poll-max-ms` | `120000` | Idle-backoff ceiling (`30s → 60s → 120s`); cadence resets to base on activity, transition, retry, or an unreadable probe |
| `--follow-deadline-ms` | `3600000`, or the task's own `--timeout` | How long a followed turn may stay in flight before the task ends `timeout` |
| `--follow-lost-polls` | `3` | Consecutive unreadable reads that, together with the window below, end the task `follow_lost` |
| `--follow-unreadable-grace-ms` | `300000` | How long a confirmed follow tolerates an unreachable daemon (a restart) before `follow_lost` |
| `--cancel-force-kill-ms` | `10000` | Grace between the cancelling `SIGTERM` and the forced `SIGKILL`, both sent to the process group |

Start the run with `--follow-poll-ms 5000` when a question must reach a human quickly, and set the task's `--timeout` when the work has a known bound: that timeout becomes the follow window. The follower uses a one-shot timer chain and persists `idlePolls`, `nextPollAt`, `nextPollMs`, and `maxPollMs`; `status` and `status --brief` expose the next-poll and backoff state, so a quiet followed turn polls far fewer times than a fixed 30s cadence without delaying a new question or completion beyond the capped interval.

**A restart is not a lost session.** An unreadable probe is classified before it is allowed to end anything, because "the session is gone" and "the daemon is not answering" are different facts:

- The CLI's own `error_code: session_not_found` (from `session show <id> --json`) is definitive: the id is not on this daemon any more, so the task ends `follow_lost` with cause `session_not_found` as soon as `--follow-lost-polls` reads agree.
- Every other failure — an unreachable gateway, a probe timeout, an unknown fault — is transient. It is tolerated for `--follow-unreadable-grace-ms`, journalled **once** as a `follow_unreadable` notice (not a wake-up), and then the same follow resumes the **same** session with no re-follow command, no new attempt, and no lost conversation. Only when the window itself expires does the task end `follow_lost`, with cause `session_unreadable` and the failures, the window, and the CLI's own stderr in `follow.error`.

The rule lives in one pure function (`followReadFailure` in `scripts/supervisor-follow.mjs`) that the follower and the incident suite share, so a mock cannot disagree with production. On 2026-11-09 (run13) a deliberate daemon restart outlived three 30s polls and turned four live, `resuming` sessions into terminal `follow_lost` tasks; one of them finished its turn afterwards.

**Watch the code, not only the run.** A run executes the skill scripts of the checkout it was started in, for its whole life, so a merged fix is not a running fix. `start` records `code` (`root`, `commit`, `shortCommit`, `branch`, `dirty`) in the manifest and prints it in the handshake; `status` prints a `CODE` line and `status --brief` adds `code=<short>` plus `CODE_BEHIND_ORIGIN_MAIN=<n>` when the run is behind the locally known `origin/main` (no network is used, and an unavailable comparison says `unknown` instead of guessing). Restart the supervisor after a merged supervisor fix, and check that line before concluding that a fix did not work.

**`completed` needs evidence.** An `idle` session is not a verdict: it only says nothing is publishing the turn any more. `sanad session show <id> --json` carries no terminal turn record, so the verdict comes from the durable message accounting in `summary` — `final_answers` counts the assistant's finished replies and `user_messages` counts the turns sent to the session. A turn that finished normally leaves a final answer behind; one that was stopped, cancelled, or interrupted leaves its user message and whatever tool activity it produced, and no answer. So a followed task ends `completed` only when a final answer appeared inside the follow window or the session holds one for every user turn, and otherwise ends `failed` with `cause: turn_interrupted` (or the daemon's own cause) and an event a watcher can act on. The verdict is recorded under `follow.evidence` (`finalAnswers`, `userMessages`, `reason`). The result the task reports is that same verdict, so a status line can never show `completed` next to a worker artifact's `interrupted`: a late artifact is reported as `later-result` for triage.

**A blocked provider request rejection with a durable reply is a completion with a warning.** When the last observation was `blocked` by a provider request rejection — the closed 4xx-class runtime reasons (`auth`, `billing`, `rate_limit`, `upstream_rate_limit`, `context_overflow`, `payload_too_large`, `invalid_request`, `model_not_found`, `content_policy_blocked`), keyed on the runtime notice `reason` and never on a status code or message text — and the same durable message accounting proves a final assistant reply, the task ends `completed` with a structured warning `{kind: 'provider_request_rejection', reason, status?}` recorded on `follow.warning` and in the result digest. Only the structured reason and status are stored; no provider message or body is copied. A blocked rejection without a final reply, or any non-rejection reason such as `overloaded`, still ends `failed` with the block cause.

**A group, not a pid.** A Sanad spec commonly runs through a wrapper (`fvm dart run …`, `npm …`), and the process that talks to the daemon is its child. Every task is therefore spawned in its own process group, `pgid` is recorded in the manifest, and cancel, the forced kill, and a graceful supervisor shutdown signal the whole group. After the direct child exits the group is verified with signal `0` before the exit is accepted: a group that outlives its child journals an actionable `worker_group_alive` and the follow reports `worker_exited_group_alive` instead of `worker_exited_turn_in_flight`. A cancelled group whose wrapper exits first is still force-killed on schedule. Never signal a task by name or pattern; use the recorded pid or `pgid`.

The final state is the turn's own durable outcome — and only a final assistant reply proves a completion. If the daemon reported a block, a stop, or a completed turn with its reply, that is what the task records; a terminal `result.json` written during the follow wins over it, and every terminal event names its `resultSource` (`worker_artifact` or `daemon_session`). When the session cannot be read at all, the worker's own verdict is kept; when a confirmed follow loses the session, the task ends `follow_lost` with the reason, which is terminal and actionable.

One boundary is worth knowing before you rely on it: the follow starts only when the daemon still owns the turn, and it never invents a turn that the daemon has already dropped. A transport that dies before the turn reaches a suspendable state (a question, a permission request, a block) takes its turn with it, so the task keeps the worker's own verdict (`follow.reason: turn_not_in_flight`) instead of waiting for work that no longer exists. A turn that reached a pending request or a block survives its transport, which is the case the follow exists for.

**Answering a followed task.** The event carries the session id and the request id, so the answer goes to the exact request, with the same Home the task was launched with:

```bash
sanad session answer <session-id> -r <request-id> --answer "<answer>" --home <task-Home>
sanad session permission <session-id> -r <request-id> --allow --home <task-Home>
```

Report the request to the user first and let them decide; the supervisor never answers on an operator's behalf, and it never journals the answer. An unanswered question is repeated in the next status report after 10 minutes, and the task stays parked until the owner answers it or cancels the task. A followed task is still cancelled with `cancel --run <dir> --task <id>`: the daemon session is stopped and the task settles `cancelled` without waiting for a process that no longer exists. `continue` needs a terminal task, so it applies after the follow ends, never during it.

## 6. Inspect progress and let the user watch

Current status:

```bash
node "<skill-dir>/scripts/supervisor.mjs" status --run <run-directory>
```

A task's observable action timeline:

```bash
node "<skill-dir>/scripts/supervisor.mjs" timeline --run <run-directory> --task <task-id>
```

When the user asks to watch a particular subagent, open a dedicated terminal window:

```bash
node "<skill-dir>/scripts/supervisor.mjs" view --run <run-directory> --task <task-id>
```

The terminal follows observable events until interrupted. Closing it does not stop the task. On Windows, `view` writes a run-local viewer script and asks the existing Explorer shell to open it, keeping the terminal outside an Agent-owned kill-on-close Job; the window pauses instead of disappearing if the viewer exits with an error. OpenCode normally exposes structured tool events. Antigravity visibility is limited to the lifecycle and log data emitted by its relay; never claim unavailable private reasoning or tool detail.

Other useful views:

```bash
node "<skill-dir>/scripts/supervisor.mjs" logs --run <run-directory> --task <task-id> --tail 100
node "<skill-dir>/scripts/supervisor.mjs" inspect --run <run-directory> --task <task-id>
```

`status`, `timeline`, and `logs` human outputs include a bounded **Session Observability** footer reporting true session state (`working`, `waiting for input`, `waiting for permission`, `waiting`, `retrying (n/N)`, `resuming`, `blocked`, `stopped`, `completed`, `following the daemon turn`, `follow lost`, or `unknown`), the daemon session this task resumes when its arguments pin one, error cause (`provider_timeout`, `rate_limit`, `network_error`, `provider_quota`, `auth_error`), state-since, last progress timestamp, elapsed duration, observation source, current time, and — for a followed task — the follow start, deadline, poll count, last poll, next poll, and idle-backoff state. PID liveness is shown only as observation metadata and never establishes `working`; without persisted progress the state is `unknown`. Timelines strictly display full ISO timestamps with timezone (`YYYY-MM-DDTHH:mm:ss.sssZ`), distinguish stream receipt time (`(received: <ISO>)`), and label missing historical timestamps as `[unknown time]` without manufacturing fake times from file mtime. Observer attachments persist timing records in `observers/<pid>.json`, tracking start and cancellation cleanly without manufacturing durations when hard kills occur.

Default `watch-once` wakes on blocked, waiting, retrying, resuming, intervention, and terminal transitions; use `--all` only when routine transitions are also relevant. Use `--follow` only in a human-owned terminal. Agent tool calls use bounded reads or `watch-once`, never an indefinite follow stream. A task that is `following` a daemon-owned turn is observed through the session, so `status` reports where the observation came from instead of implying a live worker; plain progress still never wakes a watcher.

**Stall alerts are evidence-based.** A task makes progress whenever it writes something observable — a new timeline record, growth of its `events.jsonl`, its stdout or stderr stream, or a change to its `result.json` — and a `progress_stall` is measured from the **latest** of those, never from task start. A headless Sanad turn publishes only lifecycle records and streams its work to stdout, so nothing about it may be called silent while that stream grows. A scheduled retry is the one silence a task cannot publish: when the daemon states a wait, the silence clock is `max(latest signal, stated deadline)` (`resume_at`, else `retry_after_ms` from the state that published it), so a turn the daemon is legitimately waiting out is never called stalled; a deadline that has **passed** still stalls, because the promised attempt never arrived. `status` and the worker journal call one exported rule, so the read-only view and the journal can never disagree. When progress returns after a real stall the task journals one non-actionable `progress_resumed` and never re-fires while work continues, and a task that blocks or settles clears the flag. A queued task waiting for a busy concurrency slot is the queue working: `status` reports its position and `awaiting_slot` reason, and it is never journaled as a stall however long the wait lasts. `queued_stall` is reserved for defects a coordinator can act on — a free slot the task was not launched into (`launch_pending`), or every slot held by a process that is already gone (`slots_frozen`). `watch` prints only actionable records by default: terminal outcomes, `blocked`/intervention states, real stalls, and `route_changed`. `--all` adds routine transitions, `progress_resumed`, and the other non-actionable notices.

**One event, one compact summary.** After each printed text event (and attached as `summary` on each `--json` entry), `watch` prints one short `summary` line built from cheap local reads only; a machine-local wrapper script that filtered events and ran these checks is retired. It reports seats `active/max` and `queued`, commits behind the locally known `origin/main` for the delegation CLI the supervisor spawns (`sanad --version` now prints its build `Commit:`; the build SHA is cached while the count is recomputed against the local ref each refresh), the running daemon resolved for the event's task Home and gateway endpoint (live `dev/runtime-launcher-*.json` lease only; `?` when no matching runtime can be identified), and the supervisor code, disk free from a single `statfsSync` call (omitted when the runtime exposes none; no subprocess), and every configured file cap. Two options feed the project-specific parts: `--summary-command <command>` runs one user-configured read-only command once per event batch and condenses its output (inventory-shaped text or JSON reduces to worktrees removable/keep/dirty, test environments, and orphans; any other text is condensed to its last line), and repeatable `--size-cap <path>:<bytes>` reports each file's size against its cap (`ok` or `OVER`). No network is used, no per-session CLI call is made, and no running-test-process count is attempted.

## 7. Review every result

A terminal status means the relay exited; it does not prove correctness. Follow the owning delegate skill to inspect the result, diff, touched files, and gates. Surface scope changes and decisions instead of silently absorbing them. Preserve the session/conversation identifier for targeted continuation when rework is required. For Sanad tasks, inspect `cause` and `error_code` before retrying: `turn_in_flight` (exit 3) indicates that the session's prior turn is still active, while `reconnect_window_expired` indicates follow failure across daemon restart.

## Included scripts

- `scripts/supervisor.mjs` — the CLI entrypoint (flags, `HELP`, `main`), `start`, and the composition root for `__worker`; every command it dispatches lives in the module that owns that responsibility.
- `scripts/supervisor-spec.mjs` — `validateTask`/`validateSpec`: the only place a submitted spec is accepted.
- `scripts/supervisor-core.mjs` — the shared primitives every other script imports: fail-fast errors and option helpers, run paths and the run manifest, `publicTask`, the task's argument surface (`sessionPin`, `stripSessionArguments`, `effectiveTaskArgs`), atomic JSON, time parsing, and the `result.json` digest a terminal task is reported from.
- `scripts/supervisor-registry.mjs` — run identity and the workspace registry: the project/session remembered per workspace, keyed by the canonical workspace path.
- `scripts/supervisor-windows.mjs` — the Windows broker, its handshake, and the batch quoting both launch paths share.
- `scripts/supervisor-control.mjs` — `sendControlRequest` and the commands that change a live run: `add`, `enqueue`, `continue`, `steer`, `retry`, `cancel`, `set-concurrency`, `close`, plus the launch verification they report.
- `scripts/supervisor-views.mjs` — the read-only surfaces (`status` verbose/`--brief`/`--json`, `inspect`, `timeline`, `logs`, `view`) and the queue/progress formatting they quote.
- `scripts/supervisor-watch.mjs` — the durable `watch` loop with its cursor, the actionable-event enrichment every wake-up goes through (including the compact route on each line and the `route_changed` event), and `reconcileRun`, which turns a dead worker or a settled session into manifest state (`status` imports it too, so both surfaces repair the same way).
- `scripts/supervisor-external.mjs` — the generic external event source of `watch` and the D49 policy it applies: line intake from a command or appended file, card extraction, running-card levels, the ten-minute batch decision, bounded restart, and the durable file offset.
- `scripts/supervisor-summary.mjs` — the compact per-event summary: route formatting, `--summary-command` output condensation, seats/queued counts, offline `origin/main` staleness for the CLI, per-event Home/endpoint daemon resolution, and supervisor code, one-statfs disk free, and `--size-cap` checks.
- `scripts/supervisor-provenance.mjs` — the code a run executes (`git rev-parse` of the skill's own checkout at `start`) and the offline comparison with `origin/main` that `status` reports as its `CODE` line.
- `scripts/supervisor-seat.mjs` — the per-user single-instance seat: `start` refuses a live supervisor pid and silently replaces a dead one.
- `scripts/supervisor-worker/context.mjs` — `createWorkerContext`: run configuration, mutable worker state, and the four journal writers (`persist`, `persistTasks`, `transition`, `notice`).
- `scripts/supervisor-worker/child-process.mjs` — process spawning, task environment composition, process-group signalling, and group-survival probes.
- `scripts/supervisor-worker/reconcile.mjs` — `createReconciler`: progress-signal sampling (timeline, stdout/stderr, and result artifact growth), queue stall, progress stall, and lost-worker detection.
- `scripts/supervisor-worker/scheduler.mjs` — `createScheduler`: monitor tick, run completion checks, request watcher/rescan, signal handling, and worker startup (`runWorker`).
- `scripts/supervisor-worker/launcher.mjs` — `createLauncher`: slot concurrency, launch backoff, process exit handling (`finishTask`), and task launching; a result artifact that names its session is reported to the session owner like any lifecycle event.
- `scripts/supervisor-worker/timeline.mjs` — `createTimelineObserver`: timeline file and relay stream observation, session id extraction into the session owner.
- `scripts/supervisor-worker/follower.mjs` — `createFollower`: background turn follow loop, probe polling, and follow settlement.
- `scripts/supervisor-worker/session.mjs` — `createSessionSupport`: auxiliary CLI command invocation (`show`, `stop`, `steer`, `retry`) and `recordTaskSession`, the one owner of the session a task's attempts belong to (it pins the id into the task's arguments when the attempt started unpinned).
- `scripts/supervisor-worker/requests.mjs` — `createRequestHandler`: control request processing (`cancel`, `continue`, `steer`, `retry`, `add`, `enqueue`, `set-concurrency`, `close`) and auto-retry evaluation; `continue` rewrites the delta brief and, with `--new-session`, strips the session pin the session owner later restores.
- `scripts/bootstrap.mjs` — discover and check delegate skills or implementer CLIs (`opencode`, `agy`, `sanad`).
- `scripts/watch-once.mjs` — race-safe event-driven wait for intervention (`needs_input`, `needs_permission`) or terminal transitions.
- `scripts/timing-report.mjs` — read-only per-task timing table from the run records and test-queue job records (D43): role, model, active and waiting minutes, mapped wait reason, estimate versus actual; `calibrate` aggregates the timing tables of finished task files per weight.
- `scripts/supervisor-events.mjs` — the shared journal vocabulary: terminal states, actionable notices, and the `watch-once` wake set.
- `scripts/supervisor-stalls.mjs` — the stall policy both the worker and `status` import: the artifact signatures that count as progress, the silence verdict measured from the latest signal, and the queue verdict that separates `awaiting_slot` from `launch_pending` and `slots_frozen`.

The pure policy modules `scripts/supervisor-events.mjs`, `scripts/supervisor-stalls.mjs`, `scripts/supervisor-retry.mjs`, and `scripts/supervisor-follow.mjs` are imported by these owners as well; none of the scripts keeps a private copy of their rules.

`test/` holds the mechanism suite (`supervisor_test.mjs`, `retry_policy_test.mjs`, `follow_classification_test.mjs`, `process_guard_test.mjs`, `bootstrap_test.mjs`) and `test/incident_regression_test.mjs`, which states one named scenario per past supervisor incident. Every supervisor fix ships a named incident-regression test there. Run them from this directory with `node --test test/*_test.mjs`; Public CI runs the same command as the `Supervisor skill tests` job, so a change that breaks following, alerting, or a previous incident fails a pull request instead of a live run.
