import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/tools/file_tool_tile.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

void main() {
  testWidgets('read, write and edit rows each open their path once', (tester) async {
    final opened = <String>[];
    await _pumpTile(tester, _event('file_read', path: 'lib/a.dart', output: {'type': 'text', 'file': {'content': 'x'}}), opened);
    await tester.tap(find.byKey(const Key('file_tool_open_btn')));
    expect(opened, ['lib/a.dart']);

    await _pumpTile(tester, _event('file_write', path: 'lib/b.dart', output: {'type': 'create', 'contentLength': 1}), opened);
    await tester.tap(find.byKey(const Key('file_tool_open_btn')));
    expect(opened, ['lib/a.dart', 'lib/b.dart']);

    await _pumpTile(tester, _event('file_edit', path: 'lib/c.dart', output: {'patch': '- a\n+ b'}), opened);
    await tester.tap(find.byKey(const Key('file_tool_open_btn')));
    expect(opened, ['lib/a.dart', 'lib/b.dart', 'lib/c.dart']);
  });

  testWidgets('a row without a path shows no open action', (tester) async {
    final opened = <String>[];
    await _pumpTile(tester, _event('file_read', path: '', output: {'type': 'text', 'file': {'content': 'x'}}), opened);
    expect(find.byKey(const Key('file_tool_open_btn')), findsNothing);
  });

  testWidgets('without a panel callback the row keeps its old behavior', (tester) async {
    await _pumpTile(
      tester,
      _event('file_read', path: 'lib/a.dart', output: {'type': 'text', 'file': {'content': 'x'}}),
      null,
    );
    expect(find.byKey(const Key('file_tool_open_btn')), findsNothing);
    expect(find.byKey(const Key('file_read_content_viewport')), findsOneWidget);
  });
}

Future<void> _pumpTile(WidgetTester tester, CanonicalEvent event, List<String>? opened) async {
  await tester.pumpWidget(
    MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(
        body: SizedBox(
          width: 700,
          child: FileToolTile(event: event, onOpenFile: opened?.add),
        ),
      ),
    ),
  );
  await tester.pump();
}

CanonicalEvent _event(String name, {required String path, required Object output}) {
  return CanonicalEvent(
    id: '$name-$path',
    kind: EventKind.toolCall,
    timestamp: DateTime.utc(2026, 12, 15),
    tool: {
      'name': name,
      'input': {'path': path},
      'output': jsonEncode(output),
    },
  );
}
