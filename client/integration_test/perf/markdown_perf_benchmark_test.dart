import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/domain/models/stream_text_accumulator.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/markdown_render_arm.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/markdown_render_probe.dart';
import 'markdown_perf_fixture.dart';
import 'markdown_perf_metrics.dart';
import 'markdown_perf_timeline.dart';

class _PassRecord {
  _PassRecord({
    required this.workload,
    required this.cacheState,
    required this.cadenceMs,
    required this.chunkCount,
    required this.probe,
    required this.settleWork,
    required this.frameNumbers,
  });

  final String workload;
  final String cacheState;
  final int cadenceMs;
  final int chunkCount;
  final MarkdownProbeSnapshot probe;
  final MarkdownProbeSnapshot settleWork;
  final List<int> frameNumbers;
}

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('standalone markdown profile benchmark', (tester) async {
    if (!kProfileMode) {
      throw StateError('markdown benchmark must run with flutter drive --profile');
    }
    binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.onlyPumps;

    final fixture = loadMarkdownPerfFixture(
      const String.fromEnvironment('SANAD_MD_BENCH_FIXTURE'),
    );
    final frameTimings = <ui.FrameTiming>[];
    void collectTimings(List<ui.FrameTiming> batch) {
      frameTimings.addAll(batch);
    }

    binding.addTimingsCallback(collectTimings);
    try {
      final hostKey = GlobalKey<MarkdownPerfTimelineHostState>();
      await tester.pumpWidget(MarkdownPerfTimelineHost(key: hostKey));
      final host = hostKey.currentState;
      if (host == null) {
        throw StateError('benchmark timeline host did not mount');
      }

      final records = <_PassRecord>[];
      for (var workloadIndex = 0; workloadIndex < fixture.answers.length; workloadIndex++) {
        final answer = fixture.answers[workloadIndex];
        final probe = MarkdownRenderProbe();
        host.configure(
          scopeKey: 'bench|workload-$workloadIndex|0|user',
          probe: probe,
        );
        await _pumpRecordedFrame(tester);

        records.add(
          await _runPass(
            tester: tester,
            host: host,
            answer: answer,
            probe: probe,
            workloadIndex: workloadIndex,
            cacheState: 'cold',
          ),
        );

        host.showEvent(null);
        await _pumpRecordedFrame(tester);
        records.add(
          await _runPass(
            tester: tester,
            host: host,
            answer: answer,
            probe: probe,
            workloadIndex: workloadIndex,
            cacheState: 'warm',
          ),
        );
        host.showEvent(null);
        await _pumpRecordedFrame(tester);
      }

      final neededFrameNumbers = <int>{
        for (final record in records) ...record.frameNumbers,
      };
      await _waitForFrameTimings(frameTimings, neededFrameNumbers);
      final timingsByFrameNumber = <int, ui.FrameTiming>{
        for (final timing in frameTimings) timing.frameNumber: timing,
      };
      final passes = <Map<String, Object>>[];
      for (final record in records) {
        final selected = <ui.FrameTiming>[];
        for (final frameNumber in record.frameNumbers) {
          final timing = timingsByFrameNumber[frameNumber];
          if (timing != null) selected.add(timing);
        }
        if (selected.length != record.frameNumbers.length) {
          throw StateError(
            'missing frame timings for ${record.workload}/${record.cacheState}: '
            '${selected.length}/${record.frameNumbers.length}',
          );
        }
        passes.add(
          buildMarkdownPerfPassSummary(
            workload: record.workload,
            cacheState: record.cacheState,
            cadenceMs: record.cadenceMs,
            chunkCount: record.chunkCount,
            probe: record.probe,
            settleWork: record.settleWork,
            frameTimings: selected,
          ),
        );
      }

      final summary = buildMarkdownPerfSummary(
        arm: useLockedMarkdownArm ? 'before' : 'after',
        passes: passes,
        peakMemoryBytes: ProcessInfo.maxRss,
      );
      binding.reportData = <String, dynamic>{'markdown_benchmark': summary};
    } finally {
      binding.removeTimingsCallback(collectTimings);
    }
  });
}

Future<_PassRecord> _runPass({
  required WidgetTester tester,
  required MarkdownPerfTimelineHostState host,
  required MarkdownPerfAnswer answer,
  required MarkdownRenderProbe probe,
  required int workloadIndex,
  required String cacheState,
}) async {
  final startProbe = MarkdownProbeSnapshot.fromProbe(probe);
  final frameNumbers = <int>[];
  final stopwatch = Stopwatch()..start();
  final accumulator = StreamTextAccumulator();
  final prefix = 'bench-$workloadIndex-$cacheState';
  final runningId = 'thinking-$prefix';

  CanonicalEvent runningEvent() {
    final base = CanonicalEvent(
      id: runningId,
      kind: EventKind.thinking,
      status: EventStatus.running,
      timestamp: DateTime.utc(2026, 1, 1),
      sessionId: 'bench-session',
      runId: 'bench-run',
      modelStepId: 'bench-step',
    );
    return base.copyWith(textView: accumulator.view);
  }

  for (var index = 0; index < answer.chunks.length; index++) {
    final targetMicros = index * answer.cadenceMs * 1000;
    final remaining = targetMicros - stopwatch.elapsedMicroseconds;
    if (remaining > 0) {
      await Future<void>.delayed(Duration(microseconds: remaining));
    }
    accumulator.append(answer.chunks[index]);
    host.showEvent(runningEvent());
    frameNumbers.add(await _pumpRecordedFrame(tester));
  }

  final settleAtMicros = answer.chunks.length * answer.cadenceMs * 1000;
  final settleWait = settleAtMicros - stopwatch.elapsedMicroseconds;
  if (settleWait > 0) {
    await Future<void>.delayed(Duration(microseconds: settleWait));
  }
  final beforeSettle = MarkdownProbeSnapshot.fromProbe(probe);
  host.showEvent(
    CanonicalEvent(
      id: 'answer-$prefix',
      kind: EventKind.finalAnswer,
      status: EventStatus.done,
      timestamp: DateTime.utc(2026, 1, 1),
      sessionId: 'bench-session',
      runId: 'bench-run',
      modelStepId: 'bench-step',
      text: answer.chunks.join(),
    ),
  );
  frameNumbers.add(await _pumpRecordedFrame(tester));
  final afterPass = MarkdownProbeSnapshot.fromProbe(probe);

  return _PassRecord(
    workload: answer.workload,
    cacheState: cacheState,
    cadenceMs: answer.cadenceMs,
    chunkCount: answer.chunks.length,
    probe: afterPass.minus(startProbe),
    settleWork: afterPass.minus(beforeSettle),
    frameNumbers: frameNumbers,
  );
}

Future<int> _pumpRecordedFrame(WidgetTester tester) async {
  int? frameNumber;
  WidgetsBinding.instance.addPostFrameCallback((_) {
    frameNumber = ui.PlatformDispatcher.instance.frameData.frameNumber;
  });
  await tester.pump();
  final recorded = frameNumber;
  if (recorded == null) {
    throw StateError('pumped frame did not run post-frame callbacks');
  }
  return recorded;
}

Future<void> _waitForFrameTimings(
  List<ui.FrameTiming> timings,
  Set<int> needed,
) async {
  final stopwatch = Stopwatch()..start();
  while (true) {
    final seen = timings.map((timing) => timing.frameNumber).toSet();
    if (needed.every(seen.contains)) return;
    if (stopwatch.elapsed > const Duration(seconds: 10)) {
      final missing = needed.difference(seen);
      throw StateError(
        'timed out waiting for frame timings: missing ${missing.length}/${needed.length}',
      );
    }
    await Future<void>.delayed(const Duration(milliseconds: 50));
  }
}
