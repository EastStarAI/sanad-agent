---
title: "Task 142 T22b3 — Group Lifecycle"
description: "A verified dedicated test process group owns each reservation's lifetime: start permit after the durable reservation, normal release only after the owned tree completes, fail-closed stale reclaim (T22b subplan slice 3, T22 critique gate 5)."
status: done
current_gate: "done"
remaining_estimate: "none"
base_branch: plan/142-agentic-workflow
merge_into: plan/142-agentic-workflow
size_class: M
weight: 5
estimate_time: "1–1.5 h hands-on"
estimate_rationale: "Two 15–30 min gates of real process and signal behavior plus delivery. Size M: one supervisor lifecycle and its subprocess fixtures. Weight 5: a wrong stale reclaim can double a suite or leak a charge forever, the highest-risk area of T22, but the ledger and capacity math are in the sibling slices."
estimate_lines: 260
---

# Task 142 T22b3 — Group Lifecycle

## Goal

Every reservation is bound to a dedicated, verified test process group that contains setup,
children and retries. The group starts only after the reservation is durable, releases only
after the owned tree is verified complete, and a crash never frees the charge early.

## Locked Decisions and Scope

Third slice of the T22b subplan (`docs/plans/tasks/663-t22b-resource-admission.md`), owning
T22 critique gate 5. The subplan carries the shared decisions; this slice executes the group
lifetime ones.

- **Publish before start.** A verified, dedicated test PGID and a start permit exist before
  any child starts; the supervised group waits for the permit until the reservation is
  durable. It must contain setup, children and retries. Preserve runner marked-descendant
  protection and never treat group absence as safe when children can escape it.
- **No borrowed groups.** Never use the interactive shell's PGID or the persistent queue
  worker's PGID as a job PGID. A heartbeat is diagnostic, never proof.
- **Fail-closed reclaim.** Only a confirmed `ESRCH` for the recorded group (and no evidence of
  escaped work) frees a stale reservation; live, reused or ambiguous identity, `EPERM`,
  timeout or any other probe failure keeps it. Reclaim never signals a group.
- **Release.** Normal release waits for verified completion of the owned test tree; a crash
  does not release on lock close or parent exit.
- Reuse `TestQueueOsLock`; POSIX only; no new dependencies. Test real lock/probe behavior in
  throwaway roots and groups, never the owner's live ledger. No kill or purge of unrelated
  processes.
- Out of scope: capacity math (T22b1), ledger storage (T22b2), queue/runner wiring (T22c),
  production parallelism, Windows.

## Gates

### G1 — Lifecycle implementation
- [x] Publish the dedicated test PGID and start permit before any child starts; normal release
  waits for verified completion of the owned tree; a crash never releases on lock close or
  parent exit.
- [x] Implement stale reclaim that frees only on confirmed group absence with no escaped work.

### G2 — Real subprocess fixtures
- [x] Real subprocess fixture tests in throwaway roots/groups: no pre-commit child start;
  holder/worker death with a surviving child keeps the charge; group absence then permits
  reclaim.
- [x] Inject probe errors and ambiguous group identity; neither frees the reservation. No kill
  or purge of unrelated processes.

### G3 — Verification and delivery
- [x] Bounded analyzer, focused `scripts/sanad_dev` tests through `sanad-dev test`,
  `git diff --check`.
- [x] Update `scripts/sanad_dev/AGENTS.md` §12 and `docs/qa_maintenance/local_test_queue_qa.md`
  for the group lifetime and reclaim rules.
- [x] Merge the latest `plan/142-agentic-workflow`, rerun checks, move this task file to
  `docs/plans/tasks/done/`, update `docs/llms.txt`, push the branch to the allowed remote.

## Acceptance Criteria

- [x] Given a killed holder with a surviving child, then the reservation stays charged; given a
  confirmed absent group and no escaped work, then it is reclaimed without signaling it;
  given `EPERM`, timeout or ambiguous identity, then it stays charged.
- [x] Given a reserved group waiting for its start permit, then no child has started yet.
- [x] Automated tests use throwaway roots/groups, never the live ledger or foreign processes.

## Definition of Done

- [x] Focused tests through `sanad-dev test`; analyzer clean; `git diff --check` clean.
- [x] No live ledger or foreign process touched and no queue/runner integration started.
- [x] Docs updated and the task file moved to `docs/plans/tasks/done/` with `docs/llms.txt`.

## Follow-ups

- T22c integrates the three slices into the queue and the shared runner.

## Review Records

### R2 — Group lifetime hardening
- Blocker 1 fixed: escaped work is now detected through an inherited marker file
  descriptor (opened without close-on-exec) in addition to the environment marker.
  A channel is trusted only where it can prove absence: the environment on Linux,
  the file descriptor on macOS (`lsof`). Unprovable absence keeps the charge, and a
  group reservation without any marker channel is refused (`work-marker-required`).
- Blocker 2 fixed: the leader's stdout and stderr are drained from start (with
  optional sinks), so a verbose workload cannot deadlock on full pipe buffers.
- Warning 1 fixed: `finish(timeout)` bounds leader exit, drains and the final
  probes together, returning `kept`/`leader-running` instead of waiting forever.
- Each finding has a real-process regression test that failed before its fix:
  the escaped survivor test released early, and the verbose and bounded-finish
  tests timed out.
