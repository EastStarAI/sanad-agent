---
title: "Task 142 T22c — Integration and Evidence: Queue, Runner and a Matched Mac Comparison"
description: "Wire the shared admission ledger and the parallel file-shard executor into the queue and the shared runner, then prove the client lane with matched sequential and admitted runs on the 10-core/16 GiB M4: target ~300 s, pass bar ≤330 s when four shards are safely granted (third split of T22)."
status: active
base_branch: plan/142-agentic-workflow
merge_into: plan/142-agentic-workflow
size_class: L
weight: 5
estimate_time: "3–4 h hands-on plus evidence runs"
estimate_rationale: "Three 15–30 min gates, two of them integration across two entry points, plus the matched evidence runs (each client lane run is minutes). Size L: it touches the queue worker/runner paths and the shared holder. Weight 5: the admission, ledger and executor are already proven in T22a and the T22b slices; this task is wiring and measurement, though the full-lane comparison can still surface an integration gap."
estimate_lines: 550
---

# Task 142 T22c — Integration and Evidence: Queue, Runner and a Matched Mac Comparison

## Goal

The admission decision and ledger from the T22b slices and the executor from T22a become the
real behavior of both local test entry points. The queue reserves before resource-heavy work
and runs parallel file shards only behind proven isolation; the shared runner admits through
the same ledger. A matched sequential-versus-admitted comparison on the 10-core/16 GiB M4
shows the client lane at a ~300 s target and passes at ≤330 s when four shards are safely
granted.

## Locked Decisions and Scope

Split of T22, applying the T22 critique. No one-day baseline wait.

- **Path safety is separate from resource safety.** Serialize admitted Flutter invocations
  that share a canonical writable package/build root (including aliases), or isolate them
  without losing dirty caller inputs. Do not shard arbitrary runner argv. Admission does not
  protect an unmanaged `flutter run` sharing that path; do not benchmark or parallelize tests
  in a live runtime's checkout.
- **Queue integration.** Reserve before resource-heavy work, pass one budget to the executor,
  and enable parallelism only with isolation. Verify mixed lane budgeting, failure and
  cancellation drain, the disk guard including scratch volume, and unchanged promotion.
- **Runner integration.** Keep the holder-owned slot lifetime while adding the ledger
  reservation at admission and release after the verified tree-gone probe. `--limit` becomes
  the cap. Preserve argv and the result/log contract. Document the `--queue off` bypass
  behavior on denial.
- **Evidence is matched.** On the 10-core/16 GiB M4, in disposable scratch, compare matched
  sequential and admitted runs at the same SHA, test inventory and cache condition. Record
  capacity, ledger debits, granted fan-out, queue wait separately, setup/copy, retries,
  per-shard time and whole-tree peak/pressure. The full client lane clock includes
  dependencies, localization, isolated files and Chrome, not only the slowest shard. Require
  full coverage, complete reports, no build race and no pressure-induced thrash.
- **Pass bar.** Use ~300 s as the target and ≤330 s as the proposed pass bar when four shards
  are safely granted; 360 s is diagnostic only. There is no "≤200 s at 8" claim and no
  "at least 3 shards" claim: eight is incompatible with the current reserve/cost, and three is
  not the four-shard experiment. ≤90 s for the Agent lane is a provisional four-shard target,
  not proven; compare both lanes to matched baselines rather than treating historical
  687/207 s as hard limits under arbitrary load.
- **Contention evidence.** Use bounded synthetic foreign load plus queue/runner overlap, and
  prove safe denial and re-admission under low memory with injected readings, not live memory
  exhaustion. Record the actual load, not "one busy process" as proof of six occupied cores.
- **Docs.** Update `scripts/sanad_dev/AGENTS.md` §12 and
  `docs/qa_maintenance/local_test_queue_qa.md`.
- Out of scope: CI workflows, Windows, reducing test work, Flutter upgrades, Rosetta,
  cross-job cache retention, test packing, timing-weighted shard balancing (follow-ups only).

## Gates

### G0 — Queue admission under memory pressure (added by the coordinator)

Defect (2026-12-22): test-queue job 38 failed the whole job at admission
(`Test admission denied: capacity-unavailable: memory-pressure-2`) after about
three waits while agents were running. Pressure is transient: a queue job must
keep waiting with a clear periodic notice (bounded by a documented maximum) or
requeue itself, and never fail for transient pressure.

- [x] Reproducing test first: a transient-pressure sample sequence must end in the lane running (not `capacity-denied`), and a permanent-pressure sequence must end `blocked` after the documented maximum with periodic notices.
- [x] Implement the bounded wait with periodic notice; expose the maximum and the notice interval as named constants; keep the test seams injectable (sleep/now) so no test sleeps through production backoff.
- [x] Map the exhausted wait to a non-failing job outcome (`blocked`/`capacity-unavailable`, like `low-disk`) instead of `failed`.

### G1 — Queue integration (15–30 min)
- [x] Reserve from the ledger before resource-heavy work and pass one budget to the shard executor; enable parallel file shards only with the T22a isolation; keep the isolated serial pass and the agent/native-stt ordering.
- [x] Verify mixed lane budgeting, failure and cancellation drain, the disk guard, and unchanged promotion; record agent timing measured here or in the evidence gate, never inferred from one shard.

### G2 — Runner integration (15–30 min)
- [x] Add the ledger reservation at runner admission with the holder-owned slot lifetime and release after the verified tree-gone probe; `--limit` is the cap; same canonical Flutter path cannot overlap while disjoint paths can.
- [x] Tests: limit 3 with a resource budget for one → one runs and peers wait; budget for four with limit 2 → two; queue and runner see each other both ways; CLI death does not release; the off switch and settings interlock are tested; argv and the result/log contract are preserved.

### G3 — Comparable Mac evidence and docs (15–30 min plus runs)
- [-] In disposable scratch on the 10-core/16 GiB M4, run matched sequential and admitted client lanes at the same SHA, inventory and cache condition; record capacity, ledger debits, fan-out, queue wait, setup/copy, retries, per-shard time, whole-tree peak/pressure, and both lane durations.
- [x] Run the bounded synthetic-foreign-load plus queue/runner overlap comparison and the injected low-memory denial/re-admission proof; record the actual load.
- [-] Update `scripts/sanad_dev/AGENTS.md` §12 and `docs/qa_maintenance/local_test_queue_qa.md` with the evidence and the final numbers.

### G4 — Verification and delivery (15–30 min)
- [-] Bounded analyzer, focused tests through `sanad-dev test`, `git diff --check`.
- [-] Merge the latest `plan/142-agentic-workflow`, rerun checks, move only this task file to `docs/plans/tasks/done/`, update `docs/llms.txt`, push the branch to the allowed remote.

## Acceptance Criteria

- [-] Given four shards are safely granted on the M4, when the full client lane runs, then it finishes at the ~300 s target and passes at ≤330 s with full coverage, complete reports, no build race and no pressure-induced thrash; 360 s is diagnostic only.
- [-] Given a loaded or memory-constrained machine, when admission runs, then it grants fewer runs and the lane remains correct rather than faster at the cost of build corruption.
- [-] Given queue and runner contenders, then both admit from the same ledger and neither exceeds the combined budget; a queue job does not starve behind small runner grants.
- [-] Given `--limit 3` with budget for one, then one runner workload runs and peers wait; given budget for four with limit 2, then two run.
- [-] Given the admitted lane, then its results still refer to original relative test files and the candidate SHA, and promotion semantics are unchanged.
- [-] Given the evidence, then matched sequential and admitted runs at the same SHA/inventory/cache condition are recorded with capacity, fan-out, queue wait, setup/copy, per-shard time and whole-tree peak.

## Definition of Done

- [-] Focused tests through `sanad-dev test`; analyzer clean; `git diff --check` clean.
- [-] Evidence recorded in the QA doc, contracts updated, no live runtime restarted or foreign process signaled.
- [-] Task file moved to `docs/plans/tasks/done/` and `docs/llms.txt` updated.

## Follow-ups

- Cross-job cache retention in the queue candidate, test packing, and timing-weighted shard balancing if measured stragglers justify them.

> Archived before the closed-gates guard. Items marked `[-]` were not ticked when this file was
> archived; the mark records that, not that they were done.
