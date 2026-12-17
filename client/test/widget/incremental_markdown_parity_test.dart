import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
// ignore: depend_on_referenced_packages
import 'package:markdown/markdown.dart' as md;
import 'package:sanad_client/driver/ui_inspection_text.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/domain/models/stream_text_accumulator.dart';
import 'package:sanad_client/features/conversations/presentation/utils/markdown_block_splitter.dart';
import 'package:sanad_client/features/conversations/presentation/utils/text_utils.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/app_markdown_renderer.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/event_tile.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/incremental_markdown_body.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/markdown_block_cache.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/markdown_render_probe.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/markdown_render_scope.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:sanad_client/shared/widgets/copy_button.dart';

class _NonlinearTextScaler extends TextScaler {
  const _NonlinearTextScaler(this.factor);

  final double factor;

  @override
  double scale(double fontSize) => fontSize * factor + (fontSize >= 20 ? 2 : 0);

  @override
  // ignore: deprecated_member_use
  double get textScaleFactor => factor;

  @override
  bool operator ==(Object other) => other is _NonlinearTextScaler && other.factor == factor;

  @override
  int get hashCode => factor.hashCode;
}

class _StrongProbeBuilder extends MarkdownElementBuilder {
  @override
  Widget? visitElementAfter(md.Element element, TextStyle? preferredStyle) {
    return const Text('BUILT_STRONG');
  }
}

class _ThemeColorBuilder extends MarkdownElementBuilder {
  @override
  Widget? visitElementAfterWithContext(
    BuildContext context,
    md.Element element,
    TextStyle? preferredStyle,
    TextStyle? parentStyle,
  ) {
    final color = Theme.of(context).colorScheme.tertiaryContainer;
    return Text('THEME_${color.toARGB32()}');
  }
}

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

String _normalized(String value) => value.replaceAll(RegExp(r'\s+'), ' ').trim();

Future<void> _pumpAssistantEvent(
  WidgetTester tester, {
  required MarkdownRenderProbe probe,
  required CanonicalEvent event,
  MarkdownBlockCache? cache,
  bool canFork = false,
  Future<void> Function()? onFork,
}) {
  return tester.pumpWidget(
    MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(
        body: SizedBox(
          width: 500,
          child: MarkdownRenderScope(
            scopeKey: 'device-1|session-1|0|user-1',
            probe: probe,
            cache: cache,
            child: EventTile(
              key: ValueKey('tile-${event.id}'),
              event: event,
              canFork: canFork,
              onFork: onFork,
            ),
          ),
        ),
      ),
    ),
  );
}

Widget _blockHost({
  required Widget child,
  required MarkdownRenderProbe probe,
  MarkdownBlockCache? cache,
  ThemeData? theme,
  TextScaler? textScaler,
  double? width = 500,
  Locale locale = const Locale('en'),
  TextDirection ambient = TextDirection.ltr,
}) {
  return MaterialApp(
    themeAnimationDuration: Duration.zero,
    theme: theme,
    locale: locale,
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    home: MediaQuery(
      data: MediaQueryData(textScaler: textScaler ?? TextScaler.noScaling),
      child: Directionality(
        textDirection: ambient,
        child: MarkdownRenderScope(
          scopeKey: 'parity-scope',
          probe: probe,
          cache: cache,
          child: Scaffold(
            body: width == null ? child : SizedBox(width: width, child: child),
          ),
        ),
      ),
    ),
  );
}

Finder _richTextWithPlainText(String plainText) => find.byWidgetPredicate(
  (widget) => widget is RichText && widget.text.toPlainText() == plainText,
);

bool _containsWidgetSpan(InlineSpan span) {
  if (span is WidgetSpan) return true;
  if (span is TextSpan) {
    for (final child in span.children ?? const <InlineSpan>[]) {
      if (_containsWidgetSpan(child)) return true;
    }
  }
  return false;
}

bool _hasWidgetSpan(RichText richText) => _containsWidgetSpan(richText.text);

RichText _richTextWithChip(WidgetTester tester, String text) {
  return tester.widgetList<RichText>(find.byType(RichText)).firstWhere(
    (widget) => _hasWidgetSpan(widget) && widget.text.toPlainText().contains(text),
  );
}

typedef _SelectionSnapshot = ({String? plainText, String? clipboard});

Future<void> _copySelectedContent(
  WidgetTester tester,
  SelectionAreaState state,
) async {
  final items = state.selectableRegion.contextMenuButtonItems;
  final copy = items.firstWhere(
    (item) => item.type == ContextMenuButtonType.copy,
  );
  expect(copy.onPressed, isNotNull);
  copy.onPressed!();
  await tester.pump();
  await tester.pump();
}

Future<_SelectionSnapshot> _selectAllAndCopyBody(
  WidgetTester tester, {
  required Widget renderer,
  required TextDirection direction,
}) async {
  String? selected;
  String? clipboard;
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(SystemChannels.platform, (call) async {
    if (call.method == 'Clipboard.setData') {
      clipboard =
          (call.arguments as Map<Object?, Object?>)['text'] as String?;
    }
    return null;
  });
  addTearDown(
    () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null),
  );
  await tester.pumpWidget(
    MaterialApp(
      themeAnimationDuration: Duration.zero,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(
        body: SizedBox(
          width: 420,
          child: SelectionArea(
            key: UniqueKey(),
            onSelectionChanged: (content) {
              selected = content?.plainText;
            },
            child: Directionality(
              textDirection: direction,
              child: renderer,
            ),
          ),
        ),
      ),
    ),
  );
  final state = tester.state<SelectionAreaState>(find.byType(SelectionArea));
  state.selectableRegion.selectAll();
  await tester.pump();
  final selectedText = selected;
  await _copySelectedContent(tester, state);
  return (plainText: selectedText, clipboard: clipboard);
}

Future<String?> _selectAllAndCopyExisting(
  WidgetTester tester, {
  required Finder selectionArea,
}) async {
  String? clipboard;
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(SystemChannels.platform, (call) async {
    if (call.method == 'Clipboard.setData') {
      clipboard =
          (call.arguments as Map<Object?, Object?>)['text'] as String?;
    }
    return null;
  });
  addTearDown(
    () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null),
  );
  final state = tester.state<SelectionAreaState>(selectionArea);
  state.selectableRegion.selectAll();
  await tester.pump();
  await _copySelectedContent(tester, state);
  return clipboard;
}

List<String> _semanticsLabelsInTraversalOrder(WidgetTester tester) {
  final root =
      tester.binding.renderViews.first.owner!.semanticsOwner!.rootSemanticsNode!;
  final labels = <String>[];
  void visit(SemanticsNode node) {
    if (node.label.isNotEmpty) labels.add(node.label);
    for (final child in node.debugListChildrenInOrder(
      DebugSemanticsDumpOrder.traversalOrder,
    )) {
      visit(child);
    }
  }

  visit(root);
  return labels;
}

Color? _inlineChipFill(RichText richText) {
  Color? fill;
  void visit(InlineSpan span) {
    if (fill != null) return;
    if (span is WidgetSpan) {
      final child = span.child;
      if (child is Padding && child.child is Container) {
        final decoration = (child.child as Container).decoration;
        if (decoration is BoxDecoration) fill = decoration.color;
      }
      return;
    }
    if (span is TextSpan) {
      for (final child in span.children ?? const <InlineSpan>[]) {
        visit(child);
      }
    }
  }

  visit(richText.text);
  return fill;
}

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

Future<Size> _measureIncremental(
  WidgetTester tester,
  String data, {
  required MarkdownRenderProbe probe,
}) async {
  await tester.pumpWidget(
    _blockHost(
      probe: probe,
      width: null,
      child: SizedBox(
        key: const ValueKey('incremental'),
        width: 400,
        child: MarkdownBlockBody(data: data, isFinal: true),
      ),
    ),
  );
  return tester.getSize(find.byKey(const ValueKey('incremental')));
}

Future<Size> _measureBaseline(WidgetTester tester, String data) async {
  await tester.pumpWidget(
    MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(
        body: SizedBox(
          key: const ValueKey('baseline'),
          width: 400,
          child: AppMarkdownRenderer(data: data, isFinal: true),
        ),
      ),
    ),
  );
  return tester.getSize(find.byKey(const ValueKey('baseline')));
}

void main() {
  testWidgets('render signature invalidates children without AST reparses', (
    tester,
  ) async {
    final probe = MarkdownRenderProbe();
    final cache = MarkdownBlockCache(probe: probe);
    const data = 'Paragraph text.\n\n**Bold**\n\n```\ncode\n```\n';

    Future<void> pump({
      ThemeData? theme,
      TextScaler? scaler,
      double width = 500,
      Locale locale = const Locale('en'),
      TextDirection ambient = TextDirection.ltr,
      Map<String, MarkdownElementBuilder>? builders,
      MarkdownParserConfig? config,
      MarkdownBlockCache? overrideCache,
    }) {
      return tester.pumpWidget(
        _blockHost(
          probe: probe,
          cache: overrideCache ?? cache,
          theme: theme,
          textScaler: scaler,
          width: width,
          locale: locale,
          ambient: ambient,
          child: MarkdownBlockBody(
            key: const ValueKey('parity-body'),
            data: data,
            isFinal: true,
            builders: builders,
            config: config ?? defaultMarkdownParserConfig,
          ),
        ),
      );
    }

    await pump();
    expect(probe.parseCalls, 3);
    final paragraph = tester.widget<RichText>(
      _richTextWithPlainText('Paragraph text.'),
    );
    final paragraphStyle = _firstSpanStyle(paragraph.text);

    // Identical inputs keep the same child instance.
    await pump();
    expect(probe.parseCalls, 3);
    expect(
      identical(
        tester.widget<RichText>(_richTextWithPlainText('Paragraph text.')),
        paragraph,
      ),
      isTrue,
    );

    // Theme change rebuilds children from cached AST.
    await pump(theme: ThemeData.dark());
    expect(probe.parseCalls, 3);
    final darkParagraph = tester.widget<RichText>(
      _richTextWithPlainText('Paragraph text.'),
    );
    expect(identical(darkParagraph, paragraph), isFalse);
    expect(
      _firstSpanStyle(darkParagraph.text)?.color,
      isNot(paragraphStyle?.color),
    );

    // Nonlinear TextScaler change rebuilds without reparsing.
    await pump(
      theme: ThemeData.dark(),
      scaler: const _NonlinearTextScaler(1.35),
    );
    expect(probe.parseCalls, 3);
    final scaledParagraph = tester.widget<RichText>(
      _richTextWithPlainText('Paragraph text.'),
    );
    expect(identical(scaledParagraph, darkParagraph), isFalse);

    // Width change rebuilds without reparsing.
    await pump(
      theme: ThemeData.dark(),
      scaler: const _NonlinearTextScaler(1.35),
      width: 280,
    );
    expect(probe.parseCalls, 3);
    expect(
      identical(
        tester.widget<RichText>(_richTextWithPlainText('Paragraph text.')),
        scaledParagraph,
      ),
      isFalse,
    );

    // Locale change rebuilds without reparsing.
    await pump(
      theme: ThemeData.dark(),
      scaler: const _NonlinearTextScaler(1.35),
      width: 280,
      locale: const Locale('ar'),
    );
    expect(probe.parseCalls, 3);
    final localeParagraph = tester.widget<RichText>(
      _richTextWithPlainText('Paragraph text.'),
    );
    expect(identical(localeParagraph, scaledParagraph), isFalse);

    // Ambient Directionality change rebuilds without reparsing.
    await pump(
      theme: ThemeData.dark(),
      scaler: const _NonlinearTextScaler(1.35),
      width: 280,
      locale: const Locale('ar'),
      ambient: TextDirection.rtl,
    );
    expect(probe.parseCalls, 3);
    expect(
      identical(
        tester.widget<RichText>(_richTextWithPlainText('Paragraph text.')),
        localeParagraph,
      ),
      isFalse,
    );

    // Builders configuration change rebuilds without reparsing.
    await pump(
      theme: ThemeData.dark(),
      scaler: const _NonlinearTextScaler(1.35),
      width: 280,
      locale: const Locale('ar'),
      ambient: TextDirection.rtl,
      builders: {'strong': _StrongProbeBuilder()},
    );
    expect(probe.parseCalls, 3);
    expect(find.text('BUILT_STRONG'), findsOneWidget);

    // Parser config change reparses the unchanged source once per block.
    await pump(
      theme: ThemeData.dark(),
      scaler: const _NonlinearTextScaler(1.35),
      width: 280,
      locale: const Locale('ar'),
      ambient: TextDirection.rtl,
      builders: {'strong': _StrongProbeBuilder()},
      config: const MarkdownParserConfig(softLineBreak: true),
    );
    expect(probe.parseCalls, 6);
  });

  testWidgets('inline code chip color-only theme change rebuilds without reparse', (
    tester,
  ) async {
    final probe = MarkdownRenderProbe();
    final cache = MarkdownBlockCache(probe: probe);
    const data = 'Use `chip` here.';
    final baseScheme = ColorScheme.fromSeed(
      seedColor: Colors.blue,
      brightness: Brightness.light,
    );
    final firstTheme = ThemeData(colorScheme: baseScheme);
    final secondTheme = firstTheme.copyWith(
      colorScheme: baseScheme.copyWith(
        surfaceContainer: const Color(0xFF102030),
      ),
    );

    Future<void> pump(ThemeData theme) {
      return tester.pumpWidget(
        _blockHost(
          probe: probe,
          cache: cache,
          theme: theme,
          child: const MarkdownBlockBody(
            key: ValueKey('parity-body'),
            data: data,
            isFinal: true,
          ),
        ),
      );
    }

    await pump(firstTheme);
    expect(probe.parseCalls, 1);
    final firstFill = _inlineChipFill(_richTextWithChip(tester, 'Use'));
    expect(firstFill, isNotNull);

    await pump(secondTheme);
    final secondFill = _inlineChipFill(_richTextWithChip(tester, 'Use'));
    expect(secondFill, isNotNull);
    expect(secondFill, isNot(firstFill));
    expect(probe.parseCalls, 1);
  });

  testWidgets('builder-consumed theme value rebuilds without AST reparses', (
    tester,
  ) async {
    final probe = MarkdownRenderProbe();
    final cache = MarkdownBlockCache(probe: probe);
    const data = '**Bold**';
    final scheme = ColorScheme.fromSeed(
      seedColor: Colors.blue,
      brightness: Brightness.light,
    );
    final firstTheme = ThemeData(colorScheme: scheme);
    final secondColor = const Color(0xFF102030);
    final secondTheme = firstTheme.copyWith(
      colorScheme: scheme.copyWith(tertiaryContainer: secondColor),
    );
    final builders = <String, MarkdownElementBuilder>{
      'strong': _ThemeColorBuilder(),
    };

    Future<void> pump(ThemeData theme) {
      return tester.pumpWidget(
        _blockHost(
          probe: probe,
          cache: cache,
          theme: theme,
          child: MarkdownBlockBody(
            key: const ValueKey('parity-body'),
            data: data,
            isFinal: true,
            builders: builders,
          ),
        ),
      );
    }

    await pump(firstTheme);
    expect(probe.parseCalls, 1);
    expect(
      find.text('THEME_${scheme.tertiaryContainer.toARGB32()}'),
      findsOneWidget,
    );

    await pump(secondTheme);
    expect(
      find.text('THEME_${secondColor.toARGB32()}'),
      findsOneWidget,
    );
    expect(probe.parseCalls, 1);
  });

  testWidgets('late RTL tail flips earlier English inline-code rendering', (
    tester,
  ) async {
    final probe = MarkdownRenderProbe();
    final cache = MarkdownBlockCache(probe: probe);
    final accumulator = StreamTextAccumulator();
    accumulator.append('Use `code` here.\n\n');

    await _pumpAssistantEvent(
      tester,
      probe: probe,
      cache: cache,
      event: _event(view: accumulator.view),
    );
    final beforeFinder = find.byWidgetPredicate(
      (widget) =>
          widget is RichText &&
          widget.text.toPlainText().contains('Use') &&
          widget.text.toPlainText().contains('here.'),
    );
    expect(beforeFinder, findsOneWidget);
    final before = tester.widget<RichText>(beforeFinder);
    expect(_hasWidgetSpan(before), isTrue);
    final parsesBefore = probe.parseCalls;
    final completedBuildsBefore = probe.completedBlockBuilds;

    accumulator.append('مرحبا');
    final fullText = accumulator.materialize();
    await _pumpAssistantEvent(
      tester,
      probe: probe,
      cache: cache,
      event: _event(view: accumulator.view),
    );

    final after = tester.widget<RichText>(beforeFinder);
    expect(identical(after, before), isFalse);
    expect(_hasWidgetSpan(after), isFalse);
    expect(
      probe.parseCalls - parsesBefore,
      1,
      reason: 'only the new Arabic tail parses; the early block AST stays cached',
    );
    expect(probe.completedBlockBuilds - completedBuildsBefore, 1);
    final directionality = tester.widget<Directionality>(
      find
          .descendant(
            of: find.byType(SelectionArea),
            matching: find.byType(Directionality),
          )
          .first,
    );
    expect(directionality.textDirection, TextUtils.getTextDirection(fullText));

    // Reverse order: Arabic block stays bidi-safe while an English tail grows.
    final reverseProbe = MarkdownRenderProbe();
    final reverseCache = MarkdownBlockCache(probe: reverseProbe);
    final reverse = StreamTextAccumulator();
    reverse.append('مرحبا `كود`\n\n');
    await _pumpAssistantEvent(
      tester,
      probe: reverseProbe,
      cache: reverseCache,
      event: _event(view: reverse.view),
    );
    final reverseBefore = tester.widget<RichText>(
      find.byWidgetPredicate(
        (widget) => widget is RichText && widget.text.toPlainText().contains('مرحبا'),
      ),
    );
    expect(_hasWidgetSpan(reverseBefore), isFalse);
    final reverseParses = reverseProbe.parseCalls;
    reverse.append(' English tail');
    await _pumpAssistantEvent(
      tester,
      probe: reverseProbe,
      cache: reverseCache,
      event: _event(view: reverse.view),
    );
    final reverseAfter = tester.widget<RichText>(
      find.byWidgetPredicate(
        (widget) => widget is RichText && widget.text.toPlainText().contains('مرحبا'),
      ),
    );
    expect(identical(reverseAfter, reverseBefore), isTrue);
    expect(reverseProbe.parseCalls - reverseParses, 1);
    expect(_hasWidgetSpan(reverseAfter), isFalse);
  });

  testWidgets('geometry and spacing oracle vs single MarkdownBody', (
    tester,
  ) async {
    final probe = MarkdownRenderProbe();
    const fixtures = <String>[
      'Paragraph one.\n\n# Heading\n\n```\ncode line\n```\n\nParagraph two.',
      'Single paragraph only.',
      '\n\n',
      '   \n',
      'First paragraph.\n\nSecond paragraph.',
    ];
    for (final fixture in fixtures) {
      final incremental = await _measureIncremental(tester, fixture, probe: probe);
      final baseline = await _measureBaseline(tester, fixture);
      expect(
        incremental.height,
        closeTo(baseline.height, 0.5),
        reason: 'height for "$fixture"',
      );
      expect(incremental.width, closeTo(baseline.width, 0.5));
    }
    expect(probe.parseCalls, greaterThan(0));
  });

  testWidgets('link callback latest, recognizers disposed, driver text parity', (
    tester,
  ) async {
    const data = 'Link [docs](https://example.com).\n\nTail [more](https://tail.example).';
    final calls = <String>[];
    final probe = MarkdownRenderProbe();
    final cache = MarkdownBlockCache(probe: probe);
    final key = GlobalKey();

    Future<void> pumpCallback(String label) {
      return tester.pumpWidget(
        _blockHost(
          probe: probe,
          cache: cache,
          child: SelectionArea(
            child: Directionality(
              textDirection: TextUtils.getTextDirection(data),
              child: SizedBox(
                width: 500,
                child: MarkdownBlockBody(
                  key: key,
                  data: data,
                  isFinal: true,
                  onTapLink: (text, href, title) => calls.add('$label:$href'),
                ),
              ),
            ),
          ),
        ),
      );
    }

    await pumpCallback('A');
    final parses = probe.parseCalls;
    await tester.tapOnText(find.textRange.ofSubstring('docs'));
    await tester.pump();
    expect(calls, ['A:https://example.com']);

    await pumpCallback('B');
    expect(probe.parseCalls, parses);
    await tester.tapOnText(find.textRange.ofSubstring('docs'));
    await tester.pump();
    expect(calls.last, 'B:https://example.com');

    await tester.tapOnText(find.textRange.ofSubstring('more'));
    await tester.pump();
    expect(calls.last, 'B:https://tail.example');

    // Driver/accessibility text parity against single-document path.
    final incrementalElement = tester.element(find.byType(MarkdownBlockBody));
    final incrementalText = _normalized(
      allInspectableDescendantText(incrementalElement) ?? '',
    );
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: const Scaffold(
          body: SizedBox(
            width: 500,
            child: AppMarkdownRenderer(data: data, isFinal: true),
          ),
        ),
      ),
    );
    final baselineText = _normalized(
      allInspectableDescendantText(
            tester.element(find.byType(AppMarkdownRenderer)),
          ) ??
          '',
    );
    expect(incrementalText, baselineText);

    await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
    expect(tester.takeException(), isNull);
  });

  testWidgets('exact selection and clipboard parity across completed and tail blocks', (
    tester,
  ) async {
    final fixtures = <({String source, List<String> expected})>[
      (
        source: 'English intro with `code`.\n\nمرحبا بالعالم.',
        expected: <String>['English intro', 'code', 'مرحبا'],
      ),
      (
        source: 'مرحبا مع `كود`.\n\nEnglish tail.',
        expected: <String>['مرحبا', 'كود', 'English tail'],
      ),
    ];
    for (final fixture in fixtures) {
      final direction = TextUtils.getTextDirection(fixture.source);
      final accumulator = StreamTextAccumulator()..append(fixture.source);
      final incremental = await _selectAllAndCopyBody(
        tester,
        renderer: MarkdownBlockBody(
          data: accumulator.materialize(),
          textView: accumulator.view,
          isFinal: true,
        ),
        direction: direction,
      );
      final baseline = await _selectAllAndCopyBody(
        tester,
        renderer: AppMarkdownRenderer(data: fixture.source, isFinal: true),
        direction: direction,
      );
      expect(baseline.plainText, isNotNull, reason: fixture.source);
      expect(incremental.plainText, baseline.plainText, reason: fixture.source);
      expect(incremental.clipboard, baseline.clipboard, reason: fixture.source);
      expect(
        incremental.clipboard,
        incremental.plainText,
        reason: fixture.source,
      );
      for (final expected in fixture.expected) {
        expect(incremental.plainText, contains(expected), reason: fixture.source);
      }
    }
  });

  testWidgets('accessibility semantics labels and order match locked renderer', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    final fixtures = <String>[
      'English intro with `code`.\n\nمرحبا بالعالم.',
      'مرحبا مع `كود`.\n\nEnglish tail.',
    ];
    for (final fixture in fixtures) {
      final direction = TextUtils.getTextDirection(fixture);
      final probe = MarkdownRenderProbe();
      final cache = MarkdownBlockCache(probe: probe);
      await tester.pumpWidget(
        _blockHost(
          probe: probe,
          cache: cache,
          ambient: direction,
          child: MarkdownBlockBody(data: fixture, isFinal: true),
        ),
      );
      final incrementalLabels = _semanticsLabelsInTraversalOrder(tester);
      final incrementalDriver = _normalized(
        allInspectableDescendantText(
              tester.element(find.byType(MarkdownBlockBody)),
            ) ??
            '',
      );

      await tester.pumpWidget(
        _blockHost(
          probe: probe,
          cache: cache,
          ambient: direction,
          child: AppMarkdownRenderer(data: fixture, isFinal: true),
        ),
      );
      final baselineLabels = _semanticsLabelsInTraversalOrder(tester);
      final baselineDriver = _normalized(
        allInspectableDescendantText(
              tester.element(find.byType(AppMarkdownRenderer)),
            ) ??
            '',
      );

      expect(incrementalLabels, baselineLabels, reason: fixture);
      expect(incrementalDriver, baselineDriver, reason: fixture);
      expect(incrementalLabels, isNotEmpty, reason: fixture);
    }
    semantics.dispose();
  });

  testWidgets('oracle-only: selection clipboard parity survives settle both directions', (
    tester,
  ) async {
    final fixtures = <({String source, TextDirection direction, String expected})>[
      (
        source: 'English intro with `code`.\n\nمرحبا بالعالم.',
        direction: TextDirection.ltr,
        expected: 'مرحبا بالعالم.',
      ),
      (
        source: 'مرحبا مع `كود`.\n\nEnglish tail.',
        direction: TextDirection.rtl,
        expected: 'English tail.',
      ),
    ];
    for (final fixture in fixtures) {
      final direction = TextUtils.getTextDirection(fixture.source);
      expect(direction, fixture.direction, reason: fixture.source);
      final baseline = await _selectAllAndCopyBody(
        tester,
        renderer: AppMarkdownRenderer(data: fixture.source, isFinal: true),
        direction: direction,
      );
      expect(baseline.plainText, isNotNull, reason: fixture.source);
      expect(baseline.clipboard, baseline.plainText, reason: fixture.source);
      expect(baseline.clipboard, contains(fixture.expected));

      final probe = MarkdownRenderProbe();
      final cache = MarkdownBlockCache(probe: probe);
      final accumulator = StreamTextAccumulator()..append(fixture.source);
      await _pumpAssistantEvent(
        tester,
        probe: probe,
        cache: cache,
        event: _event(view: accumulator.view),
      );
      final thinkingSelectionArea = find.ancestor(
        of: find.byKey(const Key('assistant_message_body:thinking_step-1')),
        matching: find.byType(SelectionArea),
      );
      final thinkingClipboard = await _selectAllAndCopyExisting(
        tester,
        selectionArea: thinkingSelectionArea,
      );
      expect(thinkingClipboard, baseline.clipboard, reason: fixture.source);

      await _pumpAssistantEvent(
        tester,
        probe: probe,
        cache: cache,
        event: _event(
          id: 'answer_step-1',
          kind: EventKind.finalAnswer,
          status: EventStatus.done,
          text: fixture.source,
        ),
      );
      final settledSelectionArea = find.ancestor(
        of: find.byKey(const Key('assistant_message_body:answer_step-1')),
        matching: find.byType(SelectionArea),
      );
      final settledClipboard = await _selectAllAndCopyExisting(
        tester,
        selectionArea: settledSelectionArea,
      );
      expect(settledClipboard, baseline.clipboard, reason: fixture.source);
      expect(settledClipboard, baseline.plainText, reason: fixture.source);
    }
  });

  testWidgets('selection and clipboard oracle across blocks', (tester) async {
    const data = 'First paragraph with `code`.\n\nSecond paragraph.';

    Future<_SelectionSnapshot> selectAllWithDrag(Widget child) async {
      String? selected;
      String? clipboard;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          clipboard =
              (call.arguments as Map<Object?, Object?>)['text'] as String?;
        }
        return null;
      });
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: SizedBox(
              width: 420,
              child: SelectionArea(
                key: UniqueKey(),
                onSelectionChanged: (content) {
                  selected = content?.plainText;
                },
                child: Directionality(
                  textDirection: TextDirection.ltr,
                  child: child,
                ),
              ),
            ),
          ),
        ),
      );
      final rect = tester.getRect(find.byType(SelectionArea));
      final gesture = await tester.startGesture(
        rect.topLeft + const Offset(4, 4),
        kind: PointerDeviceKind.mouse,
      );
      await gesture.moveTo(rect.bottomRight - const Offset(4, 4));
      await gesture.up();
      await tester.pump();
      final selectedText = selected;
      final state = tester.state<SelectionAreaState>(find.byType(SelectionArea));
      await _copySelectedContent(tester, state);
      return (plainText: selectedText, clipboard: clipboard);
    }

    final probe = MarkdownRenderProbe();
    final incrementalSelection = await selectAllWithDrag(
      MarkdownBlockBody(data: data, isFinal: true),
    );
    final baselineSelection = await selectAllWithDrag(
      const AppMarkdownRenderer(data: data, isFinal: true),
    );
    expect(incrementalSelection.plainText, isNotNull);
    expect(baselineSelection.plainText, isNotNull);
    expect(incrementalSelection.plainText, baselineSelection.plainText);
    expect(incrementalSelection.clipboard, baselineSelection.clipboard);
    expect(incrementalSelection.clipboard, incrementalSelection.plainText);
    final normalizedIncremental = _normalized(incrementalSelection.plainText!);
    expect(normalizedIncremental, contains('First paragraph with'));
    expect(normalizedIncremental, contains('code'));
    expect(normalizedIncremental, contains('Second paragraph.'));
    expect(
      normalizedIncremental.indexOf('code'),
      greaterThan(normalizedIncremental.indexOf('First paragraph with')),
    );
    expect(
      normalizedIncremental.indexOf('Second paragraph.'),
      greaterThan(normalizedIncremental.indexOf('code')),
    );

    // EventTile keeps exactly one SelectionArea around all blocks.
    await _pumpAssistantEvent(
      tester,
      probe: probe,
      event: _event(text: data),
    );
    expect(find.byType(SelectionArea), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(SelectionArea),
        matching: find.byKey(const Key('assistant_message_body:thinking_step-1')),
      ),
      findsOneWidget,
    );

    // Source copy stays canonical verbatim from event.text.
    const sourceCopy = '**Bold** and `code`\n\n- list marker stays verbatim';
    final copyProbe = MarkdownRenderProbe();
    final copyEvent = _event(text: sourceCopy);
    String? clipboardText;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          clipboardText = (call.arguments as Map<Object?, Object?>)['text'] as String?;
        }
        return null;
      },
    );
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    await _pumpAssistantEvent(
      tester,
      probe: copyProbe,
      event: copyEvent,
    );
    await tester.tap(find.byType(CopyButton));
    await tester.pump();
    expect(clipboardText, sourceCopy);
    await tester.pump(const Duration(seconds: 6));
  });

  testWidgets('settle preserves final footer/copy/fork and new row semantics', (
    tester,
  ) async {
    final probe = MarkdownRenderProbe();
    final cache = MarkdownBlockCache(probe: probe);
    const text = 'Final body paragraph.';

    await _pumpAssistantEvent(
      tester,
      probe: probe,
      cache: cache,
      event: _event(text: text),
    );
    expect(find.byKey(const Key('fork_conversation_button')), findsNothing);

    var forked = 0;
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: SizedBox(
            width: 500,
            child: MarkdownRenderScope(
              scopeKey: 'device-1|session-1|0|user-1',
              probe: probe,
              cache: cache,
              child: EventTile(
                key: const ValueKey('answer_step-1'),
                event: _event(
                  id: 'answer_step-1',
                  kind: EventKind.finalAnswer,
                  status: EventStatus.done,
                  text: text,
                  metadata: const {
                    'message_id': 'msg-1',
                    'turn_id': 'turn-1',
                  },
                ),
                canFork: true,
                onFork: () async {
                  forked += 1;
                },
              ),
            ),
          ),
        ),
      ),
    );
    expect(
      find.byKey(const Key('assistant_message_body:answer_step-1')),
      findsOneWidget,
    );
    expect(find.byType(CopyButton), findsOneWidget);
    expect(find.byKey(const Key('fork_conversation_button')), findsOneWidget);
    await tester.tap(find.byKey(const Key('fork_conversation_button')));
    await tester.pump();
    expect(forked, 1);
  });
}
