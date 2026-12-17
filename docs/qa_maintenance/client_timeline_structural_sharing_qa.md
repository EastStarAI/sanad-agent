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
| Pruning visits | 400 and 640 events with 3 pending cancellation ids | Each message visited at most once (<= event count), not 403 | `client/test/unit/bloc/session_intervention_coordinator_pruning_test.dart` |
| Empty-set pruning | Cancel or send-now with no pending ids | Zero message visits and original set identity preserved | `client/test/unit/bloc/session_intervention_coordinator_pruning_test.dart` |
| Incremental apply parity | Full projection vs plan fast paths across unchanged, same-id tail/interior, hidden reasoning, append, tool-group join/split, insert/removal/id-change, duplicates, multi-span, ask-user boundary, anchor, running count, replayable root | Items, group flags, summaries, anchors, running count, replayable root, and fallback reasons match full projection | `client/test/unit/presentation/timeline_apply_plan_parity_test.dart` |
| Scroll/fork/anchor widgets | 400+ events: manual anchor, reveal, follow, replay/fork targets, tool-group keys, locale/text-scale/width rebuild | Scroll and inline-edit suites stay green (41 tests); 400/520-event tests keep anchor/tool-group keys across rebuilds | `client/test/widget/brain_activity_view_scroll_test.dart` (41 tests), `client/test/widget/brain_activity_inline_edit_test.dart` |
| Store event handling | Stream delta, replay, pending steer, tool/plan updates | Event-handler suite stays green (45 tests) | `client/test/unit/services/device_conversation_event_handler_test.dart` |
| Snapshot structural bounds | Sizes 64/65/128/400/640/1000; append/replace/remove, no-ops, revisions, diff spans, equality shortcuts and counters, facade mutators | Directory copies equal `ceil(newLength/64)`; touched element bound; no-op returns same snapshot; held snapshots unchanged | `client/test/unit/stores/timeline_snapshot_contract_test.dart` |
| Apply-plan parity | Unchanged, same-id tail/interior, hidden reasoning, append answer/user, tool-group join/member replace/split, interior insert, removal, id change, duplicates, multi-span, ask-user boundary, anchor remap/newly available/clamp, running count, replayable root | Fast-path/fallback items, group flags, summaries, anchors, counts, and fallback reasons match full projection; fallback always records a reason | `client/test/unit/presentation/timeline_apply_plan_parity_test.dart` |
| State transitions | Promoted root + 240 deltas, pending-steer tail suffix, scoped replay with held snapshots and blocked late events, no-op applies | Stable suffix item identities, lexical order equals hydrated history, held snapshots unchanged, rejected applies return identical snapshot | `client/test/unit/stores/timeline_state_transitions_test.dart` |
| Queued emission parity | Non-queued request id with empty queue; queued add/replace/remove, settled-id clearing, mutation outcome, remove | No queued notification when the queue is unchanged; queued rows/outcome update and publish exactly | `client/test/unit/services/queued_emission_parity_test.dart` |
| Store→cubit→view stream path | Real store emits tool append/update through cubit stream into view | Prefix item chunks shared; staging vs logical directory entries separated; fallback reason visible; boundary append copies one element | `client/test/widget/timeline_store_cubit_view_test.dart` |
| Message-path copy proof | Plain final-answer stream delta through real store→cubit→view | Published/state/plan message snapshots are identical; prefix chunks shared; element copies bounded by chunk size; zero event/item index builds | `client/test/widget/timeline_store_cubit_view_test.dart` |
| Apply-plan owner work | Open tool tail, same-id replacement, full fallback, bounded lookup chains | No prefix repack; cached event/item indexes measured; chains flatten by bounded depth with flatten build/scan/entry/allocation work counted; running derived without scans; member/summary copies counted | `client/test/unit/presentation/timeline_apply_plan_parity_test.dart` |
| Benchmark fixture, arms, metrics | Scripted fixture expansion, arm validation, owner work JSON | Stable-ID running deltas, history page, replay match retained expectations; unsupported arms fail closed; metrics expose owner work; absolute local fixture path loads without committing the fixture | `client/test/unit/presentation/timeline_bench_harness_test.dart` |
| File-size ratchet | Allowlist entries and changed files | `brain_activity_view.dart` lowered 1426 -> 1387; no raised entry | `client/test/guards/file_size_ratchet_guard_test.dart` |

## Failing-first evidence (red-before lines)

Observed before wiring the production paths:

- `events getter returns identical owned snapshot`: `identical(state.events, state.events)` was false (per-read `List.unmodifiable` copy).
- `store publication returns owned snapshot`: `identical(published.last, store.currentMessages)` was false.
- `metadata map cannot mutate held event`: mutation succeeded on the base mutable map instead of throwing `UnsupportedError`.
- `SessionMessagesState equality`: `props.first` was the raw messages list, so state equality traversed the full list.
- `pruning visits each message at most once`: 3 cancellation ids over 400 events caused 403 visits (`403 > 400`).
- `empty pending cancellation keeps set identity`: `identical(retained, pending)` was false and pruning still scanned messages.
- `empty send-now keeps zero work`: empty in-flight set identity was false and messages were visited.

- `editor append at an exact chunk boundary copies only the new element`: `elementCopyEntries` was 65 instead of 1.
- `append after an open tool tail shares prefix chunks without repacking`: prefix chunk identity was false after the tail was replaced.
- `append hot path reuses snapshot id index without rescanning running state`: `previousIdSetRebuilt` was true on the hot path.
- `committed fixture covers stable-id deltas, history page, and replay`: fixture operations were only `append` (missing `history`, `update`, `replay`).
- `metrics expose owning-boundary work and retained window verification`: JSON lacked `ownerWork` and `operations` verification.

## Standalone profile benchmark (G5, coordinator-run)

Measurement is **coordinator-run** and is not executed by the feature writer. The live-runtime sealed-Home procedure is replaced by a standalone Flutter profile-mode benchmark.

### Procedure

1. From `client/`, run the AFTER arm on the same machine with fixed engine flags and no other Flutter workload:
   `fvm flutter drive --profile --driver=test_driver/perf_driver.dart --target=integration_test/perf/timeline_structural_benchmark_test.dart -d macos --dart-define=SANAD_TIMELINE_BENCH_FIXTURE=<absolute path> --dart-define=SANAD_TIMELINE_BENCH_ARM=after --dart-define=SANAD_TIMELINE_BENCH_OUT=<absolute path>`.
   Harness files: `integration_test/perf/timeline_bench_arm.dart`, `integration_test/perf/timeline_bench_fixture.dart`, `integration_test/perf/timeline_bench_metrics.dart`, `integration_test/perf/timeline_bench_work.dart`, `integration_test/perf/timeline_bench_view_probe.dart`, `integration_test/perf/pinned_base_probe.dart.template`, `integration_test/perf/timeline_structural_benchmark_test.dart`, and `test_driver/perf_driver.dart`. Committed seed fixture `integration_test/perf/fixtures/synthetic_timeline_bench.json` expands to 40 initial history rows, 90 repeated stable-ID append/update blocks (400 retained rows before replay), and one replay action (396 retained rows after replay; 632 scripted operations). Copy it outside the repository and change the phase `repeat` for 100/>400 retained-event windows; `postOperations` targets the last repeat automatically.
2. Supply the fixture via `--dart-define=SANAD_TIMELINE_BENCH_FIXTURE=<absolute path>`. Committed fixtures and committed test coverage stay synthetic; the coordinator may keep a real-data fixture **local** and pass it by absolute path (like #530 G8) without committing it. The harness accepts any readable absolute path; never commit real user data. It uses the real `DeviceConversationStore` with offline repository fakes, forwards the store publication through `SessionMessagesCubit` (`currentMessages`/`watchMessages`) into `BrainActivityView`, and verifies every operation's delivery and retained-window expectation before emitting `TIMELINE_BENCH_JSON:` aggregates (and writing the same JSON to `SANAD_TIMELINE_BENCH_OUT` when supplied). Missing or invalid fixtures, or delivery/retained-window mismatches, emit a `blocked-*` JSON status and never report `completed`.
3. Run both arms with the same harness, driver, and fixture:
   - AFTER: run with `--dart-define=SANAD_TIMELINE_BENCH_ARM=after` (the default). The output reports `baseline: after`, `probeLabel: none`, `legacyPath: false`, `viewInstrumented: true`, `storeInstrumented: true`, and real owner-work counters.
   - BEFORE (pinned base): check out the recorded base SHA in a separate worktree, copy `client/integration_test/perf/` and `client/test_driver/perf_driver.dart` from the current branch unchanged, then copy `client/integration_test/perf/pinned_base_probe.dart.template` over `client/integration_test/perf/timeline_bench_view_probe.dart` in that pinned-base worktree. Run the same profile command with `--dart-define=SANAD_TIMELINE_BENCH_ARM=before` and no legacy define. The output reports `arm: before`, `baseline: pinned-base`, `probeLabel: none`, `legacyPath: false`, `viewInstrumented: false`, `storeInstrumented: false`, and `ownerWork.view.instrumented: false`; absent owner-work instrumentation is reported as absent, never as fabricated zero work. The pinned-base probe supports only the BEFORE arm.
   - Legacy flag: `SANAD_TIMELINE_BENCH_LEGACY=true` is an **in-AFTER** non-release `projection-fallback` probe, not a BEFORE baseline. With `--dart-define=SANAD_TIMELINE_BENCH_ARM=after --dart-define=SANAD_TIMELINE_BENCH_LEGACY=true` the output reports `baseline: after`, `probeLabel: projection-fallback`, `legacyPath: true`; in release builds it is forced off and rejected. Never use it as the BEFORE arm.
   - Fail-closed arm validation: unknown arm names, the retired `SANAD_TIMELINE_BENCH_BEFORE` flag, a BEFORE request outside a pinned-base probe (`blocked-before-requires-pinned-base`), a pinned-base checkout requested as AFTER (`blocked-pinned-base-requires-before-arm`), a pinned-base probe with the legacy flag (`blocked-unsupported-probe`), or a release legacy probe (`blocked-unsupported-probe`) emit `blocked-*` and measure nothing.
4. The scripted fixture covers stable-ID running-to-done final-answer updates, hidden reasoning updates, tool-group join/update, a history page, and a scoped replay, with 100–400 and >400 retained windows selectable by fixture repeat.
5. The harness records real owning-boundary work in `ownerWork` and `copyCounters` for instrumented builds: view apply-plan fast paths and fallback reasons, event/item index builds/scans/reuses, periodic composite lookup-chain flattening at `timelineLookupChainMaxDepth = 8` counted as real event/item index builds, scans, entries, and allocation work (so bounded chain traversal stays visible in G5 counters), previous-ID-set/map rebuild flags, snapshot/copy/staging/allocation counters, member copies, tool-summary visits, running/replay/anchor scan visits, and store publication/queued/retention/prune counters. `ownerWork.viewInstrumented`/`storeInstrumented` (and `ownerWork.view.instrumented`) distinguish measured zeros from absent pinned-base instrumentation. List identity between successive publications is not used as a copy metric. It also emits per-frame UI build/raster durations, over-budget frames, sampled peak RSS, and operation/retained-window verification.
6. Record the base SHA, BEFORE SHA (pinned base commit), AFTER SHA, fixture hash (local path/reference only; never commit fixture contents), device, Flutter/Dart versions, and run command with the JSON output. Report blocked or UNMEASURED where a run cannot be proven valid; never substitute idle-paint numbers.

### Result slot

| Arm | SHA | Fixture | Build ms p50/p95 | Raster ms p50/p95 | Over-budget frames | Copy/allocation counters | Peak memory | Outcome |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| BEFORE | TBD (coordinator) | TBD | TBD | TBD | TBD | TBD | TBD | TBD |
| AFTER | TBD (coordinator) | TBD | TBD | TBD | TBD | TBD | TBD | TBD |

## Boundaries

- Measurement gates are coordinator-run; the writer adds only harness probes/defines and never runs or reports measurements.
- Committed fixtures and coverage are synthetic only; a coordinator's local real-data fixture stays outside the repository and is passed by absolute `--dart-define` path. No production state database, live provider, or network access.
- JSON aggregates only; never attach raw message bodies, file paths, or credentials from a run.
- File-size ratchet entries may only be lowered; do not raise an entry to make room for new code.
- Shared files touched by parallel writers (`event_tile.dart`, `home_screen.dart`, `canonical_event.dart` public surface) keep minimal edits and no behavior drift.
