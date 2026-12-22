---
base_branch: main
merge_into: main
size: S
weight: 2
estimate_lines: 120
estimate_time: "30m"
estimate_rationale: "S by one test file, one doc update, and optional manual script removal; weight 2 by checking every assertion against sibling tests and measuring before/after under load."
---

# 716 — Turn Stage Trace Overhead Test Timeout on Slow Runners

## Goal

Keep the behavioral checks in `agent/test/interfaces/runtime/turn_stage_trace_overhead_test.dart`
(zero markers when disabled across consecutive turns, bounded non-empty per-turn
marker volume reaching the root logger at `Level.INFO` when enabled) with the smallest
load that proves them, and remove the wall-clock speed measurement from the
automated test suite.

## Locked Decisions and Scope

- No longer timeout and no platform skip.
- Remove the 2,000-row history, 20 ms MCP delay, 6-turn benchmark loop, and
  timing/percentile prints from the automated test.
- Keep only checks that protect a contract no sibling test already protects.
- Speed measurement is not a test: deleted because
  `docs/qa_maintenance/agent_turn_startup_performance_qa.md` explicitly notes
  its millisecond-scale off/on delta is inconclusive noise and no doc runs it
  as a manual script.
- Updated `docs/qa_maintenance/agent_turn_startup_performance_qa.md`, reused the
  shared capture in `turn_stage_trace_review_fixture.dart`, and removed the
  stale cross-reference in `turn_stage_trace_test.dart`.
- Out of scope: changing `TurnStageTrace` production code, touching the
  helper microbenchmark in `turn_stage_trace_test.dart`, pushing, or creating
  a PR.

## Gates

### G0 — Discovery and Baseline
- [x] Inspected every assertion in `turn_stage_trace_overhead_test.dart` against
      `turn_stage_trace_test.dart`, `turn_stage_trace_review_test.dart`, and
      `agent/test/core/config_test.dart`.
- [x] Recorded baseline duration alone (`00:02`, runner `8974ms`) and with
      10 CPUs loaded (`00:05`, runner `9018ms`).
- [x] Confirmed no doc uses the speed measurement as a manual script.

### G1 — Rewrite Test and Update Docs
- [x] Trimmed `turn_stage_trace_overhead_test.dart` to 2 consecutive turns per
      mode, 1 MCP server, `mcpDelay: Duration.zero`, default 1-message history,
      and zero stopwatch/timing/percentile code.
- [x] Updated `docs/qa_maintenance/agent_turn_startup_performance_qa.md`,
      `turn_stage_trace_review_fixture.dart`, and `turn_stage_trace_test.dart`.

### G2 — Verification and Commit
- [x] Rewritten test passed alone (`00:00`, runner `1457ms`) and with 10 CPUs
      loaded (`00:00`, runner `3639ms`).
- [x] `fvm dart analyze` in `agent/` reported `No issues found!`.
- [x] `sanad-dev test -- test/guards test/interfaces/runtime/turn_stage_trace_test.dart test/interfaces/runtime/turn_stage_trace_review_test.dart`:
      61 passed (`00:12`, runner `14374ms`).
- [x] Archived to `docs/plans/tasks/done/716-trace-overhead-test.md` and indexed
      in `docs/llms.txt`.

## Kept Checks and Unique Contracts

- Consecutive off turns on a reused runner emit zero markers (`[0, 0]`):
  `default send emits zero turn-stage markers unless opted in` covers one cold turn.
- Enabled cold and warm turns each emit `10..TurnStageTrace.maxStageLines`
  markers at root log level `INFO`. The sibling FIFO test checks trace isolation
  at `Level.ALL`, and `high-cardinality discovery stays bounded and preserves
  terminal milestones` checks the truncation ceiling (`<= maxStageLines + 1`).
- Per-turn counts subsume the former aggregate and average bounds. The removed
  1,000-line cap belonged to the benchmark fixture, not production logging.

## Evidence (Apple M4, 10 cores)

| Run | Test body | Runner duration | Notes |
|---|---:|---:|---|
| Before, alone | `00:02` | `8974ms` | `wait=112ms`, 14 turns × 2,000 rows × 20 ms MCP delay |
| Before, 10× CPU load | `00:05` | `9018ms` | `wait=177ms`, delta median `-28.3ms` (noise) |
| After, alone | `00:00` | `1457ms` | `wait=9760ms` (queue busy 3/3), 4 turns × 1 row × 0 ms |
| After, 10× CPU load | `00:00` | `3639ms` | `wait=258ms` |

## Acceptance Criteria

- [x] No timing/percentile/stopwatch measurement remains in `turn_stage_trace_overhead_test.dart`.
- [x] No timeout override or platform skip is added.
- [x] Kept checks protect distinct contracts not covered by sibling tests.
- [x] Test duration is substantially lower both alone and under CPU load.
- [x] Analyzer and `test/guards` pass; one local commit, no push.

## Definition of Done

- [x] Task file moved to `docs/plans/tasks/done/716-trace-overhead-test.md` and indexed in `docs/llms.txt`.
- [x] Docs updated in the same commit as the test change.
- [x] Exact before/after timings recorded in task evidence and `REPORT.md`.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | gemini-helium-high (terminal) | 5.2 | 0.0 | - | route terminal-only |
| reviewer r1 [review-301-trace-test] | a51b285d-c36d-403f-b7f1-9b8acdbd420f/gpt-6.2-sol (terminal) | 3.5 | 0.0 | - | route terminal-only |

Estimate vs actual: time 30m vs 9.2m wall; lines 120 vs 322; weight 2 vs -; review rounds 1
