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

Two properties are enforced by tests rather than by review alone:
`agent/test/tool/search_479_bench_safety_test.dart` pins every path rule,
including the fail-closed ones, and
`agent/test/tool/search_479_bench_run_test.dart` runs the whole
prepare/arm/run/compare flow on a synthetic database and rejects any artifact
string outside a closed vocabulary. `SANAD_BENCH_DEBUG=1` prints a SQLite error's
message (never its statement, bindings, or a path) and exists for diagnosis only.

## 2. Producing the input copy

The tool never opens the live database, so consistency is established here, by
the operator, and not by the harness. Two rules decide whether the numbers mean
anything:

1. **The Primary is never opened read-write and is never stopped.** The copy is
taken *while it runs*, through SQLite's online backup API from a **read-only**
connection. A plain `sqlite3 <home>/state.db ".backup ..."` is not that command:
the CLI opens the file read-write by default, which can replay a hot journal,
checkpoint the WAL, create `-wal`/`-shm` siblings, and take a write lock on a
running Home.
2. **The copy is validated on the destination**, never on the source.

Create a real directory outside this repository and outside any Sanad Home. It
must not sit behind a symlinked path component: on macOS `/tmp` and `/var` are
symlinks, so use something like `~/sanad-bench` rather than `/tmp/bench`.

```bash
OUT=$HOME/sanad-bench
mkdir -p "$OUT"

# Online backup from a read-only connection. `mode=ro` makes a write by the CLI
# impossible: no journal replay, no checkpoint, no sidecar, no write lock.
sqlite3 "file:$HOME/.sanad/state.db?mode=ro" ".backup '$OUT/operator-copy.db'"

# Validate the copy itself, then prove it has no live journal sibling.
sqlite3 "$OUT/operator-copy.db" "PRAGMA integrity_check;"   # expect: ok
ls "$OUT"/operator-copy.db*                                # only operator-copy.db
```

If the read-only open fails with `unable to open database file`, the Home is not
in a state a read-only reader can use — typically a `-wal` left by a crashed
writer with no `-shm`. Stop there and let the runtime recover the database. Do
not fall back to a read-write open, and do not delete a `-wal` beside the
Primary.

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

All commands run from `agent/`. `--out` must be an absolute path outside this
repository and outside any Sanad Home, with no symlinked directory component (so
not `/tmp` on macOS), and it must not point at the Primary's own directory.

```bash
# 1. Pristine snapshot plus manifest. The path is read from stdin so it never
#    enters shell history.
cd agent
printf '%s\n' '<out-dir>/operator-copy.db' | \
  fvm dart run tool/search_479_bench.dart prepare --out <out-dir>

# 2. Both arms from the same pristine snapshot, verified byte-identical first.
fvm dart run tool/search_479_bench.dart arm --out <out-dir> --arm baseline
fvm dart run tool/search_479_bench.dart arm --out <out-dir> --arm candidate

# 3. Measure. Supply the term file for the required coverage, otherwise the
#    harness samples terms from the snapshot with a fixed stride.
fvm dart run tool/search_479_bench.dart run --out <out-dir> --arm baseline \
  --terms <out-dir>/terms.txt --repeat 10 --warmup 3 \
  --write-inserts 50 --concurrency-reads 500
fvm dart run tool/search_479_bench.dart run --out <out-dir> --arm candidate \
  --terms <out-dir>/terms.txt --repeat 10 --warmup 3 \
  --write-inserts 50 --concurrency-reads 500

# 4. Verdict.
fvm dart run tool/search_479_bench.dart compare --out <out-dir>
```

`compare` writes `<out-dir>/compare.json` and prints the same document. Attach
`compare.json` and `env`-level facts, never the snapshot, the term file, or a
path.

### Term file coverage

The term file is one term per line. Cover, in this order: a common Latin term of
3+ characters, a Latin term of 1–2 characters, an Arabic term of 3+ characters
with diacritics, the same word without diacritics, a two-character Arabic term, a
term that matches a title only, one that matches message text only, one that
matches both, and one that matches nothing. The file's content is read once,
hashed, and never echoed.

### Mid-backfill arm

Gate 8 asks what a partially backfilled database costs. Build and measure it
separately, never over the completed candidate arm:

```bash
fvm dart run tool/search_479_bench.dart arm --out <out-dir> --arm candidate \
  --mid-backfill --chunk 25
fvm dart run tool/search_479_bench.dart run --out <out-dir> --arm candidate
```

`arm` refuses to report `partial` unless the arm really is partly projected: it
applies exactly one chunk, then requires the number of still-unprojected sessions
to be strictly between zero and the session count. A `--chunk` at or above the
session count therefore fails the command instead of silently measuring the pure
fallback. `arm` reports `projection_pending_before`, `projection_pending_after`,
`projection_sessions_total`, and `sessions_rebuilt`; re-run
`arm --arm candidate` without `--mid-backfill` afterwards to restore the
completed arm.

## 4. Acceptance gates

The verdict is machine-readable; do not hand-read the table.

| Gate | Condition | Meaning on failure |
|---|---|---|
| 1 | candidate p95 ≤ 1000 ms at `limit: 20`, page 1 | performance verdict |
| 1b | candidate p99 ≤ 3000 ms | performance verdict |
| 2 | candidate p95 ≥ 10× below baseline p95, same snapshot and run | performance verdict |
| 3 | candidate cold (`cold_ms`) ≤ 3000 ms | performance verdict |
| 4 | hit-identity digest exact between arms, every term | **design failure** |
| 5 | three-page walk digest exact, same page sizes | **design failure** |
| 6 | concurrent short-read p95 ≤ 200 ms while a search runs | off-pump regression |
| 7 | message insert p95 regression ≤ 10 % | review the predecessor repair |
| 8 | the mid-backfill arm satisfies gate 4 (and 5), reports both projected and unprojected sessions, and costs no more than the baseline arm on the same snapshot | the fallback design is wrong, the gate measured the wrong database, or the fallback is doing repeated work |
| 8b | on the mid-backfill arm, the most selective term still answers with the baseline arm's exact hits and order (nothing missing, nothing re-ranked), and the most common term's cost is recorded beside the baseline's same-copy figure; **the existing Client deadline may expire during this one-time preparation, which the owner accepted** | the fallback lost or re-ranked a hit, or a pre-completion figure was reported as steady-state latency |
| 9 | if an index arm is ever enabled and the capability probe lacks it, the run still satisfies gates 1 and 4 | fallback must fail closed |

A parity failure (gate 4 or 5) is never a timing result: it means the projection
and the pinned statement disagree about the same database.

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

### Phase profile (one command, decides the architecture)

```bash
# On the migrated arm; the build is measured on the baseline arm's copy.
fvm dart run tool/search_479_bench.dart profile --out "$OUT" --arm candidate \
  --terms state/terms.txt --repeat 3
```

`profile-candidate.json` carries, per term index, the split between the
projection query, the incomplete-session scan, the message reads, the
decode/classify/match reduction, and the merge — plus `build.wall_ms` (a full
projection build on a copy of the same snapshot) and `search_after_build_ms`
(one search on that built copy). Read it as follows:

- `reduce_ms` dominant → the fallback's own CPU is the cost; fanout is the lever,
  and only with spare cores.
- `message_read_ms` dominant → the cost is bytes, every exact read path pays it,
  and the answer is build-before-need or an explicitly stated floor.
- `build.wall_ms` close to the fallback's total → build-before-need dominates,
  because it pays once and leaves ~50 ms searches behind it.

The profile does not and cannot report whether the page cache was warm: nothing
in this harness drops or controls it. Run it twice and report both if coldness
matters; never label a single run cold.

### Fanout prototype (off-path, exactness over speed)

```bash
fvm dart run tool/search_479_bench.dart fanout --out "$OUT" --arm baseline \
  --workers 1,2,4 --rounds 3 --sample-ps --terms state/fanout-terms.txt
```

Needs a *fully unprojected* copy, which the baseline arm is. Report, per term:
`wall_ms_median` with `wall_ms_min`/`wall_ms_max`, `rss_mb`, `control_read_ms`
(a short indexed read running concurrently), `control_reads`, and
`cpu_percent_median` when `--sample-ps` was passed. `digest_equal` must be true
for every worker count, which is what proves the count changed the duration and
nothing else. `fanout-baseline.json` is aggregate-only.

Order neutrality is built in: a discarded warm pass runs first, then every count
is measured in several rounds with the round order reversed each time. Do not
read a single round, and do not call the median a p95 — the sample count is small
and the cache state is not controlled by this harness.

The term file must hold both scripts, since they exercise different paths through
normalization: Latin needles with mixed case and multi-word phrases, and Arabic
needles including a short one and one with diacritics. A single Latin term
under-reports the reduce phase.

Snapshot rule: this is valid only because the arm copy has no writer. Do not run
it against a live database and do not read a result from one as a fanout number.

### Writer contention matrix (deterministic, synthetic)

```bash
fvm dart run tool/search_479_bench.dart contention --out "$OUT" \
  --workers 1,2,4 --attempts 3 --sessions 24 --messages 6
```

Builds its own replica in the output directory — no user data, no live copy — opens
a second connection as a writer with WAL and autocheckpoint disabled, and places
commits at fixed positions in the shard order. It reports one row per
(worker count × write pattern) with `attempts`, `mismatches_per_shard_read`,
`outcome`, and `digest_matches_control`, plus a summary of cells, merged, blocked,
and total mismatches.

Patterns: `none` (control), `first` (commit after shard 0), `middle`, `every`, and
`last` (after the final shard, i.e. outside the window). Read it as:

- every single-worker cell merges on attempt 1 with zero mismatches — the 1–2 core
  path never needs the witness;
- with two or more shards, `none` and `last` merge, while `first`, `middle`, and
  `every` block at the attempt cap with a non-zero mismatch count;
- blocked is the designed failure: no merged page, never a mixed one.

The matrix measures detection and the blocked rate under a schedule, not a
live-writer clean-window rate. It is deterministic by construction, so it is
evidence about behaviour, never about timing.

### Steady-state gates (exact, unchanged)

A run is acceptable only when all of these hold on the same copy:

- `hit_digest_equal` and `page_digest_equal` — identical hits and identical page
  sequence against the pinned statement, including cursors;
- partial parity: the mid-backfill arm (`arm --mid-backfill --chunk 25`) answers
  identically to a fully projected arm for the same terms, so the fallback and the
  projection cannot disagree;
- steady state: the candidate arm's p95 is inside the documented target, with the
  baseline arm run on the same copy in the same session;
- write overhead: the insert-latency gate (`g7`) unchanged;
- `prewarm`: report `transaction_ms_max` — the concurrent-responsiveness number —
  not just the total.

Per-term proof recipe (aggregate-only artifacts, no content):

```bash
fvm dart run tool/search_479_bench.dart prepare --out "$OUT" < state/db-path.txt
fvm dart run tool/search_479_bench.dart arm --out "$OUT" --arm baseline
fvm dart run tool/search_479_bench.dart arm --out "$OUT" --arm candidate
fvm dart run tool/search_479_bench.dart run --out "$OUT" --arm baseline  --terms state/terms.txt --repeat 10
fvm dart run tool/search_479_bench.dart run --out "$OUT" --arm candidate --terms state/terms.txt --repeat 10
fvm dart run tool/search_479_bench.dart prewarm --out "$OUT" --arm baseline
fvm dart run tool/search_479_bench.dart compare --out "$OUT"
```

The term file must mix scripts and shapes: Latin lower and upper case, a multi-word
phrase, a one- and a two-character term, and Arabic with and without diacritics.

Evidence limits: single-run records are **not** percentiles, the harness does not
control the page cache, and its copies have no concurrent writer. A figure from it
may size a build or a merge; it may not be quoted as a first-run latency curve.

### First-run recipe (adds one arm and one run, nothing new to attach)

```bash
# 1. Mixed database: one chunk only. `--chunk` must stay below the session count.
fvm dart run tool/search_479_bench.dart arm --out "$OUT" --arm candidate \
  --mid-backfill --chunk 25

# 2. The same term file the timing pass used, so selectivity is comparable.
fvm dart run tool/search_479_bench.dart run --out "$OUT" --arm candidate \
  --terms "$OUT/terms.txt" --repeat 10 --warmup 3

# 3. Restore the completed arm before any further timing comparison.
fvm dart run tool/search_479_bench.dart arm --out "$OUT" --arm candidate
```

Report `arms/candidate.json` (`projection_pending_after` strictly between 0 and
total), `wall_ms.p95`, and the `hits` of the best and worst query. Never attach
`metrics-candidate.json` if the term file is not yours to disclose; the summary
line and `compare.json` are enough.

Gate 8 is deliberately not a p95 gate. While most sessions are unprojected the
read path must still run the pinned scan for each of them, so a partly projected
database costs about the baseline and cannot meet gate 1 by construction; the
honest question there is whether the fallback costs *more* than the baseline on
the same snapshot. Report the mid-backfill number as "fallback cost", never as
the product's steady-state latency.

## 5. Hygiene

- The harness writes only inside `--out`, and every working copy is created there
  as a `VACUUM INTO` of its source rather than a byte copy, so a migrated arm's
  WAL is never silently dropped. Delete `<out>/arms/` after the run.
- Run each command in a **separate process**. Page-cache warmth across a single
  process is not a measurement.
- Re-run `prepare` only from a fresh operator copy. A second `prepare` into the
  same out-dir refuses to overwrite the snapshot.
- Do not measure on a machine that is running the Sanad runtime, a build, or a
  test suite: the numbers are then not comparable.

## 6. Deterministic correctness lives elsewhere

Timings are never taken from unit fixtures. The projection's semantics,
parity with the pinned statement, write shape, delete/rewrite maintenance, title
surfaces, snippets, privacy, and backfill resumability are proved by
`agent/test/evolution/session_search_projection_test.dart`, and the off-pump
queue contract by
`agent/test/interfaces/platforms/sanad_gateway/session_search_off_pump_test.dart`.
