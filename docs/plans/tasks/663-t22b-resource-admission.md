---
title: "Subplan 142 T22b — Resource Admission: Capacity, Cost Model, Ledger and Group Lifecycle"
description: "Subplan for the second split of T22: three separately estimated slices (capacity and cost model, admission ledger, verified group lifecycle), each weight below 8 per D44."
status: subplan
current_gate: "slices open"
remaining_estimate: "three slices; T22c starts after all three land"
base_branch: plan/142-agentic-workflow
merge_into: plan/142-agentic-workflow
---

# Subplan 142 T22b — Resource Admission: Capacity, Cost Model, Ledger and Group Lifecycle

## Goal

Both local test entry points admit work from what is free right now instead of a fixed
number. One owner-only ledger, shared by the queue and the shared runner for one OS user,
holds durable reservations; capacity and per-invocation costs decide how many fit; a verified
process group owns each reservation's lifetime.

This is a **subplan**, not an executable task: D44 requires a weight of 8 or more to split,
and the combined work stays weight 8. It is delivered as three separately estimated slices,
each with its own task file, gates, evidence and delivery:

| Slice | File | T22 critique gate | Weight |
| --- | --- | --- | --- |
| T22b1 Capacity and cost model | `docs/plans/tasks/done/142-t22b1-capacity-cost-model.md` | gate 3 | 5 |
| T22b2 Admission ledger | `docs/plans/tasks/done/142-t22b2-admission-ledger.md` | gate 4 | 5 |
| T22b3 Group lifecycle | `docs/plans/tasks/665-t22b3-group-lifecycle.md` | gate 5 | 5 |

The eight T22 critique gates stay mapped 2/3/3: T22a (`docs/plans/tasks/done/142-t22a-parallel-shards.md`)
owns gates 1–2, the three slices above own gates 3–5, and T22c
(`docs/plans/tasks/666-t22c-integration-evidence.md`) owns gates 6–8. Slices land in order
b1 → b2 → b3; T22c starts when all three are done.

## Locked Decisions and Scope

Split of T22, applying the T22 critique. No one-day baseline wait. Admission is only as good
as its evidence, so the model is conservative, testable and fail-closed. These decisions are
shared by the three slices; each slice file restates the ones it executes.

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

## Slices

- [x] `142-t22b1-capacity-cost-model.md` — pure injectable admission decision, capacity probe
  correction, cost table and tester-concurrency charge.
- [x] `142-t22b2-admission-ledger.md` — owner-only ledger, stable lock, atomic durable writes,
  reservations, bounded backoff and queue progress.
- [x] `665-t22b3-group-lifecycle.md` — verified dedicated PGID and start permit,
  normal release after tree completion, fail-closed stale reclaim.

## Definition of Done

- [ ] All three slices are delivered with their own analyzer, focused tests and documentation.
- [ ] The 2/3/3 critique-gate mapping is intact and each slice's weight is below 8.
- [ ] This subplan is not executable on its own; no code is delivered from this file.
