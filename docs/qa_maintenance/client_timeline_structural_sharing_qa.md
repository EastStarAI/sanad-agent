---
title: "Client Timeline Structural Sharing QA"
description: "Regression matrix for owned immutable timeline snapshots, exact element-sequence equality, frozen ingress payloads, proof-gated incremental apply with full fallback, and the coordinator-run standalone profile benchmark."
---

# Client Timeline Structural Sharing QA

## Automated coverage

| Surface | Scenario | Expected evidence | Owner |
| --- | --- | --- | --- |
| Snapshot ownership | Read `ConversationState.events` twice and compare with the store publication | `identical` holds across reads; mutators throw `UnsupportedError` | `client/test/unit/stores/timeline_structural_red_probe_test.dart` |
| Store publication | Emit a stream delta and inspect the published message list | Published list is the owned snapshot (`identical(published.last, store.currentMessages)`) | `client/test/unit/stores/timeline_structural_red_probe_test.dart` |
| Ingress freeze | Retain a caller list, then mutate the original list and `metadata` map | Held snapshot unchanged; metadata map rejects mutation | `client/test/unit/stores/timeline_structural_red_probe_test.dart` |
| Equality law | Compare states with equal element sequences | Exact element-sequence equality via `TimelineSequenceEqualityProp`; shortcuts only for identical snapshot/shared chunk/identical element | `client/test/unit/stores/timeline_structural_red_probe_test.dart`, `client/test/unit/bloc/session_messages_cubit_history_flags_test.dart` |
| Projected immutability | Read projected single-event/tool-group event collections | Collections and payload maps/sets reject mutation | `client/test/unit/stores/timeline_structural_red_probe_test.dart` |
| Pruning visits | 400 events with 3 pending cancellation ids | Each message visited at most once (<= 400), not 403 | `client/test/unit/bloc/session_intervention_coordinator_pruning_test.dart` |
| Empty-set pruning | Cancel or send-now with no pending ids | Zero message visits and original set identity preserved | `client/test/unit/bloc/session_intervention_coordinator_pruning_test.dart` |
| Incremental apply parity | Full projection vs plan fast paths across append, replace, replay, history, tool-group, visible/hidden transitions | Items, group flags, running count, anchor state, reveal flags, and fallback reasons match full projection | `client/test/unit/bloc/conversation_timeline_projection_test.dart`, `client/test/unit/services/turn_replay_projection_test.dart`, `client/test/unit/services/conversation_state_compaction_test.dart` |
| Scroll/fork/anchor widgets | 400+ events: manual anchor, reveal, follow, replay/fork targets, tool-group keys, theme/locale rebuild | Existing scroll and inline-edit suites stay green; no per-tile replayable-root scan | `client/test/widget/brain_activity_view_scroll_test.dart` (37 tests), `client/test/widget/brain_activity_inline_edit_test.dart` |
| Store event handling | Stream delta, replay, pending steer, tool/plan updates | Event-handler suite stays green (45 tests) | `client/test/unit/services/device_conversation_event_handler_test.dart` |
| File-size ratchet | Allowlist entries and changed files | `brain_activity_view.dart` lowered 1426 -> 1409; no raised entry | `client/test/guards/file_size_ratchet_guard_test.dart` |

## Failing-first evidence (red-before lines)

Observed before wiring the production paths:

- `events getter returns identical owned snapshot`: `identical(state.events, state.events)` was false (per-read `List.unmodifiable` copy).
- `store publication returns owned snapshot`: `identical(published.last, store.currentMessages)` was false.
- `metadata map cannot mutate held event`: mutation succeeded on the base mutable map instead of throwing `UnsupportedError`.
- `SessionMessagesState equality`: `props.first` was the raw messages list, so state equality traversed the full list.
- `pruning visits each message at most once`: 3 cancellation ids over 400 events caused 403 visits (`403 > 400`).
- `empty pending cancellation keeps set identity`: `identical(retained, pending)` was false and pruning still scanned messages.
- `empty send-now keeps zero work`: empty in-flight set identity was false and messages were visited.

## Standalone profile benchmark (G5, coordinator-run)

Measurement is **coordinator-run** and is not executed by the feature writer. The live-runtime sealed-Home procedure is replaced by a standalone Flutter profile-mode benchmark.

### Procedure

1. From `client/`, run the driver on the same machine with fixed engine flags and no other Flutter workload:
   `fvm flutter drive --profile --driver=test_driver/perf_driver.dart --target=integration_test/perf/timeline_structural_benchmark_test.dart -d macos --dart-define=SANAD_TIMELINE_BENCH_FIXTURE=<absolute path> --dart-define=SANAD_TIMELINE_BENCH_OUT=<absolute path>`.
   Harness files: `integration_test/perf/timeline_bench_fixture.dart`, `integration_test/perf/timeline_bench_metrics.dart`, `integration_test/perf/timeline_structural_benchmark_test.dart`; committed seed fixture `integration_test/perf/fixtures/synthetic_timeline_bench.json` (template `repeat: 40` -> 400 events; copy outside the repository and change `repeat` for 100/>400 windows).
2. Supply the fixture via `--dart-define=SANAD_TIMELINE_BENCH_FIXTURE=<absolute path>`. Only a synthetic fixture is committed under the repository; do not point at real user data. The driver runs the real `ConversationState` + real `BrainActivityView`; it emits `TIMELINE_BENCH_JSON:` aggregates and writes the same JSON to `SANAD_TIMELINE_BENCH_OUT` when supplied. If the define is missing, it emits a `blocked-*` JSON status instead of timing anything.
3. Run both arms with the same harness and fixture:
   - AFTER: base + #528.
   - BEFORE: the pinned base commit (without #528) measured with the same harness, or a compile-time arm define where available. The arm define is default-off, forced-off in release builds, and should be paired with a pinned-base run when an exact legacy compare is needed.
4. Scripted fixed-cadence event sequences cover 100–400 and >400 retained events: streaming appends, history page, replay, pending steer, and short vs long text.
5. The harness drives the real timeline path (store -> cubit -> view) with no live Agent, provider, or network. Emit JSON aggregates only: per-frame UI build/raster, over-budget frames, copy/allocation counters from study §2.4, and peak memory.
6. Record the base SHA, AFTER SHA, fixture hash, device, Flutter/Dart versions, and run command with the JSON output. Report blocked or UNMEASURED where a run cannot be proven valid; never substitute idle-paint numbers.

### Result slot

| Arm | SHA | Fixture | Build ms p50/p95 | Raster ms p50/p95 | Over-budget frames | Copy/allocation counters | Peak memory | Outcome |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| BEFORE | TBD (coordinator) | TBD | TBD | TBD | TBD | TBD | TBD | TBD |
| AFTER | TBD (coordinator) | TBD | TBD | TBD | TBD | TBD | TBD | TBD |

## Boundaries

- Measurement gates are coordinator-run; the writer adds only harness probes/defines and never runs or reports measurements.
- Synthetic fixtures only; no production state database, live provider, or network access.
- JSON aggregates only; never attach raw message bodies, file paths, or credentials from a run.
- File-size ratchet entries may only be lowered; do not raise an entry to make room for new code.
- Shared files touched by parallel writers (`event_tile.dart`, `home_screen.dart`, `canonical_event.dart` public surface) keep minimal edits and no behavior drift.
