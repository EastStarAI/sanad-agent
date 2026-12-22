import 'package:sanad_agent/core/utils/turn_stage_trace.dart';
import 'package:test/test.dart';

import 'turn_stage_trace_review_fixture.dart';

const int _turnsPerMode = 2;
const int _sinkMaxLines = 1000;

class _ModeCounts {
  _ModeCounts({
    required this.perTurnTraceRecords,
    required this.traceRecords,
    required this.sinkLines,
  });

  final List<int> perTurnTraceRecords;
  final int traceRecords;
  final int sinkLines;
}

Future<_ModeCounts> _runMode({
  required String label,
  required bool traceEnabled,
}) async {
  final harness = await TurnTraceTestHarness.create(
    prefix: 'trace_${label}_',
    traceEnabled: traceEnabled,
    mcpServerCount: 1,
    mcpDelay: Duration.zero,
  );
  final sink = BoundedRootLogSink(maxLines: _sinkMaxLines);
  try {
    final perTurnTraceRecords = <int>[];
    for (var turn = 0; turn < _turnsPerMode; turn++) {
      final beforeTurnTraceRecords = sink.traceRecords;
      await harness.orchestrator.handleEvent(
        harness.buildEvent(
          requestId: 'trace-$label-$turn',
          message: 'turn $turn',
        ),
      );
      await Future<void>.delayed(Duration.zero);
      perTurnTraceRecords.add(sink.traceRecords - beforeTurnTraceRecords);
    }
    return _ModeCounts(
      perTurnTraceRecords: perTurnTraceRecords,
      traceRecords: sink.traceRecords,
      sinkLines: sink.lines.length,
    );
  } finally {
    await sink.dispose();
    await harness.dispose();
  }
}

void main() {
  test(
    'matched off/on consecutive turns emit bounded markers only when enabled',
    () async {
      final off = await _runMode(label: 'off', traceEnabled: false);
      final on = await _runMode(label: 'on', traceEnabled: true);

      // Reused-runner off turns emit zero markers across consecutive turns.
      expect(off.traceRecords, equals(0));
      expect(off.perTurnTraceRecords, hasLength(_turnsPerMode));
      expect(off.perTurnTraceRecords, everyElement(equals(0)));

      // Enabled cold and warm turns emit bounded, non-truncated markers at
      // Level.INFO without accumulating across turns.
      expect(on.perTurnTraceRecords, hasLength(_turnsPerMode));
      expect(
        on.perTurnTraceRecords,
        everyElement(
          allOf(
            greaterThanOrEqualTo(10),
            lessThanOrEqualTo(TurnStageTrace.maxStageLines),
          ),
        ),
      );
      expect(
        on.traceRecords,
        equals(on.perTurnTraceRecords.reduce((total, count) => total + count)),
      );
      expect(
        on.traceRecords,
        lessThanOrEqualTo(_turnsPerMode * TurnStageTrace.maxStageLines),
      );
      expect(off.sinkLines, lessThanOrEqualTo(_sinkMaxLines));
      expect(on.sinkLines, lessThanOrEqualTo(_sinkMaxLines));
      expect(on.sinkLines, greaterThanOrEqualTo(on.traceRecords));
      expect(on.sinkLines, greaterThan(off.sinkLines));
    },
  );
}
