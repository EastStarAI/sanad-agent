---
title: "619c: Client de-specialization — shared operation lifecycle, Stop, and kept compaction tile"
status: "planned"
current_gate: "Not started"
remaining_estimate: "100%"
priority: "high"
parent_plan: docs/plans/619-context-compaction-first-class-operation.md
depends_on: "619b"
---

# 619c — Client De-Specialization

## Goal

Remove every compaction-specific client behaviour and project the shared
operation lifecycle, the shared Stop, and the existing compaction tile shape.

## Locked decisions and scope

- Delete compaction-specific toasts, pending notices, late-result settlement,
  bespoke result awaiting, separate status handling, and compaction-only merge
  rules.
- Use one shared operation status/kind/origin model and one merge policy for
  tools and compaction, including a distinct `cancelled` terminal.
- The compaction tile keeps its current centered shape, labels, and detail
  behavior; it is selected by operation kind, not by a separate event path.
- Active state and Stop come from `SessionExecutionSnapshot` and the shared
  operation envelope; no compaction-specific Stop code is added.
- Do not change the daemon protocol, threshold/summarisation, or unrelated tool
  behavior.
- Keep the generic runtime-action `/compact` entry and draft-clearing behavior;
  remove only compaction result waiting and toasts.

## Gates

### G0 — Shared client operation model and projection

- [ ] Add shared operation identity/status/kind/origin models and one shared
      operation event mapper that reads the additive envelope and supports legacy
      payloads.
- [ ] Replace compaction-specific lifecycle status, rank, history guard, and
      context-usage special branches with the generic operation merge and
      terminal rules.
- [ ] Remove `SessionCompactResult` awaiting, late-result settlement, and
      admission-only dispatch handling from the client command path.

### G1 — Remove compaction toasts and special handling

- [ ] Remove delayed/pending notices, failure toasts, no-op toasts, and the
      compaction-specific failure formatter toast paths; keep failure details in
      the tile.
- [ ] Remove compaction-only localization keys used by removed toasts
      (English source and Arabic counterpart).
- [ ] Make `/compact` dispatch generic operation admission only; admission
      failures use existing generic command feedback.

### G2 — Keep the tile and shared Stop

- [ ] Select the existing compaction tile by operation kind from the shared
      lifecycle; render `cancelled` as a distinct neutral terminal state.
- [ ] Confirm active state and Stop come from the shared execution snapshot /
      operation state without compaction-specific wiring.
- [ ] Update client tests and fixtures: remove deleted result/toast tests, add
      shared envelope, shared merge (including cancelled), kind-based tile
      selection, and shared Stop tests.

## Acceptance criteria

- [ ] The client contains no compaction-specific toast, pending notice, late
      result settlement, or `SessionCompactResult` awaiting path.
- [ ] Tool and compaction events use one operation status set and one merge
      policy; out-of-order, duplicate, and terminal-regression cases are covered
      without compaction-only rank code.
- [ ] A manual compaction shows the running tile, active conversation state, and
      Stop from shared state; Stop produces the cancelled terminal tile.
- [ ] The compaction tile keeps its existing centered shape, labels, and details
      for started/completed/failed; cancelled is visibly distinct; tool tiles are
      unchanged.
- [ ] Old cached history and old-daemon events still hydrate through legacy
      fallback without breaking.

## Definition of Done

- [ ] `fvm flutter analyze` in `client/` passes; focused model, mapper, store,
      cubit, and widget tests pass.
- [ ] Client documentation owned by the conversations feature is updated where
      its durable contract changed; no localized string is hardcoded outside the
      ARB system.
- [ ] No source, test, or CI change outside this task; no daemon protocol edit.
- [ ] Live verification is recorded in 619d; no runtime was restarted here.
