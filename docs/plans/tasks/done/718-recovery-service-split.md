---
base_branch: plan/619-compaction-first-class-operation
merge_into: plan/619-compaction-first-class-operation
size: S
weight: 2
estimate_lines: 110
estimate_time: 40m
estimate_rationale: "S by one product-cause repair, one cohesive extraction and their focused tests; weight 2 because the red test's cause is a heuristic that must be read across the admission and compaction owners before changing it."
---

# Task 718 — Recovery service split and the run-scoped wait's stop token (card 307)

## Goal

A run-scoped provider admission wait stays cancellable by the session's stop
token exactly as it was before compaction attribution, and the runtime recovery
service is back under the 1000-line SRP ratchet with one cohesive owner moved
out.

## Locked decisions and scope

1. `provider_hold_admission_test.dart` "a session behind a stop-and-restart
   hold at RPM 0 never reaches upstream" hangs at the post-abort
   `expectLater(blockedFuture, throwsA(isA<RateLimitCancelled>()))`, not on a
   slow deadline: the wait has neither a turn owner nor a cancellation scope,
   so `RateLimitedLLMAdapter` races nothing.
2. The cause is the inference `compactionId = owner == null && workItemId == null
   ? runId : null` in `AgentRuntimeService.adapterForTurn`: a caller that names
   only a run is inferred to be a standalone compaction and loses the recovery
   stop token. Compaction attribution becomes explicit: `adapterForTurn` takes
   `compactionId`, and only `ProviderBackedCompactionSummarizer` supplies it for
   a standalone reservation scope.
3. Behaviour for every production caller is unchanged: a turn with a full owner
   still parks and wakes, and a standalone compaction still attributes its
   notice to the reservation, is not persisted, and is cancelled by its scope.
4. The extraction moves exactly one responsibility out of
   `runtime_recovery_service.dart` into a named owner: delivery of a runtime
   notice to the daemon log, the transport sink and the durable mirror. No
   logic is compressed and no other responsibility moves.
5. Out of scope: Client UI, notification copy, retry policy, the reservation
   protocol, and where the task lands.

## Gates

### G0 — Discovery

- [x] The recorded log read: the failure is a 30 s `TimeoutException`, not an
      assertion.
- [x] The red test run alone on this branch: it hangs; instrumentation showed
      the hang is at the post-abort `expectLater`.
- [x] `RuntimeRecoveryService`, `AgentRuntimeService.adapterForTurn`,
      `RateLimitedLLMAdapter._acquire`, the compaction summarizer and the turn
      executor's owner wiring read; the test predates the plan branch's
      compaction attribution commit.

### G1 — Red test repaired at the product cause

- [x] `adapterForTurn` takes an explicit `compactionId`; the inference is
      removed.
- [x] `ProviderBackedCompactionSummarizer` passes the reservation id as
      `compactionId` for a standalone scope.
- [x] The unchanged red test passes alone, and the compaction attribution
      tests still pass.

Evidence: before the repair the test hung at the post-abort `expectLater` and
failed with `TimeoutException after 0:00:30`; after it the same file passes
alone in 2.9 s. `runtime_recovery_service_test`, `compaction_preflight`,
`compaction_streaming_usage_reconciliation`, `compaction_queue_integration`,
`usage_window_lifecycle` and `sanad_bridge_provider` are green.

### G2 — One responsibility extracted

- [x] `RuntimeNoticePublisher` owns notice delivery (log line, payload,
      execution revision, reason override, durable mirror, sink dispatch) in
      its own file.
- [x] `RuntimeRecoveryService` delegates every emission to that owner; no
      behaviour changes.
- [x] `runtime_recovery_service.dart` is at or under 1000 lines and the size
      ratchet guard passes without an allowlist entry.

Evidence: `runtime_recovery_service.dart` 1005 → 947 lines;
`runtime_notice_publisher.dart` is 95 lines; `test/guards` is green and the
allowlist is unchanged.

### G3 — Verification and delivery

- [x] Focused tests of the changed files plus `test/guards` pass; analyzer is
      clean.
- [x] Landing checks from the repository root pass.
- [x] One or two local commits, no push; the report is written.

## Acceptance Criteria

- [x] The named red test passes alone with no timeout and no retry loop.
- [x] A `runId`-only admission call observes the session stop token again,
      while a standalone compaction's wait is still attributed to its
      reservation and still cancelled by its scope.
- [x] The ratchet guard reports no offender for
      `lib/core/provider_runtime/runtime_recovery_service.dart`.
- [x] No test is deleted, skipped or given a longer timeout.

## Definition of Done

- [x] `fvm dart analyze` in `agent/` is clean.
- [x] Focused tests of the changed files and `test/guards` pass.
- [x] `ruby scripts/ci/check_plan_numbers.rb` and
      `ruby scripts/ci/check_done_gates.rb main` pass from the root.
- [x] Owning documentation updated where the split or the attribution contract
      changes (`docs/technical/agent_runtime.md`).
- [x] Local commits only; the report written to the run directory.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | 6982859f-48cb-4025-9821-1326b7d332bf/subq-savant-1.4-free (terminal) | 20.2 | 0.0 | - | route terminal-only |
| reviewer r1 [review-307-recovery-split] | 72a58d55-61e8-427d-b780-bb1a6d9fbf11/gpt-6.2-sol (terminal) | 7.7 | 0.0 | - | route terminal-only |

Estimate vs actual: time 40m vs 28.3m wall; lines 110 vs 442; weight 2 vs -; review rounds 1
