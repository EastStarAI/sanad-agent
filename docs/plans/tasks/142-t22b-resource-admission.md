---
title: "Task 142 T22b — Resource Admission: Capacity, Cost Model, Ledger and Group Lifecycle"
description: "Replace the fixed test limit with a pre-start capacity and cost model, one machine-wide durable admission ledger shared by the queue and runner, and a verified process-group lifetime for every reservation (second split of T22)."
status: active
base_branch: plan/142-agentic-workflow
merge_into: plan/142-agentic-workflow
size_class: L
weight: 8
estimate_time: "3–4 h hands-on"
estimate_rationale: "Three 15–30 min gates of concurrency-critical work. Size L: it adds the capacity/cost model, a cross-process ledger transaction and a real process-group lifecycle across two entry points. Weight 8: wrong reclaim or a leaked charge can silently over-admit the machine or starve the queue; OS group identity and probe errors are the highest-risk area in T22. It is already the split of that risky middle; if a gate outruns its box, split again along its gates instead of weakening them."
estimate_lines: 700
---

# Task 142 T22b — Resource Admission: Capacity, Cost Model, Ledger and Group Lifecycle

## Goal

Both local test entry points admit work from what is free right now instead of a fixed
number. One owner-only ledger, shared by the queue and the shared runner for one OS user,
holds durable reservations; capacity and per-invocation costs decide how many fit; a verified
process group owns each reservation's lifetime. This task lands the decision, the ledger
transaction and the group lifecycle, with no queue or runner integration yet.

## Locked Decisions and Scope

Split of T22, applying the T22 critique. No one-day baseline wait. Admission is only as good
as its evidence, so the model is conservative, testable and fail-closed.

- **Capacity and costs.** Use a pre-start load/headroom snapshot and a testable cost table, not
  a minimum of one. Under the admission lock, calculate
  `cpu = max(0, cores − ceil(load1m) − reservedCores)` and
  `mem = max(0, availableBytes − max(2 GiB, ceil(0.20 × totalBytes)) − reservedBytes)`.
  Fit the **sum** of the proposed concurrent invocations' costs into both budgets; for one
  kind use `min(cpu ~/ perRunCores, mem ~/ perRunBytes, applicableCeiling)`. Keep 2.0 GiB
  client and 1.5 GiB Agent as provisional lower-bound estimates to calibrate at the chosen
  tester concurrency, not guaranteed peaks. Validate whole-tree peak through setup, tests,
  retry and Chrome/native phases, or serialize and charge those phases explicitly. Choose a
  measured tester setting (client 2 for the first experiment) and charge it before admission.
  For runner pass-through, honor argv but budget the actual effective concurrency (including
  defaults and overrides); unsupported or unbounded cost cannot silently take the cheap tier.
  Treat missing/invalid probes and insufficient headroom as zero admission with a clear wait
  reason and bounded retry/reporting. The stored runner limit caps runner workloads, not
  queue shards, and cannot override resource or path safety.
- **Conservative accounting.** The initial model deliberately charges the full outstanding
  reservation even when the OS may already reflect some of its usage; conservative underfill
  is acceptable and must be logged, never "corrected" by adding reservation estimates back to
  observed headroom. Use a conservative macOS headroom estimate (validated free + inactive
  without separately adding possibly overlapping purgeable pages; pressure may veto launch);
  keep Linux `MemAvailable`. A waiting request may sample again before launch; after grant,
  fan-out is frozen until completion. Never use a later sample to resize a run, and never add
  new lanes to its active grant from its own load. Partition one job budget among lane groups;
  preserve agent/native-stt ordering and the isolated serial pass. Shard count is bounded by
  eligible files and available budget, not a fixed machine count; empty partitions never
  invoke the test binary.
- **Do not trust the old probe defaults.** The current capacity reader defaults unknowns to
  zero, guesses page size, and sums speculative and purgeable as well as inactive; those
  defaults are not valid samples. Load average is lagging demand, not an exact core meter.
  With 16 GiB and ~4 GiB used, the reserve leaves ~8.8 GiB before ledger charges: four 2 GiB
  slots at best, not ten. If calibration pushes costs higher, report the miss rather than
  bypass the reserve.
- **One ledger, one user, one transaction.** Use one owner-only `~/.sanad/dev/test-admission/`
  ledger resolved from the real user home, shared across both entry points and all worktrees
  for that OS user; other users and direct or older tools are foreign load. Use a stable lock
  file plus atomic ledger writes (and an in-process mutex if callers can overlap). Serialize
  reclaim, final sampling, fit and durable reservation as one transaction; never wait for a
  child while holding the lock. Use bounded backoff and prevent a stream of small runner
  grants from starving the next queue job (a common pending order is sufficient; the head may
  accept a smaller safe grant).
- **Verified group lifetime.** Publish a verified, dedicated test PGID before any test can
  start: the supervised group waits for a start permit until the reservation is durable. It
  must contain setup, children and retries; preserve runner marked-descendant protection, and
  do not regard group absence as safe if children can escape it. Never use the interactive
  shell's PGID or the persistent queue worker's PGID as a job PGID. Heartbeat is diagnostic,
  never proof. For stale reclaim only a confirmed `ESRCH` for the recorded group (and no
  evidence of escaped work) frees it; live, reused/ambiguous identity, `EPERM`, timeout or any
  other probe failure keeps it. Reclaim never signals a group. Normal release waits for
  verified completion of the owned test tree; a crash does not release on lock close or parent
  exit.
- **Off switch.** Keep `--queue off` only as a bypass of runner-specific waiting/cap policy, not
  as an untracked start; specify its behavior on denial and document the T12 change.
- **Cutover.** Coordinate settings mutations with the new ledger and document cutover only
  after old holders/workers drain.
- Reuse `TestQueueOsLock`; POSIX only; no new dependencies. Test the real lock/probe behavior
  in throwaway roots and groups, never the owner's live ledger.
- Out of scope: queue and runner wiring (T22c), production parallelism, matched-Mac lane
  evidence (T22c), CI workflows, Windows, Flutter upgrades, Rosetta.

## Gates

### G1 — Capacity and cost model (15–30 min)
- [ ] Replace the threshold logic with the locked formula as a pure, injectable decision that
  takes capacity readings, the cost table and outstanding reservations, and returns runs,
  tester concurrency and a wait reason.
- [ ] Tests with injected readings: idle 10 cores/16 GiB with 12 GiB available and an empty
  ledger → four at nominal 2 GiB; load-bound fixture with six occupied cores and ample memory
  → four nominal one-core slots; 4 GiB after reserve → two nominal 2 GiB slots with
  sufficient CPU; below reserve, malformed or unknown readings → zero admission. Include
  mixed costs, the tested tester-concurrency cost, and a capacity change while waiting
  versus an immutable grant after start.
- [ ] Log conservative underfill and never add reservation estimates back to observed
  headroom.

### G2 — Ledger transaction (15–30 min)
- [ ] Implement the owner-only ledger: stable lock file, atomic durable writes, reservation
  fields (run id, process-group id, kind, memory/cores, heartbeat), bounded backoff, a common
  pending order, and an in-process mutex where callers can overlap.
- [ ] Tests with concurrent distinct processes (and same-process callers if applicable): the
  combined memory/core total or a same-build-path reservation can never be exceeded; a third
  runner and a queue contender both fit or wait; hold/release works; the queue makes bounded
  progress against a stream of small runner grants; writer interruption leaves atomic state.

### G3 — Group lifecycle (15–30 min)
- [ ] Publish the dedicated test PGID and start permit before any child starts; normal release
  waits for verified completion of the owned tree; a crash never releases on lock close or
  parent exit.
- [ ] Real subprocess fixture tests in throwaway roots/groups: no pre-commit child start;
  holder/worker death with a surviving child keeps the charge; group absence then permits
  reclaim. Inject probe errors and ambiguous group identity; neither frees it. No kill or
  purge of unrelated processes.

### G4 — Verification and delivery (15–30 min)
- [ ] Bounded analyzer, focused `scripts/sanad_dev` tests through `sanad-dev test`,
  `git diff --check`.
- [ ] Update `scripts/sanad_dev/AGENTS.md` §12 and `docs/qa_maintenance/local_test_queue_qa.md`
  for the ledger, the capacity model and the T12 cutover.
- [ ] Merge the latest `plan/142-agentic-workflow`, rerun checks, move only this task file to
  `docs/plans/tasks/done/`, update `docs/llms.txt`, push the branch to the allowed remote.

## Acceptance Criteria

- [ ] Given an idle 10-core/16 GiB machine with 12 GiB available and no reservations, when a
  client workload is admitted, then four 2 GiB slots are granted; given four GiB after reserve,
  then two; below reserve or with malformed readings, then zero with a wait reason.
- [ ] Given capacity changes while a request waits, then the next sample may change the
  decision; given a grant, then a later sample never resizes it.
- [ ] Given concurrent queue and runner contenders, then the sum of granted costs never
  exceeds the memory or core budget and a queue job is not starved by small runner grants.
- [ ] Given a killed holder with a surviving child, then the reservation stays charged; given
  a confirmed absent group and no escaped work, then it is reclaimed without signaling it;
  given `EPERM`, timeout or ambiguous identity, then it stays charged.
- [ ] Automated tests use injected readings and throwaway roots/groups, never the live ledger.

## Definition of Done

- [ ] Focused tests through `sanad-dev test`; analyzer clean; `git diff --check` clean.
- [ ] No live ledger or foreign process touched; no queue/runner integration started.
- [ ] Docs updated and the task file moved to `docs/plans/tasks/done/` with `docs/llms.txt`.

## Follow-ups

- T22c: queue and runner integration, matched-Mac evidence, full-lane documentation.
- Further splitting inside a gate if the timebox does not fit, rather than weakening it.
