import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/domain/models/stream_text_accumulator.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/markdown_render_probe.dart';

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
}
