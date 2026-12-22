import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/driver/ui_inspection_text.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/domain/models/stream_text_accumulator.dart';
import 'package:sanad_client/features/conversations/domain/stores/conversation_state.dart';
import 'package:sanad_client/features/conversations/presentation/utils/text_utils.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/app_markdown_renderer.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/event_tile.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/incremental_markdown_body.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/markdown_block_cache.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/markdown_render_probe.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/markdown_render_scope.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/markdown_style_helper.dart';
import 'package:sanad_client/features/devices/domain/models/capability.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:sanad_client/shared/widgets/copy_button.dart';

import '../support/synthetic_arabic_markdown.dart';

const String _scopeKey = 'device-1|session-1|0|user-1';

CanonicalEvent _event({
  String id = 'thinking_step-1',
  EventKind kind = EventKind.thinking,
  EventStatus status = EventStatus.running,
  String? text,
  StreamTextView? view,
  Map<String, dynamic>? metadata,
}) {
  final base = CanonicalEvent(
    id: id,
    kind: kind,
    status: status,
    timestamp: DateTime.utc(2026, 12, 17),
    sessionId: 'session-1',
    runId: 'run-1',
    modelStepId: 'step-1',
    metadata: metadata,
  );
  if (view != null) return base.copyWith(textView: view);
  return base.copyWith(text: text ?? '');
}

Future<void> _pumpAssistant(
  WidgetTester tester, {
  required MarkdownRenderProbe probe,
  required CanonicalEvent event,
  MarkdownBlockCache? cache,
  String scopeKey = _scopeKey,
  Key? tileKey,
  Widget? sibling,
}) {
  return tester.pumpWidget(
    MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(
        body: SizedBox(
          width: 600,
          child: MarkdownRenderScope(
            scopeKey: scopeKey,
            probe: probe,
            cache: cache,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (sibling != null) sibling,
                EventTile(
                  key: tileKey ?? ValueKey('tile-${event.id}'),
                  event: event,
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
}

String _normalized(String value) => value.replaceAll(RegExp(r'\s+'), ' ').trim();

Future<String> _pumpBaselineText(WidgetTester tester, String source) async {
  await tester.pumpWidget(
    MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(
        body: SizedBox(
          width: 600,
          child: SelectionArea(
            child: Directionality(
              textDirection: TextUtils.getTextDirection(source),
              child: AppMarkdownRenderer(data: source, isFinal: true),
            ),
          ),
        ),
      ),
    ),
  );
  final element = tester.element(find.byType(AppMarkdownRenderer));
  return _normalized(allInspectableDescendantText(element) ?? '');
}

String _assistantText(WidgetTester tester, String eventId) {
  final element = tester.element(
    find.byKey(Key('assistant_message_body:$eventId')),
  );
  return _normalized(allInspectableDescendantText(element) ?? '');
}

void main() {
  testWidgets(
    'safe streaming fixture processes each committed block source once across rendered revisions',
    (tester) async {
      final probe = MarkdownRenderProbe();
      final accumulator = StreamTextAccumulator();
      final chunks = <String>[
        'Alpha paragraph.\n\n',
        '# Heading\n\n',
        '```\nline one\n```\n\n',
      ];

      for (final chunk in chunks) {
        accumulator.append(chunk);
        await _pumpAssistant(
          tester,
          probe: probe,
          event: _event(view: accumulator.view),
        );
      }

      expect(probe.parseCalls, 3, reason: 'each completed block parses once');
      expect(probe.buildCalls, 3, reason: 'each completed block builds once');
      expect(probe.completedBlockBuilds, 3);
      expect(probe.tailBuilds, 0);

      final parsedBefore = probe.parsedSourceUnits;
      final builtBefore = probe.builtSourceUnits;
      final tailBefore = probe.tailBuilds;

      final tailChunks = <String>['Tail ', 'word ', 'word ', 'word ', 'word '];
      var expectedTailUnits = 0;
      var tailLength = 0;
      for (final chunk in tailChunks) {
        accumulator.append(chunk);
        tailLength += chunk.length;
        expectedTailUnits += tailLength;
        await _pumpAssistant(
          tester,
          probe: probe,
          event: _event(view: accumulator.view),
        );
      }

      expect(
        probe.parsedSourceUnits - parsedBefore,
        expectedTailUnits,
        reason: 'only the trailing block reparses as it grows',
      );
      expect(
        probe.builtSourceUnits - builtBefore,
        expectedTailUnits,
        reason: 'only the trailing block rebuilds as it grows',
      );
      expect(probe.parseCalls - 3, tailChunks.length);
      expect(probe.completedBlockBuilds, 3);
      expect(probe.tailBuilds - tailBefore, tailChunks.length);
    },
  );

  testWidgets(
    'synthetic Arabic multi-block stream stays incremental and reports no fallback',
    (tester) async {
      tester.view.physicalSize = const Size(800, 1400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final probe = MarkdownRenderProbe();
      final accumulator = StreamTextAccumulator();
      final chunks = syntheticArabicMarkdownChunks(chunkSize: 40);
      for (final chunk in chunks) {
        accumulator.append(chunk);
        await _pumpAssistant(
          tester,
          probe: probe,
          event: _event(view: accumulator.view),
        );
      }
      expect(
        probe.fallbackRevisions,
        0,
        reason: 'fallback histogram: ${probe.fallbackReasons}',
      );
      expect(probe.fallbackReasons, isEmpty);
      expect(probe.completedBlockBuilds, greaterThanOrEqualTo(6));
      final finalText = accumulator.materialize();
      expect(
        _assistantText(tester, 'thinking_step-1'),
        _normalized(await _pumpBaselineText(tester, finalText)),
      );
    },
  );

  testWidgets(
    'synthetic fenced content, thematic/setext, inline HTML and tables stay incremental with baseline parity',
    (tester) async {
      tester.view.physicalSize = const Size(800, 1600);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      const fixtures = <String>[
        '```dart\nfinal values = <String>[]; // a | b\n---\n<https://example.com>\nTitle\n-\n```\n\nAfter.',
        'Intro paragraph.\n\n---\n\n***\n\n___\n\nHeading\n===\n\nTitle\n-\n\nNext.',
        'Inline <br> tag and <https://example.com> link.\n\n- item <br> <mailto:a@b.com>\n\nAfter.',
        '| A | B |\n| --- | --- |\n| 1 | 2 |\n\nAfter table.',
      ];
      for (var fixtureIndex = 0; fixtureIndex < fixtures.length; fixtureIndex++) {
        final fixture = fixtures[fixtureIndex];
        final probe = MarkdownRenderProbe();
        final accumulator = StreamTextAccumulator();
        final eventId = 'synthetic_fallback_case-$fixtureIndex';
        for (var start = 0; start < fixture.length; start += 40) {
          final end = (start + 40).clamp(0, fixture.length);
          accumulator.append(fixture.substring(start, end));
          await _pumpAssistant(
            tester,
            probe: probe,
            event: _event(id: eventId, view: accumulator.view),
          );
        }
        expect(
          probe.fallbackRevisions,
          0,
          reason: 'case $fixtureIndex histogram: ${probe.fallbackReasons}',
        );
        expect(probe.fallbackReasons, isEmpty, reason: 'case $fixtureIndex');
        final finalText = accumulator.materialize();
        expect(
          _assistantText(tester, eventId),
          _normalized(await _pumpBaselineText(tester, finalText)),
          reason: 'case $fixtureIndex baseline parity',
        );
      }
    },
  );

  testWidgets(
    'list-to-fenced transition with unproven ownership falls back with baseline parity',
    (tester) async {
      tester.view.physicalSize = const Size(800, 1400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      const source = '- item\n```\n\nliteral\n```\n';
      final probe = MarkdownRenderProbe();
      final accumulator = StreamTextAccumulator();
      for (var start = 0; start < source.length; start += 8) {
        final end = (start + 8).clamp(0, source.length);
        accumulator.append(source.substring(start, end));
        await _pumpAssistant(
          tester,
          probe: probe,
          event: _event(view: accumulator.view),
        );
      }
      expect(probe.fallbackRevisions, greaterThan(0));
      expect(
        probe.fallbackReasons['list_container_transition'],
        greaterThan(0),
        reason: 'fallback histogram: ${probe.fallbackReasons}',
      );
      expect(
        _assistantText(tester, 'thinking_step-1'),
        _normalized(await _pumpBaselineText(tester, source)),
      );
    },
  );

  testWidgets('fixed-input pins do zero eligible rework', (tester) async {
    final probe = MarkdownRenderProbe();
    final cache = MarkdownBlockCache(probe: probe);
    final event = _event(
      status: EventStatus.done,
      kind: EventKind.finalAnswer,
      id: 'answer_step-1',
      text: 'Intro paragraph.\n\nSecond paragraph.\n\nTail paragraph.',
    );
    final tick = ValueNotifier<int>(0);
    addTearDown(tick.dispose);

    Future<void> pumpWithTick() {
      return tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: SizedBox(
              width: 600,
              child: MarkdownRenderScope(
                scopeKey: _scopeKey,
                probe: probe,
                cache: cache,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    ValueListenableBuilder<int>(
                      valueListenable: tick,
                      builder: (_, value, _) => Text('unrelated $value'),
                    ),
                    EventTile(
                      key: const ValueKey('answer_step-1'),
                      event: event,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    }

    await pumpWithTick();
    final parse = probe.parseCalls;
    final builds = probe.buildCalls;
    final parsedUnits = probe.parsedSourceUnits;

    // (a) unrelated row publication / parent rebuild with identical text+style.
    tick.value = 1;
    await tester.pump();
    expect(probe.parseCalls, parse);
    expect(probe.buildCalls, builds);
    expect(probe.parsedSourceUnits, parsedUnits);

    // (b) re-pump of the same rendered revision.
    await pumpWithTick();
    expect(probe.parseCalls, parse);
    expect(probe.buildCalls, builds);

    // (c) viewport remount within scope and budget: parse hit, build allowed.
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: SizedBox(
            width: 600,
            child: MarkdownRenderScope(
              scopeKey: _scopeKey,
              probe: probe,
              cache: cache,
              child: EventTile(
                key: const ValueKey('answer_step-1-remounted'),
                event: event,
              ),
            ),
          ),
        ),
      ),
    );
    expect(probe.parseCalls, parse, reason: 'in-budget remount parses nothing');
    expect(probe.cacheHits, greaterThan(0));

    // (e) exact distinct-ID settle with identical final text under budget.
    final thinkingProbe = MarkdownRenderProbe();
    await _pumpAssistant(
      tester,
      probe: thinkingProbe,
      event: _event(
        id: 'thinking_step-1',
        kind: EventKind.thinking,
        status: EventStatus.running,
        text: 'Completed paragraph.\n\nTail paragraph.',
      ),
    );
    final thinkingParses = thinkingProbe.parseCalls;
    expect(thinkingParses, greaterThan(0));
    await _pumpAssistant(
      tester,
      probe: thinkingProbe,
      tileKey: const ValueKey('answer_step-1'),
      event: _event(
        id: 'answer_step-1',
        kind: EventKind.finalAnswer,
        status: EventStatus.done,
        text: 'Completed paragraph.\n\nTail paragraph.',
      ),
    );
    expect(
      thinkingProbe.parseCalls,
      thinkingParses,
      reason: 'settle must not re-parse eligible unchanged blocks',
    );
    expect(
      find.byKey(const Key('assistant_message_body:answer_step-1')),
      findsOneWidget,
    );
    expect(find.byType(CopyButton), findsWidgets);
    expect(_assistantText(tester, 'answer_step-1'), contains('Tail paragraph.'));
  });

  testWidgets('unchanged tail promotion adds zero parse/build', (tester) async {
    final probe = MarkdownRenderProbe();
    final accumulator = StreamTextAccumulator();
    accumulator.append('Promoted paragraph');
    await _pumpAssistant(
      tester,
      probe: probe,
      event: _event(view: accumulator.view),
    );
    expect(probe.parseCalls, 1);
    expect(probe.buildCalls, 1);
    expect(probe.tailBuilds, 1);
    expect(probe.completedBlockBuilds, 0);

    accumulator.append('\n');
    await _pumpAssistant(
      tester,
      probe: probe,
      event: _event(view: accumulator.view),
    );
    expect(probe.parseCalls, 1);
    expect(probe.buildCalls, 1);

    accumulator.append('\n');
    await _pumpAssistant(
      tester,
      probe: probe,
      event: _event(view: accumulator.view),
    );
    expect(probe.parseCalls, 1);
    expect(probe.buildCalls, 1);
    expect(probe.promotions, 1);
    expect(probe.completedBlockBuilds, 0);
    expect(_assistantText(tester, 'thinking_step-1'), contains('Promoted paragraph'));
  });

  testWidgets(
    'changed, truncated, out-of-budget finals and fallback miss correctly with parity',
    (tester) async {
      // Changed final: completed block hits, changed tail parses once.
      final probe = MarkdownRenderProbe();
      final cache = MarkdownBlockCache(probe: probe);
      await _pumpAssistant(
        tester,
        probe: probe,
        cache: cache,
        event: _event(text: 'Intro block.\n\nTail one.'),
      );
      final before = probe.parseCalls;
      await _pumpAssistant(
        tester,
        probe: probe,
        cache: cache,
        tileKey: const ValueKey('answer_step-1'),
        event: _event(
          id: 'answer_step-1',
          kind: EventKind.finalAnswer,
          status: EventStatus.done,
          text: 'Intro block.\n\nTail two.',
        ),
      );
      expect(probe.parseCalls - before, 1);
      expect(_assistantText(tester, 'answer_step-1'), contains('Tail two.'));
      expect(_assistantText(tester, 'answer_step-1'), isNot(contains('Tail one.')));

      // Truncated/changed final does not reuse stale rendered text.
      await _pumpAssistant(
        tester,
        probe: probe,
        cache: cache,
        tileKey: const ValueKey('answer_step-1-more'),
        event: _event(
          id: 'answer_step-1-more',
          kind: EventKind.finalAnswer,
          status: EventStatus.done,
          text: 'Intro block. Short',
        ),
      );
      expect(_assistantText(tester, 'answer_step-1-more'), contains('Intro block. Short'));
      expect(_assistantText(tester, 'answer_step-1-more'), isNot(contains('Tail two.')));

      // Out-of-budget blocks bypass cache and still render correctly.
      final boundedProbe = MarkdownRenderProbe();
      final boundedCache = MarkdownBlockCache(
        maxSourceChars: 12,
        probe: boundedProbe,
      );
      const longText = 'This completed block is long.\n\nTail.';
      await _pumpAssistant(
        tester,
        probe: boundedProbe,
        cache: boundedCache,
        event: _event(text: longText),
      );
      expect(
        boundedProbe.missReasons[MarkdownBlockCache.missOversize],
        greaterThan(0),
      );
      expect(
        _assistantText(tester, 'thinking_step-1'),
        _normalized(await _pumpBaselineText(tester, longText)),
      );

      // Unsafe fallback records per-revision work and preserves output parity.
      final fallbackProbe = MarkdownRenderProbe();
      final accumulator = StreamTextAccumulator();
      accumulator.append('Intro paragraph.\n\n');
      await _pumpAssistant(
        tester,
        probe: fallbackProbe,
        event: _event(view: accumulator.view),
      );
      final fallbackBefore = fallbackProbe.fallbackRevisions;
      accumulator.append('> quote one');
      await _pumpAssistant(
        tester,
        probe: fallbackProbe,
        event: _event(view: accumulator.view),
      );
      expect(fallbackProbe.fallbackRevisions, greaterThan(fallbackBefore));
      expect(fallbackProbe.fallbackReasons['blockquote'], greaterThan(0));
      final parsedBeforeFallbackGrowth = fallbackProbe.parsedSourceUnits;
      final sourceBeforeGrowth = accumulator.materialize();
      accumulator.append(' more');
      await _pumpAssistant(
        tester,
        probe: fallbackProbe,
        event: _event(view: accumulator.view),
      );
      final sourceAfterGrowth = accumulator.materialize();
      expect(
        fallbackProbe.parsedSourceUnits - parsedBeforeFallbackGrowth,
        sourceAfterGrowth.length,
        reason: 'fallback reparses the changing whole document each revision',
      );
      expect(sourceBeforeGrowth, isNotEmpty);
      final fallbackText = _assistantText(tester, 'thinking_step-1');
      final baselineFallback = await _pumpBaselineText(tester, sourceAfterGrowth);
      expect(fallbackText, baselineFallback);
    },
  );

  testWidgets('T3 append proof and replacement matrix', (tester) async {
    final probe = MarkdownRenderProbe();
    final accumulator = StreamTextAccumulator();
    accumulator.append('Buffer block.\n\nTail');
    await _pumpAssistant(
      tester,
      probe: probe,
      event: _event(view: accumulator.view),
    );
    expect(_assistantText(tester, 'thinking_step-1'), contains('Buffer block.'));

    // Same end with identical buffer is an unchanged revision.
    final parseAfterFirst = probe.parseCalls;
    await _pumpAssistant(
      tester,
      probe: probe,
      event: _event(view: accumulator.view),
    );
    expect(probe.parseCalls, parseAfterFirst);

    // Older view / lower end is not an append proof.
    final olderView = accumulator.view;
    final olderSource = accumulator.materialize();
    accumulator.append(' longer');
    await _pumpAssistant(
      tester,
      probe: probe,
      event: _event(view: accumulator.view),
    );
    expect(_assistantText(tester, 'thinking_step-1'), contains('Tail longer'));
    final parseWithLonger = probe.parseCalls;
    await _pumpAssistant(
      tester,
      probe: probe,
      event: _event(view: olderView),
    );
    expect(probe.parseCalls, greaterThan(parseWithLonger));
    final olderText = _assistantText(tester, 'thinking_step-1');
    expect(olderText, isNot(contains('longer')));
    expect(olderText, contains('Tail'));

    // Different buffer with the same text is not an append proof.
    final otherBuffer = StreamTextAccumulator();
    otherBuffer.append(olderSource);
    final parseBeforeOther = probe.parseCalls;
    await _pumpAssistant(
      tester,
      probe: probe,
      event: _event(view: otherBuffer.view),
    );
    expect(probe.parseCalls, greaterThan(parseBeforeOther));

    // Equal-length plain replacement (snapshot/auto replacement path).
    final parseBeforeReplacement = probe.parseCalls;
    await _pumpAssistant(
      tester,
      probe: probe,
      event: _event(text: 'Buffer block.\n\nTail X'),
    );
    expect(probe.parseCalls, greaterThan(parseBeforeReplacement));
    expect(_assistantText(tester, 'thinking_step-1'), contains('Tail X'));

    // Plain views with the same string are an unchanged revision.
    final parseAfterPlain = probe.parseCalls;
    final buildAfterPlain = probe.buildCalls;
    await _pumpAssistant(
      tester,
      probe: probe,
      event: _event(text: 'Buffer block.\n\nTail X'),
    );
    expect(probe.parseCalls, parseAfterPlain);
    expect(probe.buildCalls, buildAfterPlain);

    // Real T3 store modes keep output text intact across replacement modes.
    for (final mode in [
      ThinkingStreamMode.delta,
      ThinkingStreamMode.snapshot,
      ThinkingStreamMode.auto,
    ]) {
      final state = ConversationState(thinkingStreamMode: mode);
      final modeProbe = MarkdownRenderProbe();
      final chunks = <String>['Alpha ', 'Beta ', 'Gamma'];
      for (final chunk in chunks) {
        state.apply(
          CanonicalEvent(
            id: 'thinking_step-1',
            kind: EventKind.thinking,
            status: EventStatus.running,
            timestamp: DateTime.utc(2026, 12, 17),
            sessionId: 'session-1',
            modelStepId: 'step-1',
            text: chunk,
          ),
        );
        final storeEvent = state.events.single;
        await _pumpAssistant(
          tester,
          probe: modeProbe,
          event: storeEvent,
        );
        expect(
          _assistantText(tester, storeEvent.id),
          _normalized(storeEvent.text),
          reason: 'mode ${mode.name}',
        );
      }
    }
  });

  testWidgets('whole-message direction and RTL predicate are exact and memoized', (
    tester,
  ) async {
    final probe = MarkdownRenderProbe();
    final accumulator = StreamTextAccumulator();
    accumulator.append('English intro.');
    await _pumpAssistant(
      tester,
      probe: probe,
      event: _event(view: accumulator.view),
    );
    expect(probe.directionScans, 1);

    await _pumpAssistant(
      tester,
      probe: probe,
      event: _event(view: accumulator.view),
    );
    expect(probe.directionScans, 1, reason: 'identical view must not rescan');

    accumulator.append(' أهلاً');
    final fullText = accumulator.materialize();
    await _pumpAssistant(
      tester,
      probe: probe,
      event: _event(view: accumulator.view),
    );
    expect(probe.directionScans, 2);
    final directionality = tester.widget<Directionality>(
      find
          .descendant(
            of: find.byType(SelectionArea),
            matching: find.byType(Directionality),
          )
          .first,
    );
    expect(directionality.textDirection, TextUtils.getTextDirection(fullText));
    expect(TextUtils.containsRtl(fullText), isTrue);
  });

  testWidgets('duplicate equal blocks share parse data but never widget identity', (
    tester,
  ) async {
    final probe = MarkdownRenderProbe();
    final cache = MarkdownBlockCache(probe: probe);
    final event = _event(
      id: 'answer_step-1',
      kind: EventKind.finalAnswer,
      status: EventStatus.done,
      text: 'Same\n\nSame',
    );
    await _pumpAssistant(
      tester,
      probe: probe,
      cache: cache,
      tileKey: const ValueKey('answer_step-1'),
      event: event,
    );
    Finder sameBlocks() => find.byWidgetPredicate(
      (widget) => widget is RichText && widget.text.toPlainText() == 'Same',
    );
    expect(sameBlocks(), findsNWidgets(2));
    final first = tester.widget<RichText>(sameBlocks().at(0));
    final second = tester.widget<RichText>(sameBlocks().at(1));
    expect(identical(first, second), isFalse);
    expect(cache.entryCount, 1);
    expect(cache.entries.single.cloneCount, 2);
    expect(probe.parseCalls, 1);
    expect(probe.completedBlockBuilds, 1);
    expect(probe.tailBuilds, 1);

    final parse = probe.parseCalls;
    final builds = probe.buildCalls;
    await _pumpAssistant(
      tester,
      probe: probe,
      cache: cache,
      tileKey: const ValueKey('answer_step-1'),
      event: event,
    );
    expect(probe.parseCalls, parse);
    expect(probe.buildCalls, builds);
    expect(sameBlocks(), findsNWidgets(2));
  });

  testWidgets('trailing block stays live markdown with no plain-text phase', (
    tester,
  ) async {
    final probe = MarkdownRenderProbe();
    final accumulator = StreamTextAccumulator();
    accumulator.append('**open bold');
    await _pumpAssistant(
      tester,
      probe: probe,
      event: _event(view: accumulator.view),
    );
    // Unclosed emphasis is literal under the locked Markdown parser: the tail
    // is still parsed on every revision instead of bypassing Markdown.
    expect(probe.parseCalls, greaterThanOrEqualTo(1));
    expect(probe.tailBuilds, greaterThanOrEqualTo(1));
    expect(_assistantText(tester, 'thinking_step-1'), contains('open bold'));

    accumulator.append(' done**');
    await _pumpAssistant(
      tester,
      probe: probe,
      event: _event(view: accumulator.view),
    );
    expect(
      find.byWidgetPredicate(
        (widget) => widget is RichText && widget.text.toPlainText() == 'open bold done',
      ),
      findsOneWidget,
    );

    // Completed heading and unclosed fence tail both render as Markdown.
    final second = StreamTextAccumulator();
    second.append('# Title\n\n```\nline one\nline two');
    await _pumpAssistant(
      tester,
      probe: MarkdownRenderProbe(),
      event: _event(view: second.view),
    );
    expect(
      find.byWidgetPredicate(
        (widget) => widget is RichText && widget.text.toPlainText() == 'Title',
      ),
      findsOneWidget,
    );
    expect(find.byType(AppCodeBlock), findsOneWidget);
    expect(
      find.byWidgetPredicate(
        (widget) => widget is RichText && widget.text.toPlainText().contains('```'),
      ),
      findsNothing,
    );
  });

  testWidgets('duplicate completed block stays pinned when its shared tail is replaced', (
    tester,
  ) async {
    final probe = MarkdownRenderProbe();
    final cache = MarkdownBlockCache(probe: probe);
    final accumulator = StreamTextAccumulator();
    accumulator.append('Same\n\nSame');
    await _pumpAssistant(
      tester,
      probe: probe,
      cache: cache,
      event: _event(view: accumulator.view),
    );
    final sharedEntries = cache.entries
        .where((entry) => entry.source == 'Same')
        .toList();
    expect(sharedEntries, hasLength(1));
    final sharedEntry = sharedEntries.single;
    expect(sharedEntry.isPinned, isTrue);
    expect(
      _assistantText(tester, 'thinking_step-1'),
      allOf(contains('Same Same'), contains('Same')),
    );

    accumulator.append(' longer');
    await _pumpAssistant(
      tester,
      probe: probe,
      cache: cache,
      event: _event(view: accumulator.view),
    );
    final retained = cache.entries
        .where((entry) => entry.source == 'Same')
        .toList();
    expect(retained, hasLength(1));
    expect(identical(retained.single, sharedEntry), isTrue);
    expect(retained.single.isPinned, isTrue);
    expect(_assistantText(tester, 'thinking_step-1'), contains('Same longer'));
  });

  testWidgets('repeated unsafe fallback replacements retain only the current fallback entry', (
    tester,
  ) async {
    final probe = MarkdownRenderProbe();
    final cache = MarkdownBlockCache(probe: probe);
    final sources = <String>[
      '> quote alpha [one](https://example.com/one)',
      '> quote beta [two](https://example.com/two)',
      '> quote gamma [three](https://example.com/three)',
      '> quote delta [four](https://example.com/four)',
    ];
    for (final source in sources) {
      await _pumpAssistant(
        tester,
        probe: probe,
        cache: cache,
        event: _event(text: source),
      );
      final state = tester.state<MarkdownBlockBodyState>(
        find.byType(MarkdownBlockBody),
      );
      expect(state.debugEntryCount, 1, reason: 'source: $source');
      expect(state.debugFallbackEntryCount, 1, reason: 'source: $source');
      expect(_assistantText(tester, 'thinking_step-1'), contains(source.substring(2, 12)));
    }
    expect(probe.fallbackRevisions, sources.length);
    expect(probe.fallbackReasons, <String, int>{'blockquote': sources.length});
    expect(probe.parseCalls, sources.length);
  });

  testWidgets('locked MarkdownBody arm reports package parse and build to the probe', (
    tester,
  ) async {
    final probe = MarkdownRenderProbe();
    const data = 'Locked **paragraph**.\n\nSecond paragraph.';
    const renderer = AppMarkdownRenderer(data: data, isFinal: true, assistantProbe: true);
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: MarkdownRenderScope(
            scopeKey: _scopeKey,
            probe: probe,
            child: const SizedBox(width: 500, child: renderer),
          ),
        ),
      ),
    );
    expect(probe.parseCalls, 1);
    expect(probe.parsedSourceUnits, data.length);
    expect(probe.buildCalls, 1);
    expect(probe.builtSourceUnits, data.length);

    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: MarkdownRenderScope(
            scopeKey: _scopeKey,
            probe: probe,
            child: const SizedBox(width: 500, child: renderer),
          ),
        ),
      ),
    );
    expect(probe.parseCalls, 1);
    expect(probe.buildCalls, 1);
  });

  testWidgets('assistant call site follows compile-time arm selector with symmetric probe witnesses', (
    tester,
  ) async {
    const bool lockedArm =
        !kReleaseMode &&
        String.fromEnvironment('SANAD_MARKDOWN_ARM') == 'locked';
    final probe = MarkdownRenderProbe();
    const data = 'Arm **paragraph**.\n\nSecond paragraph.';
    await _pumpAssistant(
      tester,
      probe: probe,
      event: _event(
        id: 'answer_step-1',
        kind: EventKind.finalAnswer,
        status: EventStatus.done,
        text: data,
      ),
    );
    expect(
      find.byKey(const Key('assistant_message_body:answer_step-1')),
      findsOneWidget,
    );
    if (lockedArm) {
      expect(
        find.byWidgetPredicate((widget) => widget is MarkdownBody),
        findsOneWidget,
      );
      expect(find.byType(MarkdownBlockBody), findsNothing);
      expect(probe.parseCalls, 1);
      expect(probe.parsedSourceUnits, data.length);
      expect(probe.buildCalls, 1);
      expect(probe.builtSourceUnits, data.length);
    } else {
      expect(find.byType(MarkdownBlockBody), findsOneWidget);
      expect(
        find.byWidgetPredicate((widget) => widget is MarkdownBody),
        findsNothing,
      );
      expect(probe.parseCalls, greaterThan(0));
      expect(probe.buildCalls, greaterThan(0));
    }
    expect(probe.materializationReads, 1);
    expect(probe.materializedSourceUnits, data.length);
    expect(probe.directionScans, 1);
    expect(_assistantText(tester, 'answer_step-1'), contains('Arm paragraph.'));
  });

  testWidgets('locked arm consumes row-owned RTL predicate without rescanning', (
    tester,
  ) async {
    Widget buildRenderer({bool? containsRtl}) => MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(
        body: SizedBox(
          width: 500,
          child: Directionality(
            textDirection: TextDirection.ltr,
            child: AppMarkdownRenderer(
              data: 'English `code`.',
              isFinal: true,
              containsRtl: containsRtl,
            ),
          ),
        ),
      ),
    );
    await tester.pumpWidget(buildRenderer(containsRtl: true));
    expect(find.text('code'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpWidget(buildRenderer());
    expect(find.text('code'), findsOneWidget);
  });

  testWidgets('probe attribution reports only assistant rows, not static Markdown', (
    tester,
  ) async {
    final probe = MarkdownRenderProbe();
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: SizedBox(
            width: 600,
            child: MarkdownRenderScope(
              scopeKey: _scopeKey,
              probe: probe,
              child: EventTile(
                key: const ValueKey('static-1'),
                isExpanded: true,
                event: _event(
                  id: 'static-1',
                  kind: EventKind.error,
                  status: EventStatus.error,
                  text: 'Static **paragraph**.\n\nSecond paragraph.',
                ),
              ),
            ),
          ),
        ),
      ),
    );
    expect(
      find.byWidgetPredicate((widget) => widget is MarkdownBody),
      findsOneWidget,
    );
    expect(probe.parseCalls, 0);
    expect(probe.buildCalls, 0);
    expect(probe.materializationReads, 0);
    expect(probe.directionScans, 0);
  });

  testWidgets('assistant probe attribution stays assistant-only beside static Markdown', (
    tester,
  ) async {
    final probe = MarkdownRenderProbe();
    await _pumpAssistant(
      tester,
      probe: probe,
      tileKey: const ValueKey('tile-assistant-1'),
      event: _event(
        id: 'answer_step-1',
        kind: EventKind.finalAnswer,
        status: EventStatus.done,
        text: 'Assistant **paragraph**.',
      ),
      sibling: EventTile(
        key: const ValueKey('tile-static-1'),
        isExpanded: true,
        event: _event(
          id: 'static-1',
          kind: EventKind.error,
          status: EventStatus.error,
          text: 'Static **paragraph**.\n\nSecond paragraph.',
        ),
      ),
    );
    expect(
      find.byKey(const Key('assistant_message_body:answer_step-1')),
      findsOneWidget,
    );
    expect(probe.parseCalls, 1);
    expect(probe.buildCalls, 1);
    expect(probe.materializationReads, 1);
    expect(probe.directionScans, 1);
  });

  testWidgets('canonical text read owns materialization accounting, not splitter consumption', (
    tester,
  ) async {
    const data = 'Canonical paragraph.\n\nTail paragraph.';
    final directProbe = MarkdownRenderProbe();
    final directCache = MarkdownBlockCache(probe: directProbe);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: MarkdownRenderScope(
            scopeKey: _scopeKey,
            probe: directProbe,
            cache: directCache,
            child: const MarkdownBlockBody(data: data, isFinal: true),
          ),
        ),
      ),
    );
    expect(directProbe.parseCalls, greaterThan(0));
    expect(directProbe.materializationReads, 0);

    final eventProbe = MarkdownRenderProbe();
    await _pumpAssistant(
      tester,
      probe: eventProbe,
      event: _event(text: data),
    );
    expect(eventProbe.materializationReads, 1);
    expect(eventProbe.materializedSourceUnits, data.length);

    await _pumpAssistant(
      tester,
      probe: eventProbe,
      event: _event(text: data),
    );
    expect(eventProbe.materializationReads, 1);
  });
}
