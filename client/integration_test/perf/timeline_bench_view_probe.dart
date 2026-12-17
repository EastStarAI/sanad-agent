import 'package:sanad_client/features/conversations/presentation/utils/timeline_apply_plan.dart';

import 'timeline_bench_work.dart';

/// Reads owner work from the current plan observer and preserves the legacy
/// compile-time projection-fallback probe as a labelled AFTER-only arm.
class TimelineBenchViewProbe {
  bool get isPinnedBase => false;
  bool get supportsOwnerWork => true;
  bool get legacyCompiled => kTimelineLegacyBenchmarkArm;

  final List<TimelineApplyPlan> _plans = <TimelineApplyPlan>[];

  void start() {
    _plans.clear();
    timelineApplyPlanObserver = _plans.add;
  }

  void stop() {
    timelineApplyPlanObserver = null;
  }

  int get observedPlans => _plans.length;

  TimelineBenchWork? latestWork() => _plans.isEmpty ? null : benchWorkFromPlanWork(_plans.last.work);
}

TimelineBenchWork benchWorkFromPlanWork(TimelineApplyWork work) {
  return TimelineBenchWork(<String, Object?>{
    'fastPath': work.fastPath.name,
    'fallbackReason': work.fallbackReason,
    'projectedEventCount': work.projectedEventCount,
    'previousIdSetRebuilt': work.previousIdSetRebuilt,
    'previousItemMapRebuilt': work.previousItemMapRebuilt,
    'eventIdIndexBuilds': work.eventIdIndexBuilds,
    'eventIdIndexEntries': work.eventIdIndexEntries,
    'eventIdIndexScans': work.eventIdIndexScans,
    'eventIdIndexReuses': work.eventIdIndexReuses,
    'eventIdIndexExtends': work.eventIdIndexExtends,
    'itemIndexBuilds': work.itemIndexBuilds,
    'itemIndexEntries': work.itemIndexEntries,
    'itemIndexScans': work.itemIndexScans,
    'itemIndexReuses': work.itemIndexReuses,
    'itemIndexExtends': work.itemIndexExtends,
    'allocationEntries': work.allocationEntries,
    'previousItemLookupEntries': work.previousItemLookupEntries,
    'toolGroupBuilds': work.toolGroupBuilds,
    'memberCopyEntries': work.memberCopyEntries,
    'toolSummaryMemberVisits': work.toolSummaryMemberVisits,
    'projectionClassificationVisits': work.projectionClassificationVisits,
    'snapshotDirectoryCopies': work.snapshotDirectoryCopies,
    'snapshotElementCopies': work.snapshotElementCopies,
    'itemSnapshotDirectoryCopies': work.itemSnapshotDirectoryCopies,
    'itemSnapshotElementCopies': work.itemSnapshotElementCopies,
    'nextSnapshotLogicalDirectoryEntries': work.nextSnapshotLogicalDirectoryEntries,
    'itemSnapshotLogicalDirectoryEntries': work.itemSnapshotLogicalDirectoryEntries,
    'runningScanVisits': work.runningScanVisits,
    'replayRootScanVisits': work.replayRootScanVisits,
    'anchorScanVisits': work.anchorScanVisits,
    'comparedDirectoryEntries': work.comparedDirectoryEntries,
    'comparedElementEntries': work.comparedElementEntries,
  });
}
