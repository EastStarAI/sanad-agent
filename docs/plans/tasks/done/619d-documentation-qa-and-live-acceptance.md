---
title: "619d: QA runbook and documentation gaps, full delivery gate, both skew directions on a Test Home"
status: "completed"
current_gate: "Delivered"
remaining_estimate: "0%"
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

- [x] Update `docs/qa_maintenance/context_compaction_qa.md` with the matrix in
      G3, including both skew directions (present as rows 1–12, skew rows 8–9;
      live gaps and known gaps are recorded beside it).
- [x] Close documentation gaps only: scan the owning pages for statements made
      stale by the landed tasks and record each fix or deferral. Do not repeat
      the contract edits owned by 619a–619c.
      Fixed: the plan frontmatter, §9 status and §7 delivery/tool-list claims,
      the QA manual-scenario tile terminal (`started → completed/failed` now
      includes `cancelled`), and this task's frontmatter. Deferred: none.
- [x] **Commit:** `docs(619d): update the compaction QA runbook`.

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

- [x] **Decided 2026-12-22 (card 234), replaces the three whole-suite steps:**
      no whole suite runs locally; they run with the batch pull request (the
      Agent suite `sanad-dev test -- test/`, then the Client groups A–C, with
      `--concurrency=1` only for port-binding files). Locally the plan's
      affected tests ran once through the shared runner: 65 plan test files,
      64 pass; the one failure is the pre-existing F.53.3 fork order, identical
      on `main` (merge report).
- [x] `fvm dart analyze` in `agent/` and `fvm flutter analyze` in `client/`
      pass with bounded output (merge report: both analyzers clean at the
      main merge; docs-only changes since).
- [x] **Commit:** none for this gate; the evidence goes in the task checklist
      and the report.

### G3 — Live acceptance on a Test Home (before landing)

- [x] Start the merged plan branch in the designated Test environment with an
      explicit `--home` and driver mode; record the Home path, ports and branch
      head. Use `sanad-dev ui inspect/find` for UI assertions.
      Evidence: 222d ran on Test Home TH3 with the driver-enabled macOS Client
      from the Test Home worktree (Agent port 58143, fixture port 58999; run
      heads recorded per run, e.g. 222b e72f08d04), using `sanad-dev ui
      inspect/find` throughout.
- [x] Manual `/compact` on an idle conversation: active state and Stop are
      visible with no work item; Stop yields a distinct cancelled tile, the
      conversation returns idle, the previous context stays, and no summary row
      is created.
      Evidence: 222c row 2 live (cancelled tile `a319ba1f`, composer idle, the
      next question answered from the kept context); daemon E2E F.53.13.
- [x] Manual `/compact` to completion: the tile and details are unchanged, and
      no pending/no-op/error toast appears on the slow, failed, busy or no-op
      paths.
      Evidence: 222c row 1 live (completed tile with Before 8,044 → After 4,197
      tokens); the toast paths are test-proven, not live,
      `compact_command_dispatch_test.dart` and
      `device_conversation_commands_test.dart` (no-op notice).
- [x] Manual `/compact` under a provider hold: the existing wait banner appears
      with Stop and Change provider. Stop cancels that compaction (cancelled
      tile, conversation idle, prior context kept) and resumes no turn. Repeat
      and press Change provider: only that compaction's wait ends and it
      settles once as cancelled, the selected route is applied, no turn is
      resumed, and a stale banner action after settlement changes nothing. Then
      an automatic in-turn compaction: the turn banner appears, Stop cancels
      the whole turn, and Change provider resumes the turn. Record ids and
      screenshots.
      Live after landing, not required (2026-12-23): no live 11m run, so no ids
      or screenshots. Test-proven:
      `compaction_queue_integration_test.dart` group "manual compaction provider
      wait" (Stop settles cancelled once; Change provider rewrites the route and
      cancels only that compaction; a late Change provider and a model-less
      provider change nothing), `sanad_bridge_provider_test.dart` (a turn-owned
      notice still resumes the turn while a compaction-owned one never does),
      and `runtime_notice_card_test.dart` (the actions render and are tappable).
- [x] Automatic/preflight/overflow compaction: Stop cancels the whole turn, no
      next provider request is dispatched, and tool terminals are cancelled.
      Evidence: `pending_steer_send_now_test.dart` "Stop during preflight
      cancels the whole turn without another dispatch" (turn cancelled, zero
      provider calls after Stop, session idle; red when Stop's runner and scope
      cancellation is removed). A turn runs no tool while its preflight
      compaction runs, so the tool-terminal cancellation is the existing
      `parallel_tool_completion_event_test.dart` "parallel Stop during
      settlement leaves no post-Stop checkpoint, event, or history mutation".
- [x] Queued messages (reworded 2026-12-23 to the observed rule): a message
      queued during manual compaction is held, not sent; Stop cancels that queued
      row and returns its text to the composer; a message sent after Stop runs
      once.
      Evidence: 222d row 2 live (queued box held QUEUE_A, no request while held,
      text back after Stop, one send); 222d row 4 live (queue during a turn drains
      once). The 222 study confirmed this is the product rule.
- [x] Reload and reconnect: the cancelled tile survives history hydration.
      Evidence: 222b second half (after `sanad-dev reload client` the cancelled
      tile persisted); 222d row 3 re-opened the conversation with the same tiles.
- [x] Restart mid-compaction: startup reports interrupted work and the snapshot
      is idle, including a session with queued rows.
      Evidence: 222d row 7 live (interrupted failure tile, queued box kept, the
      resumed turn ran); 619b1r tests `session_restart_checkpoint_test.dart` and
      `compaction_restart_persistence_test.dart` (reopen converts a started row
      to interrupted failure).
- [x] Migration: open a copy of a legacy Test Home database; every row survives
      and `cancelled` is accepted.
      Evidence: test-proven, not live: `agent_state_schema_snapshot_test.dart`
      ("each legacy fixture migrates to the pinned snapshot", "fresh and migrated
      databases accept the raw cancelled status") and
      `compaction_boundary_repository_test.dart` (migration creates the
      compaction table and history revision column).
- [x] CLI: `sanad compact` reports completed, failed and cancelled outcomes.
      Evidence: test-proven, not live: `session_command_test.dart` ("settles a
      completed compaction with exit 0", "settles a failed compaction with exit
      1", "settles a cancelled compaction as a distinct non-success").
- [x] Extend `agent/e2e_test/context_compaction_daemon_e2e_test.dart` for the
      provider payload and dispatch-count evidence of the Send now steps below,
      and record the live matrix in `docs/qa_maintenance/context_compaction_qa.md`.
      Evidence: F.53.12 (Send now dispatching the promoted steer once) is in the
      daemon E2E; the matrix is in the QA page.
- [x] **Main acceptance (Send now); retain the existing independent Stop cases
      above.** On an isolated Test Home with a deterministic provider fixture:
      1. Seed an eligible boundary and enough history for soft preflight pressure
         while an ordinary request fits. Hold the summary in the fixture after the
         started tile appears. Queue an explicit FIFO message; send a unique steer
         A (optionally with a sibling or attachment). Verify a real pending row and
         a visible Send now, and that the held summary excludes A.
      2. Click once and never press Stop. Verify one cancelled compaction tile, the
         old turn interrupted with no subsequent dispatch, queue intact (222d
         row 3: FIFO B ran after release; the composer draft is not asserted),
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
      Evidence (2026-12-23): 222d rows 1 and 3 and 222c row 1b prove items 1 and
      3 (pending row with Send now, held summary excludes A, FIFO answered after
      release, passive settlement), and 222a rows 2, 4 and 5 prove the root row,
      the idle variant and hard overflow.
- [x] **Skew direction 1, new Client + old Agent:** one dispatch, no special
      toast, no synthetic Stop, old events and history accepted.
      Live after landing, not required (2026-12-23): `compact_command_dispatch_test.dart`
      ("an old-Agent compact reply is one dispatch with no special toast and no
      synthetic Stop") and `compaction_event_mapper_test.dart` (a failed payload
      without `operation_status` stays an error terminal; an unknown additive
      status is ignored, not fatal).
- [x] **Skew direction 2, old Client + new Agent:** the old Client shows a
      terminal failed tile for a cancelled compaction. If no old Client build
      exists in the Test environment, record the live gap explicitly and cite
      the automated skew tests.
      Live after landing, not required (2026-12-23); the live gap is recorded in
      the QA page. Cited: `compaction_wire_handoff_test.dart` ("the legacy status
      field keeps an old Client on the failed tile") and
      `compaction_lifecycle_broadcaster_test.dart` ("a cancelled terminal keeps
      the legacy failed projection").
- [x] Record exact commands, results, skipped coverage and residual limitations
      in this task file's evidence section.
      Evidence: the Evidence section above.
- [x] **Commit:** `test(619d): record live compaction acceptance`.

### G4 — Delivery

- [x] Update this task and the plan status; every acceptance box has evidence.
- [-] **Tracker mode (card 234), replaces the "Local mode" text:** the plan
      lands on local `main` and reaches GitHub in a batch pull request; this
      worktree pushes nothing.
- [x] Move only this file and the parent (2026-12-23):
      `git mv docs/plans/tasks/619d-...md docs/plans/tasks/done/619d-...md` and
      `git mv docs/plans/619-context-compaction-first-class-operation.md
      docs/plans/done/`, then update both entries in `docs/llms.txt`.
- [x] **Commit:** `docs(619): deliver the compaction lifecycle`.

## Evidence (619d live acceptance)

Runs on Test Home TH3 with the merged plan branch, driver-enabled, from the
Test Home worktree (fixture on port 58999): 222a (Send now, hard overflow),
222b (Send now, cancelled tile, Arabic, reload), 222c (completed manual tile,
automatic settlement, idle Stop, 429 manual/automatic, real-provider no-op),
222d (Send now, queue during compaction, FIFO after release, queue during a
turn, restart with a queued row, Arabic tiles, real-provider compaction).
Commands: the QA page's matrix setup (`sanad-dev ui ...`, the detached
`tool/scripted_provider.dart` fixture, one `sanad-dev restart agent` for the
restart row). Skipped: the skew rows, the wait banner/Change provider row, the
0.2 s Stop window, and live migration/CLI copies. Residual limitations: the
inflated automatic estimate (card 339) and the F.53.3 fork order (also on
`main`); the run reports stay outside the repository.

## Acceptance criteria

- [x] Manual compaction on an idle conversation shows the tile, active state and
      Stop; Stop yields a distinct cancelled terminal and the conversation
      returns idle.
      Evidence: 222c row 2 live.
- [x] Automatic/overflow Stop cancels the whole turn and no further model
      request is dispatched; queued messages captured by Stop are cancelled.
      Evidence: `pending_steer_send_now_test.dart` "Stop during preflight
      cancels the whole turn without another dispatch"; 222d row 2 for the
      captured queue.
- [x] No compaction-specific toast, pending notice or result settlement remains
      in the new Client; a manual compaction's provider wait uses the existing
      banner and both actions target that compaction, never a turn's recovery.
      Evidence: test-proven, not live: `compact_command_dispatch_test.dart`,
      `device_conversation_commands_test.dart`,
      `compaction_queue_integration_test.dart` (wait banner target) and
      `sanad_bridge_provider_test.dart`.
- [x] The tile keeps its started/completed/failed shape; cancelled is distinct;
      an old Client sees a terminal failed tile.
      Evidence: `compaction_event_tile_test.dart`,
      `compaction_event_mapper_test.dart` and `compaction_wire_handoff_test.dart`
      (old Client keeps the failed tile); live tiles in 222c/222d.
- [x] The model-facing tool list is unchanged.
      Evidence (2026-12-23): `git diff --stat main...HEAD -- agent/lib/tool
      agent/lib/capabilities` is empty and `git diff main...HEAD -- agent/lib`
      adds or removes no `ToolSchema(` or `registerTool(` line: no tool added or
      changed.
- [x] Migration preserves existing rows and restart recovery still classifies
      orphaned work as interrupted.
      Evidence: `agent_state_schema_snapshot_test.dart` (migration); 222d row 7
      live (restart reports interrupted) and
      `compaction_restart_persistence_test.dart`.
- [x] **Reworded 2026-12-22 (card 234):** every Agent test file and every
      Client suite run with the batch pull request, not locally. Locally the
      plan's affected tests ran (65 files, 64 pass, F.53.3 pre-existing).

## Definition of Done

- [x] Agent and Client analyzers pass (merge report); the full delivery gate
      runs with the batch pull request (card 234) and live acceptance is
      recorded in the QA page and the evidence section.
- [x] QA runbook updated; documentation gaps closed or recorded.
      Evidence: QA page known gaps and live gaps; plan and task status fixed.
- [x] No unrelated behaviour changed; no secrets or personal data in docs or
      logs.
      Evidence: documentation-only change; no product code touched.
- [x] Plan and task status updated; the plan lands on local `main` and reaches
      GitHub in a batch pull request (card 234); this task and the parent are
      moved to their done folders with `docs/llms.txt` updated.
- [-] Screenshot evidence from 619c attached to the card before owner review
      (coordinator tracker write; no tracker write in this branch).

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | 6982859f-48cb-4025-9821-1326b7d332bf/subq-savant-1.4-free (terminal) | 40.7 | 4.4 | provider limit or slowness, rework round, unclassified | 2 attempts; route terminal-only; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; route terminal-only; provider limit or slowness 2m; rework round 0.3m; unclassified 2.1m |
| merge | 411a17e1-393e-4c59-b1fa-88575db044ed/subq-savant-1.4-free (terminal) | 46.4 | 2.8 | provider limit or slowness, unclassified | cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; route terminal-only; provider limit or slowness 1.8m; unclassified 1.1m |

Estimate vs actual: time 180m vs 99.5m wall; lines 300 vs 658; weight 3 vs 5; review rounds 0
