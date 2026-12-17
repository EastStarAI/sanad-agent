import 'dart:ui' show FrameTiming;

import 'package:sanad_client/features/conversations/presentation/widgets/markdown_render_probe.dart';

/// Predeclared 60 Hz refresh budget used for `over_budget_frames`.
const int markdownBenchRefreshBudgetMicros = 16667;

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
      'cache_hits': cacheHits,
      'cache_misses': cacheMisses,
      'promotions': promotions,
      'completed_block_builds': completedBlockBuilds,
      'tail_builds': tailBuilds,
    };
  }
}

/// Pure frame aggregates for one workload pass.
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

/// Builds one pass entry: frame aggregates, probe counters and settle work only.
Map<String, Object> buildMarkdownPerfPassSummary({
  required String workload,
  required String cacheState,
  required int cadenceMs,
  required int chunkCount,
  required MarkdownProbeSnapshot probe,
  required MarkdownProbeSnapshot settleWork,
  required Iterable<FrameTiming> frameTimings,
}) {
  final frames = summarizeFrameTimings(frameTimings);
  return <String, Object>{
    'workload': workload,
    'cache_state': cacheState,
    'cadence_ms': cadenceMs,
    'chunk_count': chunkCount,
    'frames': frames,
    'probe': probe.toJson(),
    'settle_work': settleWork.toJson(),
  };
}

/// Builds the per-run aggregate JSON summary (no content, paths or raw ids).
Map<String, Object> buildMarkdownPerfSummary({
  required String arm,
  required List<Map<String, Object>> passes,
  required int peakMemoryBytes,
}) {
  if (arm != 'before' && arm != 'after') {
    throw ArgumentError.value(arm, 'arm', 'must be before or after');
  }
  if (passes.isEmpty) {
    throw ArgumentError.value(passes, 'passes', 'must not be empty');
  }
  return <String, Object>{
    'schema': 'sanad.markdown_bench.v1',
    'arm': arm,
    'refresh_budget_us': markdownBenchRefreshBudgetMicros,
    'peak_memory_bytes': peakMemoryBytes,
    'passes': passes,
  };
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
