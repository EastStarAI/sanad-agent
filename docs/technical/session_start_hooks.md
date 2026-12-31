---
title: "Hooks Architecture"
description: "Owner boundaries, settings loading, command execution, compaction seats, tool-event seats, turn-boundary and lifecycle seats, and durable machine-entry delivery for configured SessionStart, PreCompact, ContextThreshold, tool, and remaining lifecycle hooks."
---

# Hooks Architecture

Owner: Task 953 (SessionStart), extended by card 717 (PreCompact,
ContextThreshold), card 718 (tool events), and card 719 (UserPromptSubmit,
Stop, SubagentStop, PermissionRequest, Notification, SessionEnd). This page records the technical contract behind the
user-facing [Hooks](../product/hooks.md) page. Runtime laws remain
in `agent/lib/capabilities/AGENTS.md` and the local contracts under `agent/`.

## 1. Ownership boundaries

- `agent/lib/capabilities/hooks/hook_settings.dart` owns the settings
  vocabulary (`HookEvent`, `HookSource`, `PreCompactTrigger`, `HookGroup`,
  `HookCommand`), the one parser for every supported event, and the two-level
  loader. The default timeout is 60 seconds and the combined output cap is
  50,000 characters. `SessionStartHookLoader`/`SessionStartHookConfig` remain
  as compatibility names for `HookSettingsLoader`/`HooksConfig`.
- `agent/lib/capabilities/hooks/hook_command_runner.dart` runs one command
  through the shared shell launcher (`ShellCommandLaunch`), the Direct
  environment policy (`ChildProcessPurpose.hook`), its own process tree, and
  the active cancellation scope. It owns the stdout capture limit (1,000,000
  characters) and the JSON/plain-text parsing rule.
- `agent/lib/capabilities/hooks/tool_hooks.dart` owns the tool events
  (`PreToolUse`, `PostToolUse`, `PostToolUseFailure`): matcher selection
  through `HookGroup.matchesTool`, the refuse-only PreToolUse decision
  reading, stdin sanitization, and the bounded combined output. It has no
  history writer: `ToolCallRunner` appends its text to the tool's own
  result. One process-wide `ToolHookService` singleton is registered in
  `agent/lib/core/di.dart` beside `SessionStartHookService`, sharing its
  workspace resolver.
- `agent/lib/capabilities/hooks/turn_hooks.dart` owns the turn-boundary
  events (`UserPromptSubmit`, `Stop`, `SubagentStop`): the prompt-entry
  append, the block reading (exit 2 stderr or top-level JSON
  `decision`/`reason`), the per-turn continuation counter capped at 3
  (`stop_hook_active` on stdin), and the machine-entry shape shared with
  SessionStart. `TurnHookHost` (in `session_start_hooks.dart`) is the
  runner surface; the `RunnerSessionStartHookHost` mixin implements it.
- `agent/lib/capabilities/hooks/lifecycle_hooks.dart` owns the
  beside-the-conversation events (`PermissionRequest`, `Notification`,
  `SessionEnd`): tool/kind matcher selection, sanitized stdin, and
  fire-and-forget runs whose output is ignored. It has no history writer
  and no cancellation scope of its own; seats launch it unawaited.
- `agent/lib/core/di_hooks.dart` registers the four process-wide hook
  services (called from `di.dart`), sharing one workspace resolver.
- `agent/lib/capabilities/hooks/session_start_hooks.dart` owns the
  once-per-conversation turn gate, source/trigger matching, stdin payloads,
  command sequencing, combined-output truncation, the machine-origin
  `Message` plus its live `hook_output` canonical copy, the per-compaction
  PreCompact result cache, and the once-per-threshold ContextThreshold claim
  derivation. `ContextThresholdHookHost` is the separate runner surface for
  the threshold seat.
- `agent/lib/core/di.dart` registers one process-wide `SessionStartHookService`
  singleton. It resolves a conversation's workspace path from session
  metadata (`workspace_path`, `execution_root`, then the registered workspace
  row) and publishes committed output through `GatewayManager.publishFamilyEvent`.
- The runner is the only history writer: the `RunnerSessionStartHookHost`
  mixin (`agent/lib/engine/runtime/runner_session_start_hook_host.dart`)
  implements `SessionStartHookHost` on `AgentRunner` and appends through
  `appendMachineEntry`. The service never persists a second history timeline
  or a duplicate row.

## 2. Settings source and validation

Hooks are loaded on demand for each event from the two Home-owned documents:

1. `<SANAD_HOME>/settings.json` (general), then
2. `<SANAD_HOME>/workspaces/<workspace-id>/settings.json` (workspace).

`WorkspaceSettingsHome` resolves the workspace document; the legacy
`<workspace>/.sanad/settings.json` is read at most once by its migration and
that migration strips `hooks` before writing the Home copy. A hooks-only legacy
document produces no Home document. No hook path reads project settings, so
project-folder hooks never run. Existing settings writers keep unknown
top-level keys such as `hooks` through their read-modify-write updates. The
loader resolves the workspace document through that same owner, so on an
unmigrated workspace its one-time migration may read the project file before
stripping `hooks`; that migration stays with its existing owner and hook
loading deliberately does not bypass it (a hooks-only legacy document still
produces no executable hooks).

Parsing rules:

- Supported events are `hooks.SessionStart`, `hooks.PreCompact`,
  `hooks.ContextThreshold`, `hooks.PreToolUse`, `hooks.PostToolUse`,
  `hooks.PostToolUseFailure`, `hooks.UserPromptSubmit`, `hooks.Stop`,
  `hooks.SubagentStop`, `hooks.PermissionRequest`, `hooks.Notification`,
  and `hooks.SessionEnd`. Parsing one event ignores the other supported
  events silently; every other event key is skipped with one warning.
- Each group accepts only `matcher` and `hooks`; `hooks` must be a non-empty
  list. Each entry accepts only `type`, `command`, and optional `timeout`.
- `type` must be `command`; `command` must be a non-empty string.
- `SessionStart` matcher: an optional string split on `|` with trimmed tokens.
  An omitted, empty, or `*` matcher matches all sources. Tokens are matched
  case-sensitively against `startup`, `resume`, and `compact`; unknown tokens
  match no source.
- `PreCompact` matcher: same token rules against `manual` and `auto`; omitted,
  empty, or `*` matches both triggers.
- Tool-event matcher: an optional string split on `|`; omitted, empty, or
  `*` matches every tool. Tokens are Sanad tool names verbatim (MCP tools
  by full name), Claude Code aliases (`Bash`, `Read`, `Write`, `Edit`,
  `Glob`, `Grep`, `WebFetch`, `WebSearch`, `Task`) resolving through
  `hookToolAliases`, or either with a trailing `*` as a prefix. A
  non-string matcher skips the group with one warning. A trailing-`*`
  prefix applies to the token as written and is not alias-expanded, so
  `Web*` matches no Sanad tool today.
- `PermissionRequest` matcher: the tool-event matcher (`matchesTool`).
- `Notification` / `SessionEnd` matcher: kind tokens (`permission`,
  `question`, `secret`, `archive`, `delete`, or a trailing-`*` prefix)
  through `HookGroup.matchesKind`; omitted, empty, or `*` matches every
  kind; unknown tokens match no kind; a non-string matcher skips the group
  with one warning.
- `UserPromptSubmit` / `Stop` / `SubagentStop` matcher: ignored — every
  group runs regardless of any matcher value.
- `ContextThreshold` matcher: required, one whole percentage from 1 to 99 as a
  string (`"70"`). Anything else — omitted, empty, `*`, joined, decimal,
  out of range, or non-string — skips the group with one warning.
- `timeout` must be a finite positive number of seconds and is converted to
  milliseconds. The default is 60 seconds.
- Unknown events, unknown fields, and malformed groups or entries are skipped
  with one warning each; remaining valid entries still parse. A malformed JSON
  document at one level warns once and the other level still contributes.

`ContextThreshold` seats run before model requests, so their load goes through
`HookSettingsLoader.loadCached`: parsed groups are reused while a cheap
`stat` (mtime + size) of both settings documents is unchanged, and re-read
only when a document changes. No configured hook therefore costs file stats,
never a read and parse, per model step. The tool-event seats use the same
cached load per tool call, so with nothing configured a tool call reads no
file and starts no process. One file stat per tool call is accepted.

### Conversation-level hooks (`sanad run --settings`, Card 720)

A third, most-specific level joins the two file levels above:
general → workspace → conversation. `HookSettingsLoader.load` and
`loadCached` accept the conversation document beside the workspace path;
`loadCached` keeps its existing stat-stamped cache for the general and
workspace base and parses the conversation document fresh through the same
`parseDocument` on every call, so a replaced document applies at the next
matching event with no restart and no second parser. The hook services
resolve the workspace path from session metadata and the conversation
document from the `conversation_hooks` table (`core/di_hooks.dart`); the
document is never read from session metadata.

Contract constants (Task 720, recorded before implementation):

- Capability: `conversation_hooks_v1: true` in the gateway capabilities
  payload. `sanad run --settings <file>` with a gateway client first checks
  the real destination — a loopback host or local socket only, never the
  gateway's own claim — and only then queries `get_capabilities` before
  dispatch; a non-local destination or an Agent without the capability
  fails the command with a clear stderr error and exit `2`, and nothing is
  sent. The settings run also connects directly (no environment proxy, no
  followed redirect), so the document cannot leave the machine behind a
  loopback-looking URL. An older CLI rejects the unknown `--settings`
  option with its existing usage error (exit `64`). The in-process
  standalone runtime is the same build, so it needs no query.
- Reserved metadata key: `conversation_hooks` inside the existing
  `session_metadata` of the `think` command, carrying the validated
  `{"hooks": ...}` document (never a path). No new gateway command, payload
  field, schema change, or cloud-gateway change.
- CLI file validation: only the top-level key `hooks` is accepted; malformed
  JSON, any other top-level key, an unsupported event or entry, an unknown
  `SessionStart`/`PreCompact` matcher token, or a non-empty document that
  parses to no hook entry fails with exit `2` before dispatch — validation
  is one strict pass through the shared settings parser, and reasons never
  echo user-supplied names or command text. An empty or blank `--settings`
  value is a present-but-unreadable path and refuses the same way; it never
  silently runs without hooks. `{"hooks": {}}` is the one valid empty
  document and clears the conversation's hooks. On success the CLI prints
  one stderr line with the number of loaded conversation hook entries,
  suppressed by `--quiet`; command text is never printed or projected.
- Agent admission: the reserved key is accepted only on a turn whose
  delivery platform the Agent itself assigned (`local_gateway` or the
  in-process `standalone_cli`), whose ingress-stamped `command_authority`
  is `owner` (overwritten by the receiving transport, never taken from the
  payload), and that bears the `run_command` marker. Every other turn —
  chat, steer, queued, replay/retry, scheduled, sub-agent, session
  update/delete/fork, the remote `sanad-client -d` relay (which refuses
  `--settings` argv explicitly), and any cloud (`sanad_gateway`) payload,
  which the translator strips regardless of the marker it carries — has
  the key stripped and cannot set, replace, or clear hooks. The Agent
  re-validates the document strictly; an invalid document on an admitted
  turn fails the turn before any model call with the typed refusal
  `invalid_conversation_hooks`. A settings-bearing turn that cannot start
  directly (its admission disposition is queued or steered, or a manual
  compaction owns the conversation) is refused at the admission decision
  point, before anything is queued, steered, or written, with the typed
  code `conversation_hooks_busy`; the CLI maps it to exit `2` with one
  plain sentence. Queued work envelopes additionally scrub the ingress key
  at store (`conversation_hooks_gate.dart`), so a stored row never retains
  a settings document.
- Storage: the validated document lives in its own table,
  `conversation_hooks` (session-keyed, additive migration; sole owner
  `ConversationHooksRepository`) — never in `sessions.metadata`, which
  generic writes can populate. Only local admission writes it, so
  provenance is the table itself; a document planted in session metadata
  is inert. The ingress key exists only on the turn and is taken out at
  admission. Creation stores it; a later `--session` run without
  `--settings` keeps it, with `--settings` replaces it before the stream
  starts, and `{"hooks": {}}` clears the row. The row is tied to the
  session by a cascading foreign key, so deletion through any path
  removes it; forking copies no row, so a fork
  starts with no conversation hooks; an Agent restart reads it back. The
  once-per-process startup/resume gate is not reset by a change: a changed
  document applies at the next matching event.
- Projection: hook commands are never in session metadata or payloads, so
  nothing needs projecting away. Hook commands keep the execution
  boundary of §4 (user rights, Sanad credentials removed, no approval
  prompt).

## 3. Conditions and runner seats

- **startup / resume:** `RunnerStreamCoordinator` computes
  `hasPriorHistory` from the runner's loaded history before committing an
  ordinary root message (ignoring `root_precommitted` placeholders). When this
  live idle admission precommitted that root, it instead excludes only the
  current root through `hasPriorHistoryForRoot`, so a brand-new conversation
  still runs `startup` while recovered or replayed stored roots and ordinary
  follow-ups run `resume`. The host selects `startup` when no prior history
  exists and `resume` otherwise. Only `streamMessage`-style turns reach this
  seat; the `sendMessage` sub-agent path is not hooked.
- The service admits at most one startup or resume run per conversation id per
  Agent process, across runner rebuilds and evictions. A compact source is
  ignored by the turn gate.
- **compact:** the compact seat runs only when a compaction reports
  `CompactionStatus.completed`:
  - automatic threshold compaction in `RunnerCompactionOrchestrator`, before
    `refreshCanonicalHistoryAfterCompaction`;
  - overflow recovery in `RunnerRecoveryCoordinator`, before the history refresh
    and pending-steer delivery;
  - manual compaction in `SessionCompactAdmission._execute`, after the
    compaction runner finishes and before the accepted reply. That call runs
    under the manual reservation's cancellation scope, so Stop during the hook
    cancels it, kills its process tree, and appends nothing; the reservation
    settles the session as idle for the next input.

  The hook entry is appended after the committed summary boundary and before
  the next model request, so it sits past the boundary rather than inside the
  summarized source range. Failed or cancelled compactions run no compact hook.
  A completed overflow or manual compaction records the orchestrator's
  30-second automatic-compaction cooldown, so the request right after it does
  not trigger another automatic compaction.

- **PreCompact:** `CompactionCoordinator.runCompaction` is the single seat
  for every trigger. After the durable claim (and `onClaimed`), before
  `buildCandidate`, it calls the hook service once with the compaction's
  generated id and the trigger mapped by `PreCompactTrigger.fromCompaction`
  (`manual` stays manual; `auto` and `overflow` are `auto`). The bounded
  combined output is carried on the engine request as
  `preCompactInstructions` (`withPreCompactInstructions`) and appended by
  `CompactionSummaryPrompt.buildJsonInstruction` after the fixed summary
  rules, with the final-requirement line repeated last; every provider pass
  (full, repair, chunked recovery) and the legacy fixture prompt receive it.
  It is not a conversation entry. The service caches the result by compaction
  id (bounded to the last 64), so a retry of the same compaction never runs
  the commands again. Failure, timeout, or empty output yield no
  instructions and never block the compaction. A scope closed by Stop during
  the hook finalizes the claimed compaction as cancelled before any summary
  pass: by design (user decision), Stop during a PreCompact command cancels
  the compaction itself, not only the hook. Before attaching, the coordinator
  bounds the text against the summary request: at most 10,000 characters and
  at most 5% of the measured effective input budget
  (`CompactionSummaryPrompt.additionalInstructionsFit`). Text over either
  bound is dropped whole with one warning and the compaction runs with the
  fixed prompt alone, so hook output can never make recovery fail on a small
  window. Chunked recovery likewise ignores the text entirely (fixed prompt
  alone, one warning) so it can neither push a chunk below its minimum budget
  nor raise the chunk count; the normal one-request path keeps the text,
  including when that request falls back to recovery for size. When selection
  declines or the claim is refused, no hook runs.
- **ContextThreshold:** `RunnerCompactionOrchestrator.maybeRunPreflightCompaction`
  is the seat, at the two branches where measured pressure declines automatic
  compaction (`below_threshold` and the post-compaction cooldown). The
  measured share is `estimatedRequestTokens / windowTokens` from the same
  `RequestPressureSnapshot` that decided against compacting. The runner host
  (`RunnerSessionStartHookHost.runContextThresholdHooks`) passes the loaded
  history and a lazy latest-boundary resolver: the service checks the cached
  settings first and resolves the boundary at most once, only after a
  threshold is reached, so a model step with no ContextThreshold hook
  configured (or none reached) performs no database read at all. When
  resolved, `CompactionBoundaryRepository.findLatestCompletedAtForSession`
  reads only the latest completed row's `completed_at` (`LIMIT 1`), never
  every completed compaction. A threshold is
  already fired when the stored history holds a `ContextThreshold` hook
  entry for it whose `received_at` is not before that completion time —
  derived from stored history, no schema change — or when the process-local
  claim set already holds `session|threshold|lastCompaction`, which also
  stops a failing or empty hook from re-running every step. That in-process
  claim is the only record for a hook that produced no entry, so by design
  (user decision) a silent or failing threshold command may run once more
  after an Agent restart before compacting; nonempty output persists its
  claim in history and never re-runs. Matching
  thresholds run ascending, one entry each. Because the entry is appended
  while the prospective request is already built,
  `RunnerContextProjector.prepareProviderHistory` rebuilds the effective
  history when the declined-compaction boundary grew `host.history`, so the
  entry reaches that very request.

- **Tool events:** `ToolCallRunner.run` is the single seat for every tool
  execution path (sequential, parallel, single-call resume, and the
  sub-agent `sendMessage` loop, which shares the runner), so sub-agent
  tools run the same hooks. After a call resolves to a real tool and
  before `executeResult` — where the permission question lives — the
  PreToolUse seat runs the matching commands in order. A call routed
  through the `tool_call` bridge — explicitly or as a directly emitted
  deferred name — is matched and described to all three events with its
  real target name and target input, once per call under the original call
  id; a matcher naming `tool_call` itself matches nothing on that path.
  Exit code 2 (reason:
  bounded stderr) or a JSON `permissionDecision` of `deny` (reason:
  `permissionDecisionReason`) replaces the result with a failed
  `permissionDenied` tool result naming the hook and the reason; the tool
  never runs and no permission question is shown. `allow`/`ask` log one
  warning (`a hook never grants a permission`) and change nothing; any
  other failure or timeout does not block. Stop during a PreToolUse hook
  cancels the call before execution. After execution, the Post seat runs
  `PostToolUse` on success or `PostToolUseFailure` on failure for the same
  call, appending bounded text to that call's own typed result under
  `[PreToolUse hook output]`, `[PostToolUse hook output]`, or
  `[PostToolUseFailure hook output]` (PreToolUse `additionalContext`
  appends on either outcome). Appending a text block preserves image
  blocks, the error flag, and the error code, and the shared output guard
  still bounds the result before checkpoint, history, and events.
  Parallel calls stay parallel: each call's hooks run inside its own
  `run`, in command order, and the coordinator still commits results in
  call order with no extra entries. Exclusions: a hook refusal, a
  user/policy refusal (`permissionDenied`), a Stop-closed scope, rejected
  or forced calls that never ran a tool, and unknown tools run no Post
  seat. A call moved to the background mid-flight (`movedTask` without a
  claimed task) runs no Post seat at the move; when its real end is
  delivered through the same `run` path (a claimed resumed task), the seat
  runs there. An end delivered only as a background result, and a deferred
  result replaced by the coordinator after `run`, run no Post seat, and a
  deferred result also receives no PreToolUse `additionalContext`, so its
  envelope stays parseable. Two further current behaviours a user can
  notice: a claimed background task cancelled through its own task scope
  while the caller's scope stays open still runs the PostToolUseFailure
  seat, and a `delegate_task` sub-agent session carries no workspace
  metadata, so workspace-level tool hooks are skipped for its tools
  (general-file hooks still run).

- **UserPromptSubmit:** `RunnerStreamCoordinator._streamMessageCore` is
  the root seat, right after the SessionStart seat and inside the
  not-machine-continuation branch, so app/phone/CLI roots (and queued
  follow-ups admitted as their own roots) run it while machine entries and
  the sub-agent `sendMessage` path never do. The hook is fed by actual
  delivery, never by scanning stored history: steer rows delivered while
  the turn runs enter a runner-local queue at the steer callbacks'
  `addUserMessage` (the single delivery funnel for tool-boundary, pre-API
  drain, and compaction-boundary steers; rolled-back deliveries leave the
  queue again). Promoted batch dispatch queues the joined messages after
  saving their rows; the root seat handles the anchor. The queue drains
  before projection and discards deliveries from an old run, so each
  delivered message gets its entry once after all tool results. A continued
  conversation after a restart or runner rebuild therefore runs the hook
  only for its new message, and `root_precommitted` rows are taken only
  when their own turn drains them. Output
  becomes one machine `hook_output` entry through `appendMachineEntry`,
  exactly like SessionStart, and is published live through the same
  `hook_output` family event; exit 2 is one runner warning and no entry
  (this phase cannot refuse the message).
- **Stop / SubagentStop:** the normal-final-answer branch of both response
  loops is the seat (streaming in `RunnerStreamCoordinator`, non-streaming
  in `AgentRunner._getNextResponse`): user Stop, errors, provider limits,
  and user waits return or throw before it, and empty-reply exhaustion
  throws above it. The host mixin picks `SubagentStop` for a delegate_task
  runner (`isSubAgentRunner`, set by `DelegateTaskTool`) and `Stop`
  otherwise. SubagentStop needs the parent turn's cancellation scope and
  workspace carried into the child when delegate_task returns, which does
  not happen today: the child runs unlinked and without workspace
  metadata, and delegate_task is not currently registered. A block appends the reason as a `hook_output` entry and the
  loop continues the same turn (`yield* nextResponse()` /
  `_continueResponse`); the seat also requires a normal finish
  (`stop`/`unknown` only — `length`, exhausted `incomplete`, `failed`, and
  `cancelled` never ask the hook). `TurnHookService` caps continuations at 3 per turn
  (reset at every turn start in the stream, resume, and sendMessage entry
  points), then warns once and the turn ends. Because the seat sits inside
  the turn stream, the executor's single end-of-work notification fires
  only at the real end. A user Stop closes the cancellation scope, which
  terminates a running hook command and yields no continuation.
- **PermissionRequest / Notification:** `PermissionManager` fires both
  (unawaited) immediately before the permission bridge wait —
  `PermissionRequest` matches by the real target through the shared
  `ToolCallRunner.hookIdentityFor` helper, like the tool-event seats —
  after every
  allowlist/bypass fast path has declined, so the events mean "a question
  is actually being shown"; `InteractiveUserInput.request` fires
  `Notification` unawaited before its bridge wait, with kind `secret` for
  `system_request_secret` and `question` otherwise. Neither seat awaits,
  reads output, or can answer the request.
- **SessionEnd:** `SessionQueryHandler.buildDeleteSessionEnvelope` fires
  it unawaited with reason `delete` immediately before `deleteSession`;
  the service resolves workspace and cwd synchronously on the call, so the
  workspace settings still load after the row is gone. No archive path
  exists in the agent today, so reason `archive` parses and matches but
  does not run yet. Restart and shutdown never reach this seat. The seat
  also clears the session's turn-hook counters beside the deletion.

All matching commands run in group order across the general then workspace
documents, and in file order within a document. Every matching command still
runs if an earlier one fails (a PreToolUse refusal stops its seat);
only successful non-empty outputs are combined, joined with a blank line,
then bounded to 50,000 characters with the visible
note `... [hook output truncated: N characters omitted] ...`.

## 4. Command execution boundary

The runner receives a stdin JSON object with `session_id`, `cwd`, and
`hook_event_name`, plus `source` for `SessionStart`, `trigger`
(`manual`/`auto`) for `PreCompact`, `threshold` plus rounded
`used_percent` for `ContextThreshold`, and `tool_name` plus `tool_input`
for the tool events, with bounded `tool_response` added for the Post
events, `prompt` for `UserPromptSubmit`, `stop_hook_active` for
`Stop`/`SubagentStop`, `kind` plus a redacted generic `message` for
`Notification`, and `reason` for `SessionEnd`. `PermissionRequest`
`tool_input` is sanitized like the tool events. `tool_input` is the runner's event projection (the log-hidden
`view_image` path already redacted) passed through
`SecretsRedactor.redactMap`, which hides opaque values under sensitive
field names (`api_key`, `token`, `password`, `Authorization`, …) as well
as secret-shaped strings; `tool_response` passes through
`SecretsRedactor.redact` and is bounded to the combined-output cap.
Working directory is
the canonical workspace folder when it exists, otherwise the user's home
folder; without either, the hook is skipped with one warning.

Execution reuses the shell launcher and process-tree ownership of shell tools:
Windows uses the ASCII gate plus UTF-8 payload, POSIX uses the shell's process
group, and cancellation/timeout terminate the whole process tree. Stdin is
closed after the JSON object. Stderr is drained and ignored.

The environment is built by `ProcessEnvironmentPolicy` with
`ChildProcessPurpose.hook`: the inherited Direct Developer environment minus
the credentials Sanad reads itself (`envApiKeyName` names, `LLM_API_KEY`,
`SERPER_API_KEY`, case-insensitive), with request overrides and user secrets
unavailable. It also sets non-interactive Git/SSH prompt guards. The command is
launched with `includeParentEnvironment: false`.

Stdout is decoded as UTF-8 with malformed bytes allowed and captured up to the
runner limit. A command that exceeds the limit while emitting JSON, or exits
nonzero, times out, is cancelled, or fails to start returns a failed result
without text and logs one warning containing no output, stderr, or secret
values. A zero-exit command whose trimmed stdout is empty adds nothing. If
trimmed stdout starts with `{`, it is decoded as JSON: an object's string
`hookSpecificOutput.additionalContext` (trimmed) is used, and any other parsed
object yields no output. Invalid JSON beginning with `{` falls back to plain
text. All other stdout is used as trimmed plain text.

`HookCommandResult` also carries the natural `exitCode`, bounded stderr
(50,000 characters, never logged), the JSON `additionalContext`
(distinguishing it from plain text, which PreToolUse ignores),
`permissionDecision`/`permissionDecisionReason` when present, and the
top-level JSON `decision`/`decisionReason` the Stop seats read. Only the
PreToolUse seat reads the permission fields; only the Stop seats read the
top-level decision fields and the exit-2 stderr.

## 5. Machine entry, model projection, and wire protocol

A non-empty result becomes one `Message` with `role: user` on the wire but
marked as machine origin, never as a user input:

- `message_id: hook:<uuid>`
- `origin_kind: hook`
- `hook_event: SessionStart | ContextThreshold | UserPromptSubmit | Stop |
  SubagentStop`
- `hook_source: startup | resume | compact`, or the threshold percentage as a
  string for `ContextThreshold` (which also carries `hook_threshold` as an
  integer for the restart derivation)
- `received_at` UTC ISO-8601, and `replay_eligible` false on the durable
  identity projection.

The entry is appended and saved through the runner's own
`appendMachineEntry` path. `MessageHistoryIdentity.isMachineOrigin` covers
both `background_result` and `hook`; `isRootUser`, terminal-assistant next-row
classification, root/last-user lookups, route-notch lookups, title/search/fork
roots, and history summary user counts exclude machine rows. Machine rows still
count in `messageCount` and in the timeline. A hook row has no `input_kind`; it
is never a root or last user, does not change title, search, unread state, or
notifications, and does not affect the user-message count. Compaction selection
applies the same machine-entry rule: a hook row is never the newest retained
exchange, never pairs as the user row of a retained assistant message, and
never establishes continuity anchors such as `goal:`. The hook runs again
after every compaction, so older hook text needs no retention.

Model projection (`RunnerContextProjector.wrapMachineOriginForModel`) treats
hook output as user-configured context: it prepends the neutral label
`[SessionStart hook output]` or `[SessionStart hook output: <source>]` (never
the untrusted tool-output wrapper used for background results). The durable row
keeps the plain output text for display and replay.

Delivery has two equivalent representations sharing the same `message_id`,
`origin_kind`, `hook_event`, `hook_source`, and `received_at`:

- **Live canonical event:** `CanonicalEventTypes.hookOutput` (`hook_output`)
  published after the entry is saved, with payload:
  ```json
  {
    "content": "...",
    "timestamp": "...",
    "message_id": "hook:<uuid>",
    "history_status": "active",
    "replay_eligible": false,
    "origin_kind": "hook",
    "hook_event": "SessionStart",
    "hook_source": "resume",
    "metadata": {
      "message_id": "hook:<uuid>",
      "origin_kind": "hook",
      "hook_event": "SessionStart",
      "hook_source": "resume",
      "received_at": "..."
    }
  }
  ```
- **History projection:** `SessionHistoryProjector` emits the user-role row
  with `type: hook_output` and the same metadata, so live, reload, reconnect,
  and second-device views fold into one canonical entry. An older Client that
  does not know `hook_output` ignores it and never renders a user bubble.

On the Client, `UnifiedDeviceMapper` maps `hook_output` (and legacy user rows
whose metadata has `origin_kind: hook`) to an informational event with the
durable message id, and `EventTile` draws it with `HookOutputEventTile` using the
ordinary finished tool-row parts: `Icons.phishing_rounded` in the tool icon size
and colour, the localized `Hook: SessionStart` title with the source suffix as
muted detail, and no timer, status mark, extra control, or end-side item. Expanding reveals the plain output as selectable text
in `ToolRowExpandedBox`. The row stays standalone between tool groups with no
background controls. The Client adds `hook_output` to the streaming event types
so a live delivery reaches an open conversation.
