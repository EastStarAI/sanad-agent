---
title: "619d: Documentation, QA runbook, and real-daemon end-to-end verification"
status: "planned"
current_gate: "Not started"
remaining_estimate: "100%"
priority: "high"
parent_plan: docs/plans/619-context-compaction-first-class-operation.md
depends_on: "619b, 619c"
---

# 619d — Documentation and Live Verification

## Goal

Close the contract and operational record for the shared operation lifecycle and
prove the user-visible outcomes against a real daemon-backed Client.

## Locked decisions and scope

- Verify the locked outcomes: active state and Stop during manual compaction,
  cancelled as a distinct terminal outcome, automatic Stop cancels the turn,
  queued messages cancelled on Stop, no compaction-specific toasts, tile shape
  preserved, model tool list unchanged.
- Documentation updates stay in owning pages; do not duplicate task-level
  implementation contracts or revive retired behavior.
- Live verification uses a real isolated test Home/runtime; never the user's real
  Home or configured provider for destructive checks.
- No product behavior change beyond fixes justified by failing verification.

## Gates

### G0 — Documentation

- [ ] Update `docs/technical/context_compaction.md` for the shared operation
      lifecycle, cancelled state, Stop, queue interaction, and origin rules.
- [ ] Update protocol documentation for the additive operation envelope and
      `context_compaction.cancelled` with compatibility behavior.
- [ ] Update client feature documentation and remaining-string/UX documentation
      where the removed toasts and kept tile changed the contract.
- [ ] Update `docs/qa_maintenance/context_compaction_qa.md` with the new
      verification matrix.

### G1 — Automated verification

- [ ] Run agent and client analyzers and focused tests for the changed owners.
- [ ] Run the full fast suite for the shared engine/protocol surfaces.
- [ ] Run real-daemon backed E2E covering: manual compaction starts active and
      offers Stop; Stop commits cancelled and leaves previous context intact;
      automatic/overflow compaction Stop cancels the whole turn; queued messages
      are cancelled; cancelled tile survives reload; migration from legacy
      schema; old/new protocol compatibility.
- [ ] Assert schema migration preserves existing compaction rows and startup
      recovery still reports interrupted work correctly.

### G2 — Live acceptance and evidence

- [ ] Exercise the real Client with an isolated runtime: `/compact` on idle
      conversation, active state and Stop visible, cancel tile distinct, then
      `/compact` to completion and verify tile/details unchanged; verify no
      compaction-specific toasts appear on slow/failed/busy/no-op paths.
- [ ] Record exact commands, results, skipped coverage, and any residual
      limitation in the plan/task evidence.

## Acceptance criteria

- [ ] Manual compaction on an idle conversation shows the compaction tile, active
      conversation state, and Stop; Stop yields a distinct cancelled terminal
      tile and the conversation returns idle.
- [ ] Automatic/overflow compaction Stop cancels the whole turn and no further
      model request is dispatched; queued messages are cancelled on Stop.
- [ ] No compaction-specific toast, pending notice, or result settlement remains
      in the client.
- [ ] The compaction tile keeps its current started/completed/failed shape and
      labels; cancelled is visibly distinct.
- [ ] The model-facing tool list is unchanged and the summary request cannot
      dispatch a tool call.
- [ ] Existing tool and compaction event names remain valid; old clients and old
      history still load without crashing.
- [ ] Migration preserves existing rows and restart recovery still classifies
      orphaned work as interrupted.

## Definition of Done

- [ ] Agent and client analyzers pass; focused and full-fast suites pass; E2E and
      live acceptance results are recorded with exact commands.
- [ ] Owning documentation and QA runbook are updated in the same change.
- [ ] No unrelated behavior changed; no secrets or personal data in docs or logs.
- [ ] The plan/task status and evidence are updated; live checks were isolated
      from the primary Home and runtime.
