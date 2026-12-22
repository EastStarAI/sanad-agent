import 'package:logging/logging.dart';
import 'package:sanad_agent/core/utils/turn_stage_trace.dart';
import 'package:test/test.dart';

import 'turn_stage_trace_review_fixture.dart';

Future<List<int>> _countMarkers({required bool traceEnabled}) async {
  final harness = await TurnTraceTestHarness.create(
    traceEnabled: traceEnabled,
    mcpServerCount: 1,
    mcpDelay: Duration.zero,
  );
  final capture = TurnTraceTestLogCapture(level: Level.INFO);
  try {
    final counts = <int>[];
    for (var turn = 0; turn < 2; turn++) {
      final before = capture.records.length;
      await harness.orchestrator.handleEvent(
        harness.buildEvent(requestId: 'trace-$turn', message: 'turn $turn'),
      );
      await Future<void>.delayed(Duration.zero);
      counts.add(capture.records.length - before);
    }
    return counts;
  } finally {
    await capture.dispose();
    await harness.dispose();
  }
}

void main() {
  test(
    'matched off/on consecutive turns emit bounded INFO markers only when enabled',
    () async {
      expect(await _countMarkers(traceEnabled: false), [0, 0]);
      expect(
        await _countMarkers(traceEnabled: true),
        allOf(
          hasLength(2),
          everyElement(inInclusiveRange(10, TurnStageTrace.maxStageLines)),
        ),
      );
    },
  );
}
