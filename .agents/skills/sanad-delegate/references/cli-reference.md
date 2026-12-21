# Sanad Delegate CLI Reference

Read this when you need a flag beyond the invocation in `SKILL.md`, the run artifacts,
or the full safety guarantees behind a rule.

## 1. System topology

```
┌─────────────────────────────────────────────────────────────┐
│                 delegate-task-supervisor                    │
│      (Orchestrator: Concurrency, Timelines, State)          │
└──────────────┬───────────────────────────────┬──────────────┘
               │                               │
               ▼                               ▼
┌──────────────────────────────┐ ┌───────────────────────────┐
│        sanad-delegate        │ │    opencode / agy-delegate │
│   (Instruction & Contract)   │ │    (Other Implementers)   │
└──────────────┬───────────────┘ └───────────────────────────┘
               │
               ▼
┌─────────────────────────────────────────────────────────────┐
│                       Sanad CLI                             │
│       `sanad run --brief-file <f> --out-dir <d> ...`        │
│        (attached to the active local daemon)                 │
└─────────────────────────────────────────────────────────────┘
```

- **Separation of Concerns:**
  - `delegate-task-supervisor`: Orchestrates task queues, concurrency limits, supervisor runs, and unified event timelines.
  - `sanad-delegate`: Global instruction skill that guides orchestrators to invoke the native `sanad run` machine contract with proper prompt transport, workspace separation, and artifact tracking.
  - `sanad run`: Built directly into the Sanad binary. Manages brief ingestion, registered-workspace or temporary-root targeting, serialized artifact emission, timeout handling, and signal termination without requiring auxiliary scripts or packages.

## 2. Command invocation

### 2.1. Production / installed usage (standard)

Orchestrators invoke the installed `sanad` binary directly:

```bash
sanad run \
  --brief-file <path-to-brief-file> \
  --workspace <logical-workspace-id> \
  --out-dir <output-directory> \
  --session <preallocated-session-uuid> \
  [--provider <provider-name>] \
  [--model <model-name>] \
  [--thinking-mode <effort>] \
  [--timeout <seconds>] \
  [--events] \
  [--allow-all-tools]
```

For a temporary unregistered filesystem context, replace the `--workspace` line with `--execution-root <existing-directory>`. For delegated work that must retain an existing logical workspace while targeting an isolated worktree, send both: `--workspace` owns conversation continuity and `--execution-root` owns filesystem tools/context.

### 2.2. Source development fallback (explicitly labeled)

When running directly from a source checkout without an installed binary, use `fvm dart run` inside the `agent/` directory:

```bash
cd agent && fvm dart run bin/sanad_agent.dart run \
  --brief-file <path-to-brief-file> \
  --workspace <logical-workspace-id> \
  --out-dir <output-directory> \
  --session <preallocated-session-uuid> \
  [--provider <provider-name>] \
  [--model <model-name>] \
  [--thinking-mode <effort>] \
  [--timeout <seconds>] \
  [--events] \
  [--allow-all-tools]
```

## 3. Parameter reference

| Option / Flag | Short | Type | Description |
|---|---|---|---|
| `--brief-file` | `-b` | File Path | Path to brief file containing task prompt instructions. Avoids shell argv text exposure. Mutually exclusive with positional prompt. |
| `--workspace` | `-w` | String | Registered persistent Sanad workspace. Use for normal project conversation continuity. It is authoritative if both targeting options are supplied. |
| `--execution-root` | | Directory Path | Existing directory used as the filesystem tool/context boundary; it may accompany `--workspace` without registering another workspace. |
| `--out-dir` | `-o` | Directory Path | Directory where `result.json` and `events.jsonl` are written. Automatically created if missing. |
| `--session` | `-s` | String | Pre-allocated session ID (e.g. UUID v4). Allows concurrent observers to attach and monitor the turn. |
| `--events` | | Flag | Stream real-time newline-delimited JSON (NDJSON) events to standard output. |
| `--timeout` | | Seconds | Whole number of seconds (1–86400). Scoped session stop is triggered upon expiry, exiting code 124. |
| `--reconnect-timeout` | | Seconds | Whole number of seconds (1–86400, default 60). Time to wait for gateway reconnection and turn re-attachment across daemon restart before exiting code 1. |
| `--allow-all-tools` | | Flag | Auto-approves ordinary tool execution permissions. Questions (`system_ask_user`) ALWAYS remain pending. |
| `--provider` | | String | Target LLM provider override. |
| `--model` | `-m` | String | Target LLM model override. |
| `--home` | | Path | Absolute Sanad Home directory. Authoritative when supplied: the CLI attaches to this Home instead of the default. A source-development task against a managed custom Home must pass it explicitly (the `delegate-task-supervisor` injects it from the task `home` field); without it a detached worker can fall back to an unrelated default Home and fail closed with exit 78 when that Home's daemon is active. Relative or malformed paths are rejected. |
| `--thinking-mode` | | Enum | Select explicit reasoning effort, including `medium`; the value is forwarded to the daemon. |
| `--thinking` | | Flag | Backward-compatible shorthand for deep reasoning. |
| `--quiet` | `-q` | Flag | Suppress banners, headers, and tool output, printing only the final assistant text. |
| `--json` | | Flag | Output structured JSON response envelope to stdout upon completion. |

## 4. Operational and safety guarantees

1. **Brief Transport Security (No Shell Argv Exposure):**
   - Task briefs must be passed via `--brief-file <path>` or piped into `stdin`.
   - Never pass large or sensitive prompts as positional argv arguments. Passing both `--brief-file` and a positional prompt immediately exits with code 2.

2. **Choose One Targeting Mode:**
   - Use `--workspace` for a registered project whose conversation identity, system context, tools, policies, and filesystem root should remain persistent.
   - Use `--execution-root` alone for a one-run filesystem context that must not be registered as a Sanad workspace.
   - At least one mode is required. Supply both when an existing logical workspace should own the conversation while the explicit execution root independently targets an isolated worktree; both identities are dispatched and recorded.
   - Neither mode creates, selects, or switches a workspace, and the CLI never mutates `Directory.current`.

3. **Pre-allocated Session Tracking & External Intervention:**
   - Allocating a known `session_id` before dispatch allows external supervisors to monitor progress via `sanad session show <session_id>`.
   - Clarifications and gated permissions are resolved via `sanad session answer` and `sanad session permission` without interrupting the running `sanad run` process.

4. **Serialized Artifact Coordination:**
   - All disk writes to `result.json` and `events.jsonl` are managed by `RunArtifactCoordinator` via an internal FIFO write queue.
   - Terminal events (`completed`, `failed`, `timeout`, `interrupted`, `cancelled`, `incomplete`, `needs_review`) lock the artifact coordinator, ensuring terminal results are never overwritten by late asynchronous events.
   - Semantic terminal validation enforces data fidelity: a run completing without a substantive final summary (missing or progress-only text) is tagged `incomplete` with `cause: "missing_final"` and exit code 1, preventing false terminal success.
   - Post-initialization errors always write terminal artifacts and preserve their specific exit codes before process termination.

5. **Scoped Signal & Timeout Termination:**
   - When a timeout occurs, `sanad run` dispatches a scoped session stop to the daemon for only its targeted `session_id`, records `status: "timeout"` with exit code 124 in `result.json`, and exits.
   - When receiving `SIGINT` (Ctrl+C) or `SIGTERM`, it dispatches the same scoped session stop, records `status: "interrupted"` with exit code 130 or 143, and terminates cleanly.
   - It never stops, restarts, or disrupts the daemon or concurrent sessions.

6. **External Stop / Cancellation:**
   - When stopped externally via `sanad session stop <session_id>`, `sanad run` receives the daemon stop event, records `status: "cancelled"` with exit code 130 in `result.json`, and exits cleanly.
   - External stop affects only the targeted session and never overwrites prior timeout or signal interruptions.

7. **Daemon Restart Resilience & Turn Follow:**
   - When the gateway drops mid-turn, `sanad run` does not fail immediately; it enters a bounded reconnect loop (`--reconnect-timeout`, default 60s) discovering the same Home's restarted daemon and re-attaching to the reclaimed turn.
   - If reconnect expires before re-attachment, it records `cause: "reconnect_window_expired"` with exit code 1 in `result.json`. If the turn is lost after restart, it records `cause: "turn_lost"` with exit code 1.
   - If a dispatch targets an existing session whose durable turn still owns it, it refuses dispatch immediately with exit code 3 and `cause: "turn_in_flight"`; a queued or parked (blocked) turn never refuses.
   - While the restart is crossed, the run emits `reconnecting`, `reconnected`, and `re_attached` lifecycle records, so a supervisor can distinguish a live run from a hung one.
   - Reconnection to an endpoint of a different Home fails closed with exit code 78 and `cause: "home_identity_mismatch"`.

## 5. Artifact formats

When `--out-dir <dir>` is provided, the following artifacts are generated:

### 5.1. `result.json`

Published from a complete temporary file at startup and updated through serialized lifecycle transitions. `provider` is the adapter label; `provider_instance_id` is additive and omitted when the dispatched instance is unknown:

```json
{
  "$schema": "https://sanad.dev/schemas/run-result-v1.json",
  "version": "1.0.0",
  "session_id": "c1f76d49-4114-4a4b-8e10-c48c48a91f54",
  "workspace_id": "ws-core-project",
  "execution_root": "worktrees/feature-branch",
  "status": "completed",
  "exit_code": 0,
  "error": null,
  "provider": "<provider>",
  "provider_instance_id": "<provider-instance-id>",
  "model": "<model>",
  "started_at": "2026-09-22T04:30:00.000Z",
  "ended_at": "2026-09-22T04:30:45.000Z",
  "duration_ms": 45000,
  "text": "Completed task successfully.",
  "terminal_output": {
    "session_id": "c1f76d49-4114-4a4b-8e10-c48c48a91f54",
    "status": "completed",
    "exit_code": 0,
    "model": "<model>",
    "provider": "<provider>",
    "provider_instance_id": "<provider-instance-id>"
  }
}
```

### 5.2. `events.jsonl`

Appended newline-delimited event records:

```json
{"timestamp":"2026-09-22T04:30:00.000Z","type":"running","session_id":"c1f76d49-4114-4a4b-8e10-c48c48a91f54","data":{"workspace_id":"ws-core-project","execution_root":"worktrees/feature-branch"}}
{"timestamp":"2026-09-22T04:30:45.000Z","type":"completed","session_id":"c1f76d49-4114-4a4b-8e10-c48c48a91f54","data":{"session_id":"c1f76d49-4114-4a4b-8e10-c48c48a91f54","status":"completed","exit_code":0}}
```
