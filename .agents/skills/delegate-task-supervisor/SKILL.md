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

Read on demand: [references/task-specs.md](references/task-specs.md) for per-implementer spec shapes and restart codes; [references/follow-and-observability.md](references/follow-and-observability.md) for followed turns, stalls, and status detail; [references/watch-and-events.md](references/watch-and-events.md) for external event sources, the watch guard, card reminders, and the event summary; [references/scripts.md](references/scripts.md) for the included scripts and tests.

## Boundaries

- Implementers are `opencode`, `agy`/`antigravity`, `sanad`, and `claude`: load and follow `opencode-delegate`, `agy-delegate`, `sanad-delegate`, or `claude-delegate` respectively. Do not copy or reinterpret their operational instructions.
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

`check` distinguishes the installed Sanad CLI from the source workflow: developer mode (a Sanad source checkout present) accepts a validated source-development fallback and asks to install `fvm` when it is missing from PATH; end-user mode (no source checkout) installs the packaged CLI through the `sanad-setup` skill. An installed `sanad` command always remains the preferred delegation path.

If anything is missing, show the complete planned changes and obtain explicit approval. Then run:

```bash
node "<skill-dir>/scripts/bootstrap.mjs" install --yes
```

The installer adds only missing dependencies and never installs Sanad itself. Authentication remains user-owned: after installation, complete any browser/keyring login requested by the implementer CLI, then rerun `check`. Claude Code is an optional implementer lane: `check` reports its CLI, version, and auth state, and its `claude-delegate` skill is planned for installation only when that CLI exists, so a coordinator that never delegates to Claude is never told its machine is unprepared.

## 2. Choose workspace and continuity

Every task must declare an absolute `workspace` for supervisor identity and as the delegated execution boundary; it is also the default process spawn directory. A Sanad source-development task may additionally declare an absolute `sourceRoot`, from which the supervisor spawns the validated `fvm dart run <entry>/sanad_agent.dart run` command while `workspace` stays the target execution root. For Sanad, neither field overrides the CLI targeting contract: choose either a registered `--workspace` or an unregistered temporary `--execution-root` in the task arguments.

Inspect the remembered identity for that workspace:

```bash
node "<skill-dir>/scripts/supervisor.mjs" identity --workspace <absolute-path>
```

Use identity deliberately:

- **Independent task:** start a fresh session/conversation. OpenCode associates it with the workspace-derived project; Antigravity uses the remembered `projectId` with `--project` for the same logical project in a new conversation; Sanad uses `--workspace` for registered continuity or `--execution-root` alone for a temporary unregistered context.
- **Continuation or repair:** pass the exact remembered `sessionId`/`conversationId` to the owning delegate relay.
- **Parallel work:** use separate sessions/conversations. Parallel write tasks also require separate worktrees.

The supervisor records project/session/conversation identifiers from completed relay results in the user config directory. It does not silently resume them.

A task is one conversation across its attempts: an attempt that starts unpinned has the session id it reports pinned back into the task, so a later `continue` resumes that conversation; `continue --new-session` drops the pin. The pin is Sanad-only and `status`/`inspect` name it. A `claude` task also takes `continue` (its last attempt's session, same worktree) and `retry` (fresh session, same brief), never `steer`; `sandboxWrite` and `sandboxLoopback` let it run tests. Details: [references/task-specs.md](references/task-specs.md#claude-specification-example). Other relays' arguments stay opaque.

A `continue` on a pinned session resends no route flags (`--provider`, `--model`, `--thinking-mode`) unless they are given explicitly: the daemon keeps the session's route, and `--new-session` keeps the task's stored route for a fresh conversation. The journal and status name the flags sent, or that the route was kept.

## 3. Prepare tasks

Write one self-contained brief per task according to the owning delegate skill, then a JSON specification.

- A Sanad task targets `--workspace` (registered continuity) or `--execution-root` (temporary filesystem context), or both; at least one is required and every execution root is validated against `workspace`.
- `home`, `sourceRoot`, and the session pin are Sanad-only fields; another implementer's relay arguments stay opaque.

Specification examples per implementer, their validation details, the restart exit codes, and the derived reviewer/tester spec pattern: [references/task-specs.md](references/task-specs.md) (treat `reconnecting`/`reconnected`/`re_attached` as liveness; do not cancel or re-dispatch while they appear).

A Sanad task against a managed custom Home must declare `home: "<absolute-sanad-home>"` (absolute, existing directory): the supervisor injects `--home` and spawns the worker with that `SANAD_HOME` and any inherited `SANAD_STATE_HOME` removed, so nothing it starts falls back to the caller's or the default Home. `--home` inside `args` is rejected as ambiguous, and `home` is valid only for Sanad tasks. Secrets and tokens never belong in `home`, briefs, arguments, or specs.

Build relay arguments from the loaded delegate skill. The supervisor treats non-Sanad relay arguments as opaque, except that a `claude` task must declare `--brief` (an existing absolute file), `--cd` (canonical equal to the workspace), and `--out-dir` (absolute); for Sanad it validates only the required machine-contract flags and the workspace boundary. Keep secrets out of briefs, arguments, specs, and logs.

## 4. Run Topology: Start, Add, Enqueue, and Close

The supervisor maintains one long-lived run per reviewing orchestrator; the worker stays active after its tasks settle, so tasks can be registered and queued dynamically.

### 4.1. Start a supervisor run

```bash
node "<skill-dir>/scripts/supervisor.mjs" start \
  --spec <tasks.json> \
  --run-dir <absolute-run-directory> \
  [--max-concurrency <n>] \
  [--roles-file <absolute-checklist-file>]
```

The optional `--roles-file` names the coordinator's checklist file: every task that declares a `role` is checked read-only against its `### Roles` row and against the load-first block its brief must already carry; the supervisor refuses a brief without it and never writes one. The full contract - resolution, refusals, the exact block, and the remote boundary - is in [references/task-specs.md](references/task-specs.md#role-skills). Without the option nothing changes.

The command returns after the detached supervisor publishes a startup handshake. Record its JSON output (`runDir`, `supervisorPid`, and `cursor`). One supervisor runs per user: while another live supervisor holds the per-user seat (`<configRoot>/delegate-task-supervisor/supervisor-seat.json`), `start` refuses with that pid and run directory and a non-zero exit, and replaces a stale dead-pid record silently; run-scoped commands (`add`, `enqueue`, `status`, `steer`, `watch`) never consult the seat. Artifacts remain outside the source workspace so relay bookkeeping does not dirty the repository. On Windows a missing Explorer-broker handshake is a launch failure, never a reported running task, because the broker keeps an Agent-owned kill-on-close Job from terminating the supervisor.

Register tasks in `held` state without immediately launching them:

```bash
node "<skill-dir>/scripts/supervisor.mjs" add \
  --run <run-directory> \
  --spec <additional-tasks.json>
```

### 4.2. Queue tasks dynamically (`enqueue`)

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

**Start after another task.** A task spec may set `startAfter` to the id of an
earlier task of the same run - writer, then one or two reviewers; a task that
waits cannot be named, and an unknown id or a circle is refused at `start` and
`enqueue`. It keeps its queue place without taking a seat until that task is
`completed` with `READY` as the first line of its `REPORT.md` beside its brief;
status shows `waits for <task>`. Any other end starts nothing and journals one
actionable `start_after_unmet` event: continue the named task, or `cancel` the
waiter and enqueue it under a fresh id without `startAfter`. The wait survives a
`handover`.

### 4.3. Explicit close (`close`)

When all implementation and review tasks are finished, explicitly close the run. Closing stops accepting new tasks and drains running/queued tasks before the worker completes:

```bash
node "<skill-dir>/scripts/supervisor.mjs" close \
  --run <run-directory> \
  [--wait]
```

### 4.4. One session per task, and recovery after an outage

- A task is one conversation across its attempts: end the old daemon session and confirm it is idle before any re-dispatch, and never run two turns in one session.
- Continue with `continue --task <id> --brief-file <short delta>`; never resend a brief into a session that already holds it.
- After an outage, start ONE new run and re-add only tasks whose last turn did not finish, pinned to the SAME `--session` with a one-word continue brief and NO route flags. The full recovery rules are in [references/follow-and-observability.md](references/follow-and-observability.md).

## 5. Wait for intervention without scheduling or polling

One command is the coordinator interface:

```bash
node "<skill-dir>/scripts/supervisor.mjs" watch
```

With no options it reads `<configRoot>/delegate-task-supervisor/watch.json` and blocks continuously: there is no caller loop and no caller timeout. The file holds the run (default: the live run of the per-user seat), the cursor, the external event sources, the running-card file, `idleMin` (default 30), `gatherSec` (JSON number 0–3600, default 0: a positive value waits from the first waiting task event until that event's time + `gatherSec` before one print; a board line on an external source, a queued health alert, or a run with no running, queued, or held task ends the wait at once), and the optional command hooks `health` (every quiet minute; three failures in a row become one event), `after` (once after an event), and `work` (asked after `idleMin` without a task event; its lines print once per changed answer). Explicit options always win over the file. Each batch prints `EVENTS <n>` with its task and external ids, every event complete, a finished task's verdict line, merge-blocking lines, and report path, a `!!!` failed card hook, and one closing `now:` line. In `now:`, `running:` and `seats` count only working tasks; stopped tasks waiting for the coordinator (including held tasks and queued tasks with an unmet prerequisite; not scheduled retries) appear first as `STOPPED, needs you: <task> (<reason>, <age>)`, and each untouched stopped task emits a `stopped_reminder` event every 10 minutes (ending `watch --once`, persisted in the cursor across restarts) until the task moves on or the run ends. Continue, enqueue a held task, resolve its prerequisite, or cancel and dispatch again as appropriate. Every `completed`, `failed`, `blocked`, or `provider_wait` event of a `sanad` task also prints one `  ROUTE  <model> on <provider>  limits session … weekly … monthly …` line: the model and provider display name that ran (with missing route fields recovered from the event’s `result-file`; display name from `sanad providers --json`, else the instance id's first 8 characters) plus a bounded 5 s usage read per provider and batch through the task's own command, `limits unknown` when unavailable or late and a reset time only for a window at 80% or more; an `agy` task names its model with `limits unknown` without a call.

Keep the guard beside it; it reads the same cursor from the same file:

```bash
node "<skill-dir>/scripts/supervisor.mjs" guard
```

The guard is silent while a watch of the same coordinator runs, tolerates the normal gap between two watches, and after `--absent-sec` (default 600) prints one line with the duration, the action, and the unread events and due reminders waiting. One guard per coordinator; a second refuses while the first is live. Details: [references/watch-and-events.md](references/watch-and-events.md#watch-guard).

`watch --once` still prints the current batch and exits, `gatherSec` batches close task events into that one batch instead of waking per event, `--linger-sec <n>` keeps consuming after it, and `watch-once.mjs --run <dir> --since <seq>` waits for one run's next meaningful transition. A watcher can be interrupted and restarted without stopping workers or losing already-journaled events.

**Watcher discipline.** Launch it in the background (never a shell `&`), keep exactly one watcher per run, and never add a parallel polling loop beside it. Read every event as it arrives, act on `blocked`, `follow_lost`, `failed`, and `needs_input` at once, and re-arm in the SAME turn; pause it when no task is active and re-arm on the next enqueue. A session that left supervisor tracking (after a follow deadline or a manual session retry) is stopped and re-entered with `continue`, or as a new task id pinned to the same session when the provider must change, never watched by an extra poller. After any outage or daemon restart, run `status --brief` and `session show` for every running task before acting.

**Caller timeout does not mean worker failure.** A timed-out `watch-once` call ends only the caller's wait; the worker and its tasks keep running. Re-enter with the last event's cursor (or the `seq` from `status --run <dir> --json`) and `--since <seq>`, using only bounded `status`/`inspect` reads between waits; never schedule polling or stop the worker because a watcher call timed out.

### 5.1. Keep watching after a worker exits

When a worker exits while the daemon still owns its turn, the task stays `following` and the supervisor polls the session instead of reporting failure: it journals the same attention events, applies the same retry policy, and settles on the turn's durable outcome. `following` is progress, never a wake-up. Answer a followed request with `sanad session answer|permission ... --home <task-Home>` after reporting it to the user; never answer on the operator's behalf. Restart the supervisor after a merged supervisor fix, because a run executes the code it started with.

Follow classification, completion evidence, retry and route detail, process groups, and the poll controls: [references/follow-and-observability.md](references/follow-and-observability.md).

### 5.2. Hand over a running run

`handover` gives a live run to a new supervisor without losing its in-flight Sanad turns: the daemon owns those turns, so only the `sanad run` transport is stopped, with SIGKILL and never SIGTERM (which makes `sanad run` stop the turn). A relay task is refused, because its turn is its child process, and so is a Sanad task with no session id yet; cancel or wait for the former first, and there is no `--wait`. A second handover carries follows that already have no worker, stopping their polling first, and the handover mark and the follow records are published in one manifest write.

```bash
node "<skill-dir>/scripts/supervisor.mjs" handover --run <run-directory> [--json]
node "<skill-dir>/scripts/supervisor.mjs" start --run-dir <same-directory> --take-over
```

The manifest carries `handover: {at, fromPid}` between the two commands, and the take-over restores every task, attempt, follow, and journal sequence from it instead of starting the run again. A follow it restores reads an already-ended turn from the session's durable counts, and reports a session it cannot read as `follow_lost`, never failed.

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

Closing it does not stop the task; [references/scripts.md](references/scripts.md) lists what each view exposes.

Other useful views:

```bash
node "<skill-dir>/scripts/supervisor.mjs" logs --run <run-directory> --task <task-id> --tail 100
node "<skill-dir>/scripts/supervisor.mjs" inspect --run <run-directory> --task <task-id>
```

`watch-once` wakes on blocked, waiting, retrying, resuming, intervention, and terminal transitions by default; use `--all` only when routine transitions matter too. Use `--follow` only in a human-owned terminal: agent tool calls use bounded reads or `watch-once`, never an indefinite follow stream. A `following` task is observed through its session, so `status` reports the observation source instead of implying a live worker; plain progress still never wakes a watcher.

## 7. Review every result

A terminal status means the relay exited; it does not prove correctness. Follow the owning delegate skill to inspect the result, diff, touched files, and gates, and surface scope changes and decisions instead of silently absorbing them. Preserve the session/conversation identifier for targeted continuation. For Sanad tasks, inspect `cause` and `error_code` before retrying: `turn_in_flight` (exit 3) means the prior turn is still active; `reconnect_window_expired` means follow failure across a daemon restart. A failed result with `cause: turn_not_admitted` is the one verdict the supervisor relaunches by itself: the daemon never admitted the turn, so nothing ran and the attempt is started again within the existing launch-retry budget. Never relaunch `turn_failed`: that turn was admitted and may already have run. Each launch quarantines any existing `result.json` first, so a relaunched worker that dies before publishing its own artifact is never judged by the previous attempt's verdict.

## Included scripts

The script owners, the pure policy modules, and the test suite are listed in [references/scripts.md](references/scripts.md).
