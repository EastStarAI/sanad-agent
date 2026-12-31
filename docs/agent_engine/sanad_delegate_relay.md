---
title: "Sanad Delegate CLI Relay Specification"
description: "Machine contract for the native `sanad run` relay: argument/workspace security boundaries, versioned result and event artifacts, exit codes, and supervisor lifecycle with event-first intervention, queue control, cancellation, multi-run cursor watching, launch verification, mid-turn steering, task continuation, silence/dead-worker detection, and following a daemon-owned turn after its worker exits."
---

# Sanad Delegate CLI Relay Specification

## 1. Overview

The `sanad run` command provides the native, daemon-backed execution machine contract for delegating autonomous tasks to Sanad Agent from external orchestrators (such as `delegate-task-supervisor`, OpenCode, Antigravity, or CI/CD systems).

Instead of requiring an external runner script or language runtime, the execution relay is implemented directly within the Agent's compiled binary (`sanad run`). Orchestrators drive the CLI through standard arguments, prompt files/pipes, and structured artifact output directories.

---

## 2. Architecture & System Boundaries

```
┌────────────────────────────────────────────────────────┐
│   Supervisor / Orchestrator (e.g. OpenCode / agy)      │
└──────────────────────────┬─────────────────────────────┘
                           │ executes `sanad run ...`
                           ▼
┌────────────────────────────────────────────────────────┐
│                   sanad run (CLI)                      │
│  - Brief file / stdin ingestion (argv safety)          │
│  - Decoupled execution root via request metadata       │
│  - Serialized artifact coordinator (FIFO queue)        │
│  - Scoped lifecycle & timeout supervisor               │
└──────────────┬──────────────────────────┬──────────────┘
               │ Local Gateway WebSocket  │
               ▼                          ▼
┌────────────────────────────────────────────────────────┐
│              Sanad Agent Local Daemon                  │
│  - Resolves workspace tools & MCP to execution root    │
│  - Binds conversation & persistence to workspace ID    │
│  - Survives suspended decisions & restart recovery     │
└────────────────────────────────────────────────────────┘
```

### 2.1. Strict Separation Pact Boundary
- **`sanad-delegate` Skill:** Global instruction skill that teaches external orchestrators how to formulate invocations, handle prompt transport, and observe results.
- **`sanad run` Command:** Agent-owned native CLI implementation that manages headless turn execution, child process signal handling, timeout-triggered scoped cancellation, and serialized artifact writes.
- **Higher-Level Supervisors:** Multi-agent orchestrators (`delegate-task-supervisor`) that own task graphs, worktree life-cycle, concurrency, and human oversight.

---

## 3. Invocation Protocol & Security Boundaries

### 3.1. Parameter Ingestion & Validation
Deterministic validation ensures invalid or contradictory options fail early with exit code `2`:

| Parameter | Type | Required | Description |
|---|---|---|---|
| `--brief-file` / `-b` | Path | Conditional | Path to file containing the task prompt. Avoids argv length limits and shell escaping. |
| Positional prompt / stdin | Text / Pipe | Conditional | One-shot prompt or redirected standard input. Cannot be combined with `--brief-file`; the exit-2 error names each unexpected argument (often a value given to a flag that takes none). |
| `--workspace` / `-w` | String | Alternative | Registered persistent workspace used for conversation identity and continuity. It may accompany `--execution-root`. |
| `--execution-root` | Path | Alternative | Existing directory used as the filesystem/tool context. When combined with `--workspace`, it targets an isolated worktree without registering another logical workspace. |
| `--out-dir` / `-o` | Path | Optional | Output directory where structured artifacts (`result.json`, `events.jsonl`) are written. |
| `--session` / `-s` | UUID | Optional | Pre-allocated session identifier; generated automatically if omitted. |
| `--provider` | String | Optional | LLM provider override. |
| `--model` / `-m` | String | Optional | Model name override. |
| `--thinking-mode` | Enum | Optional | Explicit thinking option id such as `medium`, `off` or `on` (the product option ids plus legacy aliases); forwarded unchanged to the daemon, which validates it against the route before dispatch. A rejected value fails the run with exit `1` and the specific code. Legacy `--thinking` remains a shorthand for `deep`. |
| `--timeout` | Seconds | Optional | Whole number of seconds (1–86400). Scoped session stop is triggered upon expiry. |
| `--reconnect-timeout` | Seconds | Optional | Whole number of seconds (1–86400, default `60`). Bounded window that an attached `sanad run` spends reconnecting to the same Home's daemon and re-attaching to its own in-flight turn across a restart. |
| `--events` | Flag | Optional | Streams real-time NDJSON events to standard output. |
| `--allow-all-tools` | Flag | Optional | Auto-approves ordinary tool execution requests. Questions (`system_ask_user`) remain pending. |
| `--quiet` / `-q` | Flag | Optional | Suppresses banners and tool output, printing only the final assistant text. |
| `--json` | Flag | Optional | Emits structured JSON response envelope upon completion. |

### 3.2. Workspace or Temporary Execution Context

Every run must select at least one targeting mode:

1. Use `--workspace` for a registered persistent project. Its identity, path, policy, context, and tools remain aligned.
2. Use `--execution-root` alone for a one-run filesystem context. The Local Gateway flattens transported session metadata into `AgentTurnRequest.metadata`, where `execution_root` drives tools and context, survives suspended-decision recovery, and is never registered as a workspace.
3. Use both for delegated development: `--workspace` retains the existing logical conversation owner while `--execution-root` independently drives tools and runtime context in the target worktree. The CLI validates and records both; the daemon preserves both identities.
4. Neither mode creates, selects, or switches a workspace, and neither the CLI nor daemon mutates `Directory.current`.

### 3.3. Runtime Attachment & Daemon Discovery Deadlines

Without `--standalone`, a run resolves its runtime mode by probing the Local Gateway `/health` endpoint of the selected Sanad Home. That probe is the only evidence used to decide between attaching to the running daemon and starting an in-process runtime, so the CLI owns two distinct bounded deadlines plus a timeout-only startup-attach retry budget:

| Probe scope | Target | Deadline | Startup-attach retry |
|---|---|---|---|
| Targeted | An explicitly supplied endpoint: `--gateway-url`, a gateway URL or port from the environment (`SANAD_GATEWAY_URL`, `LOCAL_GATEWAY_URL`, `LOCAL_GATEWAY_PORT`), a selected-Home runtime record, or a default Home's live runtime record (`.local_gateway_endpoint.json` with an alive owner) | 2 s per attempt | Only on a health-request timeout: a single 15 s monotonic budget with a 250 ms gap and each attempt clamped to the remaining budget |
| Speculative | The default port `58085` when the default Home has no live runtime record, and the worktree port scan, whose cost multiplies across the scanned range | 300 ms | None (one request for every caller) |

Only a targeted endpoint or a default Home's live runtime record is evidence that a patient probe is warranted: a healthy but busy daemon that recorded its endpoint still attaches instead of being mistaken for an absent daemon. Without a live record, the default port and the scan keep the old speculative `300 ms` single-request policy for every caller, including `GatewayDiscoveryIntent.startupAttach`; an accepting port alone is not a reason to wait, and a closed loopback port fails fast with a refused connection. The wider bound stays far below the WebSocket connect timeout. If a default Home's live recorded endpoint times out through its patient budget, discovery stops there and returns the existing not-confirmed result inside the 15 s budget without probing the default port or scanning, because that Home's Agent is at the recorded address and nowhere else. Any other record failure (refused, another Home, authentication refusal) continues with the default-port and scan path unchanged.

Every first discovery of a gateway-backed CLI command selects `GatewayDiscoveryIntent.startupAttach`: the initial automatic `sanad run` attach, `LocalGatewayClientConnector.discoverAndConnect` (`sanad session …`, `sanad providers usage`, `sanad chat`), and `WorkspaceCliService.create`, which reuses its verified discovery result directly in `connectVerified` instead of discovering twice (an explicit `probeTimeout` still overrides this). It retries a targeted probe only when the health request itself timed out: refusals, transport errors, answered non-health responses, `401`/`403` authentication refusals, and Home-identity failures are definitive and stop immediately. A `sanad run` discovery announces each retry as `daemon busy; retrying health probe (attempt N).` on stderr for text runs (never with `--json`/`--quiet`), and the budget never carries URLs or tokens; callers without a diagnostics sink retry silently. The verified discovery result is carried into the client connect, so there is no second startup probe. Exhaustion fails closed as an unconfirmed daemon: a selected-Home runtime record reports `home_runtime_unhealthy` with the "a healthy daemon was not confirmed" wording rather than claiming the endpoint served the Home, and a timed-out default-Home live record returns the existing not-confirmed result without any further probe.

Discovery remains fail-closed and bounded in every other case. It never bypasses health, authentication or Home ownership, never rewrites the requested endpoint, and never starts another daemon, Home or runtime. An explicit `probeTimeout` still overrides every probe deadline (even when greater than 2 s), forces targeted probes to exactly one request with no retry, and suppresses the busy diagnostic; `doctor`'s `500 ms`, reconnect, and the forced-standalone ownership pre-check keep single-probe semantics.

Reaching the in-process standalone path without `--standalone` means no healthy daemon could be confirmed for that Home. When another runtime owns that Home, the run stops with exit code `78` and reports that a healthy daemon was not confirmed for the Home (`Could not confirm a healthy Sanad daemon`), rather than blaming a `--standalone` flag the caller never passed. `--standalone` stays an explicit guarded choice: a forced standalone run refuses a Home whose daemon is healthy, and the exclusive ownership lease remains the authoritative backstop. The forced-standalone ownership pre-check applies the same targeted and speculative bounds through one run-scoped discovery with single-probe semantics (no startup-attach retry), so an explicitly targeted endpoint gets one 2 s attempt and a healthy but busy daemon is never mistaken for an absent one on that path.

---

## 4. Versioned Structured Artifact Contract

When `--out-dir <dir>` is supplied, artifacts are managed by `RunArtifactCoordinator` via an internal FIFO write queue. Terminal states (`completed`, `failed`, `timeout`, `interrupted`, `cancelled`) lock the coordinator so that late asynchronous events never overwrite final results.

### 4.1. `result.json` Schema (v1.0.0)

A result records the effective target only: `workspace_id` for workspace mode or `execution_root` for temporary mode, never both. `provider` is the adapter label and `provider_instance_id` is the dispatched provider instance; the instance id is additive and omitted when unknown, never written as an empty or null field.

Published from a complete temporary file (`result.json.tmp`) through serialized replacement; readers never observe partial JSON, although replacement may briefly remove the target on platforms that cannot rename over it:

```json
{
  "$schema": "https://sanad.dev/schemas/run-result-v1.json",
  "version": "1.0.0",
  "session_id": "8fa27f42-498c-4573-8d07-285698b671a9",
  "workspace_id": "ws-prod-123",
  "status": "completed",
  "exit_code": 0,
  "error": null,
  "provider": "<provider>",
  "provider_instance_id": "<provider-instance-id>",
  "model": "<model>",
  "started_at": "2026-09-22T04:00:00.000Z",
  "ended_at": "2026-09-22T04:02:15.120Z",
  "duration_ms": 135120,
  "text": "Task finished successfully.",
  "terminal_output": {
    "session_id": "8fa27f42-498c-4573-8d07-285698b671a9",
    "status": "completed",
    "exit_code": 0,
    "model": "<model>",
    "provider": "<provider>",
    "provider_instance_id": "<provider-instance-id>"
  }
}
```

### 4.2. `events.jsonl`
Appended newline-delimited event records matching status transitions:

```json
{"timestamp":"2026-09-22T04:00:00.000Z","type":"running","session_id":"8fa27f42-498c-4573-8d07-285698b671a9","data":{"workspace_id":"ws-prod-123"}}
{"timestamp":"2026-09-22T04:01:20.000Z","type":"needs_input","session_id":"8fa27f42-498c-4573-8d07-285698b671a9","data":{"kind":"needs_input","request_id":"req-1","questions":[{"question":"Confirm?"}]}}
{"timestamp":"2026-09-22T04:01:30.000Z","type":"resumed","session_id":"8fa27f42-498c-4573-8d07-285698b671a9","data":{"status":"running"}}
{"timestamp":"2026-09-22T04:02:15.120Z","type":"completed","session_id":"8fa27f42-498c-4573-8d07-285698b671a9","data":{"session_id":"8fa27f42-498c-4573-8d07-285698b671a9","status":"completed","exit_code":0}}
```

A restart adds up to three non-terminal lifecycle records between `running` and the terminal record, so a supervisor can tell an attached run that is crossing a restart from one that is hung:

| Type | Meaning |
|---|---|
| `reconnecting` | The gateway dropped mid-turn. `data.window_seconds` is the reconnect window that bounds the wait. |
| `reconnected` | A same-Home endpoint answered and the transport is live again. `data.attempts` and `data.elapsed_ms` bound the cost. |
| `re_attached` | The durable turn was reclaimed and is being followed. `data.state` is the snapshot state, `data.request_id` the followed turn, and `data.recovery_scheduled` whether the daemon owns automatic recovery. When the durable projection shows a scheduled retry, one `retrying (n/N) – <reason>` record follows it (§4.4.1). |
| `refused` | A dispatch was refused before sending anything. `data.reason` is the typed cause. |

**A parked turn is published before the exit.** When the daemon states it will not continue the turn on its own — a non-retryable reason, a spent retry budget, or a cancelled resume — the run appends **one** `blocked` record and only then exits `1` with its terminal `failed`/`cause: blocked` record:

```json
{"timestamp":"2026-11-09T05:26:26.412Z","type":"blocked","session_id":"8fa27f42-498c-4573-8d07-285698b671a9","data":{"status":"blocked","code":"network_error","cause":"network_error","message":"Automatic retry gave up after 2 attempts","session_id":"8fa27f42-498c-4573-8d07-285698b671a9","retry_after_ms":120000}}
```

The record uses the same vocabulary the run already publishes for `retrying`, `waiting`, and `resuming`, so an observer reads a parked turn from one event stream instead of inferring it from a worker exit: `data.code` is the daemon's reason, `data.cause` its classification, `data.message` the daemon's own wording, and `data.retry_after_ms` the wait it stated when the projection carried one. A `blocked` notice that still promises an automatic attempt never produces this record — it is progress (`retrying (n/N)`) — and the record changes neither the exit status nor the terminal result: the artifact still ends `failed` with `cause: blocked`. A run that re-attaches to an already-parked turn publishes the same record from the reclaimed projection, because the notice the previous socket received is never replayed.

### 4.3. Exit Codes & Scoped Cancellation

`sanad session stop <session_id>` is session-scoped and transport-confirmed: the daemon-backed CLI dispatches one `stop` immediately (naming the in-flight `run_id` when the session projection reports one), then keeps its Local Gateway connection open through ordered state reads and returns success only after the target is authoritatively idle. A matching `stopped` event is only a signal to re-read; it never counts as confirmation on its own, a stop event for another session cannot complete the command, and an unconfirmed active stop fails instead of reporting false success. The owning contract is [Sanad CLI Architecture § 9.3](../technical/sanad_cli_architecture.md).

- **`0`**: Successful turn completion (`status: "completed"`).
- **`1`**: Execution failure or prompt error (`status: "failed"`). Also returned at once when the daemon parks the turn with no scheduled retry (`cause: "blocked"`, no Stop sent; the parked work awaits Retry, Change Provider or `sanad session stop`) or refuses it with a typed `error_code` such as `turn_failed`. A retryable failure the daemon is still retrying is *not* this case: see §4.4.1.
- **`2`**: Validation error (invalid arguments or missing paths).
- **`3`**: Refused before dispatch because the target session's durable turn still owns it (`cause: "turn_in_flight"`). No `think` is sent and no turn is admitted; the refusal names the daemon's own `execution_snapshot.state`.
- **`78`**: Configuration/ownership error. Returned when a `--standalone` run cannot confirm the Home's daemon endpoint, when a forced standalone run meets a healthy daemon, when the state-root lock is already owned, and when a reconnect discovers an endpoint serving a different Sanad Home (`cause: "home_identity_mismatch"`).
- **`124`**: Execution timeout (`status: "timeout"`). Automatically sends `sanad session stop <session_id>`.
- **`130` / `143`**: Process interrupted via `SIGINT` or `SIGTERM` (`status: "interrupted"`). Automatically sends `sanad session stop <session_id>`.
- **`130`**: Execution cancelled externally via daemon stop (`status: "cancelled"`). Triggered by `sanad session stop <session_id>`.

Attached runs also report these reconnect reason codes in `--json` `error_code` and in the terminal event's `cause`:

| Cause | Exit | Meaning |
|---|---|---|
| `reconnect_window_expired` | `1` | The gateway dropped mid-turn and no healthy endpoint for the same Home answered within `--reconnect-timeout`. The turn may still be running headless in the daemon; re-dispatch after verifying daemon health. |
| `turn_lost` | `1` | Reconnection succeeded, but the durable snapshot shows another turn's `request_id` or an idle session with no recorded result. The brief is never re-sent. |
| `home_identity_mismatch` | `78` | The endpoint discovered after the drop belongs to a different Sanad Home. Fatal isolation error; do not retry against that endpoint. |
| `connection_lost` | `1` | The gateway dropped before a turn was dispatched, or the reconnect sequence itself could not complete. |

### 4.4. Following a Turn Across a Daemon Restart

An attached `sanad run` treats a mid-turn gateway drop as a restart, not a failure. It enters one bounded window per drop (`--reconnect-timeout`), re-discovers the selected Home's live endpoint, and only connects when the discovered daemon proves the same Home identity. It then reads the durable execution snapshot from `get_session_history` and compares `execution_snapshot.request_id` with the request id it dispatched, because restart recovery reclaims the same work item and request lineage.

| Snapshot state | Attached run behaviour |
|---|---|
| `running`, `resuming`, `waiting`, `retrying`, `queued`, `stopping` | Re-subscribe and keep following to the turn's own terminal outcome. |
| `blocked` | Exit `1` with `cause: blocked`, unchanged from Task 125 — unless the projection's runtime notice still carries retry budget (§4.4.1). |
| `idle` | Exit `0` when the last recorded assistant message is a result; otherwise exit `1` with `cause: turn_lost`. |
| no snapshot | Keep following without claiming the turn was lost. |

Re-dispatch onto a session whose durable turn is still in flight is refused with exit `3` (`turn_in_flight`) rather than attached: a non-interactive run cannot prove the caller still wants the in-flight turn's result, and silently attaching would drop the newly supplied brief. A queued or parked (blocked) turn does not own the session and is never refused.

### 4.4.1. Retrying vs Truly Stopped

A retryable failure is not a verdict. The daemon publishes it as `waiting` — with the attempt it just scheduled and the reason's budget (`retry_attempt`, `retry_budget`) — and resumes the same request on its own. Only a failure that is non-retryable, whose budget is spent, or whose resume was cancelled is `blocked`.

`blocked` therefore means one thing to an observer: nothing will continue this turn without an operator. `waiting`, `resuming`, and a `blocked` notice that still carries budget left mean the opposite, and both observers classify on that evidence rather than on the word `blocked` in a message (2026-10-23: a provider timeout with a scheduled attempt was published as `blocked`, so `sanad run` exited `1` and the delegate supervisor recorded `failed` while the daemon resumed the same turn seconds later).

| Daemon evidence | `sanad run` | Delegate supervisor |
|---|---|---|
| Notice `waiting`/`resuming`, or `retry_attempt < retry_budget` | Keep following; prints `retrying (n/N)` on stderr and records artifact `status: retrying` | Task stays live as `retrying` with `daemonRetry: {attempt, budget}` |
| A re-attached turn (`reconnected`/`re_attached`) whose durable projection carries a scheduled wait | Journals **one** `retrying (n/N) – <reason>` record — or bare `retrying` for a daemon that states a wait without counters — and still exits `0` when the retried attempt finishes | Task becomes `retrying` through the same timeline record an attached worker writes |
| Notice `blocked` with the budget spent, notice `fatal`, or a non-retryable reason | Exit `1` with `cause: blocked`, after one `blocked` record | Task `blocked` at that record — before the CLI exits — and terminal `failed` with the block cause |
| No notice, durable snapshot `waiting` (restored resume) | Keep following | Task stays live as `retrying` |
| Notice `blocked`, durable snapshot `idle`, no answer | — | Task `failed` (`turn_interrupted` or the block cause) |

The re-attached row is the durable half of §4.4.1: the notice that reached the socket which died is not replayed by the new transport, so the reclaimed turn reads it from the session projection and journals it once. The record is the one the live path already writes, so no new event type or field vocabulary is introduced, and a retry the daemon states but does not count is still reported (bare `retrying`) instead of staying silent.

`sanad session retry` still applies to `retrying` and `waiting`: a manual retry shortens a scheduled wait instead of starting a second turn. The supervisor's blocked-task auto-retry policy (§5.11) is unchanged — it keys off `blocked`, which now means exactly what it says.

---

## 5. Supervisor Integration (`delegate-task-supervisor`)

The `delegate-task-supervisor` skill natively supports `implementer: "sanad"` by driving the installed `sanad run` machine contract. For `implementer: "claude"`, it uses the installed Claude relay instead. When the machine owner's coordinator requests sandbox additions, launch inputs must be outside the writable worktree and granted paths at intake and launch; a later attempt archives the previous effective settings with its artifacts. These additions govern the relay's shell sandbox, not Claude's direct file tools.

### 5.1. Task Specification Shape
```json
{
  "tasks": [
    {
      "id": "task-01",
      "implementer": "sanad",
      "workspace": "<target-worktree-path>",
      "command": "sanad",
      "args": [
        "run",
        "--brief-file", "<path-to-brief-file>",
        "--workspace", "<logical-workspace-id>",
        "--thinking-mode", "medium",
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

For source development, `delegate-task-supervisor` spawns `fvm dart run <entry>/sanad_agent.dart run` from the declared `sourceRoot` (or task workspace when both coincide) with the task's brief, targeting, and `home` flags. A Sanad task may declare `"home": "<absolute-custom-sanad-home>"`; the supervisor validates the path (absolute, existing directory) and injects `--home` so a detached worker never falls back to a different default Home (observed standalone/exit 78). Declaring `--home` inside `args` is ambiguous and fails closed; `home` is valid only for Sanad tasks, and credentials never belong in it.

A task may also declare `"autoRetry": true|false` to opt into or out of the run's automatic retry policy (§5.11); omitting the field inherits the run default.

For temporary execution without logical continuity, use `--execution-root <target-worktree-path>` alone. For delegated work tied to an existing logical workspace, supply both `--workspace <logical-workspace-id>` and `--execution-root <target-worktree-path>`; the latter must match the supervisor task's filesystem `workspace` and remains the tool/context boundary.

### 5.2. Long-Lived Dynamic Run Lifecycle
1. **`start --spec <tasks.json> --run-dir <dir> [--max-concurrency <n>] [--queued-stall-ms <n>] [--progress-stall-sec <n>] [--verify-sec <n>] [--auto-retry] [--follow-poll-ms <n>] [--follow-poll-max-ms <n>] [--follow-deadline-ms <n>] [--follow-lost-polls <n>] [--close-when-idle]`:** Spawns a detached worker process that stays alive across multiple task settlement phases while the run remains open. Concurrency is never a hidden default: the handshake prints the effective `maxConcurrency`, `queuedStallMs`, `progressStallMs`, `autoRetry`, `follow`, `closeWhenIdle`, and `tasks` count, and omitting `--max-concurrency` means one slot per spec task (no artificial queueing). `--verify-sec` (default `15`) makes the launch observed rather than assumed (§5.6). `--auto-retry` enables the blocked-task recovery policy for the run (§5.11); `--auto-retry-grace-ms`, `--auto-retry-backoff-ms`, `--auto-retry-max-attempts`, `--launch-retry-backoff-ms`, and `--launch-retry-max-attempts` override its documented defaults for compressed-time diagnosis. The follow window and cadence are equally explicit: `--follow-poll-ms` (base cadence, default `30000`), `--follow-poll-max-ms` (idle-backoff ceiling, default `120000`), `--follow-deadline-ms` (default `3600000`), `--follow-lost-polls` (default `3`), `--follow-unreadable-grace-ms` (default `300000`), and `--follow-probe-timeout-ms` (default `20000`) bound how a Sanad turn whose worker exited is observed (§5.12). The handshake reports the effective `follow` policy including `maxPollMs`.
2. **`add --run <dir> --spec <tasks.json>`:** Registers additional tasks in `held` state without immediate execution, and reports each added task as `held` with the live active/max counts. The delta is validated against the tasks already in the run and against the earlier tasks of the same batch: a spec derived from another task's spec must reset its workspace, execution root, out-dir, brief and result paths (the brief path is recorded with the task), and a task that keeps another task's path is refused.
3. **`enqueue --run <dir> (--task <id> | --tasks <id1,id2> | --spec <tasks.json>) [--verify-sec <n>]`:** Transitions held tasks to `queued` or appends and queues a new spec in one operation, launching available tasks up to `--max-concurrency`. Every enqueued task is reported individually as `started` or `queued at position N of M`, with the reason it is waiting and the active/max counts (text and `--json`), and the observation is re-verified like `start`.
4. **`cancel --run <dir> --task <id>`:** Cancels one task without closing the run. A `queued` or `held` task becomes `aborted` and never starts; an in-flight task is signalled and recorded as `cancelled` (see §5.4).
5. **`set-concurrency --run <dir> --max <n>`:** Changes the slot ceiling of a live run, reports `previous -> maxConcurrency`, and starts queued tasks when the ceiling rises.
6. **`close --run <dir> [--abort-queued]`:** Explicitly closes the run, disallowing further task registrations and draining in-flight/queued tasks before the supervisor process terminates. `--abort-queued` additionally aborts every `queued` task (held tasks are always aborted on close) so a run can finish without waiting for work that has not started.
7. **`continue --run <dir> --task <id> --brief-file <path> [--new-session] [--provider <instance-id>] [--model <model-id>] [--thinking-mode <mode>] [--verify-sec <n>]`:** Re-dispatches a task that already finished as a numbered new attempt of the same task id, in the same workspace, with a delta brief (§5.7).
8. **`steer --run <dir> --task <id> (--message <text> | --message-file <path>)`:** Sends a mid-turn message to a running task's live daemon session without stopping it (§5.8).
9. **`retry --run <dir> --task <id> [--provider <instance-id>] [--model <model-id>]`:** Resumes a `blocked` or `waiting` task by sending `sanad session retry` to its recorded session (§5.11).
10. **`watch --run <dir> [--run <dir> ...] --cursor <file> [--once] [--linger-sec <n>] [--timeout-sec <n>] [--all] [--json] [--summary-command <command>] [--size-cap <path>:<bytes> ...]`:** The multi-run coordinator interface with a durable cursor, per-event route, `route_changed`, `provider_wait`, and one compact summary line (§5.5).

### 5.3. Event-First Intervention & Timeline Observation
- The supervisor monitors child `events.jsonl` files event-first via directory watchers with race-closing rescans.
- Intervention events (`needs_input`, `needs_permission`) are immediately promoted into the supervisor's `manifest.json` and monotonic `events.jsonl` journal.
- Resumed turns (`resumed`) transition tasks back to `running`.
- When the worker process exits while the daemon still owns its turn, the task becomes `following` and the same journal events are produced from the durable session instead of from the stream (§5.12).
- Terminal child process exit is authoritative and locks the final state (`completed`, `failed`, `timeout`, `interrupted`, `cancelled`) — unless the durable session still owns the turn, in which case the turn's own outcome is authoritative (§5.12). An operator cancellation is the one exception: once `cancel` is recorded, the terminal state is `cancelled` even if the signalled child publishes `interrupted` or exits non-zero.
- A child exit is not a departure: every task is spawned in its own process group and the exit is only accepted after the group is verified empty (§5.13). A group that outlives its direct child journals an actionable `worker_group_alive`.
- `watch-once` wakes by default on `needs_input`, `needs_permission`, `blocked`, `waiting`, `retrying`, `resuming`, `provider_wait`, `queued_stall`, `progress_stall`, or terminal states (including `follow_lost`). Routine `running` and `following` transitions still require `--all`.
- **Quiet watch continuity:** a caller tool timeout on `watch-once` ends only the caller's wait; the worker and supervised tasks keep running. Re-enter from the cursor (`--since <last returned seq>`, or read `seq` from a bounded `status --json`) and keep using bounded status/inspect reads. Never schedule polling or stop the worker because a watcher call timed out.

### 5.4. Queue Visibility, Stall Detection, and Cancellation

**Queue order and reasons.** Entering `queued` stamps a FIFO sequence and a queue timestamp in `manifest.json`. `status` reports, for every queued task, its position, how long it has been waiting, and why: `awaiting_slot` when every slot is busy, `launch_backoff` while a scheduled launch-retry deadline (`launchRetryAt`) is still in the future, and `launch_pending` when a slot is free but the launch has not happened yet. The queue facts include `launchRetryAt` when a scheduled relaunch is pending. The same data is machine-readable under `queue` (run snapshot) and `tasks[<id>].queue` (per task) in `status --json`.

**Queued stall.** A task waiting for a busy concurrency slot is the queue working, not a defect: it is reported with its position, counts, and `awaiting_slot` reason and is never journaled as an actionable `queued_stall`, however long the wait lasts. A future `launchRetryAt` is likewise a scheduled backoff (`launch_backoff`) and never a stall; once that deadline is due, the ordinary stall threshold counts from the later of queue entry and the backoff deadline, so scheduled wait time does not become a stall. `queued_stall` is reserved for two real defects that `--queued-stall-ms` (default `120000`) makes visible: `launch_pending` (a slot is free but the task was not launched into it, including after a due relaunch deadline kept passing) and `slots_frozen` (every slot is held by a task whose process is already gone, so nothing will ever drain the queue). The worker journals exactly one notice per task per queue episode, carrying the queue age, position, active/max counts, and the reason; `watch` and `watch-once` wake on it, and `status` recomputes the same verdict on read (`QUEUED_STALL` in text, `stalled: true` in JSON) so a caller that never watched is not left blind. A stall notice never changes task state; entering `running` clears it.

**Cancellation path.** `cancel` records the request in the journal (`cancel_requested`) and signals the worker's **process group**, not the direct child: `SIGTERM` to the group, then `SIGKILL` to the group after `--cancel-force-kill-ms` (default `10000`) if it ignores the signal (§5.13). Naming only the direct child is what let a `fvm` wrapper die while the real `dartvm … sanad_agent.dart run` it had started survived as an orphan attached to the session. The task's daemon session is stopped explicitly by session id when one is already known (`sanad session stop <id>` built from the task's own invocation form, including its declared `--home`). Remote `sanad-client` tasks and non-Sanad implementers have no local daemon session, so only the signal path applies. The session id is captured from any timeline event that carries one, not just from launch, and from the terminal `result.json`, so the stop can target a turn that was already running before the cancel.

**Lowering concurrency never kills.** `set-concurrency` down to a lower ceiling applies to future fills only: running tasks are not signalled or aborted, `active` stays honest (it can exceed the new ceiling until tasks settle), and the queue drains from the new limit onward.

### 5.5. Multi-Run Watch with a Durable Cursor (W1, W7)

`watch` is the interface a coordinator uses for several runs at once. `watch-once` remains the single-run, single-event, read-only primitive; `watch` adds a persisted cursor and a per-event line stream.

- **Cursor:** `--cursor <file>` stores the last *handled* sequence per run (`{"version": "delegate-watch-cursor.v1", "runs": {"<run-dir>": {"seq": N}}}`). It is written atomically (temp file + rename) and **advanced only after the line it belongs to has been flushed**, so a watcher that dies mid-print replays that event instead of losing it.
- **Replay:** on start, every journal record after the cursor is evaluated. Anything that happened while no watcher ran is therefore reported, and anything already handled is never printed twice.
- **Modes:** `--once` prints the batch of new actionable events and exits (for an orchestrator that is re-invoked when the watcher exits); without `--once` the process streams exactly one line per actionable event. `--linger-sec <n>` (additive, default `0`) keeps a `--once` watcher consuming for `n` seconds after that first batch, so alerts that arrive later are printed without a re-invocation, and re-arms `--timeout-sec` per printed batch so the timeout keeps meaning "no new actionable event for n seconds". `--timeout-sec <n>` bounds a wait: exit code `4` with a stderr note when no new actionable event arrived, but a final forced cycle that printed an event is a normal success (exit 0, no timeout note) because the cursor already consumed it; never a partial line; `--all` also prints non-actionable records for debugging; `--json` emits one JSON object per line (`version: delegate-watch-event.v1`). `gatherSec` in the watch config (a JSON number from 0 to 3600, default `0`) waits before the cycle instead of printing a task event at once: the watch only looks at the journals (nothing read, held, or marked), waits until the first waiting actionable task event's time plus `gatherSec`, then runs the one ordinary cycle that prints everything that arrived as one batch (one `EVENTS` header, one `now:` line, one `after` run). The wait ends at once when a new line stands in an external source (every D49 level, and the cycle runs with `forceExternal` so the comment joins the same print), when a health alert is queued, or when a manifest look taken before the journal look finds no running, queued, or held task left (an unreadable manifest keeps waiting); `--timeout-sec` re-arms instead of cutting the wait short, `gatherSec` absent or `0` enters no wait, and a crash between the printed line and the cursor write replays the batch (at-least-once).
- **Route on every line:** the follower already reads `sanad session show <id> --json`, so it stores the session's `provider_instance_id`, `model`, `thinking_mode`, and `route_revision` on the task (no extra command per event). The route and its revision baseline are bound to the session id; `continue --new-session` clears the old route so a replacement session starts from its own baseline and never inherits the previous route or emits a false failover. Each task event line appends `route provider=… model=… thinking=… rev=…`, and JSON entries carry the same object as `route`. When `route_revision` rises within the same session, the follower journals an actionable `route_changed` record, printed as `route_changed  <old route> -> <new route>` with `fromRoute`/`toRoute` in JSON. **The settled result is checked too:** a route-kept attempt resends no flags, so when its result names a different provider instance id or model than the session held before it (the previous attempt's result, or the followed projection), settling journals the same `route_changed` shape with both ends plus `attempt` and `routeKept`, and the task's `status` Route line shows the change. The provider is compared by instance id only: the adapter label is display-only and never evidence of a switch.
- **One compact summary per event:** after each printed text event (and as `summary` on each `--json` entry), `watch` prints one short `summary` line built from cheap local reads only: seats `active/max` and `queued`; commits behind the locally known `origin/main` for the delegation CLI (`sanad --version` prints its build `Commit:`; the build SHA is cached while the behind count is recomputed against the local ref on each refresh), the running daemon resolved from the event task's Home and gateway endpoint (a live `dev/runtime-launcher-*.json` lease matching that runtime, with `?` when no matching runtime can be identified; no checkout-HEAD fallback), and the supervisor code; disk free from one `statfsSync` call (no subprocess; omitted when unavailable); and each configured `--size-cap <path>:<bytes>` as `ok` or `OVER`. An unavailable git comparison stays `?` instead of becoming `0`. `--summary-command <command>` runs one user-configured read-only command once per event batch and condenses its output: inventory-shaped text or JSON becomes `worktrees=… safe=… keep=… dirty=… orphans=… test-env=…`, and other text becomes its last line. No network and no per-session CLI call is made, and no running-test-process count is attempted.
- **Actionable** means: every terminal state (including `follow_lost`), `blocked`, `needs_input`/`needs_permission`, a real `queued_stall` (§5.4: `launch_pending` or `slots_frozen`, never a task waiting for a busy slot), a real `progress_stall` (§5.6), `worker_lost` (§5.6), `worker_group_alive` (§5.13), `supervisor_dead` (§5.6), `retry_exhausted` (§5.11), `route_changed` (Sanad failed the session over on its own), and `provider_wait` (§5.6: one event per daemon wait episode longer than three minutes, or whose stated deadline is further away). Routine `running`, `following`, `waiting`, `retrying`, and `resuming` transitions, tool progress, `progress_resumed`, `steer_sent`, `retry_sent`, `auto_retry`, `continue_requested`, `session_pinned`, and `launch_retry` are never wake-ups. A `retrying` transition is a daemon-scheduled attempt, so it needs no coordinator decision — only a long wait inside it wakes, once. The same set applies whether the task is attached to a worker or followed through its daemon session (§5.12). The vocabulary is shared with `watch-once` through `scripts/supervisor-events.mjs` so both readers cannot drift apart.
- **Rich completion line (W7):** a terminal event carries the result status, the `result.json` path, and — when present in that file — `branch`, `head_sha`, `pr_url`, and the first line of the final summary, plus the elapsed time. The coordinator triages a completion from the line itself. A followed verdict has no artifact path (its outcome comes from the durable session), so `result-file` is printed only when a path exists instead of `result-file undefined`.
- **Delivery is not storage.** The cursor makes the stream lossless but not timely: an alert journaled after a one-shot watcher exited waits for the next invocation. On 2026-11-09 (run13) three `blocked` transitions and four `follow_lost` records sat unread for ~17 minutes because the coordinator's watcher was `watch --once` and was re-run by hand. A coordinator that wants to be told runs `watch --once --linger-sec <n>` and keeps it alive, or supervises the watcher itself.
- **Idle/ended runs:** a run whose manifest is `completed`, `stale`, or closed with every task terminal ends the watch instead of blocking forever. An open run with no pending actionable events blocks until one arrives — use `--timeout-sec` for a bounded wait, or `close` the run.

### 5.6. Silence and Dead-Worker Detection (W2, W3)

**Progress silence.** A running task that publishes no progress for its threshold is silent, not busy. Progress is any observable write the task produces — a new timeline record, growth of its `events.jsonl`, its stdout or stderr stream, or a change to its `result.json` — and the silence is measured from the **latest** of them, never from `startedAt` once newer evidence exists. Reading one blessed event type is what made a headless `sanad run` turn (which publishes only lifecycle records and streams its whole case to stdout) look silent for its entire length and produced a false `progress_stall` at exactly the threshold for every long task in a live round (2026-11-08, run12). The threshold is a run default (`start --progress-stall-sec`, default `900`) that a spec may override per task (`"progressStallSec"`; `progressStallMs` is accepted for compressed-time diagnosis). The worker journals exactly one `progress_stall` notice per stall episode — carrying `silentForMs`, `thresholdMs`, `lastProgressAt`, and the task status — and clears it with a non-actionable `progress_resumed` notice when progress returns (carrying the silence it ended and the `resumedAt` signal), so a later stall is reported again and work that keeps going never re-fires. Leaving `running`/`resuming` clears the flag, so a settled task never carries a stale one. `status` recomputes the same condition on read (`PROGRESS_STALL` in text, `tasks[<id>].progress.stalled` in JSON), so a caller that never watched still sees a silent turn.

**A scheduled retry is the one silence a task cannot publish.** When the daemon states a wait, the silence clock is `max(latest signal, stated deadline)`: `daemonRetry.resumeAt` when the notice carried `resume_at`, else the notice's `retry_after_ms` measured from the state that published it. Nothing is called silent while the daemon is still inside a wait it announced (2026-11-09: a legitimate 30s rate-limit wait was reported as a `progress_stall`), and a deadline that has **passed** still stalls, because a promise the daemon did not keep is exactly what a coordinator must hear. It is one exported rule (`retryDeadlineMs`/`evaluateProgress` in `scripts/supervisor-stalls.mjs`) that `status`, the `inspect` view, and the worker journal all call, so a read-only surface can never disagree with the journal.

**A long provider wait wakes the coordinator once.** `retrying` and `waiting` stay silent progress, but a provider usage window can hold a task for hours. The monitor tick journals one actionable `provider_wait` notice per wait episode when the wait has lasted three minutes (`DEFAULT_PROVIDER_WAIT_NOTICE_MS`) or the daemon stated a structured deadline further away than that; only `resume_at`, `retry_after_ms`, and the retry counters are read, never provider prose, and the notice carries the task, provider/model from the recorded route or route flags, cause, waited time, and `resumeAt` when known. The episode starts on entering `retrying`/`waiting` and ends on leaving them: repeated attempts and a `retrying`↔`waiting` flip keep the same episode quiet, and a later separate wait reports again. A short automatic retry ends before the window and reports nothing. The notice never cancels, retries, or frees a slot, and `progress_stall` keeps its own rule. `watch` prints it as `provider_wait  <provider/model>` with the waited time and `resume <time>` when stated.

**Worker loss.** A task is never left `running` forever:

- While the supervisor is alive, a task whose process is gone, whose handle is lost, and whose `result.json` is not terminal transitions to `failed` with `cause: "worker_lost"` and a journaled `worker_lost` record. A task the supervisor is *following* is exempt: it has no worker by design, and its turn is owned by the daemon (§5.12).
- When the supervisor itself is gone, the run is marked `stale` and `status`/`watch` repair it — they are the only writers left. Each non-terminal, non-queued task with no terminal artifact becomes `failed`/`worker_lost` (the journaled record is what wakes a coordinator), while a task whose `result.json` *is* terminal is adopted with `cause: "result_recorded_after_exit"` instead, so a completion that landed after the supervisor died is never reported as a failure. A follow interrupted this way is reported as `failed`/`follow_abandoned`: the daemon turn may still be running, but nothing left can observe it. A repair also recomputes `active` and keeps the orphan pid (`orphanPid`) for the operator when the task process outlived its supervisor.
- A late terminal artifact for a task already repaired to `failed`/`worker_lost` upgrades the task on the next read and journals a `recovered` record. An artifact is only adopted when it belongs to *this* attempt: if its `started_at` is later than the task's `finishedAt`, it was produced by a later attempt that reused the same `--out-dir`, so the task keeps its own outcome and the other artifact is reported as `later-result` for triage instead.
- **Supervisor death.** When the manifest's `supervisorPid` is gone while any task is still non-terminal, the repair journals exactly one run-level `supervisor_dead` record (carrying the lost pid and the non-terminal task ids), which is actionable: nothing will ever advance those tasks again. `watch` prints it as `RUN supervisor_dead (...)`, and `watch-once` reports the same fact instead of blocking. It is deliberately distinct from `progress_stall`, which only says one task went quiet under a live supervisor. A run whose tasks all settled emits nothing, because no decision is left.

**Launch verification (W5).** `start`, `enqueue`, and `continue` wait up to `--verify-sec` (default `15`) and print the observed state of every submitted task: `running`, `queued` with its position and reason, or `failed to spawn` with the spawn diagnostic. A task that is merely `launch_pending` is not accepted as resolved — that state is exactly what produced a launch report that never ran — and neither is a `running` task with no pid, which is the one-tick state a spawn that is about to fail passes through. The command exits non-zero when a task failed to spawn (`cause: "spawn_failed"`).

**Launch retry (W11).** A spawn that exits `78` (`Could not confirm a healthy Sanad daemon`) within `60 s` of launch never reached a turn: it is a launch race, not a task failure. The worker journals `launch_retry` (attempt, exit code, elapsed time, backoff), records the attempt under `tasks[<id>].launchRetries`, returns the task to `queued` with `cause: "daemon_unavailable"` and a `launchRetryAt` deadline, and relaunches it after an exponential backoff (`15 s` base, capped at `60 s`: `15 s`/`30 s`/`60 s`) up to `3` times. Any other exit code, or a `78` produced after the window, keeps the normal failure path. A relaunch is the same attempt (`attempt` is unchanged); the run's `active` count stays honest while the task waits out its backoff. Only an accepted `continue` starts a fresh launch-retry budget for the new attempt (clearing `launchRetries` and `launchRetryAt` while preserving attempt history and the journal); a refused `continue` keeps the spent budget, and cancel/close clears any pending launch-retry timer and `launchRetryAt`.

**Idle runs (W8).** `status` reports a live run with no active or queued tasks as `idle` (text and `run.idle` in JSON), and `start --close-when-idle` closes the run automatically once every task is terminal and nothing is queued.

### 5.7. Continuing a Finished Task (W6)

`continue --run <dir> --task <id> --brief-file <path> [--new-session] [--provider <instance-id>] [--model <model-id>] [--thinking-mode <mode>]` re-dispatches a task that already finished, in the same workspace, as a numbered new attempt of the same task id:

- The delta brief replaces the task's declared brief input (`--brief-file`, `-b`, or `--prompt-file`, including the `--flag=value` form). A task without a brief argument is refused rather than guessed at.
- The previous attempt's artifacts (`result.json`, `events.jsonl`, stdout/stderr) are archived under `<run>/attempts/<task>/attempt-<n>/`, and `tasks[<id>].attempts` keeps every attempt's status, exit code, cause, session id, and result digest. `attempt` increments.
- **One session per task:** the re-dispatch is refused while the task's worker process is still alive, while the supervisor still holds a child handle, or while a daemon-session stop for that task is still in flight. The refusal is checked both client-side (fail fast, before the control request) and authoritatively in the worker. If a reused pid blocks a finished task (card 280's known limitation), verify the old worker and its session are stopped, then enqueue the work under a fresh task id; never kill the reported pid to clear the refusal. Durable group identity and race-safe signalling remain follow-up work.
- `--new-session` drops `--session`/`-s`/`--continue` pins so the new attempt starts a fresh daemon session. Without a pin, every attempt starts a new one: a local `sanad run` because it generates its session id, and a relayed `sanad-client` task because the pin it was required to declare was just removed.
- **A pinned session keeps its route.** A plain `continue` on a task that pins an existing session strips `--provider`, `--model`, and `--thinking-mode` (space and `=` forms) from the re-dispatched arguments, so the daemon keeps the provider/model/thinking route the session currently holds instead of silently switching back to the original provider and dropping its prompt cache after failover. Explicit `--provider`, `--model`, and `--thinking-mode` on `continue` replace those flags for that attempt, and `--new-session` keeps the task's stored route because a fresh conversation needs it. The task's stored arguments retain the route for a later `--new-session`, while `effectiveArgs` carries the stripped route actually spawned. The journal (`continue_requested`) and the manifest task state record the route flags sent (`routeFlags`) or `routeKept: true` (`none — session route kept`), and `status` prints the same verdict. When the attempt settles, its `result.json` route (`provider_instance_id`/`model`) is compared with the route the session held before it; a difference is journaled as `route_changed` with `fromRoute`, `toRoute`, `attempt`, and `routeKept` instead of being trusted silently.
- **The session an attempt opened is pinned back.** When an attempt started without a session pin, the id the run reports — from any lifecycle event or from the terminal `result.json` — is written into the task's own `args`/`effectiveArgs` as `--session <id>` and the tasks file is persisted, so a later plain `continue` resumes that conversation instead of opening yet another session. The pin is recorded once (`session_pinned` in the journal, `pinnedSessionId` in the manifest), `status` and `inspect` show it, and a task that already pins a session is never rewritten. An attempt that never reports a session id pins nothing. This rule lives in one owner (`recordTaskSession`) and applies to Sanad tasks, whose invocation contract the supervisor validates; another implementer's relay arguments stay opaque.
- The re-dispatch is verified like a launch (§5.6), and the journal records `continue_requested` with the attempt number, brief path, brief digest, and the route outcome (§5.7).

### 5.8. Steering a Running Task (W6b)

`steer --run <dir> --task <id> (--message <text> | --message-file <path>)` delivers a mid-turn message to a task that is already running, without cancelling or re-dispatching it:

- The supervisor resolves the task's recorded session id and refuses with a clear error when none is known yet (the id is captured from any relayed lifecycle event, so it may not exist in the first moments of a turn).
- The CLI invocation is built by one helper (`sessionSteerInvocation`) that mirrors the task's own invocation form and pins: `sanad session steer --session <id> --message-file <path> --json`, the same `--home` the task spawned with, the same `--gateway-url` when the spec pinned one, or `sanad-client -d <device> session steer …` for a relayed task. Steering a non-Sanad implementer is refused.
- The message body is transient: the journal records `steer_sent` with the supervisor's control-request id, the CLI's request id when it reports one, the message's `sha256` and length, the session id, and the command result — never the text. A temporary message file is written inside the run and removed afterwards.
- `steer_sent` is not actionable: a coordinator is not woken by its own instruction. The command refuses a task that is not `running`; a finished task is the `continue` path (§5.7).
- Steering depends on the `sanad session steer` CLI contract (added by the B5 work) and the `sanad-client` device relay for remote tasks. The supervisor binds to that contract in one place, so a change there is a one-line fix.

### 5.9. Reading Status Across Runs (W4)

`status` accepts several `--run` flags and a `--brief` mode:

- `status --run <dir> [--run <dir> ...]` reads each run in one call; `--json` keeps the single-run manifest shape for one run and returns `{version: "delegate-status.v1", runs: [...]}` for several.
- `status --brief` prints one line per task: id, status, elapsed, progress age, queue position/reason, attempt number, retry facts (`retries <used>/<max>`, `next-retry <iso>`, `RETRY_EXHAUSTED`, `launch-retries <n>`), follow facts (`followed since <iso>`, `polls <n>`, `follow-deadline <iso>`, `next-poll <iso>`, `poll-ms <n>`, `poll-max-ms <n>`, `idle-polls <n>`, `result-source <origin>`), and — when terminal — the result status plus PR URL, head SHA, branch, and the first summary line. A foreign artifact is printed as `later-result <status>` instead of as the task's result. `status --brief --json` returns the same facts as `delegate-status-brief.v1`, with a `retry` object and a `follow` object per task.
- The verbose output remains the default, so existing callers are unaffected.
- `status` is read-only for a live run and repairs a run whose supervisor is gone (§5.6): that repair is the only write it performs, and it is journaled like any worker transition.

### 5.10. Supervisor Tooling Notes

- `scripts/supervisor-events.mjs` owns the shared journal vocabulary (terminal states, actionable notices, the `watch-once` wake set). `scripts/supervisor-stalls.mjs` owns the stall policy: what counts as progress (the artifact signatures), the silence verdict, and the queue verdict — `awaiting_slot` versus `launch_backoff` versus `launch_pending` versus `slots_frozen`, with the launch-backoff threshold measured from the later of queue entry and `launchRetryAt`. Both the worker and the read-only `status` import it, so the journal and the read surface cannot disagree. `scripts/supervisor-retry.mjs` owns the retry policy. `scripts/supervisor-follow.mjs` owns the follow policy: the snapshot interpretation, the deadline, the lost-session rule, and the durable-outcome decision. All readers import them; no script keeps a private copy.
- `scripts/supervisor.mjs` is the CLI entrypoint only: flag parsing, `HELP`, `main`, `start`, and the composition root for `__worker`. Each command family has one owner, and the command surface, flags, output, and exit codes are unchanged: `scripts/supervisor-spec.mjs` validates a spec, `scripts/supervisor-control.mjs` owns the control requests plus `add`/`enqueue`/`continue`/`steer`/`retry`/`cancel`/`set-concurrency`/`close`, `scripts/supervisor-views.mjs` owns `status`/`inspect`/`timeline`/`logs`/`view` and the queue and progress formatting they quote, `scripts/supervisor-watch.mjs` owns `watch` with its cursor, event enrichment, and `reconcileRun`, `scripts/supervisor-registry.mjs` owns workspace identity and the workspace registry, and `scripts/supervisor-windows.mjs` owns the Windows broker and handshake. `scripts/supervisor-core.mjs` holds the primitives they all share: fail-fast errors and option helpers, run paths and the run manifest, `publicTask`, atomic JSON, the bounded wait-rescan interval used by control waits and follow streams, and the `result.json` digest. `status` and `watch` repair a run through the same `reconcileRun` owner.
- The executing worker (`__worker`) is decomposed under `scripts/supervisor-worker/` around a single shared context object (`createWorkerContext`) and a collision-checked composition root: `context.mjs` (run configuration, counters, collections, and the four journal writers `persist`/`persistTasks`/`transition`/`notice`), `child-process.mjs` (spawning, environment composition, process-group signalling, survival probes), `reconcile.mjs` (progress-signal sampling, queue and progress stalls, lost-worker detection), `scheduler.mjs` (monitor loop, completion detection, request inbox watcher and rescan, signal handling, and `runWorker`), `launcher.mjs` (concurrency limits, launch retry backoff, child exit handling and task launches), `timeline.mjs` (timeline and stream observation, session ID capture), `follower.mjs` (turn following, snapshot polling, settlement), `session.mjs` (auxiliary commands `show`/`stop`/`steer`/`retry`), and `requests.mjs` (control request processing and auto-retry evaluation). Module dependencies stay strictly acyclic and no module imports `supervisor.mjs`.
- `watch-once.mjs` stays the single-run primitive. A run already marked `stale` is reported by `watch-once` instead of blocking, exactly like a run whose supervisor just died; with non-terminal work it reports `supervisor_dead`.
- Compressed-time switches (`--queued-stall-ms`, `--progress-stall-ms`, `--verify-ms`, `--auto-retry-grace-ms`, `--auto-retry-backoff-ms`, `--launch-retry-backoff-ms`, plus fractional `--*-sec` values) exist so the same code paths can be exercised in milliseconds by tests; production callers use the documented second-based flags and defaults.
- **Never kill supervisor processes by pattern or name.** `pkill -f supervisor.mjs`, `killall node`, and `taskkill /IM node.exe` match every run on the machine, including a coordinator's live supervisors; doing exactly that during the 2026-10-22 live round froze four runs' bookkeeping for about an hour. To stop a run, use the owned control path: `close --run <dir> [--wait]`, or `cancel --run <dir> --task <id>`. To stop a worker whose supervisor is already gone, address it by the pid recorded in that run's `manifest.json`/`task.pid` after confirming the command line names that run directory.
- Tests may only signal a process they spawned: `test/process_guard.mjs` keeps a pid registry, refuses any pid it did not spawn, refuses a pid whose command line no longer names its fixture (pid reuse), and refuses pattern kills outright. Its `sweepOrphanedFixtures()` repairs a fixture whose test process died, proving ownership from the command line and the manifest instead of from a process name. A failing test can therefore not leak a worker or reach someone else's.
- **Deterministic exit-78 wait (#585).** `test/journal_wait.mjs` owns the shared durable journal wait used by the exit-78 relaunch test. It registers the `runDir` watcher before its initial scan, coalesces rescans, parses only complete newline-terminated JSONL records, pins matches to the task id and a `seq` watermark, performs a final rescan, and resolves an event only after `manifest.seq >= matched.seq` (or for explicit journal-only assertions). It fails immediately on an unexpected terminal result, cleans up its watcher and timers on every path, and on timeout reports the observed task state with a bounded journal tail; callers provide a failure deadline at least three times the bounded fixture budget and register fixture teardown before waiting. The migrated exit-78 test uses short relaunch delays; its determinism was verified with repeated loaded runs and a manual delay mutant that held the completed manifest commit behind a fixture barrier.

### 5.11. Retrying Blocked Work (B4 round 2)

A worker the daemon leaves `blocked` cannot resume itself: the daemon spends its own automatic retry budget before it publishes `blocked`, and a headless `sanad run` has no Client to press Retry. The supervisor closes that gap in two ways.

**Manual retry.** `retry --run <dir> --task <id> [--provider <instance-id>] [--model <model-id>] [--json]` resolves the task's recorded session id and sends `sanad session retry <session-id> [--provider <id>] [--model <id>] --json` through the same helper that builds `session stop` and `session steer`, so it reaches the same binary, source entry, `--home`, and `--gateway-url` the task spawned with (and `sanad-client -d <device> session retry …` for a relayed task). The command:

- refuses a task that is not `blocked`, `waiting`, or `retrying` (`retry` resumes a turn; it never starts one — a finished task is the `continue` path, §5.7), and refuses when no session id is known yet. `retrying` is retryable on purpose: the daemon is waiting on its own resume timer, and a manual retry shortens that wait instead of starting a second turn. A route change (`--provider`/`--model`) is refused while the task is `retrying`, because it cancels the daemon's scheduled recovery and fails the turn; the caller waits for the recovery to end and then continues the finished task with the fallback route and a one-word brief;
- reports the daemon's own verdict from the CLI exit code: `0` `retrying`, `1` `transport_error`, `3` `not_blocked` (nothing was sent), `4` `rejected`, `5` `unacknowledged`, `8` `state_unreadable`;
- journals `retry_sent` with the session id, attempt number, provider/model, result, exit code, and the CLI's own request id when it printed one. `retry_sent` is never actionable: a coordinator is not woken by its own instruction.

The worker repeats the `blocked`/`waiting` check authoritatively, so a raw control request cannot retry a healthy turn either.

`blocked` here means the daemon is not retrying: it is non-retryable, its budget is spent, or its resume was cancelled. A retryable failure the daemon is still retrying never reaches this policy — it is `retrying` (§4.4.1, §5.12).

**Automatic policy.** `--auto-retry` (or `"autoRetry": true` at spec level; a task may opt out with `"autoRetry": false`) retries a blocked task without a coordinator:

| Rule | Value |
|---|---|
| Transient causes | `provider_timeout`, `network_error`, `rate_limit` (plus the runtime spellings `networkError`, `rateLimit`, `upstream_rate_limit`, `overloaded`) |
| Grace before the first retry | `180000 ms` (`--auto-retry-grace-ms`) |
| Backoff between attempts | `30000 ms` doubling per attempt, capped at `300000 ms` (`--auto-retry-backoff-ms`) |
| Attempts per block | `3` (`--auto-retry-max-attempts`) |
| Never retried | `auth_error`, `provider_quota`, `needs_input`, `needs_permission`, and any unknown cause |

- A rate-limit notice that carries `retry_after` is not retried before that deadline; the grace period is the larger of the two.
- Each block is its own episode (`retryEpisode`), so a retry that recovers the turn restores the full budget for the next block; attempts are counted per episode in `retryAttempts`.
- Every send journals `auto_retry` (attempt, max, cause, backoff, provider/model, result, exit code, CLI request id) — never actionable — and `status --brief` shows `retries <used>/<max>`, `next-retry <iso>` while a backoff is pending.
- When the budget is spent and the task is still blocked, the worker journals one **actionable** `retry_exhausted` with the attempts, the cause, and the last result, and stops: the next decision (switch provider, `continue` with a delta brief, or `cancel`) belongs to a coordinator.

### 5.12. Following a Daemon-Owned Turn After Its Worker Exits (B16)

A `sanad run` process is only the transport for one daemon turn: the daemon owns the turn, persists it, and can finish it after the transport is gone. On 2026-10-23 a worker exited `1` on a transient block, the supervisor journaled `failed` and stopped looking, and the same turn then called `system_ask_user` inside the daemon. The question sat in `needs_input` and nobody was told until the operator noticed it in the Client. A daemon restart produces the same shape: the worker dies with "Gateway connection lost before turn completed" while the daemon reclaims the turn.

The supervisor therefore follows the durable session instead of trusting the worker's exit.

**1. Enter the follow state.** After a local `sanad` worker exits with a non-zero terminal outcome (`failed`, `timeout`, `incomplete`, or `interrupted` — a transport ended by a signal writes its own `interrupted` artifact while the daemon still holds the turn and its pending question), is not cancelled, wrote no launch failure, and has a recorded session id, the supervisor probes `sanad session show <session-id> --json` once, immediately. That CLI default now queries the bounded `get_session_status` projection (zero full-history reads; an older daemon falls back once per process to `get_session_history`), while `--include-messages` remains the explicit history path. One probe budgets CLI startup, status detection, and history fallback together under the 20s probe timeout: a responsive current daemon still gets status after slow startup, while a slow history reply from an old daemon retains its remaining allowance and a spent budget times out rather than forcing history. The task is not settled and not journaled yet:

- A readable answer that shows a live turn — a `running`, `resuming`, `retrying`, `blocked`, or `waiting` execution snapshot, or a pending `needs_input`/`needs_permission` request — promotes the task to `following` with a journaled record whose `reason` is `worker_exited_turn_in_flight` and whose `workerExit` carries the exit code, signal, status, and cause. The run's concurrency slot is released at exit, so a queued task starts while the turn is still followed. When the exit left members of the process group alive, the reason is `worker_exited_group_alive` instead: the transport exited, part of its tree did not (§5.13).
- A readable answer that shows no in-flight turn leaves the worker's own verdict in place, unchanged from earlier behaviour, and records `follow.reason: turn_not_in_flight`.
- An unreadable answer is retried up to `--follow-lost-polls` times; when it never succeeds the worker's verdict stands with `follow.reason: session_unreadable`. A follow is never claimed for a session that could not be observed. This first probe is the only place where the poll floor alone decides: once a follow is confirmed, an unreadable read is classified first (`Restart tolerance` below).

The worker's `result.json` is archived to `<run>/follow/<task>/attempt-<n>/result.json` when the follow starts and its digest is kept as `preFollowResult`. It can hold an early verdict the daemon later contradicted, so it is evidence, never this task's outcome.

**2. Poll the durable session.** `--follow-poll-ms` (default `30000`) sets the base cadence, `--follow-poll-max-ms` (default `120000`) caps the idle backoff, and `--follow-probe-timeout-ms` (default `20000`) bounds one probe, so a hung CLI can never stack probes. The follower uses a one-shot timer chain: after each probe it schedules exactly one next timer, doubling the interval (`30s → 60s → 120s`) after each unchanged idle live snapshot until the cap. Any snapshot activity change, state transition, or retry resets the cadence to the base interval, and an unreadable probe also returns to base cadence so daemon recovery is observed promptly. Each readable snapshot is mapped to the same journal transitions an attached worker produces, and identical states are not re-journaled:

| Durable snapshot | Journal transition |
|---|---|
| pending request, `status: needs_input` | `needs_input` with `request_id`, `tool_name`, and `questions` |
| pending request, `status: needs_permission` | `needs_permission` with the same whitelisted fields |
| runtime notice `waiting`/`resuming`, snapshot `waiting`, or a `blocked` notice with `retry_attempt < retry_budget` | `retrying` with `daemonRetry: {attempt, budget, resumeAt}`, the notice reason (recorded as `daemonRetryReason`, and used as the task `cause` when the worker's own artifact named none), and `retryAfterMs` — live progress; a wait longer than the provider-wait window journals one `provider_wait` (§5.6), while short attempts never wake (classification owned by `docs/technical/sanad_cli_architecture.md` "Recovery state"). `resumeAt` is the deadline the daemon stated, and it is what §5.6 measures silence from |
| `execution_snapshot.state: blocked` with no scheduled retry | `blocked` with its `cause` (and `retry_after_ms` when the notice carries one) |
| `execution_snapshot.state: resuming` | `resuming` |
| `execution_snapshot.state: running` | stays `following` (a live turn with no worker); the poll refreshes `lastProgressAt` |
| `execution_snapshot.state: stopping` | terminal, §3 below |
| `execution_snapshot.state: idle`, no pending request | the turn ended, §3 below — a notice it left behind is never read as `retrying` |

The retry classification reads the daemon's own projection, which is why `session show --json` publishes `execution_state`, `runtime_notice`, and the derived `retry` facts ([Sanad CLI Architecture § 9.4](../technical/sanad_cli_architecture.md)). A `retrying` transition is journaled once per attempt: a repeated poll of the same attempt only refreshes `lastProgressAt`.

Only the documented intervention fields are forwarded: a `tool_input`, an answer, a token, or a header is never journaled, exactly as on the attached path. The task status is the durable state, so `following` (never `running`) is what a live followed turn reports — no reader can mistake it for a worker that exists.

**3. End in the turn's real outcome.**

| Condition | Terminal status | `resultSource` |
|---|---|---|
| A terminal `result.json` written during the follow | that status | `worker_artifact` |
| The session is `stopping` | `failed`, `cause: stopped` | `daemon_session` |
| The turn ends while the last observed state was `blocked` | `failed`, `cause` = the block cause | `daemon_session` |
| The turn ends while `blocked` by a provider request rejection **and** the durable messages prove a final assistant reply | `completed`, with structured `warning` `{kind: 'provider_request_rejection', reason, status?}` | `daemon_session` |
| The turn ends after being observed live, resuming, retrying, waiting, or awaiting an answer **and** the durable messages prove a final assistant reply | `completed` | `daemon_session` |
| The turn ends after being observed live with no final assistant reply | `failed`, `cause: turn_interrupted` (or the daemon's own cause) | `daemon_session` |
| `--follow-deadline-ms` (default the task's own `--timeout`, else `3600000`) expires while the turn is still in flight | `timeout`, `cause: follow_deadline` | `daemon_session` |
| `--follow-lost-polls` (default `3`) unreadable reads **and** the `--follow-unreadable-grace-ms` window (default `300000`) after the follow was confirmed | `follow_lost`, `cause: session_unreadable`; or `session_not_found` as soon as the CLI says the id is unknown | `daemon_session` |

**`completed` needs evidence, because `idle` is not a verdict.** `sanad session show <id> --json` carries no terminal turn record: `execution_snapshot` holds `state`, `revision`, `updated_at`, and `turn_started_at` only, and no field of the projection states a per-turn outcome. The durable evidence that does exist is the message accounting in `summary`, which the CLI derives from the persisted messages: `final_answers` counts the assistant's finished replies and `user_messages` counts the turns the caller sent. A turn that finished normally leaves a final answer behind; a turn that was stopped, cancelled, or lost mid-flight leaves its user message plus whatever tool activity it produced and no answer. The rule is therefore the message-based one: the outcome is `completed` when a final answer appeared inside the follow window (a steered turn also adds a user message, so the counts must be compared against the baseline taken when the follow started), or when the session holds at least one final answer for every user turn it received. Otherwise the task ends `failed` with `cause: turn_interrupted`, a `note` saying the durable session stopped publishing without a final reply, and an `error` naming the counts, so the event is actionable for a watcher. The verdict is recorded under `tasks[<id>].follow.evidence` (`reason`, `finalAnswers`, `userMessages`, `baselineFinalAnswers`).

**A blocked provider request rejection with a durable reply ends `completed` with a warning.** The runtime notice's snake_case `reason` is the adapter's 4xx-class provider rejection taxonomy (`auth`, `billing`, `rate_limit`, `upstream_rate_limit`, `context_overflow`, `payload_too_large`, `invalid_request`, `model_not_found`, `content_policy_blocked`). `interpretSessionSnapshot` exposes the notice `reason`/`status`, the follower retains them as `follow.lastNoticeReason`/`follow.lastNoticeStatus`, and `followOutcome` upgrades a turn whose last observed state was `blocked` to `completed` only when that reason is in the closed set and `finalReplyEvidence` proves a final assistant reply. The outcome records `warning: {kind: 'provider_request_rejection', reason, status?}` on the task, under `tasks[<id>].follow.warning`, and in the result digest, and its `note` names the warning. Only the structured reason and status are stored — the provider `message`/body is never copied. A blocked rejection without a final reply, or any non-rejection reason (`model_unavailable`, `overloaded`, `timeout`, `network_error`, `unknown`, …), still ends `failed` with the block cause.

On 2026-10-23 the daemon session went `idle` at `04:28:27.96Z` holding `user`, thinking, the `system_ask_user` tool call and its result, and **0 replies** — the transport had been killed. The supervisor still settled `completed`; that is the defect this rule removes.

`follow_lost` is terminal and actionable: the turn may still be running on the daemon, so a coordinator decides instead of waiting for a wake-up that cannot arrive. Every terminal record names its `resultSource` and carries a `note` explaining where the outcome came from, and the attempt entry (`tasks[<id>].attempts`) records the same origin. A worker verdict kept because the session was never observable records `resultSource: worker_artifact` with the archived artifact path. The result a followed task publishes is its own verdict (`tasks[<id>].result.status` equals the settled status, `source: daemon_session`): a worker artifact that lands on the same path afterwards is reported as `later-result` for triage and never printed next to the daemon verdict.

**Restart tolerance: an unreachable daemon is not a lost session.** A failed probe is classified before it is allowed to end a confirmed follow, because the CLI already states which case it is:

- `error_code: session_not_found` in the `session show <id> --json` payload is **definitive**: the id is not on this daemon any more (deleted, or a different Home). Waiting cannot change that, so the task ends `follow_lost` with `cause: session_not_found` as soon as `--follow-lost-polls` reads agree.
- Every other failure — an unreachable gateway, a probe timeout, an unknown fault, a thrown spawn — is **transient**. The follower journals one non-actionable `follow_unreadable` record per outage (carrying `failures`, `graceMs`, and `toleratedUntil`), keeps the task `following`, and resumes the **same** session with no re-follow command, no new attempt, and no lost conversation. Only when `--follow-unreadable-grace-ms` has also elapsed does the task end `follow_lost` with `cause: session_unreadable`, and its `error` carries the failure count, the elapsed wait, the window, and the CLI's own stderr instead of `session show exited 1`.

The rule is one pure function (`followReadFailure` in `scripts/supervisor-follow.mjs`) shared by the follower and the test suite. It exists because on 2026-11-09 (run13) a deliberate restart of the primary daemon outlived three 30-second polls, and the supervisor turned four live sessions into terminal `follow_lost` tasks — three of them `resuming` minutes later, one of which then finished its turn. The window is measured from the **first** failure of an outage, so a flapping daemon earns one window per outage rather than one per poll, and a successful read clears it (`follow.firstFailureAt`, `follow.degradedAt`, and `follow.unreadableForMs` are null while healthy). A published `follow_lost` is still terminal: re-attaching to it is a coordinator decision, not something the poll does silently.

The follow never invents a turn the daemon has already dropped. A transport that dies before the turn reaches a suspendable state (a question, a permission request, a block) takes its turn with it; the probe then sees no in-flight turn and the task keeps the worker's own verdict with `follow.reason: turn_not_in_flight`. A turn that reached a pending request or a block survives its transport, and that is the case this window exists for.

**4. Recovery keeps working.** A followed task is a normal task for every other policy: a transient `blocked` cause spends the same auto-retry budget with the same grace and backoff (§5.11), because the policy keys off the mirrored `blocked` state and the retry is sent to the recorded session. `retrying` and `following` are non-actionable live progress; `resuming` is live progress too; `needs_input`, `needs_permission`, `blocked`, `retry_exhausted`, `failed`, `follow_lost`, and `supervisor_dead` wake a watcher whether the task is attached or followed. `cancel` on a followed task stops the daemon session and settles it `cancelled` without waiting for a process that no longer exists; `continue` still needs a terminal task, so it applies after the follow ends. A supervisor that dies mid-follow is repaired on the next read as `failed`/`follow_abandoned`.

**5. Reading it.** `status` reports `following the daemon turn` or `follow lost` in the session footer, an observation source of `daemon session (followed, last poll <iso>)`, a dedicated **FOLLOW** section, and follow facts on `status --brief` (`followed since`, `polls`, `follow-deadline`, `next-poll`, `poll-ms`, `poll-max-ms`, `idle-polls`, `result-source`) plus a `follow` object in `--json` (`active`, `reason`, `since`, `deadlineAt`, `pollMs`, `maxPollMs`, `idlePolls`, `nextPollAt`, `nextPollMs`, `polls`, `lastPollAt`, `lastSnapshot`, `resultSource`, `note`, `evidence`). `tasks[<id>].follow` in the manifest carries the same facts, including `idlePolls`, `nextPollAt`, `nextPollMs`, `maxPollMs`, `activityFingerprint`, `turnBaseline`, `preFollowResult`, the archived path, and `workerExit` (with `groupAlive` and `groupSurvivors` when the tree outlived the transport).

**Answering a followed intervention.** The journal event carries the session and request ids; the operator answers with the task's own Home:

```bash
sanad session answer <session-id> -r <request-id> --answer "<answer>" --home <task-Home>
sanad session permission <session-id> -r <request-id> --allow --home <task-Home>
```

The supervisor never answers on an operator's behalf and never journals the answer. The follow poll then reports the resumed turn and its outcome.

### 5.13. Process Groups: An Exit Is Not a Departure (B16)

A delegated worker is not one process. The spec command is often a wrapper — `fvm dart run agent/bin/sanad_agent.dart run …`, `npm …`, a `.cmd` shim — and the process that actually talks to the daemon is its child. On 2026-10-23 the supervisor recorded pid `68491` (the `fvm` wrapper); `kill 68491` ended the wrapper while the real `dartvm … sanad_agent.dart run` (pid `68493`) survived, re-parented to pid 1 and still attached to the session. The supervisor believed the worker had exited and moved to `following` while a live client was still working.

**Spawn.** Every task is spawned as the leader of its own process group (`detached: true` on POSIX) and the group id is recorded as `tasks[<id>].pgid` (the leader's pid; `null` on Windows, which has no process groups). The group is what the supervisor owns, not the handle it happens to hold.

**Signal the group.** `cancel`, the forced kill after `--cancel-force-kill-ms` (default `10000`), and a graceful supervisor shutdown (SIGTERM/SIGINT, which journals `worker_shutdown`) signal the group with `process.kill(-pgid, signal)`, keeping the `SIGTERM` → wait → `SIGKILL` grace sequence. A wrapper that forwards the signal and exits does not end the tree, so the forced kill is re-armed on the group when the leader exits first. A group id is validated before it reaches the kernel: `-1`, `0`, `1`, and the supervisor's own group are never signalled. Nothing is ever selected by name or pattern — only by the pid or group id the supervisor recorded.

**Verify before concluding.** After the direct child exits, the group is probed with signal `0` (bounded to three probes over ~80 ms, so a member that is already shutting down is not mistaken for a survivor). Only an empty group is a departure. A group that outlives its child:

- journals an **actionable** `worker_group_alive` notice carrying `pgid`, `pid`, `exitCode`, `signal`, and `aliveAfterMs` (a cancelled task is the exception: its group is already being killed on a timer, so the survivor is recorded in `tasks[<id>].groupSurvivors` without waking a coordinator);
- records `tasks[<id>].groupSurvivors` for every reader;
- makes the follow report `reason: worker_exited_group_alive` in place of `worker_exited_turn_in_flight`, with `follow.workerExit.groupAlive` and `follow.workerExit.groupSurvivors`.

The turn is still followed — the daemon owns it and a question must still reach the operator — but the report no longer claims the transport left a turn unattended while part of its tree is alive. The coordinator decides whether to signal that group; the supervisor never assumes a tree it did not spawn into an empty group is gone.

### 5.14. Run Provenance and the Incident Regression Suite (2026-11-09)

**A merge is not a deployment.** A supervisor run executes the skill scripts of the checkout it was started in, for as long as it lives. `run13` started at `e7d9a155` at `00:08Z` and was still the authority at `05:26Z`, two merged supervisor/agent fixes later — and nothing in `start`, `status`, or `watch` said so, so "merged" read as "fixed". `start` therefore records `code` (`root`, `commit`, `shortCommit`, `branch`, `dirty`) in the manifest and in the handshake, the worker carries that record forward on every rewrite, and `status` reports it: a `CODE` line in the verbose view, `code=<short>` (plus `CODE_BEHIND_ORIGIN_MAIN=<n>`) in `--brief`, and `code`/`codeStaleness` in `--json`. The comparison is offline (`git rev-list --count <commit>..origin/main` against the locally known ref, never a fetch) and never fails the read; an unavailable comparison says `unknown`. A run that is behind is not broken — it is stale, and the line says to restart it.

**One named scenario per past incident.** `test/incident_regression_test.mjs` states every incident that produced a supervisor fix as its own scenario, with the user-visible promise it protects: the 2026-10-23 transport death (`follow_lost` is actionable), the 2026-11-08 false stall (a scheduled retry is not silence, an overdue one is), the 2026-11-09 outage (`blocked` wakes a watcher), the 2026-11-09 daemon restart (a transient outage is survived, an endless one alerts with a readable cause), the 2026-11-09 `--new-session` pin, the stale-code guard, and the one-shot watcher that stopped consuming. `node --test test/*_test.mjs` runs it with the mechanism suite, and Public CI runs the same command as the `Supervisor skill tests` job, so a later change to `pollFollow`, `followPolicy`, `interpretSessionSnapshot`, `isActionableEvent`, or the pin helpers fails a pull request before it can reach a live run.

