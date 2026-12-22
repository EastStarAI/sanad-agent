import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:sanad_client/core/theme/app_color_contrast.dart';
import 'package:sanad_client/core/theme/app_themes.dart';
import 'package:sanad_client/features/mcp/presentation/widgets/connector_brand_icon.dart';

/// Task 546 polish - connector marks are real bundled brand assets.
void main() {
  test('every bundled mark declares the backdrop its own colors need', () {
    final assets = _logoDirectory();
    final bundled = {
      ...bundledConnectorLogoIds,
      ...bundledConnectorRasterLogoIds,
    };
    expect(
      lightBackdropConnectorLogoIds.intersection(
        darkBackdropConnectorLogoIds,
      ),
      isEmpty,
      reason: 'A mark cannot need both a light and a dark backdrop.',
    );
    expect(
      lightBackdropConnectorLogoIds
          .union(darkBackdropConnectorLogoIds)
          .difference(bundled),
      isEmpty,
      reason: 'Backdrop tables may only name bundled marks.',
    );

    final themes = [
      AppThemes.light,
      AppThemes.dark,
      AppThemes.midnight,
      AppThemes.sepia,
    ];
    bool passes(Iterable<Color> colors, Color tile) => colors.every(
      (color) =>
          AppColorContrast.ratio(color, tile) >= AppColorContrast.minimumUi,
    );

    for (final id in bundled) {
      final colors = _markColors(assets, id);
      final declared = connectorBrandBackdrop(id);
      if (colors == null) {
        expect(
          declared,
          ConnectorBrandBackdrop.theme,
          reason:
              '$id is a self-contained badge, so the tile is only its frame.',
        );
        continue;
      }

      final themeReadable = themes.every(
        (theme) => passes(colors, theme.colorScheme.surfaceContainerHighest),
      );
      if (themeReadable) {
        expect(
          declared,
          ConnectorBrandBackdrop.theme,
          reason: '$id reads on every theme surface; no fixed tile is needed.',
        );
      } else if (passes(colors, connectorLogoLightBackdrop)) {
        expect(
          declared,
          ConnectorBrandBackdrop.light,
          reason: '$id needs the light tile to stay visible.',
        );
      } else {
        expect(
          declared,
          ConnectorBrandBackdrop.dark,
          reason: '$id needs the dark tile to stay visible.',
        );
        expect(
          passes(colors, connectorLogoDarkBackdrop),
          isTrue,
          reason: '$id is not visible on any declared backdrop.',
        );
      }
    }
  });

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

/// The colors a mark paints, or null when the mark is a self-contained opaque
/// badge that carries its own background.
///
/// SVG marks contribute every declared fill color. A PNG contributes its
/// dominant opaque color, unless its opaque pixels already cover the whole
/// square (a favicon with its own background), where the tile is only a frame.
List<Color>? _markColors(Directory assets, String id) {
  if (bundledConnectorLogoIds.contains(id)) {
    final svg = File('${assets.path}/$id.svg').readAsStringSync();
    final hexes = RegExp(r'#([0-9A-Fa-f]{6}|[0-9A-Fa-f]{3})\b')
        .allMatches(svg)
        .map((match) => match[0]!)
        .toSet();
    expect(hexes, isNotEmpty, reason: '$id declares no color.');
    return [for (final hex in hexes) _colorFromHex(hex)];
  }

  final image = img.decodePng(
    File('${assets.path}/$id.png').readAsBytesSync(),
  )!;
  final opaque = <img.Pixel>[];
  for (var y = 0; y < image.height; y++) {
    for (var x = 0; x < image.width; x++) {
      final pixel = image.getPixel(x, y);
      if (pixel.a > 200) opaque.add(pixel);
    }
  }
  if (opaque.length / (image.width * image.height) >= 0.9) return null;
  expect(opaque, isNotEmpty, reason: '$id has no visible pixels.');

  final buckets = <int, List<int>>{};
  for (final pixel in opaque) {
    final red = pixel.r.toInt();
    final green = pixel.g.toInt();
    final blue = pixel.b.toInt();
    final bucket = ((red >> 3) << 10) | ((green >> 3) << 5) | (blue >> 3);
    final sum = buckets.putIfAbsent(bucket, () => [0, 0, 0, 0]);
    sum[0] += red;
    sum[1] += green;
    sum[2] += blue;
    sum[3] += 1;
  }
  final dominant = buckets.values.reduce(
    (best, next) => next[3] > best[3] ? next : best,
  );
  return [
    Color.fromARGB(
      255,
      dominant[0] ~/ dominant[3],
      dominant[1] ~/ dominant[3],
      dominant[2] ~/ dominant[3],
    ),
  ];
}

Color _colorFromHex(String hex) {
  final digits = hex.substring(1);
  final expanded = digits.length == 3
      ? digits.split('').map((digit) => '$digit$digit').join()
      : digits;
  return Color(int.parse('FF$expanded', radix: 16));
}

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
