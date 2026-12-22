---
title: "619b1r: Crash sweep of stale compaction snapshots and controlled-drain accounting"
status: "done"
current_gate: "G3"
remaining_estimate: "0%"
priority: "high"
parent_plan: docs/plans/619-context-compaction-first-class-operation.md
depends_on: "619b1s (its restart evidence runs with the Send now changes)"
base_branch: plan/619-compaction-first-class-operation
merge_into: plan/619-compaction-first-class-operation
size: M
weight: 3
estimate_time: "2h"
estimate_lines: 360
estimate_rationale: "M by breadth but weight 3 because it is one startup owner and one drain decision. Lines cover about 90 production lines (snapshot repair predicate, drain accounting) and about 270 test lines (the crash matrix with and without queued work, Stop-all)."
---

# 619b1r — Crash Sweep and Controlled Drain

## Goal

Repair, at startup, a persisted `running`/`stopping` compaction snapshot that has
no durable active owner, even when queued rows exist, and make controlled drain
and Stop-all account for manual reservations. Normal queue and turn restoration
is retained.

## Locked decisions and scope

- The orphan `started → failed/interrupted` reconcile already exists; this task
  covers the snapshot that outlived its owner, including an owner that died
  before claim and a session with no work items.
- Repair stale `running`/`stopping` snapshots with **no durable active owner**,
  even if queued rows exist. Do not repair a snapshot that still has a durable
  owner; retain normal queue/turn restoration.
- Do not replay a standalone compaction, convert a committed cancellation into
  interruption, or roll back a completed boundary. Automatic work reuses
  ordinary parent-turn recovery.
- Controlled drain rejects new admissions and settles or stops a manual owner
  through the existing drain/Stop policy. Stop-all includes reservations.
- A Stop not durably committed before the crash is not a confirmed cancellation.
- Reuse restart reconciliation for pending rows: an unpromoted manual pending
  row recovers as a draft, never injected into a new generation; a committed
  promoted batch restores as ordinary queued work once; no orphan active tile.
- No wire, Client or schema change. The only admission change is that a
  controlled restart drain answers a new compaction with the existing
  `session_busy`.

## Reference map at head (repository-relative)

- `agent/lib/interfaces/runtime/session_recovery_restorer.dart:65-102,574-611`
  — startup reconcile, then `findSessionIdsWithRestorableWorkItems`, then queue
  restore.
- `agent/lib/evolution/db/compaction_boundary_repository.dart:693-710` —
  `recoverInterruptedStartedOperations`.
- `agent/lib/interfaces/runtime/session_restart_checkpoint_manager.dart:89-117`
  — controlled restart drain.
- `agent/lib/interfaces/runtime/session_run_orchestrator.dart:588-612` —
  Stop-all.
- `agent/lib/evolution/db/runtime/session_execution_state_coordinator.dart:927-968`
  and `session_execution_snapshot_repository.dart:45-119` — recompute and
  snapshot fields.

## Gates

Each gate is one commit. Write the named tests first and confirm they fail for
the expected reason before implementing.

### G1 — Startup repair of stale snapshots

- [x] **Red:** extend
      `agent/test/evolution/compaction_restart_persistence_test.dart` and
      `agent/test/evolution/pending_input_repository_test.dart` with crash
      points before claim, after claim, and after terminal commit but before
      publication, each with and without queued work, plus one session with a
      non-idle snapshot and no work item, and the pending-row cases before and
      after the promotion commit (unpromoted → draft, never injected; committed
      batch → ordinary queued work once; no orphan active tile). A snapshot with
      no durable active owner is repaired before history/queue restore even
      when queued rows exist; a snapshot with a durable owner is untouched; a
      committed cancellation stays cancelled and a completed boundary stays
      completed. They fail because startup iterates only restorable work items.
- [x] **Implement:** after the orphan reconcile and before history/queue
      restore, list non-idle snapshots, repair those with no durable active
      owner, and recompute through the existing transaction path.
- [x] **Green:** both files pass, plus
      `agent/test/interfaces/runtime/session_recovery_send_router_test.dart`.
- [x] **Commit:** `fix(619b1r): repair snapshot-only compaction at startup`.

### G2 — Controlled drain and Stop-all accounting

- [x] **Red:** extend
      `agent/test/interfaces/runtime/session_restart_checkpoint_test.dart`: a
      controlled drain rejects a new `/compact`, settles or stops an existing
      manual owner through the existing policy, and Stop-all includes the
      reservation without clearing a newer owner. It fails because the
      reservation is invisible to both.
- [x] **Implement:** include manual reservations in the controlled-drain and
      Stop-all decisions using the existing chain; no new drain.
- [x] **Green:** the file passes, plus
      `agent/test/interfaces/runtime/daemon_restart_coordinator_test.dart`.
- [x] **Commit:** `fix(619b1r): account for manual owners in controlled drain`.

### G3 — Documentation, verification, archive

- [x] Update `docs/technical/context_compaction.md` for the startup repair
      predicate and the drain rule.
- [x] `fvm dart analyze` in `agent/` passes (bounded output, exit status kept);
      run every focused file above through `sanad-dev test -- <file>...`.
- [x] Archive this file: `git mv docs/plans/tasks/619b1r-...md
      docs/plans/tasks/done/619b1r-...md` and add its entry to `docs/llms.txt`.
- [x] **Commit:** `docs(619b1r): record startup repair and archive the task`.

## Acceptance criteria

- [x] After every crash point, the snapshot agrees with the durable row and no
      standalone compaction is replayed.
- [x] A queued session with a stale compaction snapshot is repaired without
      losing its queue or its turn restoration.
- [x] A committed cancellation is never reported as interrupted; a completed
      boundary is never rolled back.
- [x] Controlled drain and Stop-all both settle a live manual reservation.

## Definition of Done

- [x] Analyzer and the focused tests named above pass; the owning guard suite
      passes.
- [x] Owning documentation updated; no `AGENTS.md` change unless a durable law
      changed.
- [x] Size ratchet passes; no unrelated change.
- [x] Committed on the task branch with the latest plan branch merged in; no
      runtime restarted or switched (live acceptance is 619d).
- [x] This file moved to `docs/plans/tasks/done/` and indexed in `docs/llms.txt`.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | 411a17e1-393e-4c59-b1fa-88575db044ed/subq-savant-1.4-free (terminal) | 23.5 | 13.0 | seat wait | route terminal-only |
| reviewer r1 [review-223-crash-sweep] | 6982859f-48cb-4025-9821-1326b7d332bf/deepseek-v4.1-flash (terminal) | 10.5 | 0.0 | - | route terminal-only |

Estimate vs actual: time 120m vs 47.5m wall; lines 360 vs 803; weight 3 vs -; review rounds 1
