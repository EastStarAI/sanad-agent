---
title: "Conversation Search Benchmark (Issue 479)"
description: "Operator runbook for the offline, aggregate-only before/after benchmark that runs against an explicit copy of a real Sanad state database."
---

# Conversation Search Benchmark (Issue 479)

This runbook produces the before/after evidence for the conversation-search fix
on a **real, consistent copy of the current Sanad state database**. It is the
only source of accepted timings: unit fixtures prove semantics, never speed.

The harness is `agent/tool/search_479_bench.dart`. It is a developer tool, not a
shipped component: it is never imported by `agent/lib`, never compiled into the
release binary, and never runs inside the daemon.

## 1. What leaves the machine

Nothing. The tool has no network path, starts no daemon, binds no port, and reads
no Home, configuration, credential, or provider file. Its only input is the
database copy the operator hands it, and its only outputs are aggregate
durations, counters, boolean equalities, and SHA-256 digests.

Never written anywhere, including the results files and stderr: a file path, a
query term, a title, a snippet, message content, a session id, a message id.

The only free-form data it keeps are two one-way digests: `snapshot_sha256` (so
`compare` can prove both arms came from the same copy) and `workload_sha256` (so
a run's term set can be identified without being disclosed). Neither can be
reversed into content; attach `compare.json` and `env`-level facts, never the
snapshot or the term file.

Three properties are enforced by tests rather than by review alone:
`agent/test/tool/search_479_bench_safety_test.dart` pins every path rule,
including the fail-closed ones, `agent/test/tool/search_479_bench_run_test.dart`
runs the whole prepare/arm/run/write/compare flow on a synthetic database,
rejects any artifact string outside a closed vocabulary, and proves the write
comparator (identical rows from both funnels, no score outside production
storage, no pass from a legacy embedded block), and
`agent/test/tool/search_479_bench_cli_test.dart` drives the real entry point and
requires the read-path witnesses below — it fails if the partial arm ever stops
using the shipped read path. `SANAD_BENCH_DEBUG=1` prints a SQLite error's message
(never its statement, bindings, or a path) and exists for diagnosis only.

## 2. Producing the input copy

The tool never opens the live database, so consistency is established here, by
the operator, and not by the harness. Two rules decide whether the numbers mean
anything:

1. **The Primary is never opened read-write and is never stopped.** The copy is
   taken *while it runs*, through SQLite's online backup API from a **read-only**
   connection. A plain `sqlite3 <home>/state.db ".backup ..."` is not that
   command: the CLI opens the file read-write by default, which can replay a hot
   journal, checkpoint the WAL, create `-wal`/`-shm` siblings, and take a write
   lock on a running Home.
2. **The copy is validated without opening it read-write.** Any read-write open
   of the copy — including a bare `PRAGMA integrity_check` — creates
   `-wal`/`-shm` siblings for a WAL-mode database, and the harness refuses a file
   that already has sidecars because it cannot then tell a clean copy from one a
   writer touched. Open the copy with `mode=ro&immutable=1` instead: `immutable`
   skips locking and WAL recovery, so the check reads the bytes it is given and
   creates nothing. That is only safe because rule 1 already produced a finished
   copy that no process is writing.

Create a real directory outside this repository and outside any Sanad Home. It
must not sit behind a symlinked path component: on macOS `/tmp` and `/var` are
symlinks, so use something like `~/sanad-bench` rather than `/tmp/bench`.

```bash
OUT=$HOME/sanad-bench
mkdir -p "$OUT"

# Online backup from a read-only connection. `mode=ro` makes a write by the CLI
# impossible: no journal replay, no checkpoint, no sidecar, no write lock.
sqlite3 "file:$HOME/.sanad/state.db?mode=ro" ".backup '$OUT/operator-copy.db'"

# Validate the copy itself without creating a journal or a sidecar.
sqlite3 "file:$OUT/operator-copy.db?mode=ro&immutable=1" "PRAGMA integrity_check;"
ls "$OUT"/operator-copy.db*    # expect `operator-copy.db` and nothing else
```

If the read-only open fails with `unable to open database file`, the Home is not
in a state a read-only reader can use — typically a `-wal` left by a crashed
writer with no `-shm`. Stop there and let the runtime recover the database. Do
not fall back to a read-write open, and do not delete a `-wal` beside the
Primary.

A `-wal`/`-shm` beside `operator-copy.db` after the integrity check means
something wrote to the copy. Throw the copy away and take it again; do not delete
the sidecars and continue, because the harness then has no way to know what those
pages are.

### What the harness can and cannot prove

The harness re-checks the sidecar rule immediately before and after it reads the
file, hashes the source before and the copy after, and runs
`PRAGMA integrity_check` on its own working copy. That detects a torn read and a
writer that appeared mid-copy. It cannot prove SQLite consistency on its own: a
stale-but-consistent file (the normal result of a lost WAL) passes every one of
those checks. The consistency precondition is the online backup above, taken from
a read-only connection, and the harness refuses to pretend otherwise.

The tool also refuses a path that is relative, missing, a directory, a symlink,
contains a symlinked directory component, resolves inside this repository, any
Git worktree of it, or any Sanad Home, or carries a `-wal`/`-shm`/`-journal`
sibling. It fails closed: when the user home directory cannot be determined, or
`git` cannot enumerate the repository's worktrees, it refuses instead of
proceeding with a partial rule set.

## 3. Running the benchmark

There is one sequence. Run it in order, once, from `agent/`; do not reorder it and
do not run `compare` before the last arm. `--out` must be an absolute path outside
this repository and outside any Sanad Home, with no symlinked directory component
(so not `/tmp` on macOS), and it must not point at the Primary's own directory.

```bash
OUT=$HOME/sanad-bench      # the same directory §2 filled
cd agent

# 0. The workload. One term per line; see "Term coverage" below.
$EDITOR "$OUT/terms.txt"

# 1. Pristine snapshot plus manifest. The database path is read from stdin so it
#    never enters shell history.
printf '%s\n' "$OUT/operator-copy.db" | \
  fvm dart run tool/search_479_bench.dart prepare --out "$OUT"

# 2. The three arms, all from that one pristine snapshot, verified byte-identical
#    before they are materialised.
fvm dart run tool/search_479_bench.dart arm --out "$OUT" --arm baseline
fvm dart run tool/search_479_bench.dart arm --out "$OUT" --arm candidate
fvm dart run tool/search_479_bench.dart arm --out "$OUT" --arm partial --chunk 25

# 3. The three read measurements, each in its own process, with the same term
#    file and the same limits. `--terms` is required: the workload is part of
#    the experiment, and a run that invented its own terms could not be compared.
fvm dart run tool/search_479_bench.dart run --out "$OUT" --arm baseline \
  --terms "$OUT/terms.txt" --repeat 10 --warmup 3 \
  --concurrency-reads 500
fvm dart run tool/search_479_bench.dart run --out "$OUT" --arm candidate \
  --terms "$OUT/terms.txt" --repeat 10 --warmup 3 \
  --concurrency-reads 500
fvm dart run tool/search_479_bench.dart run --out "$OUT" --arm partial \
  --terms "$OUT/terms.txt" --repeat 10 --warmup 3

# 4. The short write measurement that owns gate 7, one process per arm. It
#    writes write-<arm>.json and never touches the read evidence above.
fvm dart run tool/search_479_bench.dart write --out "$OUT" --arm baseline \
  --messages 50 --warmup 3
fvm dart run tool/search_479_bench.dart write --out "$OUT" --arm candidate \
  --messages 50 --warmup 3

# 5. One verdict, after the last measurement.
fvm dart run tool/search_479_bench.dart compare --out "$OUT"
```

`compare` writes `<out-dir>/compare.json` and prints the same document. Attach
`compare.json` and `env`-level facts, never the snapshot, the term file, or a
path.

### The three arms

| Arm | Database | Read path |
|---|---|---|
| `baseline` | pristine copy, no projection tables | the pinned pre-479 statement |
| `candidate` | pristine copy, backfill run to completion | the shipped engine |
| `partial` | pristine copy, exactly one backfill chunk applied | the shipped engine |

The partial arm has its own database and its own metrics file, so measuring it can
never overwrite the completed candidate arm or its evidence. It is the arm that
answers "what does a database that is still being projected cost", and it is the
only arm where the shipped fallback and the projection serve the same page.

`arm --arm partial` refuses to report unless the arm really is partly projected:
it applies one chunk, then requires the number of still-unprojected sessions to be
strictly between zero and the session count. A `--chunk` at or above the session
count therefore fails the command instead of silently measuring the pure fallback.
It reports `projection_pending_before`, `projection_pending_after`,
`projection_sessions_total`, and `sessions_rebuilt`.

`--arm candidate --mid-backfill` is refused on purpose: that sequence used to
rebuild the candidate database in place and destroy its metrics.

### The write gate (gate 7)

`write` is a short, separate run with its own artifacts. It answers one question
and nothing else: on the same snapshot, the same target session, and the same
realistic message sequence, does a message write cost more after Issue 479 than
before it?

Both arms run the **same funnel**. The baseline arm runs a pinned copy of the
pre-479 `MessageHistoryIdentity.persist` (`0c8ba4fc`): an identity read, one
duplicate-`message_id` lookup, then the INSERT, with no projection work. It is
not a bare INSERT. The candidate arm runs the shipped `persist`, which is that
same funnel plus the projection write. A test proves both funnels store
byte-identical rows, so the gate compares one write, not two.

The measurement copy is a **byte copy** of the arm. `VACUUM INTO` rewrites the
database in rollback-journal mode, which journals every page a commit dirties and
would measure a different storage engine. The copy is opened with production's
storage configuration, and the values are read back from the connection that
wrote: `busy_timeout = 5000`, `foreign_keys = ON`, `journal_mode = WAL`, and
`synchronous = NORMAL` (the bundled SQLite's default for an existing WAL
database, set explicitly because a copy converted from rollback mode keeps
`FULL`). `compare` scores gate 7 only when both artifacts agree on all of them.
Nothing is subtracted from the reported p95: it is the funnel's own cost.

The target and workload are pinned and recorded so two artifacts can be proved to
describe the same experiment:

- **Target:** the largest session by message count, with its session-id digest,
  row count, and active-row count. An arbitrary first session could hold two rows
  and hide the predecessor rewrite.
- **Workload:** alternating user → assistant rows carrying a complete identity,
  with recorded payload sizes (about 0.2 KiB and 1.5 KiB) and a deterministic
  workload digest. `--warmup` writes are discarded and recorded.
- **History:** a digest over the target session's stored rows and the table
  counts, equal on both arms.

`write` refuses to report unless the copy really adopted the production storage
configuration, the candidate arm has nothing left unprojected, every measured
write landed exactly once, and the projection is still complete afterwards.
`--arm partial` is refused: gate 7 is a steady-state gate.

`compare` reads only `write-baseline.json` and `write-candidate.json`. A per-arm
`write` block inside `metrics-<arm>.json` — the shape metrics schema 3 produced —
is never read, because it compared a bare INSERT against the full funnel on a
rollback-journal copy. If the write artifacts are missing, unsupported, or
describe different snapshots, targets, workloads, storage settings, or a
candidate that was not fully projected, gate 7 is `not_measured` and
`write_evidence.reasons` names the mismatch. It never passes.

#### Recorded outcome: an owner-accepted exception, not a waiver

Gate 7 keeps its exact wording and its 10 % ceiling. No tool behaviour, test, CI
check, gate definition, threshold, or ratchet was relaxed; the maintainer
accepted the measured overhead as a documented **owner-accepted exception**
against a gate that still fails. The verdict stays unchanged in shape: `compare`
reports gate 7 `false`, names it in `failed_gates`, and leaves `passed` false.
Never present this gate as measured-and-passed, as unmeasured, or as no longer
applicable.

Measured on the real offline copy, on the comparable pre-479 funnel, with
production WAL and 50 writes per arm: message insert p95 0.234 ms -> 0.552 ms,
i.e. +0.318 ms per message (about 0.64 ms per two-row turn), against a steady
search p95 that moved 9182.183 ms -> 55.408 ms on the same copy. The larger
12.482 s and 12.367 s figures in the projection's technical doc come from a
different copy and sampling, and the pinned-statement baseline measured here is
the one the gates score against. No timeout, boot step, or Client UX change
accompanies it.

Limits of that figure: one host, one snapshot, and a pinned pre-479 comparator
rather than an instrumented live writer — that comparator can only be cheaper
than the real funnel, so the measured write regression is an upper bound — plus
the reviewer's note that the shipped `persist` self-wraps each write. It is not
a first-run latency curve, it carries no live UI evidence, and it licenses no
read-gate claim.

### Read-path witnesses

`compare` must not trust the label on the arm; it has to know which statement
answered the reads. Every `metrics-<arm>.json` therefore carries aggregate
witnesses, and gates 4 and 5 require the candidate's while gates 8 and 8b require
the partial arm's:

- `read_path` — `pinned` or `shipped`, decided by the runner from the arm, and
  cross-checked against the row shape;
- `pending_sessions_min` / `pending_sessions_max` — the engine's unprojected
  session count on each measured read (shipped arms only); it must be `0` on the
  candidate arm, and constant, positive, and equal to
  `arms/partial.json`'s `projection_pending_after` on the partial arm;
- `shipped_row_terms` / `pinned_row_terms` — how many measured terms came back in
  each row shape. A shipped row carries `match_source_field`, a pinned row
  carries `match_content`, and a term that matched nothing counts in neither. The
  partial arm must show zero pinned-shape terms and at least one shipped-shape
  term.

These are counts and booleans. No term, path, id, or content crosses the boundary,
and a run whose page was empty cannot satisfy a gate by looking "clean".

### Term coverage

The term file is one term per line. Cover, in this order: a common Latin term of
3+ characters, a Latin term of 1–2 characters, an Arabic term of 3+ characters
with diacritics, the same word without diacritics, a two-character Arabic term, a
term that matches a title only, one that matches message text only, one that
matches both, and one that matches nothing. The file's content is read once,
hashed, and never echoed.

At least one term must match, on every arm. The row-shape witnesses count matched
terms, so a term file where nothing matches would leave the witness empty and the
gates unmeasured rather than passed.

### Phase profile (one command, decides the architecture)

Run it after the arms exist; it reads the same term file:

```bash
# On the migrated arm; the build is measured on the baseline arm's copy.
fvm dart run tool/search_479_bench.dart profile --out "$OUT" --arm candidate \
  --terms "$OUT/terms.txt" --repeat 3
```

`profile-candidate.json` carries, per term index, the split between the
projection query, the incomplete-session scan, the message reads, the
decode/classify/match reduction, and the merge — plus `build.wall_ms` (a full
projection build on a copy of the same snapshot) and `search_after_build_ms`
(one search on that built copy). Read it as follows:

- `reduce_ms` dominant → the fallback's own CPU is the cost. A bounded worker
  fanout was prototyped and measured earlier and is **not** in this tree; reviving
  it would need spare cores and its own exactness proof, so it is not a lever this
  runbook can pull.
- `message_read_ms` dominant → the cost is bytes, every exact read path pays it,
  and the answer is build-before-need or an explicitly stated floor.
- `build.wall_ms` close to the fallback's total → build-before-need dominates,
  because it pays once and leaves ~50 ms searches behind it.

The profile does not and cannot report whether the page cache was warm: nothing
in this harness drops or controls it. Run it twice and report both if coldness
matters; never label a single run cold.

## 4. Acceptance gates

The verdict is machine-readable; do not hand-read the table. `compare` decides
every gate this tool can measure and says which ones it cannot:

- `gates` holds `true`, `false`, or `not_measured`; `gate_source` names the owner
  (`tool` or `operator`); `failed_gates` and `unmeasured_gates` list the rest.
- `passed` is true only when the documents describe the same snapshot, workload,
  limits, repeats, and warmups, no arm recorded an error, and **every** tool gate
  is true. A gate that was not measured is never a pass.
- Gate 9 is an operator gate: this tool cannot run the index capability probe, so
  it reports `operator` and is never folded into `passed`.

| Gate | Source | Condition | Meaning on failure |
|---|---|---|---|
| 1 | tool | candidate p95 ≤ 1000 ms at `limit: 20`, page 1 | performance verdict |
| 1b | tool | candidate p99 ≤ 3000 ms | performance verdict |
| 2 | tool | candidate p95 ≥ 10× below baseline p95, same snapshot and run | performance verdict |
| 3 | tool | candidate cold (`cold_ms`) ≤ 3000 ms, where cold is the **first** execution on the freshly opened connection, before any warmup | performance verdict |
| 4 | tool | ordered hit digest exact between arms for every term, and the candidate arm proves it ran the shipped path with nothing unprojected | **design failure**, or a vacuous comparison |
| 5 | tool | ordered three-page walk digest exact, page boundaries and cursors included, under the same candidate witness | **design failure**, or a vacuous comparison |
| 6 | tool | concurrent short-read p95 ≤ 200 ms while a search runs (measured when `--concurrency-reads` is passed; `not_measured` otherwise) | off-pump regression |
| 7 | tool | message insert p95 ≤ 10 % over the pinned pre-479 funnel, measured by the standalone `write` command on both arms, from the same snapshot and target, in WAL with foreign keys on | review the predecessor repair |
| 8 | tool | the partial arm satisfies gates 4 and 5, reports both projected and unprojected sessions, **proves it ran the shipped path over a constant positive backlog**, and costs no more than the baseline arm on the same snapshot | the fallback design is wrong, the gate measured the wrong database, or the fallback is doing repeated work |
| 8b | tool | every term on the partial arm answers with the baseline arm's exact hit count and order (nothing missing, nothing re-ranked), under the same partial-arm witness, and the most common term's cost is recorded beside the baseline's same-copy figure; **the existing Client deadline may expire during this one-time preparation, which the owner accepted** | the fallback lost or re-ranked a hit, or a pre-completion figure was reported as steady-state latency |
| 9 | operator | if an index arm is ever enabled and the capability probe lacks it, the run still satisfies gates 1 and 4 | fallback must fail closed |

The two digests are ordered streams, not sets: each hit contributes its rank,
order key, session, matched row, anchor kind and ordinal, the digest of the field
the snippet is taken from, the digest of the snippet, and the digest of its anchor
event id; each page contributes a boundary line and the digest of its cursor. A
reordered page, a changed snippet window, or a different source field is
therefore a different digest.

A parity failure (gate 4, 5, 8, or 8b) is never a timing result: it means the
projection and the pinned statement disagree about the same database. Note that
the two digests are *designed* to be equal — the fixed path must return the pinned
statement's answers. What separates a real parity pass from a vacuous one is the
read path: before the witnesses existed, a `partial` arm that ran the pinned
statement produced two identical digests and a green gate 8 that had compared the
pinned statement with itself.

Gate 8b is the first-run gate, and it is an **exactness** gate, not a p95 gate.
The owner accepted one consequence of the write-time design: on a legacy database
the first searches run while the projection is still being built, are served by
the exact fallback, and may exceed the Client's existing deadline — so the
existing timeout can fire during that transparent one-time preparation. No
timeout, boot step, acceptance gate, or UX was relaxed to make that true, and it
is not a merge blocker. What the gate therefore requires is that preparation
never changes an answer: the mid-backfill arm must satisfy gates 4 and 5 against
the fully projected arm, must report both projected and unprojected sessions, and
must record the cost of the most common term and the `hits` (selectivity) of
every term. Read selectivity from the arm's own `hits` per query; the harness
prints counts, never terms. A p95 taken before the build finished is a
fallback-cost figure and is never quoted as the product's steady-state latency.

Record the **common** term separately from the selective ones. A filter-based
optimization can only win by removing rows, so the common term is where a
fallback design is actually decided; on the last measured snapshot it was the
term that rejected the raw-prefilter design (14.8 s mixed against a 12.4 s
baseline). The shipped fallback reduces per-row cost instead of row count, so the
common term is the number that has to move.

Gate 8 is deliberately not a p95 gate. While most sessions are unprojected the
read path must still walk each of them with the shared reducer, so a partly
projected database costs about the baseline and cannot meet gate 1 by
construction; the honest question there is whether the fallback costs *more* than
the baseline on the same snapshot. Report the mid-backfill number as "fallback
cost", never as the product's steady-state latency.

#### Recorded outlook for the first-run gates

On the real copy, correctness during the preparation window was measured with 10
terms, one sample each, and 1250 of 1275 sessions unprojected: the ordered hit
digest and the ordered page digest both equal the baseline's. That is the
gate-8 exactness leg (gates 4 and 5 parity) for a database that is still being
projected, and it is not a timing; it does not turn gates 4 and 5 green for the
copy as a whole, which stays partly projected.

No matched partial-arm artifacts were retained, so gate 8 reports `not_measured`
for its cost comparison — neither a pass nor a failure — and the operator
evidence attached to the plan remains incomplete. The one-sample partial run
above is a parity witness only and cannot stand in for the matched 10×10
affordability leg. Gate 7 separately
fails and is recorded as the owner-accepted exception above; the verdict as a
whole is unchanged and is not a pass.

### Which historic read facts remain valid

The read side did not change in this correction, so an existing metrics pair stays
valid for every read gate: 1, 1b, 2, 3, 4, 5, 6, 8, and 8b. Those artifacts keep
their 100 samples per arm (10 terms × 10 repeats) and their ordered
`hit_digest`/`page_digest` parity. The `journal_mode` field at the top of a
metrics document describes the *source snapshot*; it is not a write-storage
claim.

Only gate 7 is re-opened. A timing in an embedded `write` block, or in any
artifact produced before this correction, is not evidence and cannot satisfy gate
7: it measured a bare INSERT in rollback-journal mode, on an arbitrary session,
with no record of the storage settings. Run the two `write` commands against the
same out-dir and re-run `compare` — with `--force`, because an earlier
`compare.json` is never replaced silently. The read metrics are not touched and
the read verdict is unchanged.

### Evidence limits

Single-run records are **not** percentiles, the harness does not control the page
cache, and its copies have no concurrent writer. A figure from it may size a build
or a merge; it may not be quoted as a first-run latency curve. Never attach
`metrics-partial.json` if the term file is not yours to disclose; the summary line
and `compare.json` are enough.

## 5. Hygiene

- The harness writes only inside `--out`, and every working copy is created there
  as a `VACUUM INTO` of its source rather than a byte copy, so a migrated arm's
  WAL is never silently dropped. The one exception is `write`, which byte-copies
  its arm into `<out>/arms/<arm>-write.db` on purpose: `VACUUM INTO` would reset
  the copy to rollback-journal mode. That copy is deleted with its journal
  siblings after the measurement, the arm itself is never opened read-write, and
  the artifact records the arm's digest. Delete `<out>/arms/` after the run.
- Every command validates `--out` the same way `prepare` does, and an existing
  arm, snapshot, or results file is never replaced without `--force`. Re-running
  into the same out-dir is therefore a deliberate act, not an accident that
  overwrites the evidence an earlier step produced.
- Run each command in a **separate process**. Page-cache warmth across a single
  process is not a measurement.
- Re-run `prepare` only from a fresh operator copy. A second `prepare` into the
  same out-dir refuses to overwrite the snapshot.
- Do not measure on a machine that is running the Sanad runtime, a build, or a
  test suite: the numbers are then not comparable.

## 6. Deterministic correctness lives elsewhere

Timings are never taken from unit fixtures. The projection's semantics, write
shape, delete/rewrite maintenance, title surfaces, snippets, privacy, and
backfill resumability are proved by
`agent/test/evolution/session_search_projection_test.dart`, the blocked-slice and
deferral rules by `agent/test/evolution/search_projection_blocked_test.dart`, and
the off-pump queue contract by
`agent/test/interfaces/platforms/sanad_gateway/session_search_off_pump_test.dart`.

Parity has two owners, and they are not interchangeable:

- The unit suites prove the **shipped engine against the shared fallback**: the
  projection arm, the fallback arm, and the merge are exercised in one process,
  and the merged page is checked against the fallback's own answers for the same
  database. They cannot prove parity with the pinned pre-479 SQL statement,
  because that statement exists only in `agent/tool/search_479/` — it is not
  shipped code, and it is not imported by `agent/lib`.
- The benchmark's `baseline` arm *is* the pinned statement, and it is the only
  place the two are compared. That is why gates 4, 5, 8, and 8b live in the
  benchmark and why the read-path witnesses above have to be part of the verdict:
  the harness is the sole owner of "the shipped path answers exactly like the
  statement it replaced", and it can only claim that when the arm it measured
  demonstrably ran the shipped path.
