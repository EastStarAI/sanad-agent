---
base_branch: main
merge_into: main
size: S
weight: 2
estimate_lines: 60
estimate_time: 45m
estimate_rationale: "S by surface (one engine measurement path plus threading the existing shape owner into the engine request); weight 2 by one focused regression pair on the real manual and automatic compaction paths."
---

# 814 - Use the confirmed context size when compacting (card 348)

## Goal

A manual or automatic compaction uses the provider-confirmed input size of the
last request instead of falling back to the raw wire estimate. The prefix is
measured in the same normalized shape its persisted `wire_proof` was produced
from (`AgentContextAssembler.withoutVolatileTail`), and the complete-request
measurement still covers the volatile tail.

## Diagnosis (Gate 1)

`ContextCompactionEngine._measureTailCosts` measured candidate prefixes on the
raw provider projection (line 242 when reviewed) and compared
`ConfirmedUsageReceipt.provenBy(prefix)` against receipts persisted after card
339, whose proofs bind the volatile-free material. The item-0 system message
fingerprint differed, no receipt proved, and the engine fell back to the raw
full estimate for both triggers.

## Locked Decisions

- Both sides of the receipt comparison use the shape owned by
  `AgentContextAssembler.withoutVolatileTail`; no second shape implementation.
- `full` remains the raw complete-request wire measurement and the normalized
  prefix is subtracted for the delta, so the current volatile tail stays
  reserved in full (card 339 rule).
- A pre-normalization raw proof is still attempted against the raw prefix, as
  the restore path already accepts it.
- No stored format, adapter or schema change. No runtime or Test Home started.

## Gates

### G1 - Red tests on real paths

- [x] Failing test in
      `agent/test/engine/runtime/compaction_preflight_integration_test.dart`
      for manual compaction (`SessionRunOrchestrator.handleCompactCommand` →
      admission → factory → coordinator → engine): `beforeMeasurementKind`
      was `estimated`, expected `mixed` (test run `exit=1`, `duration=7036ms`).
- [x] Failing test in the same file for automatic compaction
      (`debugPrepareProviderHistory` → preflight → coordinator → engine):
      `decisionSnapshot['proven_receipts']` was `0`, expected `> 0` (same run).

### G2 - Repair

- [x] `CompactionProjectionNormalizer` on `CompactionEngineRequest`; the auto,
      overflow and manual request creators pass
      `contextAssembler.withoutVolatileTail`, and the coordinator copies it.
- [x] `_measureTailCosts` measures the normalized projection and its prefixes,
      keeps `full` raw for the complete request, and keeps the raw-prefix
      fallback for pre-normalization proofs.
- [x] Both card 814 tests pass (`exit=0`, `duration=2498ms`); a raw-proof
      fixture case in `agent/test/engine/compaction_replay_aware_tail_test.dart`
      covers the fallback (11 tests passed, `duration=7976ms`).

### G3 - Verification and close

- [x] `fvm dart analyze` in `agent/`: no issues found.
- [x] Affected tests passed: `compaction_preflight_integration_test.dart`,
      `context_compaction_engine_test.dart`,
      `compaction_replay_aware_tail_test.dart` (129 tests, `duration=8698ms`);
      `compaction_coordinator_test.dart` (24 tests, `duration=2273ms`);
      `compaction_request_factory_test.dart` (4 tests, `duration=1749ms`);
      `runner_recovery_coordinator_test.dart` (46 tests, `duration=48040ms`);
      `compaction_overflow_recovery_test.dart` (7 tests, `duration=2395ms`);
      `runner_compaction_orchestrator_cache_test.dart` (4 tests,
      `duration=1691ms`); `usage_window_lifecycle_test.dart` (16 tests,
      `duration=4460ms`).
- [x] `docs/technical/context_compaction.md` updated for the normalized prefix
      shape and retained whole-request tail coverage.
- [x] `agent/test/guards` passed; `check_plan_numbers.rb` and
      `check_done_gates.rb main` pass from the root.
- [x] Task file moved to `docs/plans/tasks/done/814-measured-context.md`.

## Definition of Done

- [x] Focused red tests proven before the repair and green after it.
- [x] Analyzer clean and affected tests run with durations recorded.
- [x] Owning documentation updated in the same change.
- [x] Committed locally; nothing else changed, no runtime started.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | 411a17e1-393e-4c59-b1fa-88575db044ed/deepseek-v4.1-flash (terminal) | 26.0 | 0.0 | - | route terminal-only |
| reviewer r1 [review-814-measured-context] | 6982859f-48cb-4025-9821-1326b7d332bf/deepseek-v4.1-flash (terminal) | 30.7 | 0.0 | - | route terminal-only |

Estimate vs actual: time 45m vs 57.3m wall; lines 60 vs 351; weight 2 vs -; review rounds 1
