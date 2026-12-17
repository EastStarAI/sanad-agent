import 'dart:ui' show FrameTiming, Rect;

import 'package:sanad_client/features/conversations/presentation/widgets/markdown_render_probe.dart';
import 'markdown_perf_fixture.dart';

/// Predeclared 60 Hz refresh budget used for `over_budget_frames`.
const int markdownBenchRefreshBudgetMicros = 16667;

/// Predeclared matched cadence deadline tolerance for both arms (5 ms).
///
/// A streaming chunk or terminal settle delivery is a missed deadline when its
/// non-negative lateness relative to the scheduled deadline exceeds this value.
/// Both arms use the same tolerance; a pass or run with any missed deadline is
/// ineligible for paired comparison and must be repeated.
const int markdownBenchCadenceToleranceMicros = 5000;

/// Harness scroll behavior mode. Follow-tail is the default/primary G8 mode;
/// static mode is opt-in for secondary comparison.
enum MarkdownPerfScrollMode {
  followTail('follow'),
  staticView('static');

  const MarkdownPerfScrollMode(this.id);

  final String id;

  static MarkdownPerfScrollMode parse(String raw) {
    switch (raw) {
      case 'follow':
        return MarkdownPerfScrollMode.followTail;
      case 'static':
        return MarkdownPerfScrollMode.staticView;
      default:
        throw FormatException(
          'SANAD_MD_BENCH_SCROLL_MODE must be "follow" or "static", got "$raw"',
        );
    }
  }
}

/// Aggregate snapshot of the in-process [MarkdownRenderProbe] counters.
class MarkdownProbeSnapshot {
  const MarkdownProbeSnapshot({
    required this.parseCalls,
    required this.parsedSourceUnits,
    required this.buildCalls,
    required this.builtSourceUnits,
    required this.materializationReads,
    required this.materializedSourceUnits,
    required this.directionScans,
    required this.fallbackRevisions,
    required this.fallbackReasons,
    required this.cacheHits,
    required this.cacheMisses,
    required this.promotions,
    required this.completedBlockBuilds,
    required this.tailBuilds,
  });

  factory MarkdownProbeSnapshot.fromProbe(MarkdownRenderProbe probe) {
    return MarkdownProbeSnapshot(
      parseCalls: probe.parseCalls,
      parsedSourceUnits: probe.parsedSourceUnits,
      buildCalls: probe.buildCalls,
      builtSourceUnits: probe.builtSourceUnits,
      materializationReads: probe.materializationReads,
      materializedSourceUnits: probe.materializedSourceUnits,
      directionScans: probe.directionScans,
      fallbackRevisions: probe.fallbackRevisions,
      fallbackReasons: Map<String, int>.unmodifiable(probe.fallbackReasons),
      cacheHits: probe.cacheHits,
      cacheMisses: probe.cacheMisses,
      promotions: probe.promotions,
      completedBlockBuilds: probe.completedBlockBuilds,
      tailBuilds: probe.tailBuilds,
    );
  }

  final int parseCalls;
  final int parsedSourceUnits;
  final int buildCalls;
  final int builtSourceUnits;
  final int materializationReads;
  final int materializedSourceUnits;
  final int directionScans;
  final int fallbackRevisions;
  final Map<String, int> fallbackReasons;
  final int cacheHits;
  final int cacheMisses;
  final int promotions;
  final int completedBlockBuilds;
  final int tailBuilds;

  MarkdownProbeSnapshot minus(MarkdownProbeSnapshot before) {
    return MarkdownProbeSnapshot(
      parseCalls: parseCalls - before.parseCalls,
      parsedSourceUnits: parsedSourceUnits - before.parsedSourceUnits,
      buildCalls: buildCalls - before.buildCalls,
      builtSourceUnits: builtSourceUnits - before.builtSourceUnits,
      materializationReads: materializationReads - before.materializationReads,
      materializedSourceUnits: materializedSourceUnits - before.materializedSourceUnits,
      directionScans: directionScans - before.directionScans,
      fallbackRevisions: fallbackRevisions - before.fallbackRevisions,
      fallbackReasons: _diffCountMaps(fallbackReasons, before.fallbackReasons),
      cacheHits: cacheHits - before.cacheHits,
      cacheMisses: cacheMisses - before.cacheMisses,
      promotions: promotions - before.promotions,
      completedBlockBuilds: completedBlockBuilds - before.completedBlockBuilds,
      tailBuilds: tailBuilds - before.tailBuilds,
    );
  }

  Map<String, Object> toJson() {
    return <String, Object>{
      'parse_calls': parseCalls,
      'parsed_source_units': parsedSourceUnits,
      'build_calls': buildCalls,
      'built_source_units': builtSourceUnits,
      'materialization_reads': materializationReads,
      'materialized_source_units': materializedSourceUnits,
      'direction_scans': directionScans,
      'fallback_revisions': fallbackRevisions,
      'fallback_reasons': _sortedCountMap(fallbackReasons),
      'cache_hits': cacheHits,
      'cache_misses': cacheMisses,
      'promotions': promotions,
      'completed_block_builds': completedBlockBuilds,
      'tail_builds': tailBuilds,
    };
  }
}

/// Aggregate prefix-parity result for the local-only real-fixture mode.
///
/// Carries only counts and bounded identifiers; fixture content and paths never
/// enter the summary.
class MarkdownParityResult {
  const MarkdownParityResult({
    required this.prefixesChecked,
    required this.mismatchCount,
    required this.firstMismatchWorkload,
    required this.firstMismatchWorkloadIndex,
    required this.firstMismatchChunkIndex,
    required this.firstMismatchReason,
  });

  final int prefixesChecked;
  final int mismatchCount;
  final String? firstMismatchWorkload;
  final int? firstMismatchWorkloadIndex;
  final int? firstMismatchChunkIndex;
  final String? firstMismatchReason;

  bool get passed => mismatchCount == 0;

  void requirePassed() {
    if (passed) return;
    throw StateError(
      'markdown prefix parity failed: mismatch_count=$mismatchCount '
      'workload=${firstMismatchWorkload ?? 'none'} '
      'workload_index=${firstMismatchWorkloadIndex ?? -1} '
      'chunk_index=${firstMismatchChunkIndex ?? -1} '
      'reason=${firstMismatchReason ?? 'none'}',
    );
  }

  Map<String, Object?> toJson() {
    return <String, Object?>{
      'prefixes_checked': prefixesChecked,
      'mismatch_count': mismatchCount,
      'first_mismatch_workload': firstMismatchWorkload,
      'first_mismatch_workload_index': firstMismatchWorkloadIndex,
      'first_mismatch_chunk_index': firstMismatchChunkIndex,
      'first_mismatch_reason': firstMismatchReason,
    };
  }
}

/// One pass's scheduled-delivery lateness readings in microseconds.
class MarkdownPerfPacingSample {
  const MarkdownPerfPacingSample({
    required this.chunkLatenessUs,
    required this.settleLatenessUs,
  });

  final List<int> chunkLatenessUs;
  final int settleLatenessUs;
}

/// Pure frame aggregates for one stream of captures.
Map<String, Object> summarizeFrameTimings(Iterable<FrameTiming> timings) {
  final frames = timings.toList(growable: false);
  if (frames.isEmpty) {
    throw StateError('cannot summarize an empty frame timing list');
  }
  final buildUs = frames.map((frame) => frame.buildDuration.inMicroseconds).toList(growable: false);
  final rasterUs = frames.map((frame) => frame.rasterDuration.inMicroseconds).toList(growable: false);
  final spanUs = frames.map((frame) => frame.totalSpan.inMicroseconds).toList(growable: false);
  final overBudget = spanUs.where((value) => value > markdownBenchRefreshBudgetMicros).length;
  return <String, Object>{
    'count': frames.length,
    'refresh_budget_us': markdownBenchRefreshBudgetMicros,
    'over_budget_frames': overBudget,
    'build_us': _stats(buildUs),
    'raster_us': _stats(rasterUs),
    'frame_span_us': _stats(spanUs),
  };
}

/// Aggregates cadence lateness and missed deadlines under the predeclared
/// matched tolerance. Positive lateness means delivery happened after the
/// scheduled `index * cadenceMs` (or settle) deadline.
Map<String, Object> summarizeMarkdownPacing(
  Iterable<MarkdownPerfPacingSample> samples,
) {
  final sampleList = samples.toList(growable: false);
  if (sampleList.isEmpty) {
    throw StateError('cannot summarize empty cadence pacing');
  }
  final chunkLateness = <int>[];
  final settleLateness = <int>[];
  for (final sample in sampleList) {
    if (sample.chunkLatenessUs.isEmpty) {
      throw StateError('cadence pacing requires streaming deadlines');
    }
    for (final lateness in sample.chunkLatenessUs) {
      if (lateness < 0) {
        throw ArgumentError.value(lateness, 'chunkLatenessUs', 'must be non-negative');
      }
      chunkLateness.add(lateness);
    }
    if (sample.settleLatenessUs < 0) {
      throw ArgumentError.value(sample.settleLatenessUs, 'settleLatenessUs', 'must be non-negative');
    }
    settleLateness.add(sample.settleLatenessUs);
  }
  final streamingMissed = chunkLateness
      .where((value) => value > markdownBenchCadenceToleranceMicros)
      .length;
  final settleMissed = settleLateness
      .where((value) => value > markdownBenchCadenceToleranceMicros)
      .length;
  final missedDeadlines = streamingMissed + settleMissed;
  return <String, Object>{
    'deadline_tolerance_us': markdownBenchCadenceToleranceMicros,
    'total_deadlines': chunkLateness.length + settleLateness.length,
    'streaming_deadlines': chunkLateness.length,
    'streaming_lateness_us': _stats(chunkLateness),
    'streaming_missed_deadlines': streamingMissed,
    'settle_deadlines': settleLateness.length,
    'settle_lateness_us': _stats(settleLateness),
    'settle_missed_deadlines': settleMissed,
    'missed_deadlines': missedDeadlines,
    'eligible': missedDeadlines == 0,
  };
}

/// Counts non-empty row rectangles that intersect the viewport rectangle.
int countVisibleRowRects(Iterable<Rect> rowRects, Rect viewportRect) {
  if (viewportRect.isEmpty) return 0;
  return rowRects.where((rect) => !rect.isEmpty && rect.overlaps(viewportRect)).length;
}

/// Builds one pass entry: separated streaming/terminal frames, cadence pacing,
/// measured row counts, probe counters and settle work only.
Map<String, Object> buildMarkdownPerfPassSummary({
  required MarkdownPerfWorkload workload,
  required int workloadIndex,
  required String cacheState,
  required int cadenceMs,
  required int chunkCount,
  required List<int> chunkLatenessUs,
  required int settleLatenessUs,
  required int mountedRows,
  required int visibleRows,
  required MarkdownPerfScrollMode scrollMode,
  required int scrollJumps,
  required MarkdownProbeSnapshot probe,
  required MarkdownProbeSnapshot settleWork,
  required Iterable<FrameTiming> streamingFrameTimings,
  required Iterable<FrameTiming> terminalFrameTimings,
}) {
  if (workloadIndex < 0) {
    throw ArgumentError.value(workloadIndex, 'workloadIndex', 'must be non-negative');
  }
  if (chunkLatenessUs.length != chunkCount) {
    throw ArgumentError.value(
      chunkLatenessUs.length,
      'chunkLatenessUs',
      'must match chunkCount $chunkCount',
    );
  }
  if (mountedRows <= 0 || visibleRows < 0 || visibleRows > mountedRows) {
    throw ArgumentError(
      'row counts must have mountedRows > 0 and 0 <= visibleRows <= mountedRows',
    );
  }
  if (scrollJumps < 0) {
    throw ArgumentError.value(scrollJumps, 'scrollJumps', 'must be non-negative');
  }
  if (scrollMode == MarkdownPerfScrollMode.staticView && scrollJumps != 0) {
    throw ArgumentError.value(
      scrollJumps,
      'scrollJumps',
      'must be zero in static scroll mode',
    );
  }
  final streamingFrames = streamingFrameTimings.toList(growable: false);
  if (streamingFrames.isEmpty) {
    throw ArgumentError.value(streamingFrames, 'streamingFrameTimings', 'must not be empty');
  }
  final terminalFrames = terminalFrameTimings.toList(growable: false);
  if (terminalFrames.isEmpty) {
    throw ArgumentError.value(terminalFrames, 'terminalFrameTimings', 'must not be empty');
  }
  return <String, Object>{
    'workload': workload.id,
    'workload_index': workloadIndex,
    'cache_state': cacheState,
    'cadence_ms': cadenceMs,
    'chunk_count': chunkCount,
    'rows': <String, Object>{
      'mounted': mountedRows,
      'visible': visibleRows,
    },
    'scroll_work': <String, Object>{
      'mode': scrollMode.id,
      'jumps': scrollJumps,
    },
    'streaming_frames': summarizeFrameTimings(streamingFrames),
    'terminal_frame': summarizeFrameTimings(terminalFrames),
    'pacing': summarizeMarkdownPacing(<MarkdownPerfPacingSample>[
      MarkdownPerfPacingSample(
        chunkLatenessUs: chunkLatenessUs,
        settleLatenessUs: settleLatenessUs,
      ),
    ]),
    'probe': probe.toJson(),
    'settle_work': settleWork.toJson(),
  };
}

/// Builds the per-run aggregate JSON summary (no content, paths or raw ids).
Map<String, Object> buildMarkdownPerfSummary({
  required String arm,
  required MarkdownPerfScrollMode scrollMode,
  required List<Map<String, Object>> passes,
  required List<MarkdownPerfPacingSample> pacingSamples,
  required int peakMemoryBytes,
}) {
  if (arm != 'before' && arm != 'after') {
    throw ArgumentError.value(arm, 'arm', 'must be before or after');
  }
  if (passes.isEmpty) {
    throw ArgumentError.value(passes, 'passes', 'must not be empty');
  }
  if (pacingSamples.length != passes.length) {
    throw ArgumentError.value(
      pacingSamples.length,
      'pacingSamples',
      'must match passes length ${passes.length}',
    );
  }
  for (final pass in passes) {
    final scrollWork = pass['scroll_work'];
    if (scrollWork is! Map<String, Object> ||
        scrollWork['mode'] != scrollMode.id ||
        scrollWork['jumps'] is! int) {
      throw ArgumentError(
        'every pass must carry scroll_work for summary mode ${scrollMode.id}',
      );
    }
  }
  return <String, Object>{
    'schema': 'sanad.markdown_bench.v3',
    'arm': arm,
    'scroll_mode': scrollMode.id,
    'refresh_budget_us': markdownBenchRefreshBudgetMicros,
    'pacing': summarizeMarkdownPacing(pacingSamples),
    'peak_memory_bytes': peakMemoryBytes,
    'passes': passes,
  };
}

/// Builds the local-only parity summary (no frame/pass aggregates).
Map<String, Object?> buildMarkdownPerfParitySummary({
  required String arm,
  required MarkdownPerfScrollMode scrollMode,
  required MarkdownParityResult parity,
}) {
  if (arm != 'before' && arm != 'after') {
    throw ArgumentError.value(arm, 'arm', 'must be before or after');
  }
  return <String, Object?>{
    'schema': 'sanad.markdown_bench.v3',
    'mode': 'parity',
    'arm': arm,
    'scroll_mode': scrollMode.id,
    'parity': parity.toJson(),
  };
}

Map<String, int> _diffCountMaps(
  Map<String, int> after,
  Map<String, int> before,
) {
  final keys = <String>{...after.keys, ...before.keys}.toList()..sort();
  final diff = <String, int>{};
  for (final key in keys) {
    final delta = (after[key] ?? 0) - (before[key] ?? 0);
    if (delta != 0) diff[key] = delta;
  }
  return Map<String, int>.unmodifiable(diff);
}

Map<String, int> _sortedCountMap(Map<String, int> source) {
  final keys = source.keys.toList()..sort();
  return <String, int>{for (final key in keys) key: source[key]!};
}

Map<String, Object> _stats(List<int> values) {
  final sorted = List<int>.from(values)..sort();
  final total = sorted.fold<int>(0, (sum, value) => sum + value);
  final mean = (total / sorted.length).round();
  final p50 = sorted[((sorted.length - 1) * 0.50).round()];
  final p95 = sorted[((sorted.length - 1) * 0.95).round()];
  final max = sorted.last;
  return <String, Object>{
    'mean': mean,
    'p50': p50,
    'p95': p95,
    'max': max,
    'total': total,
  };
}
