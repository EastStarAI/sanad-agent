---
title: "619d: QA runbook and documentation gaps, full delivery gate, both skew directions on a Test Home"
status: "planned"
current_gate: "G1a complete (live gaps); G1–G4 open"
remaining_estimate: "100%"
priority: "high"
parent_plan: docs/plans/619-context-compaction-first-class-operation.md
depends_on: "619a, 619b1, 619b1s, 619b1p, 619b1r, 619b2, 619c"
base_branch: plan/619-compaction-first-class-operation
merge_into: plan/619-compaction-first-class-operation
size: M
weight: 3
estimate_time: "3h hands-on plus live runs"
estimate_lines: 300
estimate_rationale: "M by breadth but weight 3 because it adds no product logic: QA runbook, documentation gaps, the full delivery gate and scripted live acceptance. Lines cover about 180 documentation lines and about 120 lines of recorded commands and QA matrix; the live runs are measured in elapsed time."
reestimate_weight: 5
reestimate_time: "5h hands-on plus live runs"
reestimate_reason: "Round 3 adds the Send now live acceptance matrix (pending steer, click, passive settlement, hard overflow) on top of the existing Stop cases, so the task grows from weight 3 to 5; the first estimate is unchanged."
---

# 619d — Documentation, QA and Live Acceptance

## Goal

Close the operational record, run the full delivery gate once, and prove the
user-visible outcomes and both skew directions on a Test Home of the merged plan
branch **before** the plan lands.

## Locked decisions and scope

- Verify the locked outcomes: active state and Stop during manual compaction,
  cancelled as a distinct terminal, automatic Stop cancelling the turn, queued
  messages captured by Stop, no compaction-specific toasts in the new Client,
  tile shape preserved, old Client terminal tile, model tool list unchanged,
  and the compaction-owned wait banner with Stop and Change provider.
- Documentation here is the **QA runbook plus gaps only**. 619a owns the engine
  and protocol contracts, 619b1/619b2 own the session and CLI contracts, and
  619c owns the Client contract.
- Live acceptance runs the merged plan branch in the designated Test
  environment with an explicit `--home`, driver-enabled, from that
  environment's own worktree. Never the primary user Home and never this task
  worktree.
- No product behaviour change beyond a fix justified by a failing gate; such a
  fix opens a new task instead of being hidden here.
- **Known red (2026-12-22):** `F.53.3` in
  `agent/e2e_test/context_compaction_daemon_e2e_test.dart` is the only
  knowingly red test: after a fork the child compaction tile lands after the
  later answer instead of the retained-tail causal order (§9.3), and it fails
  identically on `main`. Its card subject is "F.53.3 fork history violates the
  retained-tail causal order" and the fix is that card's scope, not this
  task's; the test stays as it is here.

- **Decided 2026-12-22 (card 234), replaces G2 as written:** no whole suite runs
  locally. G2 is the affected tests of the plan and both analyzers; the whole
  suites run once on GitHub with the plan's pull request.
- **Decided 2026-12-22:** a writer does G1, the e2e extension and the
  deterministic provider fixture; a separate tester runs G3 on the Test Home the
  coordinator hands over, with that fixture where a step needs a held or failing
  provider, and the real provider for the rest.

## Gates

### G1 — QA runbook and documentation gaps

- [ ] Update `docs/qa_maintenance/context_compaction_qa.md` with the matrix in
      G3, including both skew directions.
- [ ] Close documentation gaps only: scan the owning pages for statements made
      stale by the landed tasks and record each fix or deferral. Do not repeat
      the contract edits owned by 619a–619c.
- [ ] **Commit:** `docs(619d): update the compaction QA runbook`.

### G1a — Live compaction gaps (card 222)

Found by a live compaction run; each was red before its fix and green after.

- [x] The real driver entry registers every interaction extension through
      `registerInteractionExtensions()` (single owner); red: a driver test
      failed while `driver_main.dart` hand-registered a subset.
- [x] A scripted summary request honours `stream: false`, so a
      16000-character seed plus `/compact` completes manual and automatic
      summaries with a pending `STEER_A` (`F.53.14`, `F.53.15`); red: the
      fixture answered SSE and the summary ended `invalid_response` after
      repair (once `unexpected_error`).
- [x] A summary `429` is a terminal rate-limit failure, not a wait: no notice,
      Stop or Change provider (`F.53.16`, `F.53.17`). The matrix row was wrong
      and now records the observed behavior; 619b1w reserves the banner for
      "While the reservation waits for the provider".
- [x] Every compaction tile timeline state and the Manual/Auto/Context
      overflow trigger labels are localized in English and Arabic, with the
      unneeded English literal path removed.
- [x] `docs/qa_maintenance/context_compaction_qa.md` keeps the detached
      fixture start and the Test Home threshold in one short setup paragraph.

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
- [ ] **Commit:** none for this gate; the evidence goes in the task checklist
      and the report.

### G3 — Live acceptance on a Test Home (before landing)

- [ ] Start the merged plan branch in the designated Test environment with an
      explicit `--home` and driver mode; record the Home path, ports and branch
      head. Use `sanad-dev ui inspect/find` for UI assertions.
- [ ] Manual `/compact` on an idle conversation: active state and Stop are
      visible with no work item; Stop yields a distinct cancelled tile, the
      conversation returns idle, the previous context stays, and no summary row
      is created.
- [ ] Manual `/compact` to completion: the tile and details are unchanged, and
      no pending/no-op/error toast appears on the slow, failed, busy or no-op
      paths.
- [ ] Manual `/compact` under a provider hold: the existing wait banner appears
      with Stop and Change provider. Stop cancels that compaction (cancelled
      tile, conversation idle, prior context kept) and resumes no turn. Repeat
      and press Change provider: only that compaction's wait ends and it
      settles once as cancelled, the selected route is applied, no turn is
      resumed, and a stale banner action after settlement changes nothing. Then
      an automatic in-turn compaction: the turn banner appears, Stop cancels
      the whole turn, and Change provider resumes the turn. Record ids and
      screenshots.
- [ ] Automatic/preflight/overflow compaction: Stop cancels the whole turn, no
      next provider request is dispatched, and tool terminals are cancelled.
- [ ] Queued messages: a message queued during manual compaction is cancelled by
      Stop; a message sent after Stop stays queued and drains once.
- [ ] Reload and reconnect: the cancelled tile survives history hydration.
- [ ] Restart mid-compaction: startup reports interrupted work and the snapshot
      is idle, including a session with queued rows.
- [ ] Migration: open a copy of a legacy Test Home database; every row survives
      and `cancelled` is accepted.
- [ ] CLI: `sanad compact` reports completed, failed and cancelled outcomes.
- [ ] Extend `agent/e2e_test/context_compaction_daemon_e2e_test.dart` for the
      provider payload and dispatch-count evidence of the Send now steps below,
      and record the live matrix in `docs/qa_maintenance/context_compaction_qa.md`.
- [ ] **Main acceptance (Send now); retain the existing independent Stop cases
      above.** On an isolated Test Home with a deterministic provider fixture:
      1. Seed an eligible boundary and enough history for soft preflight pressure
         while an ordinary request fits. Hold the summary in the fixture after the
         started tile appears. Queue an explicit FIFO message; send a unique steer
         A (optionally with a sibling or attachment). Verify a real pending row and
         a visible Send now, and that the held summary excludes A.
      2. Click once and never press Stop. Verify one cancelled compaction tile, the
         old turn interrupted with no subsequent dispatch, queue and draft intact,
         and A's same row becoming a canonical root of the new batch. Inspect the
         first ordinary provider payload for A (and its siblings once), no second
         summary before it, and a fixture answer to A; FIFO follows. Release the
         late summary and reload: no boundary or revision activation from the
         loser, no duplicate row and no compaction toast.
      3. Repeat on an idle `/compact` (no previous turn), and repeat with a
         fixture-forced hard overflow: A persists, then the honest existing
         context-limit feedback, with no repeat summary and no fabricated answer.
         Separately let a compaction settle **without** clicking: the pending row
         stays out of the summary and reaches the first following in-turn request
         or overflow retry, or a FIFO batch after manual settlement. Record ids,
         dispatch counts and screenshots.
- [ ] **Skew direction 1, new Client + old Agent:** one dispatch, no special
      toast, no synthetic Stop, old events and history accepted.
- [ ] **Skew direction 2, old Client + new Agent:** the old Client shows a
      terminal failed tile for a cancelled compaction. If no old Client build
      exists in the Test environment, record the live gap explicitly and cite
      the automated skew tests.
- [ ] Record exact commands, results, skipped coverage and residual limitations
      in this task file's evidence section.
- [ ] **Commit:** `test(619d): record live compaction acceptance`.

### G4 — Delivery

- [ ] Update this task and the plan status; every acceptance box has evidence.
- [ ] Push the plan branch to the `gitlab` remote. Local mode creates no GitHub
      pull request and performs no tracker write.
- [ ] When the plan lands on `main`, move only this file and the parent:
      `git mv docs/plans/tasks/619d-...md docs/plans/tasks/done/619d-...md` and
      `git mv docs/plans/619-context-compaction-first-class-operation.md
      docs/plans/done/`, then update both entries in `docs/llms.txt`.
- [ ] **Commit:** `docs(619): deliver the compaction lifecycle`.

## Acceptance criteria

- [ ] Manual compaction on an idle conversation shows the tile, active state and
      Stop; Stop yields a distinct cancelled terminal and the conversation
      returns idle.
- [ ] Automatic/overflow Stop cancels the whole turn and no further model
      request is dispatched; queued messages captured by Stop are cancelled.
- [ ] No compaction-specific toast, pending notice or result settlement remains
      in the new Client; a manual compaction's provider wait uses the existing
      banner and both actions target that compaction, never a turn's recovery.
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
- [ ] QA runbook updated; documentation gaps closed or recorded.
- [ ] No unrelated behaviour changed; no secrets or personal data in docs or
      logs.
- [ ] Plan and task status updated; the plan branch is pushed to `gitlab`; this
      task and the parent are moved to their done folders with `docs/llms.txt`
      updated at landing.
- [ ] Screenshot evidence from 619c attached to the card before owner review
      (coordinator write).

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---|---|---|---|

Estimate vs actual: time -; lines -; weight -; review rounds -
