---
title: "619b2: Wire form (contract owner) and CLI compact settlement"
status: "planned"
current_gate: "Not started"
remaining_estimate: "100%"
priority: "high"
parent_plan: docs/plans/619-context-compaction-first-class-operation.md
depends_on: "619b1"
base_branch: plan/619-compaction-first-class-operation
merge_into: plan/619-compaction-first-class-operation
size: M
weight: 3
estimate_time: "2h"
estimate_lines: 365
estimate_rationale: "M by files touched, weight 3 because it is one contract with no concurrency or data-safety unknown; the cross-package risk is covered by the joint fixture. Lines cover about 125 production lines (broadcaster and history projection, admission result, CLI settlement) and about 240 test lines (wire parity, skew, CLI outcomes, fixture generator)."
---

# 619b2 — Wire Form (Contract Owner) and CLI Settlement

## Goal

Publish a cancelled compaction in the legacy wire shape an old Client already
understands, project the same shape from history, keep the CLI compact command
reporting the final outcome, and own the golden contract fixture the Client task
consumes.

**Contract ownership (D57):** this task owns the wire form. 619c is the
consumer; it decodes the fixture this task generates. Neither side hand-writes
the fixture.

## Locked decisions and scope

- Keep existing event names. A cancelled compaction is
  `context_compaction.failed` with legacy `status: failed` and the additive
  `operation_status: cancelled`, carrying the same `compaction_id`. No
  `context_compaction.cancelled` event type is added.
- Never put `cancelled` inside a `started|completed|failed` status field, and
  never put it in an old history field. The durable row stays `cancelled`; it is
  never persisted as failed.
- History projects the same type, `status`, `operation_status` and event id as
  the live broadcaster, so reload keeps one terminal result and tile.
- `session.compact_result` keeps its legacy shape: it acknowledges admission
  (`accepted` with the compaction id, `no_op`, `busy`), and there is no late
  terminal reply. The command handler emits it once.
- The CLI compact command keeps telling its caller the final outcome: it
  correlates the lifecycle event of the returned compaction id, bounded by the
  existing timeout, and maps `completed`, `failed` and `cancelled` to the
  existing outcome vocabulary. Against an old daemon that returns no compaction
  id it reports the admission outcome as today.
- No Client source change in this task (619c), no schema change, no threshold or
  summary change.

## Reference map at head (repository-relative)

- `agent/lib/interfaces/runtime/compaction_lifecycle_broadcaster.dart:15-75` —
  status to event type and canonical payload.
- `agent/lib/interfaces/platforms/sanad_gateway/handlers/session_history/history_row_placement.dart:164-216`
  — the history lifecycle row.
- `agent/lib/interfaces/platforms/sanad_gateway/handlers/session_compact_command_handler.dart:38-52`
  — the command result emission.
- `agent/lib/engine/runtime/compaction_coordinator.dart:51-54` — `eventIdFor`.
- `agent/lib/cli/client/local_gateway_cli_client.dart:100-130,352-390,854-892`
  — the broadcast event stream, the `_steerAckFor` correlated settlement
  precedent, and `compactSession`.
- `agent/lib/cli/runner/commands/session/compact_command.dart:39-107` and
  `agent/lib/cli/repl/slash_command_handler.dart:741-795` — the two CLI callers.
- `agent/test/fixtures/cli_relay_grammar.json`,
  `agent/tool/generate_cli_relay_grammar.dart` and
  `client/test/helpers/cli_relay_grammar_contract.dart` — the existing
  agent-produced, client-consumed contract fixture pattern to mirror.
- `client/lib/features/conversations/data/transport/conversation_event_handler.dart:31-35,212-215`
  and `client/lib/features/conversations/data/mappers/unified_device_mapper.dart:129-131,578-581`
  — the old Client whitelists that make the failed type safe.
- `client/lib/features/conversations/domain/models/compaction_event_snapshot.dart:3-13`
  — the strict parser that must never see `cancelled` in a legacy status field.

## Gates

Each gate is one commit. Write the named tests first and confirm they fail for
the expected reason before implementing.

### G1 — Live and history wire projection

- [ ] **Red:** extend
      `agent/test/interfaces/compaction_lifecycle_broadcaster_test.dart` and
      `agent/test/interfaces/compaction_history_parity_test.dart`: a cancelled
      terminal produces event type `context_compaction.failed`, `status` exactly
      `failed`, `operation_status` exactly `cancelled`, the same
      `compaction_id` and the same event id in live and history; no payload
      contains a legacy status `cancelled`; the existing started/completed/failed
      payloads are byte-identical. They fail because cancelled is not mapped.
- [ ] **Implement:** map `CompactionStatus.cancelled` in the broadcaster and in
      the history row builder to the legacy failed type plus the additive field,
      and keep `eventIdFor(compactionId, cancelled)` on both sides. Do not change
      any other payload field.
- [ ] **Green:** both files pass.
- [ ] **Commit:** `feat(619b2): project a cancelled compaction in the legacy wire form`.

### G2 — Admission result and CLI settlement

- [ ] **Red:** extend `agent/test/cli/local_gateway_cli_client_test.dart`,
      `agent/test/cli/session_command_test.dart` and
      `agent/test/cli/slash_command_handler_test.dart`: admission returns once
      with `accepted` and the compaction id; the CLI then reports `completed`,
      `failed` and `cancelled` from the lifecycle event of that id; `no_op` and
      `busy` return immediately; a timeout keeps the current unacknowledged
      notice; an old-daemon reply without a compaction id falls back to the
      admission outcome. They fail because the handler emits only after
      `runCompaction` and the CLI has no correlated settlement.
- [ ] **Implement:** emit the admission result once from the command handler,
      and add one bounded lifecycle settlement helper to
      `local_gateway_cli_client.dart` modelled on `_steerAckFor` (subscribe
      before dispatch, match `compaction_id`, cancel in `finally`, map the
      terminal). Keep `resendOnTimeout: false` semantics.
- [ ] **Green:** the three files pass.
- [ ] **Commit:** `feat(619b2): settle the CLI compact from its lifecycle event`.

### G3 — Golden contract fixture

- [ ] **Red:** add
      `agent/test/interfaces/compaction_wire_contract_test.dart` that compares
      `agent/test/fixtures/compaction_wire_contract.json` with the real output
      of the broadcaster and history row builder for every terminal status; it
      fails while the fixture is absent.
- [ ] **Implement:** add `agent/tool/generate_compaction_wire_contract.dart`
      (same shape as `generate_cli_relay_grammar.dart`), generate the fixture,
      and document the regenerate command in the test header. The fixture lists
      one entry per terminal with `event_type`, `status`, `operation_status`
      (omitted when absent), `compaction_id` and the history row fields.
- [ ] **Green:** the agent contract test passes. The Client side of this
      contract test lands in 619c.
- [ ] **Commit:** `test(619b2): publish the compaction wire contract fixture`.

### G4 — Documentation and verification

- [ ] Update `docs/technical/communication_protocols.md` (legacy failed plus
      additive status, no new event type), `docs/technical/context_compaction.md`
      (history parity, CLI settlement) and the one-line note in
      `client/lib/features/conversations/data/AGENTS.md` only if its contract
      changed.
- [ ] `fvm dart analyze` in `agent/` passes (bounded output, exit status kept).
- [ ] Run the focused files above through `sanad-dev test -- <file>...` from
      `agent/`.
- [ ] **Commit:** `docs(619b2): record the cancelled wire form`.

## Acceptance criteria

- [ ] An old Client receives a terminal failed compaction tile for a cancelled
      compaction in both live and history, never a running tile.
- [ ] A new Client can distinguish cancelled from failed through
      `operation_status` without a new event type.
- [ ] No legacy status field ever carries `cancelled`.
- [ ] `session.compact_result` is emitted once at admission and there is no late
      terminal reply.
- [ ] `sanad compact` still prints the final outcome for completed, failed and
      cancelled, and keeps the unacknowledged notice on timeout.
- [ ] Existing `tool_use`/`tool_result` and `context_compaction.started|completed|failed`
      payloads are unchanged for old consumers.

## Definition of Done

- [ ] Analyzer and the focused tests named above pass; the owning guard suite
      passes.
- [ ] Protocol and compaction docs updated; the contract fixture is checked in
      and referenced by both tasks.
- [ ] Size ratchet passes; no unrelated change.
- [ ] Committed on the task branch, merged into the plan branch after review; no
      runtime restarted or switched (live acceptance is 619d).
- [ ] Task frontmatter status/gate updated.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---|---|---|---|

Estimate vs actual: time -; lines -; weight -; review rounds -
