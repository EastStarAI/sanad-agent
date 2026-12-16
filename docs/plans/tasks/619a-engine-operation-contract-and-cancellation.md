---
title: "619a: Shared engine operation contract, cancelled state, and cancellation entry point"
status: "planned"
current_gate: "Not started"
remaining_estimate: "100%"
priority: "high"
parent_plan: docs/plans/619-context-compaction-first-class-operation.md
depends_on: "none"
---

# 619a — Shared Engine Operation Contract and Cancellation

## Goal

Introduce one engine-level operation contract that tools and compaction both
realise, add a `cancelled` terminal state and one cancellation entry point, and
migrate compaction persistence to record a cancelled outcome without changing
model-facing tool behaviour.

## Locked decisions and scope

- One shared operation lifecycle: identity, `running | completed | failed | cancelled`
  states, events, durable record, and cancellation entry point.
- Compaction keeps only two differences: its visual tile and its origin
  (`uiCommand` or `engineThreshold`). It is never a model tool.
- Compaction persistence: extend `session_compaction_operations` with a
  `cancelled` status and nullable owner identity columns; preserve existing rows.
- Tools keep their existing canonical message/checkpoint durable record and
  `tool_use`/`tool_result` wire shape; the shared contract is an adapter, not a
  new tool table.
- Cancellation is invalidated synchronously and joins bounded cleanup through
  the existing cancellation scope semantics.
- No threshold, summarisation, tool catalog, permission, or MCP changes.

## Gates

### G0 — Contract and compatibility boundaries

- [ ] Define the shared operation identity, kind, origin, status, lifecycle event,
      and durable record contract in the engine runtime, with adapters for tool
      and compaction records.
- [ ] Define the additive `operation` envelope and preserve existing tool and
      compaction event names; identify old/new producer-consumer fallbacks.
- [ ] Audit every cancellation and terminal-transition caller before changing
      signatures.

### G1 — Cancellation and cancelled state

- [ ] Add the `cancelled` terminal compaction status and outcome, with record
      assertions forbidding summary, metrics, or failure reason on cancelled.
- [ ] Add one engine operation cancellation entry point that invalidates an
      operation-scoped cancellation scope and maps transport cancellation to
      `cancelled`.
- [ ] Check cancellation before each summarisation pass and before activation;
      ensure a late response cannot activate a boundary after cancellation.
- [ ] Keep startup recovery mapping orphaned `started` rows to
      `failed/interrupted`, not `cancelled`.

### G2 — Persistence migration

- [ ] Migrate the compaction table to allow `cancelled` and store nullable owner
      identity (`run_id`, `turn_id`, `model_step_id`, `owner_generation`) with
      existing rows preserved unchanged.
- [ ] Cover migration from the pre-change schema and verify no existing row
      changes terminal status or summary/metrics.

### G3 — Verification

- [ ] Focused tests cover cancel-before-pass, cancel-before-activation,
      cancel-versus-activation race (exactly one commits), identity/status
      validation, tool adapter output, and schema migration.
- [ ] Assert the model-facing tool schema/payload list is unchanged.

## Acceptance criteria

- [ ] A compaction operation can terminate as `cancelled`, distinct from `failed`
      and `completed`, with no new boundary, summary, or projection revision.
- [ ] Cancellation and activation cannot both commit; the loser is rejected by
      the existing revision/persistence fences.
- [ ] Existing compaction rows survive migration with identical fields, and the
      unique-started invariant remains enforced.
- [ ] Old compaction and tool event payloads remain valid; additive operation
      fields are optional for consumers.
- [ ] No operation contract field enters the provider wire request or the model
      tool list.

## Definition of Done

- [ ] `fvm dart analyze` in `agent/` passes; focused engine, repository, and
      migration tests pass.
- [ ] Updated owning technical design (`docs/technical/context_compaction.md`)
      for the shared contract and cancelled state; contract updates only where a
      durable law changed.
- [ ] Size-ratchet guard passes; no source, test, CI, or unrelated change outside
      the task scope.
- [ ] No runtime was restarted or switched; live verification is 619d.
