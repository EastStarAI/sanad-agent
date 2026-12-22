---
title: "619b1p: Runner continuation after a promoted batch — marker consumption, no compaction bounce, hard overflow, in-turn no-click delivery"
status: "completed"
current_gate: "Done"
remaining_estimate: "0%"
priority: "high"
parent_plan: docs/plans/619-context-compaction-first-class-operation.md
depends_on: "619b1s"
base_branch: plan/619-compaction-first-class-operation
merge_into: plan/619-compaction-first-class-operation
size: M
weight: 5
estimate_time: "3h"
estimate_lines: 420
estimate_rationale: "M by files touched, weight 5 by the model-step boundary where a wrong bypass or a second summary corrupts the turn. Lines cover about 120 production lines (marker read and expiry, hard-overflow stop, post-compaction steer commit) and about 300 test lines (payload counts, no second summary, retry/reprojection, late cancelled response)."
---

# 619b1p — Runner Continuation

## Goal

Consume the promoted-batch marker for exactly the first logical model step,
deliver a no-click steer at the right post-compaction boundary, and stop a
promoted attempt honestly on hard overflow instead of re-compacting or claiming
an answer.

## Locked decisions and scope

- Consume **only** the promoted-batch marker across its first logical step and
  apply the in-turn post-compaction steer delivery rule; block repeat summary on
  hard overflow, not on subsequent turns.
- The marker is daemon-owned, keyed `compaction_cancel_promoted`, stamped by
  619b1s on the exact promoted work payload in existing durable metadata. Never
  trust a Client-supplied marker and never stash one on the old runner.
- Existing overflow policy applies: zero auto-retry budget and no auto-failover.
  The soft threshold is not proof of hard overflow.
- No session-wide cooldown, failed-compaction notice, threshold change or new
  wire/DB field.
- No Client change (619c), no schema change, no pending-table change.

## Exact rules

### Marker consumption

Bypass preflight **and** overflow compaction for the first ordinary model step
of the promoted batch, including its retries and reprojection, and expire the
bypass at the next logical model step or turn. Unrelated Send now during tools
behaves as before. Ordinary later turns can compact again.

### Hard overflow

Dispatch the un-compacted projection once when it is not known unfit. If it is
definitively unfit or the provider rejects it, stop the promoted attempt with
the existing context-overflow failure/recovery surface and its available route
action. Leave the original boundary and the promoted message/attachments intact
so the user can choose a viable route or compact explicitly before continuing.
No automatic compaction loop and no claim that a model answered.

### No click, in-turn delivery

Do not summarize a pending steer. After the compaction settles and while the
parent is still allowed to continue, commit pending user rows through the
existing steer-delivery transaction before the next ordinary request, then
rebuild the provider projection (after overflow, before its retry). No extra
request and no fake tool row. If the attempt cannot continue, retain
pending/recovery state; Stop uses normal capture. Use
`appendPendingSteersAsUserRows`, not the after-assistant supersession variant,
and only at a valid post-compaction boundary.

## Reference map at head (repository-relative)

- `agent/lib/engine/runtime/runner_compaction_orchestrator.dart:115-130,413-419`
  and `agent/lib/engine/agent_runner.dart:318` — the per-run breaker reset.
- `agent/lib/engine/runtime/runner_recovery_coordinator.dart:131-141,242-243,494-501`
  and `agent/lib/core/provider_runtime/runtime_failure_reason.dart:128-137` —
  overflow policy and reason.
- `agent/lib/engine/runtime/runner_stream_coordinator.dart:394-409,691-696,786-801`
  — the pre-API drain and its limits.
- `agent/lib/engine/runtime/steer_coordinator.dart:102-125,159-172,178-255` —
  pending steer delivery.

## Gates

Each gate is one commit. Write the named tests first and confirm they fail for
the expected reason before implementing.

### G1 — Baseline

- [x] Merge 619b1s into the task branch; confirm the marker key
      `compaction_cancel_promoted`, its durable metadata location, and the
      claim/restore path. (Already an ancestor at 537448e8e: the marker is
      stamped at `agent/lib/evolution/db/runtime/pending_steer_send_now_coordinator.dart`
      on the promoted work item's `payload['eventMetadata']`; the queue claims
      that row and `SessionRecoveryRestorer` restores the request from the same
      payload.)
- [x] Run unchanged
      `agent/test/engine/runtime/compaction_preflight_integration_test.dart`,
      `compaction_overflow_recovery_test.dart` and
      `agent/test/engine/steer_coordinator_test.dart`; record the green
      baseline. (53 tests passed, 11.4s.)
- [x] **Commit:** `chore(619b1p): sync the promoted-batch baseline`.

### G2 — Marker consumption and no compaction bounce

- [x] **Red:** extend
      `agent/test/engine/runtime/compaction_preflight_integration_test.dart`
      and `compaction_overflow_recovery_test.dart`: the first ordinary step of
      a marked batch skips preflight and overflow compaction, including
      retries/reprojection; the bypass expires at the next logical step, which
      may compact again; an unmarked batch is unchanged; a Client-supplied
      marker is ignored. It fails because the marker is not read.
- [x] **Implement:** read the daemon marker from the claimed work payload, apply
      the bypass for exactly one logical step, and expire it.
- [x] **Green:** both files pass.
- [x] **Commit:** `feat(619b1p): continue the promoted batch without a bounce`.

### G3 — Hard overflow

- [x] **Red:** extend
      `agent/test/engine/runtime/compaction_overflow_recovery_test.dart`: the
      un-compacted projection is dispatched once when not known unfit; a
      definitive unfitness or provider rejection stops with the existing
      context-overflow surface and route action, keeps the boundary and the
      promoted message/attachments, and never fabricates an answer or loops
      back into a summary. It fails because the promoted step re-enters
      compaction. (Round 2: the same stop is covered through the real request
      path in
      `agent/test/interfaces/runtime/pending_steer_send_now_test.dart`, from
      Send now promotion to the overflowing promoted first step, instead of
      arming the orchestrator.)
- [x] **Implement:** the hard-overflow stop using the existing policy, distinct
      from the soft threshold.
- [x] **Green:** the file passes, plus
      `agent/test/engine/runtime/runner_recovery_coordinator_test.dart`.
- [x] **Commit:** `fix(619b1p): stop a promoted attempt honestly on hard overflow`.

### G4 — In-turn no-click delivery

- [x] **Red:** extend
      `agent/test/engine/steer_coordinator_test.dart` and
      `agent/test/engine/runtime/runner_stream_coordinator_test.dart`: a
      pending steer is absent from the summary payload and present exactly once
      in the first ordinary dispatch or its retry; it is committed through the
      existing steer-delivery transaction after the compaction settles and
      before that request; the projection is rebuilt after overflow before the
      retry; no extra request or fake tool row; a failed attempt retains the
      pending state; a late cancelled response never dispatches for the old run.
      It fails because the steer can wait through the next response. (Round 2:
      the steer-once, summary-absence and no-extra-request behavior is covered
      through the real request path in
      `agent/test/interfaces/runtime/pending_steer_send_now_test.dart`; the
      restore and resume bypass in
      `agent/test/interfaces/runtime/promoted_batch_resume_test.dart`.)
- [x] **Implement:** the post-compaction safe-point commit with
      `appendPendingSteersAsUserRows`.
- [x] **Green:** both files pass.
- [x] **Commit:** `feat(619b1p): deliver a no-click steer at the post-compaction boundary`.

### G5 — Documentation, verification, archive

- [x] Update `docs/technical/context_compaction.md` for the marker lifetime and
      the hard-overflow stop.
- [x] `fvm dart analyze` in `agent/` passes (bounded output, exit status kept);
      run every focused file above through `sanad-dev test -- <file>...`.
- [x] Archive this file: `git mv docs/plans/tasks/619b1p-...md
      docs/plans/tasks/done/619b1p-...md` and add its entry to `docs/llms.txt`.
- [x] **Commit:** `docs(619b1p): close the runner continuation and archive the task`.

## Acceptance criteria

- [x] A marked promoted batch runs its first ordinary step with no preflight or overflow summary, including retries, and ordinary later turns compact normally.
- [x] Hard overflow ends the promoted attempt with the existing context-overflow surface, keeps the boundary and promoted content, and makes no claim that a model answered.
- [x] A no-click steer appears once in the first ordinary payload, never in the summary, and the projection is rebuilt before the retry.
- [x] No extra model request, fake tool row or new wire/DB field is created.
- [x] A late cancelled response never dispatches for the old run.

## Definition of Done

- [x] Analyzer and the focused tests named above pass; the owning guard suite passes.
- [x] Owning documentation updated; no `AGENTS.md` change unless a durable law changed.
- [x] Size ratchet passes; no unrelated change.
- [x] Committed on the task branch, merged into the plan branch after review; no runtime restarted or switched (live acceptance is 619d).
- [x] This file moved to `docs/plans/tasks/done/` and indexed in `docs/llms.txt`.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | 6982859f-48cb-4025-9821-1326b7d332bf/subq-savant-1.4-free (terminal) | 56.5 | 22.6 | seat wait, rework round | 2 attempts; route terminal-only; seat wait 8.4m; rework round 14.2m |
| reviewer r1 [review-225-runner-continuation] | 411a17e1-393e-4c59-b1fa-88575db044ed/deepseek-v4.1-flash (terminal) | 13.4 | 0.0 | - | route terminal-only |
| reviewer r2 [review-225-runner-continuation] | 6982859f-48cb-4025-9821-1326b7d332bf/deepseek-v4.1-flash (terminal) | 6.0 | 28.6 | rework round | route changed from 411a17e1-393e-4c59-b1fa-88575db044ed/deepseek-v4.1-flash to 6982859f-48cb-4025-9821-1326b7d332bf/deepseek-v4.1-flash; route terminal-only |

Estimate vs actual: time 180m vs 85.4m wall; lines 420 vs 1116; weight 5 vs -; review rounds 2
