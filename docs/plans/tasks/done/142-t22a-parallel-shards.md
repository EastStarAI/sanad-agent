---
title: "Task 142 T22a — Parallel Shards: Scratch Isolation and the File-Shard Executor"
description: "Prove disposable per-shard scratch isolation with a real two-subset client smoke, and put the file-shard executor behind a test seam with a hard fan-out cap; no production parallelism yet (first split of T22)."
status: done
current_gate: "done"
remaining_estimate: "none for T22a (T22b and T22c remain open)"
base_branch: plan/142-agentic-workflow
merge_into: plan/142-agentic-workflow
size_class: M
weight: 5
estimate_time: "2–3 h hands-on"
estimate_rationale: "Two 15–30 min gates plus two real client smoke runs. Size M: it adds one scratch owner and one executor, touches only the test-queue lane path and its tests. Weight 5: the Flutter redirectable-output set is an unknown and a wrong writable-root boundary corrupts builds, but the ledger and cross-process lifetime risk stay in T22b."
estimate_lines: 450
---

# Task 142 T22a — Parallel Shards: Scratch Isolation and the File-Shard Executor

## Goal

Parallel client shards can be trusted only when each shard writes into its own disposable
scratch and one bounded executor owns their fan-out. This task proves the isolation with a
real two-subset client smoke and lands the file-shard executor behind a test seam with a hard
concurrency cap, deterministic aggregation and full drain. Production keeps running shards
sequentially until T22c wires admission in.

## Locked Decisions and Scope

Split of T22 (`docs/plans/142-agentic-workflow.md` T12 + T22 rows), applying the T22 critique.
No one-day baseline wait.

- **Scratch is disposable and job-owned.** Never use `bench-main`, the primary checkout, a live
  runtime's checkout or another worktree as shard scratch. No runtime restarts, no signaling
  foreign processes, no `SANAD_HOME` changes, no SDK/global config changes, and no cleanup in
  the primary or another worktree.
- **Prove redirection before copying.** In disposable scratch, first prove whether the pinned
  Flutter tool can redirect **all** shard-writable outputs, not just `build/` (native hooks,
  assets and `.dart_tool` included), without changing shared Flutter config or cache. Use a
  separate-output solution only if a two-shard smoke proves it; otherwise prefer an APFS
  copy-on-write snapshot of the exact tested candidate inputs and local path dependencies,
  excluding runtime state, secrets and stale builds. Use a bounded real copy when COW is
  unavailable; never hard links or symlinks to mutable outputs.
- **Avoid per-shard Git worktrees unless necessary.** They add checkout/registration overhead
  and must recover the exact merged content and generated inputs.
- **Setup precedes shards.** Setup/pub and localization generation precede each shard's test
  phase; share prepared metadata only when verified relocatable and read-only, otherwise
  prepare in scratch. Run `--no-pub` for client shard commands and retries after setup.
- **Record and clean.** Record setup/copy time, disk use and hot-path cost; include scratch
  volume in the disk guard and clean only owned paths after descendants drain. Results still
  refer to original relative test files and the queue candidate SHA.
- **Executor contract.** The file-shard executor has a hard fan-out cap (`maxConcurrency`),
  starts no more than the cap, drains every started shard before returning (no fail-fast
  cleanup), aggregates failures and flakes deterministically in plan order, allocates an
  independent JSON reporter path per invocation and retry, skips empty partitions (no empty
  test invocation), and runs the isolated serial pass after the shards. Existing Chrome and
  agent/native lane grouping behavior is unchanged.
- **No fixed-four policy.** The shard count is a caller input bounded by eligible files and
  the available budget, never a constant inside the executor. Production call sites keep
  today's counts and concurrency 1 in this task; T22b/T22c replace them with admission.
- Retry, flake, JSON-reporter completeness, disk guard, and promotion semantics are unchanged.
  POSIX only, `TestQueueOsLock` reused, no new dependencies.
- Out of scope (T22b): capacity/cost model, admission ledger, group lifecycle. Out of scope
  (T22c): queue/runner integration, production parallelism, matched-Mac evidence for the full
  lane. Out of scope for T22: CI workflows, Windows, reducing test work, Flutter upgrades,
  Rosetta.

## Gates

### G0 — Task files and alignment (15–30 min)
- [x] Write the three split task files (`142-t22a-parallel-shards.md`,
  `663-t22b-resource-admission.md`, `666-t22c-integration-evidence.md`) with the critique's
  required edits, the eight gates mapped 2/3/3, and D44 size, weight, expected time and
  rationale in each.
- [x] Commit and back up the branch to the allowed remote.

### G1 — Scratch isolation and the `--no-pub` quick win (15–30 min times two runs)
- [x] Record the pinned Flutter tool's redirectable outputs: check the documented and observed
  writable paths for `flutter test` (native assets/hooks, unit test assets, `.dart_tool`) and
  state which, if any, can be redirected per invocation without shared config changes.
- [x] Implement one owned-scratch helper in `scripts/sanad_dev/lib/src/developer/` that creates
  a unique job-owned root under a caller-provided scratch base, copies the exact relative
  inputs from a source root (APFS `cp -c` COW on macOS, bounded recursive copy otherwise),
  writes an ownership marker, measures setup time and disk use, and deletes only its own
  marked root.
  - R2 (review findings 1–2): reopened; fixed with an exclusive `mkdtemp` root under a canonical external base, nonce-plus-path identity before cleanup, destination containment, overlap and pre-copy link rejection, a filtered candidate inventory and a byte/disk limit before the first write.
  - R3 (review findings 1–3): reopened; an excluded entry marks its parent partial so no whole-subtree clone carries it past the inventory or byte limit, an unreadable Git inventory of a work tree fails closed, named inputs reject symlinked ancestors, copied links are judged by real resolution and fail closed, and macOS copy-on-write is reported only after a sentinel clone proves shared blocks.
  - R4 (review finding 1): reopened; a source carrying a worktree marker (source `.git` or the nearest `.git` ancestor) now fails closed when `git rev-parse` cannot confirm a work tree, so a stale gitfile or corrupt `.git` never falls back to the walk; a broken-gitfile/empty-`.git` test with untracked `client/.env.local` proves the exception and that no root or secret is copied.
- [x] Focused tests with temp-dir fakes: two roots are disjoint and independently writable; an
  unmarked directory is never deleted; cleanup removes only the owned root; content survives
  the copy; the fallback path runs when COW is unavailable; setup time and disk use are
  recorded.
  - R2 (review findings 1–2): reopened; tests now prove a foreign forged-marker directory survives failure and disposal, replaced-root refusal, base/overlap/limit rejection, the Git-tracked inventory and a real fallback copy with content and independence.
  - R4 (review suggestion 1): the real-resolution test's directory link now resolves to the actual outside target, so it asserts the escaping branch instead of an unreadable resolution.
- [x] Real two-subset client smoke in disposable scratch (each subset ≤ ~5 min): two disjoint
  client file subsets, `--no-pub --concurrency 2`, separate writable roots, complete JSON
  reports, both exit 0, no native-assets error. Record setup/copy time, disk use, wall time,
  and the cleanup boundary in `docs/qa_maintenance/local_test_queue_qa.md`.
  - R2 (review finding 3): reopened; the smoke now runs each command in an owned process group and disposes only after the group is gone, cleans up on a failed shard, fails on failed cleanup, and has a bounded descendant fixture.
  - R3 (review finding 4): reopened; the group is recorded before the exit status is awaited, a failed command status is kept separate from an unknown drain, only a ps-confirmed empty group counts as drained, the root is preserved for recovery when the drain cannot be proven, and `--fixture-failure` proves that path.
- [x] Pass `--no-pub` on client shard commands and retries after the lane's explicit
  dependency setup and localization generation.

### G2 — File-shard executor behind the test seam (15–30 min)
- [x] Add a `TestShardExecutor` with an injected shard runner and a hard `maxConcurrency`:
  bounded starts, full drain, results in plan order, deterministic failure/flake aggregation,
  and no invocation for an empty shard plan.
  - R2 (review finding 3 and should-fix 2): reopened; the contract now states that it drains callback futures and does not prove OS-child exit, a thrown callback still drains its live sibling before rethrowing, and `stopStartingAfterFailure` preserves the serial short circuit for the lane.
- [x] Route `_runShardedPackageLane` through the executor: build plans from the existing
  `list_test_shard.sh` partitions (count is a parameter bounded by eligible files), keep
  per-plan retry and JSON paths in the owning context, keep the isolated serial pass, and keep
  the Chrome and agent/native grouping. Production passes concurrency 1 and today's shard
  counts, so lane behavior is unchanged.
- [x] Focused tests with fakes: a barrier proves two shards overlap at cap 2 and never three;
  every shard starts exactly once; an empty partition invokes nothing; a failing shard still
  drains its siblings before the executor returns; aggregation order is input order even when
  completion order differs; a retry in one shard never carries another shard's files; unique
  JSON paths per invocation.

### G3 — Verification and delivery (15–30 min)
- [x] Bounded analyzer on changed files, focused `scripts/sanad_dev` tests through
  `sanad-dev test`, and `git diff --check`; no absolute paths added.
- [x] Update the owning docs: `scripts/sanad_dev/AGENTS.md` §12 only if behavior changes, and
  `docs/qa_maintenance/local_test_queue_qa.md` with the smoke evidence.
  - R2 (review findings 1–3 and should-fix 1): reopened; the QA evidence now covers the ownership/limit/inventory rules, the group-drain fixture, the real smoke rerun and the fake client-lane ordering.
  - R3 (review findings 1–4): reopened; the QA evidence records the partial-parent inventory, the Git fail-closed rule, source containment, the measured clone proof, the R3 smoke rerun and the failure fixture.
  - R4 (review finding 2): the stale duplicate smoke fragment left under the copy-on-write bullet is removed so the rerun numbers are stated once.
- [x] Merge the latest `plan/142-agentic-workflow`, rerun focused checks, move only this task
  file to `docs/plans/tasks/done/`, update `docs/llms.txt`, and push the branch to the
  allowed remote.

## Acceptance Criteria

- [-] Given two disjoint client file subsets and separate writable scratch roots, when they
  run concurrently with `--no-pub --concurrency 2`, then both exit 0 with complete JSON
  reports and no native-assets error, and the recorded setup/copy time and disk use exist.
- [x] Given an owned scratch root, when cleanup runs, then only that marked root is removed and
  no path outside it is touched.
  - R2 (review finding 1): reopened; proven for a forged-marker foreign directory and a root replaced at its recorded path.
- [x] Given a shard executor at cap 2 with three plans, when they run, then at most two are
  active at any instant, two demonstrably overlap, all three start exactly once, and the call
  returns only after all three finish.
  - R2 (review finding 3): reopened; a thrown callback now also drains its live sibling before the error is rethrown.
- [-] Given an empty shard partition, when plans are built, then no test invocation is made for
  it.
- [-] Given shards that finish out of order with one failure and one flake, when outcomes are
  aggregated, then failing files, flakes and the summary are in plan order and independent of
  completion order.
- [-] Given a shard whose first invocation fails on one file, when it retries, then only that
  file is rerun and its JSON path differs from every other invocation's.
- [x] Given the production lane call sites in this task, when a package lane runs, then shard
  fan-out is 1 and the existing shard counts and isolated serial pass produce the same
  invocations as before, plus `--no-pub` on client shards.
  - R2 (review should-fix 2): reopened; `stopStartingAfterFailure` restores the serial short circuit and the fake client lane proves the setup order, `--no-pub`, fresh retry report and concurrency-1 isolated pass.

## Definition of Done

- [x] Focused tests pass through `sanad-dev test`; analyzer clean on changed files;
  `git diff --check` clean.
- [x] Smoke evidence (subset sizes, setup/copy seconds, disk use, per-subset wall time,
  cleanup boundary) is recorded in `docs/qa_maintenance/local_test_queue_qa.md`.
- [-] No production parallelism enabled, no ledger/capacity code introduced, no runtime or
  foreign process touched, no scratch outside the owned roots left behind.
- [-] Task file moved to `docs/plans/tasks/done/` and `docs/llms.txt` updated.

## Follow-ups

- T22b: capacity and cost model, ledger transaction, group lifecycle.
- T22c: queue and runner integration, matched-Mac evidence, docs.
- Cross-job cache retention, test packing and timing-weighted shard balancing stay follow-ups
  per the critique.

> Archived before the closed-gates guard. Items marked `[-]` were not ticked when this file was
> archived; the mark records that, not that they were done.
