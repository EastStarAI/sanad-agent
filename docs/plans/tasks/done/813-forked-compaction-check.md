---
title: "813: A forked compaction copy is checked at most once"
description: "Card 354 record: the startup repair re-checked every compaction copied into a forked conversation on every open, and invalidated a sound copy when the original conversation was deleted. A durable mark now records a copy that was created correctly or proved sound, so it is neither checked nor cancelled again, while a wrong copy is still repaired or invalidated once."
status: done
current_gate: complete
remaining_estimate: 0%
base_branch: main
merge_into: main
size: M
weight: 3
estimate_time: 1h30m
estimate_lines: 200
estimate_rationale: "M by one additive schema column, one repair filter plus mark writes, one fork-clone insert, and five regression cases; weight 3 because the mark's meaning must stay consistent across creation, repair, invalidation, and a pre-change database."
---

# Task 813 — A forked compaction copy is checked at most once

## Goal

A compaction copied into a forked conversation is examined at most once: a copy
known sound is never checked again and is never cancelled when the original
conversation disappears, while a copy that is really wrong is still repaired or
invalidated exactly once.

## Locked decisions and scope

- The defect (card 354 review of card 340):
  `ForkCompactionEndpointRepair.apply` selects every completed operation in a
  forked session whose `started_at` precedes the child's creation, on every
  database open. A sound copy is re-proved each startup, and when the parent
  session was deleted the repair invalidates the copy even though its endpoints
  are correct, so the next turn compacts the conversation again. No message is
  lost; the cost and the lost boundary are the defect.
- Durable mark: reuse an existing field only when it can carry the state without
  changing what other readers see. Rejected, in order:
  - `superseded_by_turn_id` removes the row from active boundary reads,
    lifecycle hydration, and fork cloning, so it cannot mean "sound".
  - `tail_end_anchor_fingerprint` / `tail_end_anchor_ordinal` describe the stored
    tail end and are already filled on a wrong legacy copy (the old map derived
    them from the same shifted row), so they cannot distinguish sound from wrong.
  - `diagnostics_json` is rewritten by the compaction lifecycle, so a mark there
    would silently disappear and the copy would be checked again.
  - `source_history_revision`, `api_mode`, the measurement and summary columns
    carry meanings that projection, validity, and diagnostics readers depend on.
  Nothing fits, so the mark is one additive nullable-safe column,
  `fork_copy_verified INTEGER NOT NULL DEFAULT 0 CHECK (fork_copy_verified IN (0, 1))`,
  added by `compaction_schema.dart` through `safeAddColumn` like every other
  additive compaction column. Default `0` is the pre-change database.
- The mark means "this copy's endpoints were created correctly or proved
  sound". It is written:
  - at fork-clone creation in `cloneTerminalOperationsForFork` (the child row-id
    map resolves by persisted identity since Task 748, so a new copy is correct
    by construction);
  - by the repair when the source mapping proves the stored endpoints sound;
  - by the repair in the same statement that rewrites wrong endpoints.
- Invalidation keeps `superseded_by_turn_id` and needs no new state: an
  invalidated copy is already outside every active read.
- An unmarked copy whose parent session is already gone stays unprovable and
  keeps today's invalidation. Only a copy known sound (marked) survives its
  original's deletion; the common upgrade path marks a copy on the first open
  while the parent still exists.
- Scope: the repair, the fork-clone insert, the owning schema column, their
  regression coverage, and the owning documentation. No projection, lifecycle,
  or message-row behavior changes.

## Gates

### G0 — Discovery

- [x] Read the repair, the fork clone owner, the compaction schema, and the
      existing fork-service repair tests.
- [x] Confirm task number 813 is free on the base branch and in `done/`.

### G1 — Failing tests first

- [x] (a) A second startup does not check a sound copy.
- [x] (b) The original conversation is deleted and the sound copy stays.
- [x] (c) A wrong copy is still handled, once.
- [x] (d) A fork made after this change is marked at creation.
- [x] (e) A database from before this change is checked once, then never again.
- [x] The five cases fail on the unmodified source (5 failed, the unprovable
      invalidation guard already passed).

### G2 — Implementation

- [x] Add the additive `fork_copy_verified` column in the owning schema module.
- [x] Filter marked copies out of the repair's pending select.
- [x] Mark a copy at clone creation, after a sound proof, and with a repair.
- [x] Keep invalidation for an unprovable copy and leave invalidated rows out.
- [x] Regenerate the schema snapshots and review the diff (one appended column
      in all four fixtures).

### G3 — Verify and deliver

- [x] Focused tests pass with durations recorded.
- [x] `fvm dart analyze` is clean.
- [x] `agent/test/guards` passes.
- [x] The repair step's startup time before and after is measured on a
      synthetic database with 200 forked copies.
- [x] Owning documentation updated (`docs/technical/context_compaction.md`,
      `agent/lib/evolution/db/AGENTS.md`).
- [x] Plan-number and done-gate landing checks pass.

## Acceptance Criteria

- [x] Given a sound fork copy that was checked once, when the database opens
      again, then the repair performs no check and the row is byte-identical.
- [x] Given a sound fork copy and a deleted original conversation, when the
      database opens, then the copy stays active.
- [x] Given a wrong fork copy, when the repair runs, then it is repaired or
      invalidated once and a later open changes nothing.
- [x] Given a fork created after this change, when it is committed, then its
      copied operations carry the verified mark.
- [x] Given a database from before this change, when it first opens, then each
      copy is checked once and marked, and a later open skips it.
- [x] On a synthetic database with 200 forked copies, the measured startup cost
      of this step drops from a full re-check per open to none after the first.

## Definition of Done

- [x] Focused affected tests pass through the shared runner with durations.
- [x] `fvm dart analyze` in `agent/` is clean.
- [x] `agent/test/guards` passes.
- [x] `docs/technical/context_compaction.md` and
      `agent/lib/evolution/db/AGENTS.md` describe the durable mark.
- [x] Task file moved to `docs/plans/tasks/done/` and `docs/llms.txt` updated.
- [x] Committed locally; no push, no pull request.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | 411a17e1-393e-4c59-b1fa-88575db044ed/subq-savant-1.4 (terminal) | 12.8 | 0.0 | - | route terminal-only |
| reviewer r1 [review-813-forked-compaction-check] | 411a17e1-393e-4c59-b1fa-88575db044ed/deepseek-v4.1-flash (terminal) | 5.3 | 0.0 | - | route terminal-only |

Estimate vs actual: time 90m vs 18.5m wall; lines 200 vs 368; weight 3 vs -; review rounds 1
