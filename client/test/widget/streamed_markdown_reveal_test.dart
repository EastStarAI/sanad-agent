import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/domain/models/stream_text_accumulator.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/app_markdown_renderer.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/event_tile.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/markdown_render_probe.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/markdown_render_scope.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/streamed_markdown_reveal.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

class _RevealFixture {
  _RevealFixture(String seed, {this.scopeKey = 'reveal-scope'})
    : accumulator = StreamTextAccumulator()..append(seed),
      probe = MarkdownRenderProbe();

  StreamTextAccumulator accumulator;
  final MarkdownRenderProbe probe;
  final String scopeKey;

  String get data => accumulator.materialize();
  StreamTextView get view => accumulator.view;

  void append(String delta) => accumulator.append(delta);
  void replace(String value) => accumulator = StreamTextAccumulator()..append(value);
}

Widget _host({
  required _RevealFixture fixture,
  bool bypassed = false,
  bool disableAnimations = false,
  bool tickerEnabled = true,
  bool? containsRtl,
  VoidCallback? onLayoutChanged,
  bool scrollable = false,
}) {
  final reveal = SizedBox(
    width: 500,
    child: MarkdownRenderScope(
      scopeKey: fixture.scopeKey,
      probe: fixture.probe,
      child: StreamedMarkdownReveal(
        data: fixture.data,
        textView: fixture.view,
        containsRtl: containsRtl,
        bypassed: bypassed,
        isFinal: true,
        blockMode: true,
        assistantProbe: true,
        onLayoutChanged: onLayoutChanged,
      ),
    ),
  );
  return MaterialApp(
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    home: Scaffold(
      body: MediaQuery(
        data: MediaQueryData(disableAnimations: disableAnimations),
        child: TickerMode(
          enabled: tickerEnabled,
          child: scrollable
              ? SingleChildScrollView(child: reveal)
              : Align(alignment: Alignment.topLeft, child: reveal),
        ),
      ),
    ),
  );
}

String _visibleText(WidgetTester tester) {
  final buffer = StringBuffer();
  for (final richText in tester.widgetList<RichText>(find.byType(RichText))) {
    void walk(InlineSpan span) {
      if (span is TextSpan) {
        buffer.write(span.text ?? '');
        span.children?.forEach(walk);
      }
    }

    walk(richText.text);
  }
  return buffer.toString();
}

Future<void> _settleFrames(WidgetTester tester, int frames) async {
  for (var i = 0; i < frames; i += 1) {
    await tester.pump(const Duration(milliseconds: 16));
  }
}

void main() {
  testWidgets('chunk arrival changes target only and publishes one committed prefix per frame', (
    tester,
  ) async {
    final fixture = _RevealFixture('Hello \n');
    await tester.pumpWidget(_host(fixture: fixture));
    await tester.pump();

    expect(_visibleText(tester), isEmpty);
    final readsBefore = fixture.probe.prefixMaterializationReads;

    // Appending content is a target-only change; the frame that applies it does
    // not publish un-revealed text.
    fixture.append('world\n');
    await tester.pumpWidget(_host(fixture: fixture));
    expect(_visibleText(tester), isEmpty);
    expect(fixture.probe.prefixMaterializationReads, readsBefore);

    fixture.append(' again\n');
    await tester.pumpWidget(_host(fixture: fixture));
    expect(_visibleText(tester), isEmpty);

    // One tick publishes at most one committed prefix without flattening the
    // already completed prefix for the buffered #625 range path.
    await tester.pump(const Duration(milliseconds: 100));
    final revealed = _visibleText(tester);
    expect(revealed, isNotEmpty);
    expect(revealed, contains('Hello'));
    expect(fixture.probe.prefixMaterializationReads, readsBefore);

    // A second pump without a new tick cannot append another committed revision
    // in the same frame.
    await tester.pump(Duration.zero);
    expect(_visibleText(tester), revealed);

    // Drain deterministically under the fixed fixture; catch-up converges.
    await _settleFrames(tester, 120);
    expect(_visibleText(tester), contains('world'));
    expect(_visibleText(tester), contains('again'));
    expect(fixture.probe.prefixMaterializationReads, readsBefore);
  });

  testWidgets('grapheme pacing never splits emoji or combining sequences and carries credit', (
    tester,
  ) async {
    const family = '👨‍👩‍👧‍👦';
    const combining = 'e\u0301';
    const visibleSource = 'a$family$combining';
    const source = '$visibleSource\n';
    final fixture = _RevealFixture(source);
    await tester.pumpWidget(_host(fixture: fixture));
    await tester.pump();

    final observed = <String>{};
    for (var i = 0; i < 200; i += 1) {
      await tester.pump(const Duration(milliseconds: 16));
      final text = _visibleText(tester);
      observed.add(text);
      expect(source.startsWith(text), isTrue, reason: 'revealed prefix stays inside target');
      if (text.isNotEmpty) {
        expect(
          text == 'a' ||
              text == 'a$family' ||
              text == visibleSource ||
              text.endsWith(family) ||
              text == visibleSource,
          isTrue,
          reason: 'never publishes a partial emoji or combining cluster: $text',
        );
        expect(text.endsWith('\u0301') || !text.contains('e'), isTrue);
      }
      if (text == visibleSource) break;
    }
    expect(observed, containsAllInOrder(<String>['', 'a', 'a$family', visibleSource]));
    // At 40 graphemes/s, a 16 ms frame banks 0.64 grapheme: the first whole
    // grapheme cannot appear before accumulated credit crosses 1.
    final fixture2 = _RevealFixture('abcde\n', scopeKey: 'credit');
    await tester.pumpWidget(_host(fixture: fixture2));
    await tester.pump();
    expect(_visibleText(tester), isEmpty);
    await tester.pump(const Duration(milliseconds: 16));
    expect(_visibleText(tester), 'a');
    await tester.pump(const Duration(milliseconds: 16));
    expect(_visibleText(tester), 'a');
    await tester.pump(const Duration(milliseconds: 16));
    expect(_visibleText(tester), 'ab');
  });

  testWidgets('replacement resets the reveal lineage and starts from empty', (tester) async {
    final fixture = _RevealFixture('first line of text\n');
    await tester.pumpWidget(_host(fixture: fixture));
    await tester.pump();
    await _settleFrames(tester, 20);
    final before = _visibleText(tester);
    expect(before, isNotEmpty);

    fixture.replace('replacement\n');
    await tester.pumpWidget(_host(fixture: fixture));
    expect(_visibleText(tester), isEmpty);
  });

  testWidgets('terminal bypass wins over a staged tick and renders full canonical data', (
    tester,
  ) async {
    final fixture = _RevealFixture('streamed answer with backlog');
    await tester.pumpWidget(_host(fixture: fixture));
    await tester.pump();
    await _settleFrames(tester, 2);
    expect(_visibleText(tester), isNot('streamed answer with backlog'));

    await tester.pumpWidget(_host(fixture: fixture, bypassed: true));
    expect(_visibleText(tester), 'streamed answer with backlog');
  });

  testWidgets('TickerMode mute does not spend muted time and resets elapsed on resume', (
    tester,
  ) async {
    final fixture = _RevealFixture('abcdefghijklmnopqrstuvwxyz\n');
    await tester.pumpWidget(_host(fixture: fixture));
    await tester.pump();
    await _settleFrames(tester, 3);
    final beforeMute = _visibleText(tester);
    expect(beforeMute, isNotEmpty);

    await tester.pumpWidget(_host(fixture: fixture, tickerEnabled: false));
    await tester.pump(const Duration(seconds: 2));
    expect(_visibleText(tester), beforeMute);

    await tester.pumpWidget(_host(fixture: fixture, tickerEnabled: true));
    await tester.pump();
    // Resuming starts a new elapsed origin: no jump for muted time.
    expect(_visibleText(tester), beforeMute);
    await tester.pump(const Duration(milliseconds: 100));
    final afterResume = _visibleText(tester);
    expect(afterResume.length, greaterThan(beforeMute.length));
    expect(afterResume.length - beforeMute.length, lessThan(20));
  });

  testWidgets('disposal stops the ticker without publishing or materializing a prefix', (
    tester,
  ) async {
    final fixture = _RevealFixture('dispose without publish');
    await tester.pumpWidget(_host(fixture: fixture));
    await tester.pump();
    await _settleFrames(tester, 2);
    final readsBefore = fixture.probe.prefixMaterializationReads;

    await tester.pumpWidget(const SizedBox.shrink());
    expect(fixture.probe.prefixMaterializationReads, readsBefore);
    expect(tester.takeException(), isNull);
    await tester.pump(const Duration(seconds: 1));
    expect(tester.takeException(), isNull);
  });

  testWidgets('reduced motion via MediaQuery and platform flag independently flushes pacing', (
    tester,
  ) async {
    final fixture = _RevealFixture('reduced motion content');
    await tester.pumpWidget(_host(fixture: fixture, disableAnimations: true));
    await tester.pump();
    expect(_visibleText(tester), 'reduced motion content');

    final fixture2 = _RevealFixture('platform motion content', scopeKey: 'platform');
    tester.binding.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(reduceMotion: true);
    addTearDown(tester.binding.platformDispatcher.clearAccessibilityFeaturesTestValue);
    await tester.pumpWidget(_host(fixture: fixture2));
    await tester.pump();
    expect(_visibleText(tester), 'platform motion content');
  });

  testWidgets('toggle reduced motion during backlog flushes and toggle-off never hides visible text', (
    tester,
  ) async {
    final fixture = _RevealFixture('toggle reduced motion backlog content\n');
    await tester.pumpWidget(_host(fixture: fixture));
    await tester.pump();
    await _settleFrames(tester, 2);
    final partial = _visibleText(tester);
    expect(partial, isNotEmpty);
    expect(partial.length, lessThan(fixture.data.length));

    await tester.pumpWidget(_host(fixture: fixture, disableAnimations: true));
    final fullBeforeToggleOff = _visibleText(tester);
    expect(fullBeforeToggleOff, contains('toggle reduced motion backlog content'));

    await tester.pumpWidget(_host(fixture: fixture));
    expect(_visibleText(tester), fullBeforeToggleOff);

    // Subsequent streaming remains visible and never rewinds to a shorter prefix.
    fixture.append(' more\n');
    await tester.pumpWidget(_host(fixture: fixture));
    expect(_visibleText(tester), contains('backlog content'));
    await _settleFrames(tester, 120);
    expect(_visibleText(tester), contains('more'));
  });

  testWidgets('long completed prefix and large tail reveal progressively without per-frame prefix flattening', (
    tester,
  ) async {
    final prefixLines = List.generate(
      140,
      (index) => 'prefix line $index ${'p' * 50}',
    ).join('\n');
    final prefix = '$prefixLines\n';
    final fixture = _RevealFixture(prefix, scopeKey: 'long-prefix');
    await tester.pumpWidget(
      _host(fixture: fixture, bypassed: true, containsRtl: false, scrollable: true),
    );
    await tester.pump();
    final prefixReadsBefore = fixture.probe.prefixMaterializationReads;

    final fence =
        '```dart\n${List.generate(320, (index) => 'final value$index = $index;').join('\n')}\n```\n';
    final tail = 'tail ${List.generate(80, (index) => 'word$index').join(' ')}\n';
    fixture.append('$fence$tail');
    await tester.pumpWidget(
      _host(fixture: fixture, bypassed: false, containsRtl: false, scrollable: true),
    );
    await tester.pump();
    final materializationsBeforeFrames = fixture.accumulator.materializationCount;

    var previousCompleted = fixture.probe.completedBlockBuilds;
    var previousTail = fixture.probe.tailBuilds;
    var previousBuiltUnits = fixture.probe.builtSourceUnits;
    var maxProductiveTailBuildUnits = 0;
    var productiveFrames = 0;
    for (var frame = 0; frame < 220; frame += 1) {
      await tester.pump(const Duration(milliseconds: 16));
      final completed = fixture.probe.completedBlockBuilds;
      final tailBuilds = fixture.probe.tailBuilds;
      final builtUnits = fixture.probe.builtSourceUnits;
      final completedDelta = completed - previousCompleted;
      final tailDelta = tailBuilds - previousTail;
      final builtDelta = builtUnits - previousBuiltUnits;
      if (tailDelta > 0 && completedDelta == 0) {
        productiveFrames += 1;
        if (builtDelta > maxProductiveTailBuildUnits) {
          maxProductiveTailBuildUnits = builtDelta;
        }
      }
      previousCompleted = completed;
      previousTail = tailBuilds;
      previousBuiltUnits = builtUnits;
    }

    final partialVisible = _visibleText(tester);
    expect(partialVisible, contains('final value10 = 10;'));
    expect(partialVisible.length, greaterThan(prefix.length + 1000));
    expect(partialVisible, isNot(contains('final value319 = 319;')));
    expect(partialVisible, isNot(contains('word79')));
    expect(productiveFrames, greaterThan(0));
    expect(fixture.probe.prefixMaterializationReads, prefixReadsBefore);
    expect(fixture.accumulator.materializationCount, materializationsBeforeFrames);
    expect(maxProductiveTailBuildUnits, lessThan(prefix.length ~/ 2));

    // Terminal bypass resolves the remaining backlog to full canonical parity.
    await tester.pumpWidget(
      _host(fixture: fixture, bypassed: true, containsRtl: false, scrollable: true),
    );
    await tester.pump();
    final terminalVisible = _visibleText(tester);
    expect(terminalVisible, contains('final value319 = 319;'));
    expect(terminalVisible, contains(tail.trim()));
    expect(terminalVisible, contains('word79'));
  });

  testWidgets('fenced code blocks and pipe tables reveal progressively line by line', (
    tester,
  ) async {
    const source =
        'Intro prose line.\n\n'
        '```dart\n'
        'final alpha = 1;\n'
        'final beta = 2;\n'
        '```\n\n'
        '| AlphaCell | BetaCell |\n'
        '| --- | --- |\n'
        '| FirstRow | SecondRow |\n\n'
        'Tail ending.\n';
    final fixture = _RevealFixture(source);
    await tester.pumpWidget(_host(fixture: fixture));
    await tester.pump();

    var sawPartialCode = false;
    var sawPartialTable = false;
    for (var frame = 0; frame < 600; frame += 1) {
      await tester.pump(const Duration(milliseconds: 16));
      final visible = _visibleText(tester);
      if (visible.contains('final alpha = 1;') && !visible.contains('final beta = 2;')) {
        sawPartialCode = true;
      }
      if (visible.contains('AlphaCell') && !visible.contains('SecondRow')) {
        sawPartialTable = true;
      }
      if (visible.contains('Tail ending.')) break;
    }

    expect(sawPartialCode, isTrue, reason: 'a fenced code block must reveal progressively');
    expect(sawPartialTable, isTrue, reason: 'a pipe table must reveal progressively');
    final finalVisible = _visibleText(tester);
    expect(finalVisible, contains('final beta = 2;'));
    expect(finalVisible, contains('SecondRow'));
    expect(finalVisible, contains('Tail ending.'));
  });

  testWidgets('EventTile assistant boundary preserves selection, probe, arm and full-copy parity', (
    tester,
  ) async {
    final fixture = _RevealFixture('Hello **world**');
    final event = CanonicalEvent(
      id: 'assistant-1',
      kind: EventKind.finalAnswer,
      status: EventStatus.running,
      timestamp: DateTime.utc(2026, 12, 17),
      sessionId: 'session-1',
      runId: 'run-1',
      modelStepId: 'step-1',
    ).copyWith(textView: fixture.view);
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map)['text'] as String?;
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );

    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: SizedBox(
            width: 500,
            child: MarkdownRenderScope(
              scopeKey: 'tile-scope',
              probe: fixture.probe,
              child: EventTile(
                key: const ValueKey('tile-assistant-1'),
                event: event,
                streamRevealBypassed: false,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.byKey(const Key('assistant_message_body:assistant-1')), findsOneWidget);
    expect(find.byType(SelectionArea), findsWidgets);

    final reveal = tester.widget<StreamedMarkdownReveal>(find.byType(StreamedMarkdownReveal));
    expect(reveal.isFinal, isTrue);
    expect(reveal.blockMode, isTrue);
    expect(reveal.assistantProbe, isTrue);
    expect(reveal.data, 'Hello **world**');

    // Copy actions copy the full canonical text, independent of the revealed prefix.
    final copyButton = find.byTooltip('Copy').first;
    await tester.tap(copyButton);
    await tester.pump();
    expect(copied, 'Hello **world**');
    await tester.pump(const Duration(seconds: 6));
    await tester.pumpAndSettle();

    // Late canonical RTL direction travels through the same committed tuple.
    final rtlFixture = _RevealFixture('hello RTL', scopeKey: 'rtl');
    await tester.pumpWidget(_host(fixture: rtlFixture, containsRtl: true));
    await tester.pump(const Duration(seconds: 2));
    final renderer = tester.widget<AppMarkdownRenderer>(find.byType(AppMarkdownRenderer));
    expect(renderer.containsRtl, isTrue);
    expect(renderer.isFinal, isTrue);
    expect(renderer.blockMode, isTrue);
    expect(renderer.assistantProbe, isTrue);
  });
}
