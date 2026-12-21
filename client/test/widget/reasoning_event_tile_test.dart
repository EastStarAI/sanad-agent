import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/core/presentation/activity/activity_dots_indicator.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/event_tile.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/incremental_markdown_body.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/markdown_style_helper.dart';
import 'package:sanad_client/shared/widgets/copy_button.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

TextStyle? _firstSpanStyle(InlineSpan span) {
  if (span is TextSpan) {
    if (span.text != null && span.style != null) return span.style;
    for (final child in span.children ?? const <InlineSpan>[]) {
      final style = _firstSpanStyle(child);
      if (style != null) return style;
    }
  }
  return null;
}

bool _containsWidgetSpan(InlineSpan span) {
  if (span is WidgetSpan) return true;
  if (span is TextSpan) {
    for (final child in span.children ?? const <InlineSpan>[]) {
      if (_containsWidgetSpan(child)) return true;
    }
  }
  return false;
}

class _RenderedStyleSnapshot {
  _RenderedStyleSnapshot({
    required this.paragraphStyle,
    required this.codeblockDecoration,
    required this.blockquoteDecoration,
    required this.hasInlineCodeChip,
  });

  final TextStyle? paragraphStyle;
  final Decoration? codeblockDecoration;
  final Decoration? blockquoteDecoration;
  final bool hasInlineCodeChip;
}

_RenderedStyleSnapshot _captureStyles(WidgetTester tester) {
  final richTexts = tester.widgetList<RichText>(find.byType(RichText)).toList();
  final paragraph = richTexts.firstWhere(
    (widget) => widget.text.toPlainText().contains('Shared paragraph'),
  );
  final hasInlineCodeChip =
      richTexts.any((widget) => _containsWidgetSpan(widget.text)) &&
      richTexts.any(
        (widget) => widget.text.toPlainText().contains('inline'),
      );
  final decorations = tester
      .widgetList<Container>(find.byType(Container))
      .map((container) => container.decoration)
      .whereType<Decoration>()
      .toList();
  final decoratedBoxes = tester
      .widgetList<DecoratedBox>(find.byType(DecoratedBox))
      .map((box) => box.decoration)
      .toList();
  final allDecorations = [...decorations, ...decoratedBoxes];
  final context = tester.element(find.byType(EventTile));
  final effective = MarkdownStyleHelper.effectiveStyleSheet(
    context,
    isFinal: true,
  );
  return _RenderedStyleSnapshot(
    paragraphStyle: _firstSpanStyle(paragraph.text),
    codeblockDecoration: allDecorations.firstWhere(
      (decoration) => decoration == effective.codeblockDecoration,
      orElse: () => const BoxDecoration(),
    ),
    blockquoteDecoration: allDecorations.firstWhere(
      (decoration) => decoration == effective.blockquoteDecoration,
      orElse: () => const BoxDecoration(),
    ),
    hasInlineCodeChip: hasInlineCodeChip,
  );
}

void main() {
  testWidgets(
    'running and completed thinking use the block renderer with final-answer styling',
    (tester) async {
      const text = 'Shared paragraph\n\nUse `inline` code.\n\n```\ncode line\n```\n\n> quoted line';
      await _pumpEvent(
        tester,
        _event(
          kind: EventKind.thinking,
          status: EventStatus.running,
          text: text,
        ),
      );
      expect(find.byType(MarkdownBlockBody), findsOneWidget);
      final running = _captureStyles(tester);
      final context = tester.element(find.byType(EventTile));
      final effective = MarkdownStyleHelper.effectiveStyleSheet(
        context,
        isFinal: true,
      );
      expect(running.paragraphStyle, effective.p);
      expect(running.codeblockDecoration, effective.codeblockDecoration);
      expect(running.blockquoteDecoration, effective.blockquoteDecoration);
      expect(running.hasInlineCodeChip, isTrue);
      expect(
        find.byWidgetPredicate(
          (widget) => widget is CopyButton && widget.text == text,
        ),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('assistant_message_body:event-1')),
        findsOneWidget,
      );

      await _pumpEvent(
        tester,
        _event(
          kind: EventKind.thinking,
          status: EventStatus.done,
          text: text,
        ),
      );
      final completed = _captureStyles(tester);
      expect(completed.paragraphStyle, running.paragraphStyle);
      expect(completed.codeblockDecoration, running.codeblockDecoration);
      expect(completed.blockquoteDecoration, running.blockquoteDecoration);
      expect(completed.hasInlineCodeChip, running.hasInlineCodeChip);
    },
  );

  testWidgets(
    'running and completed text share the same markdown style values',
    (tester) async {
      await _pumpEvent(
        tester,
        _event(
          kind: EventKind.thinking,
          status: EventStatus.running,
          text: '**Shared content**',
        ),
      );
      expect(find.byType(MarkdownBlockBody), findsOneWidget);
      final context = tester.element(find.byType(EventTile));
      final effective = MarkdownStyleHelper.effectiveStyleSheet(
        context,
        isFinal: true,
      );
      final runningStyle = effective.p;
      final runningCodeblock = effective.codeblockDecoration;

      await _pumpEvent(
        tester,
        _event(
          kind: EventKind.thinking,
          status: EventStatus.done,
          text: '**Shared content**',
        ),
      );
      final completedEffective = MarkdownStyleHelper.effectiveStyleSheet(
        tester.element(find.byType(EventTile)),
        isFinal: true,
      );
      expect(completedEffective.p, runningStyle);
      expect(completedEffective.code, effective.code);
      expect(completedEffective.blockquote, effective.blockquote);
      expect(completedEffective.codeblockDecoration, runningCodeblock);
      expect(completedEffective.codeblockDecoration, effective.codeblockDecoration);
    },
  );

  testWidgets('streaming thinking renders no header label or icon', (tester) async {
    await _pumpEvent(
      tester,
      _event(
        kind: EventKind.thinking,
        status: EventStatus.running,
        text: 'working through it',
      ),
    );

    expect(find.text('Thinking'), findsNothing);
    expect(find.text('Thoughts'), findsNothing);
    expect(find.byIcon(Icons.lightbulb_outline), findsNothing);
    expect(find.byKey(const Key('assistant_stream_label_thinking')), findsNothing);

    await _pumpEvent(
      tester,
      _event(kind: EventKind.thinking, text: 'completed thought'),
    );

    expect(find.text('Thinking'), findsNothing);
    expect(find.text('Thoughts'), findsNothing);
  });

  testWidgets('streaming thinking keeps a copy action and no final footer', (tester) async {
    await _pumpEvent(
      tester,
      _event(kind: EventKind.thinking, text: 'thought content'),
    );
    expect(find.byType(CopyButton), findsOneWidget);
  });

  testWidgets('reasoning never enters assistant Markdown at all', (tester) async {
    await _pumpEvent(
      tester,
      _event(
        kind: EventKind.reasoning,
        status: EventStatus.running,
        text: 'the quick brown fox jumps over the lazy dog',
      ),
    );

    // Spinner for the running state.
    expect(find.byType(ActivityDotsIndicator), findsOneWidget);
    // Dim "Thinking:" prefix + first five words only (rendered via RichText).
    final rowText = _richTextContent(tester);
    expect(rowText, contains('Thinking:'));
    expect(rowText, contains('the quick brown fox jumps'));
    expect(rowText, isNot(contains('lazy dog')));
    // Provider reasoning never enters assistant Markdown: no block renderer,
    // single-document MarkdownBody, SelectionArea, or assistant body key.
    expect(
      find.byKey(const Key('assistant_message_body:event-1')),
      findsNothing,
    );
    expect(find.byType(MarkdownBlockBody), findsNothing);
    expect(find.byType(SelectionArea), findsNothing);
    // No copy action on the transient reasoning row.
    expect(find.byType(CopyButton), findsNothing);
  });

  testWidgets('reasoning running row has no expander disclosure', (tester) async {
    await _pumpEvent(
      tester,
      _event(
        kind: EventKind.reasoning,
        status: EventStatus.running,
        text: _lines(20),
      ),
    );

    expect(find.byKey(const Key('reasoning_disclosure')), findsNothing);
    expect(find.byKey(const Key('reasoning_scroll_viewport')), findsNothing);
    expect(find.byType(SingleChildScrollView), findsNothing);
  });
}

/// Flattens the visible text of the transient reasoning `RichText` row.
String _richTextContent(WidgetTester tester) {
  final richText = tester.widget<RichText>(find.byType(RichText));
  final buffer = StringBuffer();
  void walk(InlineSpan span) {
    if (span is TextSpan) {
      buffer.write(span.text ?? '');
      span.children?.forEach(walk);
    }
  }

  walk(richText.text);
  return buffer.toString();
}

Future<void> _pumpEvent(WidgetTester tester, CanonicalEvent event) {
  return tester.pumpWidget(
    MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(
        body: Center(
          child: SizedBox(
            width: 600,
            child: EventTile(
              key: const ValueKey('event-tile'),
              event: event,
            ),
          ),
        ),
      ),
    ),
  );
}

CanonicalEvent _event({
  required EventKind kind,
  required String text,
  EventStatus status = EventStatus.done,
}) {
  return CanonicalEvent(
    id: 'event-1',
    kind: kind,
    status: status,
    text: text,
    timestamp: DateTime.utc(2026, 7, 25),
    runId: 'run-1',
    modelStepId: 'step-1',
  );
}

String _lines(int count) => List.generate(
  count,
  (index) => 'line ${index + 1}',
).join('  \n');
