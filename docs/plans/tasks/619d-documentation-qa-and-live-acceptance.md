---
title: "619d: Documentation, QA runbook, full delivery gate and live acceptance on a Test Home"
status: "planned"
current_gate: "Not started"
remaining_estimate: "100%"
priority: "high"
parent_plan: docs/plans/619-context-compaction-first-class-operation.md
depends_on: "619a, 619b1, 619b2, 619c"
base_branch: plan/619-compaction-first-class-operation
merge_into: plan/619-compaction-first-class-operation
size: M
weight: 3
estimate_time: "3h hands-on plus live runs"
estimate_lines: 300
estimate_rationale: "M by breadth but weight 3 because it adds no product logic: docs, the full delivery gate, and scripted live acceptance. Lines cover about 200 documentation lines and about 100 lines of recorded commands and QA matrix; the live runs are measured in elapsed time, not lines."
---

# 619d — Documentation, QA and Live Acceptance

## Goal

Close the contract and operational record for the shared lifecycle, run the full
delivery gate once, and prove the user-visible outcomes on a Test Home of the
merged plan branch **before** the plan lands.

## Locked decisions and scope

- Verify the locked outcomes: active state and Stop during manual compaction,
  cancelled as a distinct terminal, automatic Stop cancelling the turn, queued
  messages captured by Stop, no compaction-specific toasts, tile shape
  preserved, old Client terminal tile, model tool list unchanged.
- Documentation stays in the owning pages; do not duplicate task-level
  implementation contracts or revive retired behaviour.
- Live acceptance runs the merged plan branch in the designated Test
  environment with an explicit `--home`, driver-enabled, from that
  environment's own worktree. Never the primary user Home and never this task
  worktree.
- No product behaviour change beyond a fix justified by a failing gate; such a
  fix opens a new task instead of being hidden here.

## Gates

### G1 — Documentation

- [ ] Update `docs/technical/context_compaction.md`: cancelled outcome,
      terminal fence, scope ownership, Stop/queue rule, snapshot authority,
      migration and the no-in-place-downgrade limit.
- [ ] Update `docs/technical/communication_protocols.md`: legacy failed type
      plus `operation_status`, history parity, admission-only
      `session.compact_result`, CLI settlement.
- [ ] Update `client/lib/features/conversations/AGENTS.md` and the remaining
      string/UX documentation where the removed notices and kept tile changed
      the contract.
- [ ] Update `docs/qa_maintenance/context_compaction_qa.md` with the matrix in
      G3.
- [ ] **Commit:** `docs(619d): close the compaction lifecycle record`.

### G2 — Full delivery gate

- [ ] From `agent/`, run the whole Agent suite once through the shared runner:
      `sanad-dev test -- test/` (every agent test file).
- [ ] From `client/`, run the Client suites once each through the shared
      runner, in parallel groups: group A `sanad-dev test -- test/unit
      test/widget test/features test/core test/shared`; group B `sanad-dev test
      -- test/guards test/release test/brand`; group C `sanad-dev test --
      test/interactive test/web test/tool`, with `--concurrency=1` only for the
      files that bind system ports.
- [ ] Start the Agent suite and Client group A together (separate package
      roots); run groups B and C after A in the same Client package. Record
      every command, exit status and log path.
- [ ] `fvm dart analyze` in `agent/` and `fvm flutter analyze` in `client/`
      pass with bounded output.
- [ ] **Commit:** none for this gate; the evidence goes in the report and the
      task checklist.

### G3 — Live acceptance on a Test Home (before landing)

- [ ] Start the merged plan branch in the designated Test environment with an
      explicit `--home` and driver mode; record the Home path, ports and branch
      head. Use `sanad-dev ui inspect/find` for the UI assertions.
- [ ] Manual `/compact` on an idle conversation: active state and Stop are
      visible with no work item; Stop yields a distinct cancelled tile, the
      conversation returns idle, the previous context stays, and no summary row
      is created.
- [ ] Manual `/compact` to completion: the tile and details are unchanged from
      today, and no pending/no-op/error toast appears on the slow, failed, busy
      or no-op paths.
- [ ] Automatic/preflight/overflow compaction: Stop cancels the whole turn, no
      next provider request is dispatched, and the tool terminals are cancelled.
- [ ] Queued messages: a message queued during manual compaction is cancelled by
      Stop; a message sent after Stop stays queued and is drained once.
- [ ] Reload and reconnect: the cancelled tile survives history hydration.
- [ ] Restart mid-compaction: startup reports interrupted work and the snapshot
      is idle.
- [ ] Migration: open a copy of a legacy Test Home database and confirm every
      row survives and cancelled is accepted.
- [ ] CLI: `sanad compact` reports completed, failed and cancelled outcomes.
- [ ] Skew: if an old Client build and an old Agent binary are available in the
      Test environment, verify the old Client shows a terminal failed tile for
      a cancelled compaction; otherwise record the automated skew tests as the
      evidence and the live gap explicitly.
- [ ] Record exact commands, results, skipped coverage and residual
      limitations in this task file's evidence section.
- [ ] **Commit:** `test(619d): record live compaction acceptance`.

### G4 — Delivery

- [ ] Update this task and the plan status; every acceptance box has evidence.
- [ ] Push the plan branch to the `gitlab` remote. Local mode creates no GitHub
      pull request and performs no tracker write.
- [ ] When the plan lands on `main`, `git mv` the plan to
      `docs/plans/done/` and every task to `docs/plans/tasks/done/`, and add
      their entries to `docs/llms.txt`.
- [ ] **Commit:** `docs(619): deliver the compaction lifecycle`.

## Acceptance criteria

- [ ] Manual compaction on an idle conversation shows the tile, active state and
      Stop; Stop yields a distinct cancelled terminal and the conversation
      returns idle.
- [ ] Automatic/overflow Stop cancels the whole turn and no further model
      request is dispatched; queued messages captured by Stop are cancelled.
- [ ] No compaction-specific toast, pending notice or result settlement remains.
- [ ] The tile keeps its started/completed/failed shape; cancelled is distinct;
      an old Client sees a terminal failed tile.
- [ ] The model-facing tool list is unchanged.
- [ ] Migration preserves existing rows and restart recovery still classifies
      orphaned work as interrupted.
- [ ] Every Agent test file and every Client suite ran once with recorded
      results.

## Definition of Done

- [ ] Agent and Client analyzers pass; the full delivery gate and live
      acceptance are recorded with exact commands and log paths.
- [ ] Owning documentation and the QA runbook are updated in the same change.
- [ ] No unrelated behaviour changed; no secrets or personal data in docs or
      logs.
- [ ] Plan and task status updated; the plan branch is pushed to `gitlab`; the
      done-folder move and `docs/llms.txt` update happen at landing.
- [ ] Task frontmatter status/gate updated.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---|---|---|---|

Estimate vs actual: time -; lines -; weight -; review rounds -
