---
title: "619c: Client EventStatus normalization, one terminal guard, removal of the compaction lifecycle/result/toasts, kept tile"
status: "done"
current_gate: "G5 complete"
remaining_estimate: "0%"
priority: "high"
parent_plan: docs/plans/619-context-compaction-first-class-operation.md
depends_on: "619a (wire projection; may run in parallel with the session tasks)"
base_branch: plan/619-compaction-first-class-operation
merge_into: plan/619-compaction-first-class-operation
size: M
weight: 5
estimate_time: "3h"
estimate_lines: 250
estimate_rationale: "M by files touched, weight 5 because it deletes live Client behaviour across the command, state, mapper and tile owners and must not regress #616 usage enrichment. The 250 is net: about 140 production lines deleted, about 20 added, and about 370 test lines rewritten or added."
---

# 619c — Client Reducer and De-Specialization

## Goal

Consume the wire form with no second lifecycle: normalize the legacy fields
directly to the existing `EventStatus`, remove the parallel compaction lifecycle
enum and rank, merge through one terminal guard, replace `SessionCompactResult`
with generic admission handling, and keep the compaction tile and the
completed-only usage checkpoint.

## Locked decisions and scope

- This task is the **contract consumer** of 619a. The joint test runs the real
  Agent live/history output into the real Client mapper; no checked-in golden,
  generator or workspace loader is added.
- Normalize legacy fields directly to existing `EventStatus`; **remove** the
  parallel compaction lifecycle enum and rank rather than extending them.
- One terminal guard before merging metadata: reject conflicting terminals and
  late running, permit same-terminal enrichment, preserve position, and keep
  completed-only usage.
- Replace `SessionCompactResult` with existing generic admission/error
  handling: no compaction-specific result DTO, test, formatter branch or
  settlement.
- Keep one send and never turn a lost or old-Agent reply into a confirmed
  failure.
- Keep the tile's details; remove result-only formatting, pending/late/no-op/
  error toasts and unused EN/AR strings. Do not change generic Stop or the
  draft-clearing contract.
- The no-toast assertion is scoped to the **new** Client: old compiled Clients
  keep their own notices.
- The compaction-owned provider wait reuses `RuntimeNoticeCard` and its
  existing `stop`/`change_provider` actions; add no Client state or
  compaction-specific widget. The Client already submits the notice's request
  id for Change provider; test that it never submits another owner's id and
  that Stop uses the generic path.
- Exercise new Client + old Agent in the owning tests: one dispatch, no special
  toast, no synthetic Stop.
- No manual-only Stop UI; normal empty-composer, dictation and capability rules
  remain. No daemon or schema change.

## Reference map at head (repository-relative)

- `client/lib/features/conversations/domain/models/compaction_event_snapshot.dart:3-13,195-279`
  — the lifecycle enum and the result model to retire.
- `client/lib/features/conversations/data/mappers/unified_device_mapper.dart:129-131,402-425,578-581,619-624`
  — history and live mapping.
- `client/lib/features/conversations/domain/stores/conversation_state.dart:381,577-606`
  — the compaction-only merge gate and rank.
- `client/lib/features/conversations/domain/models/canonical_event.dart:19-24,340-380,457-459`
  — `EventStatus`, `merge`, terminal rank.
- `client/lib/features/conversations/data/transport/conversation_commands.dart:452-490,885-938`
  — `compactSession` and `_CompactSettlement`.
- `client/lib/features/conversations/presentation/widgets/conversation_input/runtime_notice_card.dart:221-240`
  and `.../conversation_input_composer.dart:100-115,168-199` — the reused
  banner and its Stop/Change provider wiring.
- `client/lib/features/conversations/presentation/bloc/session_intervention_coordinator.dart:617-647`
  — Change provider submits the notice's request id.
- `client/lib/features/conversations/presentation/widgets/conversation_input_panel.dart:389-445`
  — dispatch, pending, late and outcome presentation.
- `client/lib/features/conversations/presentation/widgets/event_tile.dart:284-300`
  and `.../widgets/compaction_event_tile.dart` — the tile.
- `client/lib/features/conversations/presentation/utils/compaction_failure_formatter.dart`
  — the formatter whose toast branch goes while its tile use stays.
- `client/lib/features/conversations/AGENTS.md:57` and
  `client/lib/features/conversations/data/AGENTS.md:39,49` — the retired-notice
  contract and the retained placement/usage rules.

## Gates

Each gate is one commit. Write the named tests first and confirm they fail for
the expected reason before implementing.

### G1 — Normalize to EventStatus and remove the parallel lifecycle

- [x] **Red:** extend
      `client/test/unit/mappers/compaction_event_mapper_test.dart` and
      `client/test/unit/services/unified_device_mapper_usage_test.dart`: a
      `context_compaction.failed` payload with `operation_status: cancelled`
      maps to `EventStatus.cancelled` in live and history; a plain failed
      payload maps to `EventStatus.error`; a payload without the field is
      unchanged; a reconnect replay merges to one terminal. They fail because
      the mapper still decodes the compaction lifecycle enum.
- [x] **Implement:** normalize the legacy fields in the mapper and delete
      `CompactionLifecycleState` and its rank from the model and the store,
      using `EventStatus` everywhere.
- [x] **Green:** both files pass, plus
      `client/test/unit/models/compaction_event_snapshot_test.dart`.
- [x] **Commit:** `refactor(619c): normalize compaction to EventStatus`.

### G2 — One terminal guard

- [x] **Red:** extend
      `client/test/unit/stores/conversation_state_compaction_test.dart`:
      duplicate, late running after terminal, conflicting terminals and
      same-terminal enrichment behave the same for compaction and tools;
      position is preserved; #616 still suppresses identical completed usage and
      accepts enrichment; the completed-only usage checkpoint still advances.
      They fail because the compaction-specific gate still exists.
- [x] **Implement:** one terminal guard before merging metadata, with no
      compaction-only rank.
- [x] **Green:** the file passes, plus
      `client/test/unit/stores/conversation_state_stream_accumulator_test.dart`.
- [x] **Commit:** `refactor(619c): merge compaction through one terminal guard`.

### G3 — Generic admission, no result DTO or settlement

- [x] **Red:** rewrite
      `client/test/widget/compact_command_dispatch_test.dart` and
      `client/test/unit/bloc/conversation_input_cubit_test.dart`: `/compact`
      sends once, shows no pending notice, no no-op toast, no failure toast and
      never awaits a late result; generic command feedback covers admission
      errors; an old-Agent payload produces one dispatch, no special toast and
      no synthetic Stop. Delete
      `client/test/unit/models/session_compact_result_test.dart` and
      `client/test/unit/services/compact_session_delayed_result_test.dart` with
      their subjects, and keep
      `client/test/unit/presentation/compaction_failure_formatter_test.dart`
      only for tile details. They fail against the current settlement path.
- [x] **Implement:** reduce `compactSession` to one dispatch through the
      existing generic admission/error path, delete `_CompactSettlement`,
      `SessionCompactResult`, `_presentLateCompactOutcome` and
      `_presentCompactOutcome`, remove the formatter's toast branch, and delete
      the `compactionPendingStillRunning` and `compactionNotNeeded` keys from
      `client/lib/l10n/app_en.arb` and the Arabic locale.
- [x] **Green:** the rewritten files pass; `fvm flutter gen-l10n` is clean and no
      removed key is referenced.
- [x] **Commit:** `refactor(619c): drop compaction result settlement and toasts`.

### G4 — Kept tile, shared Stop and screenshot evidence
- [x] **Red:** extend
      `client/test/widget/compaction_event_tile_test.dart`:
      cancelled renders as a distinct neutral terminal while
      started/completed/failed keep the current centered shape, labels and
      details; tool tiles are unchanged; Stop comes from
      `SessionExecutionSnapshot.canStop` with no compaction-specific wiring.
      Extend `client/test/widget/pending_steer_event_tile_test.dart` and
      `client/test/unit/bloc/pending_steer_send_now_cubit_test.dart` (including
      capability off): with a running compaction tile and a daemon pending row,
      the existing `pending_steer_send_now_v1` capability/path shows the button
      on that row, not on the tile; one click sends one intent and never Stop or
      resend; canonical updates replace the row once with no extra toast. Extend
      `client/test/features/conversations/presentation/widgets/conversation_input/runtime_notice_card_test.dart`
      and `client/test/unit/bloc/conversation_input_cubit_test.dart`: for a
      compaction-owned waiting notice the existing banner renders Stop and
      Change provider, Change provider submits that notice's request id, Stop
      calls the generic stop, and no compaction-specific widget or state
      appears. They fail while cancelled cannot be represented and the button
      is not tied to the pending row.
- [x] **Implement:** render cancelled in the existing tile; keep
      `composer_send_stop_button.dart` unchanged; reuse the existing pending-row
      Send now state and event format with no new Client state.
- [x] **Green:** the three files pass, plus
      `client/test/widget/conversation_input_composer_toggle_test.dart`,
      `client/test/features/conversations/presentation/widgets/conversation_input/runtime_notice_card_test.dart`
      and `client/test/unit/bloc/conversation_input_cubit_test.dart`.
- [x] Capture the cancelled-tile screenshot and record its path in this task's
      evidence; the coordinator attaches it to the card before owner review.
      Evidence: `docs/assets/screenshots/619c-compaction-cancelled-tile.png`.
- [x] **Commit:** `feat(619c): render the cancelled compaction terminal`.

### G5 — Joint handoff test, documentation, verification, archive

- [x] **Red/Green:** add
      `client/test/unit/mappers/compaction_wire_handoff_test.dart`: it runs
      `agent/tool/compaction_wire_samples.dart` once (the real broadcaster and
      history row builder from 619a), decodes every sample through the real
      Client mapper, and asserts the cancelled sample is a distinct terminal,
      the plain failed sample is unchanged, the legacy `status` field is
      `failed` so a simulated strict legacy parser settles the same failed tile,
      and a duplicate sample merges to one terminal. No artifact is persisted.
- [x] Update `client/lib/features/conversations/AGENTS.md:57` (retire the
      pending notice and late settlement) and
      `client/lib/features/conversations/data/AGENTS.md:39,49` only if their
      placement/usage contract changed.
- [x] `fvm flutter analyze` in `client/` passes (bounded output, exit status
      kept); run every focused file above through `sanad-dev test --
      <file>...`.
- [x] Archive this file: `git mv docs/plans/tasks/619c-...md
      docs/plans/tasks/done/619c-...md` and add its entry to `docs/llms.txt`.
- [x] **Commit:** `docs(619c): close the shared client lifecycle and archive the task`.

Evidence (2026-12-22): `fvm flutter analyze` -> No issues found. One
`sanad-dev test` run over the 18 affected files plus `test/guards/` -> 346
passed, exit 0, duration 18.5 s (log
`1797938538866-96653-24ba9.log`). The plan branch (`b4bc531d`) was already
contained, so the pre-archive merge was up to date.

## Acceptance criteria

- [x] The new Client has no compaction-specific lifecycle enum or rank, toast,
      pending notice, result DTO, formatter toast branch or settlement.
- [x] Tool and compaction rows share one status set and one terminal guard;
      out-of-order, duplicate and terminal-regression cases are covered.
- [x] A manual compaction shows the running tile, active conversation state and
      Stop from shared state; Stop produces the cancelled terminal tile (Client
      side proven by the widget and cubit tests; live acceptance is 619d).
- [x] The tile keeps its started/completed/failed shape; cancelled is visibly
      distinct; tool tiles are unchanged.
- [x] Old cached history and old-Agent events hydrate without breaking, and an
      old-Agent reply is never turned into a confirmed failure.
- [x] No EN/AR key removed from the ARB is still referenced.

## Definition of Done

- [x] Analyzer and the focused tests named above pass; the owning guard suite
      passes.
- [x] Owning conversation docs updated; the joint test consumes the real Agent
      output with no checked-in fixture.
- [x] Size ratchet passes; no daemon, schema or unrelated Client change.
- [x] Screenshot evidence recorded for owner review (tracker attachment is the
      coordinator's write).
- [x] Committed on the task branch (the plan-branch merge follows review); no
      runtime restarted or switched (live acceptance is 619d).
- [x] This file moved to `docs/plans/tasks/done/` and indexed in `docs/llms.txt`.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---|---|---|---|

Estimate vs actual: time -; lines -; weight -; review rounds -
