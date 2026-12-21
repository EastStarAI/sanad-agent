---
title: "Task 142 T22b1 — Capacity and Cost Model"
description: "Replace the fixed test limit with the locked pre-start capacity and cost decision as a pure injectable unit, with corrected probes and a charged tester concurrency (T22b subplan slice 1, T22 critique gate 3)."
status: done
current_gate: "done"
remaining_estimate: "none"
base_branch: plan/142-agentic-workflow
merge_into: plan/142-agentic-workflow
size_class: M
weight: 5
estimate_time: "1–1.5 h hands-on"
estimate_rationale: "Two 15–30 min gates of concurrency-critical decision code plus delivery. Size M: one pure decision unit, the capacity probe correction and their tests. Weight 5: an off-by-reserve error over-admits the machine or starves the queue, but the ledger transaction and OS group lifetime stay in the sibling slices."
estimate_lines: 220
---

# Task 142 T22b1 — Capacity and Cost Model

## Goal

Admission is a pure, testable decision over a capacity reading, a cost table and the
outstanding reservations: it returns how many runs fit, the tester concurrency to charge, and
a wait reason when nothing fits. This slice lands that decision and the corrected capacity
probes; it does not write the ledger or supervise process groups.

## Locked Decisions and Scope

First slice of the T22b subplan (`docs/plans/tasks/142-t22b-resource-admission.md`), owning
T22 critique gate 3. The subplan carries the shared decisions; this slice executes the
capacity and cost ones.

- **Formula.** Under the admission lock:
  `cpu = max(0, cores − ceil(load1m) − reservedCores)` and
  `mem = max(0, availableBytes − max(2 GiB, ceil(0.20 × totalBytes)) − reservedBytes)`.
  Fit the **sum** of the proposed invocations' costs into both budgets; for one kind use
  `min(cpu ~/ perRunCores, mem ~/ perRunBytes, applicableCeiling)`. No minimum of one.
- **Costs are provisional lower bounds.** Keep 2.0 GiB client and 1.5 GiB Agent until
  calibration at the chosen tester concurrency; charge the measured tester setting (client 2
  for the first experiment) before admission. Unsupported or unbounded cost never takes the
  cheap tier.
- **Conservative accounting.** Charge the full outstanding reservation even if the OS already
  reflects some usage; log the underfill and never add reservation estimates back to observed
  headroom. A waiting request may sample again; a grant is immutable. The stored runner limit
  caps runner workloads, not queue shards.
- **Honest probes.** The current reader defaults unknowns to zero, guesses page size and sums
  speculative/purgeable with inactive. Use a conservative macOS estimate (validated free +
  inactive, pressure may veto) and Linux `MemAvailable`; missing, malformed or insufficient
  readings mean zero admission with a clear wait reason and bounded retry.
- Out of scope: the ledger transaction (T22b2), the group lifecycle (T22b3), queue/runner
  wiring (T22c), production parallelism, CI workflows, Windows, new dependencies.

## Gates

### G1 — Decision and probes
- [x] Replace the threshold logic with the locked formula as a pure, injectable decision that
  takes capacity readings, the cost table and outstanding reservations, and returns runs,
  tester concurrency and a wait reason.
  - R2 (review suggestion 2): reopened; denials now report the measured CPU/memory budgets and reserve instead of zeros.
- [x] Correct the capacity probes: no unknown-to-zero default, no guessed page size, and the
  documented macOS/Linux headroom sources.
  - R2 (review blocker): reopened; `parseLoadAverage` accepts the braced macOS `vm.loadavg` shape (`{ 3.97 4.20 3.44 }`) and a malformed braced value stays unknown, covered by a test on the real shape.
  - R2 (review warning 3): a failed or malformed macOS memory-pressure probe records `memory-pressure-unavailable` instead of failing open; Unix platforms without a probe keep the normal default.
- [x] Log conservative underfill; never add reservation estimates back to observed headroom.
  - R2 (review suggestion 1): reopened; the decision exposes granted cores/bytes and the underfill remainder, and logs both.

### G2 — Tests
- [x] Injected readings: idle 10 cores/16 GiB with 12 GiB available and an empty ledger →
  four at nominal 2 GiB; load-bound fixture with six occupied cores and ample memory → four
  nominal one-core slots; 4 GiB after reserve → two nominal 2 GiB slots with sufficient CPU;
  below reserve, malformed or unknown readings → zero admission with a reason.
- [x] Mixed costs, the tested tester-concurrency cost, and a capacity change while waiting
  versus an immutable grant after start.
  - R2 (review warning 2): reopened; one run is charged at the full measured tester concurrency (cores and memory multiplied) and is never silently downgraded to fit; a zero or negative proposal concurrency is unsupported cost, and the 4-core fixture now expects a client denial until T22c waiting exists.

### G3 — Verification and delivery
- [x] Bounded analyzer, focused `scripts/sanad_dev` tests through `sanad-dev test`,
  `git diff --check`.
  - R2 (review): reopened; `fvm dart analyze` clean, 63 focused tests passed through `sanad-dev test`, `git diff --check` clean, and a live macOS probe parsed load 2.22, free+inactive headroom and pressure level 2, denying with a clear reason.
- [x] Update `scripts/sanad_dev/AGENTS.md` §12 and `docs/qa_maintenance/local_test_queue_qa.md`
  where the durable behavior or evidence changes.
- [x] Merge the latest `plan/142-agentic-workflow`, rerun checks, move this task file to
  `docs/plans/tasks/done/`, update `docs/llms.txt`, push the branch to the allowed remote.

## Acceptance Criteria

- [x] Given an idle 10-core/16 GiB machine with 12 GiB available and no reservations, when a
  client workload is admitted, then four 2 GiB slots are granted; given four GiB after
  reserve, then two; below reserve or with malformed readings, then zero with a wait reason.
- [x] Given capacity changes while a request waits, then the next sample may change the
  decision; given a grant, then a later sample never resizes it.
- [x] Automated tests use injected readings, never the live machine state.

## Definition of Done

- [x] Focused tests through `sanad-dev test`; analyzer clean; `git diff --check` clean.
- [x] No ledger, process-group supervision or queue/runner integration started.
- [x] Docs updated and the task file moved to `docs/plans/tasks/done/` with `docs/llms.txt`.

## Follow-ups

- T22b2 consumes the decision under the ledger transaction; T22b3 publishes the verified
  process group.
