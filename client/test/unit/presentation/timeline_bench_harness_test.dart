import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/domain/models/timeline_snapshot.dart';
import 'package:sanad_client/features/conversations/domain/stores/device_conversation_store.dart';
import 'package:sanad_client/features/conversations/presentation/utils/timeline_apply_plan.dart';

import '../../../integration_test/perf/timeline_bench_arm.dart';
import '../../../integration_test/perf/timeline_bench_fixture.dart';
import '../../../integration_test/perf/timeline_bench_metrics.dart';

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

    final before = decideTimelineBenchArm(
      releaseMode: false,
      legacyCompiled: true,
      legacyDefine: true,
      requestedArm: 'before',
    );
    expect(before.isBlocked, isFalse);
    expect(before.arm, 'before');
    expect(before.legacyPath, isTrue);

    final beforeWithoutLegacy = decideTimelineBenchArm(
      releaseMode: false,
      legacyCompiled: false,
      legacyDefine: false,
      requestedArm: 'before',
    );
    expect(beforeWithoutLegacy.blockedStatus, 'blocked-unsupported-arm');

    final beforeInRelease = decideTimelineBenchArm(
      releaseMode: true,
      legacyCompiled: false,
      legacyDefine: true,
      requestedArm: 'before',
    );
    expect(beforeInRelease.blockedStatus, 'blocked-unsupported-arm');

    final mismatched = decideTimelineBenchArm(
      releaseMode: false,
      legacyCompiled: true,
      legacyDefine: true,
      requestedArm: 'after',
    );
    expect(mismatched.blockedStatus, 'blocked-arm-mismatch');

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
      plan: plan,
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
    final view = ownerWork['view']! as Map<String, Object?>;
    expect(view['plans'], 1);
    final fallbackReasons = view['fallbackReasons']! as Map<String, int>;
    expect(fallbackReasons[TimelineFallbackReason.lineageMismatch], 1);
    final store = ownerWork['store']! as Map<String, int>;
    expect(store['messagePublications'], 1);
  });
}
