---
title: "619b1s: Send now during compaction — three-case admission, interruption and durable promotion"
status: "done"
current_gate: "G6"
remaining_estimate: "0%"
priority: "high"
parent_plan: docs/plans/619-context-compaction-first-class-operation.md
depends_on: "619b1 (with #63 and #212 in the baseline)"
base_branch: plan/619-compaction-first-class-operation
merge_into: plan/619-compaction-first-class-operation
size: L
weight: 5
estimate_time: "5h"
estimate_lines: 750
estimate_rationale: "L by files touched, weight 5 by one async bounded child across three origins plus the durable promotion transaction. Lines cover about 240 production lines (owner exposure, three admission cases, interruption and promotion handoff, marker stamp) and about 510 test lines (tool parity, three origins, admission wait, manual passive/click/Stop races, FIFO, attachments, stale target, completion-first, storage failure)."
---

# 619b1s — Send Now and Durable Handoff

## Goal

Make Send now during a compaction deliver the user's steer like it does during a
tool: interrupt the compaction's turn (or the exact manual reservation), promote
every still-pending steering row into one fresh batch that runs ahead of ordinary
FIFO, continue the conversation, and never bounce straight back into the
compaction that was just cancelled.

## Owner decision

> While a compaction runs, a steer message appears in the conversation with its
> Send now button. Send now cancels the compaction, puts the message into the
> context and continues the conversation, like any tool.

## Current behavior at head (repository-relative)

- **Tools.** `agent/lib/interfaces/runtime/session_input_classifier.dart:40-107`
  and `session_steer_admission_coordinator.dart:60-89,118-201`: actionable Auto
  input on the live steerable owner becomes a durable pending row tagged with
  its run/generation and buffered for a safe delivery point.
  `client/lib/features/conversations/presentation/widgets/user_message_tile.dart:157-165,339-353`
  renders the pending row and the capability-gated Send now;
  `client/lib/features/conversations/presentation/bloc/session_intervention_coordinator.dart:268-295`
  and `agent/lib/interfaces/platforms/sanad_gateway/handlers/session_pending_steer_send_now_command_handler.dart:25-63`
  send one id-only intent, with no optimistic mutation, text resend or Stop.
  **Keep this exact Client path.**
- **Automatic preflight.** A steerable parent `ActiveRun` already admits the
  pending row while preflight awaits
  (`agent/lib/interfaces/runtime/session_run_orchestrator.dart:718-790`;
  `agent/lib/engine/runtime/runner_context_projector.dart:95-124`).
- **Overflow.** Overflow runs under the same turn after a provider context
  rejection (`agent/lib/engine/runtime/runner_recovery_coordinator.dart:484-573`);
  pending admission uses the same live-owner checks.
- **Manual `/compact`.** There is no `ActiveRun`: ordinary Auto Send queues
  behind the in-memory barrier, `steer_only` rejects, and queued→steer is stale;
  the barrier starts only after preparation
  (`agent/lib/interfaces/runtime/session_compact_admission.dart:44-114,140-183`,
  `session_run_orchestrator.dart:640-663,733-793`, classifier `:90-107`).

## Exact rules

All of these reuse the existing classifier, admission, interruption and promotion
owners. No new pending table and no new pending command.

### Automatic preflight and overflow

- Send now interrupts the old turn exactly as during a tool, including its
  compaction via the borrowed run scope; the old turn never dispatches or
  resumes.
- Run the existing durable promotion: every still-pending sibling in receipt
  order becomes its own canonical root user row with its original
  request/message identity and attachments; one fresh batch turn/work item/run
  owned by the **first pending row** (not the click request and not the cancelled
  run) goes ahead of ordinary FIFO.
- No queue purge, stop-draft capture or composer change.
- During a provider-admission wait, admit for an exact, still-live owner when
  the wait belongs to the operation being interrupted: the parent turn's
  request/run for preflight and overflow, the reservation's compaction id for a
  manual `/compact`. Compare the notice's owner fields; never wake, abort or
  promote from a generic waiting/parked turn or from another owner's notice.
  Keep #212's owner and fence.
- **Overflow is identical**, and also cancels overflow recovery and its parent;
  never retry that parent. Promoted roots stay in history even if the new request
  cannot fit. No truncate/drop, false success, implicit route change, or
  immediate repeat of the cancelled compaction.

### Manual `/compact`

- A live manual reservation **can own pending steers**, but is never a turn or
  failed-turn replacement target.
- Reuse its existing compaction id/scope identity and generation for the durable
  pending row (`agent/lib/evolution/db/runtime/pending_input_repository.dart:18-59`);
  no fake runner or work item.
- Auto/explicit steer of an eligible message can reserve; explicit FIFO stays
  FIFO; steer-only still rejects without an eligible owner.
- Send now cancels only that exact manual reservation, then uses the same
  existing promotion to create the first real turn ahead of FIFO; there is no old
  turn or tool terminal to invent.
- Keep queued→steer on the existing owner-checked mutation if exposed; do not
  remove or re-send the queued text on the Client.

### No click, manual handoff

On normal terminal settlement, hand off only that reservation's pending rows,
once, as ordinary roots in an admitted fresh batch ahead of later work at its
normal FIFO position (no Send-now priority leap over older FIFO). Reuse the
durable batch/root/attachment commit and queue claim; no fake Send now command,
receipt or stopped event. Exclude them from compaction input and provider
context until their batch dispatch. Serialize settlement with click/Stop:
passive delivery wins → no second dispatch; actual Stop captures pending rows
through existing recovery, not passive handoff; a DB failure leaves pending
recoverable, never acknowledged as delivered.

### Races (all three origins)

Precheck duplicate/stale/terminal target before interruption; receipt retries do
not touch a newer owner. Once valid, invalidate synchronously on the shared
chain and settle cancellation using 619a's started-row fence before reporting
promotion or dispatch; if the boundary committed first, keep it and never report
it cancelled. If delivery already won before interruption, return
`alreadyDelivered`. If promotion fails after interruption, preserve retryable
pending rows and use the existing finalization, not a full Stop or a successful
receipt. No manual passive handoff or queue drain between interruption and
promotion.

### Promoted-batch marker

Only when Send now wins cancellation of a compaction, stamp **one** daemon-owned
flag on the exact promoted work payload using its existing durable metadata
(the exact key is `compaction_cancel_promoted`, a boolean); carry it through
claim/restore to the first ordinary model step. 619b1p consumes it to bypass
preflight and overflow compaction for that step. No session-wide cooldown,
failed-compaction notice, threshold change or new wire/DB field. Do not trust a
Client-supplied marker or stash one on the old runner. Apply it to manual-origin
promotion too if it would immediately enter automatic compaction. Unrelated Send
now during tools behaves as before.

## Reference map at head (repository-relative)

- `agent/lib/interfaces/runtime/session_input_classifier.dart:40-107`
- `agent/lib/interfaces/runtime/session_steer_admission_coordinator.dart:60-89,118-201`
- `agent/lib/interfaces/runtime/session_stop_coordinator.dart:150-229`
- `agent/lib/interfaces/runtime/session_send_now_coordinator.dart:59-72,105-179,190-227,230-277,280-300`
- `agent/lib/evolution/db/runtime/pending_steer_send_now_coordinator.dart:144-305`
  (`precheck`, `promote`, `finalizeInterruption`) and `:399-695` (the durable
  root/attachment batch commit inside `_promoteInTransaction`)
- `agent/lib/evolution/db/runtime/pending_input_repository.dart:18-59,637-675`
- `agent/lib/engine/runtime/runner_context_projector.dart:95-124`
- `agent/lib/engine/runtime/runner_stream_coordinator.dart:394-409,691-696,786-801`
- `agent/lib/engine/runtime/steer_coordinator.dart:102-125,159-172,178-255`
- `agent/lib/interfaces/runtime/session_run_orchestrator.dart:718-790`
- `agent/lib/interfaces/runtime/session_recovery_send_router.dart:36-60`
- `agent/lib/engine/runtime/runner_recovery_coordinator.dart:484-573`

## Gates

Each gate is one commit. Write the named tests first and confirm they fail for
the expected reason before implementing.

### G1 — Baseline

- [x] Merge the current `main` and the 619b1 result into the task branch; record
      the owner-identity/release seam, the classifier outcomes and the promotion
      API from `pending_steer_send_now_coordinator.dart`.
- [x] Run unchanged `agent/test/interfaces/runtime/pending_steer_send_now_test.dart`,
      `steer_only_admission_test.dart` and
      `agent/test/evolution/pending_steer_send_now_coordinator_test.dart`; record
      the green baseline. No 619-specific red case in this commit.
- [x] **Commit:** `chore(619b1s): sync the Send now ownership baseline`.

### G2 — Preflight and admission-wait Send now

- [x] **Red:** extend the three test files with tool parity and the preflight
      origin: Send now during a preflight compaction interrupts the turn, never
      resumes or dispatches it, promotes all pending siblings in receipt order
      with original identities, and starts one batch owned by the first pending
      row ahead of older FIFO; later Sends stay queued. Add the admission-wait
      case: admitted only for an exact live owner whose notice matches (parent
      turn for preflight/overflow, compaction id for manual), rejected for a
      generic waiting/parked turn and for a notice owned by another operation,
      with that notice left untouched. They fail today for the non-tool
      origins.
- [x] **Implement:** the preflight and admission-wait rules using the existing
      classifier, interruption and promotion owners.
- [x] **Green:** all three files pass.
- [x] **Commit:** `feat(619b1s): interrupt and promote on preflight Send now`.

### G3 — Overflow Send now

- [x] **Red:** extend the three test files with the overflow origin: identical
      interruption and promotion, overflow recovery and its parent cancelled and
      never retried, promoted roots kept when the new request cannot fit, no
      repeat of the cancelled compaction. It fails today.
- [x] **Implement:** reuse the G2 path for overflow with the parent-cancel rule.
- [x] **Green:** all three files pass, plus
      `agent/test/engine/runtime/compaction_overflow_recovery_test.dart`.
- [x] **Commit:** `feat(619b1s): interrupt and promote on overflow Send now`.

### G4 — Manual click, passive handoff and races

- [x] **Red:** extend the three test files with: a manual pending row owned by
      the reservation's id/generation; click cancels only that reservation and
      promotes ahead of FIFO; passive settlement hands off at the normal FIFO
      position with no priority leap; click/Stop/passive races (passive wins → no
      second dispatch; Stop captures through recovery); attachments and receipt
      replay; stale target; completion-first (boundary kept, never reported
      cancelled); promotion and storage failure (pending recoverable, not
      delivered). It fails today because the manual reservation owns no steers.
- [x] **Implement:** the manual ownership, click, passive handoff and race rules.
- [x] **Green:** all three files pass.
- [x] **Commit:** `feat(619b1s): hand off manual pending steers durably`.

### G5 — Winning provenance and promoted-batch marker

- [x] **Red:** extend
      `agent/test/evolution/pending_steer_send_now_coordinator_test.dart` and
      `agent/test/interfaces/runtime/pending_steer_send_now_test.dart`: the batch
      records the exact winning cancellation provenance, the marker is stamped
      once on the exact promoted payload and not on the old runner, a replay does
      not stamp twice, and a tool-origin Send now stays unmarked. Verify in the
      session integration case that the marker survives queue claim and restore.
      It fails because no marker exists.
- [x] **Implement:** pass the provenance and stamp the marker from the committed
      cancellation result only.
- [x] **Green:** both files pass.
- [x] **Commit:** `feat(619b1s): stamp the promoted batch for continuation`.

### G6 — Documentation, verification, archive

- [x] Update `docs/technical/context_compaction.md` and the owning
      `agent/lib/interfaces/runtime/AGENTS.md` only where a durable contract
      changed (manual owner can own steers, promotion handoff, marker).
- [x] `fvm dart analyze` in `agent/` passes (bounded output, exit status kept);
      run every focused file above through `sanad-dev test -- <file>...`.
- [x] Archive this file: `git mv docs/plans/tasks/619b1s-...md
      docs/plans/tasks/done/619b1s-...md` and add its entry to `docs/llms.txt`.
- [x] **Commit:** `docs(619b1s): close the Send now handoff and archive the task`.

## Acceptance criteria

- [x] Send now during a preflight, overflow or manual compaction delivers the steer and continues the conversation without repeating the cancelled compaction.
- [x] Every still-pending sibling is promoted once, in receipt order, with original identity and attachments, in one batch owned by the first pending row.
- [x] Older FIFO work is not purged and later Sends are not lost; a passive handoff does not leap over it.
- [x] The boundary race has one winner: a committed boundary is kept and never reported cancelled; otherwise the compaction is cancelled before promotion.
- [x] A stale/duplicate/terminal target is rejected before interruption and does not touch a newer owner.
- [x] Promotion or storage failure leaves the pending rows retryable, never acknowledged (`storage failure rolls back everything and stays retryable`).
- [x] The marker exists only on a Send-now-won compaction promotion, once, daemon-owned.
- [x] No new pending table, command, wire field or DB field.

## Definition of Done

- [x] Analyzer and the focused tests named above pass; the owning guard suite passes.
- [x] Owning documentation updated; no Client change (619c owns the button).
- [x] Size ratchet passes; no unrelated change.
- [x] Committed on the task branch, merged into the plan branch after review; no runtime restarted or switched (live acceptance is 619d).

## Round 3
- Merged the plan branch (619b1 final, 619b1w, 619b2, main) and repaired the two exposed regressions: the orchestrator size ratchet (moved the barrier test seam into the reservation owner) and an ordinary message steered into a waiting turn (only an explicit steer may target an owned wait).
- Deleted the duplicate `PromotedSteerBatch`; the passive handoff now returns the existing promotion commit.
- Net production lines against the plan branch: 291, above the 220 ceiling; the remaining pieces and why each is needed are in the REPORT.
- [x] This file moved to `docs/plans/tasks/done/` and indexed in `docs/llms.txt`.

## Round 4
- Kept the reviewer's commit 9f88a94a and applied the cuts: one `admit()` with a nullable run replaces `admitUnderOwner()`, restoring the existing-work-item check, `last_user_message_at`, and the restart-draining guard; one promoted-batch publisher is shared by `_publishPromoted` and `handOffManualPending`; the Stop coordinator's manual abort block is replaced by `settleManualOwner` after `requestStop`, and `_ownsCompactionNotice` is gone (the reservation answers `ownsNotice`).
- Findings 4-5: the Send-now marker reads the started row's final status after the interrupt; only `cancelled` or `started` marks, a `completed` boundary is kept and is never reported cancelled.
- Finding 6: a failed handoff or promote leaves the rows pending and Send now accepts them again; the Stop-without-recovery-owner case stays open because `RuntimeStateCleanup` does not touch `session_pending_steers`.
- The queue test `a projection throw on release still drains the queued Send once` states its Send as explicit FIFO, because an Auto Send under the live manual owner is a pending steer under the merged contract; an explicit steer may still target the reservation before it claims, an ordinary message only after.
- Net production lines against the plan branch: 246 (369+/123-), above the 230 ceiling. Kept above the ceiling: the private `_result` backer (a nullable result would touch 40+ test call sites), `ManualCompactionReservation.debugBarrier` (moving it into tests would edit ~20 call sites across 10 files and threaten the 1299-line orchestrator ratchet), and the manual-owner admission machinery the two reviews require.
- Verification: analyzer clean; affected agent tests and guards green (see the REPORT for durations).

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | 6982859f-48cb-4025-9821-1326b7d332bf/subq-savant-1.4-free (terminal) | 102.9 | 59.8 | seat wait, rework round, unclassified | 4 attempts; route terminal-only; seat wait 10.3m; rework round 47.5m; unclassified 2.1m |
| reviewer r1 [review-224-send-now] | 411a17e1-393e-4c59-b1fa-88575db044ed/deepseek-v4.1-flash (terminal) | 13.0 | 13.9 | seat wait | route terminal-only |
| reviewer r2 [review-224-send-now] | 411a17e1-393e-4c59-b1fa-88575db044ed/deepseek-v4.1-flash (terminal) | 11.6 | 26.1 | seat wait, rework round | route terminal-only; seat wait 0.2m; rework round 25.8m |
| agy | gemini-helium-high (terminal) | 2.4 | 15.3 | seat wait | route terminal-only |
| agy | gemini-helium-high (terminal) | 2.1 | 3.1 | seat wait | route terminal-only |

Estimate vs actual: time 300m vs 174.8m wall; lines 750 vs 1483; weight 5 vs -; review rounds 2
