---
title: "619b: Session active state, Stop, queue interaction, and cancelled wire event"
status: "planned"
current_gate: "Not started"
remaining_estimate: "100%"
priority: "high"
parent_plan: docs/plans/619-context-compaction-first-class-operation.md
depends_on: "619a"
---

# 619b — Session Active State, Stop, Queue, and Protocol (Integration Gate)

## Goal

Make an active compaction a first-class session operation: the session execution
snapshot reports active state from the shared operation, Stop cancels a manual
compaction and cancels the whole turn during automatic compaction, queued input
keeps today's Stop behaviour, and the wire publishes a backwards-compatible
`cancelled` outcome.

**This task is the integration gate.** It must include the protocol changes
(`operation` envelope, `context_compaction.cancelled`, compatibility) and must not
merge as a daemon-only change that leaves the client relying on removed
compaction-only responses. 619c lands with or after this task.

## Locked decisions and scope

- Shared active state and Stop come from the operation lifecycle, not from a
  compaction-specific barrier.
- Stop during automatic/overflow compaction cancels the whole turn, like stopping
  a tool; a manual compaction's Stop cancels the compaction.
- Queued messages are cancelled on Stop as today; steering and queue semantics
  during a turn are unchanged.
- Compaction origin is `uiCommand` (manual) or `engineThreshold` (auto/overflow),
  never a model tool call.
- The model tool list and compaction threshold/summarisation are untouched.
- Preflight compaction before a model request is an operation inside the turn's
  active run; it does not become a model tool.

## Gates

### G0 — Active state derivation

- [ ] Extend the execution snapshot with optional operation identity/kind/origin
      and derive active state with precedence active work item → active
      operation → queued → idle.
- [ ] Recompute and publish the snapshot atomically with operation claim and
      terminal transitions; a standalone manual compaction yields `running` with
      no work item; an in-turn compaction keeps the turn's owner identity.
- [ ] Replace the compaction barrier with active-operation queries for queue
      admission and draining; remove the separate compaction-owner map.

### G1 — Stop and queue semantics

- [ ] Route Stop through the shared cancellation entry point: standalone manual
      compaction cancels itself; an operation owned by a live run cancels the
      whole turn.
- [ ] Terminalize executing tools as cancelled on Stop, clear pre-existing queued
      and suspended work as today, and preserve messages arriving after
      synchronous invalidation as queued.
- [ ] Ensure `session.compact` admission returns accepted/no-op/busy before
      summarisation and never resends; no compaction-specific cancel command is
      added.

### G2 — Protocol and compatibility

- [ ] Add `context_compaction.cancelled` and the additive `operation` envelope to
      tool and compaction events; keep existing event names and required fields.
- [ ] Document and test old-daemon/new-client and new-daemon/old-client skew: old
      clients ignore additive fields and the cancelled event without crashing;
      new clients accept old payloads without the envelope.
- [ ] Publish cancelled operations in history hydration so a reload keeps the
      same terminal result and tile.

### G3 — Verification

- [ ] Focused daemon tests: manual compaction active state + Stop, cancelled
      terminal, automatic Stop cancels the turn and tools, queue cancellation,
      no second operation on re-entrant request, preflight/overflow attribution.
- [ ] Protocol tests assert existing event names and payload fields remain valid.

## Acceptance criteria

- [ ] On an idle session, `/compact` publishes a running execution snapshot with
      operation kind/origin and no work item; the client can show active state and
      Stop from that snapshot alone.
- [ ] Stop during manual compaction commits a `cancelled` operation, returns the
      session to idle, creates no boundary or summary, and keeps the prior
      boundary eligible.
- [ ] Stop during automatic/overflow compaction cancels the whole turn; no further
      model request is dispatched and queued work is cancelled as today.
- [ ] Messages queued during manual compaction remain excluded from the frozen
      summary snapshot and are cancelled on Stop if captured before invalidation.
- [ ] A second compaction request during an active one creates no second row and
      is rejected as in progress; compaction cannot re-enter itself.
- [ ] Existing `tool_use`/`tool_result` and `context_compaction.started|completed|failed`
      payloads stay valid for old clients; the new cancelled event is additive.

## Definition of Done

- [ ] `fvm dart analyze` in `agent/` passes; focused session/orchestrator/queue/
      protocol tests and the full fast suite for shared engine surfaces pass.
- [ ] `docs/technical/context_compaction.md` and protocol documentation updated
      for active state, Stop, queue, and the cancelled event.
- [ ] No source change outside the task scope; no unrelated tool behavior change.
- [ ] Live verification is recorded in 619d; no runtime was restarted in this task.
