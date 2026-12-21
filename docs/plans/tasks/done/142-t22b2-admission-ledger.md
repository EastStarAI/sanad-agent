---
title: "Task 142 T22b2 — Admission Ledger"
description: "One owner-only machine-wide admission ledger shared by the queue and the shared runner: stable lock, atomic durable writes, reservations, bounded backoff and queue progress (T22b subplan slice 2, T22 critique gate 4)."
status: done
current_gate: "done"
remaining_estimate: "none"
base_branch: plan/142-agentic-workflow
merge_into: plan/142-agentic-workflow
size_class: M
weight: 5
estimate_time: "1–1.5 h hands-on"
estimate_rationale: "Two 15–30 min gates of cross-process concurrency work plus delivery. Size M: one ledger owner, its lock discipline and concurrent-process tests. Weight 5: a leaked or lost charge silently over-admits the machine or starves the queue, but capacity math is in T22b1 and the OS group lifetime in T22b3."
estimate_lines: 240
---

# Task 142 T22b2 — Admission Ledger

## Goal

One owner-only ledger for one OS user holds durable reservations from both local test entry
points and every worktree. Under one stable lock, reclaim, final sampling, fit and the durable
reservation are one transaction; a stream of small runner grants can never starve the next
queue job.

## Locked Decisions and Scope

Second slice of the T22b subplan (`docs/plans/tasks/663-t22b-resource-admission.md`), owning
T22 critique gate 4. The subplan carries the shared decisions; this slice executes the ledger
ones.

- **One ledger, one user.** `~/.sanad/dev/test-admission/` resolved from the real user home,
  shared across both entry points and all worktrees for that OS user; other users and direct
  or older tools are foreign load.
- **One transaction.** Stable lock file plus atomic ledger writes (and an in-process mutex if
  callers can overlap). Reclaim, final sampling, fit and durable reservation are serialized;
  never wait for a child while holding the lock.
- **Reservation fields.** Run id, process-group id, kind, memory/cores, heartbeat.
- **Fairness and backoff.** Bounded backoff, and a common pending order so runner grants
  cannot starve a queue job; the head may accept a smaller safe grant.
- **Cutover.** Coordinate settings mutations with the ledger; document cutover only after old
  holders/workers drain.
- Reuse `TestQueueOsLock`; POSIX only; no new dependencies. Tests use throwaway roots, never
  the owner's live ledger.
- Out of scope: capacity math (T22b1), group supervision (T22b3), queue/runner wiring (T22c),
  production parallelism, Windows.

## Gates

### G1 — Ledger implementation
- [x] Implement the owner-only ledger: stable lock file, atomic durable writes, reservation
  fields, bounded backoff, a common pending order, and an in-process mutex where callers can
  overlap.
- [x] Serialize reclaim, final sampling, fit and durable reservation as one transaction, and
  never wait for a child while holding the lock.
  - R2 (review warning 2): reopened; an unsafe ledger directory is a denial (`unsafe-ledger-directory`) instead of a leaked `SecureRuntimeFileException`, covered by a symlinked-root test.
  - R2 (review suggestion 1): an existing but empty ledger file is `ledger-malformed`; only a missing ledger is the empty document.
  - R2 (review suggestion 3): a proposal whose ceiling is zero or negative never reserves capacity from other requests.
  - R2 (review suggestion 4): the lock file mode is re-restricted on every acquisition, since a recreated lock starts with the default mode.

### G2 — Concurrent-process tests
- [x] Tests with concurrent distinct processes (and same-process callers if applicable): the
  combined memory/core total or a same-build-path reservation can never be exceeded.
- [x] A third runner and a queue contender both fit or wait; hold/release works; the queue
  makes bounded progress against a stream of small runner grants; writer interruption leaves
  atomic state.
  - R2 (review warning 3): reopened; the killed-writer test waits for one complete transaction before the kill and asserts the surviving document parses, so it can no longer pass vacuously.
  - R2 (review suggestion 2): heartbeat refresh of `heartbeat_at` and its `false` result for an unknown run id are covered.

### G3 — Verification and delivery
- [x] Bounded analyzer, focused `scripts/sanad_dev` tests through `sanad-dev test`,
  `git diff --check`.
- [x] Update `scripts/sanad_dev/AGENTS.md` §12 and `docs/qa_maintenance/local_test_queue_qa.md`
  for the ledger and the cutover.
- [x] Merge the latest `plan/142-agentic-workflow`, rerun checks, move this task file to
  `docs/plans/tasks/done/`, update `docs/llms.txt`, push the branch to the allowed remote.
  - R2 (review warning 1): the T22b subplan slice index points at the delivered task and checks its slice box.

## Acceptance Criteria

- [x] Given concurrent queue and runner contenders, then the sum of granted costs never
  exceeds the memory or core budget and a queue job is not starved by small runner grants.
- [x] Given a writer interrupted mid-transaction, then the next reader sees either the old or
  the new complete state, never a torn ledger.
- [x] Automated tests use throwaway roots, never the live ledger.

## Definition of Done

- [x] Focused tests through `sanad-dev test`; analyzer clean; `git diff --check` clean.
- [x] No live ledger touched and no queue/runner integration started.
- [x] Docs updated and the task file moved to `docs/plans/tasks/done/` with `docs/llms.txt`.

## Follow-ups

- T22b3 binds each reservation to a verified process group; T22c wires both entry points.
