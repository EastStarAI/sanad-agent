import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/mcp/presentation/widgets/connector_brand_icon.dart';

/// Task 546 polish - connector marks are real bundled brand assets.
void main() {
  test('every catalog id has a colored mark or a recorded fallback', () {
    final catalogIds = _catalogIds();
    final bundled = {...bundledConnectorLogoIds, ...bundledConnectorRasterLogoIds};

    expect(
      bundled.intersection(connectorLogoFallbackIds),
      isEmpty,
      reason: 'An id cannot both ship a mark and be recorded as a gap.',
    );
    expect(
      bundled.union(connectorLogoFallbackIds),
      catalogIds,
      reason:
          'A catalog id without a bundled mark must be listed in '
          'connectorLogoFallbackIds, and no stale id may stay listed.',
    );
    expect(
      connectorLogoFallbackIds,
      isEmpty,
      reason: 'Every catalog brand now ships a colored mark.',
    );
  });

  test('every bundled logo id has a safe offline asset file', () {
    final assets = _logoDirectory();
    final expectedFiles = {
      ...bundledConnectorLogoIds.map((id) => '$id.svg'),
      ...bundledConnectorRasterLogoIds.map((id) => '$id.png'),
    };
    expect(
      assets.listSync().whereType<File>().map((file) => file.uri.pathSegments.last).toSet(),
      expectedFiles,
      reason: 'The shipped files and the declared logo ids must be one set.',
    );

    for (final id in bundledConnectorLogoIds) {
      final svg = File('${assets.path}/$id.svg').readAsStringSync();
      expect(svg.trimLeft().startsWith('<svg'), isTrue, reason: '$id is not an SVG.');
      expect(svg, isNot(contains('<script')), reason: '$id carries script.');
      expect(svg, isNot(contains('<image')), reason: '$id embeds an image.');
      expect(svg, isNot(contains('href=')), reason: '$id links out.');
      expect(svg, isNot(contains('url(')), reason: '$id references a URL.');
      expect(
        svg,
        contains(RegExp(r'fill="#[0-9A-Fa-f]{3,8}"')),
        reason: '$id must keep its original brand color.',
      );
    }

    for (final id in bundledConnectorRasterLogoIds) {
      final bytes = File('${assets.path}/$id.png').readAsBytesSync();
      expect(
        bytes.take(8),
        [137, 80, 78, 71, 13, 10, 26, 10],
        reason: '$id is not a PNG.',
      );
      final width = bytes[16] << 24 | bytes[17] << 16 | bytes[18] << 8 | bytes[19];
      final height = bytes[20] << 24 | bytes[21] << 16 | bytes[22] << 8 | bytes[23];
      expect(width, greaterThanOrEqualTo(32), reason: '$id is too small.');
      expect(height, greaterThanOrEqualTo(32), reason: '$id is too small.');
    }
  });

  test('every catalog entry still resolves an intended monochrome fallback', () {
    final missing = <String>[];
    for (final entry in _catalogEntries()) {
      final id = entry['id'].toString();
      if (connectorIconData(id, declaredIcon: entry['icon']?.toString()) == null) {
        missing.add(id);
      }
    }
    expect(missing, isEmpty, reason: 'Missing fallback for: ${missing.join(', ')}');
    expect(
      bundledConnectorIcons.keys.toSet().difference(_catalogIds()),
      isEmpty,
      reason: 'Bundled icon keys must be real catalog ids, not stale aliases.',
    );
  });

  test('Google Drive resolves through its real catalog id', () {
    final logo = connectorLogoAsset('googledrive');
    expect(logo?.path, 'assets/connector_icons/googledrive.svg');
    expect(logo?.isVector, isTrue);
    expect(bundledConnectorIcons['googledrive'], Icons.folder_outlined);
    expect(connectorLogoAsset('google-drive'), isNull);
  });

  test('a raster brand mark resolves as a PNG', () {
    final logo = connectorLogoAsset('canva');
    expect(logo?.path, 'assets/connector_icons/canva.png');
    expect(logo?.isVector, isFalse);
  });

  testWidgets('renders the bundled colored mark for googledrive', (tester) async {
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

    expect(find.byType(SvgPicture), findsOneWidget);
    expect(find.byIcon(Icons.folder_outlined), findsNothing);
    expect(find.text('G'), findsNothing);
  });

  testWidgets('a raster brand mark renders its bundled PNG', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: ConnectorBrandIcon(connectorId: 'canva', name: 'Canva'),
        ),
      ),
    );

    expect(find.byType(Image), findsOneWidget);
    expect(find.byType(SvgPicture), findsNothing);
    expect(find.byIcon(Icons.palette_outlined), findsNothing);
    expect(find.text('C'), findsNothing);
  });

  testWidgets('an unknown id with a declared icon keeps the Material fallback', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: ConnectorBrandIcon(
            connectorId: 'no-such-brand',
            name: 'No Such Brand',
            declaredIcon: 'calendar',
          ),
        ),
      ),
    );

    expect(find.byType(Image), findsNothing);
    expect(find.byType(SvgPicture), findsNothing);
    expect(find.byIcon(Icons.calendar_month_outlined), findsOneWidget);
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
    expect(find.byType(SvgPicture), findsNothing);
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

Directory _repoRoot() {
  var directory = Directory.current;
  for (var depth = 0; depth < 5; depth++) {
    if (Directory('${directory.path}/agent/connector_catalog').existsSync()) {
      return directory;
    }
    final parent = directory.parent;
    if (parent.path == directory.path) break;
    directory = parent;
  }
  fail(
    'Could not find agent/connector_catalog from ${Directory.current.path}. '
    'Run this test from the Client package or repository root.',
  );
}

Directory _logoDirectory() =>
    Directory('${_repoRoot().path}/client/assets/connector_icons');

List<Map<String, dynamic>> _catalogEntries() {
  final catalogDir = Directory('${_repoRoot().path}/agent/connector_catalog');
  final files = catalogDir
      .listSync()
      .whereType<File>()
      .where((file) => file.path.endsWith('.json'))
      .toList();
  expect(files, isNotEmpty, reason: 'The shipped catalog must have entries.');
  return [
    for (final file in files)
      jsonDecode(file.readAsStringSync()) as Map<String, dynamic>,
  ];
}

Set<String> _catalogIds() {
  final ids = <String>{
    for (final entry in _catalogEntries()) entry['id'].toString(),
  };
  return ids;
}
