import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/domain/models/stream_text_accumulator.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/markdown_render_probe.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/streamed_markdown_reveal.dart';

import '../../integration_test/perf/markdown_perf_metrics.dart';
import '../../integration_test/perf/markdown_perf_timeline.dart';

CanonicalEvent _thinkingEvent(StreamTextAccumulator accumulator) {
  final base = CanonicalEvent(
    id: 'thinking-host-test',
    kind: EventKind.thinking,
    status: EventStatus.running,
    timestamp: DateTime.utc(2026, 1, 1),
    sessionId: 'bench-session',
    runId: 'bench-run',
    modelStepId: 'bench-step',
  );
  return base.copyWith(textView: accumulator.view);
}

String _overflowText() {
  return List<String>.generate(
    18,
    (index) =>
        'Paragraph $index contains deterministic synthetic words for layout '
        'height and tail-follow verification across repeated lines of prose.',
  ).join('\n\n');
}

void main() {
  testWidgets('host follow-tail scrolls overflowing streamed updates', (tester) async {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final hostKey = GlobalKey<MarkdownPerfTimelineHostState>();
    await tester.pumpWidget(
      MarkdownPerfTimelineHost(
        key: hostKey,
        scrollMode: MarkdownPerfScrollMode.followTail,
      ),
    );
    await tester.pump();
    final host = hostKey.currentState!;
    host.configure(scopeKey: 'host|follow|0|user', probe: MarkdownRenderProbe());
    await tester.pump();
    host.preparePass();

    final accumulator = StreamTextAccumulator()..append('Short opening text.');
    host.showEvent(_thinkingEvent(accumulator));
    await tester.pump();
    expect(host.followTailAfterFrame(), isFalse);
    expect(host.scrollJumps, 0);

    accumulator.append('\n\n${_overflowText()}');
    host.showEvent(_thinkingEvent(accumulator));
    await tester.pump();
    expect(host.followTailAfterFrame(), isTrue);
    expect(host.scrollJumps, greaterThan(0));
    await tester.pump();

    final scrollView = tester.widget<CustomScrollView>(
      find.byKey(const Key('markdown_benchmark_timeline_scroll')),
    );
    expect(scrollView.controller!.offset, greaterThan(0));
    expect(host.measureRowCounts().visible, 1);

    final previousOffset = scrollView.controller!.offset;
    accumulator.append('\n\nThe appended tail pushes the row further down.');
    host.showEvent(_thinkingEvent(accumulator));
    await tester.pump();
    expect(host.followTailAfterFrame(), isTrue);
    await tester.pump();
    expect(scrollView.controller!.offset, greaterThan(previousOffset));
  });

  testWidgets('host static mode leaves offset and scroll jumps at zero', (tester) async {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final hostKey = GlobalKey<MarkdownPerfTimelineHostState>();
    await tester.pumpWidget(
      MarkdownPerfTimelineHost(
        key: hostKey,
        scrollMode: MarkdownPerfScrollMode.staticView,
      ),
    );
    await tester.pump();
    final host = hostKey.currentState!;
    host.configure(scopeKey: 'host|static|0|user', probe: MarkdownRenderProbe());
    await tester.pump();
    host.preparePass();
    final accumulator = StreamTextAccumulator()..append(_overflowText());
    host.showEvent(_thinkingEvent(accumulator));
    await tester.pump();
    expect(host.followTailAfterFrame(), isFalse);
    expect(host.scrollJumps, 0);
    final scrollView = tester.widget<CustomScrollView>(
      find.byKey(const Key('markdown_benchmark_timeline_scroll')),
    );
    expect(scrollView.controller!.offset, 0);
  });


  testWidgets('host captures actual rendered smoothness frames for the profile entry point', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final hostKey = GlobalKey<MarkdownPerfTimelineHostState>();
    await tester.pumpWidget(
      MarkdownPerfTimelineHost(
        key: hostKey,
        scrollMode: MarkdownPerfScrollMode.followTail,
        streamReveal: true,
      ),
    );
    await tester.pump();
    final host = hostKey.currentState!;
    host.configure(scopeKey: 'host|capture|0|user', probe: MarkdownRenderProbe());
    await tester.pump();
    host.preparePass();
    final sampler = MarkdownSmoothnessSampler();
    host.startSmoothnessCapture(sampler);

    final accumulator = StreamTextAccumulator()..append('Short opening text.\n');
    host.showEvent(_thinkingEvent(accumulator));
    await tester.pump();
    for (var frame = 0; frame < 20; frame += 1) {
      await tester.pump(const Duration(milliseconds: 16));
      host.captureSmoothnessFrame(terminal: false);
      if (sampler.frames.isNotEmpty) break;
    }
    expect(sampler.frames, isNotEmpty);
    final first = sampler.frames.first;
    expect(first.canonicalTextUnits, greaterThan(0));
    expect(first.visibleTextUnits, greaterThan(0));
    expect(first.renderedPrefixCommits, 1);
    expect(first.terminal, isFalse);

    accumulator.append('\nSecond streamed line with more words.\n');
    host.showEvent(_thinkingEvent(accumulator));
    await tester.pump();
    for (var frame = 0; frame < 20; frame += 1) {
      await tester.pump(const Duration(milliseconds: 16));
      host.captureSmoothnessFrame(terminal: false);
      if (sampler.frames.last.visibleTextUnits > first.visibleTextUnits) break;
    }
    expect(sampler.frames.last.visibleTextUnits, greaterThan(first.visibleTextUnits));
    expect(sampler.frames.last.arrivalToVisibleUs, isNotNull);

    host.showEvent(
      CanonicalEvent(
        id: 'answer-host-test',
        kind: EventKind.finalAnswer,
        status: EventStatus.done,
        timestamp: DateTime.utc(2026, 1, 1),
        sessionId: 'bench-session',
        runId: 'bench-run',
        modelStepId: 'bench-step',
        text: accumulator.materialize(),
      ),
    );
    await tester.pump();
    host.captureSmoothnessFrame(terminal: true);
    final terminal = sampler.frames.last;
    expect(terminal.terminal, isTrue);
    expect(terminal.firstTerminalParity, isTrue);
  });

  testWidgets('host paces follow once per scheduler frame without idle synthetic double drive', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final hostKey = GlobalKey<MarkdownPerfTimelineHostState>();
    await tester.pumpWidget(
      MarkdownPerfTimelineHost(
        key: hostKey,
        scrollMode: MarkdownPerfScrollMode.followTail,
        streamReveal: true,
      ),
    );
    await tester.pump();
    final host = hostKey.currentState!;
    host.configure(scopeKey: 'host|single-drive|0|user', probe: MarkdownRenderProbe());
    await tester.pump();
    host.preparePass();

    final overflow = List<String>.generate(
      60,
      (index) =>
          'Paragraph $index contains deterministic synthetic words for layout '
          'height and tail-follow verification across repeated lines of prose.',
    ).join('\n\n');
    final accumulator = StreamTextAccumulator()..append(overflow);
    host.showEvent(_thinkingEvent(accumulator));
    await tester.pump();
    var frames = 0;
    while (frames < 300 && (host.followFrameCount == 0 || host.tailResidualPx <= 1.0)) {
      await tester.pump(const Duration(milliseconds: 16));
      frames += 1;
    }
    expect(host.followFrameCount, greaterThan(0), reason: 'paced follow became active');
    expect(host.tailResidualPx, greaterThan(1.0), reason: 'residual remains to advance');

    final offsetBefore = tester
        .widget<CustomScrollView>(find.byKey(const Key('markdown_benchmark_timeline_scroll')))
        .controller!
        .offset;
    final followFramesBefore = host.followFrameCount;
    for (var idle = 0; idle < 80; idle += 1) {
      expect(host.followTailAfterFrame(), isFalse);
    }
    final offsetAfterIdle = tester
        .widget<CustomScrollView>(find.byKey(const Key('markdown_benchmark_timeline_scroll')))
        .controller!
        .offset;
    expect(offsetAfterIdle, offsetBefore, reason: 'idle after-frame call must not synthesize a drive');
    expect(host.followFrameCount, followFramesBefore);

    await tester.pump(const Duration(milliseconds: 16));
    expect(host.followFrameCount - followFramesBefore, lessThanOrEqualTo(1));
    final offsetAfterFrame = tester
        .widget<CustomScrollView>(find.byKey(const Key('markdown_benchmark_timeline_scroll')))
        .controller!
        .offset;
    expect(offsetAfterFrame - offsetAfterIdle, lessThanOrEqualTo(12.0));
  });

  testWidgets('host drives real reveal path and records rendered-frame smoothness samples', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final hostKey = GlobalKey<MarkdownPerfTimelineHostState>();
    await tester.pumpWidget(
      MarkdownPerfTimelineHost(
        key: hostKey,
        scrollMode: MarkdownPerfScrollMode.followTail,
        streamReveal: true,
      ),
    );
    await tester.pump();
    final host = hostKey.currentState!;
    host.configure(scopeKey: 'host|smoothness|0|user', probe: MarkdownRenderProbe());
    await tester.pump();
    host.preparePass();
    final sampler = MarkdownSmoothnessSampler();
    host.startSmoothnessCapture(sampler);

    final accumulator = StreamTextAccumulator()..append('Short opening text.');
    host.showEvent(_thinkingEvent(accumulator));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 16));
    expect(find.byType(StreamedMarkdownReveal), findsOneWidget);
    host.recordSmoothnessFrame(
      elapsed: const Duration(milliseconds: 16),
      renderedPrefixCommits: 1,
      backlogUnits: 17,
      structuralReleases: 0,
      terminal: false,
      visibleTextUnits: 2,
      canonicalTextUnits: 19,
      firstTerminalParity: false,
      arrivalToVisibleUs: 16000,
    );

    accumulator.append('\n\n${_overflowText()}');
    host.showEvent(_thinkingEvent(accumulator));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 32));
    host.recordSmoothnessFrame(
      elapsed: const Duration(milliseconds: 48),
      renderedPrefixCommits: 1,
      backlogUnits: 900,
      structuralReleases: 0,
      terminal: false,
      visibleTextUnits: 24,
      canonicalTextUnits: 900,
      firstTerminalParity: false,
      arrivalToVisibleUs: 16000,
    );
    expect(sampler.frames, hasLength(2));
    final residualBefore = host.tailResidualPx;
    expect(host.followTailAfterFrame(), isFalse);
    expect(host.tailResidualPx, greaterThanOrEqualTo(0));
    expect(host.tailResidualPx, lessThanOrEqualTo(residualBefore + 0.01));
    expect(host.followFrameCount, greaterThanOrEqualTo(0));
    await tester.pump(const Duration(milliseconds: 16));
    expect(host.tailResidualPx, greaterThanOrEqualTo(0));
  });
}
