---
base_branch: main
merge_into: main
size: S
weight: 2
estimate_lines: 40
estimate_time: 30m
estimate_rationale: "S by files touched (one production file, one test file, two docs); weight 2 by one red-to-green gate and focused verification."
---

# Summary Fields Reach the Model Projection (Card 240)

## Goal
After a compaction, the model reads `latestUserRequest` and `criticalContext` with the rest of the internal summary instead of a projection that silently drops two required sections.

## Locked decisions and scope
- Cause: `CompactionSummaryProjection.format` (`agent/lib/evolution/compaction/compaction_summary_projection.dart`) is the only text the model reads after a compaction, and it omitted `latestUserRequest` and `criticalContext`. Both are required and validated (`CompactionInternalSummary.requiredSectionKeys`) and stored (`agent/lib/evolution/models/compaction_operation_codec.dart`). In 150 real compactions `criticalContext` was always filled, 3367 characters on average.
- The fix belongs in the projection: every measuring path in `ContextCompactionEngine` (`measurePressure`, `_summaryReservation`, `buildCandidate`) and `ModelProjectionBuilder` calls this one function, so the context size and the model see the same text.
- The `Not recorded.` default of old rows adds no line: the shared `add` helper treats that sentinel as absent for every section.
- Two consecutive compactions carry the fields on because the second compaction's `previousSummary` is projected through the same function for pressure, reservation and the model request.
- Out of scope: summary generation, codec schema, prompt text, Client UI, and any other summary field.
- Known and deferred elsewhere: `docs/plans/tasks/118-compaction-accuracy-and-target.md` recorded this exact omission as a decision outside its task.

## Gates

### G0 — Task file and discovery
- [x] Task file written in `docs/plans/tasks/`.
- [x] Projection callers confirmed: `ModelProjectionBuilder.buildForSession`, `ContextCompactionEngine.measurePressure`, `_summaryReservation`, `buildCandidate`.

### G1 — Failing test
- [x] One test in `agent/test/engine/compaction_types_test.dart` builds a summary with a distinct value per required section and asserts every `CompactionInternalSummary.requiredSectionKeys` entry appears in `CompactionSummaryProjection.format(summary)`.
- [x] Red observed on the base, naming `latestUserRequest` (`Expected: contains 'latest-request-sample'`; log `1797940993117-26575-548cc`).

### G2 — Implementation
- [x] `CompactionSummaryProjection.format` emits `latestUserRequest` and `criticalContext` through the same `add` helper.
- [x] Green: the same test passes (9 tests, 1.2 s), and a summary with default values adds no extra line.

### G3 — Verification and documentation
- [x] `fvm dart analyze` in `agent/`: `No issues found!` (8.5 s; 4.7 s after the main merge).
- [x] Focused tests pass: `sanad-dev test -- test/engine/compaction_types_test.dart test/engine/context_compaction_engine_test.dart test/evolution/model_projection_builder_test.dart test/guards` — 114 passed, 15.4 s; after the main merge 114 passed, 14.9 s (71.8 s admission wait, memory pressure).
- [x] `docs/technical/context_compaction.md` projection row updated and `docs/llms.txt` lists this task.

## Acceptance criteria
- [x] Given a stored summary whose required sections are all filled, when the projection is formatted, then every key in `requiredSectionKeys` is present in the output.
- [x] Given a future field added to `requiredSectionKeys`, when it is not projected or has no sample value in the test, then the test fails.
- [x] Given an old row with default `Not recorded.` fields, when the projection is formatted, then no line is added for them.
- [x] Given two consecutive compactions, the second one's previous-summary projection carries both fields because it is the same function.

## Definition of Done
- [x] Red test first, then green; analyzer clean; focused tests run with durations recorded.
- [x] Owning document and `docs/llms.txt` updated in the same change.
- [x] Committed locally on `fix/240-summary-fields`; no push.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---|---|---|---|

Estimate vs actual: time -; lines -; weight -; review rounds -
