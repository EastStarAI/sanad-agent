---
base_branch: main
merge_into: main
size: M
weight: 5
estimate_lines: 480
estimate_time: 3h
estimate_rationale: "M by files touched (one boundary primitive, its two policy owners, two turn-path write helpers) and one concurrency unknown; weight 5 by the shared boundary contract, the many callers that must never run twice, and its real second-connection tests."
---

# 675 - Database write retry: a short lock must not end a turn

## Goal

A short SQLite write lock no longer fails a turn: every write boundary of the
agent-state database takes its lock at `BEGIN IMMEDIATE` and retries a
busy/locked `BEGIN` with the one existing bounded policy, while a caller's
action is guaranteed to run at most once.

## Problem

Card 184. Three evidence records (study `REPORT.md` §1) show a small history
write killed by `SqliteException(5): database is locked` after the 5 s busy
timeout. `AgentStateDatabase.transaction()` retries that contention, but the
lower write boundary `SqliteTransaction.run/runVoid/joinOrRun` (used by
message history, session save, fork/soft-rewind, search backfill, provider
metadata) issues a plain deferred `BEGIN` with no retry at all. The error then
classifies as `unknown` with an automatic retry budget of 0, so the turn is
closed as failed instead of retried.

## Locked decisions and scope

Owner decisions (closed, 2026-12-22):

1. Write boundaries in `SqliteTransaction` (`run`, `runVoid`, `joinOrRun` in
   autocommit) take the lock at `BEGIN IMMEDIATE` and retry a busy/locked
   `BEGIN` with the existing policy, one warning per retry (retry count
   superseded: one retry here, see the rework section; three retries stay the
   outer `AgentStateDatabase` policy). Only the `BEGIN` is retried: a caller's action never runs twice.
   `readSnapshot` stays deferred and is never retried.
2. The policy exists once: `AgentStateDatabase` uses the same implementation.
   Its present behaviour (retrying the whole transaction closure) is kept so
   callers' results stay the same; the difference is recorded in the report.
3. SQLite calls are synchronous and the busy timeout is 5 s: the longest time
   one write can block the isolate is measured and recorded, and must not grow
   past the already retried path.
4. Single-statement writes on the turn path that run outside any transaction
   (the history revision bump, session metadata save) come under the same
   boundary.
5. An error that survives the retries is the original error and terminal
   behaviour is unchanged.

Out of scope: recovery classification, waiting notices, scheduled attempts,
failed-turn files and their contracts (card 63,
`fix/63-failed-turn-behaviour`); layer 2 lock-hold reduction; any new tuning.

### Rework after review round 1

The retry count in decision 1 and all of decision 3 are superseded by the owner's rework decision (2026-12-22):

- Rework 2 (supersedes the 8 s attempt cap): **the write boundary never
  changes a timeout** (connection initialization still sets it).
  The raw write boundary bounds itself by retrying the `BEGIN` once through
  the existing policy object with a smaller retry count: two native waits at
  the connection's 5 s timeout plus one 50 ms delay, a measured 10.6 s, below
  the 15 s attach budget. The busy-timeout PRAGMA read/set/restore and its
  tests are deleted. `AgentStateDatabase`'s policy is unchanged and its outer
  21.6 s bound is named as a follow-up.
- The suspended-checkpoint status update, terminal delete, and fallback
  decision claim go through the join-or-begin boundary, keeping the
  conditional claim and its `updatedRows` result.
- "Original error" means the native exception of the **last** failed `BEGIN`,
  never an earlier attempt's exception.
- The reviewer confirmed three more autocommit checkpoint writes on the turn
  path (save before interactive input, delete after a tool result, and delete
  for the session on Stop/send-now) and put them under the same boundary.
  The notice repository remains with card 63.

## Gates

### G0 - Task record

- [x] Confirm `675` is free with `ruby scripts/ci/check_plan_numbers.rb`.
- [x] Write this task file and its `docs/llms.txt` line.
- [x] Commit the task record.

### G1 - Red tests first

- [x] `agent/test/evolution/sqlite_transaction_test.dart`: a write boundary
      retries a busy `BEGIN` on the injected wait seam and succeeds after the
      second connection releases; `joinOrRun` in autocommit does the same.
- [x] Nested call proves no independent retry and one action invocation.
- [x] A stale read snapshot that would raise `517` is never entered by a write
      boundary (it takes `IMMEDIATE` first) and the write succeeds.
- [x] `agent/test/evolution/agent_state_database_retry_test.dart`:
      `MessageHistoryIdentity.persist` in autocommit uses the same policy and
      the same warning text, and writes its row once.
- [x] The turn-path single-statement writes retry under the same boundary.
- [x] Confirm each new test fails on the current code (red).

### G2 - One retry policy

- [x] Extract the bounded loop from `AgentStateDatabase._retryOnBusy` into one
      shared `BusyRetryPolicy` owner (wait seam injectable, one warning per
      retry, original error rethrown on exhaustion).
- [x] `AgentStateDatabase` delegates to it with unchanged behaviour.
- [x] `SqliteTransaction.run/runVoid` default to `BEGIN IMMEDIATE`; the policy
      wraps `BEGIN` only; `joinOrRun` does the same when in autocommit.
- [x] `readSnapshot` keeps a deferred `BEGIN` and the non-retrying policy.
- [x] No caller action can run twice; every caller audited.

### G3 - Turn-path single-statement writes

- [x] The history revision bump joins a caller's boundary, or opens one in
      autocommit.
- [x] The session metadata save on the turn path does the same.
- [x] No write helper re-applies a non-idempotent statement on retry.

### G4 - Audit, measurement, documentation

- [x] Record the caller audit (every `SqliteTransaction` caller and whether its
      action is safe when `BEGIN` is retried).
- [x] Measure and record the worst-case isolate block for one write and compare
      it with the already retried path.
- [x] Update the owning contracts (`agent/lib/evolution/db/AGENTS.md`,
      `docs/technical/agent_database_schema.md`) and the plan index.

### G5 - Delivery

- [x] Merge the latest local `main`, resolve, re-run the focused tests and the
      analyzer.
- [x] Run the Agent guard suite (`agent/test/guards`).
- [x] Write `REPORT.md` in the out-dir: gate -> change -> evidence, durations,
      caller audit table, follow-ups.
- [x] Move this plan to `docs/plans/tasks/done/`, update `docs/llms.txt`, keep
      the tree clean and push the branch to `gitlab`.

### G6 - Rework after review round 1

- [x] Bound a raw write `BEGIN` by one retry through the shared policy object,
      changing no connection timeout (`AgentStateDatabase` keeps 3 retries).
- [x] Put the suspended-checkpoint status update, fallback claim, and terminal
      delete under the join-or-begin boundary with their results unchanged,
      red test first with a real second connection.
- [x] Add the raw-path exhaustion test (3 waits, 0 action runs, autocommit,
      native busy) and the read-failure test; assert identity for a body error.
- [x] Sweep the turn-path autocommit writes once more and list what was
      checked in the delivery report.
- [x] Qualify the absolute wording in `docs/technical/agent_database_schema.md`
      and the policy's `run` doc comment.
- [x] Merge the latest local `main`; touched tests, `test/evolution`,
      `test/guards`, and the analyzer green; push to `gitlab`; tree clean.

## Acceptance Criteria

- [x] Given a fully contended write, when the retries are exhausted, then the
      acquisition gives up after about 10.6 s (measured) and the native
      exception of the last failed `BEGIN` escapes.
- [x] Given a holder that releases on the one retry, when the write runs, then
      it commits with exactly 1 recorded wait.
- [x] Given a suspended checkpoint whose status update, claim, or terminal
      delete meets a second connection's write lock, when the resume runs, then
      the statement retries at `BEGIN` and its result is unchanged.
- [x] Given a second connection holding `BEGIN IMMEDIATE`, when a write goes
      through any `SqliteTransaction` write boundary, then it retries on the
      policy's wait seam and commits after the holder releases, and the action
      body ran exactly once.
- [x] Given an exhausted retry budget, when the last `BEGIN` fails, then the
      thrown error is the original `SqliteException`, not a wrapper.
- [x] Given a deferred read snapshot, when `readSnapshot` runs, then it takes no
      write lock and never retries.
- [x] Given `MessageHistoryIdentity.persist` in autocommit under contention,
      then it uses the one shared policy and emits its warning text.
- [x] Given a turn-path single-statement write under contention, then it
      survives within the bounded policy instead of failing immediately.
- [x] Automated coverage proves each of the above with a real second
      connection on a temporary file database and an injected wait seam.

## Definition of Done

- [x] `fvm dart analyze` clean for `agent/`.
- [x] Focused tests pass through `sanad-dev test`, and the guard suite passes
      after the final merge of local `main`.
- [x] Owning contracts and `docs/technical/agent_database_schema.md` describe
      the one policy and the BEGIN-only retry.
- [x] No real database, primary Home, or runtime was opened or touched.
- [x] Task plan moved to `docs/plans/tasks/done/` and `docs/llms.txt` updated.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---|---|---|---|
| study | subq-savant-1.4-free | 32.9 | 0 | - | cause and layers |
| writer | subq-savant-1.4-free | 60.3 | 12.5 | rework round | 3 attempts |
| reviewer r1 | gpt-6.2-sol | 5.8 | 0 | - | REQUEST-CHANGES |
| reviewer r2 | gpt-6.2-sol | 5.1 | 11.7 | rework round | REQUEST-CHANGES with a `review:` repair |
| reviewer r3 | gpt-6.2-sol | 2.0 | 13.9 | rework round | APPROVE |

Estimate vs actual: time 180m vs 108.6m wall; lines 480 vs 930; weight 5 vs -; review rounds 3
