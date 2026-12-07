---
title: "Conversation Search Projection and Off-Pump Execution"
description: "Write-time normalized search surfaces, per-session completeness watermark, resumable backfill, and the worker isolate that keeps conversation search off the canonical event pump."
---

# Conversation Search Projection and Off-Pump Execution

Issue 479 fixed two independent defects with one change:

1. **The read path re-derived the searchable surface on every query.** It parsed
   five JSON fields of every active message, ran the terminal classifier as a
   correlated subquery, evaluated a Dart normalization callback per row, and
   repeated that work across five `UNION ALL` branches. At live scale that is a
   multi-second statement.
2. **The search ran on the canonical event pump.** `package:sqlite3` executes
   statements synchronously on the isolate that owns the connection, so a slow
   search stopped `get_sessions`, streaming, and delivery for its whole duration.
   That is the mechanism behind "the Agent does not answer".

The Client deadline is unchanged. No timeout was raised, and no protocol
field changed shape.

## 1. The searchable surface is defined once

`agent/lib/evolution/search/session_search_projection.dart` owns the only
definition of what conversation search can match. `SearchSurfaceDefinition`
mirrors the five visible-text branches of the previous statement
leg for leg:

| Surface kind | Source | Ordinal | Priority |
|---|---|---|---|
| `user_message` | a user row's `content` | 0 | 1 |
| `final_answer` | a terminal assistant row's `content` | 0 | 0 |
| `thought` | a visible `thought` that is not a copy of `reasoning` | 0 | 2 |
| `thought` | a non-terminal assistant row's `content` | 0 or 1 | 3 |
| `thought` | a tool-calling assistant row's `thought`, else `content` | 0 | 2 |
| `title` | `sessions.title` | 0 | 1 |

Terminality is the existing classifier rule: an assistant row with no tool
calls, not superseded by a steer, is terminal when it carries the durable
terminal stamp or when the next active row of the session is absent or a root
user input. The projection never invents a second definition; it stores the
result of that one.

The same definition is consumed by the live write path, the read path, the
backfill, and the offline benchmark. A second normalization expression anywhere
is an index-drift defect.

## 2. Storage

`search_surfaces` (see
[agent_database_schema.md](agent_database_schema.md) §3.7) holds one row per
searchable surface:

- it is keyed on `messages.id` with `ON DELETE CASCADE`, so all three bulk
  history deletes remove their surfaces without a new call site;
- a session's title surface carries a `NULL` message row and is unique per
  session through a partial unique index;
- it stores the **normalized** text only. The table physically has no column for
  reasoning, tool arguments or results, system prompts, or compaction text, so
  those can never become searchable.

`search_projection_state` is the durable completeness watermark: one row per
session with `complete` 0 or 1. A session with no row, or with `complete = 0`,
is served by the fallback scan; `complete = 1` means every active row and the
title are represented exactly once. The flag only ever moves from absent/0 to 1,
so completeness is monotone.

A new session is registered `complete = 1` at creation because it has no history
yet, and the write path keeps it exact from its first message. An existing
session keeps its incomplete state until the backfill rebuilds it.

## 3. Write-time maintenance

`SearchProjectionWriter` is the only writer. It belongs to the caller's
transaction on the shared connection, so a history write and its surfaces commit
together. `MessageHistoryIdentity.persist` enforces that rather than assuming it:
when it finds the connection in autocommit it opens the transaction itself, and
when a caller already owns an aggregate boundary it joins it. The three writers
of `sessions.title` do the same for the title surface. A crash therefore cannot
leave a committed history row or title behind a stale surface, which is what a
`complete = 1` session would otherwise silently promise:

| Write | What the projection does |
|---|---|
| `MessageHistoryIdentity.persist` (insert) | writes the new row's surfaces and repairs its predecessor; an insert that lands below the session maximum is not treated as an append, so it also re-derives the row that follows it |
| `MessageHistoryIdentity.persist` (in-place rewrite) | rewrites that row's surfaces and repairs its predecessor |
| `replaceMessages` suffix delete | re-derives the predecessor of the deleted boundary |
| `upsertMessageList` (any delete) | rebuilds the session's message surfaces |
| `saveSession` / `updateSessionTitle` / `finalizePendingSessionTitle` | rewrites the session's title surface |
| session delete | `ON DELETE CASCADE` removes surfaces and the state row |

**Predecessor repair is mandatory, not an optimization.** Terminality depends on
the *next* active row, so appending message B changes A's surface kind when A is
B's predecessor. A naive "classifier result stored as a column" would go stale
on the very next write and silently change `match_kind` and `anchor_event_id`.
The repair is one indexed seek plus one compare-and-write, so it stays O(1) per
write.

**"Insert" is not a synonym for "append".** A replay, an importer, or a healed
tool result can write an active row below the session's maximum, and then the new
row has a successor whose terminality it decides. The writer therefore verifies
that the inserted id is the session's newest active row before it may skip the
successor lookup; otherwise it derives the row's surfaces from the real next row
and re-derives the successor as well. A debug assertion checks the successor
against a recomputation on that path.

The projection compares the derived surface set with the stored one and writes
nothing when they match. A single append therefore costs one message row, one
surface set, the existing `history_revision` bump, and at most one predecessor
write — a deterministic shape that
`agent/test/evolution/session_search_projection_test.dart` asserts.

That O(1) statement covers the append and the suffix-delete predecessor repair
only. The two bulk-delete paths (`upsertMessageList`, and `replaceMessages` when
the active list diverges before its end) take the opposite trade: they re-decode
and re-insert every active row of one session in a single transaction. That is a
per-session burst on the caller's isolate, proportional to the session, and it is
deliberately chosen over a per-row successor sweep because divergence repair is
rare and a full rebuild cannot leave a stale surface. It is part of the write-cost
evidence, not outside it.

## 4. Read path

`agent/lib/evolution/search/session_search_query.dart` is the only query. It runs
two arms and merges them in Dart:

- **projection arm** — one statement, `instr(normalized_text, ?)` over
  `search_surfaces` for sessions with `complete = 1`, then the same
  `ROW_NUMBER()` latest-match reduction and title/content rank the pinned
  statement produced. No JSON parse, no classifier subquery, no Dart callback.
- **fallback arm** — for every session without a complete projection, the
  messages are read once by index and reduced with
  `SearchSurfaceDefinition.forMessage` / `forTitle`, the *same* definition the
  writer and the backfill build from. The fallback therefore cannot drift from
  the projection: there is one definition of a searchable surface and one
  reduction rule (newest matching row, then lowest candidate priority, then
  lowest ordinal), and both arms apply it.
- **merge** — both arms produce identical row shapes; the page order
  `(match_rank, order_at DESC, session_id DESC)`, the keyset cursor, and the
  `limit + 1` proof of `has_more` are applied once over the merged set. The
  ordering never lives in two places.

The fallback deliberately performs **no SQL JSON extraction, no correlated
successor subquery, and no per-row SQL classifier call**. That is the whole
point of the design: on a term that matches most rows, SQL-side parsing is the
cost, and it is paid per row per branch.

Measured on a generated replica (1275 sessions, 20 400 messages, 23 MB, fully
unprojected), through the shipped entry point:

| Query shape | Pinned statement | Dart fallback |
|---|---|---|
| common token (matches every session) | 532 ms | **73 ms** |
| rare token (matches one message) | 281 ms | 402 ms |

**On the real snapshot the same change measured 12.482 s against a 12.367 s
baseline — a tie.** The replica over-represented the share of time the fallback
can remove: with small payloads and few messages per session, JSON parsing and
the classifier dominate, so removing them looked like a 7× win. Real history has
far larger payloads, so the cost is bytes read and bytes decoded, which the
pinned statement already pays once with a cheap `LIKE` over the raw payload. The
replica is therefore a correctness fixture, not a performance oracle, and the
read path's cost on real data is an **open measurement**, not a settled result.

That is the honest state: the fallback is exact, it is at parity with the pinned
statement, and parity is not interactivity. Reproducing the real numbers needs a
phase breakdown, because a total cannot say whether the money is in the read, the
decode, or the reduction — `profile` provides it (Section 4.2).

### 4.2 Phase accounting

`SessionSearchQueryEngine.timings` is an opt-in `SearchPhaseTimings` sink; when
unset the read path times nothing and counts nothing. It records durations and
counts only — never a term, an id, a title, or a field value — and it splits one
read into the phases a fix can target:

- `projection_ms` — the SQL arm over `search_surfaces`.
- `session_scan_ms` — finding the sessions that are not complete yet.
- `message_read_ms` — fetching their active messages.
- `reduce_ms` — decoding, classifying, normalizing, and matching them.
- `merge_ms` — cursor, ordering, and the page boundary, plus `candidate_rows`.
- `incomplete_sessions` and `messages_read` — the volume each phase served.

`search_479_bench.dart profile` runs it over a workload and adds the two numbers
that decide the architecture: the wall time of **building the projection on a
copy of the same snapshot**, and the cost of a **search after that build**. Its
artifact is aggregate-only and reports terms by their index in the workload file.

### 4.3 The two candidate architectures

Both are exact, and both are decided by the profile above rather than by
preference.

**Build before need.** The first search on an unprojected database builds the
projection first and answers from it. This is not a startup backfill: it is
bounded work attached to the search that needs it, chunked and resumable by the
existing backfill, and it leaves the database strictly better for every later
search. Its claim is that a build reads the same bytes the fallback reads, once,
and then costs ~50 ms per search instead of ~12 s. If `build.wall_ms` is not
materially worse than the fallback's total, it dominates the fallback outright
and the fallback becomes a rarity path rather than the first-run path.

**Bounded fanout.** Shard the incomplete sessions across cores. Exactness is
unaffected because the merge already owns order, the cursor, and `has_more`, so
sharding changes throughput only. It cannot move an I/O floor, so it is justified
only if `reduce_ms` — not `message_read_ms` — dominates, and only on hosts with
spare cores. A single-core or I/O-bound result means the honest answer is the
floor itself, not parallelism.

**Measured on the isolated snapshot (1250 of 1275 sessions pending).** Two
instrumented searches averaged 5136 ms: `message_read` 2477 ms and `reduce`
2633 ms over 299 996 messages. Neither phase dominates — the cost is roughly half
bytes and half decode/classify/match, so a claim that this is an I/O problem
would be wrong, and so would a claim that it is CPU-only. A full build on the
same copy took 12 891 ms, and a search after that build took 47 ms: the build is
worse than the search it would replace, so a synchronous full build is rejected.
Cache state was not controlled, so none of these numbers is a p95.

**Bounded fanout (archived, not in this tree).** A fanout prototype was built,
measured, and removed. It partitioned incomplete session ids deterministically,
ran each shard in its own isolate over the same immutable copy, and merged with
the production comparator, proving exactness by digest at 1, 2, and 4 workers; its
numbers are kept in the task record, not here, because the code and the `fanout`
benchmark command no longer exist. It was archived rather than shipped because the
gain holds only on a quiescent copy and only when `reduce_ms` dominates, and the
deterministic contention matrix showed every in-window commit blocking at the
attempt cap once two or more shards run. Reviving it would be a new design with
its own exactness and liveness proof against a live writer.

**Pre-warm before need (shipped).** The daemon starts the projection build after
it signals readiness, through `SessionDB.startSearchPrewarmBeforeNeed()`. What the
build is bounded by is **work, not sessions**: each write transaction covers at
most `sliceMessages` message rows (default 200), and the run yields to the event
loop between transactions. A session larger than that budget is rebuilt in
consecutive slices, and only the slice that reaches its end writes `complete = 1`,
so an interrupted session keeps serving from the exact fallback and its partial
rows are never visible as results. The next rebuild deletes them first.

The properties that make the hook safe are structural: it runs after durable
restore, transports, and the readiness signal; the call is never awaited; one
instance is shared with the first-search path, so a prewarm and a search cannot
build twice; the termination hook cancels it and waits for the transaction in
flight; in-memory and fully projected databases start nothing; and any failure
leaves the read path on its exact fallback.

Measured on the operator's copied database: **20.922 s**, 2311 transactions, mean
8.994 ms, **max 157.569 ms**, zero pending at end. The max is the number that
matters for concurrent responsiveness: no caller waits behind a session-sized write.
The total carries the price of that bound — the unsliced build measured 12.9 s.

**Evidence limits, stated.** These are single-run records, not percentiles, and the
page cache was not controlled. Nothing in this document extrapolates a latency curve
from them; the operator's own before/after run in a network-denied sandbox is the
only source for a time-indexed figure.

**The one-time warm-up window is accepted.** On a legacy database the first searches
can run while the projection is still being built, and a search in that window is
served by the exact fallback, which is the pre-existing scan. It can exceed the
Client's existing search timeout, in which case the client shows its existing
failure behaviour; no timeout was changed, no boot step was added, and no results
are cached, partial, or missing. Once the build drains, searches take the projected
path (~47 ms measured on the copy) and stay there, because completeness is durable.

**Correctness gates that do not relax with that acceptance:** identical hits,
ranking, visibility, snippets (including Arabic diacritics and substring matches),
and cursors against the reference read path; no partial or missing results at any
point during the build; concurrent small reads and writes stay responsive; the
build stays resumable and bounded per transaction. The reference is the pinned
pre-479 statement where it still exists — the offline benchmark's baseline arm —
and, for the unit suites, the shipped fallback against the projection arm on the
same database, which is the parity that has to hold on every query shape. The
pinned statement is no longer in `agent/lib`, so no unit test can compare against
it directly and none claims to.

**A session that changes shape mid-rebuild is never marked complete.** A multi-slice
rebuild reads a moving target, so it captures `(count, max id)` of the session's
active rows before its first slice and re-checks the pair **inside the final
slice's own write transaction**, immediately before writing `complete = 1`. The
publish and the proof are therefore one atomic unit: a reader on a separate
connection can never observe `complete = 1` over rows the rebuild did not cover,
because either both commit or the session keeps `complete = 0` and stays on the
exact fallback. A mismatch — a row inserted or removed during the rebuild — drops
the watermark, leaves the session on the fallback, and is counted as
`invalidatedSessions` rather than silently accepted. The token is a membership
fingerprint, not a content digest: `messages.id` is `AUTOINCREMENT` and no code
resets its sequence, so any insert raises the maximum and any delete or supersede
lowers the count, which is what makes a missed membership change impossible; a
content-only rewrite keeps the pair equal and is re-derived by the write path in
its own transaction. The price is deliberate: a session being written during its
rebuild is deferred to the next pass even when the later slices would have covered
the new row, so an actively written conversation stays on the exact fallback until
it goes quiet. Slices are idempotent over their row range, because the write path
projects rows in its own transaction while the rebuild is between slices.

**A stored row that cannot be decoded stops its slice, not the run.** The slice
reports `blocked` without advancing, drops the partial surfaces it wrote, and the
backfill defers the session for the rest of that run (`skippedSessions`,
`deferred=` in the finish line) and retries it on the next start. A defensive
guard defers any slice that reports more work without advancing, so no future
defect can turn into an unbounded commit loop. The read path stays total too: the
fallback skips an undecodable row for its own surfaces and treats it as an opaque
successor, exactly as the pinned statement's NULL role does, so one corrupt legacy
row can neither throw a search nor make its predecessor look terminal.

**What the lifecycle line now carries.** `session_search` logs
`arm=projection|fallback|mixed|none` and `pending_sessions=N` next to
`duration_ms`, so a 47 ms and a 5 s measurement are distinguishable in a log and a
readiness curve can be read against the unprojected fraction. Both are counts,
never content. `N` is the number of sessions the projection has not completed —
the unprojected fraction of the database — not the number of incomplete sessions a
given query happened to match, and it is read from the same scan the fallback arm
already performs, so it costs no extra statement. The worker isolate carries both
fields back with the page, so the daemon's line describes the search that actually
ran; before that, both were constants in the daemon no matter which path served
the query.

**Why this and not the archived fanout prototype.** A projected search is 47 ms on
one connection; the build that gets there is one pass over history, paid once and
durably. The prototype's best number held only on a quiescent copy, and its
contention matrix blocked every in-window commit once two or more shards ran.

**Proactive asynchronous backfill.** The alternative to reading history during a
search is to finish projecting it before the first search needs it: on daemon
ready, run the existing chunked, resumable backfill in the background while
searches keep using the fallback. It is the only option that makes the cost
disappear rather than divide it, and it is safe only under constraints that are
part of the design, not implementation detail: it must never delay readiness,
never run inside a search's critical path, yield between chunks, be cancelled and
awaited by the existing termination hook, and be measured for the contention it
adds to concurrent short reads (gate 6). Its success metric is *how often the
first search finds the database already projected*, not its own wall time.

**What no design fixes.** If the profile shows the time in `message_read_ms`,
every exact read path pays it; only the projection avoids it, and only after it
exists. That result is a product constraint to state, not to engineer around.

### 4.1 What was tried and rejected

Two SQL-side optimizations were built, measured, and removed rather than
shipped, because the real snapshot rejected them:

- **`MATERIALIZED` on the fallback body.** The body was referenced from five
  branches, so SQLite inlined it into each and re-read every message row five
  times; the hint made it 62 ms → 39 ms on the replica (1.6×). It is moot once
  the SQL fallback no longer exists, and the CTE it materialized is gone.
- **A raw candidate prefilter**, `instr(lower(m.data), ?)` per query token,
  applied before any parse. It is exactly safe (payloads are `jsonEncode`d, so a
  normalized token appears verbatim; `lower()` folds the same ASCII range the
  query was normalized with; a token has no whitespace to collapse) and on the
  replica it bought 9–10× for rare terms. **On the real snapshot it made the
  mixed state slower** — 14.8 s against a 12.4 s pinned baseline — because the
  measured term was common, so the prefilter removed few rows and added a
  folded copy of every payload. A filter can only win by removing rows; when the
  needle is everywhere it is pure overhead. It was deleted, along with its
  tests, rather than tuned into an adaptive heuristic that would still have
  priced a `lower()` copy per row.

The lesson is recorded here because it is the reusable part: for this workload
the lever is *per-row cost*, never *row count*.

Ranking, `order_at`, the `match_rank` values, the keyset cursor, and the anchor
identity are unchanged. Snippets are re-read from the matched message row by
id (`≤ limit` indexed lookups), so the snippet still highlights the user's
original term rather than the normalized copy; nothing new is stored at rest.

Authorization and scope are unchanged: search is device-wide across the sessions
in the one state database, and nothing about workspace scoping moved.

## 5. Progressive, resumable backfill

`SearchProjectionBackfill` rebuilds unindexed sessions in bounded chunks
(default 20 sessions), one write transaction per session, and yields to the
event loop between chunks. Startup only creates the empty tables; it never scans
history, so a live-scale database does not delay daemon readiness.

- The run is resumable: a killed chunk rolls back and the session stays
  incomplete, so the next run rebuilds it.
- Rebuilds are idempotent (`DELETE` then `INSERT` inside one transaction), so an
  interruption cannot duplicate a surface.
- A session whose stored payload cannot be decoded is skipped and stays on the
  fallback path; the completeness flag is never raised without a full rebuild.
- The first search on a file-backed runtime starts the run. In-memory databases
  have no legacy history to backfill.
- The run's owner is the process, not the search that started it: a started run
  is cancelled and awaited by the daemon's termination hook, so a stop never
  leaves chunks scheduled against a connection the process is closing. A
  database failure inside the run is logged and ends the run; the read path stays
  correct on the fallback either way.
- Only the handler path is off the pump. `SessionQueryHandler` dispatches through
  the executor; `SessionManager.searchSessions` (CLI, tests, any direct caller)
  executes the same statement inline on its own isolate. The guarantee is
  therefore scoped: a client search never blocks the canonical pump.

## 6. Off-pump execution

`agent/lib/evolution/search/session_search_executor.dart` defines the executor
seam:

- `InlineSessionSearchExecutor` runs the statement on the calling isolate. The
  standalone CLI and tests use it.
- `IsolateSessionSearchExecutor` owns one long-lived worker isolate with its own
  **read-only** connection to the same `state.db`. The daemon registers it in DI
  for a file-backed runtime, so a client search never executes a statement on the
  canonical event pump. Callers that bypass the handler — the CLI through
  `SessionManager.searchSessions`, and tests — stay inline by design.

Concurrency contract:

- **single flight** — at most one statement executes at a time;
- **coalescing** — at most one pending request, newest wins; the displaced
  request is answered with a typed `search_superseded` event and no results;
- **no per-request isolate** — the connection, its page cache, and the `-shm`
  mapping are created once and reused;
- **no cancellation** — `package:sqlite3` exposes no `sqlite3_interrupt`, so an
  abandoned statement runs to completion in the worker. That is the price of
  never blocking the pump, and the coalescing rule bounds it to the running
  statement plus the newest queued one;
- **bounded failure recovery** — a worker that dies fails its outstanding
  request with a typed failure and is recreated on the next search.

One INFO line per search carries duration, hit count, limit, cursor presence,
and the outcome. It never carries query text, a title, a snippet, or an id.

## 7. Deliberate non-goals

- **FTS is not implemented.** The projection is a narrow, pre-normalized table;
  the operator benchmark measures it before any index is considered. FTS stays
  behind that measured gate, because it would add a capability matrix (Windows
  packaging, distribution-dependent FTS5, trigram tokenizer absence) to a
  correctness fix. If it is ever adopted it can only be a **filter**: ranking,
  `order_at`, the cursor, and the observed result set must stay produced by the
  unchanged statement over the matched set.
- **No Arabic folding.** The normalizer preserves diacritics; folding them is a
  product change.
- **No Client deadline change.** The `null`-on-expiry and late-response-discard
  client defects remain separate and separately approved.
