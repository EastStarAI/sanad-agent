---
name: sanad-delegate
description: Instruction-only skill guiding external orchestrators to drive the native installed `sanad run` CLI machine contract for delegated tasks, including safe brief transport, separate execution roots, structured artifact coordination, intervention, and cancellation.
license: MIT
compatibility: Uses the native installed Sanad CLI (`sanad run`). Requires no skill-bundled binaries or runtime packages. Cross-platform support for macOS, Linux, and Windows.
metadata:
  version: 0.2.0
---

# Sanad Delegate Execution Skill

The `sanad-delegate` skill teaches external orchestrators (such as `delegate-task-supervisor`, OpenCode, Antigravity, or CI/CD pipelines) how to drive the native, daemon-backed `sanad run` CLI machine contract for delegated tasks.

Read on demand: [references/cli-reference.md](references/cli-reference.md) for invocation forms, every flag, artifacts, and the full safety guarantees; [references/remote-delegation.md](references/remote-delegation.md) for remote delegation through `sanad-client`.

## 1. Role and topology

You are the delegation skill an orchestrator follows to hand one task to the Sanad CLI.
`delegate-task-supervisor` orchestrates task queues, concurrency limits, supervisor runs,
and unified event timelines; this skill owns the `sanad run` contract; `sanad run` (built
into the binary) ingests the brief, targets a workspace or execution root, emits serialized
artifacts, and handles timeouts and signals. The topology diagram and the full separation of
concerns are in [references/cli-reference.md](references/cli-reference.md) §1.

---

## 2. Command Invocation

### 2.1. Production / Installed Usage (Standard)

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

From a source checkout without an installed binary, use `fvm dart run` inside `agent/` with the same arguments; the full command is in [references/cli-reference.md](references/cli-reference.md) §2.2.

For CLI-only delegation, the managed runtime needs the Agent daemon only. Do not launch a Flutter Client unless the delegated scenario explicitly exercises Client UI behavior.

---

## 3. Parameter reference

Every flag, its short form, and its meaning: [references/cli-reference.md](references/cli-reference.md) §3.

---

## 4. Operational and safety guarantees

Obey these rules when you drive a run; [references/cli-reference.md](references/cli-reference.md) §4 holds the full guarantees and their internals.

1. **Brief transport.** Pass the brief with `--brief-file` or stdin, never as a large or sensitive positional argument; passing both exits with code 2.
2. **One targeting mode.** Use `--workspace`, `--execution-root`, or both (workspace owns continuity, execution root owns the filesystem boundary); at least one is required. Neither creates, selects, or switches a workspace, and the CLI never changes `Directory.current`.
3. **Pre-allocated session.** Allocate `--session` before dispatch so observers can attach, and resolve questions or permissions with `sanad session answer` / `sanad session permission` instead of interrupting the run.
4. **Terminal artifacts.** Trust `result.json` and `events.jsonl`: terminal events are never overwritten by late events, and a run without a substantive final summary is `incomplete`, never a success.
5. **Scoped termination.** A timeout, `SIGINT`/`SIGTERM`, or `sanad session stop` ends only the targeted session (timeout 124, interrupted 130/143, cancelled 130) and never disrupts the daemon or concurrent sessions.
6. **Restart, not failure.** A dropped gateway reconnects within `--reconnect-timeout` (default 60 s) and re-attaches to the turn; `turn_in_flight` (exit 3) means wait or inspect rather than re-dispatch; a different Home fails closed (exit 78).

---

## 5. Artifact formats

With `--out-dir`, a run writes `result.json` (terminal status, exit code, cause, route, final text) and `events.jsonl` (the appended event stream). Their shapes are in [references/cli-reference.md](references/cli-reference.md) §5.

---

## 6. Remote delegation via `sanad-client`

A task on another machine goes through the installed `sanad-client`, which relays to the running desktop Sanad Client over an authenticated loopback channel:

- Resolve which `sanad-client` executes before the first command: a packaged command on PATH is the release channel; a source bundle at `<checkout>/build/cli/bundle/bin/sanad_client` must run from inside `bundle/bin`; when both resolve, ask the user.
- `sanad-client devices --json` lists devices; `sanad-client -d <device-id> ws list --json` lists their workspaces. Use a workspace `id` for continuity, or its `path` as the execution root; both describe the remote machine.
- Run with `-d <device-id> run` plus `--brief-file <absolute-local-file>`, `--session <id>`, `--events`, `--json`, and one of `--workspace` or `--execution-root`; `--out-dir` is rejected.
- Observe, answer, or stop with `sanad-client -d <device> session show|answer|stop`.
- The desktop Client's Settings > Client CLI governs execution (disabled by default, approval prompt, or full access).
- In a supervisor run, register the same `sanad-client` arguments as a Sanad task; it gets the same durable state, timeline, and watch-once wake-ups as a local task.

Full topology, channel resolution, permission modes, Home resolution, and the supervised form: [references/remote-delegation.md](references/remote-delegation.md).

---

## 7. Session Continuity: Route, Context Share, Compaction, and Switches

### 7.1. Read the current route before deciding anything

`sanad session show <session-id> --json` reports the session's current `model`, `provider_instance_id`, `thinking_mode`, `route_revision`, and `route_updated_at`. The supervisor watcher already carries the current route on every event line and emits a separate `route_changed` event with the old and new route when `route_revision` rises, so read the watcher events instead of calling `session show` after every follow event. Run `session show` only when a route decision needs current detail the watcher did not carry (for example before a deliberate switch, or before a continuation when the route is not already known). A `route_revision` higher than at dispatch means Sanad switched the route itself (for example, a provider at its usage limit): record it, and do not send new sessions to the exhausted provider until it resets.

### 7.2. Measure context share and compact before reuse

`sanad session list --json` exposes each session's context share as `context_usage.input_tokens / context_window_tokens`. Before giving a reused session a new task or a new role, read that share. At 75 % or more, compact the session first:

```bash
sanad session compact <session-id>
```

`sanad session list --json` returns only the most recent sessions; when a session's share cannot be read, treat a long session (or one already auto-compacted) as 75 % or more and compact first.

Generic auto-compaction runs near 90 % of the window and drops skill detail from the live context. After a compaction, and whenever the session changes role, the next brief names the role's skills to re-read.

### 7.3. Route flags: new session or intended switch only

`--provider`, `--model`, and `--thinking-mode` are route flags. Give them only to a new session or to an intended route switch.

- Sanad fails over to another provider on the same model by itself. Route flags sent into a same-session turn are a new message to that turn: they undo the same-model provider failover and drop the prompt cache.
- A `continue` on a pinned session sends no route flags unless they are given explicitly: the supervisor strips `--provider`, `--model`, and `--thinking-mode`, the session keeps its current route, and the output reports `route: none — session route kept`. Explicit flags on `continue` switch the route for that attempt.

### 7.4. Switch a route only when the daemon is not recovering

```bash
sanad session retry <session-id> --provider <provider-instance> --model <model>
```

This switches the route of the same session with no new message. A **block** parks the turn when a provider limit, overload, or timeout stops it: the daemon either keeps retrying on its own (`retrying`) or stops (`blocked`). A **reset** is the provider becoming usable again, which lets the daemon resume the scheduled work. The daemon owns recovery while it retries a turn, so a route-changing retry in that window is refused: it cancels the daemon's scheduled attempt and fails the turn. A plain retry stays allowed, because it only shortens the wait. Read the state the recovery is in:

- Still retrying (`retrying`): send no route change; a plain `sanad session retry <session-id>` shortens the daemon's wait.
- Ended finished (terminal task): `continue` the SAME session with a one-word brief and the role's fallback route passed explicitly (supervised: `continue --task <id> --brief-file <one-word> --provider <fallback> --model <fallback>`). `continue` requires a terminal task.
- Still parked (`blocked`): no recovery is pending, so the route switch is sent directly (supervised: `retry --task <id> --provider <fallback> --model <fallback>`), or the task is cancelled and continued as above.

- A turn that timed out or was force-stopped reads idle, so a one-line `continue` brief is enough.
- A healthy running turn cannot be switched silently: `sanad session stop <session-id>` ends it, and a retry then refuses. To move a healthy turn to another route, stop the session and re-add the task pinned to the same `--session` with a one-word continue brief and the new route.
- If the session blocks again after a retry, wait 30 minutes before retrying; after four failures, pause and ask the user.
- Answer a clarification request with `sanad session answer <session-id> -r <request-id> --answer "<answer>"`; design answers come only from existing owner decisions.
- One daemon session serves one task: stop the old session and confirm it is idle before any re-dispatch.
