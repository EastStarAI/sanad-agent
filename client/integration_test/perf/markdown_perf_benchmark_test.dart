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
import 'markdown_parity_oracle.dart';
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
    required this.scrollJumps,
    required this.streamingFrameNumbers,
    required this.terminalFrameNumbers,
    required this.chunkLatenessUs,
    required this.settleLatenessUs,
    required this.mountedRows,
    required this.visibleRows,
    required this.smoothnessFrames,
    required this.followEnabled,
  });

  final MarkdownPerfWorkload workload;
  final int workloadIndex;
  final String cacheState;
  final int cadenceMs;
  final int chunkCount;
  final MarkdownProbeSnapshot probe;
  final MarkdownProbeSnapshot settleWork;
  final int scrollJumps;
  final List<int> streamingFrameNumbers;
  final List<int> terminalFrameNumbers;
  final List<int> chunkLatenessUs;
  final int settleLatenessUs;
  final int mountedRows;
  final int visibleRows;
  final List<MarkdownSmoothnessFrame> smoothnessFrames;
  final bool followEnabled;
}

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('standalone markdown profile benchmark', (tester) async {
    const parityMode = bool.fromEnvironment('SANAD_MD_BENCH_PARITY');
    if (!parityMode && !kProfileMode) {
      throw StateError('markdown benchmark must run with flutter drive --profile');
    }

    final scrollMode = MarkdownPerfScrollMode.parse(
      const String.fromEnvironment(
        'SANAD_MD_BENCH_SCROLL_MODE',
        defaultValue: 'follow',
      ),
    );
    final fixture = loadMarkdownPerfFixture(
      const String.fromEnvironment('SANAD_MD_BENCH_FIXTURE'),
    );
    if (parityMode) {
      final parity = checkMarkdownFixtureParity(fixture);
      final summary = buildMarkdownPerfParitySummary(
        arm: useLockedMarkdownArm ? 'before' : 'after',
        scrollMode: scrollMode,
        parity: parity,
      );
      binding.reportData = <String, dynamic>{'markdown_benchmark': summary};
      parity.requirePassed();
      return;
    }

    binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.onlyPumps;

    final frameTimings = <ui.FrameTiming>[];
    void collectTimings(List<ui.FrameTiming> batch) {
      frameTimings.addAll(batch);
    }

    binding.addTimingsCallback(collectTimings);
    try {
      final hostKey = GlobalKey<MarkdownPerfTimelineHostState>();
      await tester.pumpWidget(
        MarkdownPerfTimelineHost(
          key: hostKey,
          scrollMode: scrollMode,
          streamReveal: !useLockedMarkdownArm,
        ),
      );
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
        host.preparePass();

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
        host.preparePass();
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
        for (final record in records) ...record.terminalFrameNumbers,
      };
      await _waitForFrameTimings(frameTimings, neededFrameNumbers);
      final timingsByFrameNumber = <int, ui.FrameTiming>{
        for (final timing in frameTimings) timing.frameNumber: timing,
      };
      final passes = <Map<String, Object>>[];
      final pacingSamples = <MarkdownPerfPacingSample>[];
      final smoothnessFrames = <MarkdownSmoothnessFrame>[];
      var allPassesCadenceEligible = true;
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
        final terminal = <ui.FrameTiming>[];
        for (final frameNumber in record.terminalFrameNumbers) {
          final timing = timingsByFrameNumber[frameNumber];
          if (timing == null) {
            throw StateError(
              'missing terminal frame timing for '
              '${record.workload.id}/${record.cacheState}: $frameNumber',
            );
          }
          terminal.add(timing);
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
            scrollMode: scrollMode,
            scrollJumps: record.scrollJumps,
            probe: record.probe,
            settleWork: record.settleWork,
            streamingFrameTimings: streaming,
            terminalFrameTimings: terminal,
          ),
        );
        pacingSamples.add(
          MarkdownPerfPacingSample(
            chunkLatenessUs: record.chunkLatenessUs,
            settleLatenessUs: record.settleLatenessUs,
          ),
        );
        final passCadenceEligible =
            record.chunkLatenessUs.every(
                  (value) => value <= markdownBenchCadenceToleranceMicros,
                ) &&
            record.settleLatenessUs <= markdownBenchCadenceToleranceMicros;
        if (!passCadenceEligible) allPassesCadenceEligible = false;
        buildMarkdownSmoothnessSummary(
          frames: record.smoothnessFrames,
          scrollMode: scrollMode,
          followEnabled: record.followEnabled,
          cadenceEligible: passCadenceEligible,
        );
        smoothnessFrames.addAll(record.smoothnessFrames);
      }
      final smoothness = buildMarkdownSmoothnessSummary(
        frames: smoothnessFrames,
        scrollMode: scrollMode,
        followEnabled: scrollMode == MarkdownPerfScrollMode.followTail,
        cadenceEligible: allPassesCadenceEligible,
      );

      final summary = buildMarkdownPerfSummary(
        arm: useLockedMarkdownArm ? 'before' : 'after',
        scrollMode: scrollMode,
        passes: passes,
        pacingSamples: pacingSamples,
        peakMemoryBytes: ProcessInfo.maxRss,
        smoothness: smoothness,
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
  final sampler = MarkdownSmoothnessSampler();
  host.startSmoothnessCapture(sampler);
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
    await _pumpUntilDeadline(tester, host, stopwatch, targetMicros);
    final deliveredAt = stopwatch.elapsedMicroseconds;
    chunkLatenessUs.add(deliveredAt > targetMicros ? deliveredAt - targetMicros : 0);
    accumulator.append(answer.chunks[index]);
    host.showEvent(runningEvent());
    streamingFrameNumbers.add(
      await _pumpAndCapture(tester, host, terminal: false),
    );
    if (!host.streamRevealEnabled && host.followTailAfterFrame()) {
      streamingFrameNumbers.add(
        await _pumpAndCapture(tester, host, terminal: false),
      );
    }
  }

  final settleAtMicros = answer.chunks.length * answer.cadenceMs * 1000;
  await _pumpUntilDeadline(tester, host, stopwatch, settleAtMicros);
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
  final terminalFrameNumbers = <int>[
    await _pumpAndCapture(tester, host, terminal: true),
  ];
  if (!host.streamRevealEnabled && host.followTailAfterFrame()) {
    terminalFrameNumbers.add(
      await _pumpAndCapture(tester, host, terminal: true),
    );
  }
  if (host.streamRevealEnabled && host.tailResidualPx > 1.0) {
    host.scheduleFollowFrame();
  }
  for (var extra = 0; extra < 120 && host.tailResidualPx > 1.0; extra += 1) {
    terminalFrameNumbers.add(
      await _pumpAndCapture(tester, host, terminal: true),
    );
  }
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
    scrollJumps: host.scrollJumps,
    streamingFrameNumbers: List<int>.unmodifiable(streamingFrameNumbers),
    terminalFrameNumbers: List<int>.unmodifiable(terminalFrameNumbers),
    chunkLatenessUs: List<int>.unmodifiable(chunkLatenessUs),
    settleLatenessUs: settleLatenessUs,
    mountedRows: rowCounts.mounted,
    visibleRows: rowCounts.visible,
    smoothnessFrames: sampler.frames,
    followEnabled: host.followEnabled,
  );
}

Future<void> _pumpUntilDeadline(
  WidgetTester tester,
  MarkdownPerfTimelineHostState host,
  Stopwatch stopwatch,
  int targetMicros,
) async {
  const frameBudgetUs = 16000;
  while (true) {
    final remaining = targetMicros - stopwatch.elapsedMicroseconds;
    if (remaining <= frameBudgetUs) {
      if (remaining > 0) {
        await Future<void>.delayed(Duration(microseconds: remaining));
      }
      return;
    }
    await Future<void>.delayed(const Duration(milliseconds: 16));
    await _pumpRecordedFrame(tester);
    host.captureSmoothnessFrame(terminal: false);
  }
}

Future<int> _pumpAndCapture(
  WidgetTester tester,
  MarkdownPerfTimelineHostState host, {
  required bool terminal,
}) async {
  final frameNumber = await _pumpRecordedFrame(tester);
  host.captureSmoothnessFrame(terminal: terminal);
  return frameNumber;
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
