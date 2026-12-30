---
title: "Agent Turn Startup Performance QA"
description: "Regression matrix for metadata-only admission, atomic root-message append, revision-validated history reuse, turn stage attribution, and Windows long-session latency."
---

# Agent Turn Startup Performance QA

## Invariants

1. Route and admission metadata reads never depend on message-row JSON.
2. A normal root-user message is committed once before provider execution; retrying its raw request id returns the same canonical identity.
3. The ordinary append path never scans, replaces, or reserializes the unchanged historical prefix.
4. An in-memory history projection is usable only when its session id and `history_revision` match the persisted session record.
5. Recovery, replay, compaction, queued input, and steering retain their existing transaction and ordering owners.
6. `AgentRunner` remains run-scoped; history reuse does not authorize a daemon-wide runner singleton.

## Automated regression matrix

| Scenario | Expected result | Owner |
|---|---|---|
| A session has valid metadata and a deliberately malformed message payload | Session-record lookup succeeds without decoding that payload; full hydration remains the operation that detects malformed history | `agent/test/evolution/message_history_identity_test.dart` |
| Append a root user message to an existing multi-row history | Exactly one active row is appended; every prior row id and serialized message remains unchanged; ordering metadata and revision advance once | `agent/test/evolution/message_history_identity_test.dart` |
| Repeat append with the same non-empty raw request id | The first committed message, message id, and turn id are returned; row count and revision do not advance | `agent/test/evolution/message_history_identity_test.dart` |
| Reuse a history snapshot at the persisted revision | The same history projection is returned and becomes most recently used | `agent/test/evolution/memory_test.dart` |
| Mutate canonical history outside the manager after snapshot creation | Revision mismatch rejects the stale projection and reloads authoritative active rows | `agent/test/evolution/memory_test.dart` |
| Start more than eight distinct session histories | The least-recently-used projection is evicted; later access reloads it from persistence | `agent/test/evolution/memory_test.dart` |
| Commit a normal runner root message | Durable append returns the canonical identity and the runner adds it without full-history replacement/reload | `agent/test/engine/agent_runner_test.dart` |
| Idle Send admission and show-first turn | Running ownership, root user row, and staged attachment claim commit in one admission transaction (6 top-level transactions vs 7 on main; one `append_root`, one full `ctor` history read, one cached `reload_history`); the stored root and one user echo exist while metadata, MCP, and plugin holds see zero model requests; the released provider request bytes equal the main baseline fixture; Stop, preparation or runner-construction failure, root-store rollback, duplicate Send, restart recovery, and startup-hook history preserve one root, one echo, and one plugin dispatch | `agent/test/interfaces/runtime/idle_send_root_before_preparation_test.dart` |
| Retry, restart, replay, compaction, title generation, queue, steer, and stale-owner paths | Existing identity, recovery, and ordering outcomes remain unchanged | `agent/test/engine/agent_runner_test.dart`, `agent/test/interfaces/interfaces_test.dart` |

| Normal send with tracing disabled | Zero `TurnStageTrace` records; cached `turnStageTrace` never stats or reloads `.env` per event (changed synthetic persisted `.env` is ignored until explicit reload); no trace clock, hashing, formatting, or zone fork occurs | `agent/test/core/config_test.dart`, `agent/test/interfaces/runtime/turn_stage_trace_test.dart`, `agent/test/interfaces/runtime/turn_stage_trace_review_test.dart` |
| FIFO queued send while another turn runs | Each request has a distinct trace id, request digest, contiguous sequence, and one intake/append-root/notify/terminal lineage; B never inherits A's trace or sequence; the slow durable SQLite claim is timed as `queued_claim` on the claimed item's own trace with `restored=false` | `agent/test/interfaces/runtime/turn_stage_trace_review_test.dart` |
| Restored FIFO queue claim | A restored item receives a fresh trace before the durable SQLite claim and times it as singleton `queued_claim` with `restored=true` | `agent/test/interfaces/runtime/turn_stage_trace_review_test.dart` |
| High-cardinality MCP discovery (110 servers) | `mcp_server` is capped at 16, one `trace_truncated` marker is emitted, and root/terminal milestones remain present within 96 stage lines plus the marker | `agent/test/interfaces/runtime/turn_stage_trace_review_test.dart` |
| Three MCP connectors with different delays | Every connector starts before the first finishes, the specs keep the configured order, and the pass is bounded by the slowest connector instead of their sum | `agent/test/capabilities/mcp_tool_specs_listing_test.dart` |
| Same connector configuration in a second workspace, concurrent miss, warm-up already running | Each shares one request; a different configuration lists once more; a failure stays under its own configuration; revocation empties every workspace | `agent/test/capabilities/mcp_tool_specs_listing_test.dart` |
| Connector revoked, fenced, or deleted while its listing runs | No tools and no failure are written back, no retry opens a session or a child process, and the next turn makes a real attempt; a warm-up pass attempts each configuration once | `agent/test/capabilities/mcp_tool_specs_listing_test.dart`, `agent/test/capabilities/mcp_runtime_manager_test.dart` |
| Sentinel ids/fields and pathological long ids | No raw or underscore-sanitized ids and no free-text fields appear, including in the truncation marker; stable 16-hex digests correlate lines; request ids over 512 UTF-16 code units omit the digest (`request=-`) and correlate by trace identity; raw durable `request_id` is unchanged | `agent/test/interfaces/runtime/turn_stage_trace_review_test.dart`, `agent/test/interfaces/runtime/turn_stage_trace_test.dart` |
| Controlled-clock admission, enqueue, discovery, attachment append/persist, and plugin notify | `intake` at 0; `admission` 3 ms, `append_root` and `enqueue` 4 ms, `mcp_server` 2 ms, `notify_message` 6 ms; order `intake, admission, append_root, enqueue, echo, ctor, ..., notify_message`; exact singleton milestones and correlation | `agent/test/interfaces/runtime/turn_stage_trace_review_test.dart` |
| Send and terminal turn with slow discovery and a fake clock | One bounded ordered trace covers `intake` through terminal emit with durations/counts only, exact singleton milestones, and no sentinel content or user path; helper formatting microbenchmark stays bounded on a 2,000-row synthetic list | `agent/test/interfaces/runtime/turn_stage_trace_test.dart` |
| Matched tracing-off/on consecutive turns | At root log level `INFO`, each cold and warm turn emits zero markers when off and 10..`maxStageLines` markers when on, with no wall-clock measurement | `agent/test/interfaces/runtime/turn_stage_trace_overhead_test.dart` |
| Unchanged skill and instruction files on a second message | Zero file reads on the warm preparation; prompt bytes and ordering stay identical; only confirmed skill roots are listed (never ancestor directories, `HOME`, or `SANAD_HOME`), each at most once per turn | `agent/test/capabilities/skills/skill_registry_sanad_home_test.dart`, `agent/test/capabilities/runtime_catalog_test.dart` |
| Changed, added, or removed skill and instruction files | Next message observes the change, including mode changes and same-size same-mtime replacements via size, mode, mtime, and ctime, plus additions and removals, without timers or watchers | `agent/test/capabilities/skills/skill_registry_sanad_home_test.dart`, `agent/test/capabilities/runtime_catalog_test.dart` |
| Traverse-only ancestor/HOME and independent discovery waits | Discovery works without listing protected ancestors or `HOME`; delayed independent file waits overlap instead of running sequentially | `agent/test/capabilities/runtime_catalog_test.dart` |
| Slow root commit and first model send summaries | Below 500 ms emits nothing; above 500 ms emits one once-only `root_commit` or `first_model_send` line with named parts, separate `file_ms`/`isolate_ms` numbers, and no message text; a finished phase cannot emit later | `agent/test/interfaces/runtime/turn_stage_trace_test.dart`, `agent/test/interfaces/runtime/turn_stage_trace_review_test.dart` |

## Turn stage attribution trace

Issue #531 instrumentation is explicitly opt-in: `TURN_STAGE_TRACE=true`
(documented in `agent/.env.example` and generated `env_template.dart`) enables
one bounded `TurnStageTrace` per admitted send or queued turn; the default is
`false` and emits zero markers. `Config` resolves the flag once at configuration
creation and refreshes the cached boolean only on explicit `Config.reload()`;
automatic `.env` refreshes from other config getters do not change it. The send
gate reads that cached boolean only, so tracing-disabled sends never stat or
reload `.env` per event. `TurnStageTrace.start(enabled: ...)` returns null
before creating a clock, hashing an id, or forking a zone when disabled, and
direct path execution uses `runIfActive` to avoid a disabled zone fork;
`runIn(null, body)` also takes a no-fork fast path when no outer trace is
inherited. `stop` and `create_session` events emit no trace. Durable
`received_at` is unchanged and stamped once before admission.

`SessionRunOrchestrator.handleEvent` starts the trace at entry and emits
`intake` before session lookup/classification. `admission` times session lookup
plus classifier before disposition handling, and `enqueue` times both durable
work-item enqueue branches. `QueuedRun` carries the trace and a `restored` flag
through FIFO residence; `claimNext` starts its watch immediately before the
existing durable SQLite claim and emits one `queued_claim` on the claimed item's
own trace with the elapsed claim duration (`restored=false` for live-queued
work, `restored=true` for items reconstructed by startup recovery). Restored
work resolves a fresh trace before the claim only when enabled. Queue drain and
recovery bootstrap run the claimed constructor and turn inside
`TurnStageTrace.runIn`, which isolates any prior turn's zone and clears it when
tracing is disabled. A queued request therefore never inherits its predecessor's
trace, sequence, request correlation, or budget; existing claim ordering,
microtask scheduling, and FIFO order are unchanged.

Lines carry daemon-generated `trace` identity, a sequence number, a 16-hex-char
SHA-256 digest for `session` computed once from a bounded input prefix plus
length, a 16-hex-char SHA-256 digest for `request` only when it is at most 512
UTF-16 code units, and stage/duration/field data. Longer request ids omit the
digest (`request=-`) so distinct long ids never share hash input; the daemon
trace number is their correlation identity. Caller-supplied ids are never logged
raw or converted into sanitized path lookalikes; raw durable ids remain
unchanged. Stage and field keys must match a strict lowercase identifier
grammar; field values accept only booleans, integers, finite doubles, durations,
and closed enums/tokens (`hit`/`miss`, `reuse`/`connect`, `ok`/`error`).
Free-text/string values, paths, and invalid keys are rejected rather than
stringified or sanitized. Lines are bounded to 512 characters, 96 stage lines,
and one standard-header `stage=trace_truncated` marker. Repeated categories are
capped (`mcp_server` 16, discovery sub-stages 4, repeated milestones 8,
non-milestone stages 64) while reserving total capacity for root and terminal
milestones; helpers that short-circuit on budget call `noteOmitted()` once.

An ordinary non-attachment direct idle send emits stages in this order: `intake`,
`admission`, `append_root`, `enqueue`, `echo`, `ctor` (cache hit/miss token,
rows/chars, heal query/rows/inserted/rewrite counts, heal duration),
`find_durable_message`, `ownership`, `metadata`, discovery sub-stages
(`discovery_workspace`, `discovery_attachments`, `discovery_host`, at most 16
`mcp_server` lines in order, then the `discovery_mcp` cache/summary line),
`build_tools`, context sub-stages (`context_instructions`, `context_skills`),
`build_runtime_context`, `capability`, `reload_history`, `notify_message`, one
`save_history` line per history save (up to 8), `capture_context_usage`,
`terminal_commit`, `post_commit_lookup`, and `terminal_emit`. A queued trace
already carries `intake`, `admission`, and `enqueue` before the claimed drain
emits `ctor` onward and keeps the late `append_root` and `echo` order. A direct
turn with attachments reports the attachment count on the admission
`append_root` and emits `attachments_admission` (`requested`/`loaded` counts)
for `loadAdmission` during preparation. Other sub-stages that do not run on a
path may be absent.

Slow preparation adds at most one companion summary line per phase, gated
strictly above 500 ms: `root_commit` spans accept through durable root
persistence, which for an idle admission is the admission commit itself (parts
`chain_wait` and any early `append`), and `first_model_send` spans root commit
through the transport send boundary (parts finished after the root commit:
`ctor`, `metadata`, `tools_mcp`, `instructions`, `skills`, `capability`,
`reload`, late `append`, `notify_hooks`, `sql_decode_project`,
`preflight_compaction`, `baseline`, `limiter_dump`, `build_encode`). Each
summary is emitted once, carries only named part durations, `file_ms` (union
wall time of tracked awaited file access) and `isolate_ms` (remaining phase
wall time), and includes no message
text; a finished phase drops its start so later work cannot emit it.

Fields carry only ids/digests, counts, character counts, booleans, closed-set
tokens, and monotonic durations. Message content, attachment payloads,
instruction or skill text, MCP commands/arguments/URLs, workspace or attachment
paths, credentials, and error text never enter a marker. One line is emitted
per stage or per save, not per stream delta or tool event. The trace is a Dart
`Zone` value opened at send entry, so nested owners record without signature
changes and an absent trace is a no-op. `reload_history` measures the
`SessionManager.getSession` metadata/cache read path and ends before the runner's
`messages.toList()` copy; `save_history` reports row counts without a second
content scan, and the durable-message lookup markers (`find_durable_message`,
`post_commit_lookup`) report the bounded single-row lookup result (`0` or `1`)
from `SessionMessageRepository` narrow queries rather than a full-history read.
History heal reporting is construction-local only while a trace is active and
is not retained on the runner.

Use `ctor` cache hit/miss plus `heal_*` fields to separate cold and warm runner
construction, `mcp_server` `connection=connect|reuse` (with `shared` when the
request was joined) for per-server discovery - lines keep the configured order
and each connector's own duration even though connectors run concurrently -
`reload_history` cache hit/miss plus `rows`/`chars` for history reuse, and
repeated `save_history`/`capture_context_usage`/`terminal_commit` lines for
pre-idle work. Do not keep raw trace logs in the repository; measurement runs
store bounded logs in their run out-directory.

Regression and overhead proof:

- `agent/test/interfaces/runtime/turn_stage_trace_test.dart` runs a real
  orchestrator/executor/runner turn with slow fake MCP discovery and an injected
  clock, asserts stage order/fields/content exclusion and safe id digests, and
  labels its helper-only microbenchmark
  (`trace_helper_microbenchmark_us_per_long_list`, typically ~85–95 µs for
  formatting three markers over a warm 2,000-row list; no turn or sink). It is
  not a production per-turn overhead claim.
- `agent/test/interfaces/runtime/turn_stage_trace_review_test.dart` covers quiet
  defaults, cached disabled flag with a synthetic persisted `.env`, FIFO
  isolation, slow live/restored durable SQLite claim timing, bounded
  high-cardinality discovery, sentinel/privacy rejection, long-id digest
  omission, attachment append/persist and notify markers, and exact
  controlled-clock advances for admission/enqueue/discovery/attachment
  persistence/notify through the real in-process fixture.
- `agent/test/interfaces/runtime/turn_stage_trace_overhead_test.dart` checks
  matched tracing-off/on consecutive turns (one cold, one warm) in the same
  in-process fixture with one MCP server, zero artificial MCP delay, and the
  default single-message history. At root log level `INFO`, each turn emits
  zero markers when disabled or `10..maxStageLines` when enabled. The former 2,000-row
  wall-clock overhead measurement was removed from the test suite because its
  millisecond-scale off/on difference was inconclusive noise and it timed out on
  slower runners.

## 639b admission and history-envelope measurement evidence

Baseline and after-fix measurements on the fixed 486-message fixture (`agent/test/interfaces/runtime/daemon_admission_baseline_probe_test.dart`) with an external isolate issuing loopback `/health` probes before and during admission:

- Turn admission durable lookups use bounded single-row queries (`SessionMessageRepository.latestActiveDurableMessage`, `latestActiveTurnId`): cold `find_durable_message` dropped 5.10 ms → 0.92 ms (warm 2.65 ms → 0.48 ms) and `post_commit_lookup` 2.54 ms → 0.07 ms (warm 2.30 ms → 0.06 ms), with trace `rows=1`. Parity coverage: `agent/test/interfaces/runtime/session_turn_durable_lookup_test.dart`.
- Admission `/health` tail remains bounded by the synchronous history save and cold runner decode path (`save_history` ~25–41 ms, `ctor` cache-miss ~3.4–8.8 ms); cold max during admission 64.81 ms vs 64.77 ms baseline (within run-to-run noise), burst p95 0.48 ms vs 19.28 ms. No cache/worker architecture was added because the measured remaining tail is not lookup-scan bound. G5 stays open: the recorded target (no full synchronous persistence-pass stall) is not yet demonstrated met by the tail comparison. Admission-ownership/lock independence is covered by `agent/test/interfaces/runtime/daemon_admission_health_barrier_test.dart`: an authenticated loopback `/health` succeeds while a turn is paused on a barrier after owning durable admission (unauthenticated `/health` is rejected; any HTTP/transport failure fails the test). Because that barrier is an async pause, the test is not synchronous-starvation regression coverage and does not prove the unmet `/health` tail target. `LIMIT 1` bounds returned rows, not SQLite scan work for a fresh request-id miss.
- The isolated `session_history` envelope path derives metadata/fork identity from `getSessionRecord` plus the bounded page read (`agent/test/interfaces/platforms/sanad_gateway/history_envelope_metadata_only_test.dart`); cold envelope latency 17.02 ms → 11.54 ms (warm 1.99 ms → 1.53 ms) and `getSession` is never called on that path.

## Windows runtime evidence matrix

Use an isolated worktree runtime and a long session representative of the recorded 486-message baseline. Do not switch or restart another active runtime.

| Check | Evidence required |
|---|---|
| Warm repetition | Two completed root turns against the same long session plus one new-session control. A third long-session provider turn was waived at the user's request to avoid unnecessary context-token consumption and must not be claimed. |
| Start boundary | Timestamp of the Agent incoming-session event |
| End boundary | Timestamp of `AgentRunner` entering thinking/first provider preparation |
| Comparison | Each sample compared with the recorded 14.3–19.2 second range; do not combine long- and new-session samples into one median |
| Correctness | One durable root user row per request, stable retry identity, and no recovery or history-order regression |
| Isolation | Runtime source, isolated Home, ports, branch, and session id recorded so the result is reproducible without exposing machine-specific paths |

### Recorded Windows evidence

| Sample | Boundaries | Result | Interpretation |
|---|---|---:|---|
| Long session, first measured turn | `20:06:49.590` incoming → `20:06:59.812` thinking | 10.222s | Below baseline despite one-time healing of an unanswered historical tool call |
| Long session, clean warm reuse | `20:08:30.354` incoming → `20:08:35.935` thinking | 5.581s | Clean revision-validated reuse path; below baseline |
| New-session control | `20:10:13.504` matching request event → `20:10:18.478` thinking | 4.974s | Separate control, not a long-session sample; including the creation event at `20:10:13.466` gives 5.012s |

The isolated run used Agent port `58117`, Client VM Service port `51250`, and long-session id `72947eee-dd44-408b-a027-99d019546492`. Its copied test Home had a separate identity and no active execution state. The test also exposed delayed Windows provider readiness; that root Agent startup/list problem and the secondary premature Client setup screen are now owned by `docs/plans/tasks/97g-readiness-and-loading.md`; historical evidence remains in `docs/plans/done/agent-windows-intermittent-tool-and-history-latency.md`.

## Failure triage

- If metadata lookup fails on malformed message JSON, inspect for a hidden call to full session hydration. Turn admission durable lookups (`latestActiveDurableMessage`, `latestActiveTurnId`) and the `session_history` envelope (`getSessionRecord` + page read) must stay narrow and never call `getSession`; `agent/test/interfaces/runtime/session_turn_durable_lookup_test.dart` and `agent/test/interfaces/platforms/sanad_gateway/history_envelope_metadata_only_test.dart` assert this boundary.
- If a retry changes revision or identity, inspect append transaction ownership and raw `request_id` matching.
- If an external mutation is not observed, compare the persisted revision with the cached revision before inspecting LRU behavior.
- If latency remains near baseline after history regressions pass, continue in `docs/plans/tasks/97f-agent-responsiveness.md`; instruction, skill, and MCP caches require a bounded path/size/mtime validation contract, no timers or watchers, and measured before/after evidence before they are added.
- If a trace contains `trace_truncated` or repeated lines for stream chunks/tool events, inspect the emitting path: markers are bounded per stage or per save, never per event or per delta.
