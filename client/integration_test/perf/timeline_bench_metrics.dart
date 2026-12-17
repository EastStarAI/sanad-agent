import 'dart:convert';
import 'dart:io';
import 'dart:ui';

/// Collects profile-mode frame timings and memory samples for the timeline
/// benchmark. Only aggregates are emitted: no message content, paths, or
/// credentials.
class TimelineBenchMetrics {
  final List<FrameTiming> _frames = <FrameTiming>[];
  int _peakRss = 0;
  int _publishedSnapshots = 0;
  int _publishedEventTotal = 0;
  int _reusedListPublications = 0;
  List<Object>? _lastPublishedList;

  void onTimings(List<FrameTiming> timings) {
    _frames.addAll(timings);
  }

  void sampleMemory() {
    final rss = ProcessInfo.currentRss;
    if (rss > _peakRss) _peakRss = rss;
  }

  /// Records one published timeline list and whether it reuses the previous
  /// snapshot object instead of a fresh full copy.
  void recordPublication(List<Object> events) {
    _publishedSnapshots += 1;
    _publishedEventTotal += events.length;
    if (identical(_lastPublishedList, events)) {
      _reusedListPublications += 1;
    }
    _lastPublishedList = events;
  }

  static double _percentile(List<double> sorted, double p) {
    if (sorted.isEmpty) return 0;
    final index = ((sorted.length - 1) * p).round();
    return sorted[index];
  }

  Map<String, Object?> toJson({
    required String arm,
    required String fixtureName,
    required int eventCount,
    required double refreshBudgetMs,
  }) {
    final build = _frames.map((f) => f.buildDuration.inMicroseconds / 1000).toList()..sort();
    final raster = _frames.map((f) => f.rasterDuration.inMicroseconds / 1000).toList()..sort();
    final overBudget = _frames.where((f) {
      final totalMs = (f.buildDuration + f.rasterDuration).inMicroseconds / 1000;
      return totalMs > refreshBudgetMs;
    }).length;
    return <String, Object?>{
      'arm': arm,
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
      'copyCounters': <String, Object?>{
        'publishedSnapshots': _publishedSnapshots,
        'publishedEventTotal': _publishedEventTotal,
        'reusedListPublications': _reusedListPublications,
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
