---
title: "مواصفات قاعدة البيانات المحلية للوكيل"
description: "تصميم جداول قاعدة البيانات المحلية (SQLite - state.db) التابعة للوكيل sanad-agent لحفظ الجلسات وتفاصيل التعليق."
---

# مواصفات قاعدة البيانات المحلية للوكيل | Local Agent Database Schema Specification

This document provides a technical specification of the local SQLite database (`state.db`) managed dynamically by the `sanad-agent` Dart daemon on the user's host machine.

Hosted gateway services may use their own server-side persistence, which is outside this repository. This page documents only the local SQLite state owned by the open-source agent.

---

## 1. Local Database Storage Path
To ensure complete user privacy and offline functionality, all conversation logs, local workspace mapping, provider instance metadata, and logical agent settings are saved directly on the host machine.

### `state.db` — Single Agent State Database (All tables)
- **Default macOS/Linux:** `$HOME/.sanad/state.db` (usually `~/.sanad/state.db`)
- **Default Windows:** `%USERPROFILE%\.sanad\state.db`
- **Isolated `sanad-dev` runtime:** `$SANAD_HOME/state.db`. Each linked Git worktree receives one distinct Sanad Home containing both runtime state and identity/provider configuration; the primary checkout uses the ordinary home. External test harnesses may still redirect only state through `SANAD_STATE_HOME`.

`state.db` is owned by a single [AgentStateDatabase](../../agent/lib/evolution/db/agent_state_database.dart) connection (registered as a lazy singleton in DI). It enables `PRAGMA foreign_keys = ON`, runs in WAL journal mode with a 5000ms `busy_timeout`, and applies **all** schema — sessions, messages, scheduled tasks, suspended checkpoints, Plan 29 provider tables (`provider_instances`, `provider_model_cache`, `recent_model_selections`), **and** `agent_maintenance_state` — through one ordered list of per-domain modules under `agent/lib/evolution/db/schema/` (see §10). It also applies the in-place migrations: legacy workspace identity, the `sessions.last_user_message_at` and workspace-id backfill, Plan 53b compaction, and the Plan 83 workspace security policy table. One shared bounded policy (`BusyRetryPolicy`) retries SQLite busy/locked contention up to 3 times with progressive backoff (50/100/200ms) and a structured warning per retry, rethrowing the underlying `SqliteException` when exhausted: outer transactions, schema initialization, migrations, and database-wide `VACUUM` use it, and so does every `SqliteTransaction` write boundary, which takes its lock at `BEGIN IMMEDIATE` and retries only that `BEGIN`, so a raw boundary never repeats a caller's action (a raw helper that joins `AgentStateDatabase.transaction` is still subject to that outer owner's established replay on an escaping busy, and deferred read snapshots stay unretried). a raw boundary retries that `BEGIN` once, so a fully contended acquisition gives up after a measured 10.6s (two waits at the connection's busy timeout plus one 50ms delay) with no busy timeout ever changed; WAL/SHM sidecars (`state.db-wal`, `state.db-shm`, `state.db-journal`) are secured owner-only by `SanadHomeBootstrap.secureDatabaseFilesSync`. `SessionDB`, `ProviderInstanceRepository`, and startup maintenance share this one connection and never open `state.db` a second time. There is no `providers.db`.

When constructed without an injected `SessionManager`, suspended-checkpoint and resume collaborators acquire one only when a persistence or resume operation first needs session state. Constructing an unused standalone collaborator, including a test double that overrides its persistence methods, does not open or migrate `state.db`; production DI continues to inject the shared manager explicitly.

Plan 29 provider tables hold **no secrets**; API keys and OAuth tokens live only in the `SecretStore` (the Agent vault `providers:` namespace), keyed by instance UUID.

---

## 2. SQLite Entity-Relationship Diagram

```mermaid
erDiagram
    sessions ||--o{ messages : "contains"
    sessions ||--o{ suspended_checkpoints : "registers"
    scheduled_tasks ||--o{ scheduled_task_runs : "history"
    
    sessions {
        text session_id PK
        text model
        text title
        text title_status "pending | final"
        text workspace_id
        text metadata "JSON Blob"
        integer route_revision "Independent route ordering"
        text route_updated_at
        text created_at
        text updated_at
        text last_user_message_at
        integer history_revision
        text lineage_id
        text parent_session_id
        text forked_from_message_id
        text forked_from_turn_id
        integer fork_sequence
        text lineage_base_title
        text fork_request_id
    }
    
    messages {
        integer id PK "AUTOINCREMENT"
        text session_id FK
        text data "JSON String"
        text message_id UK
        text turn_id
        text history_status "active | superseded"
        text superseded_by_turn_id
        text input_kind "root_turn | steer"
        text request_id
        text run_id
        text origin_message_id
    }
    
    scheduled_tasks {
        text id PK
        text task
        text session_id
        text kind
        integer interval_minutes
        text at_time
        text weekdays
        integer month_day
        text zone
        text next_run_at
        text run_at
        text created_at
        text updated_at
        text last_run_at
        text last_status
        integer enabled
        text name
        text owner_kind "model | user"
        text conversation_mode "continuous | new_each_run"
        text run_session_id
        text workspace_id
        text provider_instance_id
        text model
    }

    scheduled_task_runs {
        text id PK
        text schedule_id FK
        text run_at
        text status "running | succeeded | failed | skipped"
        text trigger "scheduled | manual | recovery"
        integer duration_ms
        text error
        text session_id
        text message_id
        text created_at
    }
    
    suspended_checkpoints {
        text checkpoint_id PK
        text session_id FK
        text request_id UK
        text tool_call_id
        text tool_name
        text status "awaiting_permission | decision_ready | executing_tool"
        text tool_arguments "JSON String"
        text permission_payload "JSON String"
        text resolved_decision "JSON String"
        text created_at
        text updated_at
    }
```

---

## 3. Table Specifications

### 3.1. `sessions` Table
Stores active and historical chat threads/sessions configured locally for the device.

| Column | Type | Constraints | Description |
|---|---|---|---|
| `session_id` | `TEXT` | Primary Key | UUID identifying the chat thread |
| `model` | `TEXT` | Non-null | Active LLM model selected for the session |
| `title` | `TEXT` | Nullable | User-friendly conversation title or automatic first-message placeholder |
| `title_status` | `TEXT` | Non-null, default `final`, checked `pending \| final` | Durable ownership state: only `pending` titles may be replaced by background/startup generation; migration defaults existing rows to `final` |
| `workspace_id` | `TEXT` | Nullable | Stable UUID referencing the logical workspace identity; never a filesystem path |
| `metadata` | `TEXT` | Nullable | JSON string storing metrics and run stats |
| `route_revision` | `INTEGER` | Non-null, default `1` | Monotonic ordering for provider/model route mutations; independent from execution revision |
| `route_updated_at` | `TEXT` | Nullable only during legacy migration | ISO8601 timestamp of the current durable route revision |
| `created_at` | `TEXT` | Non-null | ISO8601 creation date string |
| `updated_at` | `TEXT` | Non-null | ISO8601 update date string |
| `last_user_message_at` | `TEXT` | Non-null after migration backfill | Canonical ordering timestamp used by `get_sessions` keyset pagination |
| `history_revision` | `INTEGER` | Non-null, default `0` | Compare-and-swap token for active-history mutations; independent from execution and route revisions |
| `displayed_history_generation` | `INTEGER` | Non-null, default `0` | Durable rewrite token for Client-retained history windows (PR 536); owned by `DisplayedHistoryGeneration`, bumped in the owning write transaction only when displayed rows are rewritten non-append-wise, and published with every history page |
| `lineage_id` | `TEXT` | Non-null after Task 52 backfill | Stable fork-tree identity; independent of any one session row lifetime |
| `parent_session_id` | `TEXT` | Nullable | Immediate parent session; SET NULL when that parent is deleted |
| `forked_from_message_id` | `TEXT` | Nullable | Source final-answer `message_id` for a forked session |
| `forked_from_turn_id` | `TEXT` | Nullable | Source turn that owns that final answer |
| `fork_sequence` | `INTEGER` | Non-null, default `0` | Unique increasing integer per `lineage_id`; `0` is a root session |
| `lineage_base_title` | `TEXT` | Nullable | Title snapshot used for daemon-assigned `(n) <base>` names |
| `fork_request_id` | `TEXT` | Nullable, unique when present | Idempotency key for `session.fork` |

#### Session Title Ownership

- New automatic first-message snippets use `title_status = pending`; an explicit client title uses `final` immediately.
- Intelligent generation and startup recovery update `title` only when both the captured title and `pending` status still match, then atomically set `title_status = final`.
- Manual rename always sets `final`, so delayed background work cannot overwrite it. Legacy rows are migrated to `final` to avoid reinterpreting existing user titles as placeholders.

#### Session Ordering and Pagination Notes

- `last_user_message_at` is stored in normalized UTC ISO8601 format and is the authoritative primary sort key for session list queries.
- After creation, the daemon updates `last_user_message_at` only when a canonical user message or steer is accepted. A newly created fork initializes this ordering timestamp to its atomic fork commit time so the child leads the session list; copied message timestamps remain historical. Startup idempotently repairs older fork rows whose ordering timestamp predates `created_at`. Assistant/tool/system persistence must not mutate session ordering.
- Blank `workspace_id` values are normalized to `NULL` so `unscoped_only` queries can use a stable `workspace_id IS NULL` filter.
- `saveSession` uses `created_at` as the fallback only on the initial INSERT path. Later UPSERTs that omit `last_user_message_at` must preserve the stored ordering value instead of resetting it.
- Migration/backfill of `last_user_message_at` is idempotent and batched: only dirty rows are rewritten, and large legacy sets must not exceed SQLite variable limits.
- `AgentStateDatabase` now maintains the indices `idx_sessions_ordering`, `idx_sessions_workspace_ordering`, and `idx_messages_session_id` to support session pagination and migration backfill efficiently.

### 3.2. `messages` Table
Maintains message history. Messages are serialized as JSON blobs in the `data` column to support flexible metadata and nested tool parameters. Task 51 adds first-class identity and activity columns so history queries do not parse JSON to decide visibility. Normal reads use `history_status = 'active'` ordered by `id`. See [section 7](#7-session-history-identity-task-51).

| Column | Type | Constraints | Description |
|---|---|---|---|
| `id` | `INTEGER` | Primary Key, Autoincrement | Physical insert-order cursor; not a protocol identity |
| `session_id` | `TEXT` | Foreign Key (`sessions.session_id`), ON DELETE CASCADE | Associated chat thread |
| `data` | `TEXT` | Non-null | JSON string mapping to the protocol `Message` |
| `message_id` | `TEXT` | Unique, Non-null after Task 51 backfill | Stable identity of this history record |
| `turn_id` | `TEXT` | Non-null after Task 51 backfill | Execution-attempt identity shared by the attempt's records |
| `history_status` | `TEXT` | Non-null, checked `active \| superseded`, default `active` | Visibility for normal history, timeline, and model context |
| `superseded_by_turn_id` | `TEXT` | Nullable | Replacement `turn_id` after soft rewind |
| `input_kind` | `TEXT` | Nullable, checked `root_turn \| steer` | Set for user-originated records; null for assistant/tool/system. New writes (including promoted send-now rows and new steers) are `root_turn`; `steer` is legacy read-only compatibility |
| `request_id` | `TEXT` | Nullable | Extracted command/steer correlation; never inferred from text |
| `run_id` | `TEXT` | Nullable | Extracted execution owner when present |
| `origin_message_id` | `TEXT` | Nullable | Source `message_id` for a copied fork row; the copied row has a new `message_id` |

Normal reads use `history_status = 'active'` ordered by `id`. Audit or recovery paths that need superseded rows must request them explicitly. Pagination and fork copy the same active ordered prefix and must not use hydration indexes as keys.

#### Message identity for compaction (Plan 53)

- `messages.id` is the **only** durable identity used by compaction source/tail ranges. In-memory list indices inside `AgentRunner` are never persisted on boundary rows.
- Compaction must not delete or rewrite summarized rows. Canonical history remains fully queryable for timeline pagination (Task 47).
- `SessionDB.replaceMessages` remains the replay/supersession and semantic-rewrite path (Task 51) and bumps `sessions.history_revision` in the same write path (Plan 53b). It is not the ordinary root-user append path.
- Normal root-user acceptance inserts one identified active row and updates `last_user_message_at` plus `history_revision` in one owner transaction. A repeated non-empty raw `request_id` returns the existing active root row without advancing the revision or rewriting the historical prefix.
- Separate steered and send-now promoted rows are ordinary root-user rows (`input_kind: root_turn`): each owns its own `message_id`, carries a raw `request_id`, and is replay-eligible. Legacy embedded steer rows retain `input_kind: steer` and stay read-only and non-replayable; schema initialization never rewrites them.
- Session-record reads return route, workspace, title, lineage, ordering, and revision columns without querying or decoding `messages`. Full hydration is explicit and may reuse a bounded in-memory history only while its stored revision equals `sessions.history_revision`.
- The terminal commit is the only writer of `metadata.terminal_work_item_id` and `metadata.terminal_generation`. Stamping an existing row in place bumps `sessions.history_revision` in the same transaction, so a revision-keyed history cache cannot serve the unstamped copy. `SessionMessageRepository` history rewrites carry the stored stamp forward to any replacement with the same `message_id` that lacks one (Task 111).
- Terminal provider or deterministic local failures persist one display-only assistant row in `messages` with no schema DDL: `metadata.display_kind = failed_turn` and the descriptor/root identity fields live in message metadata. The same atomic transaction transitions the owned work item to `cancelled`, deletes the session recovery-notice row, and recomputes the execution snapshot. Descriptor `actions` always include `retry` for every failure class, while `change_provider` keeps each class's existing `uiActions` behavior and order; the row is excluded from provider history, compaction, terminal classification, fork terminality, search, and replay-root selection, and a soft rewind supersedes it with the replaced tail.
- A top-level `metadata`-only patch updates the existing row in place because compaction summaries and semantic anchors exclude that envelope. Role, content, tool, reasoning, and provider-state changes still rewrite the changed suffix so an unsafe summary cannot remain active.

### 3.2.1. `session_compaction_operations` Table (Plan 53b — implemented Gate B1)

Durable compaction lifecycle rows. Internal summaries are stored here, never as extra `messages` rows. A soft-rewind marks affected terminal rows superseded through `superseded_by_turn_id` while keeping `status` (`completed`/`failed`), summary, and diagnostics stored for lookup; marked rows are excluded from active projection boundaries, lifecycle hydration, and fork cloning.

A materialized session fork clones every non-superseded terminal operation ordered inside its selected message prefix. Each clone owns a new `compaction_id`; its source/tail endpoints are remapped to newly inserted child `messages.id` values and its tail anchor is recomputed in the same transaction. `started` operations and operations whose marker follows the selected final answer are not copied. The latest eligible copied completed row drives the child model projection, while all copied terminal rows remain available for timeline hydration.

| Column | Type | Constraints | Description |
|---|---|---|---|
| `compaction_id` | `TEXT` | Primary Key | Operation UUID |
| `session_id` | `TEXT` | FK → `sessions`, ON DELETE CASCADE | Owning session |
| `trigger` | `TEXT` | CHECK `manual\|auto\|overflow` | Why compaction started |
| `status` | `TEXT` | CHECK `started\|completed\|failed` | Lifecycle state |
| `source_history_revision` | `INTEGER` | NOT NULL, `>= 0` | `sessions.history_revision` at snapshot freeze |
| `source_start_message_id` | `INTEGER` | NOT NULL | Inclusive summarized head start (`messages.id`) |
| `source_end_message_id` | `INTEGER` | NOT NULL | Inclusive summarized head end |
| `tail_start_message_id` | `INTEGER` | NOT NULL | Inclusive verbatim tail start |
| `tail_end_message_id` | `INTEGER` | NOT NULL | Inclusive verbatim tail end |
| `tail_end_anchor_fingerprint` | `TEXT` | nullable | SHA-256 semantic identity used to relocate a rewritten tail end without storing message content |
| `tail_end_anchor_ordinal` | `INTEGER` | nullable, > 0 | Occurrence of that semantic identity at claim time |
| `provider_instance_id` | `TEXT` | NOT NULL | Summarizer route instance |
| `model_id` | `TEXT` | NOT NULL | Summarizer model |
| `template_id` | `TEXT` | NOT NULL | Provider template metadata |
| `protocol` | `TEXT` | NOT NULL | Provider protocol id |
| `normalized_base_url` | `TEXT` | NOT NULL | Normalized base URL (no secrets) |
| `config_revision` | `INTEGER` | NOT NULL | Route config revision |
| `credential_revision` | `INTEGER` | NOT NULL | Route credential revision |
| `context_window_tokens` | `INTEGER` | Nullable | Present when terminal metrics recorded |
| `estimated_request_tokens_before` | `INTEGER` | Nullable | Pre-compaction estimate |
| `estimated_request_tokens_after` | `INTEGER` | Nullable | Post-compaction estimate |
| `before_measurement_kind` | `TEXT` | NOT NULL DEFAULT `estimated`, CHECK `estimated\|confirmed\|mixed` | Provenance of the pre-compaction pressure value |
| `provider_confirmed_request_tokens_after` | `INTEGER` | Nullable, `>= 0` | First provider-reported input usage after the completed boundary became active; write-once reconciliation |
| `retained_tail_tokens` | `INTEGER` | Nullable | Tail budget metric |
| `duration_ms` | `INTEGER` | Nullable | Wall duration when terminal |
| `summarization_input_tokens` | `INTEGER` | Nullable, `>= 0` | Provider-reported input tokens consumed by summarization attempts |
| `summarization_cached_input_tokens` | `INTEGER` | Nullable, `>= 0` | Provider-reported cached input tokens for summarization |
| `summarization_cache_write_tokens` | `INTEGER` | Nullable, `>= 0` | Provider-reported cache-write/creation tokens |
| `summarization_output_tokens` | `INTEGER` | Nullable, `>= 0` | Provider-reported summary output tokens |
| `summarization_reasoning_tokens` | `INTEGER` | Nullable, `>= 0` | Provider-reported reasoning tokens |
| `summarization_attempts` | `INTEGER` | NOT NULL DEFAULT `0`, `>= 0` | Provider attempts across primary/corrective or bounded recovery passes |
| `internal_summary_json` | `TEXT` | Nullable | Redacted structured summary; **completed only** |
| `failure_reason` | `TEXT` | Nullable | Enum wire name; **failed only** |
| `failure_detail_json` | `TEXT` | Nullable | Redacted diagnostics; optional |
| `started_at` | `TEXT` | NOT NULL | ISO8601 UTC |
| `completed_at` | `TEXT` | Nullable | ISO8601 UTC; set once at terminal transition |
| `superseded_by_turn_id` | `TEXT` | Nullable | Replacement turn id set by soft rewind; marks the terminal operation superseded while retaining the row for diagnostics |

Indexes (B1):

- Partial unique: one `started` row per `session_id`.
- Lookup: `(session_id, completed_at DESC)` where `status = 'completed'` for latest authoritative boundary.

#### `sessions.history_revision` column (Plan 53b — implemented Gate B1)

| Column | Type | Constraints | Description |
|---|---|---|---|
| `history_revision` | `INTEGER` | NOT NULL DEFAULT `0`, CHECK `>= 0` | Monotonic CAS revision bumped on message insert/delete/replace |

See `docs/technical/context_compaction.md` §8 for activation CAS and Task 51/52 invalidation rules.

### 3.3. `scheduled_tasks` Table
Tracks automation tasks and scheduled recurring loops that the daemon runs asynchronously (Task 112a, Decision D8). Task 139 adds the owner, conversation, and dispatch-route columns that let a schedule belong to a device-owner command and run inside a conversation it created.

Ownership: the table schema and its migration live in `agent/lib/evolution/db/schema/scheduling_schema.dart`; every read and write goes through `ScheduledTaskRepository` (`agent/lib/evolution/db/scheduled_task_repository.dart`) behind the `SessionDB` facade, and `CronScheduler` is the only caller that mutates rows. `sanad schedule list` reads the table through a separate read-only connection (`AgentStateDatabase.readOnlyAtPath`) and never migrates it; see `docs/technical/sanad_cli_architecture.md` §11.

| Column | Type | Constraints | Description |
|---|---|---|---|
| `id` | `TEXT` | Primary Key | Unique task identifier |
| `task` | `TEXT` | Non-null | Task details or command prompt to execute |
| `session_id` | `TEXT` | Non-null | Originating conversation thread; empty string for a user-owned `continuous` schedule whose conversation does not exist yet, in which case `owner_kind` carries the meaning and no payload presents the empty string as an identity |
| `kind` | `TEXT` | Non-null DEFAULT `'once'` | Recurrence kind (`once`, `interval`, `daily`, `weekly`, `monthly`) |
| `interval_minutes` | `INTEGER` | Nullable | Interval duration in minutes (for `interval`) |
| `at_time` | `TEXT` | Nullable | Wall-clock `HH:MM` time (for `daily`, `weekly`, `monthly`) |
| `weekdays` | `TEXT` | Nullable | Comma-separated weekdays e.g. `mon,wed,fri` (for `weekly`) |
| `month_day` | `INTEGER` | Nullable | Day of month 1..31 (for `monthly`) |
| `zone` | `TEXT` | Non-null DEFAULT `'local'` | Timezone (`local` or fixed UTC offset `Z`, `+HH:MM`, `-HH:MM`) |
| `next_run_at` | `TEXT` | Nullable only for rows an older agent inserted (backfilled at the next open); always written by the current agent | ISO8601 UTC timestamp of next scheduled execution; the only column the current agent reads for scheduling |
| `run_at` | `TEXT` | Nullable on new tables; still `NOT NULL` on tables created before Task 112 | Legacy mirror of `next_run_at`, written on every save and never read for scheduling (only the read-only `sanad schedule list` inspection reads it, with the migration precedence), so an older agent (rollback) on the same Home keeps working |
| `created_at` | `TEXT` | Non-null | ISO8601 UTC creation timestamp |
| `updated_at` | `TEXT` | Nullable only for rows an older agent inserted (backfilled from `created_at` at the next open) | ISO8601 UTC last update timestamp |
| `last_run_at` | `TEXT` | Nullable | ISO8601 UTC timestamp of previous execution (preserved without change on skipped occurrences) |
| `last_status` | `TEXT` | Nullable | Status of previous execution (`fired`, `skipped_missed`, `error`) |
| `enabled` | `INTEGER` | Non-null DEFAULT `1` | `1` while the schedule is active. Startup restore already skips a row whose value is `0`, so a `0` row never fires; Task 139's pause/resume lifecycle control (item 139-02) is the writer of that state |
| `name` | `TEXT` | Nullable | Optional display name; a null name means the list derives its label from `task` |
| `owner_kind` | `TEXT` | Non-null DEFAULT `'model'` | Who may mutate the row: `model` (created by a model turn; mutable by its owning conversation and by device-owner authority) or `user` (created by a device-owner command; mutable by device-owner authority only). Set by the receiving command family, never read from a payload, written once at insert, and immutable afterwards |
| `conversation_mode` | `TEXT` | Non-null DEFAULT `'continuous'` | `continuous` reuses one conversation created on the first dispatch; `new_each_run` creates a fresh conversation per run |
| `run_session_id` | `TEXT` | Nullable | The conversation runs append to. Empty until a user-owned `continuous` schedule's first dispatch creates it; a model-owned row mirrors its owning conversation |
| `workspace_id` | `TEXT` | Nullable | Workspace the schedule's conversation is created in |
| `provider_instance_id` | `TEXT` | Nullable | Provider instance the schedule's conversation runs on |
| `model` | `TEXT` | Nullable | Model the schedule's conversation runs on |

#### Migration Note (Task 112a)
Pre-existing rows from earlier versions migrate automatically via an idempotent guarded migration:
- The migration is strictly additive: no column is renamed, dropped, or tightened. `run_at` is kept (and keeps its legacy `NOT NULL` on old tables); `next_run_at` and the D8 columns are added beside it as nullable or defaulted columns, so the pre-112 `INSERT (id, task, run_at, session_id, created_at)`, its `ON CONFLICT` upsert, and `SELECT ... ORDER BY run_at` keep working for an older agent on the same Home.
- At every open, `next_run_at` takes the value of `run_at` wherever they differ (current writes keep them equal, so a difference means an older agent wrote last), and `run_at` is filled from `next_run_at` where it is empty.
- Rows default to `kind = 'once'`, `zone = 'local'`, `enabled = 1`, and `updated_at = created_at`.
- An index `idx_scheduled_tasks_next_run` is created on `next_run_at ASC`.
- Repeated migration execution is an idempotent no-op.

#### Migration Note (Task 139 — owner, conversation, and route columns)
- The seven columns above are appended after `enabled` in the `CREATE TABLE` **and** in the `ALTER TABLE` sequence, so a fresh database and a migrated one keep the same trailing column order.
- They are nullable or defaulted, so a pre-139 row becomes `owner_kind = 'model'` with `conversation_mode = 'continuous'`, a null `name`, and null route columns — exactly how it already behaved. An older agent's `INSERT` that names none of them keeps working.
- The migration backfills `owner_kind = 'model'` and `conversation_mode = 'continuous'` wherever they are null or blank, and leaves the remaining five columns null.
- `scheduled_task_runs` is created on every open (`CREATE TABLE IF NOT EXISTS`), so an existing Home gains the run history table without touching a single schedule row.
- Three consecutive opens leave the schema and every row byte-identical.

#### Write rules (Task 139 — owner and settings are insert-only)
- The upsert is **insert-only** for the seven Task 139 columns. `ScheduledTaskRepository.saveScheduledTask` names them in the `INSERT` and never in its `ON CONFLICT ... DO UPDATE SET` list, so a re-save keeps them byte-for-byte.
- This is required, not stylistic: `CronScheduler` re-saves a schedule after every run and on every state change with the legacy parameters only. If a re-save overwrote the new columns, the first run of a user-owned schedule would reset it to `owner_kind = 'model'` — handing a user-owned schedule to the model authority — and erase its `name`, `run_session_id`, and route.
- `owner_kind` is therefore written once at insert and is immutable afterwards. No repository method changes it, and the model path cannot produce `'user'` (D5).
- `ScheduledTaskRepository.updateScheduleSettings` is the single edit path for the six editable settings: `name`, `conversation_mode`, `run_session_id`, `workspace_id`, `provider_instance_id`, `model`. An omitted parameter keeps its stored value, an explicit `null` clears the column, it bumps `updated_at`, and it never touches `owner_kind`. `SessionDB` exposes it as delegation only.

### 3.3.1. `scheduled_task_runs` Table
Per-run history of a schedule (Task 139, decisions S7, S8, D2, D9). One row per dispatch attempt: the row starts `running` when dispatch is accepted and reaches exactly one terminal state.

Ownership: the table DDL lives in `agent/lib/evolution/db/schema/scheduling_schema.dart`; every read and write goes through `ScheduledTaskRunRepository` (`agent/lib/evolution/db/scheduled_task_run_repository.dart`), which `SessionDB` exposes beside the schedule repository. `CronScheduler` and the owners it delegates to are the only writers, as they are for `scheduled_tasks`.

| Column | Type | Constraints | Description |
|---|---|---|---|
| `id` | `TEXT` | Primary Key | Run identity, `run_<microseconds>` |
| `schedule_id` | `TEXT` | Non-null | Parent schedule |
| `run_at` | `TEXT` | Non-null | ISO8601 UTC instant of the attempt |
| `status` | `TEXT` | Non-null | `running`, `succeeded`, `failed`, or `skipped` (a missed occurrence that never ran) |
| `trigger` | `TEXT` | Non-null | `scheduled`, `manual` (Run now, including on a paused schedule), or `recovery` |
| `duration_ms` | `INTEGER` | Nullable | Dispatch acceptance to terminal state; null while running |
| `error` | `TEXT` | Nullable | Bounded, already redacted failure text; never command output, file content, or timeline text |
| `session_id` | `TEXT` | Nullable | The conversation the run appended to |
| `message_id` | `TEXT` | Nullable | Identity of the run's user message, written when that message commits; the anchor "Open conversation" jumps to |
| `created_at` | `TEXT` | Non-null | ISO8601 UTC row creation |

Index: `idx_scheduled_task_runs_schedule_run_at` on `(schedule_id, run_at DESC)`.

- A terminal transition is a compare-and-set from `running`, so a run is never double-terminal and a second observation changes nothing.
- Retention is a write-side policy, never a read-side one: the newest 200 rows per schedule and nothing older than 90 days survive a prune (`ScheduledTaskRunRetention`). A history page is therefore a faithful slice of what was retained.
- Deleting a schedule deletes its run rows in the same transaction and touches no session or message. Deleting a *conversation* never deletes run rows.
- `last_run_at` and `last_status` on `scheduled_tasks` keep their existing meaning for compatibility; this table is the history of record.

### 3.4. `suspended_checkpoints` Table
Persists agent execution states when suspended for manual user approvals or clarifying questions.

| Column | Type | Constraints | Description |
|---|---|---|---|
| `checkpoint_id` | `TEXT` | Primary Key | Checkpoint tracking UUID |
| `session_id` | `TEXT` | Non-null | Conversation session owning the suspension (no foreign key; session deletion removes these rows) |
| `request_id` | `TEXT` | Unique, Non-null | Socket event correlation identifier |
| `tool_call_id` | `TEXT` | Non-null | ID of the specific pending tool call |
| `tool_name` | `TEXT` | Non-null | Target command or MCP tool name |
| `status` | `TEXT` | Non-null | Suspension status (`awaiting_permission`, `decision_ready`, `executing_tool`, or `notification_pending`; the last keeps only a withdrawal identity and is never recovered); older rows may contain `resuming`, `approved`, or `denied` |
| `tool_arguments`| `TEXT` | Non-null | JSON payload of proposed parameters |
| `permission_payload`| `TEXT` | Non-null | UI presentation metadata |
| `resolved_decision` | `TEXT` | Nullable | Sanitized JSON decision stored by the same conditional claim that leaves `awaiting_permission`; secret decisions carry only outcome and names, never values |
| `created_at` | `TEXT` | Non-null | ISO8601 timestamp |
| `updated_at` | `TEXT` | Non-null | ISO8601 timestamp |

An unresolved row whose `tool_call_id` matches the active work item's
`currently_executing_tools` is the durable owner of an interactive wait.
Restart recovery keeps that work item in `waiting`; it does not interpret the
tool call as an interrupted side effect. The first response claims the
checkpoint from `awaiting_permission` to `decision_ready` and stores
`resolved_decision` in that same conditional write; a later allowed permission
marks `executing_tool` before its side effect, while a denial or question
answer remains `decision_ready` until the result transaction deletes it. A
secret decision starts as `not_saved` (no names) and is updated to `stored`
only after the vault write succeeds on the live or restored path; a vault
refusal becomes `failed`. No secret value enters this table. Startup reclaims
a stored unrun decision once; `executing_tool` is never replayed and settles
as interrupted/unknown. Current builds write no `approved` or `denied` rows;
startup retires legacy `approved` rows to `executing_tool` and legacy `denied`
rows to `decision_ready` with `{"allowed":false}` before recovery reads
checkpoints. Saving a live tool result and deleting its answered checkpoint
commit in one transaction on every result-saving path, including while a
background task row is still live, while an unresolved wait is preserved.
Startup removes a checkpoint whose own result is already in history before
reconciliation or recovery, so an older crash row is never resumed again. Only
an unanswered cancelled wait uses the status-checked unresolved delete.

A `notification_pending` row is not an interactive wait: it keeps only the
identity needed to withdraw an MCP elicitation's notification when muted while
waiting. One bounded pass at Agent start deletes each leftover without sending a
withdrawal. Deleting a conversation removes its session and its pending
checkpoints in one transaction before removing attachment files.

### 3.5. `workspaces` Table

Stores logical workspace identity independently from its current filesystem location.

| Column | Type | Constraints | Description |
|---|---|---|---|
| `id` | `TEXT` | Primary Key | Immutable UUID used by sessions, runtime work, protocol commands, routes, drafts, and cache keys |
| `display_name` | `TEXT` | Non-null | User-editable name shown by Sanad; changing it does not rename the folder |
| `path` | `TEXT` | Non-null, Unique | Current normalized filesystem path; it may be changed by the Change Path action |
| `source` | `TEXT` | Non-null | Creation/import source such as `created`, `existing`, or `migrated_session` |
| `created_at` | `TEXT` | Non-null | ISO8601 creation timestamp |
| `updated_at` | `TEXT` | Non-null | ISO8601 metadata/path update timestamp |

Folder availability is derived at runtime and is not persisted. A missing folder therefore does not delete the workspace row or its sessions. Workspace queries return `availability: available | missing` and the last known path.

Rows are written only by an explicit registration: `workspace.create` (a picked or new folder), `workspace.relocate`, a managed create, or the legacy migration below. Resolving a workspace id or path is a read and never inserts a row, so an execution root, worktree, or working directory that was never registered keeps its `exec_root:` identity instead of becoming an empty workspace.

The explicit `workspace.remove` operation deletes this row only. It does not
delete the path or its contents and does not cascade into session or message
tables; existing conversation rows retain the removed workspace UUID as
historical metadata.

Legacy databases with `workspaces(path PRIMARY KEY)` are migrated atomically. The migration generates one UUID per distinct old path, updates session and recoverable runtime workspace columns, rewrites nested persisted `workspace_id` values where safe, and creates a workspace row for a path referenced only by a legacy session.

### 3.6. `user_secret_metadata` Table (Task 140)

Non-secret metadata for user secrets. The **value** of a user secret lives only in the Agent vault's `custom:` namespace, owned by `UserSecretVault`; this table holds the fields Settings → Privacy & Security displays beside a name and nothing about the value. No value, no hash of a value, and no prefix of a value ever enters a column here.

Ownership: the DDL lives in `agent/lib/evolution/db/schema/user_secrets_schema.dart`, applied last in `_createSchemaAndMigrate`. Every read and write goes through `UserSecretMetadataRepository` (`agent/lib/evolution/db/user_secret_metadata_repository.dart`); `UserSecretCatalog` and the Task 84 acquisition path reach the table only through it.

| Column | Type | Constraints | Description |
|---|---|---|---|
| `name` | `TEXT` | Primary Key, NOT NULL | The vault name; the only identity of a user secret |
| `description` | `TEXT` | Nullable | User-authored, at most 256 characters after trimming; blank is stored as `NULL`; never derived from a value |
| `source` | `TEXT` | NOT NULL, CHECK `agent_request \| user` | How the **current** value arrived: `agent_request` through the Task 84 composer card, `user` through the Settings command. A replacement records the path that wrote the current value |
| `created_at` | `TEXT` | NOT NULL | ISO-8601 UTC; written once |
| `updated_at` | `TEXT` | NOT NULL | ISO-8601 UTC; advances on every replacement |

`name` is declared `NOT NULL` explicitly because SQLite permits a NULL in a non-INTEGER primary key, and a row whose identity is NULL would describe no secret. `source` has no database default: every writer states how the value arrived, so a row can never claim an origin nobody recorded.

#### Migration Note (Task 140)

The migration is one `CREATE TABLE IF NOT EXISTS` appended after every pre-existing schema module:

- Additive and idempotent. An existing Home gains one empty table on its next open; no existing table, column, index, trigger, or row changes, and a second and third open are byte-identical no-ops.
- An older agent on the same Home keeps working because it never reads the table.
- Nothing is backfilled. A secret that already exists in the vault gets its row from the catalog's repair-on-read rule below.

#### Write rules (Task 140 M3, M5)

- **Ordering is vault first, metadata second.** `UserSecretCatalog.set` calls `UserSecretVault.store`, which writes every entry and reads it back. Only a verified vault write is followed by a metadata row.
- A verified vault write is **never** reported as a failure because the metadata write failed; the row is repaired on the next catalog read.
- Metadata is never written for a value the vault refused, and never written when the vault is unavailable.
- Upsert semantics: `created_at` is written at insert only, `updated_at` advances on every write, `source` describes the value stored now, and the passed description is authoritative — an explicit `NULL` or whitespace-only description clears the column.
- `pruneExcept(names)` is the delete path used by the catalog: a metadata row cannot outlive its vault entry, so a `system_secrets` delete action from the model also removes the row on the next read.

#### Repair on read (Task 140 A2)

`UserSecretVault` exposes names only, with no timestamps, so a vault entry may have no metadata row — every secret stored before Task 140, and any row a failed metadata write skipped. `UserSecretCatalog.list()` repairs those in the same read: it inserts a row with `source = agent_request` (the only arrival path this Agent had before the Settings screen existed, so a repair never claims the user typed a value in), `description = NULL`, and both timestamps set to now. A returned entry therefore never carries a null timestamp, and the repair is persisted rather than projected once.

### 3.7. `search_surfaces` and `search_projection_state` (Issue 479)

The write-time conversation-search projection. Design and maintenance rules live
in [conversation_search_projection.md](conversation_search_projection.md).

`search_surfaces` holds one row per searchable surface:

| Column | Meaning |
|---|---|
| `surface_id` | integer primary key |
| `session_id` | owning session (`ON DELETE CASCADE`) |
| `message_row_id` | `messages.id` for a message surface, `NULL` for a title (`ON DELETE CASCADE`) |
| `surface_kind` | `title`, `user_message`, `final_answer`, or `thought` |
| `anchor_ordinal` | the surface's ordinal inside its message, as the history anchor names it |
| `candidate_priority` | `0` final answer, `1` user message, `2` visible thought, `3` non-terminal text body |
| `normalized_text` | the only searchable form of the text |
| `source_field` | `title`, `content`, or `thought`; where the raw snippet is re-read from |

Indexes: a unique `(message_row_id, surface_kind, anchor_ordinal)` index (NULLs
are distinct, so it constrains message surfaces only), a partial unique
`session_id` index `WHERE surface_kind = 'title'`, and a `session_id` index.
The table has no column for reasoning, tool arguments or results, system
prompts, or compaction text, so those can never become searchable.

`search_projection_state` is the durable completeness watermark: `session_id`
primary key, `complete` (`0`/`1`, `CHECK`-constrained), `ON DELETE CASCADE`. A
session with no row or `complete = 0` has not been rebuilt and is served by the
fallback scan; `complete = 1` means every active row and the title are
represented exactly once. The flag only moves to `1`, and only a rebuild or a
newly created session may raise it. The write path keeps that promise rather than
assuming it: a row and its surfaces commit in one transaction, and a write that
lands below the session's newest row re-derives the successor whose terminality it
can change.

Both tables are additive and are applied last, after `user_secret_metadata`, so
no earlier module's DDL moves. Startup creates them empty and never scans
history; the progressive backfill fills them after the database is serving.

---

## 4. Provider Tables in `state.db` (Plan 29)

Five tables created inside `state.db` (no separate database file) by `AgentStateDatabase`. They store the **Template/Instance** model that separates static provider templates (`ProviderProfile` in `ProviderRegistry`) from user-created connections (`ProviderInstance`), plus the durable provider dispatch hold. The schema is owned by the single `AgentStateDatabase` connection and accessed via `ProviderInstanceRepository` (`sanad-agent/agent/lib/core/provider_runtime/provider_instance_repository.dart`), which shares that connection with `SessionDB`. Secrets never live here — they are stored only in the `SecretStore` (the Agent vault `providers:` namespace), keyed by instance UUID.

### 4.1. Entity-Relationship

```mermaid
erDiagram
    provider_instances ||--o{ provider_model_cache : "caches models"
    provider_instances ||--o{ recent_model_selections : "records picks"
    provider_instances ||--o{ provider_dispatch_holds : "holds usage window"
    provider_instances ||--o{ provider_capability_settings : "stores ability choices"

    provider_instances {
        text id PK "UUID"
        text template_id
        text display_name
        text display_name_lower "case-insensitive unique"
        text protocol
        text auth_method
        text base_url
        text default_model
        text status "draft | ready | needs_auth | error"
        integer is_default
        integer config_revision
        integer credential_revision
        integer requests_per_minute "Plan 30: 0 = unlimited"
        integer allow_auto_failover "Plan 30: auto-failover eligible"
        text created_at
        text updated_at
    }
    provider_model_cache {
        text instance_id PK_FK
        text cache_key PK
        text models_json
        text fetched_at
        text source "live | fallback"
        text endpoint_fingerprint
        integer config_revision
        integer credential_revision
        text last_error "Sanitized one-line summary"
        text last_error_detail "Sanitized structured discovery failure"
    }
    recent_model_selections {
        text instance_id PK_FK
        text model_id PK
        text selected_at
    }
```

### 4.2. `provider_instances`
Stores user-created provider connections. Multiple rows may share the same `template_id` (e.g. `OpenAI Work` and `OpenAI Personal`). The `id` (UUID) is the permanent routing identity and is never derived from `display_name`, so renaming never breaks routing, cache, or sessions.

| Column | Type | Constraints | Description |
|---|---|---|---|
| `id` | `TEXT` | Primary Key | Stable UUID of the connection |
| `template_id` | `TEXT` | Non-null | Backing template (`ProviderProfile.name` or `custom`) |
| `display_name` | `TEXT` | Non-null | User-editable name; unique case-insensitively via `display_name_lower` |
| `display_name_lower` | `TEXT` | Non-null, Unique index | Lowercased name for case-insensitive uniqueness |
| `protocol` | `TEXT` | Non-null | `openai_compatible` \| `anthropic_compatible` |
| `auth_method` | `TEXT` | Non-null | `api_key` \| `custom_endpoint` \| `device_code` \| `loopback` \| `external` |
| `base_url` | `TEXT` | Nullable | Effective endpoint; explicit for `custom` |
| `default_model` | `TEXT` | Nullable | Default model selected for this instance |
| `status` | `TEXT` | Non-null, default `draft` | `draft` \| `ready` \| `needs_auth` \| `error` |
| `is_default` | `INTEGER` | Non-null, default 0 | At most one row may be `1` (enforced in `setDefault` transaction) |
| `config_revision` | `INTEGER` | Non-null, default 1 | Bumps when protocol/base URL/auth method change |
| `credential_revision` | `INTEGER` | Non-null, default 1 | Bumps when the credential is replaced |
| `requests_per_minute` | `INTEGER` | Non-null, default 0 | Compatibility field retained for the dormant local limiter. Task 57 normalizes all rows to `0` (unlimited) during database initialization. |
| `allow_auto_failover` | `INTEGER` | Non-null, default 1 | Plan 30: whether this instance may be auto-selected when another fails |
| `created_at` | `TEXT` | Non-null | ISO8601 timestamp |
| `updated_at` | `TEXT` | Non-null | ISO8601 timestamp |

### 4.3. `provider_model_cache`
Last successful model list per instance (stale-while-revalidate, Plan 29 §10.3). A non-empty success atomically replaces the entry; an empty/error result keeps the previous success. Written by `ProviderModelCacheService` (Stage E).

| Column | Type | Constraints | Description |
|---|---|---|---|
| `instance_id` | `TEXT` | Primary Key (composite), FK → `provider_instances.id` ON DELETE CASCADE | Owning instance |
| `cache_key` | `TEXT` | Primary Key (composite) | Logical cache key (e.g. `default`) |
| `models_json` | `TEXT` | Non-null | JSON array of model ids |
| `fetched_at` | `TEXT` | Non-null | ISO8601 fetch timestamp |
| `source` | `TEXT` | Non-null, default `live` | `live` \| `fallback` |
| `endpoint_fingerprint` | `TEXT` | Nullable | Normalized endpoint fingerprint; mismatch invalidates the cache |
| `config_revision` | `INTEGER` | Non-null | Instance `config_revision` at fetch time |
| `credential_revision` | `INTEGER` | Non-null | Instance `credential_revision` at fetch time |
| `last_error` | `TEXT` | Nullable | Sanitized one-line summary of the last failed discovery (`<reason> from <endpoint>`), consumed by every string surface: readiness reason, `model.snapshot.warning`, `provider.instance.test`, and the CLI. Never a provider response body, a header, or a credential. |
| `last_error_detail` | `TEXT` | Nullable | JSON form of the same failure (`kind`, `status_code`, `message`, `endpoint`) written by `ProviderDiscoveryError.toJson` and read back with `tryRestore`. Rows written by older daemons leave it `NULL`; their `LlmHttpException(<status> ...)` prefix is re-derived without replaying the body. A successful re-discovery sets both columns to `NULL` in the same upsert. |

### 4.4. `recent_model_selections`
Last 5 model picks across the runtime (Plan 29 §10.4). Joined with `provider_instances` so a rename is reflected immediately. Cascade-deleted when the instance is removed.

| Column | Type | Constraints | Description |
|---|---|---|---|
| `instance_id` | `TEXT` | Primary Key (composite), FK → `provider_instances.id` ON DELETE CASCADE | Owning instance |
| `model_id` | `TEXT` | Primary Key (composite) | Selected model id |
| `selected_at` | `TEXT` | Non-null | ISO8601 selection timestamp; upsert moves the pair to the top |

---

### 4.5. `provider_dispatch_holds`

Durable provider-instance hold for a validated usage-window reset (Issue 442). The closed account window belongs to the provider instance, not to a session notice: the row survives a Stop, a route change and a daemon restart, is applied before admission even when the instance's local RPM limit is disabled, and is never shortened by a shorter later hint. It holds no secrets and is not foreign-keyed, so a hold row cannot outlive its meaning through a cascade while the instance is temporarily absent.

| Column | Type | Constraints | Description |
|---|---|---|---|
| `provider_instance_id` | `TEXT` | Primary Key | Provider instance the hold applies to |
| `hold_until` | `TEXT` | Not-null | Canonical UTC ISO8601 instant until which dispatch is held |

`ProviderDispatchHoldRepository` (`agent/lib/core/provider_runtime/provider_dispatch_hold_repository.dart`) owns reads and writes; `ProviderRateLimiter` restores it before admission and `RuntimeRecoveryService` publishes a later effective instant to matching live waiting notices immediately when another session extends it.

### 4.6. `provider_capability_settings`

Plan 746a additive per-ability state (user choices only). One row holds one user choice for one ability of one instance; **an absent row means the ability is enabled**, so shipped definitions derive absent state and no backfill or eager reconciliation write exists. Only the user's choices are persisted: re-enabling an ability deletes its opt-out row, and turning an ability off keeps one `enabled = 0` row and drops any default it held. The table is created last in the ordered module list (`provider_capability_schema.dart`), and `user_version` stays `0`.

| Column | Type | Constraints | Description |
|---|---|---|---|
| `instance_id` | `TEXT` | Not-null, primary key (composite), FK → `provider_instances.id` ON DELETE CASCADE | Owning instance; a delete leaves no orphan row |
| `ability` | `TEXT` | Not-null, primary key (composite) | Closed ability wire name from `provider_abilities.dart`; a row naming an ability this build does not know is ignored on read |
| `enabled` | `INTEGER` | Not-null, default `1` | `0` is the chat/ability opt-out |
| `default_model` | `TEXT` | Nullable | Default model of a non-chat ability |
| `is_default` | `INTEGER` | Not-null, default `0` | One default per non-chat ability, enforced by `idx_provider_capability_single_default` (`UNIQUE (ability) WHERE is_default = 1`) and `CHECK (ability <> 'chat' OR is_default = 0)` |

Turning chat off writes the opt-out row and the `provider_instances.is_default` change in one `SqliteTransaction.joinOrRun` unit, so a failed default write leaves no chat-off row behind. `provider_instances.is_default` stays the **only** chat default: chat never carries a default flag here. `ProviderCapabilitySettingsRepository` (`agent/lib/core/provider_runtime/provider_capability_settings_repository.dart`) is the single owner of this table and `ProviderAbilityService` is the single authority for ability state and the chat off switch. Rollback note: an older Agent opens the same database, ignores this table, keeps its legacy chat default and settings, and its delete cascades the rows away; it ignores the chat-off switch, so a chat-off instance can still be marked default by an older build and the upgraded Agent then reports chat as unassigned and fails closed.

## 5. Persisted Runtime State Tables (post-Plan 30)

`session_runtime_notices` remains the durable source for active recovery banners. `session_suspended_runs` and `session_pending_runs` are legacy compatibility tables from the early Plan 30 draft; the durable work-state source of truth is now `session_work_items`. They remain documented here only because existing databases may still contain them during migration work.

### 5.1. `session_suspended_runs`

Legacy compatibility table from the early draft persistence path. New durable recovery work should not depend on this table as the primary source of truth.

| Column | Type | Constraints | Description |
|---|---|---|---|
| `session_id` | `TEXT` | Primary Key, FK → `sessions.session_id` | Owning session |
| `request_id` | `TEXT` | | Original request/turn id |
| `run_id` | `TEXT` | | Model run id |
| `message` | `TEXT` | | User message text that triggered the run |
| `event_metadata` | `TEXT` | Not-null, default `'{}'` | JSON map of original event metadata (payload, workspace, etc.) |
| `workspace_id` | `TEXT` | | Workspace id |
| `provider_instance_id` | `TEXT` | | Provider instance id (route) |
| `model_id` | `TEXT` | | Model id (route) |
| `thinking_mode` | `TEXT` | | Thinking mode |
| `created_at` | `TEXT` | Not-null | ISO8601 |
| `updated_at` | `TEXT` | Not-null | ISO8601 |

### 5.2. `session_pending_runs`

Legacy compatibility table from the early draft persistence path. New durable recovery work should not depend on this table as the primary source of truth.

| Column | Type | Constraints | Description |
|---|---|---|---|
| `id` | `INTEGER` | Primary Key AUTOINCREMENT | Row id |
| `session_id` | `TEXT` | Not-null, indexed (`session_id, seq`) | Owning session |
| `request_id` | `TEXT` | | Request id |
| `message` | `TEXT` | | Queued message text |
| `event_metadata` | `TEXT` | Not-null, default `'{}'` | JSON map of original event metadata |
| `workspace_id` | `TEXT` | | Workspace id |
| `provider_instance_id` | `TEXT` | | Provider instance id |
| `model_id` | `TEXT` | | Model id |
| `thinking_mode` | `TEXT` | | Thinking mode |
| `run_id` | `TEXT` | | Run id |
| `event_type` | `TEXT` | Not-null, default `'message'` | Event type |
| `seq` | `INTEGER` | Not-null | FIFO sequence number within the session |
| `created_at` | `TEXT` | Not-null | ISO8601 |

### 5.3. `session_runtime_notices`

Stores one active runtime notice per session (the recovery banner state). Primary key is `session_id`.

Every non-`cleared` row is projected into a session-history query, so the durable table — not only the live `session.runtime_notice` broadcast — is a recovery source for `session show`, `session retry`, the re-attached `sanad run` relay, and the delegate supervisor. A row is written while the notice is still in flight, so a scheduled `waiting` retry is visible to a reader that attached after the daemon restarted and before in-memory notices were hydrated.

| Column | Type | Constraints | Description |
|---|---|---|---|
| `session_id` | `TEXT` | Primary Key | Owning session |
| `request_id` | `TEXT` | | Request id |
| `run_id` | `TEXT` | | Run id |
| `status` | `TEXT` | Not-null | `waiting` / `blocked` / `resuming` / `fatal` |
| `reason` | `TEXT` | Not-null | Classified failure reason |
| `severity` | `TEXT` | Not-null, default `'warning'` | `info` / `warning` / `error` |
| `title` | `TEXT` | Not-null | Banner headline |
| `message` | `TEXT` | Not-null | Redacted provider/app message |
| `provider_instance_id` | `TEXT` | | Provider instance id |
| `provider_display_name` | `TEXT` | | Provider display name |
| `retry_after_ms` | `INTEGER` | | Milliseconds until auto-resume |
| `resume_at` | `TEXT` | | ISO8601 resume timestamp |
| `limit_rpm` | `INTEGER` | | Rate-limit value (requests/min) |
| `retry_attempt` | `INTEGER` | | 1-based automatic-retry attempt the notice describes. Null for a row written before the counter existed, which reads as "unknown budget" |
| `retry_budget` | `INTEGER` | | Automatic-retry budget for the notice's reason. With `retry_attempt` it keeps `retrying (n/N)` and the blocked-vs-retrying decision intact across a daemon restart |
| `wait_kind` | `TEXT` | | How the deadline reads (Issue 442). Nullable; `usage_reset` marks a validated provider usage-window reset; null is an ordinary wait, and a row written before the column existed keeps that meaning |
| `provider_message` | `TEXT` | | The card body without the English retry sentence appended to `message` (card 248). Nullable; a row written before the column existed keeps only `message`, which a Client renders as-is with no second retry sentence |
| `actions` | `TEXT` | Not-null, default `'[]'` | JSON array of UI action names |
| `created_at` | `TEXT` | Not-null | ISO8601 |
| `updated_at` | `TEXT` | Not-null | ISO8601 |

### 5.4. `session_work_items` (Gate C)

Stores persistent work items (queued, running, waiting, blocked, resuming, completed, cancelled) representing the durable work state machine.

| Column | Type | Constraints | Description |
|---|---|---|---|
| `work_item_id` | `TEXT` | Primary Key | Fixed unique ID for the work item |
| `session_id` | `TEXT` | FK → `sessions.session_id` ON DELETE CASCADE | Owning session |
| `request_id` | `TEXT` | UNIQUE composite with `session_id` | Original request/turn ID |
| `sequence` | `INTEGER` | Indexed (`session_id, sequence`) | FIFO order sequence number |
| `provider_instance_id` | `TEXT` | | Active provider instance route |
| `model_id` | `TEXT` | | Active model ID route |
| `workspace_id` | `TEXT` | | Workspace ID |
| `payload_json` | `TEXT` | Not-null, default `'{}'` | JSON representation of the redacted payload, including scrubbed event metadata and user message text |
| `attempt` | `INTEGER` | Not-null, default `0` | Execution attempt count |
| `state` | `TEXT` | Not-null, CHECK constraint | `'queued'`, `'running'`, `'waiting'`, `'blocked'`, `'resuming'`, `'completed'`, `'cancelled'` |
| `continuation_metadata` | `TEXT` | Not-null, default `'{}'` | JSON continuation checkpoint including `completed_tool_results`, richer redacted `completed_tool_outputs` (`tool_call_id`, `tool_name`, `arguments`, `result`, `is_error`, `sent_to_provider`), `currently_executing_tools`, and per-tool `tool_replay_safety` |
| `created_at` | `TEXT` | Not-null | ISO8601 creation timestamp |
| `updated_at` | `TEXT` | Not-null | ISO8601 last update timestamp |

* **Active Invariant Index**: Enforces at most one active (non-terminal) work item per session using a partial unique index:
  ```sql
  CREATE UNIQUE INDEX idx_session_active_work_item
  ON session_work_items(session_id)
  WHERE state IN ('running', 'resuming', 'waiting', 'blocked');
  ```

* **Uniqueness**: Request duplication inside one session is rejected by:
  ```sql
  UNIQUE (session_id, request_id)
  ```

* **Transition contract**: The repository enforces an explicit state graph instead of allowing arbitrary updates:
  - `queued -> queued|running|cancelled`
  - `running -> queued|running|waiting|blocked|completed|cancelled`
  - `waiting -> waiting|resuming|blocked|cancelled`
  - `blocked -> blocked|resuming|cancelled`
  - `resuming -> resuming|waiting|blocked|completed|cancelled`
  - `completed -> completed`
  - `cancelled -> cancelled`

* **Terminal retention**: `completed` and `cancelled` rows whose `updated_at` is strictly older than 14 days are deleted at daemon startup by `AgentStateMaintenanceService`. The comparison is exclusive (`updated_at < cutoff`). Active states (`queued`, `running`, `waiting`, `blocked`, `resuming`) are never deleted by age. Sessions, messages, snapshots, notices, pending steers, stop-recovery outcomes, route transitions, checkpoints, scheduled tasks, and `provider_model_cache` are out of scope.

### 5.5. Runtime Repository Ownership (Gate E)

The runtime-state persistence layer lives in `agent/lib/evolution/db/` and is split by aggregate since Gate E. Each table has exactly one owning repository; the legacy `PersistedRuntimeStateRepository` is now a transitional facade that redirects every public method to its owning repository without owning any SQL.

| Table | Owning repository | File |
|---|---|---|
| `session_work_items` | `SessionWorkItemRepository` | `agent/lib/evolution/db/runtime/session_work_item_repository.dart` |
| `session_runtime_notices` | `RuntimeNoticeRepository` | `agent/lib/evolution/db/runtime/runtime_notice_repository.dart` |
| `session_suspended_runs`, `session_pending_runs` (legacy) | `LegacyRuntimeStateMigrator` (all methods `@Deprecated`) | `agent/lib/evolution/db/runtime/legacy_runtime_state_migrator.dart` |
| `agent_maintenance_state` | `AgentMaintenanceStateRepository` | `agent/lib/evolution/db/agent_maintenance_state_repository.dart` |
| — (composition) | `RuntimeStateCleanup` owns `clearAllForSession` | `agent/lib/evolution/db/runtime/runtime_state_cleanup.dart` |
| — (startup policy) | `AgentStateMaintenanceService` owns orphan cleanup timing, 14-day terminal prune, and thresholded `VACUUM` | `agent/lib/evolution/db/agent_state_maintenance_service.dart` |
| DTOs + `SessionWorkState` enum + transitional forwarding | `PersistedRuntimeStateRepository` (facade) | `agent/lib/evolution/db/persisted_runtime_state_repository.dart` |

* **Single database handle**: every repository receives the same `AgentStateDatabase.db` handle (the facade constructs each sub-repository with `late final`), so cross-table operations stay atomic and no extra connection is opened.
* **Facade transition rule**: the facade exposes `workItems`, `notices`, `legacy`, and `cleanup` getters so callers can migrate to the focused repositories in place. The facade is removed only after all callers and tests have migrated and no duplicate ownership remains.
* **Legacy API contract**: `session_suspended_runs` and `session_pending_runs` are not written by production code paths. The migrator exposes `purgeLegacySuspendedRunsForSession` / `purgeLegacyPendingRunsForSession` so `RuntimeStateCleanup.clearAllForSession` can purge stale rows with raw SQL without invoking the `@Deprecated` helpers internally.

### 5.6. `session_pending_steers` (Task 36)

Stores steering inputs accepted for an active run but not yet durably delivered
to model history. A pending steer is not a second `session_work_items` row and
does not weaken the one-active-work-item invariant.

| Column | Type | Constraints | Description |
|---|---|---|---|
| `session_id` | `TEXT` | PK component, FK -> `sessions.session_id` ON DELETE CASCADE | Owning session |
| `request_id` | `TEXT` | PK component | Raw user-request identity; never a `user_` display id |
| `run_id` | `TEXT` | Non-null | Immutable active-run owner |
| `generation` | `INTEGER` | Non-null | Active-run generation used by stale-owner checks |
| `text` | `TEXT` | Non-null | User text retained solely for delivery or recovery |
| `received_at` | `TEXT` | Non-null | UTC ISO8601 admission time and ordering key |
| `state` | `TEXT` | Non-null, CHECK constraint | `pending`, `delivering`, `delivered`, `cancelled`, or `recovered` |
| `revision` | `INTEGER` | Non-null, greater than zero | Per-record monotonic lifecycle revision |
| `updated_at` | `TEXT` | Non-null | UTC ISO8601 last transition time |
| `message_id` | `TEXT` | Nullable | Durable pending/promoted steer identity; allocated and persisted at admission, reused as the promoted root row's `message_id`; null on pre-existing legacy rows (no backfill) |
| `turn_id` | `TEXT` | Nullable | Owning execution-attempt identity captured from persisted history |
| `anchor_message_id` | `TEXT` | Nullable | Durable message after which the steer is projected |
| `anchor_tool_call_id` | `TEXT` | Nullable | Tool-call anchor used by live projection when applicable |
| `history_revision` | `INTEGER` | Nullable | Session history revision committed with delivery |
| `delivery_mode` | `TEXT` | Nullable | Plan 566 additive: `user_row` when delivered as a first-class separate user row; null on legacy rows |
| `send_now_request_id` | `TEXT` | Nullable | Plan 566 additive: command `request_id` of the atomic send-now promotion that delivered this row; null for normal steer delivery |
| `attachment_ids` | `TEXT` | Nullable | Plan 622 additive: JSON array of ordered admitted `user_attachments` ids linked by this request id (also the attachment admission id); null for text-only and legacy rows; preserved across state transitions including `recovered` |

No column stores rendered pending attachment metadata: `PendingInputRepository`
projects additive ordered public `attachments` descriptors at read time from
`user_attachments` rows matched by the exact session and admission request id,
while never exposing `relative_path` or bytes. Staged rows remain resolvable
by exact `(session_id, media_id)` until delivery claims them.

The composite primary key `(session_id, request_id)` makes repeated admission
idempotent, and the additive index `idx_session_pending_steers_message` on
`(session_id, message_id)` addresses the canonical target of send-now. State
transitions use compare-and-set semantics:

- `pending -> delivering|cancelled|recovered`
- `pending -> delivered` directly through atomic send-now promotion (`markPromoted`), which also stamps `delivery_mode = 'user_row'` and `send_now_request_id`
- `delivering -> delivered` after model-history persistence succeeds (`markDelivered` stamps `delivery_mode = 'user_row'` for a first-class row)
- terminal states remain idempotent self-results and never return to pending

Only a matching `run_id + generation` may reserve or cancel a record. Revision
increments once for each successful transition and does not change for a
duplicate command. Cancellation and delivery reservation execute inside the
same database transaction boundary, so exactly one wins. Delivery updates the
history rows, steer identity/anchor columns, lifecycle state, and
`sessions.history_revision` in one aggregate transaction. Delivery and atomic
send-now promotion claim each pending row's ordered `attachment_ids` staged
`user_attachments` rows into its first-class root user row inside that same
transaction; a claim mismatch rolls back the whole commit and leaves the steer
pending. Queued promotion copies the ordered ids from the durable work-item
`eventMetadata.payload.attachment_ids`. Existing databases receive the
nullable placement, delivery-mode, send-now-request, and attachment-id columns
through additive migration; no history rewrite or legacy backfill is required.
User text is never written to logs, though it remains in `state.db` because
restart and Stop draft recovery must not lose it.

Pre-existing pending rows whose `message_id` is null are intentionally not
backfilled. They cannot be addressed directly by send-now: a blank or unknown
target resolves to `not_found` with no mutation, and Clients cannot render
`Send now` for a target lacking `message_id`. When another pending target in
the session is promoted, promotion allocates a fresh UUID for each null-id
sibling inside the same transaction, persists it as an ordinary promoted root
row, and records the new `message_id` on the delivered pending row. Promotion
also persists each promoted root of one batch with `root_precommitted: true`
and its transaction `history_revision`, sharing one fresh batch `turn_id` owned
by the first receipt-order anchor row; the anchor owns the single matching
queued work item. Dispatch clears the batch's markers on its roots in receipt
order and the runner persists the chronological history for the batch's single
provider call and one assistant answer; legacy promoted roots without a batch
turn id keep singleton behavior. Cancellation or deletion of the batch's
promoted work item clears all `root_precommitted` markers of the batch in place
on its active persisted root rows (same row ids and chronological order) once no
member request id retains non-terminal work, and bumps
`sessions.history_revision` once via `PrecommittedRootRelease`; the root rows
remain visible ordinary history. Later turns reconcile any leftover flagged row
whose owning work item is no longer non-terminal.

### 5.6.1. `session_pending_steer_send_now_receipts` (Plan 566)

Stores the durable idempotency receipt for one atomic pending-steer send-now
command, keyed by the command's raw `(session_id, request_id)`. A receipt is
written only when the promotion transaction commits `promoted`; no-op and
error outcomes mutate nothing and store no receipt. The receipt is retained
with its session and deleted by the table's `ON DELETE CASCADE` foreign key.

| Column | Type | Constraints | Description |
|---|---|---|---|
| `session_id` | `TEXT` | PK component, FK -> `sessions.session_id` ON DELETE CASCADE | Owning session |
| `request_id` | `TEXT` | PK component | Command raw request id |
| `target_message_id` | `TEXT` | Non-null | Pending steer `message_id` the command targeted |
| `outcome` | `TEXT` | Non-null | Stored result outcome (`promoted`) |
| `interrupted_turn_id` | `TEXT` | Nullable | Active turn identity interrupted by the command |
| `stopped_tool_call_ids` | `TEXT` | Non-null, default `'[]'` | JSON array of committed cancelled tool-call ids |
| `promoted_json` | `TEXT` | Non-null, default `'[]'` | JSON array of promoted entries (`message_id`, `turn_id`, `request_id`, `role`, `input_kind`, `replay_eligible`); entries of one batch share its fresh `turn_id` |
| `error_code` | `TEXT` | Nullable | Stored error code for non-promoted receipts when present |
| `error_message` | `TEXT` | Nullable | Stored redacted error message when present |
| `created_at` | `TEXT` | Non-null | UTC ISO8601 commit timestamp |
| `updated_at` | `TEXT` | Non-null | UTC ISO8601 last write timestamp |

Exact retries with the same `(session_id, request_id)` and target return the
stored outcome without a second interruption or promotion; reusing the same
`request_id` for a different target returns `request_conflict`; no-op targets
(`already_delivered`, `already_cancelled`, `not_found`) are evaluated from the
pending row and do not write a receipt.

### 5.7. `session_stop_recovery_outcomes` (Task 36)

Stores unexecuted text captured by a Stop barrier until the initiating client
confirms that it persisted the recovery into the correct local draft.

| Column | Type | Constraints | Description |
|---|---|---|---|
| `stop_request_id` | `TEXT` | Primary Key | Identity of the accepted Stop command |
| `session_id` | `TEXT` | Non-null, FK -> `sessions.session_id` ON DELETE CASCADE | Draft/session owner |
| `items_json` | `TEXT` | Non-null, default `'[]'` | Ordered redacted objects containing `request_id`, `source`, `text`, receipt order/time, and optional additive `attachments` descriptors for still-staged files |
| `created_at` | `TEXT` | Non-null | UTC ISO8601 barrier/capture time |
| `acknowledged_at` | `TEXT` | Nullable | Set only after the initiating client confirms durable draft storage |
| `recovery_reason` | `TEXT` | Non-null, default `user_stop` | `user_stop`, `daemon_restart`, or `pending_delete` |
| `claim_required` | `INTEGER` | Non-null, default `0` | Boolean gate that hides restart-recovered items until a client claims them |
| `claimed_by` | `TEXT` | Nullable | Private `user_stop`/`pending_delete` owner token, or winning daemon-restart claim id |

`stop_request_id` is the accepted Stop command request id for `user_stop`, a
synthetic reconciliation id for `daemon_restart`, and the accepted pending-steer
cancel command request id for `pending_delete`. `items_json` orders pending
steers first by receipt order and queued messages second by FIFO sequence; it
excludes the original running request, already delivered steers, and inputs
admitted after the Stop barrier. Already-promoted batch roots are durable
history and excluded from Stop items while their non-terminal work is still
cancelled and their `root_precommitted` markers released. A `pending_delete`
outcome contains exactly one `pending_steer` item carrying the deleted text and
is written atomically with a winning `cancelled` cancel only when a non-empty
`recovery_owner_token` is present; non-cancelled outcomes and token-less legacy
cancels write no row and publish no event. Replaying the same outcome or
acknowledgement is idempotent. An unacknowledged row remains available after
reconnect and is returned by history hydration until acknowledged; for
`pending_delete` it never clears queued messages. A `user_stop` or
`pending_delete` acknowledgement succeeds only when it presents the private
`recovery_owner_token` stored in `claimed_by` (the `stop_request_id`/claim
identity alone is insufficient). That token is never included in recovery events
or history payloads. Acknowledgement sets `acknowledged_at` and clears
`items_json` atomically, but never happens before the client flushes its draft.

Each `items_json` entry may include an additive `attachments` array of the still-staged `user_attachments` rows linked by its admission id (`attachment_id`, `safe_name`, `mime_type`, `kind`, `byte_size`), ordered by `created_at` then `attachment_id`; attached rows and text-only items omit it. Stop, `pending_delete`, restart recovery, and recovered-item append populate only `status = 'staged'` rows through `recoveryAttachmentsForAdmission`; recovery never claims rows or resends input, and recovered pending-steer rows retain their `attachment_ids` column.

Restart reconciliation sets `recovery_reason = daemon_restart` and
`claim_required = 1`. Before `claimed_by` is assigned, wire serialization hides
`items_json` and exposes only `item_count`. Claim uses a compare-and-set update
guarded by session, Stop id, unacknowledged state, and
`claimed_by IS NULL OR claimed_by = <same claimant>`. This makes the first claim
winner exclusive while allowing its retry to remain idempotent. Existing
databases add these three columns through safe additive migration. A
daemon-restart acknowledgement likewise requires the winning claimant id.
Existing `pending_delete` rows remain ordinary unacknowledged outcomes across
restart (`claim_required = 0`) so history redelivers them once for their owner
token; startup reconciliation only converts unproven pending/delivering steers.

### 5.8. Task 36 repository composition

Pending-steer lifecycle and Stop recovery each have one focused repository
under `agent/lib/evolution/db/runtime/`. The runtime coordinator composes them
with `SessionWorkItemRepository` and `SessionExecutionSnapshotRepository` using
the shared `AgentStateDatabase.transaction`, including queued delete/promotion
and Stop-barrier capture. The engine-side steering buffer does not open SQLite
or act as durable truth.

---

## 6. Authoritative Session State Foundations (Task 31)

Task 31 adds two independent revision streams. `session_execution_snapshots.revision` orders execution-state changes, while `sessions.route_revision` orders provider/model route changes. The values are local to one session and must never be compared with one another.

`AgentStateDatabase.transaction` is the shared synchronous write boundary for aggregate mutations. It passes an `AgentStateTransaction` context to repositories using the one `state.db` connection. Nested composition uses SQLite savepoints; asynchronous callbacks are rejected so the connection cannot commit before a callback finishes. A repository may open its own transaction when used alone or accept the caller's context when several owners must commit atomically. A repository that owns a raw connection boundary uses the same rule through `agent/lib/evolution/db/sqlite_transaction.dart`: it rolls back only while SQLite still holds a transaction and always rethrows the original failure, because a fatal error such as `SQLITE_FULL` has already aborted the transaction. A local full disk reaches the runtime as the typed `storage_full` failure rather than as a provider error.

### 6.1. `session_execution_snapshots`

Stores the authoritative execution aggregate for a session. `SessionExecutionSnapshotRepository` in `agent/lib/evolution/db/runtime/session_execution_snapshot_repository.dart` is the sole SQL owner.

| Column | Type | Constraints | Description |
|---|---|---|---|
| `session_id` | `TEXT` | Primary Key, FK → `sessions.session_id` ON DELETE CASCADE | Owning session |
| `state` | `TEXT` | Non-null, CHECK constraint | `idle`, `queued`, `running`, `waiting`, `blocked`, `resuming`, or `stopping` |
| `work_item_id` | `TEXT` | Nullable | Active work item or FIFO queue head represented by the aggregate |
| `request_id` | `TEXT` | Nullable | Request represented by `work_item_id` |
| `revision` | `INTEGER` | Non-null, greater than zero | Per-session execution revision |
| `updated_at` | `TEXT` | Non-null | UTC ISO8601 transition timestamp |

A legacy session without a row is read as virtual `idle` with revision `0` and null work/request identifiers. Persisting that same virtual tuple remains a no-op. The first real tuple is revision `1`; later changes to `(state, work_item_id, request_id)` increment once. Reapplying an equal tuple preserves both revision and timestamp.

`stopping` belongs only to this aggregate. It is not a `session_work_items.state` value.

#### Aggregate ownership and recomputation

`SessionExecutionStateCoordinator` is the single mutation owner that composes
`SessionWorkItemRepository` and `SessionExecutionSnapshotRepository`. Enqueue,
FIFO claim, work-state transition, Stop acceptance, cancellation, and terminal
completion update the work row and recompute the snapshot within one
`AgentStateDatabase.transaction`. The aggregate chooses an active work item
(`running`, `waiting`, `blocked`, or `resuming`) before the FIFO queued head;
only a session with no non-terminal work becomes `idle`.

A normal FIFO claim produces `running`, while a restored/retry claim produces
`resuming` and remains there until its next transition. Accepting Stop writes
`stopping` before asynchronous stream cancellation begins. Ordinary concurrent
recomputation preserves that state; Stop completion cancels only the work items
captured when Stop was accepted, then recomputes so a newer queued generation is
not lost. Terminal callbacks identify their exact `work_item_id`. If that item
is no longer the active durable owner, the callback is an idempotent no-op and
cannot increment the snapshot revision or overwrite a newer run.

### 6.2. Session Route Revision Backfill

The `sessions` table owns the current route revision:

- Existing rows are backfilled to `route_revision = 1`.
- Existing `route_updated_at` values are preserved; missing values are copied from the row's existing `updated_at`.
- New sessions initialize `route_revision = 1` and `route_updated_at = created_at`.
- Migration does not change `provider_id` or `model` and does not synthesize a route transition.

### 6.3. `session_route_transitions`

Stores durable informational route transitions. `SessionRouteTransitionRepository` in `agent/lib/evolution/db/runtime/session_route_transition_repository.dart` is the sole SQL owner.

| Column | Type | Constraints | Description |
|---|---|---|---|
| `session_id` | `TEXT` | PK component, FK → `sessions.session_id` ON DELETE CASCADE | Owning session |
| `route_revision` | `INTEGER` | PK component, greater than zero | Route revision represented by the event |
| `event_id` | `TEXT` | Non-null, globally unique | Stable logical event identity across transports and history |
| `source` | `TEXT` | Non-null, CHECK constraint | `user`, `recovery`, or `auto_failover` |
| `previous_provider_instance_id` | `TEXT` | Nullable | Provider route before the mutation |
| `provider_instance_id` | `TEXT` | Non-null | Confirmed provider route after the mutation |
| `previous_provider_display_name` | `TEXT` | Nullable | Display name snapshot of the previous provider |
| `provider_display_name` | `TEXT` | Nullable | Display name snapshot of the confirmed provider |
| `model` | `TEXT` | Non-null | Confirmed exact model identifier |
| `reason` | `TEXT` | Nullable | Machine-readable mutation reason |
| `request_id` | `TEXT` | Nullable | Triggering request identity |
| `anchor_message_id` | `TEXT` | Nullable (additive) | `message_id` of the newest active message when an automatic failover committed; history inserts the notice right after it. Null for legacy rows and route changes outside a turn |
| `created_at` | `TEXT` | Non-null | UTC ISO8601 transition timestamp |

`PRIMARY KEY (session_id, route_revision)` prevents two logical transitions from sharing a session revision. The unique `event_id` prevents the same logical event from being recorded under another session or revision. No route event is generated by schema migration.

---

## 7. Session History Identity (Task 51)

Task 51 adds a third revision stream. `sessions.history_revision` orders
active-history mutations and must never be compared with
`session_execution_snapshots.revision` or `sessions.route_revision`.

`SessionDB` (via `SessionRepository`, `SessionMessageRepository`, and
`SessionForkCommitRepository`) remains the SQL owner of `sessions` and
`messages`. Soft rewind and replacement-user acceptance commit in one
`AgentStateDatabase.transaction` together with the `history_revision`
compare-and-swap. Replay admission must not delete rows or rewrite the
session's message list by truncation.

### 7.1. Identity and activity columns

See [§3.2](#32-messages-table). Required indexes after Gate A:

- unique `message_id`
- `idx_messages_session_active_id` on `(session_id, history_status, id)`
- `idx_messages_session_turn` on `(session_id, turn_id, id)`

`data` continues to store content, tool calls, reasoning, provider state, and
metadata. Identity fields are copied into `data` only as a lossless mirror;
SQL columns are authoritative for query, pagination, and CAS. Updates by
`message_id` are also constrained by `session_id`; presenting an identity owned
by another session fails the write instead of mutating that session's row.

### 7.2. Backfill

Task 51 was introduced before a public persisted-data compatibility boundary,
so daemon startup does not scan or rewrite pre-Task-51 message rows. New writes
receive `message_id`, `turn_id`, activity, and input-kind identity at their
normal persistence boundary. A development database retained from before Task
51 may still display old rows, but those rows remain ineligible for replay or
fork targeting until the database is recreated or migrated explicitly.

Opening a normalized database must not rewrite any message row. In particular,
schema initialization must never perform an all-history identity pass; startup
cost cannot scale with the number or size of stored message payloads.

---

## 8. Session Lineage (Task 52)

Fork is a materialized copy. Child sessions are independent rows with new
message identities. See [Session Fork Protocol](session_fork_protocol.md).

### 8.1. Columns and indexes

See [§3.1](#31-sessions-table) and [§3.2](#32-messages-table). Required
indexes after Gate A:

- unique `(lineage_id, fork_sequence)`
- unique `fork_request_id` where present
- `idx_sessions_parent` on `parent_session_id`
- `idx_messages_origin` on `origin_message_id`

`saveSession` upserts live session fields and must not overwrite lineage,
fork target, sequence, or `fork_request_id` on conflict.

### 8.2. Backfill and delete

Existing sessions become independent roots: `lineage_id = session_id` and
`fork_sequence = 0`. Deleting a session atomically SET NULLs
`parent_session_id` on children and cascades only that session's own messages.
If deletion is rejected, the parent row and every child parent link roll back
together. On success, child rows, copied history, `lineage_id`, and fork-point
identities remain.

---

## 9. Agent State Maintenance (Task 65)

Maintenance is excluded from the daemon readiness path. Startup restores durable work, starts transports, and emits `Daemon is running` before `AgentStateMaintenanceService` is scheduled. The service then waits for a 30-second grace period and for the runtime activity projection to become idle. Failure is contained and cannot affect the ready daemon.

Recovery discovers restorable work with an inner join to `sessions`, so legacy orphan rows cannot affect reconstruction and do not need a startup delete pass. `SessionRecoveryRestorer` never owns retention or database maintenance.

`AgentStateDatabase` creates `agent_maintenance_state` idempotently, exposes typed page statistics (`page_size`, `page_count`, `freelist_count`), and owns `VACUUM`. It rejects `VACUUM` while this owner has an open transaction. Every repository and maintenance phase uses the shared connection.

### 9.1. `agent_maintenance_state`

Stores success timestamps and one pending-work marker. A missing, malformed, or future timestamp is treated as due so a bad stamp cannot block maintenance.

| Column | Type | Constraints | Description |
|---|---|---|---|
| `key` | `TEXT` | Primary Key | Known key only |
| `value` | `TEXT` | Non-null | UTC ISO8601 success timestamp or marker value |

Known keys:

| Key | Written after | Meaning / due rule |
|---|---|---|
| `last_terminal_prune_succeeded_at` | Every eligible terminal identity has been processed, including a zero-row pass | Missing/malformed/future, or at least 24 hours since last success |
| `last_vacuum_succeeded_at` | A pending full `VACUUM` returns successfully at controlled exit | Missing/malformed/future, or at least 7 days since last success |
| `vacuum_pending` | Post-ready page statistics meet both vacuum thresholds | `true` requests reclamation at the next safe controlled-exit boundary; success changes it to `false` |

Terminal and orphan identities are discovered without decoding payloads and deleted in batches of 25. Each batch is an independent conditional transaction. The service yields and rechecks runtime idleness before the next batch. Partial progress is safe and idempotent; the prune timestamp remains absent when the pass does not complete, so the next idle pass retries the remaining rows.

### 9.2. Post-ready cleanup and controlled-exit vacuum

After readiness:

1. Wait for the grace period and no active, queued, suspended, resuming, compacting, or restart-draining work.
2. Discover orphan identities and delete bounded batches, pausing whenever activity appears.
3. When terminal prune is due, delete only `completed`/`cancelled` rows with `updated_at < nowUtc - 14 days` in the same bounded manner, then write the success timestamp.
4. Check the vacuum success timestamp before reading page statistics. If vacuum is throttled, no page PRAGMA is read. Otherwise set `vacuum_pending=true` only when `reclaimableBytes >= 64 MiB` and `freeRatio >= 0.20`.
5. Never run full `VACUUM` while transports are serving. After a controlled restart drain is safe and its response has flushed, `DaemonRestartCoordinator` runs the pending vacuum immediately before process exit. Failure leaves the marker pending and does not cancel restart.

`provider_model_cache` is not pruned. Conversation `messages`, sessions, scheduled tasks, and active work remain complete. Routine skips stay quiet.

---

## 10. Schema Snapshot Characterization

`AgentStateDatabase` owns the connection and the single ordered migration list; the DDL for each domain lives in one module under `agent/lib/evolution/db/schema/`. That split is move-only: the output shape is pinned by `agent/test/evolution/agent_state_schema_snapshot_test.dart`, which records `sqlite_master` (tables, indexes, triggers, and their DDL text), `PRAGMA table_info`, `PRAGMA index_list` with `PRAGMA index_info`, and `PRAGMA foreign_key_list` for a fresh database and for three legacy fixtures.

| Schema module | Owns |
|---|---|
| `sessions_messages_schema.dart` | `sessions`, `messages`, their additive columns, ordering indexes, and the `last_user_message_at`/workspace-id backfill |
| `attachments_schema.dart` | `user_attachments`, the v2 rebuild, and the message-ownership trigger |
| `scheduling_schema.dart` | `scheduled_tasks`, its additive Task 112 and Task 139 migrations, and `scheduled_task_runs` with its `(schedule_id, run_at DESC)` index |
| `workspaces_schema.dart` | `workspaces`, plus the additively created `workspace_security_policies` table |
| `runtime_work_schema.dart` | `suspended_checkpoints`, persisted runtime state, work items, pending steers and send-now receipts, stop-recovery outcomes, execution snapshots, route transitions, and the additive notice columns (`session_runtime_notices.wait_kind`, `session_runtime_notices.provider_message`) |
| `provider_schema.dart` | `provider_instances`, `provider_model_cache`, `recent_model_selections`, and the additive `provider_dispatch_holds` table |
| `provider_capability_schema.dart` | the additive `provider_capability_settings` table and its single-default index (Plan 746a), appended last |
| `compaction_schema.dart` | session projection revisions and `session_compaction_operations` |
| `maintenance_schema.dart` | `agent_maintenance_state` |
| `user_secrets_schema.dart` | `user_secret_metadata`: the non-secret metadata of a stored user secret (Task 140), appended last |
| `search_projection_schema.dart` | `search_surfaces` and `search_projection_state`: the write-time conversation-search projection and its per-session completeness watermark (Issue 479), appended last |

`migrations/workspace_identity_migration.dart` owns the legacy workspace-UUID migration (including orphaned absolute-path repair), and `schema/schema_migration_support.dart` owns the shared `safeAddColumn`/`tableExists`/`columnExists`/`isBusyOrLocked`/`runTableRebuild` helpers. Modules run in a fixed order that interleaves two of them, so `RuntimeWorkSchema.applySuspendedCheckpoints` and `WorkspacesSchema.applySecurityPolicies` exist as second entry points; the order in `_createSchemaAndMigrate` must not be rearranged.

| Snapshot | Shape it represents |
|---|---|
| `fresh` | A newly created `state.db`, in memory and on disk (a second open is also asserted to be a no-op) |
| `legacy_pre_workspace_uuid` | `workspaces(path PRIMARY KEY)` with path-valued `sessions.workspace_id` |
| `legacy_pre_attachments_v2` | `user_attachments` without `admission_id`, with a NOT NULL `message_id` and the v1 insert trigger |
| `legacy_pre_112_schedules` | `scheduled_tasks` before Task 112: `run_at` NOT NULL and no recurrence, zone, `next_run_at`, or `enabled` columns |

Task 139 extends all four snapshots in the same change: every one of them now pins `scheduled_task_runs`, its index, and the seven `scheduled_tasks` owner/conversation/route columns — appended after `enabled` in the fresh `CREATE TABLE` and through `ALTER TABLE` on the legacy fixtures, so the trailing column order matches between a fresh and a migrated database.

Task 140 extends all four snapshots as well, by exactly one object each: `user_secret_metadata`, its five columns, and its primary-key index. Nothing else in any snapshot moved, because the module is applied after every pre-existing one and migrates no earlier table.

Task 479 extends all four snapshots by five additive objects each: `search_surfaces`, `search_projection_state`, and the three projection indexes. Nothing earlier moved, because the module is applied after every pre-existing one and migrates no earlier table.

PR 536 extends all four snapshots by one additive column, `sessions.displayed_history_generation` (`INTEGER NOT NULL DEFAULT 0`), through the ordered `safeAddColumn` list, so it lands after `history_revision` and before `lineage_id` in a fresh and in a migrated database alike. It adds no object and moves no earlier column, which is why the two changes compose into one snapshot per label without either one being re-pinned by hand.

Task 153 extends all four snapshots by the same two nullable columns: `session_runtime_notices.retry_attempt` and `session_runtime_notices.retry_budget`, appended after `updated_at` in the fresh `CREATE TABLE` and through `ALTER TABLE` on the legacy fixtures. Both are nullable so an existing row keeps its previous meaning (no counter, no known budget), and no backfill or rewrite of surviving rows is required.

Plan 566 extends all four snapshots additively in `runtime_work_schema.dart`: the two nullable `session_pending_steers` columns `delivery_mode` and `send_now_request_id` (appended after `history_revision`), the `idx_session_pending_steers_message (session_id, message_id)` index, and the `session_pending_steer_send_now_receipts` table with its primary-key autoindex and session foreign key. No existing column, index, trigger, or row is rewritten; legacy pending rows keep both new columns null (and any null `message_id` is not backfilled), remain readable, and are promoted as siblings with a fresh UUID when another target promotes; direct send-now targeting of a null-id row returns `not_found` without mutation.

Plan 622 extends all four snapshots by one additive nullable column in `runtime_work_schema.dart`: `session_pending_steers.attachment_ids` appended after `send_now_request_id`. No existing object, row, or snapshot field otherwise moves; text-only and legacy rows keep it null.

Issue 442 extends all four snapshots by one additive object and one additive nullable column: `provider_dispatch_holds` (`provider_instance_id TEXT PRIMARY KEY`, `hold_until TEXT NOT NULL`) with its primary-key autoindex, created in `provider_schema.dart`, and `session_runtime_notices.wait_kind` (`TEXT`, nullable) appended after `retry_budget` through `safeAddColumn` in `runtime_work_schema.dart`. No existing object, column order, index, trigger, row, or foreign key otherwise moves; `sqlite_master` object count moves from 54 to 55 in every snapshot.

Card 248 (task 706) extends all four snapshots by one additive nullable column: `session_runtime_notices.provider_message` (`TEXT`), appended after `wait_kind` through `safeAddColumn` in `runtime_work_schema.dart`. An existing row keeps it null and therefore only `message`, which an older Client and this Client's fallback both render as-is; no backfill, rewrite, or column move is required, and an old Agent opening the wider table ignores the extra column.

Plan 746a extends all four snapshots by two additive objects each: `provider_capability_settings` and its partial unique index `idx_provider_capability_single_default`, created in `provider_capability_schema.dart` appended last. No earlier object, column, index or row moves; `sqlite_master` object count moves from 58 to 60 in every snapshot, and legacy fixtures need no new SQL because the table is purely additive.

Committed snapshots live in `agent/test/evolution/fixtures/agent_state/*.schema.txt`; the legacy inputs are the sibling `*.sql.txt` files and contain synthetic placeholders only — no user data or secrets. The legacy payloads carry a trailing `.txt` so no final path component ends in `.sql`: the private Production deploy archives this repository and its host-side artifact check rejects archive members ending in `pem`, `key`, `p12`, `pfx`, `dump`, or `sql`. `agent/test/guards/deploy_artifact_suffix_guard_test.dart` enforces that naming rule over every tracked file, with only `client/release/shared/dsa_pub.pem` allowlisted because both clients embed it.

What the snapshots enforce:

- A change to a table, column, column order, type, default, constraint, index, trigger, or foreign key must update the snapshot in the same change and be reviewed as a schema change.
- A code move that only relocates or re-indents the DDL must leave every snapshot byte-identical. DDL text is whitespace-canonicalized, so formatting alone never fails the guard while every token stays pinned.
- `PRAGMA user_version` stays `0` on fresh and migrated databases; a versioned migration baseline is a separate, unapproved change (decision A3).
- A legacy upgrade may differ from a fresh create only where a snapshot already records the difference — for example the retained legacy `run_at NOT NULL`, or a column that a legacy database receives through `ALTER TABLE` instead of the base `CREATE TABLE`.

The snapshots characterize current behavior; they are not a target. A difference they surface is either a deliberate schema change or a separate follow-up, and it is never relaxed by editing an expectation silently.

---

## 11. Upgrade Rehearsal (Task 782)

`agent/tool/database_upgrade_rehearsal.dart` rehearses every agent-state database upgrade on a private read-only copy of an old real database, without starting a runtime and without writing the source:

```bash
cd agent && fvm dart run tool/database_upgrade_rehearsal.dart <database-path> [--target <copy-path>] [--keep]
```

- **Copy.** The source is opened with SQLite `OpenMode.readOnly` and copied in one step with `VACUUM INTO` into the target file. `PRAGMA query_only` is deliberately not set: SQLite refuses `VACUUM INTO` on a `query_only` connection with `SQLITE_READONLY` (code 8), while read-only mode alone already forbids writes. A cleanly closed WAL-mode source (WAL file header, no `-shm`, no non-empty `-wal`, checked beside the real file when the path is a symlink) is read through an immutable read-only URI, because a normal read-only open either leaves new `-wal`/`-shm` files beside it or, with the macOS system SQLite, fails with `SQLITE_CANTOPEN`. Every other source, such as a live or a rollback-mode one, keeps the normal open with its locks. Do not start an Agent on the source while the copy runs.
- **Private target.** Without `--target`, the command creates `sanad-db-upgrade-rehearsal-XXXXXX/state.db` under `TMPDIR` with folder mode `0700`. An explicit `--target` must be a new file in an existing directory. An existing target is refused, never overwritten. The copy and any SQLite sidecars it creates are restricted to owner-only access (mode `0600` on POSIX), whether they sit in the private folder or at an explicit `--target`. The copy and its sidecars are deleted after the run unless `--keep` is passed.
- **Two real opens.** The copy is opened twice through `AgentStateDatabase.externalFile`, the same harness production startup uses. The first open runs the migrations; the second proves the migrated copy reopens. Both are always attempted and timed, even when the first refuses, because a failed first open can leave a partially migrated copy whose second open is diagnostic evidence.
- **Report.** The command prints `source:`, `copy:`, `open 1:` and `open 2:` (each `opened (<N> ms)` or `refused: <cause> (<N> ms)`), `result: opened|refused`, `table row counts (before -> after):` with one line per table in the union (`name: before -> after`, plus `(+N)` when rows grew, `(-N) ROWS LOST` when they shrank, `(new)` for a table absent before, and `(missing)` for a table absent after), `rows lost: none|<tables>`, and `cleanup: deleted|kept`. Before counts are read from the freshly copied, not-yet-migrated database, so both columns describe the same snapshot even if the source is live.
- **Sanitized causes.** A `SqliteException` is printed only as `SqliteException(<extended code>): <message>`; its statement text and bound parameters are never printed, because a failed statement can carry row values. Other errors print their safe message or type only, collapsed to one line and bounded to 240 characters.
- **Exit codes.** `0` both opens succeeded and no rows were lost; `1` an open was refused or rows were lost; `2` usage or input refusal (missing path, unknown option, missing source, existing target, copy failure).

```
database upgrade rehearsal
source: /path/to/old/state.db
copy: /tmp/sanad-db-upgrade-rehearsal-AbCdEf/state.db
open 1: opened (68 ms)
open 2: opened (4 ms)
result: opened
table row counts (before -> after):
  sessions: 3 -> 3
  workspaces: 2 -> 3 (+1)
rows lost: none
cleanup: deleted
```

The damaged legacy fixture helper `agent/test/support/damaged_legacy_state_fixture.dart` adds an orphan message and an orphan attachment to the committed `legacy_pre_attachments_v2` fixture. The snapshot suite opens it as one test; on the current migrations that open refuses with `SqliteException(787): ... FOREIGN KEY constraint failed` in `AttachmentsSchema._migrateUserAttachmentsV2`, so the test is skipped with that exact reason until migrations handle or reject orphan rows deliberately. Migrations are not changed by the rehearsal tool or its tests.
