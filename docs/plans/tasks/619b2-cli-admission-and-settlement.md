---
title: "619b2: CLI admission marker and correlated compact settlement"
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
estimate_lines: 330
estimate_rationale: "M by files touched, weight 3 because it is one CLI helper plus one additive reply field with no concurrency or data-safety unknown. Lines cover about 90 production lines (marker, settlement helper, two caller mappings) and about 240 test lines (both callers, skew, timeout, cancelled)."
---

# 619b2 — CLI Admission Marker and Settlement

## Goal

Keep the CLI compact command reporting the final outcome after admission becomes
early: mark new-Agent accepted replies with one additive `phase: admitted`, and
settle the CLI from the lifecycle event of the same compaction id, bounded and
without a resend.

## Locked decisions and scope

- 619b1 owns when admission returns; the existing command handler already emits
  one returned result. Do not rewrite the handler.
- Preserve the actual legacy rejection tokens and fields: `session_busy`,
  `compaction_in_progress`, `no_op`, and the existing preparation errors. Never
  introduce a literal `busy` outcome.
- An old Agent's **successful** terminal reply already carries a compaction id
  (`agent/lib/interfaces/runtime/session_compact_admission.dart:153-159`), so an
  id alone cannot mean "still running".
- New Agent: add exactly one `phase: admitted` marker to accepted replies. No
  marker means the reply is final legacy output, even when it carries an id.
- CLI settlement: subscribe before sending, retain a matching terminal that
  arrives before the acknowledgement, match session **and** compaction id, use
  one bounded deadline, and never resend.
- Outcome mapping: a legacy reply (no marker) is final: `accepted` with an id
  and `completed` are exit 0. A marked reply waits for the terminal:
  `completed` exit 0; `failed` exit 1; `cancelled` a distinct outcome and not
  success; `no_op` and busy tokens behave as today.
- Both callers are covered: `compact_command.dart` and `slash_command_handler.dart`.
- No wire type change beyond the marker field, no Client change, no schema
  change.

## Reference map at head (repository-relative)

- `agent/lib/cli/client/local_gateway_cli_client.dart:100-130,352-390,854-892`
  — broadcast event stream, the `_steerAckFor` correlated settlement precedent,
  `compactSession`.
- `agent/lib/cli/runner/commands/session/compact_command.dart:39-107` and
  `agent/lib/cli/repl/slash_command_handler.dart:741-795` — both callers and
  their outcome mapping.
- `agent/lib/interfaces/platforms/sanad_gateway/handlers/session_compact_command_handler.dart:38-52`
  — the single emitted result.
- `agent/lib/interfaces/runtime/session_compact_admission.dart:90-114,140-183`
  — the result map and its legacy tokens.
- `agent/lib/interfaces/runtime/compaction_lifecycle_broadcaster.dart:15-75` —
  the lifecycle event the CLI matches.

## Gates

Each gate is one commit. Write the named tests first and confirm they fail for
the expected reason before implementing.

### G1 — Admission marker and legacy tokens

- [ ] **Red:** extend `agent/test/cli/local_gateway_cli_client_test.dart` and
      `agent/test/cli/session_command_test.dart`: an accepted new reply carries
      `phase: admitted` and the compaction id; `no_op`, `session_busy`,
      `compaction_in_progress` and preparation errors carry no marker and keep
      every legacy field. It fails because the marker does not exist.
- [ ] **Implement:** add the single marker to the accepted reply in the
      admission result. Do not rename or drop a legacy token.
- [ ] **Green:** both files pass.
- [ ] **Commit:** `feat(619b2): mark an early compaction admission`.

### G2 — Correlated CLI settlement in both callers

- [ ] **Red:** extend `agent/test/cli/local_gateway_cli_client_test.dart`,
      `agent/test/cli/session_command_test.dart` and
      `agent/test/cli/slash_command_handler_test.dart`: a marked reply settles
      on the matching `compaction_id` for `completed` (0), `failed` (1) and
      `cancelled` (distinct, not success); a terminal arriving before the
      acknowledgement is retained; a different session or id is ignored; one
      deadline expires into the existing unacknowledged notice; no second send
      happens; an old reply without the marker returns immediately, with
      `accepted` + id and `completed` both exit 0; a manual compaction cancelled
      through Send now settles the existing compact id returned by admission,
      not the promoted request id. They fail because the CLI has no correlated
      settlement and treats `accepted` as final success.
- [ ] **Implement:** one bounded settlement helper in
      `local_gateway_cli_client.dart` modelled on `_steerAckFor` (subscribe
      first, buffer, match, cancel in `finally`), and map its result in both
      callers. Keep `resendOnTimeout: false` semantics.
- [ ] **Green:** the three files pass.
- [ ] **Commit:** `feat(619b2): settle the CLI compact from its lifecycle event`.

### G3 — Documentation, verification, archive

- [ ] Update the CLI compact note in `docs/technical/communication_protocols.md`
      (admission marker, settlement, legacy fallback).
- [ ] `fvm dart analyze` in `agent/` passes (bounded output, exit status kept);
      run every focused file above through `sanad-dev test -- <file>...`.
- [ ] Archive this file: `git mv docs/plans/tasks/619b2-...md
      docs/plans/tasks/done/619b2-...md` and add its entry to `docs/llms.txt`.
- [ ] **Commit:** `docs(619b2): record the CLI settlement and archive the task`.

## Acceptance criteria

- [ ] `sanad compact` prints the final outcome for completed, failed and
      cancelled, and `cancelled` is never reported as success.
- [ ] An old Agent reply (no marker) is reported immediately, even with an id,
      and `accepted` + id or `completed` exits 0.
- [ ] A late terminal is never lost between the send and the acknowledgement.
- [ ] No timeout causes a resend.
- [ ] Legacy rejection tokens and preparation errors keep their current output.

## Definition of Done

- [ ] Analyzer and the focused tests named above pass; the owning guard suite
      passes.
- [ ] Owning documentation updated; no `AGENTS.md` change unless a durable law
      changed.
- [ ] Size ratchet passes; no unrelated change.
- [ ] Committed on the task branch, merged into the plan branch after review; no
      runtime restarted or switched (live acceptance is 619d).
- [ ] This file moved to `docs/plans/tasks/done/` and indexed in `docs/llms.txt`.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---|---|---|---|

Estimate vs actual: time -; lines -; weight -; review rounds -
