import 'dart:convert';
import 'dart:io';
import 'dart:ui';

import 'timeline_bench_work.dart';

/// Collects profile-mode frame timings, owning-boundary work counters, and
/// sampled memory for the timeline benchmark. Only aggregates are emitted: no
/// message content, paths, or credentials.
class TimelineBenchMetrics {
  final List<FrameTiming> _frames = <FrameTiming>[];
  int _peakRss = 0;
  int _expectedOperations = 0;
  int _deliveredOperations = 0;
  int _missingPlans = 0;
  int _missingWork = 0;
  bool _viewInstrumented = true;
  bool _storeInstrumented = true;
  int _retentionMismatches = 0;
  int _cubitSyncFailures = 0;
  bool _hasRetained = false;
  int _minRetainedEvents = 0;
  int _maxRetainedEvents = 0;
  int _finalRetainedEvents = 0;
  Map<String, int> _storeBaseline = const <String, int>{};
  Map<String, int> _storeLatest = const <String, int>{};

  final Map<String, int> _fastPathCounts = <String, int>{};
  final Map<String, int> _fallbackReasonCounts = <String, int>{};
  int _observedPlans = 0;
  int _projectedEventCount = 0;
  int _previousIdSetRebuilds = 0;
  int _previousItemMapRebuilds = 0;
  int _eventIdIndexBuilds = 0;
  int _eventIdIndexEntries = 0;
  int _eventIdIndexScans = 0;
  int _eventIdIndexReuses = 0;
  int _eventIdIndexExtends = 0;
  int _itemIndexBuilds = 0;
  int _itemIndexEntries = 0;
  int _itemIndexScans = 0;
  int _itemIndexReuses = 0;
  int _itemIndexExtends = 0;
  int _allocationEntries = 0;
  int _previousItemLookupEntries = 0;
  int _toolGroupBuilds = 0;
  int _memberCopyEntries = 0;
  int _toolSummaryMemberVisits = 0;
  int _projectionClassificationVisits = 0;
  int _snapshotDirectoryCopies = 0;
  int _snapshotElementCopies = 0;
  int _itemSnapshotDirectoryCopies = 0;
  int _itemSnapshotElementCopies = 0;
  int _nextSnapshotLogicalDirectoryEntries = 0;
  int _itemSnapshotLogicalDirectoryEntries = 0;
  int _runningScanVisits = 0;
  int _replayRootScanVisits = 0;
  int _anchorScanVisits = 0;
  int _comparedDirectoryEntries = 0;
  int _comparedElementEntries = 0;

  void setExpectedOperations(int count) {
    _expectedOperations = count;
  }

  /// Declares whether the running probe provides owner-work counters. A
  /// pinned-base checkout reports both as false so its JSON never presents
  /// absent instrumentation as measured zeros.
  void setOwnerInstrumentation({required bool view, required bool store}) {
    _viewInstrumented = view;
    _storeInstrumented = store;
  }

  void recordStoreBaseline(Map<String, int> counters) {
    _storeBaseline = Map<String, int>.of(counters);
    _storeLatest = Map<String, int>.of(counters);
  }

  void onTimings(List<FrameTiming> timings) {
    _frames.addAll(timings);
  }

  void sampleMemory() {
    final rss = ProcessInfo.currentRss;
    if (rss > _peakRss) _peakRss = rss;
  }

  static void _add(Map<String, int> counts, String key) {
    counts[key] = (counts[key] ?? 0) + 1;
  }

  /// Records one scripted operation after checking that it was delivered
  /// through the real store -> cubit -> view path and that the retained window
  /// matched the fixture expectation.
  void recordOperation({
    required TimelineBenchWork? work,
    required int retainedEvents,
    required int expectedRetained,
    required bool delivered,
    required bool cubitSynchronized,
    required Map<String, int> storeCounters,
  }) {
    if (delivered) {
      _deliveredOperations += 1;
    } else {
      _missingPlans += 1;
    }
    if (_viewInstrumented && work == null) _missingWork += 1;
    if (!cubitSynchronized) _cubitSyncFailures += 1;
    if (retainedEvents != expectedRetained) {
      _retentionMismatches += 1;
    }
    if (!_hasRetained) {
      _minRetainedEvents = retainedEvents;
      _maxRetainedEvents = retainedEvents;
      _hasRetained = true;
    } else {
      if (retainedEvents < _minRetainedEvents) _minRetainedEvents = retainedEvents;
      if (retainedEvents > _maxRetainedEvents) _maxRetainedEvents = retainedEvents;
    }
    _finalRetainedEvents = retainedEvents;
    _storeLatest = Map<String, int>.of(storeCounters);
    if (work == null) return;
    _observedPlans += 1;
    _add(_fastPathCounts, work.fastPath);
    if (work.fastPath == 'fullFallback') {
      _add(
        _fallbackReasonCounts,
        work.fallbackReason ?? 'unknownFallbackReason',
      );
    }
    _projectedEventCount += work.projectedEventCount;
    if (work.previousIdSetRebuilt) _previousIdSetRebuilds += 1;
    if (work.previousItemMapRebuilt) _previousItemMapRebuilds += 1;
    _eventIdIndexBuilds += work.eventIdIndexBuilds;
    _eventIdIndexEntries += work.eventIdIndexEntries;
    _eventIdIndexScans += work.eventIdIndexScans;
    _eventIdIndexReuses += work.eventIdIndexReuses;
    _eventIdIndexExtends += work.eventIdIndexExtends;
    _itemIndexBuilds += work.itemIndexBuilds;
    _itemIndexEntries += work.itemIndexEntries;
    _itemIndexScans += work.itemIndexScans;
    _itemIndexReuses += work.itemIndexReuses;
    _itemIndexExtends += work.itemIndexExtends;
    _allocationEntries += work.allocationEntries;
    _previousItemLookupEntries += work.previousItemLookupEntries;
    _toolGroupBuilds += work.toolGroupBuilds;
    _memberCopyEntries += work.memberCopyEntries;
    _toolSummaryMemberVisits += work.toolSummaryMemberVisits;
    _projectionClassificationVisits += work.projectionClassificationVisits;
    _snapshotDirectoryCopies += work.snapshotDirectoryCopies;
    _snapshotElementCopies += work.snapshotElementCopies;
    _itemSnapshotDirectoryCopies += work.itemSnapshotDirectoryCopies;
    _itemSnapshotElementCopies += work.itemSnapshotElementCopies;
    _nextSnapshotLogicalDirectoryEntries += work.nextSnapshotLogicalDirectoryEntries;
    _itemSnapshotLogicalDirectoryEntries += work.itemSnapshotLogicalDirectoryEntries;
    _runningScanVisits += work.runningScanVisits;
    _replayRootScanVisits += work.replayRootScanVisits;
    _anchorScanVisits += work.anchorScanVisits;
    _comparedDirectoryEntries += work.comparedDirectoryEntries;
    _comparedElementEntries += work.comparedElementEntries;
  }

  static double _percentile(List<double> sorted, double p) {
    if (sorted.isEmpty) return 0;
    final index = ((sorted.length - 1) * p).round();
    return sorted[index];
  }

  Map<String, int> _storeDelta() {
    final delta = <String, int>{};
    for (final entry in _storeLatest.entries) {
      delta[entry.key] = entry.value - (_storeBaseline[entry.key] ?? 0);
    }
    return delta;
  }

  bool get _deliveryAndRetentionVerified =>
      _missingPlans == 0 &&
      _missingWork == 0 &&
      _retentionMismatches == 0 &&
      _cubitSyncFailures == 0 &&
      _deliveredOperations == _expectedOperations;

  Map<String, Object?> toJson({
    required String arm,
    required String fixtureName,
    required int eventCount,
    required double refreshBudgetMs,
    bool legacyPath = false,
    String baseline = 'after',
    String probeLabel = 'none',
  }) {
    final build = _frames.map((f) => f.buildDuration.inMicroseconds / 1000).toList()..sort();
    final raster = _frames.map((f) => f.rasterDuration.inMicroseconds / 1000).toList()..sort();
    final overBudget = _frames.where((f) {
      final totalMs = (f.buildDuration + f.rasterDuration).inMicroseconds / 1000;
      return totalMs > refreshBudgetMs;
    }).length;
    final verified = _deliveryAndRetentionVerified;
    return <String, Object?>{
      'status': verified ? 'completed' : 'blocked-harness-validation',
      'arm': arm,
      'legacyPath': legacyPath,
      'baseline': baseline,
      'probeLabel': probeLabel,
      'fixture': fixtureName,
      'eventCount': eventCount,
      'frames': _frames.length,
      'refreshBudgetMs': refreshBudgetMs,
      'buildMs': <String, double>{
        'p50': _percentile(build, 0.50),
        'p95': _percentile(build, 0.95),
        'max': build.isEmpty ? 0 : build.last,
      },
      'rasterMs': <String, double>{
        'p50': _percentile(raster, 0.50),
        'p95': _percentile(raster, 0.95),
        'max': raster.isEmpty ? 0 : raster.last,
      },
      'overBudgetFrames': overBudget,
      'operations': <String, Object?>{
        'expected': _expectedOperations,
        'delivered': _deliveredOperations,
        'missingPlans': _missingPlans,
        'missingWork': _missingWork,
        'cubitSyncFailures': _cubitSyncFailures,
        'retentionMismatches': _retentionMismatches,
        'deliveryAndRetentionVerified': verified,
        'minRetainedEvents': _minRetainedEvents,
        'maxRetainedEvents': _maxRetainedEvents,
        'finalRetainedEvents': _finalRetainedEvents,
      },
      'copyCounters': <String, Object?>{
        'snapshotDirectoryCopies': _snapshotDirectoryCopies,
        'snapshotElementCopies': _snapshotElementCopies,
        'itemSnapshotDirectoryCopies': _itemSnapshotDirectoryCopies,
        'itemSnapshotElementCopies': _itemSnapshotElementCopies,
        'nextSnapshotLogicalDirectoryEntries': _nextSnapshotLogicalDirectoryEntries,
        'itemSnapshotLogicalDirectoryEntries': _itemSnapshotLogicalDirectoryEntries,
        'allocationEntries': _allocationEntries,
        'memberCopyEntries': _memberCopyEntries,
        'previousItemLookupEntries': _previousItemLookupEntries,
      },
      'ownerWork': <String, Object?>{
        'viewInstrumented': _viewInstrumented,
        'storeInstrumented': _storeInstrumented,
        'view': <String, Object?>{
          'instrumented': _viewInstrumented,
          'plans': _observedPlans,
          'fastPaths': Map<String, int>.of(_fastPathCounts),
          'fallbackReasons': Map<String, int>.of(_fallbackReasonCounts),
          'projectedEventCount': _projectedEventCount,
          'previousIdSetRebuilds': _previousIdSetRebuilds,
          'previousItemMapRebuilds': _previousItemMapRebuilds,
          'eventIdIndexBuilds': _eventIdIndexBuilds,
          'eventIdIndexEntries': _eventIdIndexEntries,
          'eventIdIndexScans': _eventIdIndexScans,
          'eventIdIndexReuses': _eventIdIndexReuses,
          'eventIdIndexExtends': _eventIdIndexExtends,
          'itemIndexBuilds': _itemIndexBuilds,
          'itemIndexEntries': _itemIndexEntries,
          'itemIndexScans': _itemIndexScans,
          'itemIndexReuses': _itemIndexReuses,
          'itemIndexExtends': _itemIndexExtends,
          'allocationEntries': _allocationEntries,
          'previousItemLookupEntries': _previousItemLookupEntries,
          'toolGroupBuilds': _toolGroupBuilds,
          'memberCopyEntries': _memberCopyEntries,
          'toolSummaryMemberVisits': _toolSummaryMemberVisits,
          'projectionClassificationVisits': _projectionClassificationVisits,
          'snapshotDirectoryCopies': _snapshotDirectoryCopies,
          'snapshotElementCopies': _snapshotElementCopies,
          'itemSnapshotDirectoryCopies': _itemSnapshotDirectoryCopies,
          'itemSnapshotElementCopies': _itemSnapshotElementCopies,
          'nextSnapshotLogicalDirectoryEntries': _nextSnapshotLogicalDirectoryEntries,
          'itemSnapshotLogicalDirectoryEntries': _itemSnapshotLogicalDirectoryEntries,
          'runningScanVisits': _runningScanVisits,
          'replayRootScanVisits': _replayRootScanVisits,
          'anchorScanVisits': _anchorScanVisits,
          'comparedDirectoryEntries': _comparedDirectoryEntries,
          'comparedElementEntries': _comparedElementEntries,
        },
        'store': _storeDelta(),
      },
      'peakRssBytes': _peakRss,
    };
  }
}

/// Writes the aggregate JSON to the optional benchmark output path.
void writeTimelineBenchJson(Map<String, Object?> payload, String outputPath) {
  final encoded = const JsonEncoder.withIndent('  ').convert(payload);
  if (outputPath.isNotEmpty) {
    File(outputPath).writeAsStringSync(encoded);
  }
  // ignore: avoid_print
  print('TIMELINE_BENCH_JSON:${jsonEncode(payload)}');
}
