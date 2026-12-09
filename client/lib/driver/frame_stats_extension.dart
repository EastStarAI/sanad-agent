import 'dart:async';
import 'dart:convert';
import 'dart:developer' as developer;

import 'package:flutter/scheduler.dart';

/// One window of real engine frames, summarized so a before/after comparison
/// needs no VM-timeline counting.
///
/// The VM timeline buffer saturates after roughly 450 embedder frame events, so
/// counting frame events there reports buffer capacity instead of a rate. These
/// numbers come from `SchedulerBinding.addTimingsCallback`, which reports every
/// completed frame.
class FrameRateSummary {
  const FrameRateSummary({
    required this.frames,
    required this.seconds,
    required this.averageBuildMs,
    required this.averageRasterMs,
    required this.jankyFrames,
    required this.worstFrameMs,
  });

  final int frames;
  final double seconds;
  final double averageBuildMs;
  final double averageRasterMs;
  final int jankyFrames;
  final double worstFrameMs;

  double get framesPerSecond => seconds <= 0 ? 0 : frames / seconds;

  Map<String, Object?> toJson() => <String, Object?>{
    'frames': frames,
    'seconds': seconds,
    'frames_per_s': double.parse(framesPerSecond.toStringAsFixed(1)),
    'avg_build_ms': double.parse(averageBuildMs.toStringAsFixed(2)),
    'avg_raster_ms': double.parse(averageRasterMs.toStringAsFixed(2)),
    'janky_frames': jankyFrames,
    'worst_frame_ms': double.parse(worstFrameMs.toStringAsFixed(2)),
  };
}

/// Frame budget above which a frame is counted as janky.
const Duration kFrameBudget = Duration(microseconds: 16667);

FrameRateSummary summarizeFrameDurations({
  required List<Duration> builds,
  required List<Duration> rasters,
  required double seconds,
  Duration budget = kFrameBudget,
}) {
  final frames = builds.length;
  if (frames == 0) {
    return FrameRateSummary(
      frames: 0,
      seconds: seconds,
      averageBuildMs: 0,
      averageRasterMs: 0,
      jankyFrames: 0,
      worstFrameMs: 0,
    );
  }
  var buildTotal = 0;
  var rasterTotal = 0;
  var janky = 0;
  var worst = 0;
  for (var i = 0; i < frames; i++) {
    final build = builds[i].inMicroseconds;
    final raster = i < rasters.length ? rasters[i].inMicroseconds : 0;
    buildTotal += build;
    rasterTotal += raster;
    final total = build + raster;
    if (total > budget.inMicroseconds) janky++;
    if (total > worst) worst = total;
  }
  return FrameRateSummary(
    frames: frames,
    seconds: seconds,
    averageBuildMs: buildTotal / frames / 1000,
    averageRasterMs: rasterTotal / frames / 1000,
    jankyFrames: janky,
    worstFrameMs: worst / 1000,
  );
}

final List<Duration> _builds = <Duration>[];
final List<Duration> _rasters = <Duration>[];
bool _timingsInstalled = false;

void _ensureTimingsInstalled() {
  if (_timingsInstalled) return;
  _timingsInstalled = true;
  SchedulerBinding.instance.addTimingsCallback((timings) {
    for (final timing in timings) {
      _builds.add(timing.buildDuration);
      _rasters.add(timing.rasterDuration);
    }
  });
}

/// Registers `ext.sanad_client.frame_stats`.
///
/// Parameters: `seconds` (window length, default 10). The extension clears its
/// counters, waits for the window, then answers with the summarized frame rate.
void registerFrameStatsExtension() {
  developer.registerExtension('ext.sanad_client.frame_stats', (
    method,
    parameters,
  ) async {
    _ensureTimingsInstalled();
    final seconds = int.tryParse(parameters['seconds'] ?? '') ?? 10;
    _builds.clear();
    _rasters.clear();
    await Future<void>.delayed(Duration(seconds: seconds));
    final summary = summarizeFrameDurations(
      builds: List<Duration>.of(_builds),
      rasters: List<Duration>.of(_rasters),
      seconds: seconds.toDouble(),
    );
    return developer.ServiceExtensionResponse.result(
      json.encode(summary.toJson()),
    );
  });
}
