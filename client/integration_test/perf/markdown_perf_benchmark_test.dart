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
    required this.workloadIndex,
    required this.cacheState,
    required this.cadenceMs,
    required this.chunkCount,
    required this.probe,
    required this.settleWork,
    required this.streamingFrameNumbers,
    required this.terminalFrameNumber,
    required this.chunkLatenessUs,
    required this.settleLatenessUs,
    required this.mountedRows,
    required this.visibleRows,
  });

  final MarkdownPerfWorkload workload;
  final int workloadIndex;
  final String cacheState;
  final int cadenceMs;
  final int chunkCount;
  final MarkdownProbeSnapshot probe;
  final MarkdownProbeSnapshot settleWork;
  final List<int> streamingFrameNumbers;
  final int terminalFrameNumber;
  final List<int> chunkLatenessUs;
  final int settleLatenessUs;
  final int mountedRows;
  final int visibleRows;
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
        for (final record in records) ...record.streamingFrameNumbers,
        for (final record in records) record.terminalFrameNumber,
      };
      await _waitForFrameTimings(frameTimings, neededFrameNumbers);
      final timingsByFrameNumber = <int, ui.FrameTiming>{
        for (final timing in frameTimings) timing.frameNumber: timing,
      };
      final passes = <Map<String, Object>>[];
      final pacingSamples = <MarkdownPerfPacingSample>[];
      for (final record in records) {
        final streaming = <ui.FrameTiming>[];
        for (final frameNumber in record.streamingFrameNumbers) {
          final timing = timingsByFrameNumber[frameNumber];
          if (timing == null) {
            throw StateError(
              'missing streaming frame timing for '
              '${record.workload.id}/${record.cacheState}: $frameNumber',
            );
          }
          streaming.add(timing);
        }
        final terminal = timingsByFrameNumber[record.terminalFrameNumber];
        if (terminal == null) {
          throw StateError(
            'missing terminal frame timing for '
            '${record.workload.id}/${record.cacheState}: '
            '${record.terminalFrameNumber}',
          );
        }
        passes.add(
          buildMarkdownPerfPassSummary(
            workload: record.workload,
            workloadIndex: record.workloadIndex,
            cacheState: record.cacheState,
            cadenceMs: record.cadenceMs,
            chunkCount: record.chunkCount,
            chunkLatenessUs: record.chunkLatenessUs,
            settleLatenessUs: record.settleLatenessUs,
            mountedRows: record.mountedRows,
            visibleRows: record.visibleRows,
            probe: record.probe,
            settleWork: record.settleWork,
            streamingFrameTimings: streaming,
            terminalFrameTiming: terminal,
          ),
        );
        pacingSamples.add(
          MarkdownPerfPacingSample(
            chunkLatenessUs: record.chunkLatenessUs,
            settleLatenessUs: record.settleLatenessUs,
          ),
        );
      }

      final summary = buildMarkdownPerfSummary(
        arm: useLockedMarkdownArm ? 'before' : 'after',
        passes: passes,
        pacingSamples: pacingSamples,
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
  final streamingFrameNumbers = <int>[];
  final chunkLatenessUs = <int>[];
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
    final deliveredAt = stopwatch.elapsedMicroseconds;
    chunkLatenessUs.add(deliveredAt > targetMicros ? deliveredAt - targetMicros : 0);
    accumulator.append(answer.chunks[index]);
    host.showEvent(runningEvent());
    streamingFrameNumbers.add(await _pumpRecordedFrame(tester));
  }

  final settleAtMicros = answer.chunks.length * answer.cadenceMs * 1000;
  final settleWait = settleAtMicros - stopwatch.elapsedMicroseconds;
  if (settleWait > 0) {
    await Future<void>.delayed(Duration(microseconds: settleWait));
  }
  final settleDeliveredAt = stopwatch.elapsedMicroseconds;
  final settleLatenessUs = settleDeliveredAt > settleAtMicros
      ? settleDeliveredAt - settleAtMicros
      : 0;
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
  final terminalFrameNumber = await _pumpRecordedFrame(tester);
  final afterPass = MarkdownProbeSnapshot.fromProbe(probe);
  final rowCounts = host.measureRowCounts();

  return _PassRecord(
    workload: answer.workload,
    workloadIndex: workloadIndex,
    cacheState: cacheState,
    cadenceMs: answer.cadenceMs,
    chunkCount: answer.chunks.length,
    probe: afterPass.minus(startProbe),
    settleWork: afterPass.minus(beforeSettle),
    streamingFrameNumbers: List<int>.unmodifiable(streamingFrameNumbers),
    terminalFrameNumber: terminalFrameNumber,
    chunkLatenessUs: List<int>.unmodifiable(chunkLatenessUs),
    settleLatenessUs: settleLatenessUs,
    mountedRows: rowCounts.mounted,
    visibleRows: rowCounts.visible,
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
