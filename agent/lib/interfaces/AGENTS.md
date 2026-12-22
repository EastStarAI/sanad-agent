# Agent Interfaces Contract

## Scope
This contract applies to `agent/lib/interfaces/`.

## Interface Ownership
- Connect runtime execution to external platforms through typed, asynchronous, non-blocking boundaries.
- `WireInstant` (`agent/lib/interfaces/wire_instant.dart`) is the single encoder and boundary normalizer for protocol instants; every wire timestamp is UTC ISO-8601 with `Z`, and zone-less metadata instants are normalized at the boundary.
- Keep platform transport, runtime admission, canonical protocol translation, and durable domain state in separate owners.
- `GatewayManager` routes responses; it must not classify runtime work or inspect event names to infer delivery.
- `SessionRunOrchestrator` admits and coordinates work; it must not own provider adapters, protocol parsing, or table-specific SQL. It delegates controlled restart checkpointing to `SessionRestartCheckpointManager`, stop/cancellation and tool terminalization to `SessionStopCoordinator`, and session/workspace metadata resolution to `SessionMetadataResolver`. The restart checkpoint and provider-cancellation timeouts are owned by `SessionRestartCheckpointManager` and the run-stop cleanup timeout by `SessionStopCoordinator.defaultRunStopCleanupTimeout`, which the orchestrator takes as an injectable value defaulting to that owner; a test may shorten it, a runtime value changes in its owner alone.
- `SessionStopCoordinator` owns per-session stop, cancellation, tool terminalization, stop-draft recovery, and queue draining (`requestStopAll` stays on the orchestrator and dispatches through its own `requestStop`), including preserving an interactive user-input wait across a managed daemon stop (`preserveInteractiveWait`/`preserveInteractiveWaits`). Startup recovery restores that wait instead of recording an unknown tool outcome.
- `LocalWorkspaceRuntimeService` provides high-level workspace operations; it delegates MCP lifecycle, OAuth, config mutations, and inspection to `WorkspaceMcpCoordinator` (which requires the host's MCP runtime manager and OAuth service and never builds its own), and delegates directory tree browsing, folder mutations, preview tokens, path confinement boundaries, and the managed workspaces root to `WorkspaceFileSystemCoordinator`. That coordinator owns the single managed-remote path resolver; local-mode null-byte, symbolic-link and filesystem-root rejection and the browse payload shape must not drift. It keeps ownership of the resources it creates: disposal drains pending filesystem mutations before releasing its MCP runtime manager, OAuth service, and local databases.
- Platform adapters translate transport lifecycle only; they must not duplicate shared Sanad protocol or runtime workflows.

## Failure Isolation
- Isolate platform initialization, command, and delivery failures so one adapter cannot terminate the daemon event loop or prevent other interfaces from starting.
- Assistant stream deltas carry the run-owned `stream_seq`, allocated by the active run before the in-flight projection and before fan-out, so every transport copy and the projection's watermark describe the same delta. A delta without it stays a valid legacy producer; a terminal response never carries one.
- Platform-family delivery is ordered per session: one session's events reach each platform in emission order, independent sessions never wait on each other, a session-less event shares one device-wide chain, and a drained chain removes its entry. Local is still awaited before Cloud inside each delivery, and every `sendResponse` must stay non-blocking so one send can never stall a session's chain.
- Keep streaming default and high-frequency logging at debug/fine level while preserving concise lifecycle and terminal-event logs.
- Unknown origins, invalid delivery policy, malformed command identity, and unsupported query combinations fail closed.

## Identity
- Preserve device, hardware, session, request, work-item, run, generation, model-step, tool-call, origin, and event identities without substituting one for another.
- `run_id` is immutable execution ownership, `model_step_id` identifies one model invocation, `tool_call_id` pairs tool use/result, and `event_id` is opaque canonical event identity.
- Compaction lifecycle transitions share one logical `compaction_id` but use distinct deterministic `event_id` values that remain identical across live delivery and history hydration.
- Hydrated compaction lifecycle placement follows the durable logical tail-end anchor when edit/recovery rewrites its database row id; synthetic display timestamps never decide causal order.
- Runtime-rich turn metadata enters through typed interface models, not scattered map parsing.

## Runtime Query Boundary
- The daemon owns workspace browsing/creation, MCP management, skill inventory/load, slash commands, device settings, provider runtime, and conversation history/list queries.
- Slash catalog entries use closed semantic types: `runtime_action` identifies a no-argument runtime operation and `skill` identifies model-directed skill insertion. Clients must not infer these semantics from command names or source labels.
- Query responses must remain transport-neutral and usable over both local and cloud Sanad transports.
- Conversation media retrieval is one resolver for both transports: the authenticated local media route and the hosted relay resolve a `view_image`/`system_screenshot` identity against the exact owning session, using the inline block while it exists and the message's binary-free durable reference after pruning. Both return the same bytes for the same identity; a foreign device, session, or identity returns no bytes.
- Cloud `device_id` that does not match the registered device fails closed as
  `wrong_device` before session registration. Remote update, restart, managed
  workspace, and MCP management commands are admitted without new capability
  flags. Root-document `replace_mcp_config` remains rejected on cloud.
- Authenticated Local Gateway health exposes only non-secret runtime facts needed for lifecycle verification, including binary version and whether the cloud adapter has completed authoritative registration; socket connection alone is not registration.
- Cloud filesystem navigation is managed-remote and confined to the runtime
  Home's `workspaces` root: empty browse opens that root, create takes exactly
  one of a name or a selected folder inside it, folder mutations stay inside it
  and refuse a folder containing a workspace, and recursive delete and relocate
  need preview tokens. Registered workspaces outside the root keep working for
  chat and tools but are not browsable or mutable from the cloud.
- Cloud MCP configuration listing, inspection, import/export, Advanced JSON,
  OAuth, and reviewed mutations use the same daemon handlers as local. Secret
  values stay out of snapshots, logs, and events. Cloud-origin turns still
  execute configured MCP tools through `PermissionManager`.

## Run Cancellation
- `requestStop` terminalizes executing tools through an owner-validated durable transaction before emitting `stopped`.
- Stop delivery order is cancelled tool terminals, `stopped`, then the final idle/queued execution snapshot; durable work cancellation is already committed before `stopped` is delivered.
- Canonical cancelled `tool_result` events and history hydration expose the same run/generation/revision, reason, cleanup outcome, and start/terminal timestamps.
