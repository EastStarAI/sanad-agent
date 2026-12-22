---
title: "Message Turn Replay Protocol"
description: "Technical specification for replaying any active root user turn with stable identity, soft rewind, compaction drop, and authoritative idle admission."
---

# Message Turn Replay Protocol

## Ownership

Historical edit/retry is a daemon-authoritative replay operation for **any**
active root user turn, not only the latest one. It is distinct from
`session.runtime_retry`, which resumes a suspended provider request. A
display-only `failed_turn` assistant row is never a replay target or root, is
stripped from provider projection, compaction, terminal classification, fork
terminality, search, and replay-root selection, and is superseded by soft
rewind. Retry on a failed turn is a new turn on the latest active root for
every failure class, never gated by retryability: latest-root
`session.turn_replay` uses the root user row's committed identity
(`request_id`, `replies_to_message_id` as `target_message_id`, `turn_id` and
`expected_history_revision`); Change model/provider keeps each class's
existing `uiActions` behavior and order, updates the session route first and
then replays with the selected `provider_instance_id`/`model_id`, while
cancelling changes nothing. The failed-card request carries the additive
`require_latest_root` precondition; the daemon revalidates that no newer
active replay-eligible root exists on every inspection and authoritative
admission, including after a `history_revision_mismatch` retry, so a stale card
cannot rewind a newer committed turn. Ordinary earlier-message edit/retry
omits the flag and remains an earlier-root replay.

The durable target is any **active** user message whose `input_kind` is
`root_turn`. First-class send-now promoted and normal steered rows are
`role: user`, `input_kind: root_turn`, `replay_eligible: true` root messages,
so they participate in edit/retry like any other root turn. A user message is a
user message regardless of origin (typed, queue, steer, Send now, or batch);
no origin-specific rule changes eligibility or behavior. Legacy embedded steer
rows (`input_kind: steer` or `steer_messages` metadata) remain read-only and
are never replay boundaries; no history rewrite or backfill converts legacy
rows.

Editing or retrying a message older than a context compaction is allowed and
drops everything after that message, the compaction included. See
[Compaction drop](#compaction-drop). The existing replay-safety warning and
soft rewind run unchanged from whichever root row is chosen.

Task 49 truncated the target turn from durable history. Task 51 replaces that
mutation with **soft rewind**: superseded records remain stored and inactive.

## Identity

These identities are not interchangeable:

| Identity | Owner | Role |
|---|---|---|
| `message_id` | one persisted history record | Stable row identity across hydration, pagination, reconnect, and cache |
| `turn_id` | one execution attempt | Shared by the root user record and every active assistant, tool, reasoning, and delivered-steer record in that attempt |
| `request_id` | one accepted user command or steer | Command correlation only |
| `run_id` | one runtime execution | Work ownership; never a history cursor |
| `history_revision` | one session history CAS | Increments inside the transaction that changes active history |

SQLite `messages.id`, hydration sequence indexes, timestamps, and message text
are not identities. Missing identity yields a typed failure and leaves history
unchanged. Live user echoes and final answers carry the same committed
`message_id` and `turn_id` as hydration; root echoes also carry daemon-authored
`input_kind` and `replay_eligible`. The daemon commits the root history row
before publishing its live `user_message`; model execution reuses that exact
committed input rather than appending a second copy. Controls must not require
reconnect to gain identity. An anchored page with `has_newer=true` is not an
authoritative replay surface until its newer suffix reaches the tail.

## Command

`session.turn_replay` carries:

- `session_id`
- `request_id`: identity of the replacement user turn and command correlation
- `target_message_id`
- `target_turn_id`
- `target_request_id`: raw identity of the root user turn being replaced
- `expected_history_revision`
- `action`: `edit` or `retry`
- `message`: required non-empty replacement text for `edit`
- `confirmed_replay_unsafe`: explicit side-effect confirmation, default false
- `confirmed_drop_steers`: explicit confirmation that dependent steers will not
  be re-injected, default false
- optional current `provider_instance_id`, `model_id`, and `thinking_mode`
- optional `require_latest_root`: default false; failed-card Retry sets true so
  the daemon rejects a target with any newer active replay-eligible root even
  when the resubmitted `expected_history_revision` is current

A command that omits target message/turn identity or `expected_history_revision`
is `invalid_request`. The daemon does not fall back to `target_request_id` alone.

## Result

`session.turn_replay_result` carries the same session, command, and target
identities plus:

- `outcome`
- `replay_safety`: `safe`, `unsafe`, or `unknown`
- `contains_steers`
- `requires_confirmation`
- `requires_steer_drop_confirmation`
- `history_revision` after a successful commit
- on `accepted`, `target_run_id` when known plus
  `replacement_message_id` and `replacement_turn_id`

### Outcomes

| Outcome | History mutation | Meaning |
|---|---|---|
| `accepted` | committed soft rewind + replacement user record | Replacement turn may dispatch |
| `confirmation_required` | none | `unsafe` or `unknown` tool safety, confirmation not supplied |
| `steer_reinjection_confirmation_required` | none | Target turn contains delivered steers, drop confirmation not supplied |
| `target_not_replayable_input` | none | Target is steer, pending steer, or otherwise not a root turn |
| `not_latest_turn` | none | `require_latest_root` target has a newer active replay-eligible root (or an older daemon applied its legacy latest-turn rule) |
| `identity_incomplete` | none | Legacy or migrated record is not replay-eligible |
| `history_revision_mismatch` | none | `expected_history_revision` is not the current session revision |
| `turn_boundary_not_found` | none | Target message/turn/request combination does not exist |
| `stale_turn_boundary` | none | Target changed after idle wait or is no longer active |
| `session_not_idle` | none | Authoritative snapshot is not `idle` after scoped stop/wait |
| `already_in_progress` | none | Another replay command already owns the session |
| `empty_message` | none | Edit replacement text is empty |
| `session_not_found` | none | Session does not exist |
| `invalid_request` | none | Required fields missing or action unknown |
| `failed` | none, or full rollback if the transaction did not commit | Unexpected failure |

`confirmation_required` and `steer_reinjection_confirmation_required` may both
apply. The client must resubmit the same target identities with the matching
confirmation flags. Declining confirmation sends no Stop and does not change
`history_revision`.

Current daemons emit `not_latest_turn` only for the failed-card
`require_latest_root` precondition when a newer active root exists; ordinary
earlier-message replay without the flag ignores that precondition. Older
daemons may report `not_latest_turn` generally or `target_precedes_compaction`;
current daemons never apply those general legacy restrictions. Clients keep
compatibility copy for those outcomes.

## Compaction drop

Context compaction is a non-destructive model-context projection over the
active message rows: completing a compaction never rewrites, deletes, or
supersedes message rows. Original pre-compaction rows remain active in the
`messages` table, so a rewind can restore them without inventing storage.

When a replay target lies at or before a terminal compaction boundary, the
soft-rewind transaction marks every terminal (`completed` or `failed`)
`session_compaction_operations` row whose retained-tail end is at or after the
target row superseded by setting `superseded_by_turn_id` to the replacement
turn id. `status` keeps its completed/failed meaning, and the operation id,
summary, and diagnostics remain stored and available through diagnostics
lookup (`findById`). Marked rows are excluded from active boundary reads,
lifecycle hydration, and fork cloning, so the dropped compaction no longer
drives model projection and its lifecycle tile disappears from active history;
active rows before the target (including rows the compaction had summarized)
remain active and are projected verbatim again. A terminal compaction whose
retained-tail end precedes the target stays intact and continues to drive
projection for the earlier history. In-flight `started` operations are left to
their owner and are not marked; the history-revision bump makes their
completion stale.

This includes a target inside a compaction's retained tail
(`tail_start < target <= tail_end`), which previously could leave the boundary
eligible because only the retained-tail end row was superseded.

## Replay safety

The target **root** turn is `safe` when it has no tool calls or every tool call
in that turn, including tools before and after any steer, has durable
replay-safety value true. Any explicit false is `unsafe`. Missing work-item or
per-tool metadata is `unknown` and fails closed to confirmation.

Classification occurs before cancellation and scans the active tail following
the chosen target row, which includes every later turn when an earlier message
is replayed. An unconfirmed `unsafe|unknown` request returns
`confirmation_required` without changing execution or history.

`contains_steers` is true when the active tail after the target includes any
legacy delivered/embedded steer metadata. Legacy steers are superseded with the
turn and are not re-injected into the replacement attempt;
`confirmed_drop_steers` remains a legacy-only confirmation. New promoted and
steered user rows are separate root rows, not attached steer metadata: promoted
rows of one send-now batch share that batch's `turn_id` but remain distinct
root candidates in receipt order. Soft rewind applies to the row selected as
the target: it supersedes that row and every active row after it, keeps earlier
sibling rows before it, never re-injects dropped later rows, and never widens
the boundary by shared `turn_id`.

## Idle boundary and history mutation

After safety and steer-drop acceptance, the daemon serializes replay for the
session and applies this order:

1. Inspect identity, `input_kind`, active replay-eligible root-row
   eligibility, tool safety, and `contains_steers`.
2. Stop/cancel active, queued, waiting, blocked, resuming, or stopping work
   scoped to the target session, then wait until the authoritative snapshot is
   exactly `idle`. Queued, running, waiting, blocked, and resuming snapshots
   are not immediate failures; they are polled until `idle` or timeout. A
   terminal work item or cancellation acknowledgement is not dispatch
   authority.
3. Re-read the target and `history_revision`. Fail `stale_turn_boundary` or
   `history_revision_mismatch` without mutation if either changed.
4. In one `AgentStateDatabase.transaction`:
   - compare-and-swap `sessions.history_revision`
   - revalidate that the target is still the exact active replay-eligible root
     row by `message_id`, `turn_id`, and `request_id`
   - mark terminal `session_compaction_operations` rows whose retained-tail
     end is at or after the target row with `superseded_by_turn_id` set to the
     replacement `turn_id`
   - mark the target root record and every later **active** record in that
     session `superseded`, with `superseded_by_turn_id` set to the replacement
     `turn_id`
   - insert the replacement user record as `active` with new `message_id`,
     `turn_id`, and `request_id`
   - increment `history_revision`
5. Emit `accepted` with the new revision, then dispatch one replacement turn
   using the route fields supplied by the final command.

If step 4 fails, the transaction rolls back and the original turn remains
active. Dispatch happens only after commit. The replacement user record is the
durable accepted input; a later provider failure does not restore superseded
rows.

Normal history, timeline, and model context return `history_status = active`
only. Superseded rows remain in SQLite for audit and recovery and are not
resurrected by reconnect, cache hydration, or late live events. Superseded
terminal compaction rows are likewise retained with their marker and are never
returned to active projection, lifecycle hydration, or fork clones by
hydration, reconnect, or late live events.

Clients reconcile by `message_id`, `turn_id`, `run_id`, and
`history_revision`. They must not optimistically delete the original turn from
local cache before `accepted`. After `accepted`, they remove the superseded
visible tail by matching the exact root row identity (`request_id`/`message_id`;
a null session id is still eligible) from that row through the tail, and never
widen the boundary by `turn_id`. Earlier retained rows that share the same
batch `turn_id` stay visible and are exempt from turn/run tombstones via the
retained replay keys, while the tombstones still block late stream and tool
events against removed rows. They wait for the durable replacement user echo.
Boundary matching considers only root user rows and prefers the supplied
`message_id` over `request_id`. When the local root boundary is absent or
ambiguous, they add only a message tombstone and request authoritative tail
hydration instead of guessing from text, timestamps, or a local list index;
the exact boundary application result is the sole hydration authority. Legacy
late events lacking both turn and run identity are blocked for that session.

Known live-reconciliation limitation: compaction lifecycle events carry a
stable `compaction_id` but no turn or run identity, so the existing session
replay barrier blocks them just like other identity-less late events. After an
accepted replay, a second attached client correctly hides the old tail and
drops late events for the superseded compaction, but it can also miss a
genuinely new compaction lifecycle event until authoritative history hydration
runs; the dropped compaction's own marker is excluded separately by daemon
queries, not by retired-id live filtering on the client. Distinguishing
compaction lifecycle events by retired `compaction_id` is deferred to a
follow-up.

## Input classification

Every user-originated history record carries `input_kind`:

- `root_turn`: starts an execution attempt and is the only legal replay target;
  new normal steers and send-now promoted rows are written with this value
- `steer`: legacy mid-turn guidance belonging to an existing `turn_id`, kept
  read-only compatible and never written for new input

Classification is daemon-owned and uses persisted markers, never “last user
event” or the mere presence of `request_id`:

1. A stored `input_kind` wins when valid.
2. `metadata.steer == true` is `steer`.
3. Durable `session_pending_steers` rows are pending input, not history targets.
4. `metadata.steer_messages` entries are `steer` and keep durable `message_id`
   values inside that metadata so hydration does not invent indexes.
5. Any other persisted `role=user` record is `root_turn`.

Pending steers keep Cancel/Delete (and the capability-gated Send now action).
They never expose Edit/Retry. Every active durable root user row — including
earlier turns and rows before a completed compaction — receives the normal
Edit/Retry controls once authoritative identity arrives. Row origin (typed,
queue, steer, Send now, or batch) never changes eligibility; `history_status`
superseded rows, `input_kind: steer` legacy rows, and `replay_eligible: false`
rows expose none. Normal steer
delivery publishes its canonical user row after commit (with `request_id`,
`message_id`, `turn_id`, `input_kind: root_turn`, `replay_eligible: true`, and
`history_revision`), so the live timeline and history reload agree without
duplicate row echo. Live rows carrying a `turn_id` whose root user row is
already visible render in that root's turn block ahead of any later root, so
the live timeline matches history order even when one promotion publishes
every root before any promoted turn runs. Legacy `steer` rows stay excluded.

## Compatibility

Messages created before durable user `request_id` persistence, or whose
`input_kind` / `message_id` / `turn_id` cannot be recovered without guessing
from text or timestamp, are non-replayable. The daemon returns
`identity_incomplete` or `turn_boundary_not_found` instead of matching by
content. Legacy embedded steer markers in tool results and `steer_messages`
metadata remain readable in history, keep `input_kind: steer`, and are excluded
from replay; new writes never inject steer text into tool results and never
stamp `steer: true` on new steered/send-now rows.
