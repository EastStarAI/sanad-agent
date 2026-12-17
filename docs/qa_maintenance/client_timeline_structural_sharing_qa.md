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
   - AFTER: run with `--dart-define=SANAD_TIMELINE_BENCH_ARM=after` (the default). The output reports `baseline: after`, `probeLabel: none`, `legacyPath: false`, `ownerWork.viewInstrumented: true`, `ownerWork.storeInstrumented: true`, `ownerWork.view.instrumented: true`, and real owner-work counters.
   - BEFORE (pinned base): check out the recorded base SHA in a separate worktree, copy `client/integration_test/perf/` and `client/test_driver/perf_driver.dart` from the current branch unchanged, then copy `client/integration_test/perf/pinned_base_probe.dart.template` over `client/integration_test/perf/timeline_bench_view_probe.dart` in that pinned-base worktree. Run the same profile command with `--dart-define=SANAD_TIMELINE_BENCH_ARM=before` and no legacy define. The output reports `arm: before`, `baseline: pinned-base`, `probeLabel: none`, `legacyPath: false`, `ownerWork.viewInstrumented: false`, `ownerWork.storeInstrumented: false`, and `ownerWork.view.instrumented: false`; absent owner-work instrumentation is reported as absent, never as fabricated zero work. The pinned-base probe supports only the BEFORE arm.
   - Legacy flag: `SANAD_TIMELINE_BENCH_LEGACY=true` is an **in-AFTER** non-release `projection-fallback` probe, not a BEFORE baseline. With `--dart-define=SANAD_TIMELINE_BENCH_ARM=after --dart-define=SANAD_TIMELINE_BENCH_LEGACY=true` the output reports `baseline: after`, `probeLabel: projection-fallback`, `legacyPath: true`; in release builds it is forced off and rejected. Never use it as the BEFORE arm.
   - Fail-closed arm validation: unknown arm names, the retired `SANAD_TIMELINE_BENCH_BEFORE` flag, a BEFORE request outside a pinned-base probe (`blocked-before-requires-pinned-base`), a pinned-base checkout requested as AFTER (`blocked-pinned-base-requires-before-arm`), a pinned-base probe with the legacy flag (`blocked-unsupported-probe`), or a release legacy probe (`blocked-unsupported-probe`) emit `blocked-*` and measure nothing.
4. The scripted fixture covers stable-ID running-to-done final-answer updates, hidden reasoning updates, tool-group join/update, a history page, and a scoped replay, with 100–400 and >400 retained windows selectable by fixture repeat.
5. The harness records real owning-boundary work in `ownerWork` and `copyCounters` for instrumented builds: view apply-plan fast paths and fallback reasons, event/item index builds/scans/reuses, periodic composite lookup-chain flattening at `timelineLookupChainMaxDepth = 8` counted as real event/item index builds, scans, entries, and allocation work (so bounded chain traversal stays visible in G5 counters), previous-ID-set/map rebuild flags, snapshot/copy/staging/allocation counters, member copies, tool-summary visits, running/replay/anchor scan visits, and store publication/queued/retention/prune counters. `ownerWork.viewInstrumented`/`storeInstrumented` (and `ownerWork.view.instrumented`) distinguish measured zeros from absent pinned-base instrumentation. List identity between successive publications is not used as a copy metric. It also emits per-frame UI build/raster durations, over-budget frames, sampled peak RSS, and operation/retained-window verification.
6. Record the base SHA, BEFORE SHA (pinned base commit), AFTER SHA, fixture hash (local path/reference only; never commit fixture contents), device, Flutter/Dart versions, and run command with the JSON output. Report blocked or UNMEASURED where a run cannot be proven valid; never substitute idle-paint numbers.

### Exact commands for both arms

Run from the repository root. Set the local fixture path once; point it at an absolute path outside the repository for a real-data fixture.

```bash
export REPO_ROOT=/absolute/path/to/sanad-agent
export FIXTURE_ABS=/absolute/path/to/local_real_data_fixture.json
export OUT_DIR=/absolute/path/to/benchmark-output
mkdir -p "$OUT_DIR"
```

AFTER arm (current branch, instrumented owner work):

```bash
cd "$REPO_ROOT/client"
fvm flutter pub get
fvm flutter drive --profile \
  --driver=test_driver/perf_driver.dart \
  --target=integration_test/perf/timeline_structural_benchmark_test.dart \
  -d macos \
  --dart-define=SANAD_TIMELINE_BENCH_FIXTURE="$FIXTURE_ABS" \
  --dart-define=SANAD_TIMELINE_BENCH_ARM=after \
  --dart-define=SANAD_TIMELINE_BENCH_OUT="$OUT_DIR/after.json"
```

Pinned-base BEFORE arm (base checkout + portable pinned-base probe, no owner-work instrumentation):

```bash
export BASE_SHA=<recorded-base-commit-sha>
export PINNED_ROOT=/absolute/path/to/pinned-base-sanad-agent
git -C "$REPO_ROOT" worktree add --detach "$PINNED_ROOT" "$BASE_SHA"
mkdir -p "$PINNED_ROOT/client/integration_test/perf" "$PINNED_ROOT/client/test_driver"
cp -R "$REPO_ROOT/client/integration_test/perf/." "$PINNED_ROOT/client/integration_test/perf/"
cp "$REPO_ROOT/client/test_driver/perf_driver.dart" "$PINNED_ROOT/client/test_driver/perf_driver.dart"
cp "$REPO_ROOT/client/integration_test/perf/pinned_base_probe.dart.template" "$PINNED_ROOT/client/integration_test/perf/timeline_bench_view_probe.dart"
cd "$PINNED_ROOT/client"
fvm flutter pub get
fvm flutter drive --profile \
  --driver=test_driver/perf_driver.dart \
  --target=integration_test/perf/timeline_structural_benchmark_test.dart \
  -d macos \
  --dart-define=SANAD_TIMELINE_BENCH_FIXTURE="$FIXTURE_ABS" \
  --dart-define=SANAD_TIMELINE_BENCH_ARM=before \
  --dart-define=SANAD_TIMELINE_BENCH_OUT="$OUT_DIR/before.json"
cd "$REPO_ROOT"
git worktree remove --force "$PINNED_ROOT"
```

Use the same `$FIXTURE_ABS` for both arms. Before cleanup, `before.json` must report `arm: before`, `baseline: pinned-base`, `probeLabel: none`, `legacyPath: false`, `ownerWork.viewInstrumented: false`, `ownerWork.storeInstrumented: false`, and `ownerWork.view.instrumented: false`; `after.json` must report `arm: after`, `baseline: after`, `probeLabel: none`, `legacyPath: false`, `ownerWork.viewInstrumented: true`, `ownerWork.storeInstrumented: true`, and `ownerWork.view.instrumented: true`.

### Fixture JSON schema (local absolute-path real-data fixture)

Both arms load the same JSON file through `--dart-define=SANAD_TIMELINE_BENCH_FIXTURE=<absolute path>`. Committed fixtures are synthetic only; a local real-data fixture stays outside the repository and must follow this schema. The loader expands every phase in order, verifies every operation's retained-window expectation against the real store, and emits `blocked-invalid-fixture` or `blocked-missing-fixture` without measuring if parsing fails.

```json
{
  "name": "optional fixture name; defaults to synthetic-timeline",
  "phases": [
    {
      "repeat": 1,
      "operations": [
        {
          "op": "history",
          "historyPairs": 20,
          "expectedRetained": 40
        },
        {
          "op": "append",
          "kind": "userMessage",
          "status": "done",
          "id": "root-0",
          "runId": "bench-run-0",
          "eventId": null,
          "text": "message text",
          "metadata": {
            "turn_id": "turn-0",
            "request_id": "req-0",
            "message_id": "msg-0",
            "input_kind": "root_turn",
            "replay_eligible": true,
            "history_status": "superseded"
          },
          "expectedRetainedDelta": 1
        },
        {
          "op": "update",
          "kind": "toolCall",
          "status": "done",
          "id": "answer-0",
          "runId": "bench-run-0",
          "text": "updated answer text",
          "metadata": {
            "turn_id": "turn-0"
          },
          "tool": {
            "name": "read_file",
            "input": {},
            "output": {}
          },
          "expectedRetainedDelta": 0
        },
        {
          "op": "replay",
          "targetRequestId": "req-0",
          "targetTurnId": "turn-0",
          "targetRunId": "bench-run-0",
          "targetMessageId": "msg-0",
          "expectedRetainedDelta": -4
        }
      ],
      "postOperations": [
        {
          "op": "replay",
          "targetRequestId": "req-{r}",
          "targetTurnId": "turn-{r}",
          "targetMessageId": "msg-{r}",
          "expectedRetainedDelta": -4
        }
      ]
    }
  ]
}
```

Field contract:

- `name` is optional (`string`, default `synthetic-timeline`).
- `phases` is a non-empty list. Each phase has a non-empty `operations` list, optional `repeat` (positive `int`, default `1`), and optional `postOperations` list expanded once after the phase's last repeat.
- Placeholder `{r}` is replaced in every string value recursively (including nested `metadata` and `tool` objects) with the zero-based repeat index `0..repeat-1`; in `postOperations` it is `repeat-1`.
- `op` is `history`, `append`, `update`, or `replay` (case-insensitive, default `append`).
- `history` requires `historyPairs` (non-negative `int`). Its expected retained count defaults to `historyPairs * 2` when neither expectation field is supplied.
- `append` and `update` require `id` (`string`), and may supply `eventId` (optional alias), `kind` (`userMessage`, `thinking`, `reasoning`, `toolCall`, `finalAnswer`, `plan`, `error`, or `informational`; default `finalAnswer`), `status` (`running`, `done`, `error`, or `cancelled`; default `done`), `runId`, `text` (default empty), `metadata` (optional object), and `tool` (optional object). `update` changes the event with the same canonical `id`.
- `replay` requires `targetRequestId` (`string`); `targetTurnId`, `targetRunId`, and `targetMessageId` are optional strings.
- Every `append`, `update`, and `replay` operation must declare exactly one of `expectedRetained` (absolute retained count after the operation) or `expectedRetainedDelta` (delta from the previous operation's expected retained count, starting at `0`). `history` may use either field or omit both and use `historyPairs * 2`.
- The scripted seed fixture expands to 40 history rows, 90 repeated blocks of stable-id append/update operations (400 retained rows before replay), and one replay (396 retained rows after replay; 632 operations total). Copy it outside the repository and change `repeat` for 100–400 or >400 retained-window runs; `postOperations` targets the last repeat automatically.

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
