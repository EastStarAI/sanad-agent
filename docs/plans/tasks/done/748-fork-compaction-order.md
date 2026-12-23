---
title: "748: Fork keeps the compaction row before the answer it enabled"
description: "Card 340 record: the fork copy mapped each source row with the connection's last insert id, which the search projection had advanced, so a cloned compaction boundary anchored on the next message and history rendered it after the answer; the map now resolves by persisted identity, and a startup repair rewrites or invalidates stored clone endpoints from the source operation, with deterministic regression coverage."
status: done
current_gate: complete
remaining_estimate: 0%
base_branch: plan/619-compaction-first-class-operation
merge_into: plan/619-compaction-first-class-operation
size: M
weight: 5
estimate_time: 2h
estimate_lines: 320
estimate_rationale: "M by one migration owner plus a shared anchor helper; weight 5 because the repair must prove each mapped endpoint, guard child-owned rows, and pair with projection, ordering, idempotency, and invalidation coverage."
---

# Task 748 — Fork keeps the compaction row before the answer it enabled

## Goal

A forked child renders a cloned compaction lifecycle row before the message that
followed it in the parent, so the child keeps the retained-tail causal order that
the parent already shows.

## Locked decisions and scope

- The order is lost while copying rows into the child, not while sorting the
  child's history. `SessionForkCommitRepository.commitFork` builds
  `childRowIdBySourceRowId` from `_db.lastInsertRowId` after
  `MessageHistoryIdentity.persist`; that value belongs to the last
  search-surface insert the persist performs, so every entry records the row
  after the copied message.
- The cloned operation therefore anchors on the next message. When the fork
  target is that next message, the boundary resolves to the last copied row,
  no post-boundary row is left, and history placement appends the compaction
  row at the end.
- Already-forked children are repaired, not left alone. The old mapping could
  misplace all four endpoints, not just the history anchor: a wrong retained
  start drops the first retained message from the model projection, and a wrong
  source end makes the next compaction skip it. `ForkCompactionEndpointRepair`
  runs at database open, matches each clone to exactly one source operation,
  maps every endpoint through the child's unique `origin_message_id`, and
  rewrites the four endpoints plus the tail-end anchor only when that mapping is
  unique and ordered. Anything unprovable is invalidated with
  `superseded_by_turn_id`, so only that projection leaves active reads and the
  next turn rebuilds from canonical history. It never guesses, never rewrites
  message rows, never touches an operation the child ran itself or a clone that
  is already correct, and a second run changes nothing.
- Scope: the fork row-id map, the stored-endpoint repair, and their regression
  coverage. History placement and the compaction schema are unchanged.

## Gates

### G1 — Locate the owner

- [x] Reproduce the child history order: the compaction row is last and the
      answer it preceded is before it.
- [x] Instrument the fork copy and the history placement: the child tail end
      resolves to the fork target because the row-id map is one row late.
- [x] Add the failing fast assertion at the fork service owner.

### G2 — Repair

- [x] Confirm task number 748 is free on the base branch and every local branch.
- [x] Resolve each copied message row by its persisted identity instead of the
      connection's last insert id.

### G3 — Verify

- [x] The fork service regression test passes: `session_fork_service_test.dart` (18 tests).
- [x] The daemon fork history check passes: `context_compaction_daemon_e2e_test.dart -N "F.53.3"` with a non-existent `SANAD_HOME`.
- [x] Affected tests, analyzer, guards, and the owning documentation page are
      updated: seven test files in one run (99 tests), `fvm dart analyze`, `test/guards`.
- [x] Task file moved to `docs/plans/tasks/done/`.

### G4 — Repair stored endpoints of old children

- [x] Reproduce the old stored shape from a real fork: every cloned endpoint
      one row late, with the anchor of that shifted tail end.
- [x] Red first: the child projection misses the first retained message and
      the next compaction's source start skips it; both are present after the
      repair.
- [x] `ForkCompactionEndpointRepair` resolves each endpoint from the source
      operation and the child's unique `origin_message_id`, and writes the four
      endpoints plus the recomputed tail-end anchor when the mapping is unique
      and ordered.
- [x] An already-correct clone and an operation the child ran itself stay
      byte-identical, and a second run changes nothing.
- [x] A clone whose source operation was deleted is invalidated, and its child
      projects canonical history again.
- [x] A child whose parent session was deleted no longer has a parent link; its
      legacy clone is invalidated on open instead of staying live with stale
      endpoints.
- [x] Affected tests in one command (7 files, 118 tests), `F.53.3` with a
      non-existent `SANAD_HOME`, `fvm dart analyze`, `agent/test/guards`, and
      the plan/done landing checks all pass.

## Acceptance Criteria

- [x] Given a completed compaction whose retained tail ends before the fork
      target, when the child history is read, then the cloned compaction row
      comes before the answer row.
- [x] Given a copied message, when the fork maps it, then the recorded row id is
      the `messages` row holding that copy, not a search-surface row.
- [x] Automated coverage proves both without depending on the two row-id
      counters happening to agree.
- [x] Given a child forked before the mapping fix, when the database opens,
      then its cloned endpoints name the same messages the source operation
      named, and the model projection and next compaction keep the first
      retained message.
- [x] Given a clone that cannot be proven against its source, when the repair
      runs, then only that projection is invalidated and canonical history
      stays untouched.

## Definition of Done

- [x] `fvm dart analyze` in `agent/` is clean.
- [x] Focused fork tests pass in one command.
- [x] `agent/test/guards` passes.
- [x] `docs/technical/context_compaction.md` records the fork row-id mapping
      rule and the stored-endpoint repair.
- [x] Task file moved to `docs/plans/tasks/done/` and `docs/llms.txt` updated.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | 6982859f-48cb-4025-9821-1326b7d332bf/subq-savant-1.4-free (terminal) | 51.8 | 14.5 | provider limit or slowness, rework round, unclassified | 2 attempts; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; route terminal-only; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; route terminal-only; provider limit or slowness 3.1m; rework round 8.8m; unclassified 2.6m |
| reviewer r1 [review-340-fork-order] | 72a58d55-61e8-427d-b780-bb1a6d9fbf11/gpt-6.2-sol (terminal) | 7.7 | 0.3 | provider limit or slowness, unclassified | cause retrying; route terminal-only; provider limit or slowness 0.3m; unclassified 0.1m |
| reviewer r1 [review-340-fork-order-r2] | 72a58d55-61e8-427d-b780-bb1a6d9fbf11 (terminal) | 2.3 | 4.2 | provider limit or slowness | route terminal-only |
| reviewer r2 [review-340-fork-order-r2] | a51b285d-c36d-403f-b7f1-9b8acdbd420f/gpt-6.2-sol (terminal) | 0.0 | 0.9 | provider limit or slowness, rework round | route changed from 72a58d55-61e8-427d-b780-bb1a6d9fbf11 to a51b285d-c36d-403f-b7f1-9b8acdbd420f/gpt-6.2-sol; route terminal-only; provider limit or slowness 0.7m; rework round 0.2m |
| reviewer r3 [review-340-fork-order-r2] | 6982859f-48cb-4025-9821-1326b7d332bf/deepseek-v4.1-flash (terminal) | 8.5 | 0.6 | provider limit or slowness, rework round, unclassified | cause retrying; route changed from a51b285d-c36d-403f-b7f1-9b8acdbd420f/gpt-6.2-sol to 6982859f-48cb-4025-9821-1326b7d332bf/deepseek-v4.1-flash; route terminal-only; provider limit or slowness 0.3m; rework round 0.3m; unclassified 0.1m |

Estimate vs actual: time 120m vs 83.1m wall; lines 320 vs 999; weight 5 vs -; review rounds 4
