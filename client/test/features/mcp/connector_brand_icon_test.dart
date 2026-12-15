import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/mcp/presentation/widgets/connector_brand_icon.dart';

/// Task 546 polish — connector icons resolve from the real catalog vocabulary.
void main() {
  test('every shipped catalog entry resolves to an intended icon', () {
    final catalogDir = _findCatalogDirectory();
    final catalogIds = <String>{};
    final missing = <String>[];

    final files = catalogDir.listSync().whereType<File>().where((file) => file.path.endsWith('.json')).toList();

    expect(files, isNotEmpty, reason: 'The shipped catalog must have entries.');

    for (final file in files) {
      final document = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
      final id = document['id']?.toString();
      expect(id, isNotNull, reason: '${file.path} must declare an id.');
      catalogIds.add(id!);
      final declaredIcon = document['icon']?.toString();
      if (connectorIconData(id, declaredIcon: declaredIcon) == null) {
        missing.add(id);
      }
    }

    expect(
      missing,
      isEmpty,
      reason:
          'Every ported catalog id needs an intended icon mapping; missing: '
          '${missing.join(', ')}',
    );
    expect(
      bundledConnectorIcons.keys.toSet().difference(catalogIds),
      isEmpty,
      reason: 'Bundled icon keys must be real catalog ids, not stale aliases.',
    );
  });

  test('Google Drive resolves through its real catalog id', () {
    expect(bundledConnectorIcons['googledrive'], Icons.folder_outlined);
    expect(bundledConnectorIcons.containsKey('google-drive'), isFalse);
    expect(connectorIconData('googledrive'), isNotNull);
  });

  testWidgets('renders the bundled mark instead of the letter for googledrive', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: ConnectorBrandIcon(
            connectorId: 'googledrive',
            name: 'Google Drive',
          ),
        ),
      ),
    );

    expect(find.byIcon(Icons.folder_outlined), findsOneWidget);
    expect(find.text('G'), findsNothing);
  });

  testWidgets('an unknown custom server keeps the first-letter fallback', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: ConnectorBrandIcon(
            connectorId: 'my-own-server',
            name: 'My own server',
          ),
        ),
      ),
    );

    expect(find.text('M'), findsOneWidget);
    expect(find.byType(Icon), findsNothing);
  });

  testWidgets('a declared allowlisted icon resolves without a bundled mark', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: ConnectorBrandIcon(
            connectorId: 'brand-new',
            name: 'Brand New',
            declaredIcon: 'tasks',
          ),
        ),
      ),
    );

    expect(find.byIcon(Icons.checklist_rtl), findsOneWidget);
    expect(find.text('B'), findsNothing);
  });
}

Directory _findCatalogDirectory() {
  var directory = Directory.current;
  for (var depth = 0; depth < 5; depth++) {
    final candidate = Directory('${directory.path}/agent/connector_catalog');
    if (candidate.existsSync()) return candidate;
    final parent = directory.parent;
    if (parent.path == directory.path) break;
    directory = parent;
  }
  fail(
    'Could not find agent/connector_catalog from ${Directory.current.path}. '
    'Run this test from the Client package or repository root.',
  );
}
