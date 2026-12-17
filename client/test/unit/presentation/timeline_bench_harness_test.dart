import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/domain/models/timeline_snapshot.dart';
import 'package:sanad_client/features/conversations/domain/stores/device_conversation_store.dart';
import 'package:sanad_client/features/conversations/presentation/utils/timeline_apply_plan.dart';

import '../../../integration_test/perf/timeline_bench_arm.dart';
import '../../../integration_test/perf/timeline_bench_fixture.dart';
import '../../../integration_test/perf/timeline_bench_metrics.dart';
import '../../../integration_test/perf/timeline_bench_view_probe.dart';

void main() {
  test('committed fixture covers stable-id deltas, history page, and replay', () async {
    final fixture = loadTimelineBenchFixture(
      'integration_test/perf/fixtures/synthetic_timeline_bench.json',
    );
    final ops = fixture.operations.map((operation) => operation.op).toSet();
    expect(ops, containsAll(<String>['history', 'append', 'update', 'replay']));
    expect(fixture.operations.first.expectedRetained, 40);
    expect(fixture.expectedRetainedEvents, 396);
    expect(fixture.operations.length, 632);
    final stableUpdate = fixture.operations.where(
      (operation) => operation.op == 'update' && operation.id == 'answer-0',
    );
    expect(stableUpdate, hasLength(1));
    expect(
      fixture.operations.where(
        (operation) => operation.op == 'append' && operation.id == 'answer-0',
      ),
      hasLength(1),
    );

    final store = DeviceConversationStore()..activateSession('bench-session');
    addTearDown(store.dispose);
    final epoch = DateTime.utc(2026, 1, 1);
    for (var index = 0; index < fixture.operations.length; index++) {
      final operation = fixture.operations[index];
      switch (operation.op) {
        case 'history':
          store.setHistory(
            materializeBenchHistory(
              operation,
              index: index,
              sessionId: 'bench-session',
              epoch: epoch,
            ),
          );
        case 'append':
        case 'update':
          store.apply(
            materializeBenchOperationEvent(
              operation,
              index: index,
              sessionId: 'bench-session',
              epoch: epoch,
            ),
          );
        case 'replay':
          expect(
            store.applyTurnReplayAccepted(
              sessionId: 'bench-session',
              targetRequestId: operation.targetRequestId!,
              targetTurnId: operation.targetTurnId,
              targetMessageId: operation.targetMessageId,
            ),
            isTrue,
          );
        default:
          fail('unexpected fixture operation ${operation.op}');
      }
      expect(
        store.currentMessages.length,
        operation.expectedRetained,
        reason: 'operation $index ${operation.op} retained window',
      );
    }
  });

  test('absolute local fixture path loads without committing the fixture', () {
    final dir = Directory.systemTemp.createTempSync('timeline_bench_local_');
    addTearDown(() => dir.deleteSync(recursive: true));
    final localFixture = File('${dir.path}/real-data-window.json')
      ..writeAsStringSync(
        jsonEncode(<String, Object?>{
          'name': 'local-real-data',
          'phases': <Object?>[
            <String, Object?>{
              'operations': <Object?>[
                <String, Object?>{'op': 'history', 'historyPairs': 2},
              ],
            },
          ],
        }),
      );
    expect(localFixture.path, startsWith('/'));
    final fixture = loadTimelineBenchFixture(localFixture.path);
    expect(fixture.name, 'local-real-data');
    expect(fixture.operations, hasLength(1));
    expect(fixture.expectedRetainedEvents, 4);
  });

  test('benchmark arm validation fails closed for unsupported requests', () {
    final after = decideTimelineBenchArm(
      releaseMode: false,
      legacyCompiled: false,
      legacyDefine: false,
      requestedArm: 'after',
    );
    expect(after.isBlocked, isFalse);
    expect(after.arm, 'after');
    expect(after.legacyPath, isFalse);
    expect(after.baseline, 'after');
    expect(after.probeLabel, 'none');

    final pinnedBefore = decideTimelineBenchArm(
      releaseMode: false,
      legacyCompiled: false,
      legacyDefine: false,
      requestedArm: 'before',
      pinnedBase: true,
    );
    expect(pinnedBefore.isBlocked, isFalse);
    expect(pinnedBefore.arm, 'before');
    expect(pinnedBefore.legacyPath, isFalse);
    expect(pinnedBefore.baseline, 'pinned-base');
    expect(pinnedBefore.probeLabel, 'none');

    final beforeWithoutPinnedBase = decideTimelineBenchArm(
      releaseMode: false,
      legacyCompiled: false,
      legacyDefine: false,
      requestedArm: 'before',
    );
    expect(
      beforeWithoutPinnedBase.blockedStatus,
      'blocked-before-requires-pinned-base',
    );

    final pinnedWithLegacy = decideTimelineBenchArm(
      releaseMode: false,
      legacyCompiled: true,
      legacyDefine: true,
      requestedArm: 'before',
      pinnedBase: true,
    );
    expect(pinnedWithLegacy.blockedStatus, 'blocked-unsupported-probe');

    final pinnedAfter = decideTimelineBenchArm(
      releaseMode: false,
      legacyCompiled: false,
      legacyDefine: false,
      requestedArm: 'after',
      pinnedBase: true,
    );
    expect(
      pinnedAfter.blockedStatus,
      'blocked-pinned-base-requires-before-arm',
    );

    final releaseLegacyProbe = decideTimelineBenchArm(
      releaseMode: true,
      legacyCompiled: false,
      legacyDefine: true,
      requestedArm: 'after',
    );
    expect(releaseLegacyProbe.blockedStatus, 'blocked-unsupported-probe');

    final unknown = decideTimelineBenchArm(
      releaseMode: false,
      legacyCompiled: false,
      legacyDefine: false,
      requestedArm: 'legacy',
    );
    expect(unknown.blockedStatus, 'blocked-unsupported-arm');

    final oldFlag = decideTimelineBenchArm(
      releaseMode: false,
      legacyCompiled: false,
      legacyDefine: false,
      requestedArm: 'after',
      legacyBeforeFlag: true,
    );
    expect(oldFlag.blockedStatus, 'blocked-unsupported-arm');
  });

  test('legacy flag is a labelled in-AFTER projection probe, not a BEFORE baseline', () {
    final probe = decideTimelineBenchArm(
      releaseMode: false,
      legacyCompiled: true,
      legacyDefine: true,
      requestedArm: 'after',
    );
    expect(probe.isBlocked, isFalse);
    expect(probe.arm, 'after');
    expect(probe.legacyPath, isTrue);
    expect(probe.baseline, 'after');
    expect(probe.probeLabel, 'projection-fallback');
  });

  test('pinned-base probe build stays portable without plan or work APIs', () {
    final template = File(
      'integration_test/perf/pinned_base_probe.dart.template',
    ).readAsStringSync();
    expect(template, contains('bool get isPinnedBase => true;'));
    expect(template, contains("import 'timeline_bench_work.dart';"));
    expect(template, isNot(contains('timeline_apply_plan.dart')));
    for (final path in <String>[
      'integration_test/perf/timeline_structural_benchmark_test.dart',
      'integration_test/perf/timeline_bench_metrics.dart',
      'integration_test/perf/timeline_bench_arm.dart',
      'integration_test/perf/timeline_bench_work.dart',
      'integration_test/perf/timeline_bench_view_probe.dart',
    ]) {
      final source = File(path).readAsStringSync();
      if (path.endsWith('view_probe.dart')) {
        // The current probe is the only file allowed to read plan internals;
        // pinned-base runs replace it with the portable template above.
        expect(source, contains('timeline_apply_plan.dart'));
      } else {
        expect(
          source,
          isNot(contains('timeline_apply_plan.dart')),
          reason: '$path must compile in a pinned-base checkout',
        );
      }
    }
  });

  test('legacy compile-time arm forces full fallback only when enabled', () {
    final event = CanonicalEvent(
      id: 'answer-1',
      kind: EventKind.finalAnswer,
      text: 'answer',
      timestamp: DateTime.utc(2026, 1, 1),
      sessionId: 'bench-session',
    );
    final previous = TimelineSnapshot<CanonicalEvent>.fromList(
      const <CanonicalEvent>[],
      lineage: Object(),
    );
    final next = previous.append(event);
    final plan = buildTimelineApplyPlan(
      previousEvents: previous,
      nextEvents: next,
      previousItems: const [],
      openAnchorIndex: 0,
      isOpeningSession: true,
      isHistoricalAppend: false,
      hasNewerHistory: false,
      savedAnchorEventId: null,
      anchorPresentBefore: false,
      activityEligible: false,
      includeActivityItem: false,
    );
    if (kTimelineLegacyBenchmarkArm) {
      expect(plan.work.fastPath, TimelineFastPath.fullFallback);
      expect(plan.work.fallbackReason, TimelineFallbackReason.legacyArm);
    } else {
      expect(plan.work.fastPath, TimelineFastPath.newItemAppend);
      expect(plan.work.fallbackReason, isNull);
    }
  });

  test('metrics expose owning-boundary work and retained window verification', () {
    final event = CanonicalEvent(
      id: 'answer-1',
      kind: EventKind.finalAnswer,
      text: 'answer',
      timestamp: DateTime.utc(2026, 1, 1),
      sessionId: 'bench-session',
    );
    final previous = TimelineSnapshot<CanonicalEvent>.fromList(
      const <CanonicalEvent>[],
      lineage: Object(),
    );
    final next = TimelineSnapshot<CanonicalEvent>.fromList(
      <CanonicalEvent>[event],
      lineage: Object(),
    );
    final plan = buildTimelineApplyPlan(
      previousEvents: previous,
      nextEvents: next,
      previousItems: const [],
      openAnchorIndex: 0,
      isOpeningSession: true,
      isHistoricalAppend: true,
      hasNewerHistory: false,
      savedAnchorEventId: null,
      anchorPresentBefore: false,
      activityEligible: false,
      includeActivityItem: false,
    );
    final metrics = TimelineBenchMetrics()..setExpectedOperations(1);
    metrics.recordStoreBaseline(<String, int>{'messagePublications': 0});
    metrics.recordOperation(
      work: benchWorkFromPlanWork(plan.work),
      retainedEvents: 1,
      expectedRetained: 1,
      delivered: true,
      cubitSynchronized: true,
      storeCounters: <String, int>{'messagePublications': 1},
    );
    final json = metrics.toJson(
      arm: 'after',
      fixtureName: 'fixture',
      eventCount: 1,
      refreshBudgetMs: 16,
    );
    expect(json['status'], 'completed');
    final operations = json['operations']! as Map<String, Object?>;
    expect(operations['delivered'], 1);
    expect(operations['deliveryAndRetentionVerified'], isTrue);
    expect(operations['finalRetainedEvents'], 1);
    final copyCounters = json['copyCounters']! as Map<String, Object?>;
    expect(copyCounters, contains('snapshotDirectoryCopies'));
    expect(copyCounters, contains('itemSnapshotDirectoryCopies'));
    expect(copyCounters, isNot(contains('reusedListPublications')));
    final ownerWork = json['ownerWork']! as Map<String, Object?>;
    expect(ownerWork['viewInstrumented'], isTrue);
    expect(ownerWork['storeInstrumented'], isTrue);
    final view = ownerWork['view']! as Map<String, Object?>;
    expect(view['instrumented'], isTrue);
    expect(view['plans'], 1);
    final fallbackReasons = view['fallbackReasons']! as Map<String, int>;
    expect(fallbackReasons[TimelineFallbackReason.lineageMismatch], 1);
    final store = ownerWork['store']! as Map<String, int>;
    expect(store['messagePublications'], 1);
  });

  test('pinned-base metrics label absent instrumentation instead of zeros', () {
    final metrics = TimelineBenchMetrics()
      ..setExpectedOperations(1)
      ..setOwnerInstrumentation(view: false, store: false);
    metrics.recordStoreBaseline(const <String, int>{});
    metrics.recordOperation(
      work: null,
      retainedEvents: 40,
      expectedRetained: 40,
      delivered: true,
      cubitSynchronized: true,
      storeCounters: const <String, int>{},
    );
    final json = metrics.toJson(
      arm: 'before',
      legacyPath: false,
      baseline: 'pinned-base',
      probeLabel: 'none',
      fixtureName: 'fixture',
      eventCount: 40,
      refreshBudgetMs: 16,
    );
    expect(json['status'], 'completed');
    expect(json['baseline'], 'pinned-base');
    expect(json['probeLabel'], 'none');
    final operations = json['operations']! as Map<String, Object?>;
    expect(operations['delivered'], 1);
    expect(operations['missingWork'], 0);
    expect(operations['deliveryAndRetentionVerified'], isTrue);
    final ownerWork = json['ownerWork']! as Map<String, Object?>;
    expect(ownerWork['viewInstrumented'], isFalse);
    expect(ownerWork['storeInstrumented'], isFalse);
    final view = ownerWork['view']! as Map<String, Object?>;
    expect(view['instrumented'], isFalse);
    expect(view['plans'], 0);
  });
}
