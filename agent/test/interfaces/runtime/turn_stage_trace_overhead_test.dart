import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/core/utils/turn_stage_trace.dart';
import 'package:test/test.dart';

import 'turn_stage_trace_review_fixture.dart';

const int _measuredTurns = 6;

class _ModeMeasurement {
  _ModeMeasurement({
    required this.fixtureMs,
    required this.warmupUs,
    required this.samplesUs,
    required this.warmupTraceRecords,
    required this.perTurnTraceRecords,
    required this.traceRecords,
    required this.sinkLines,
  });

  final int fixtureMs;
  final int warmupUs;
  final List<int> samplesUs;
  final int warmupTraceRecords;
  final List<int> perTurnTraceRecords;
  final int traceRecords;
  final int sinkLines;

  int get medianUs => _percentile(samplesUs, 0.50);
  int get p95Us => _percentile(samplesUs, 0.95);
}

int _percentile(List<int> values, double percentile) {
  final ordered = [...values]..sort();
  final index = ((ordered.length - 1) * percentile).round();
  return ordered[index];
}

List<Message> _longHistory() => List<Message>.generate(
  2000,
  (index) => Message(
    role: index.isEven ? MessageRole.user : MessageRole.assistant,
    content: 'x' * 200,
  ),
  growable: false,
);

Future<_ModeMeasurement> _measureMode({
  required String label,
  required bool traceEnabled,
}) async {
  final fixtureWatch = Stopwatch()..start();
  final harness = await TurnTraceTestHarness.create(
    prefix: 'trace_${label}_',
    traceEnabled: traceEnabled,
    mcpServerCount: 2,
    mcpDelay: const Duration(milliseconds: 20),
    initialMessages: _longHistory(),
  );
  fixtureWatch.stop();
  final sink = BoundedRootLogSink(maxLines: 1000);
  try {
    final warmupWatch = Stopwatch()..start();
    await harness.orchestrator.handleEvent(
      harness.buildEvent(requestId: 'perf-$label-warmup', message: 'warm up'),
    );
    await Future<void>.delayed(Duration.zero);
    warmupWatch.stop();
    final warmupTraceRecords = sink.traceRecords;

    sink.resetTraceCount();
    final samples = <int>[];
    final perTurnTraceRecords = <int>[];
    for (var turn = 0; turn < _measuredTurns; turn++) {
      final beforeTurnTraceRecords = sink.traceRecords;
      final watch = Stopwatch()..start();
      await harness.orchestrator.handleEvent(
        harness.buildEvent(
          requestId: 'perf-$label-$turn',
          message: 'warm turn $turn',
        ),
      );
      await Future<void>.delayed(Duration.zero);
      watch.stop();
      samples.add(watch.elapsedMicroseconds);
      perTurnTraceRecords.add(sink.traceRecords - beforeTurnTraceRecords);
    }
    return _ModeMeasurement(
      fixtureMs: fixtureWatch.elapsedMilliseconds,
      warmupUs: warmupWatch.elapsedMicroseconds,
      samplesUs: samples,
      warmupTraceRecords: warmupTraceRecords,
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
    'matched off/on warm long turns report overhead, marker volume, and tail',
    () async {
      final off = await _measureMode(label: 'off', traceEnabled: false);
      final on = await _measureMode(label: 'on', traceEnabled: true);

      expect(off.warmupTraceRecords, equals(0));
      expect(off.traceRecords, equals(0));
      expect(off.perTurnTraceRecords, everyElement(equals(0)));

      expect(on.warmupTraceRecords, greaterThan(0));
      expect(on.perTurnTraceRecords, hasLength(_measuredTurns));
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
        lessThanOrEqualTo(_measuredTurns * TurnStageTrace.maxStageLines),
      );
      final markersPerTurn = on.traceRecords / on.samplesUs.length;
      expect(markersPerTurn, greaterThanOrEqualTo(10));
      expect(off.samplesUs, hasLength(_measuredTurns));
      expect(on.samplesUs, hasLength(_measuredTurns));
      expect(off.sinkLines, lessThanOrEqualTo(1000));
      expect(on.sinkLines, lessThanOrEqualTo(1000));
      expect(on.sinkLines, greaterThanOrEqualTo(on.traceRecords));
      expect(on.sinkLines, greaterThan(off.sinkLines));

      // Timing numbers are reported for observation only; wall-clock variance
      // under CI load is never a pass/fail gate.
      final deltaMedianUs = on.medianUs - off.medianUs;
      print('trace_overhead_fixture_startup_off_ms=${off.fixtureMs}');
      print('trace_overhead_fixture_startup_on_ms=${on.fixtureMs}');
      print('trace_overhead_warmup_turn_off_us=${off.warmupUs}');
      print('trace_overhead_warmup_turn_on_us=${on.warmupUs}');
      print('trace_overhead_warm_off_median_us=${off.medianUs}');
      print('trace_overhead_warm_off_p95_us=${off.p95Us}');
      print('trace_overhead_warm_on_median_us=${on.medianUs}');
      print('trace_overhead_warm_on_p95_us=${on.p95Us}');
      print('trace_overhead_warm_delta_median_us=$deltaMedianUs');
      print(
        'trace_overhead_warm_markers_per_turn='
        '${markersPerTurn.toStringAsFixed(1)}',
      );
      print('trace_overhead_bounded_sink_max_lines=1000');
      print('trace_overhead_bounded_sink_off_lines=${off.sinkLines}');
      print('trace_overhead_bounded_sink_on_lines=${on.sinkLines}');
    },
  );
}
