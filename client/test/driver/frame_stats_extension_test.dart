import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/driver/frame_stats_extension.dart';

void main() {
  group('summarizeFrameDurations', () {
    test('reports frame rate from the observed window', () {
      final summary = summarizeFrameDurations(
        builds: List<Duration>.filled(30, const Duration(milliseconds: 4)),
        rasters: List<Duration>.filled(30, const Duration(milliseconds: 2)),
        seconds: 1,
      );

      expect(summary.frames, 30);
      expect(summary.framesPerSecond, 30);
      expect(summary.averageBuildMs, 4);
      expect(summary.averageRasterMs, 2);
      expect(summary.jankyFrames, 0);
    });

    test('counts frames over the budget as janky', () {
      final summary = summarizeFrameDurations(
        builds: [
          const Duration(milliseconds: 10),
          const Duration(milliseconds: 30),
        ],
        rasters: [
          const Duration(milliseconds: 4),
          const Duration(milliseconds: 4),
        ],
        seconds: 2,
      );

      expect(summary.frames, 2);
      expect(summary.jankyFrames, 1);
      expect(summary.worstFrameMs, 34);
      expect(summary.framesPerSecond, 1);
    });

    test('answers zero for an empty window instead of dividing by zero', () {
      final summary = summarizeFrameDurations(
        builds: const [],
        rasters: const [],
        seconds: 0,
      );

      expect(summary.frames, 0);
      expect(summary.framesPerSecond, 0);
      expect(summary.averageBuildMs, 0);
    });
  });
}
