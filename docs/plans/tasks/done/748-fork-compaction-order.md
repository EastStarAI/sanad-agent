---
title: "748: Fork keeps the compaction row before the answer it enabled"
status: done
current_gate: complete
remaining_estimate: 0%
base_branch: plan/619-compaction-first-class-operation
merge_into: plan/619-compaction-first-class-operation
size: S
weight: 3
estimate_time: 45m
estimate_lines: 60
estimate_rationale: "S by one owner and one mapping line; weight 3 because the repair pairs with a regression assertion and the owning documentation page."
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
- Already-forked children keep the stored `tail_end_message_id` they were given.
  History placement is display-only and the model projection follows the stored
  ranges, so this task adds no migration; those children can still show the
  compaction row after the answer.
- Scope: the fork row-id map and its regression coverage. History placement and
  the compaction schema are unchanged.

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

## Acceptance Criteria

- [x] Given a completed compaction whose retained tail ends before the fork
      target, when the child history is read, then the cloned compaction row
      comes before the answer row.
- [x] Given a copied message, when the fork maps it, then the recorded row id is
      the `messages` row holding that copy, not a search-surface row.
- [x] Automated coverage proves both without depending on the two row-id
      counters happening to agree.

## Definition of Done

- [x] `fvm dart analyze` in `agent/` is clean.
- [x] Focused fork tests pass in one command.
- [x] `agent/test/guards` passes.
- [x] `docs/technical/context_compaction.md` records the fork row-id mapping
      rule.
- [x] Task file moved to `docs/plans/tasks/done/` and `docs/llms.txt` updated.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---|---|---|---|

Estimate vs actual: time -; lines -; weight -; review rounds -
