---
title: "معمارية تشغيل الوكيل المحلي"
description: "تصميم محرك تشغيل الوكيل (sanad-agent) وتركيب موجه النظام (System Prompt) للـ KV-Cache والتأمين الأمني."
---

# معمارية تشغيل الوكيل المحلي | Local Agent Runtime & Prompt Assembly Spec

This document details the internal runtime architecture of the Dart-based `sanad-agent` local daemon, including its prompt assembly mechanics, security gates, and environment-adaptive execution layer.

---

## 1. System Prompt Assembly (Three-Tier Model)

To maximize Large Language Model (LLM) processing efficiency, `sanad-agent` organizes its system prompt structure into three distinct tiers. This layout aligns with **KV-cache / Prefix-cache** mechanisms in modern LLM providers (e.g. Anthropic, OpenAI, local engines like Ollama).

By placing static instruction blocks at the top and highly volatile contents at the bottom, the API gateway can reuse cached prefix evaluations across sequential chat turns, significantly lowering latency and cost.

```
┌────────────────────────────────────────────────────────────┐
│                        STABLE TIER                         │
│   (Agent identity, SOUL.md, Persona, Environment hints)   │
│   • Changes: Never during a session                        │
├────────────────────────────────────────────────────────────┤
│                       CONTEXT TIER                         │
│   (Workspace path, local AGENTS.md laws, loaded skills)    │
│   • Changes: Only on workspace switch                      │
├────────────────────────────────────────────────────────────┤
│                       VOLATILE TIER                        │
│   (Date-only timestamp, session metadata, memory snapshot) │
│   • Changes: Every turn                                    │
└────────────────────────────────────────────────────────────┘
```

### 1.1. Stable Tier (Persona & Soul)
- **Identity Resolution:** Resolved via `AgentContextAssembler`. Callers do not need to inject a system message manually.
- **Soul Customization:** Lazily loads `~/.sanad/SOUL.md` on the first invocation. If missing, it falls back to a default helpful coding persona.
- **Prompt Injection Security Gate:** Before loading `SOUL.md` or workspace text, the runtime runs a sanitization check searching for common injection phrases (e.g., `ignore previous instructions`, `system prompt override`). If detected, the block is discarded and replaced with a warning flag.
- **Length Truncation:** To protect token budgets, if a custom Soul file exceeds the 20,000 character limit, it undergoes **Head+Tail Truncation** (preserving 70% head and 30% tail with a middle marker) rather than a simple hard cut.

### 1.2. Context Tier (Local Laws & Skills)
- **Workspace Ingestion:** Managed via `RuntimeContextBuilder`. Reads root `AGENTS.md` and child directory laws inside the targeted folder structure.
- **Instruction budgets:** Restricts total character limits. If files exceed limits, head+tail truncation isolates the middle part, preserving directory constraints and skill summaries.
- **No Volatile Variables:** The context builder must not include time stamps or turn indices, ensuring the assembled block remains byte-identical between messages.

### 1.3. Volatile Tier (Turn Metadata & Memory)
- **Date-Only Precision:** To prevent cache misses on every minute, the system time is formatted as a date-only stamp (`YYYY-MM-DD`). The single date line reads `Date: YYYY-MM-DD (zone: <zone>)`: the date is taken in the schedule timezone (`SCHEDULE_TIMEZONE`, default `local`, resolved by the same zone rules as scheduling) and labelled with that zone, and an unsupported configured value falls back to `local` instead of failing assembly (Task 112b).
- **Active Metadata:** Includes the current `session_id`, `model_name`, and `provider`.
- **Short-Term Memory:** Stashes localized context and history keys extracted from the database or state repositories.

### 1.4. Provider usage snapshots

`MetricsTracker` keeps accumulated usage for internal turn-level accounting and a
separate latest-invocation view for presentation. The latest view is replaced
whenever a provider response carries usage. It normalizes provider aliases but
does not infer absent totals, retain fields from an older invocation, or combine
values across tool rounds.

After a model invocation completes, `AgentRunner` creates one immutable
`context_usage` projection for its model step. `SessionTurnExecutor` persists
that projection on the matching assistant message and in session metadata, then
sends it with the eligible tool-use or terminal event. Context occupancy uses
the provider-reported input value and the exact active model's context-window
limit. Cached input remains an independent provider-reported value and is not
used to rewrite any other field.

### 1.5. Session history startup path

`AgentRunner` remains factory-scoped per run; it is not a daemon-wide singleton.
`SessionManager` may seed a new runner from one of at most eight recently used
history snapshots. Each snapshot is keyed by session id and the authoritative
`history_revision`: a matching revision refreshes its LRU position, while any
mismatch reloads active history from SQLite. Semantic replacement, aggregate
transaction writes, and deletion invalidate the local projection. Ordinary root
input uses the database append operation and updates the runner-owned list with
the returned canonical message rather than reloading and comparing the full
prefix before the first provider request.

Turn admission never reads full history for identity checks.
`SessionTurnExecutor._findDurableMessage` and `_findLatestDurableTurnId` resolve
through bounded single-row lookups owned by `SessionMessageRepository`
(`latestActiveDurableMessage` for a matching active turn by `requestId` or
`runId`, `latestActiveTurnId` for the newest active turn id) delegated through
`SessionDB` and `SessionManager`, instead of decoding the session's active
message list. `latestActiveTurnId` lets SQL pick the newest qualifying row but
decodes the identity through `MessageHistoryIdentity.fromRow`, because
`json_extract` maps JSON booleans to `1`/`0` while the legacy reader used Dart
string form (`true`/`false`). `LIMIT 1` bounds returned rows and Dart decoding,
not SQLite scan work: a fresh request id miss can still scan the session's
active rows and parse their JSON to filter role and identity. The trace
`find_durable_message` and `post_commit_lookup` markers report the bounded
result row count (0 or 1).

The `session_history` envelope derives session/fork identity, title, metadata,
and cursor/revision propagation from the metadata-only session record
(`getSessionRecord`) plus the bounded history page read; the envelope path never
hydrates full session history through `getSession`. History snapshot reuse and
revision validation for turn execution are unchanged and remain owned by
`SessionManager`.

---

## 2. Environment Adaptability (`EnvironmentHints`)

The daemon runs natively across Windows, macOS, Linux, and WSL (Windows Subsystem for Linux). It uses a dynamic supervisor (`EnvironmentHints`) to adjust execution behaviors.

### 2.1. WSL (Windows Subsystem for Linux) Detection
- **Detection Method:** Inspects environment variables (`WSL_DISTRO_NAME`, `WSL_INTEROP`) or reads `/proc/version`.
- **Path Translation:** Translates path targets between the Windows host (e.g. `C:\Users\username\...`) and the WSL mount system (e.g. `/mnt/c/Users/username/...`).

### 2.2. Windows Native Shell Guidance
- **Shell Rule:** On native Windows, terminal tool executions route through the native Command Prompt interpreter (`cmd.exe`). Unix-like hosts continue to use `sh`.
- **Command Resolution:** Windows commands use normal `PATHEXT` lookup, so globally installed batch launchers such as `fvm.bat` can be invoked as `fvm`. Commands execute from a temporary batch wrapper so nested quotes reach `cmd.exe` unchanged.
- **System PATH Refresh:** Before a Windows `shell_execute` or STDIO MCP child starts, the daemon resolves the current Machine and User `Path` registry values through the shared Pure-Dart `sanad_windows_path` package. One process-wide resolver caches both success and fallback for five minutes and coalesces concurrent asynchronous reads. Environment-key matching is case-insensitive, the child receives one canonical `PATH` entry, explicit MCP-server PATH configuration remains authoritative, and the value is never logged or sent over a gateway. Non-Windows launch environments keep their `PATH` unchanged. Before any `shell_execute` child starts, `ProcessEnvironmentPolicy` removes Sanad-owned credentials from the inherited environment and rejects protected overrides; see [Execution Trust and Permission Authority](execution_trust_and_permission_authority.md).
- **Syntax Adjustments:** The runtime prompt tells the model to use cmd syntax and native Windows paths. It does not advertise PowerShell cmdlets or POSIX-only shell syntax on native Windows.

---

## 3. Tool Discovery and MCP Architecture

`sanad-agent` hosts its own local tool execution registry and integrates with the Model Context Protocol (MCP) to access external modules.

```
                     ┌───────────────────────┐
                     │   Agent Loop Runner   │
                     └───────────┬───────────┘
                                 │
                     ┌───────────▼───────────┐
                     │ Local Tool Registry   │
                     └─────┬───────────┬─────┘
                           │           │
         ┌─────────────────▼─┐       ┌─▼─────────────────┐
         │ Built-in Commands │       │    MCP Clients    │
         │ (Files, Terminal) │       │ (SQLite, Git, etc)│
         └───────────────────┘       └───────────────────┘
```

- **Runtime Query Interface:** The client requests tool specs and folder structures directly from the daemon via Socket.IO endpoints (e.g. `browse_workspace_tree`). The client is treated as a presentation layer and does not read local folders or parse `.agent/skills/` configurations itself.
- **Workspace Tools:** `LocalRuntimeCatalog` assembles per-turn workspace tools from dedicated handlers in `agent/lib/capabilities/runtime/workspace_tools/`:
  - `file_read`, `file_write`, `file_edit`, `search_glob`, `search_grep`, and `shell_execute` each run from their own handler class. `file_edit` supports single find-and-replace (`old_string`/`new_string`) as well as atomic multi-chunk replacements (`edits`) applied in reverse order to preserve preceding text offsets. Multi-chunk results include `numEdits` and `editStartLines` (per-chunk start lines matching the `---`-separated hunks in the emitted `patch`) for correct diff positioning in clients.
  - `search_grep` normalizes regex alternation patterns so both grep-style escaped pipes (`\|`) and raw pipes (`|`) are treated as regex alternation. The `glob` parameter uses `grep -r --include` semantics: it matches both full relative paths and basenames, and expands brace alternatives such as `*.{dart,ts}`. Malformed regex patterns fall back to literal search.
  - Workspace search tools are `restartReplaySafe` since they are read-only.
- **Offline / Local Engine Support:** The daemon operates fully in offline environments when paired with local LLM engines (Ollama, LM Studio, or llama.cpp). Tool execution and wizard validation connect via fast HTTP version checks to avoid trigger-happy timeouts caused by local GPU/VRAM spin-up latency.
- **Wizard Setup:** The configuration wizard cleans imported API keys of common non-ASCII characters or smart quotes (which crash standard HTTP client headers) and uses arrow-key selection to discover models.

## 4. Provider Instance Routing (Plan 29)

The runtime resolves the LLM adapter from a `RouteSignature` keyed by
`provider_instance_id` (UUID). The routing contract is **fail-closed**:

- A turn/session may carry an explicit `provider_instance_id`. The runtime looks
  up that instance by UUID and throws a clear error if it is missing — there is
  **no fallback to OpenAI or any other provider** (criterion 13).
- When no instance id is supplied, the runtime uses the **default instance only**
  (`ProviderInstanceRepository.findDefault()`). It does **not** fall back to the
  first repository row. A missing default produces a clear "no default provider
  instance is set" error rather than silently routing through an unrelated
  account (criterion 24).
- Each instance gets its own cached adapter; two instances of the same template
  never share a credential or adapter. Invalidation is per-instance after an
  edit, so editing one account never disturbs the others.
- The reserved `custom` template is still routed by the persisted instance
  protocol. A custom instance saved as `anthropic_compatible` must build an
  Anthropic-shaped adapter/profile end-to-end (`/messages`, `x-api-key`,
  Anthropic model normalization) instead of falling back to the template's
  default OpenAI-style API mode.
- `status == 'ready'` means credential + endpoint + model are all resolved. A
  credential-only change (OAuth token saved, API key replaced) does **not** mark
  an instance ready until a model is also selected (`markReadyIfComplete`).

---

## 5. Durable Work State Machine & Restart Restoration (Plan 30)

### Authoritative Run Ownership

Every live session turn has an internal monotonically increasing `generation`,
one immutable `run_id`, and the exact durable `work_item_id` claimed for that
turn. `ActiveRun` (`active_run.dart`, re-exported by `session_turn_executor.dart`)
is the ownership token: a turn callback
may broadcast output or mutate queue, durable execution, recovery, or busy
state only while that exact object is still the current non-invalidated owner
and its generation matches the session's latest generation. Looking up the
current run by `session_id` is not sufficient to authorize a callback produced
by an older request.

Stop invalidates A synchronously before awaiting stream cancellation. Work that
already belonged to A is cleared before that await; a message B received during
the await is therefore preserved in the next FIFO generation. A's `finally` is
not allowed to release or drain B. Provider HTTP cancellation is only a resource
optimization: late provider completion remains safe because chunk, reasoning,
tool, final, error, checkpoint, and recovery transitions pass the same run
ownership gate.

Conversation title generation is an admission-time metadata job, not provider
turn output, and it is never a post-terminal one. A new session is created with
an automatic first-message snippet persisted as `title_status = pending`: the
eager client creation command carries its visible snippet with
`title_is_placeholder = true` so it does not become an explicit title
accidentally, and an omitted or false marker keeps a supplied title explicit and
final for backward compatibility. Manually renamed, generated, and legacy titles
are also `final`; fork children and named schedules start `final` and are never
regenerated, while an unnamed schedule-created conversation starts `pending`
with a derived placeholder and may be titled. The placeholder is published to
every client before anything else and is the only name the conversation needs
while the model title is missing.

The model upgrade starts on the admitted turn's first stream signal — its first
content chunk, tool event, or thought/reasoning delta — deferred off stream
delivery to a microtask, once the turn's own provider request is already in
flight, so the turn queues first on a shared rate-limit permit, and runs
concurrently with the turn. It is started once per turn with `unawaited` from
`SessionTurnExecutor`, so title work can never delay the turn, terminal
delivery, cleanup, or queue drain, and a long tool-heavy turn no longer holds
the conversation under its placeholder for the whole turn. A resumed turn
starts none; any non-resumed admitted user-role turn on a still-pending session
— including a drained queued user turn or a schedule dispatch — starts or
upgrades one, while a fork child, named schedule, or already-final title starts
none.

The input is the user's opening message alone. When that message carries no
text, the input is an attachment preview built from each attachment's safe
basename and kind; the Agent-local filesystem reference is never read, so no
path can become a title. A bare greeting is not a nameable request: it makes no
provider request, keeps its predictable provisional (placeholder) title, and
stays `pending` so a later substantive message can upgrade it. `TitleService`
asks for 3–7 words in the user's own language and takes a JSON-only reply
(`{"title": "..."}`), accepting a fenced or prose-prefixed object and falling
back to the first line of prose. Every opening brace is tried in turn so a brace
in the preamble cannot hide the JSON object after it, and a prose line with a
title label (`Here is a title for this conversation: ...`) is stripped to the
labelled text when the line opens with a lead-in (`Here's`, `Here is`, `This
is`, `That is`, `It is`, `Below is`, `The following is`, or `The title is`),
with an empty remainder rejected; a real title that merely mentions a title
label (`Fix the title: update README`) stays whole. Answer-shaped output above
about twelve words, an echo of the prompt's own examples, and an unparseable
structured fragment are all rejected; an echo is accepted only when the user's
own opener says exactly that text. A rejected or empty reply is never written,
so the placeholder stays eligible rather than being finalized under a guessed
name. The request keeps the 30-second Future timeout and the 80-character
storage cap. Its thinking plan comes from the route's own catalogue: the off
option when one exists, otherwise the lowest ladder level the route supports,
resolved through `RouteCapabilityResolver` — never a model-name table. The
output bound is 500 tokens only when thinking is provably off for the request;
whenever thinking may run (lowest level, a token-budget directive, or no
catalogue evidence behind the provider default) the bound leaves reasoning
room (4096, or the budget plus 1024), because thinking tokens count against
the same ceiling and a small bound can return reasoning with no text at all.
When a reply nevertheless carries reasoning but no text (or ends at the length
cut), the same attempt retries once with thinking switched off in a form the
route's codec carries (the catalogue's own off option, else the off sibling of
the directive family just sent — never when thinking was already off) under a roomy
bound, inside the one charged gate attempt. The opener bound and the storage cap
truncate without splitting a surrogate pair. If a structured HTTP 400 response
explicitly rejects the protocol's output-token field, the service records that
capability for the route (provider instance, model, and protocol) so it
survives a fresh per-request adapter wrapper, and retries once without the
optional bound; unrelated HTTP errors do not retry.

The title request always stays on the session's own provider route: a session's
persisted provider instance and model are authoritative, and a row carrying
that metadata never falls back to the live completed-turn signature when the
persisted route fails to resolve — a deleted instance or failed adapter build
is no route. The live completed-turn signature is a fallback only for a row
missing provider or model metadata. The route is built by
`AgentRuntimeService.titleAdapterFor`: the cached provider adapter wrapped in
the same per-instance `ProviderRateLimiter` permit the turn uses, so a title can
never jump ahead of the turn's own request, but deliberately carrying neither
the turn's cancellation token nor its runtime-notice callback, so a background
request cannot be cancelled by the turn or publish notices for the turn it runs
beside. Each title request owns a title-scoped `RunCancellationScope` passed
through
`LLMRequestOptions.cancellationScope`: the request timeout cancels that scope,
which closes the limiter waiter before it can acquire a slot and blocks any
post-grant send, so a timed-out title can never take a ghost rate-limit permit
or send a late request; the scope is also closed on every other exit.
`AgentRuntimeService.defaultAdapter` is never used, because a default provider
instance does not own another session's model and would answer with a
model-not-found error. A session whose own route cannot be resolved (no
persisted provider instance, a deleted instance, or a failed adapter build) is
skipped without any provider request, and its title stays `pending`.

The write is one SQLite compare-and-set requiring both the captured placeholder
and `pending` status, so a manual rename, deletion, or newer winner prevents
both the mutation and the `session_updated` event. The per-session in-flight
guard and bounded attempt budget live in one in-memory `TitleAttemptGate` owned
by `TitleService` and shared by the live refresher and startup recovery, so the
two never race one session or spend more than one budget. An accounting entry
exists only for a session that was actually charged an attempt (a provider was
actually attempted; greetings, missing input, and unresolved routes charge
nothing), is pruned when solved, and is bounded at 512 entries. At the bound
the oldest tracked entry is evicted to make room: eviction drops that session's
entry and resets its counted attempts and recorded timeout provider, so the
three-attempt ceiling is per retained entry, not an absolute process-wide cap.
A provider that already consumed this
session's full timeout budget is not asked again while the session's route
resolves to that same provider — compared against the provider the attempt
would actually resolve to, not the bare session row, so a route that falls back
to the live signature is still recognized; a changed route is a new question.
This accounting is in memory only: it is not durable state and a restart simply
starts a fresh budget for a session that is still pending.

Daemon startup scans pending sessions and restarts interrupted title work from
the first persisted user message alone — text, or the attachment preview when
that opener is attachment-only — because a first-message-triggered title no
longer guarantees a persisted user + assistant exchange. Recovery never invents
a title: a session without a usable opener, without its own route, or whose
opener is a bare greeting keeps its placeholder and its `pending` status, and a
`final` title is never regenerated. Recovery skips only work owned by a live
turn (`running` or `resuming`); `waiting` and `blocked` work has no live turn
and is recovered, and the shared gate keeps recovery from racing a live title
attempt and spends one retained three-attempt budget across recovery passes
(eviction resets it). Hydration
delivers recovered titles without requiring the pre-restart transport
connection; durable compare-and-set remains the cross-restart winner authority.

`RuntimeRecoveryService` scopes cancellation tokens and stopped reasons by
`session_id + run_id`, while retaining the latest run identity as a tombstone.
Consequently a late retry, failure, or notice from A cannot replace B's recovery
state, and B cannot erase the stopped reason that A needs to exit its own retry
loop. `AgentRunner` receives the orchestrator-owned run id once and preserves it
across provider retries, tool continuations, and recursive model calls.
`RecoveryResumeScheduler` owns when a waiting turn may be woken: the cancelable
retry wait (exact UTC deadline, no jitter on a validated provider reset, UTC
recheck and later-hold recheck on fire) and the restored auto-resume timers
(bound to the scheduled run, request and deadline, claiming an overdue wait
once through the durable work-ownership check). `RecoveryNoticeCopy` owns the
default notice title, message and action policy derived from the failure
reason. `RuntimeNoticePublisher` owns delivery of one notice: the daemon log
line, the transport-safe payload (execution revision and reason override
included), the durable mirror, and dispatch to the attached sink. A standalone
compaction is attributed explicitly by the reservation id (`compactionId`)
carried by its cancellation scope. A missing work item is not a compaction
marker, so a run-scoped turn wait keeps the session's stop token.

Temporary provider failures (`overloaded`, `providerUnavailable`, `timeout`,
`networkError`) retry through one bounded ladder owned by
`TransientRetryLadder`: five retries after 15/30/60/60/60 seconds, with no
jitter. Automatic failover is decided first, before the ladder, and the retry
count belongs to the provider that failed. The ladder owns the wait: a provider
`Retry-After` is honored only when it is longer than the ladder step. Rate
limits and usage windows keep their own reset/cooldown waits, permanent classes
never retry, and an unavailable model gets one automatic retry before the turn
parks with its buttons. A runner with no durable work item, run and generation
ownership (a delegated tool run) parks at once instead of waiting a ladder it
cannot claim.

A new message sent during a ladder-governed wait replaces it instead of queueing
behind it: `BlockedRequestReplacementCoordinator` commits one transaction that
cancels the waiting request, deletes its notice and continuation checkpoint, and
enqueues the new message at the FIFO head, then stops the live waiting run and
drains the queue, so the replacement starts ahead of messages queued before the
failure (they follow in their own order) and the old request can never answer
after the new turn starts. Only an ordinary (`auto`) message does this: an
explicit `queue` intent or scheduled dispatch keeps queueing behind the wait,
and a parked blocked request keeps O2a (prequeued messages first). Usage-window
and rate-limit holds are excluded and keep wake-and-resume, and a rolled-back
settlement refuses the Send rather than waking the wait it could not replace.
The countdown and the message race on the same durable owner: the countdown's
claim moves waiting to resuming first and the message then queues behind it,
while a message that settles first leaves the resumed claim nothing to start,
so exactly one turn runs first.

The notice's `retry_attempt`/`retry_budget` count the automatic retries received
(the first request is not a retry), and a restored waiting notice keeps its
`resume_at` and counters so a restart continues the bound instead of restarting
it. `provider_message` carries the card body without the English retry sentence
appended to `message`, so a Client can write that sentence in the interface
language; `message` is unchanged for the CLI, an old Client and saved rows.
The temporary ladder is seeded once on an automatic resume and dropped for
any other class: a usage-window or rate-limit wait, a manual Retry, a new
message or a model-not-found failure starts at zero.

An empty provider reply—no text, no tool call, no media answer, no tool result,
and neither supplied provider state nor a terminal refusal classification—
can trigger up to two immediate provider requests in the same turn. Each uses
normal context projection, including pre-execution plugins, and retains any
one-shot leak corrective instruction. The projected payload may change, but
an empty-reply repeat does not add a user message or rerun a completed tool.
A clean stream with no events counts as empty. The empty reply is never stored;
reasoning deltas already streamed still reach the Client, and its usage still
counts toward the turn totals. `ResponseContinuationCoordinator` owns that bounded allowance and
the shared media/provider-state check used by both retry and persistence. A
reply with text or a tool call resets the next request's allowance, and Stop,
restart drain, and provider waits still apply to repeats. When the third empty
reply exhausts it, the turn parks on the ordinary retryable failure card
(reason `emptyReply`, wire `empty_reply`, blocked, Retry only) with no second
waiting ladder and no automatic failover; Retry and `sanad session retry`
resume at the last provider step without resending the user message or
rerunning completed tools. An empty `length` reply shares the incomplete
continuation budget, and an empty reply after that budget also ends on the
failure card. A system-started turn repeats the same way but ends quietly
without a card.

To achieve runtime hardening and durable state, the local agent daemon uses SQLite as a first-class state machine:

### 5.1. Session Work Items Table
Every execution turn is represented by a record in the `session_work_items` table. It tracks states (`queued`, `running`, `waiting`, `blocked`, `resuming`, `completed`, `cancelled`) and contains continuation checkpoints (cached tool execution outputs plus per-tool replay-safety metadata). A partial unique index ensures at most one active execution per session, and the repository enforces an explicit transition graph instead of allowing arbitrary `fromState == current row` updates. The persisted payload is always redacted before storage so request metadata, bearer tokens, and tool arguments/results cannot leak raw secrets into SQLite.

`SessionExecutionStateCoordinator` atomically derives the authoritative
`session_execution_snapshots` row from those work items. An active item takes
priority over queued followers; otherwise the oldest queued item represents the
aggregate. Normal queue claims enter `running`, restored/retry claims enter
`resuming`, and terminal completion returns to `queued` when followers remain
instead of reporting a false `idle`. Clearing a runtime recovery notice is
independent and never changes the execution snapshot.

Stop records `stopping` before awaiting provider cancellation and captures the
then-owned work item IDs. Completion cancels only that captured set. Work that
arrives while cancellation is pending belongs to a newer generation and remains
queued or becomes active after recomputation. Success, error, checkpoint, and
recovery callbacks carry the captured `work_item_id`; they never rediscover an
owner with a session-wide active-item lookup. The generation gate and durable
owner check together make stale terminal callbacks harmless.

Terminal delivery is commit-gated. Before streaming, the claimed work item is
bound to the exact `run_id + generation`. When the model stream finishes,
`SessionExecutionStateCoordinator` is the single owner that revalidates
`session_id + work_item_id + run_id + generation`, idempotently records the
assistant result, and performs `running|resuming -> completed` in one SQLite
transaction. `SessionTurnExecutor` may emit the final transport event only
after that owner returns `committed`. A `stale_owner` or
`recovery_owns_state` result is silent; it cannot produce a final answer or a
follow-on error. The unstamped durable reply still hydrates from history as a
`final_answer` when it ends its turn (session-scoped terminal classification,
Task 111). A persistence failure produces one controlled error before
any final and leaves the work item non-terminal for restart recovery.

`waiting -> completed` and `blocked -> completed` remain forbidden. If
recovery wins before terminal commit, it retains the durable state and the
completed stream content is not tagged as a committed terminal result. The
same rule prevents an older generation from closing or delivering the result
of a newer work item.

Message admission is also database-owned. The active-work read and the choice
between a new `running` item and a `queued` follower occur in one transaction;
the partial unique active-work index remains the final invariant and removes
any need for artificial active-row ordering. In-memory busy/suspended maps are
only projections: `running`, `resuming`, `waiting`, or `blocked` durable work
also makes the session busy. If another connection wins the active-row race,
admission retries as queued rather than exposing a SQLite uniqueness error.

An idle Send with a text or attachment root commits its running work item, the
root user row, and any staged attachment claim in that same admission
transaction, then publishes the canonical user-message echo before runner
construction, preparation, and provider execution. The stored root carries the
running item's effective request id, including the generated id when the Send
omits an optional one, so restart recovery matches the row instead of appending
a duplicate. The turn reuses that root row by identity, appends nothing, saves
no extra history, and notifies plugins once at dispatch; only the admitted
running work item carries `root_precommitted: true` in its persisted
`eventMetadata` (stamped inside the admission transaction once the root
commits), never the input event, so a Send that queues behind another owner
cannot suppress its later live echo after restart. The stored row itself stays
unflagged. An existing durable root
without a work item is reused without a second plugin notification. A
root-store or attachment failure rolls back ownership, the row, and the echo,
invalidates any optimistic history snapshot, and surfaces the failure for
retry. Runner construction happens inside `SessionTurnExecutor.runTurn`'s
existing try/catch: a construction failure keeps the visible root, cancels the
owned work item, and closes the turn with the existing typed `turn_failed`
response. Stop while preparation is held leaves the stored root in place, sends
no model request, and emits the ordinary stopped outcome. Right before the
first model request, the executor checks run ownership, the session row, and
the running/resuming work item once; a conversation deleted during preparation
ends quietly like a stopped turn with no provider request and no error
response. The released provider request bytes
remain pinned to the pre-change main baseline in
`agent/test/interfaces/runtime/fixtures/idle_send_request_main_baseline.json`
by `agent/test/interfaces/runtime/idle_send_root_before_preparation_test.dart`.
That test pins skill discovery to its harness temp home (only the seeded
workspace skill), so the pinned bytes never depend on skills installed under
the developer's real home.
An unexpected platform command Future is contained by `GatewayManager`, which
returns one controlled command error while keeping the daemon event loop live.
During Stop, an expected recovery transition surfaced by stream cancellation is
contained inside `SessionRunOrchestrator`; Stop remains authoritative and
continues cancelling durable work so the execution snapshot reaches `idle`
instead of remaining at `stopping`.

### 5.1.1. Authoritative queue and pending-steer ownership (Task 36)

`SessionRunOrchestrator` is the single admission classifier. Incoming message
commands carry `auto` or `queue` intent, not a client assertion that a steer or
queue already exists. The orchestrator reads the execution snapshot and the
current `ActiveRun` together:

- `auto` targets the exact `ActiveRun.agentRunner` only while its owner remains
  `running` or `resuming`, has not begun Stop, and still matches the session,
  run id, and generation.
- `auto` becomes a normal turn if the old run ended before admission.
- `queue` remains FIFO behind older non-terminal work but becomes a normal turn
  if no predecessor remains.
- waiting, blocked, queued, and stopping projections are not steerable runners.

The raw user `request_id` survives every classification and mutation. Queue
promotion removes the durable queued work item and creates the pending-steer
record in one transaction before injection into the same active runner. Queue
delete likewise cancels only a still-queued item and recomputes the execution
snapshot atomically. Duplicate promotion/delete requests return the current
outcome and never execute text twice.

The durable pending-steer repository, rather than `SteerCoordinator`, owns
lifecycle truth. The coordinator remains an engine buffer keyed by request id
and exposes typed snapshot, cancellation, reservation, delivery, and Stop-drain
operations. It never opens the database. The runtime persists `pending` before
classification confirmation, then buffers it only after revalidating the run
owner.

Delivery reserves `pending -> delivering` with a compare-and-set transition.
Cancellation competes for `pending -> cancelled` at the same boundary, so one
operation wins. After the engine has incorporated the steer at a safe model
boundary and saved the correct history, the runtime may commit `delivered` and
publish its new revision. A history-save failure cannot publish delivered;
recovery retains the text for a later explicit outcome. Old run/generation
callbacks are silent and cannot deliver or cancel records belonging to a newer
owner.

Pending steers remain distinct from work items: they are additional user input
to one active turn, not parallel turns. Their timeline projection therefore
does not imply model delivery. History exposes delivered steering metadata,
while runtime hydration separately supplies still-pending records; clients
merge both by raw request id and latest revision. New delivery writes separate
`role: user` root rows (`input_kind: root_turn`, `delivery_mode: user_row`);
legacy embedded markers remain read-only compatible.

### 5.1.1.0. Attachment-bearing steers (Plan 622)

An ordinary admitted `think` carrying ordered `attachment_ids`, including an
attachment-only input, remains steer-actionable while an owned `running` or
`resuming` turn exists; explicit `steer`, `session.steer`, and `think` with
`mode: steer` commands never carry files. Pending admission persists the
ordered ids in `session_pending_steers.attachment_ids`, and queue promotion
copies them from the durable work item's `eventMetadata.payload.attachment_ids`.

Normal delivery through `SteerCoordinator` and atomic Send-now promotion through
`PendingSteerSendNowCoordinator` load the staged rows, claim them through
`AttachmentStore.claimAdmissionRows` / the root-row claim validator
(`steer_attachment_claim.dart`) inside the existing commit transaction, and
stamp `status = 'attached'` with the delivered root message id. Any missing,
mismatched, or reordered staged row rolls back the whole commit, leaves the
steer pending, and keeps the active turn answering; text-only steer semantics
are unchanged. The delivered row is Plan 566's ordinary `role: user`,
`input_kind: root_turn`, `replay_eligible: true` root carrying its attachments
in admitted order, and history projection returns `attachments` through the
existing user-row branch. The Send-now anchor work item also carries
`attachment_ids` in its `eventMetadata.payload`.

Active pending-steer records expose additive ordered public `attachments`
descriptors projected from their staged `user_attachments` rows without adding
a column or storing paths; snapshots, live lifecycle events, and history
hydration carry them so Clients render the pending bubble with the same
attachment grid before acceptance. The authenticated local and hosted media
routes resolve exact-session still-staged attachments by media id through
`AttachmentStore.findStagedAttachmentByMediaId` under existing scope and
digest checks.

The gateway refuses an explicit attachment-bearing steer once before
translation through `CanonicalToAgent.isAttachmentBearingSteer` and
`buildSteerAttachmentRefusal` in `protocol/steer_attachment_refusal.dart`:
`steer`, `session.steer`, or `think` + `mode: steer` with non-empty or invalid
`attachment_ids` emits one correlated `error` with code
`steer_attachments_unsupported` and mutates nothing. `SessionCommandOutcomePublisher.steerRefusalPayload` is the single
payload owner shared with the runtime `steer_only` rejection, and
`CanonicalToAgent.translate` keeps returning `null` as its fail-closed guard.

### 5.1.1.1. Atomic pending-steer send-now (Plan 566)

`SessionRunOrchestrator.sendPendingSteerNow` enters `SessionSendNowCoordinator`,
which serializes intents per session (never coalescing distinct request ids)
on `SessionStopCoordinator`'s shared per-session operation chain; pending-steer
cancel and full `requestStop` run on that same chain, so neither can interleave
while send-now is interrupting, promoting, or finalizing. The coordinator
delegates persistence to the transaction-aware
`PendingSteerSendNowCoordinator`. Before interrupting anything it resolves
receipt and target preconditions: exact retry returns the stored receipt,
reused `request_id` for another target returns `request_conflict`,
`delivering`/`delivered` returns `already_delivered`,
`cancelled`/`recovered` returns `already_cancelled`, unknown/other-session
targets return `not_found`, missing sessions return `session_not_found`, and a
runtime without persistence returns `pending_steer_unsupported`; all no-op and
error outcomes mutate nothing and write no receipt.

When promotion proceeds, `SessionStopCoordinator.interruptActiveTurn` interrupts
only the active turn: it removes buffered pending steers from the runner,
requests stop, clears recovery/notice/in-flight state, and waits for the run
stop, leaving ordinary FIFO queued work untouched and producing no stop-draft
recovery. When a recovered waiting/blocked session has no live `ActiveRun`,
interruption instead clears `_suspendedEvents`, aborts and clears the
`RuntimeRecoveryService` notice, deletes the persisted runtime notice and
suspended checkpoints, and still reports durable interrupted work so the
promotion path cancels waiting/blocked active items and publishes `stopped`.
`ToolTerminalizationService.prepareExecutingTools` prepares paired
`cancelled` / `user_stop` terminals for executing tool calls. One SQLite
transaction then commits those tool terminals, cancels active work items,
promotes **every** pending steer in `received_at ASC, request_id ASC` order into
its own `role: user`, `input_kind: root_turn`, `replay_eligible: true` root row
(reusing its admission-allocated `message_id`, allocating a fresh UUID when a
legacy row has null `message_id`, and retaining its own raw `request_id`) in one
batch turn sharing one fresh batch `turn_id`. Each root with ordered
`attachment_ids` claims its staged `user_attachments` rows in that same
transaction and fails the whole promotion on any mismatch, leaving pending and
staged rows intact. The first receipt-order row is the anchor that owns the
single matching queued work item, inserted ahead of older queued work using the
current session route snapshot text-only, and its work-item
`eventMetadata.payload` carries `attachment_ids`. Sibling rows remain durable
history in the shared batch turn and never dispatch separately. The transaction
stamps each promoted root with `root_precommitted: true` and its transaction
`history_revision`, recomputes the execution snapshot, cancels
queued sequence collisions, and stores the durable `(session_id, request_id)`
receipt. Any failure rolls the whole transaction back, leaving every pending
row retryable with `storage_unavailable` attributed to the same command
`request_id`. Restart reconciliation treats promoted rows as delivered history
and never re-sends them.

When promotion returns non-promoted after an interruption (including the
`storage_unavailable` rollback and an `already_delivered` race), `PendingSteerSendNowCoordinator.finalizeInterruption`
commits the prepared cancelled tool terminals, cancels the captured active work
items, and recomputes the execution snapshot in a separate transaction. If
cleanup hits an unexpected non-SQLite failure, it retries the minimal active-work
cancellation and snapshot recomputation in a fresh transaction and never leaves
busy/send-now guards stuck. The coordinator then publishes any committed
cancelled terminals, the reused `stopped` acknowledgement when work had been
interrupted, the finalization snapshot, the result, and releases
busy/send-now/active-run guards and drains queued work so a normal send or
same-`request_id` retry proceeds normally.

Only after commit does the coordinator publish: committed cancelled tool
terminals (`status: cancelled`, reason `user_stop`), the reused `stopped`
acknowledgement when an active turn or durable suspended recovery work was
interrupted, `session.pending_steer_changed` delivered updates carrying
`delivery_mode: user_row` and `send_now_request_id`, the promoted canonical
user rows in receipt order, `session.pending_steer_send_now_result`, the
committed execution snapshot, and then the single anchor-owned promoted batch
turn dispatch through queue drain. The pre-committed root rows are marked
`root_precommitted` so `SessionTurnExecutor`/`AgentRunner` suppress a duplicate
live user echo while still executing the exact committed batch roots.
`RunnerContextProjector` omits pending `root_precommitted` user rows from
model-facing history; at batch dispatch `AgentRunner` partitions the current
batch roots behind already-dispatched history in receipt order, clears the
current batch's markers, and saves that chronological history before building
the provider prompt. The single provider prompt therefore ends with every batch
root in receipt order, producing one model call and one assistant answer; legacy
promoted roots without a batch turn id keep singleton behavior. A flagged root
cannot outlive its queue ownership: when Stop, queued-message deletion,
recovery/rollback cleanup, or a work-item transition cancels or deletes the
batch's single promoted work item, `PrecommittedRootRelease` clears the batch's
`root_precommitted` markers in place on the persisted active root rows once no
member request id retains non-terminal work (preserving row ids and
chronological order) and bumps the session history revision once so cached
snapshots reload. Every later `commitUserMessage` also reconciles any leftover
flagged roots against durable non-terminal work items as a restart defense in
depth. Promoted work items run ahead of older queued normal work, and a second
serialized intent for the same target returns `already_delivered` without a
second interruption.

### 5.1.1.2. Separate steer rows (Plan 566)

Normal steers stay non-interrupting. `SteerCoordinator` no longer injects steer
text into a tool result for new writes: at the next valid post-tool boundary
(after the complete tool batch and before the next model request), it appends
each reserved steer as its own user message and commits the delivery through
`SessionExecutionStateCoordinator`/`PendingInputRepository` in one transaction,
rolling back the appended rows and releasing the reservation on failure. The
same transaction persists the delivered root row's `history_revision`, and
after the runner replaces its in-memory history with the committed list,
`SessionSteerAdmissionCoordinator` publishes the delivered
`session.pending_steer_changed` update followed by the canonical user row event
for that `delivery_mode: user_row` delivery (carrying `request_id`,
`message_id`, `turn_id`, `input_kind: root_turn`, `replay_eligible: true`,
`history_revision`, and any admitted attachments in order). An attachment
claim mismatch rolls back the whole steer transaction, keeps the steer pending,
and lets the active turn answer; text-only steers keep the same path without
attachments. The subsequent model boundary does not echo a duplicate
user row, and Clients keep the canonical row live without a history reload. A
late steer after the final model boundary appends a separate user row without
`steer: true` and supersedes the pre-steer terminal assistant projection.
`message_history_identity.dart` no longer stamps new steers as `steer`; legacy
`steer` rows and embedded tool-result markers remain readable, non-replayable,
and unmodified. Pre-existing pending rows with null `message_id` are never
backfilled: they cannot be targeted directly by send-now, but promotion of
another pending target allocates a fresh UUID for each such sibling row and
delivers it as an ordinary root row.

### 5.1.2. Stop barrier and draft recovery (Task 36)

Stop synchronously establishes its barrier before awaiting stream cancellation.
At that boundary it captures pending steers that have not won delivery and
queued work items that have not been claimed. It cancels captured inputs and any
non-terminal promoted batch work, leaving requests admitted after the barrier to
the next generation. Captured pending inputs retain receipt order, followed by
ordinary queued inputs in FIFO order; already-promoted batch roots are durable
history and excluded from recovered items while their non-terminal work is
still cancelled and their `root_precommitted` markers are released.

The resulting draft-recovery payload is durable and keyed by the Stop request
id. Each recovered item may carry an additive `attachments` array of the
still-staged files linked by its admission id (`attachment_id`, `media_id`,
`sha256`, `safe_name`, `mime_type`, `kind`, `byte_size`), ordered by
`created_at` then `attachment_id`; only `status = 'staged'` rows are offered,
text-only items omit the field, and recovered pending rows keep their
`attachment_ids`. `media_id` and `sha256` are emitted only while the configured
`AttachmentStore` still finds the staged payload; a payload removed at a
restart keeps the named descriptor without media identity so the owning client
never starts a doomed read. When present they let the owning client fetch the
same bytes through the existing attachment media route, which already serves
staged rows by media identity. Stop, `pending_delete`, `reconcileAfterRestart`,
and recovered-item append all read this metadata through
`recoveryAttachmentsForAdmission`; recovery never claims staged rows and never
resends input. It remains available after
transport loss or daemon restart until the initiating client acknowledges that
the recovered text was persisted to the session draft. Outcome replay and
acknowledgement are idempotent. The daemon never auto-sends recovered text, and
shared queue-clear broadcasts do not grant another client ownership of the
initiating client's local draft.

For an ordinary user Stop, the initiating client generates and durably retains
a random `recovery_owner_token` before sending the command. The daemon stores
that token as the outcome owner but never serializes it or `claimed_by` in a
`user_stop` payload. Only an acknowledgement presenting the same token can
clear the outcome, so knowledge of the broadcast Stop request id is
insufficient for another client to apply or discard the draft recovery.

The same durable recovery owner covers pending-steer deletion. The client first
persists and flushes a pending-delete owner marker, then sends
`session.pending_steer_cancel` with its command request id and that additive
`recovery_owner_token`. `StopDraftRecoveryCapture.capturePendingSteerDelete`
atomically cancels the pending steer and, only when the outcome is `cancelled`
with a non-empty token, stores `recovery_reason = pending_delete`, the cancel
command request id as `stop_request_id`, and one `pending_steer` item carrying
the deleted text; the daemon publishes `session.stop_draft_recovery` after
commit. Non-cancelled outcomes and token-less legacy commands write no outcome
and emit no event. A live run is not required: when the session has no active
turn, the pending row's own `run_id`/`generation` authorize the cancel, so a
waiting steer on a stopped session can still be deleted. Acknowledgement accepts
only the matching owner token, and
history redelivers an unacknowledged outcome until then. The owning client
applies it once to the target session's persisted draft through the
device-scoped recovery subscription (deduping by request id across restart),
even while another conversation or no conversation is selected, without
touching the current composer; `pending_delete` never clears queued messages.

At daemon startup, `PendingInputRepository.reconcileAfterRestart()` resolves
every durable `pending` or `delivering` steer before ordinary runtime restore.
A delivering record already present in saved history becomes `delivered`;
otherwise the record becomes `recovered` and a durable outcome is created with
`recovery_reason = daemon_restart` and `claim_required = true`. The initial
event and history hydration advertise only an item count.

`session.stop_recovery_claim` uses its `command_request_id` as the claimant.
The repository atomically assigns `claimed_by` first-writer-wins, and the bridge
returns recovered text only to the winning claim with `claim_required = false`
and the same `claimed_by`. This replaces the missing pre-restart socket owner
without broadcasting draft text to all clients. The client persists its claim
id before sending the command, so a client restart can still recognize its own
winning response. Draft flush precedes acknowledgement; acknowledgement clears
the durable text while retaining an idempotent timestamped outcome, and is
accepted only with the winning claimant id.

Stops without a Client owner token — CLI stop, `session.turn_replay`
Retry/Edit, and `session.runtime_stop` — capture their pre-barrier pending
steers and queued work under the same `daemon_restart` outcome with
`claim_required = true`, keyed by their stop request id (the replay command
request id for Retry/Edit); a first-writer claim applies the ordinary claim
flow, and a stop that captured no item writes no outcome. Retry/Edit still
replaces the targeted turn with the replay message alone, and recovered items
return to the composer rather than that replacement. A Client Stop with
`recovery_owner_token` stays `user_stop`.

Checkpoint metadata currently supports two explicit resume anchors:

- `initial_model_request`: resume from the persisted user message before any assistant/tool output is replayed.
- `after_tool_result`: resume from the history that already includes the assistant tool call plus tool results, trimming any partial duplicate assistant tail before the next model request.

Each checkpoint also records `resume_history_length`, `currentTurnStartIndex`, and the latest `currentModelRunId` so a restarted runner can rebuild the safe boundary without duplicating user echoes, tool results, or partial assistant output. Structured `completed_tool_outputs` persist the redacted `tool_call_id`, `tool_name`, tool `arguments`, `result`, `is_error`, and `sent_to_provider` flag for every completed call.

During a sequential tool batch, `resume_history_length` intentionally remains
at the earlier model-request boundary while the assistant message containing
the whole tool-call batch is already durable in conversation history. Explicit
manual Retry or Change Provider therefore restores that assistant batch before
repairing it. Results completed before interruption are reused, only started
unsafe calls with unknown completion receive a cause-neutral error result, and
calls that never started execute normally. The repaired history preserves the
original call order and contains exactly one tool result for every call before
the provider is invoked again. Automatic startup recovery does not enable this
manual repair and remains fail-closed for ambiguous unsafe execution.

Checkpoint completion state is per tool: each settled call records its
completed result and leaves `currently_executing_tools` immediately, so a
restarted runner reuses completed siblings and applies the applicable recovery
policy to unfinished calls: replay when permitted, otherwise record an unknown
outcome when authorized or remain blocked. The
aggregate batch guard and the tool-result history commit stay per group, so
history rows always land in original call order once the whole batch settles.
Live parallel non-media completion events follow each call's own checkpoint
write and may arrive in settlement order before the batch completes; media
completion stays deferred until the batch-guarded result is durable in history.

All user-facing restart entry points share this checkpoint-preserving path. `daemon` and `start` commands always launch a supervisor parent in source and compiled-executable deployments; no environment setting enables or disables it. The terminal restart trigger sends the same controlled `/restart` request used by developer tooling and waits for the daemon child to exit; the supervisor then starts a replacement. Forced child termination is only a bounded fallback when the endpoint cannot respond.

Exit status carries three distinct meanings, and each one owns a different outcome:

- A controlled refresh exits `0`, so the supervisor starts a replacement. Nothing about a restart depends on a signal.
- A permanent stop exits `123`, so the supervisor ends instead of restarting.
- A termination signal exits `128 + <signal number>` — `143` for `SIGTERM`, `130` for `SIGINT` — for both the daemon and the supervisor parent. A daemon that caught the signal and exited `0` would look like a requested clean stop to everything that waits on it: the macOS service plist keeps `KeepAlive { SuccessfulExit = false }`, so `launchd` would stop relaunching the Agent after a stray `SIGTERM`, and a shell would report success instead of a signal. The first signal owns the status, and a later one only repeats a stop that is already underway.

A terminal `Ctrl+C` reaches the whole foreground process group, so the daemon and its supervisor both see it. Only the daemon owns the Home's runtime record: it runs one bounded cleanup and exits, while the supervisor waits for that exit and then reports the same signal status. The same cleanup is the coordinator's pre-exit hook, so every managed exit covers it too: a `/shutdown` pause and a permanent stop both exit `123` the same way, and a controlled refresh (`0`) removes the outgoing record before its successor publishes a new one when it binds — removal is ownership-checked, so a record that already names the successor survives. A failed or stuck cleanup never blocks an exit; a leftover record only fails closed as stale on the next call. The supervisor never restarts a child while its own shutdown is underway — the daemon's `143`/`130` is then an exit it is waiting on, not a crash to respawn, so no replacement daemon can be orphaned behind a supervisor that is already leaving. `sanad-dev stop` is unaffected by the signal path because it never signals the daemon: it asks the daemon through `/shutdown`, which exits `123`.

Each platform supervisor is adapted to that exit status:

- **Linux.** The generated systemd unit declares `SuccessExitStatus=130 143`, because the daemon reports those statuses as *exit codes* rather than dying from the signal. Without it a requested `stop` ends in the `failed` state and `sanad service status` reports `Failed`; see [Linux Agent Service Lifecycle](linux_service_lifecycle.md).
- **macOS.** `launchctl unload` removes the job, so its `143` cannot matter. The `launchctl stop` fallback would have: the plist keeps `KeepAlive { SuccessfulExit = false }`, so a stopped job whose daemon exits `143` counts as unsuccessful and `launchd` launches it again. The fallback therefore boots the job out of the caller's `gui` domain (`launchctl bootout gui/<uid>/<label>`) instead of signalling it.
- **Windows.** There is no `SIGTERM` watcher on Windows, so the daemon never takes the signal path: `sanad service stop` stops the Scheduled Task and no exit status changes meaning.

### 5.2. Startup Recovery Flow
When the daemon restarts, `SessionRunOrchestrator.restorePersistedState()`:
0. Selects only `queued`, `running`, `waiting`, `blocked`, and `resuming`
   durable work. Historical `completed` and `cancelled` payload/checkpoint JSON
   remains queryable but is never read or decoded by startup recovery.
1. Re-hydrates any active `waiting` or `blocked` notices into the `RuntimeRecoveryService`.
2. Restores waiting timers using remaining time from `resume_at` to avoid resetting cooldown duration.
3. Reconnects restored `waiting` notices to a real auto-resume callback. When the timer expires (or when `resume_at` is already in the past), the runtime first claims the suspended work item, then emits the transient `resuming` → `cleared` transition and routes control back through `SessionRunOrchestrator.resumeSuspended()` exactly once. If the owner is missing or resume validation fails, the runtime must restore a controllable `blocked` notice instead of leaving the session silent.
4. Performs crash recovery for interrupted `running` and `resuming` execution:
   - A `resuming` work item is automatically reclaimed only when `owner_run_id`, `owner_generation`, a recognized checkpoint kind, and tool replay-safety metadata prove that exact continuation. Startup removes its stale pre-restart `resuming` notice, atomically claims the work again, and emits a fresh resuming lifecycle. Ownerless legacy rows remain blocked.
   - If no tool is executing and a `running` work item has a recognized `initial_model_request` or `after_tool_result` checkpoint, it is reinserted into the restored FIFO with explicit resume intent. Whether queue bootstrap runs it immediately or an earlier owner delays the drain, execution uses `resumeTurn()`/`AgentRunner.resumeStream()` and suppresses the user echo. This is the controlled-restart path: a persisted tool result is sent to the model without replaying the original user message or restart tool.
   - If the checkpoint marks every interrupted tool call as `tool_replay_safety=true`, the work item is transitioned to `queued` for automatic safe resumption.
   - If any interrupted tool call is missing that opt-in (or is explicitly unsafe), the execution is transitioned to `blocked` to protect the user's workspace, and a blocked notice is sent to the client to let the user choose between stop and manual retry.
5. Restores queued messages into the in-memory queue in strict sequence-based FIFO order.
6. Processes are run sequentially to prevent port collisions.

### 5.3. Persistence Ownership (Gate E)

The durable runtime state is persisted by four focused repositories in `agent/lib/evolution/db/runtime/` sharing the same `AgentStateDatabase` connection:

- `SessionWorkItemRepository` owns `session_work_items` — the single durable source of truth for queued and active work (work-item CRUD, FIFO claim, transition graph, route rewrite for queued and non-terminal items, orphan-row SQL, terminal-row prune SQL, and cancel-all). Recovery joins live sessions and ignores legacy orphans; after readiness, `AgentStateMaintenanceService` performs idle-gated bounded orphan cleanup and 14-day terminal retention.
- `RuntimeNoticeRepository` owns `session_runtime_notices` — notice persistence and startup hydration.
- `LegacyRuntimeStateMigrator` owns the legacy `session_suspended_runs` and `session_pending_runs` tables for migration compatibility only; every public method is `@Deprecated`. Production code paths MUST NOT enqueue work through it.
- `RuntimeStateCleanup` owns the cross-table `clearAllForSession` path used by `Stop` and session deletion. It delegates to notice deletion + work-item cancellation + legacy purge against the same connection to preserve atomic semantics.

`PersistedRuntimeStateRepository` is a transitional facade that forwards every public method to its owning repository while still exporting the DTOs (`SessionWorkItem`, `PersistedSuspendedRun`, `PersistedPendingRun`, `PersistedRuntimeNotice`) and the `SessionWorkState` enum. The facade exposes `workItems`, `notices`, `legacy`, and `cleanup` getters so callers can migrate in place; it is removed only after all callers and tests have migrated to the focused repositories.

### 5.4. Final Responsibility Map (Large-File Refactor)

The four largest daemon files were split into focused units with single ownership. The split is behavioural-free — every contract in §5.1–5.3, the Plan 30 recovery protocol, and the wire protocol from [provider_protocol.md](provider_protocol.md) is preserved. Each extracted unit receives its dependencies explicitly via constructor injection and never reaches another runtime owner through the service locator.

#### Sanad Protocol Bridge (`agent/lib/interfaces/platforms/sanad_gateway/`)

`sanad_protocol_bridge.dart` (995 lines after the SRP Tier 2 split, status-command addition, Plan 622 refusal extraction, and capability/tool-group routing, was 1,325) is a **dispatcher and translator only**. `handleCommand` first applies `buildSteerAttachmentRefusal` from `protocol/steer_attachment_refusal.dart` for an explicit attachment-bearing `steer`, `session.steer`, or `think` + `mode: steer` (using `CanonicalToAgent.isAttachmentBearingSteer` and `SessionCommandOutcomePublisher.steerRefusalPayload`) before routing to `CanonicalCommandTranslator`; `CanonicalToAgent.translate` keeps returning `null` as the fail-closed guard. Domain command logic lives in focused handlers under `handlers/`:

| Handler | Owns | Lines |
|---|---|---|
| `ProviderCommandHandler` | provider templates/instances/credentials/auth/model commands | ~974 |
| `SessionQueryHandler` | session list, title, delete, preferences; runtime notice hydration; `session_history` envelope assembly (row projection and synthetic-row placement are delegated to `handlers/session_history/`) | ~912 |
| `SessionStatusHandler` | bounded `get_session_status` / `session_status` projection: session payload identity/route/timestamps, execution snapshot, in-flight snapshot, runtime notice, pending request, narrow streaming whole-session summary counts (including visible synthetic history rows), visible compaction count, latest visible compaction; never bulk-decodes/retains message rows, reads a history page, or returns messages | ~149 |
| `SessionRecoveryCommandHandler` | Plan 30 `runtime_retry` / `runtime_stop` / `runtime_continue_with_provider`; route confirmation (single consumer, therefore kept inside this handler). When a resumed owner is rate-limit waiting, a new recovery command reroutes and wakes that same owner rather than attempting a second claim. | ~330 |
| `WorkspaceCommandHandler` | workspace list/create/remove/tree, relocation, folder mutations, workspace security policy | ~541 |
| `McpCommandHandler` | MCP configuration CRUD, import/export, Advanced JSON, OAuth, inspection; sole owner of the MCP confirmation-token salt | ~527 |
| `CapabilityDiscoveryCommandHandler` | skills and slash-command discovery | ~59 |
| `CapabilityCommandHandler` | routes the connector and tool-group capability commands to `McpCommandHandler` or `ToolGroupsCommandHandler`, resolving each family only for its own event so an unrelated command never constructs either | 41 |
| `ComputerUseCommandHandler` | computer-use permission checks and the computer-use toggle | ~59 |
| `SessionControlCommandHandler` | device-directed pending-steer cancel, queued-message delete, and the stop-recovery acknowledgment/claim pair | ~111 |
| `SessionPendingSteerSendNowCommandHandler` | validates the closed `session.pending_steer_send_now` intent payload, maps unsupported/invalid rejections, and delegates to the runtime owner; the runtime publishes the authoritative result | 94 |

Shared managed/cloud admission decisions and the canonical handler envelope live in `handlers/support/`: `ManagedCommandAdmission` owns the `managed_remote` / `cloud_admitted` predicates, the envelope device identity, the recorded-request exemptions, and the confirmation-ticket lifecycle, and `buildAgentEventEnvelope` keeps canonical envelope construction in one place so a handler never imports the bridge it is called from.

Handlers receive `orchestrator`, `runtimeRecovery`, `config`, `agentRuntime`, `policyStore`, `envFileService` as **nullable** explicit constructor params; the bridge resolves them lazily and conditionally; handlers MUST NOT use `getIt`.

Wire-name translation is its own owner. `protocol/canonical_command_translator.dart` holds the accepted command set and the canonical event each accepted command produces — the payload-only, session-scoped, and device-directed tables plus the envelope merge of `device_id` / `request_id` — and `SanadProtocolBridge.handleCommand` only dispatches the event it returns (`null` means no owner handles the command). An accepted command's canonical type is its own wire name, so adding a command touches exactly one translator table or branch instead of the bridge.

Session history is projected in two owners behind the handler. `handlers/session_history/session_history_projector.dart` turns durable page rows into canonical history rows — row shapes, stable event ids, terminal-classification input, and the latest context-usage projection — from explicit inputs (page rows, following message, base time, session metadata, active continuation). A terminal assistant row's reasoning, thought, interrupted-partial, and `final_answer` rows show the reply's stored completion instant (`metadata.completed_at`, owned by the terminal commit and the stopped/interrupted partial writers, never by request metadata; the latter partials also allow the legacy `received_at` fallback) when present and fall back to the synthetic `baseTime + index` offset for legacy rows without it; the stored instant survives identity-aligned history rewrites, repeated commits, restarts, and forks without resampling, and the live/resumed/stopped events publish that same stored instant; row order always follows durable row order, never this timestamp (card 773). `handlers/session_history/history_row_placement.dart` decides where the compaction-lifecycle, fork-marker, and automatic-failover rows sit on a page and builds those synthetic rows; `SessionQueryHandler` only resolves the page and runtime state and assembles the envelope from the metadata-only session record (`getSessionRecord`) without full-history hydration. `handlers/support/session_runtime_projection.dart` shares the pending-request, execution-snapshot, runtime-notice, and session-payload lookups between history and `SessionStatusHandler`, while `SessionMessageRepository`/`SessionManager` own whole-session projected counts and latest-compaction selection (`evolution/compaction/compaction_history_anchor.dart` is shared with history placement).

#### AgentRunner (`agent/lib/engine/`)

`agent_runner.dart` (≈2.0k lines) owns the model loop, `history`, and `_currentTurnStartIndex` as the **single source of truth**, plus the host state its coordinators read through explicit host interfaces. Cohesive details are delegated to collaborators under `engine/runtime/`:

| Collaborator | Owns | Lines |
|---|---|---|
| `ToolExecutionCoordinator` | tool batches (sequential/parallel), per-tool checkpoint persistence, safe replay on resume | ~496 |
| `ContinuationCheckpointCoordinator` | per-turn checkpoint build/restore on the active `SessionWorkItem`; Gate D.1/D.2/D.3 replay-safety rules | ~288 |
| `TurnRouteState` | per-turn provider/model route override; session-persisted route stays in `SessionManager` | ~252 |
| `SteerCoordinator` | pending steer queue (volatile), ordered attachment ids and atomic root-row claim/rollback, drain before LLM call as separate user rows after tool results, supersede late steer; legacy marker parsing stays read-only compatible | 286 |
| `RunnerPendingSteerBridge` | runner-facing pending-steer callback bridge and refusal guard that prevents recursive pending-steer dispatch after a refused attachment commit | 140 |
| `RunnerStreamCoordinator` | the cancellable streaming turn and its detached unwind, streaming consumption, token decoding, reasoning deltas, per-attempt request ids and post-boundary reservations, the one-shot thinking-field retry, the in-stream tool loop, live steering, the per-turn capability admission call and reset, post-commit image-history pruning | ~863 |
| `RunnerRecoveryCoordinator` | provider error classification, retry budget, automatic failover with capability-profile re-resolve, redacted recovery notices, image, provider-history-projection and thinking rejection notices, contained overflow compaction, thinking-route revalidation on failover and retry wake | ~595 |
| `RunnerContextProjector` | multi-tier context assembly, pre-execution plugins, effective history projection with its active compaction boundary omitting pending `root_precommitted` roots, agent-local image attachment projection for routes without image input (files are left to the adapter wire discloser) | ~271 |
| `RunnerResumeCoordinator` | checkpoint restore on resume, ambiguous interrupted tools, automatic unknown-outcome neutralization, pending tool-batch replay | ~196 |
| `RunnerAdmissionGate` | provider admission, in-flight state, atomic restart drain, tool-start freeze delegation, stop state, cancellation scope lifecycle | 107 |
| `ToolStartFreeze` | holds every new tool start of a run while a controlled restart drains, releases held starts as plain "did not run" results or lets them start when the restart is cancelled, and tracks in-flight tool batches so the restart can wait for their results | 156 |
| `ToolCallRunner` | one tool call: start/completion events, background-task move, result shaping, tool context, and history row | 415 |
| `RunnerCompactionOrchestrator` | preflight compaction threshold/timeline/seed, cooldown and per-run breaker, pending and confirmed input baselines with wire proof, post-boundary usage reconciliation, dispatch reservations and missing-usage finalization | ~641 |

Collaborators read live state through `CheckpointContext` and mutate history via `ToolExecutionCallbacks` / `SteerCallbacks`, or through the runner's `Runner*Host` interfaces — they never hold a `history` reference or create a parallel source of truth. `ToolEventCallback` is the single tool-event contract (with optional timing fields) shared by the host and the coordinators. The per-attempt `DispatchedReservation` and turn-scoped `StreamReservationHolder` types live in `post_boundary_usage_reservation.dart` and are shared by the host's non-stream loop, the stream coordinator and the compaction orchestrator. The host keeps the non-stream dispatch loop, request options with thinking-field suppression, and compaction request options built by `CompactionRequestFactory`.

#### SessionRunOrchestrator (`agent/lib/interfaces/runtime/`)

`session_run_orchestrator.dart` (~1.32k lines) is the lifecycle coordinator and the sole admission and active-run authority. Specialized lifecycle steps are in dedicated coordinators:

| Coordinator | Owns | Lines |
|---|---|---|
| `SessionInputClassifier` | the pure admission disposition (reject `steer_only`, stale queue promotion, steer, queue, immediate) plus steerability; no state, no mutation | ~109 |
| `SessionCommandOutcomePublisher` | command-outcome event shape only: message classification, pending-steer change, typed steer rejection, cancelled tools, `stopped`, canonical promoted/steered user rows, `*_result` outcomes and their wire naming, published through the orchestrator's single response sink | ~242 |
| `SessionCompactAdmission` | manual `/compact` admission ordering and typed outcome, with the busy/compaction projections and the compaction-owner barrier injected as typed callbacks | ~185 |
| `SessionQueueCoordinator` | in-memory `_pendingEvents`, SQLite queue persistence + route overrides on queued/non-terminal work | ~163 |
| `SessionRecoveryRestorer` | daemon startup recovery, crash classification (re-queue vs block by `tool_replay_safety`), timer/notice rehydration, queue-only bootstrap | ~371 |
| `SessionStartupRecoveryCoordinator` | startup orchestration around persisted-state restoration: pending stop-draft reconciliation, restorer construction, `decision_ready` reclaim scheduling, and the restore-failure fallback | ~165 |
| `SessionTurnExecutor` | single turn execution, listener subscriptions via `ActiveRun`, exception routing, durable pending-steer delivery commit, pre-committed root echo suppression, and starting the concurrent title on the first stream signal | 894 |
| `PrecommittedRootDispatch` | dispatch-time partition of not-yet-dispatched pre-committed promoted roots behind already-dispatched history, clearing of the current root marker before provider context construction, and defense-in-depth reconciliation of orphaned flagged roots on later turn commits | 99 |
| `TurnEventPublisher` | live tool lifecycle, thought and reasoning deltas, in-flight snapshot projection, completed pre-steer segment — always behind the executor's run-ownership check | 254 |
| `SessionTitleRefresher` | admission-time intelligent title start, in-flight guard, bounded retry, compare-and-set publication, charged-only pruned budgets, resolved-provider timeout suppression | 213 |
| `SessionStopCoordinator` | per-session stop, cancellation, tool terminalization, stop-draft recovery, queue draining, preserving an interactive user-input wait across a managed daemon stop, active-turn/suspended-recovery interruption for send-now, and the shared per-session operation serialization chain used by stop, cancel, and send-now | 657 |
| `SessionRestartCheckpointManager` | controlled-restart draining, safe checkpoint polling, stopping commands still running at the two-minute freeze deadline and releasing held tool starts as "did not run", interrupted provider-request cancellation, per-call exclusion of durable answer/approval waits | 425 |
| `SessionMetadataResolver` | session title, workspace association, and metadata resolution from inbound gateway events | ~128 |
| `SessionPendingSteerCommandCoordinator` | serialized pending-steer cancel and queued-message delete side effects, runner buffer removal, and outcome publication | 97 |
| `SessionSteerAdmissionCoordinator` | non-interrupting pending-steer admission, queue-to-steer promotion, runner lifecycle wiring, classified/pending-changed projections, and canonical normal-steer delivered root-row publication | 206 |
| `SessionSendNowCoordinator` | serialized atomic send-now intent sharing the stop operation chain: receipt/no-op/conflict prechecks, active-turn/suspended interruption, one-transaction promotion, non-promoted finalization, ordered post-commit publication, and next-turn drain | 311 |

`LocalWorkspaceRuntimeService` (≈769 lines) keeps the high-level workspace operations and delegates MCP configuration/OAuth/inspection to `WorkspaceMcpCoordinator` (~668) and tree browsing, folder mutations, preview tokens, path confinement and the managed workspaces root to `WorkspaceFileSystemCoordinator` (~670), which also owns the single managed-remote path resolver confining cloud access to the Home `workspaces` root (Task 123; see [Remote Workspace Folder Mutation Protocol](workspace_folder_mutation_protocol.md)). It remains the owner of the resources it creates, so disposal drains pending filesystem mutations before releasing them. Request-id extraction and provider/model route resolution live in the stateless `session_turn_request_helpers.dart` sibling, so the queue coordinator does not import the orchestrator and the runtime dependency graph remains acyclic.

#### Persistence Repositories (`agent/lib/evolution/db/`)

See §5.3 above. `persisted_runtime_state_repository.dart` (631 lines after the split, was 1092, −42%) is a transitional facade. The four owning repositories total 902 lines across the `runtime/` subdirectory, each sharing the same `AgentStateDatabase` connection.

#### Verification status

- `fvm dart analyze` (agent, lib + test) — 0 issues; `fvm flutter analyze` (client, lib + test) — 0 issues.
- `fvm dart test` (agent, full suite) — 2,956 passed, 14 skipped, 0 failed (Task 110 port onto `6a832396`).
- `fvm flutter test` (client, full suite) — 1,729 passed, 0 failed.
- The two suites must not run concurrently: running them in parallel produced one transient failure in the Agent suite, while serial runs passed with an identical count.
- Each `Runner*Host` boundary is covered by a focused suite as well: `runner_admission_gate_test.dart` for admission/stop/cancellation-scope, `agent_runner_test.dart` for capability freezing and continuation checkpoints, `thinking_selection_rejection_test.dart` for local rejection notices, and `unsupported_image_tool_recovery_test.dart` for attachment projection and image-capability failures. Port guards pin main behaviour in the owners: `compaction_streaming_usage_reconciliation_test.dart` (last-chunk usage confirms the baseline; history projection rejection never fails over or retries), `runner_recovery_coordinator_test.dart`, `session_message_repository_in_place_rewrite_test.dart`, and the managed-browse guards in `local_workspace_runtime_service_test.dart`.
- `fvm dart test test/evolution/ --concurrency=1` — 67 tests pass (46 pre-existing + 21 new Gate E repository tests).
- No `getIt` calls remain inside any extracted handler, coordinator, or repository — confirmed by `search_grep "getIt(|GetIt"` across all four extracted directories (0 hits).
- No bidirectional imports between extracted units in the same layer (e.g. handlers do not import each other; `runtime/` collaborators do not import the orchestrator). Shared request-route helpers are stateless sibling functions rather than a child→parent import.

## Conversation ownership and segment identity

One active turn has one immutable `run_id`, generation, and durable work item. Those fields authorize callbacks, recovery, stop, terminal commit, and queue operations; they are not display keys.

Each provider invocation within that turn receives a fresh `model_step_id` before the request. Its reasoning deltas, assistant chunks, stored assistant message, and completed projection share that identifier. A tool loop, semantic follow-up, or steer that causes another provider invocation creates another step. Restart resume restores the checkpointed step so replay does not invent a second projection. Tool use and result share the provider's existing `tool_call_id`.

Automatic failover retains the same run owner but must atomically claim the durable waiting work as resuming before calling the replacement provider. Terminal output still follows the normal owned `resuming -> completed` commit.

The same ownership rule applies to a bounded automatic retry on the current route. A retryable failure that still has budget is published as `waiting` with the scheduled `retry_attempt`/`retry_budget` and moves durable work to `waiting`; only an exhausted budget or a non-retryable reason becomes `blocked`. The retry then validates the exact work item, run, generation, and request before committing `resuming`. A stale or lost owner cannot call the provider again. The recovery notice remains `resuming` until the first real provider event (including reasoning or metadata) or terminal completion; it is not cleared merely because the retry timer elapsed. This keeps the execution snapshot, terminal commit, composer, and sidebar attention icon aligned, and it is why no observer has to read `blocked` as anything but a stopped turn.

## Diagnostic Request Dumps

`LLMRequestDumper` is an opt-in diagnostic boundary controlled by
`DUMP_REQUESTS`. It writes masked request/response structures under
`SANAD_STATE_HOME/request_dumps/`, or the normal Sanad state location when no
state override exists. Session and timestamp identify files for correlation.
Dumps include target, history, tools, and error structure while masking API keys
and credentials. It owns dump lifecycle, file naming, and capture state;
`LLMPayloadSanitizer` (`agent/lib/engine/llm_payload_sanitizer.dart`) is the
single owner of the redaction applied to every value a dump writes — credential
masking, image metadata, MIME sniffing, and string sanitization — so no part of a
credential survives sanitization. It also redacts `image_path` to `[path
redacted]` in structured argument maps and JSON-encoded argument strings
(including Unicode escapes in the key); the
live tool call and continuation checkpoint keep the unredacted value. Provider response dumps persist the aggregated normalized
assistant message, reasoning, tool calls, finish reason, and usage rather than
raw SSE transport lines; an interrupted stream may retain a bounded partial
projection with its error. They are mutable diagnostic state and follow worktree
state isolation rather than identity/configuration storage.

### Retention

Dumps are bounded, not kept forever. `RequestDumpRetentionService`
(`agent/lib/engine/request_dump_retention.dart`) is the only deleter:

- **Policy.** `SANAD_HOME/config.yaml` key
  `diagnostics.requestDumpRetentionDays` holds a positive whole number of days
  and defaults to `3`. `RequestDumpRetentionPolicy`
  (`agent/lib/core/config/request_dump_retention_policy.dart`) owns the default
  and the expiry rule; the strict loader rejects `0`, negative, fractional, or
  non-numeric values and unknown `diagnostics` keys. Changing the window is a
  configuration edit, never a code change.
- **Cadence.** The daemon sweeps once at startup and then once per day while it
  runs (`RequestDumpRetentionPolicy.defaultSweepInterval`). One sweep is a
  single non-recursive listing of the state Home's `request_dumps` directory plus
  one `stat` per matching file, so it never competes with a turn.
- **Scope.** Only names the dumper produces are candidates
  (`request_dump_<key>_<timestamp>.json`, optionally collision-suffixed, and
  `compaction_dump_<key>_<timestamp>.json`), resolved by
  `LLMRequestDumper.isDumpFileName`. Anything else in the directory — notes,
  nested directories, other owners' files — is never touched.
- **Safety.** Symbolic links are never followed and never deleted, and neither a
  linked dump file nor a `request_dumps` directory that is itself a link is
  touched. A dump that `LLMRequestDumper.inFlightDumpPaths()` still reports as
  owned by an in-flight normal or compaction request is skipped even when it is
  old enough.
- **Evidence.** One line is logged per sweep that reclaimed space:
  `Request dump retention: removed <n> dump(s), <bytes> bytes older than <d>
  days.` A sweep that removes nothing logs nothing.

Because retention only deletes older files inside the current runtime's state
Home, it is safe in isolated worktree runtimes and never reaches the primary
checkout's dumps from a worktree.


## File-Backed Memory

Long-term memory uses `SANAD_HOME/memories/MEMORY.md` and `USER.md`, with entries
separated by `§`. A session loads one frozen prompt snapshot. Memory-tool writes
update files immediately but become prompt-visible only to a later session.

Each target serializes its read-modify-write cycle and reloads disk state under
lock. A successful mutation flushes a same-directory temporary file before
atomically replacing the destination, so readers observe one complete version.
If a destructive mutation finds content that cannot safely round-trip through
the entry format, it leaves the source unchanged and returns recovery backup
information instead of normalizing or discarding the content.

Single mutations and one-target `operations` batches share the same store
owner. A batch validates all operations and final capacity before committing;
any failure leaves the original file unchanged. Mutation success is a compact,
terminal result containing status and capacity metadata rather than all memory
entries or an absolute path. Explicit `read` remains the only normal full-entry
response. Recoverable failures provide bounded live inventory or match previews,
and repeated maintenance failures become terminal after a per-turn limit so
memory work cannot suppress the user response.

The same memory-owned content scanner protects writes and startup prompt
snapshots. Unsafe source entries remain inspectable and removable on disk but
are replaced with a blocked marker in the frozen prompt snapshot.

## Context Compaction

The experimental in-memory `ContextEngine` was removed in Plan 53a. Durable
goal-preserving compaction (Plan 53b+) keeps canonical `messages` rows intact and
stores lifecycle rows in `session_compaction_operations`. `ModelProjectionBuilder`
builds the ephemeral provider conversation from the latest eligible completed
boundary (projected summary anchor + retained tail + post-boundary messages).
`AgentRunner` must not mutate canonical history for compression; it attaches the
projection before each provider call. `AgentContextAssembler` still prepends one
ephemeral system message per call outside the summary.

The coordinator freezes source/tail ranges, persists the started claim, and
publishes the session compacting barrier before awaiting summarization. Inputs
accepted during that await therefore remain durable FIFO work and cannot enter
the frozen summary snapshot; every post-claim error closes a terminal failed
row before the barrier is released.

See `docs/technical/context_compaction.md` for ownership, CAS, and wire-safety
rules. Auto/overflow orchestration and `/compact` UX land in tasks 53d–53e.

## Run Cancellation Core (Plan 50a)

Each active turn owns one `RunCancellationScope` keyed by immutable `runId`.
`ActiveRun` creates the scope, `AgentRunner` attaches to it for the turn, and
`SessionRunOrchestrator.requestStop` awaits bounded cleanup through the same
primitive.

Publication rules:

1. `invalidate()` closes the publication gate synchronously before any await.
2. Live assistant, reasoning, and tool events must check `isPublicationOpen`.
3. Late provider or tool output from a cancelled run is consumed internally only.

Cleanup rules:

1. Resources register a cleanup callback and receive a `release()` handle.
2. `cancel()` is idempotent and joins one bounded cleanup operation.
3. The default cleanup deadline is five seconds (`RunCancellationScope.defaultCleanupDeadline`), shared with `SessionStopCoordinator.defaultRunStopCleanupTimeout` (aliased as `SessionRunOrchestrator.runStopCleanupTimeout`).
4. Deadline or cleanup failure becomes `cleanup_failed`; the session must not remain in `stopping` indefinitely.

See also `docs/technical/run_cancellation_and_process_ownership.md`.

## Tool and Shell Cancellation (Plan 50c)

`ToolContext` carries `runId`, `generation`, and the active `RunCancellationScope`.
`ToolExecutionCoordinator` builds that context for every sequential and parallel
tool call. Once publication closes it consumes late futures internally without
writing their results to checkpoints/history or starting the next sequential
tool, leaving Stop-owned terminalization authoritative.

`ShellExecuteTool` is cooperatively cancellable:

1. Spawns owned containment (`setsid` on Linux, `perl setpgrp` on macOS, and a
   kill-on-close Job Object on Windows; `taskkill /T /F` is fallback only).
2. Registers `ProcessTreeHandle` cleanup on the run scope before awaiting output.
3. Races natural exit, `timeout_ms`, and `whenCancelled` with one terminal compare-and-set.
4. Returns `Command cancelled by user.` for Stop and keeps timeout messaging separate.

`ProcessTreeController` performs `TERM → bounded grace → KILL → verify` and
records typed cleanup outcomes (`exited`, `escalated`, `ownershipLost`, `failed`).
The controller captures and rechecks an OS process-start identity before late
cleanup. Natural wrapper completion first removes surviving descendants, then
calls `release()` so a later Stop cannot target a reused PID.

## Durable Terminal Tool Events (Plan 50d)

Stop and atomic send-now terminalize every `currently_executing_tools` entry
into one `ToolTerminalRecord` with `status: cancelled` and reason `user_stop`
before emitting `stopped`. `ToolTerminalizationService` prepares the canonical
checkpoint output and tool history message; `ToolTerminalCommitCoordinator`
submits them through `SessionExecutionStateCoordinator`, which validates the
exact work item, run, generation, and non-terminal tool state and commits both
records in one SQLite transaction. Stop commits the terminals through its own
transaction; send-now composes the same commit inside its single promotion
transaction so tool terminals, work cancellation, promoted user rows, and the
receipt roll back together. Only records returned as newly committed are
appended to live runner history and published by `SessionRunOrchestrator`.
Repeated calls, a stale owner, or a tool that already has a terminal result are
no-ops and do not mint another revision.

### Stop-Class Result Envelope

Every Stop-class terminal (`cancelled` or `interrupted`, for any tool) projects
one JSON result envelope `{isError, output, duration_ms, terminal_reason}` from
the durable `ToolTerminalRecord`. `output` is the unchanged canonical phrase or
the partial-plus-interruption text; `duration_ms` is the non-negative integer
elapsed time from durable `started_at` (`tool_started_at`) to `terminal_at`;
`terminal_reason` is `cancelled_by_user` for `cancelled` and
`agent_interrupted` for `interrupted`, while record metadata `reason` keeps
`user_stop` / `daemon_interrupted`. A `cancelled` record whose `reason` is
`assistant_stop` (the model stopping its own background task) keeps its status
and projects `stopped_by_assistant` with `Command stopped by the assistant.`
as its message. `ToolTerminalRecord.resultContent` is the
single serializer: checkpoint output, the committed history message, the live
cancelled terminal, the recovered interrupted message, and late-result
isolation all project it. `fromCheckpointOutput` restores the plain `message`
from the envelope only when the status is Stop-class and the result decodes to
a map with a string `output` plus both `duration_ms` and `terminal_reason`;
legacy plain records and every other status keep their plain `message` and are
never re-read as an envelope.

Stop commits captured work cancellation before acknowledging completion, but
defers publication of the resulting execution snapshot. Send-now publishes each
committed cancelled tool terminal (with `cancelled` / `user_stop`) before
`stopped`, then pending changes, promoted user rows, result, and snapshot. For
Stop, clients therefore observe each newly committed cancelled tool terminal
first, then `stopped`, then the final `idle` or newer-work `queued` snapshot. A
client reconnecting during bounded cleanup joins this same ordered terminal
stream.

The execution checkpoint records each tool's start time when its executing
marker is created. Cancellation persists that time together with terminal
time, revision, reason, and cleanup outcome. Late tool completions are consumed
behind the synchronously closed publication gate and cannot reach checkpoint or
history writes. Live translation and history hydration expose the same durable
terminal identity fields.

## Stopped Reply

A user's Stop keeps the part of the answer already shown. Before the
memory-only in-flight projection is released, `SessionStopCoordinator` stores
that `thought_stream` text as one assistant message whose metadata carries the
typed `stopped: true` mark plus `run_id`, `turn_id`, and `model_step_id`
(`persistStoppedPartialAnswer` in `turn_history_projection.dart`). Nothing is
stored when no answer text was shown yet, reasoning text is never the answer,
and a model step that already committed the same answer is stored once. The
live projection keeps its previous lifetime: a tool's start event clears it, a
Stop releases it, and nothing has to be retired at commit, so a Client that
joins or reloads mid-step still sees the streamed text. Stop alone decides: it
stores nothing when this turn already holds an assistant row of the same run
and model step, whatever that row's content (the projection can carry progress
text plus answer there), and without a model step id it compares the content;
no stopped row is stored while the turn's last tool call still waits for its
result. The
next provider request reads that row from history with one request-only
sentence appended, `MessageHistoryIdentity.stoppedReplyModelNote`.

Two interruptions keep their previous behavior and store nothing: a restart
(`requestStopAll(preserveInteractiveWaits: true)`) and a send-now
(`interruptActiveTurn`) only release the in-flight projection. The stored row
stays the terminal answer of its turn, so history hydration projects it as a
`final_answer` row carrying `metadata: {stopped: true}`, and the reused
`stopped` acknowledgement names it as `stopped_reply` for every connected
Client.
