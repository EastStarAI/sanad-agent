---
title: "Conversation Search Latency (Issue 479)"
status: in_progress
---

## Goal

Make conversation search return within the interactive budget on a live-scale
state database without changing ranking, cursor, Arabic normalization, snippets,
or authorization scope, and without letting a slow search block the daemon's
canonical event pump. The Client deadline is unchanged.

**The budget applies before the projection is complete, not after.** A search on
a database the backfill has not finished is still a user-facing search: it must
answer inside the same interactive budget, with the same hits, order, snippets,
and cursors. Correctness alone is not acceptance, and neither is a steady-state
number taken after the backfill. A partly projected database whose fallback
costs a baseline-sized scan is an open failure of this plan until a measurement
on the real snapshot shows otherwise; the projection is not allowed to be the
only thing standing between the user and the deadline.

## Locked Scope

- The searchable surface is projected once at write time; the live write path,
  the read path, and the backfill consume that one definition.
- Ranking, `order_at`, `match_rank`, the keyset cursor, anchors, stored snippets,
  the Arabic normalization contract, and device-wide session scope stay exactly
  what the pinned statement produced. Any mismatch is a design failure.
- No FTS in this change. It stays behind the operator benchmark's measured gate
  and, if adopted later, may only filter a matched set the unchanged statement
  ranks.
- No Client deadline change and no Client change. `null`-on-expiry and the
  late-response drop remain separate defects with separate approval.
- Startup only creates the additive tables; history is projected by a
  progressive, resumable backfill, never by a blocking wholesale migration.
- The daemon executes searches on one long-lived read-only worker isolate. There
  is no in-flight statement cancellation: `package:sqlite3` exposes none, and
  the contract is single flight plus one coalesced newest-wins pending request.
- Benchmark evidence comes only from an explicit copy of a real state database
  on the operator's machine. No real database, Home, credential, or snapshot is
  read by this task's tooling, and no path, term, title, snippet, row, or id
  enters a result file.

## Gates

### G0 — Research inputs
- [x] Read the approved root fix, its independent design critique, the benchmark
      design, the test matrix, and the original study.
- [x] Verify the pinned tree's read path, write funnel, delete paths, classifier,
      schema order, and gateway dispatch.
- [x] Confirm no tracked plan, open PR, or branch already owns Issue 479.

### G1 — Write-time projection
- [x] Additive `search_projection_schema.dart` appended last; schema snapshots
      regenerated with only additive objects.
- [x] `SearchSurfaceDefinition` mirrors the five visible-text legs and the title.
- [x] `SearchProjectionWriter` maintains surfaces on insert, in-place rewrite,
      suffix delete, bulk delete, title write, and session delete.
- [x] Bounded predecessor repair on every append and rewrite, plus a successor
      re-derive when an insert lands below the session maximum (a replay or an
      importer is not an append).
- [x] Read path unions the projection arm with the pinned statement restricted to
      sessions the backfill has not rebuilt.
- [x] Snippets re-read from the matched raw row.
- [x] Progressive, resumable, idempotent backfill with a per-session watermark.
- [x] The row and its projection are one atomic unit: `persist` opens the
      transaction itself in autocommit and joins the caller's boundary otherwise.
      The two bulk-delete paths and the three title writers do the same, so a
      crash cannot commit one without the other.

### G1b — Backfill ownership
- [x] The started run is cancelled and awaited by the daemon's termination hook;
      a database failure inside the run is logged and ends it.

### G2 — Off-pump execution
- [x] Executor seam with an in-process and an isolate implementation.
- [x] One long-lived read-only worker connection; single flight; one coalesced
      pending request; typed superseded/failed outcomes; recreate after death.
- [x] Search envelope is asynchronous and carries one counted lifecycle line
      with no query text, title, snippet, or id.

### G3 — Verification
- [x] Projection semantics, maintenance, parity, pagination, snippets, privacy,
      and backfill resumability covered by focused tests.
- [x] Off-pump queue and envelope covered by focused tests.
- [x] Bench path rules, fail-closed roots, artifact vocabulary, and the
      mid-backfill gate covered by focused tests.
- [x] Fallback rebuilt on the projection's own definition: the projection arm in
      SQL, incomplete sessions reduced in Dart with
      `SearchSurfaceDefinition`, one merge for order, cursor, and `has_more`.
      Coverage: the two arms must return identical hits, ranks, anchors,
      snippets, and order for every query shape, and identical cursor pages.
      Measured 7× faster than the pinned statement on a common term.
      **Scope of that claim, stated exactly:** the unit suites prove the
      projection arm and the shipped fallback agree with each other; the pinned
      pre-479 statement is no longer in `agent/lib` and is compared only by the
      offline benchmark's baseline arm, which is the only place legacy parity can
      still be measured.
- [x] SQL-side optimizations measured and removed on real evidence: the
      `MATERIALIZED` hint (1.6× on the replica, moot once the SQL fallback was
      gone) and the raw candidate prefilter (9–10× for rare terms, but 14.8 s
      against a 12.4 s baseline on the real snapshot, where the term was
      common). Both are recorded in the design doc as rejected, not tuned.
- [x] Phase accounting (`SearchPhaseTimings`, opt-in, zero cost unset) and the
      offline `profile` command: per-phase split of one search plus the wall of a
      full projection build on a copy and a search after that build. Aggregate
      only; terms are reported by index. This is what turns the open first-run
      question into a measurable one.
- [x] Bounded exact fanout prototype, **off the production path**, and its
      order-neutral bench: deterministic session partition, one read-only
      connection per worker over the same immutable copy, fixed top-`limit + 1`
      per worker and overall, production comparator for the merge, digest parity
      required at 1, 2, and 4 workers, discarded warm pass, reversed round order,
      medians with ranges, in-process RSS, opt-in `ps` CPU sampling, and a
      concurrent short-read control probe.
- [x] **The fanout prototype and its `fanout`/`contention` commands are removed
      from this tree.** Their measurements stay in this record and in the design
      doc as an archived experiment; the runbook no longer tells an operator to
      run a command that does not exist, and reviving them would be a new design
      with its own exactness and liveness proof.
- [x] **Work-bounded prewarm slices (shipped).** A write transaction covers at most
      `sliceMessages` message rows (default 200) and the run yields between
      transactions, so the pump's worst-case wait is a chosen work budget instead
      of whichever sessions sort first. A session larger than the budget is rebuilt
      in consecutive slices; only the final slice writes `complete = 1`, so an
      interrupted session serves from the exact fallback and its partial rows are
      never results. Tests: a 900-message session rebuilds with a bounded maximum
      transaction, and a session stopped mid-way returns identical hits before,
      during, and after completion.
- [x] **Prewarm measurement mode (`prewarm`)**: production storage functions on a
      scratch copy, reporting `transactions`, `transaction_ms_mean`,
      `transaction_ms_max`, and concurrent short read/write latency. The replica is
      explicitly not the sizing fixture: 16 vs ~235 messages per session.
- [x] **Time-indexed readiness measurement support:** `session_search` now logs
      `arm=` and `pending_sessions=` beside `duration_ms`, so the coordinator can
      read a curve against the unprojected fraction instead of guessing from a
      single total.
- [x] **Real-dataset prewarm measured:** 20.922 s, 2311 transactions, mean
      8.994 ms, max 157.569 ms, zero pending. The stall bound is real; slicing costs
      8.02 s of total build time (1036 extra transactions at ~7.7 ms).
- [x] **Pre-completion latency is accepted by the owner and is not a merge blocker.**
      On a legacy database the first searches may run while the projection is being
      built and are served by the exact fallback, which can exceed the Client's
      existing timeout; that is a transparently documented one-time warm-up. No
      timeout, boot step, or UX change was made, and no search returns partial,
      cached, or missing results.
- [x] **Correctness gates stay in force regardless of that acceptance:** identical
      hits, ranking, visibility, snippets (Arabic diacritics, substring), cursors,
      and preserved partial parity versus the pinned statement; concurrent small
      reads and writes stay responsive; the build is resumable and bounded per
      transaction (measured max 157.569 ms on the real copy).
- [x] **Mid-rebuild mutation guard:** a session whose active row set changes during
      a multi-slice rebuild is never marked complete — it stays on the exact
      fallback and is rebuilt next pass, counted as `invalidatedSessions`. Slice
      writes are idempotent over their row range so a concurrent write cannot abort
      a slice.
- [ ] **Operator before/after proof (owner-run, sandbox):** multi-term, aggregate-only
      artifacts, at steady state and during the warm-up, using the recipe in
      `docs/qa_maintenance/search_479_benchmark.md`. Single-run records are not
      percentiles and no curve is extrapolated from them here.

### G4 — Independent-review repair (changes verdict on 1072bc40)
- [x] **A slice that meets an undecodable stored row reports `blocked`** instead of
      "more slices" at the same offset; the run drops the watermark, counts the
      session as deferred, and moves on; a defensive guard defers any
      non-advancing slice. The next run retries the session.
- [x] **The fallback read path is total.** It skips an undecodable row for its own
      surfaces and treats it as an opaque successor, matching the pinned
      statement's NULL role, so one corrupt row cannot throw a search.
- [x] **Completeness is validated inside the publishing transaction.** The final
      slice re-checks `(count, max id)` before writing `complete = 1`, so a reader
      on a separate connection never sees a complete session missing a covered
      row.
- [x] **The worker isolate carries `arm` and `pending_sessions`**, and `pending`
      means unprojected sessions (the fallback scan's own count), not the
      incomplete sessions a query happened to match.
- [x] **The benchmark digests are ordered streams** covering rank, order key,
      session, matched row, anchor kind and ordinal, the snippet source digest,
      the snippet digest, the anchor-event digest, page boundaries, and cursors.
- [x] **`compare` decides only what it can decide.** It rejects mismatched
      snapshot/workload/limit/repeat/warmup, rejects a run that recorded an error,
      implements gates 6, 7, 8, and 8b, reports gate 9 as `operator`, and never
      reports `passed` while a tool gate is false or unmeasured.
- [x] **The partial (first-run) arm has its own database and metrics file**; the
      candidate arm and its evidence survive it, and nothing is overwritten
      without `--force`. `--terms` is required for a measured run.
- [x] **Cold is the first execution on the fresh connection**, before any warmup.
- [x] **Stale experiment instructions are gone**: the `fanout` and `contention`
      runbook sections and the present-tense design-doc references are archived.

## Acceptance Criteria

- [x] Given an append that changes the previous row's terminality, when the write
      commits, then the previous row's surface kind, ordinal, priority, and
      anchor follow the classifier in the same transaction.
- [x] Given an insert below the session maximum, when it commits, then its own
      surfaces and its successor's follow the classifier, exactly as a full
      rebuild would produce them.
- [x] Given a projection write that fails, when the unit unwinds, then no message
      row or title is left committed.
- [x] Given a database in which only some sessions are projected, when a search
      runs, then its hits, order, snippets, and cursor equal a fully projected
      database's.
- [x] Given an interrupted backfill, when it resumes, then search results are
      unchanged and no surface row is duplicated.
- [x] Given a search that is still running, when the client lists sessions or
      streams a turn, then those answers are produced without waiting.
- [x] Given a second search while one is running, when the first is still
      outstanding, then at most one request waits and the displaced one is
      answered with a typed outcome.
- [ ] Given the operator's real snapshot, when the benchmark runs, then hit and
      page digests are exact between arms before any timing is read.

- [x] Given a stored row whose payload cannot be decoded, when the backfill runs,
      then the run terminates, that session stays on the exact fallback, and the
      next run retries it.
- [x] Given a session whose row set changes during a multi-slice rebuild, when the
      final slice ends, then no completeness row is published outside the
      transaction that validated it.
- [x] Given the worker isolate, when a search is served there, then its result
      carries the same arm and unprojected-session count as the in-process path.
- [x] Given two benchmark arms from different snapshots, term sets, limits,
      repeats, or warmups, when `compare` runs, then it refuses to score them.
- [x] Given a benchmark document that recorded an error, when `compare` runs, then
      the verdict is not a pass.
- [x] Given a tool gate that was not measured, when `compare` runs, then `passed`
      is false and the gate is listed in `unmeasured_gates`.
- [x] Given the partial arm, when it is measured, then it is answered by the
      shipped read path over a database with a real backlog, and `compare` scores
      that from aggregate witnesses (`read_path`, pending-session min/max, and
      matched-term row shape) rather than from the arm label alone.
- [x] Given a runner that routes the partial arm back to the pinned statement,
      when the CLI regression runs, then it fails; with the shipped path it
      passes.

## Definition of Done

- [x] `fvm dart analyze` clean in `agent/`.
- [x] Focused suites: projection, off-pump, search, history identity, in-place
      rewrite, history pagination, schema snapshot, bench safety, bench
      end-to-end.
- [x] Design, schema, and benchmark documentation updated in the same change;
      `docs/llms.txt` indexed; owning contracts updated.
- [x] `graphify update .` after the code change.
- [ ] Operator benchmark evidence attached to this plan.
- [x] The change exists only as writer checkpoint `58bbf372` and the local
      integration merge on top of it; no push, PR, issue write, or live-runtime
      action was performed.

## Current Status

G0-G4 are implemented and verified locally in the isolated worktree, committed as
writer checkpoint `58bbf372`, integrated onto public `main` at `0c8ba4fc` (PR 536)
in `1072bc40`, and repaired after the independent review in `a9bc978b` (runtime)
plus the benchmark/verdict repair committed with this document.

The integration resolved the two write paths both changes touched — `SqliteTransaction`
keeps both `joinOrRun` and `readSnapshot`, and `SessionMessageRepository` keeps PR
536's displayed-history generation bump and Issue 479's rebuild in the same
transaction — and regenerated all four shared schema snapshots canonically.

The review repair closed both runtime blockers (a non-advancing slice livelocked
the backfill forever; the fallback threw on the same undecodable row it could not
project), moved the completeness proof inside the publishing transaction, made the
worker isolate report the arm and the true unprojected-session count, and rebuilt
the benchmark's digest, verdict, first-run arm, cold measurement, workload, and
output safety as described in G4. Documentation was corrected in the same pass:
the runbook no longer instructs a removed command, the design doc and both contracts
describe the fallback as the Dart reducer, and the parity claim is scoped to what
the suites actually compare.

A second review re-check found one remaining benchmark blocker and it was fixed
in the next local checkpoint: `--arm partial` executed the pinned pre-479
statement, because only `candidate` was routed to the shipped engine. Gates 8 and
8b therefore compared the pinned statement with itself and could never fail. The
runner now routes `baseline` alone to the pinned statement and both `candidate`
and `partial` through `SessionSearchQueryEngine.selectRows`, and every metrics
document carries aggregate read-path witnesses — `read_path`, the engine's
unprojected-session min/max, and the count of matched terms answered in each row
shape — which gates 4, 5, 8, and 8b require. `agent/test/tool/search_479_bench_cli_test.dart`
drives the real entry point end to end and fails against the previous routing. The
same pass awaited the test suite's arm materialisations, which had been racing the
measurements, and corrected the runbook's copy recipe (a `mode=ro&immutable=1`
integrity check, because any other open creates the sidecars the harness refuses),
its single-recipe ordering, and its statement of what the unit suites can and
cannot prove about parity.

The operator's real-snapshot run has since produced the write verdict and the
preparation-window correctness parity recorded below. The matched partial-arm
timing was not taken, so the operator benchmark evidence remains incomplete and
gate 7 remains a known failure the owner accepted rather than a gate that
passed. An independent reviewer's re-check in its own session has since completed and
accepted this record with the wording fixes below applied.

## Write-gate correction (benchmark only)

Source study at `5e8d3402` found that gate 7 was not measuring comparable work: the
baseline arm ran a bare `INSERT` (plus an in-memory identity read) while the
candidate arm ran the whole production funnel, and the write copy was produced by
`VACUUM INTO`, whose output is `journal_mode = delete` even though production runs
WAL with foreign keys on. The target session was arbitrary and unrecorded.

The correction stays inside the benchmark and its operator runbook; no runtime,
schema, ratchet, timeout, or CI change is involved.

- The comparator is a pinned copy of the pre-479 `persist` funnel (`0c8ba4fc`):
  identity read, duplicate lookup, INSERT. A regression test proves both funnels
  store byte-identical rows.
- `write` measures on a disposable **byte** copy of each arm, with
  `busy_timeout = 5000`, `foreign_keys = ON`, `journal_mode = WAL`, and
  `synchronous = NORMAL`, read back from the writing connection and recorded.
- The target is the largest session by message count; the workload alternates
  user → assistant with realistic payload sizes; the artifact carries
  snapshot, history, target, workload, and storage digests so `compare` can refuse
  two artifacts that are not the same experiment.
- `write-<arm>.json` is a separate artifact. `run` no longer accepts
  `--write-inserts`, and `compare` never reads an embedded `write` block, so the
  old incomparable timings cannot pass. Gate 7's 10 % ceiling is unchanged.

The corrected measurement is expected to be *less* favourable than the old one:
with WAL and `synchronous = NORMAL`, a message write no longer pays a per-commit
fsync, so the projection's per-message CPU and page work is a larger share. A
failing number is a finding for review, not a reason to widen the gate.

## Owner-accepted write-gate exception (documented, not waived in code)

Gate 7 keeps its exact wording and its 10 % ceiling. No tool behaviour, test, CI
check, gate definition, threshold, or ratchet was relaxed, and the maintainer
accepted the measured write overhead as a documented exception against a gate
that still fails. The harness therefore still reports gate 7 `false`, still
names it in `failed_gates`, and `compare.passed` stays `false`. This is an
owner-accepted exception, not a waiver in code, and it must not be re-described
as a pass, as a measurement gap, or as a demoted gate.

The measurement that decides the gate was taken on the real offline copy, on the
comparable pre-479 funnel, under production WAL, with 50 writes per arm:

- message insert p95: 0.234 ms pre-479 -> 0.552 ms with the projection, i.e.
  +0.318 ms per message (about 0.64 ms per two-row turn);
- against a steady search p95 on the same copy that moved from 9182.183 ms to
  55.408 ms;
- with no timeout, boot step, or Client UX change accompanying it.

That overhead is far above the unchanged 10 % ceiling, so gate 7 fails exactly
as written.

What this record does not establish: one host, one snapshot, and a pinned
pre-479 comparator rather than an instrumented live writer. That comparator can
only be cheaper than the real pre-479 funnel, so the measured write regression
is an upper bound; the reviewer also notes that the shipped `persist` self-wraps
each write, so the candidate arm is an upper bound of its own. No figure here is a first-run latency curve,
no live UI measurement was taken, and no read gate is affected: the write
correction and this exception stay inside the benchmark and its runbook.

## Preparation-window evidence (gate 8)

On the same real copy, correctness during the preparation window was measured
with 10 terms, one sample each, with 1250 of 1275 sessions unprojected: the
ordered hit digest and the ordered page digest both equal the baseline's. That
is the gate-8 exactness leg (gates 4 and 5 parity) while the projection is still
being built, not a timing; it does not make gates 4 and 5 green for a copy that
is still partly projected.

No matched partial-arm artifacts were retained, so gate 8 reports `not_measured`
for its cost comparison: neither a pass nor a failure. The one-sample partial run
above is a parity witness only and cannot stand in for the matched 10×10
affordability leg. The owner already accepted that this one-time preparation may
exceed the Client's existing deadline (gate 8b), and that acceptance relaxes no
timeout, boot step, or answer.
