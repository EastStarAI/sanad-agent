import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/tools/file_tool_tile.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:sanad_client/shared/widgets/code_content_view.dart';
import 'package:sanad_client/shared/widgets/markdown_view_switch.dart';

void main() {
  testWidgets('Markdown file reads default to rendered MD and switch to Raw', (
    tester,
  ) async {
    await _pumpTile(
      tester,
      _event(
        path: 'docs/guide.md',
        content: '# Guide\n\nUse the **safe** workflow.',
      ),
    );

    expect(find.byType(MarkdownViewSwitch), findsOneWidget);
    expect(tester.getSize(find.byType(MarkdownViewSwitch)), const Size(52, 24));
    expect(tester.widget<MarkdownViewSwitch>(find.byType(MarkdownViewSwitch)).showMarkdown, isTrue);
    expect(find.byKey(const Key('file_read_markdown_body')), findsOneWidget);
    expect(find.byKey(const Key('file_read_raw_body')), findsNothing);
    expect(find.text('Guide'), findsOneWidget);
    expect(
      tester.getSize(find.byKey(const Key('file_read_content_viewport'))).height,
      350,
    );

    await tester.tap(find.byKey(const Key('view_mode_code_btn')));
    await tester.pump();

    expect(find.byKey(const Key('file_read_markdown_body')), findsNothing);
    expect(find.byKey(const Key('file_read_raw_body')), findsOneWidget);
    expect(tester.widget<MarkdownViewSwitch>(find.byType(MarkdownViewSwitch)).showMarkdown, isFalse);
    expect(
      tester.getSize(find.byKey(const Key('file_read_content_viewport'))).height,
      350,
    );

    await tester.tap(find.byKey(const Key('view_mode_rendered_btn')));
    await tester.pump();

    expect(find.byKey(const Key('file_read_markdown_body')), findsOneWidget);
    expect(find.byKey(const Key('file_read_raw_body')), findsNothing);
  });

  testWidgets('non-Markdown file reads keep the raw presentation', (
    tester,
  ) async {
    await _pumpTile(
      tester,
      _event(path: 'lib/example.dart', content: 'void main() {}\n// end'),
    );

    expect(find.byType(MarkdownViewSwitch), findsNothing);
    expect(find.byKey(const Key('file_read_markdown_body')), findsNothing);
    expect(find.byKey(const Key('file_read_raw_body')), findsOneWidget);
    expect(find.byType(CodeContentView), findsOneWidget);
    expect(find.text('1\n2'), findsOneWidget);
    expect(
      find.descendant(of: find.byType(CodeContentView), matching: find.byType(SelectableText)),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byType(CodeContentView),
        matching: find.byWidgetPredicate(
          (w) => w is SingleChildScrollView && w.scrollDirection == Axis.horizontal,
        ),
      ),
      findsOneWidget,
    );
  });
}

Future<void> _pumpTile(WidgetTester tester, CanonicalEvent event) async {
  await tester.pumpWidget(
    MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(
        body: SizedBox(
          width: 700,
          child: FileToolTile(event: event),
        ),
      ),
    ),
  );
  await tester.pump();
}

CanonicalEvent _event({required String path, required String content}) {
  return CanonicalEvent(
    id: 'file-read-$path',
    kind: EventKind.toolCall,
    timestamp: DateTime.utc(2026, 8, 11),
    tool: {
      'name': 'file_read',
      'input': {'path': path},
      'output': jsonEncode({
        'type': 'text',
        'file': {'content': content},
      }),
    },
  );
}
