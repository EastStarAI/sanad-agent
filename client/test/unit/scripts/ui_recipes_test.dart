import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Placeholder syntax supported by `sanad-dev ui batch --var`.
final RegExp _placeholderPattern = RegExp(r'\{\{(\w+)\}\}');

/// Exact `Key('...')` / `ValueKey('...')` literal constructions in Dart source.
final RegExp _fixedKeyPattern = RegExp(
  r"""\b(?:ValueKey(?:<[^>]+>)?|Key)\(\s*(['"])([^'"$]+)\1\s*\)""",
);

/// Interpolated `Key('prefix$...')` / `ValueKey('prefix$...')` prefix constructions.
final RegExp _prefixedKeyPattern = RegExp(
  r"""\b(?:ValueKey(?:<[^>]+>)?|Key)\(\s*(['"])([^'"$]+)\$""",
);

/// Settings navigation tile owner for `nav_tile_<navKey>` keys.
const String _settingsNavPath =
    'lib/features/settings/presentation/widgets/settings_navigation.dart';

/// Fixed key fields checked inside every declarative batch step.
const List<String> _keyFields = [
  'key',
  'expect',
  'expect_absent',
  'expect_gone',
  'until_visible',
  'until_visible_key',
  'within',
];

void main() {
  test('every fixed key in interactive UI recipes exists in client/lib', () {
    final recipesDir = Directory('test/interactive/recipes');
    expect(
      recipesDir.existsSync(),
      isTrue,
      reason: 'Missing recipes directory: ${recipesDir.path}',
    );

    final recipeFiles = recipesDir
        .listSync()
        .whereType<File>()
        .where((file) => file.path.endsWith('.json'))
        .toList()
      ..sort((a, b) => a.path.compareTo(b.path));
    expect(
      recipeFiles,
      isNotEmpty,
      reason: 'Expected at least one recipe JSON file under ${recipesDir.path}',
    );

    final fixedKeys = <String>{};
    final keyPrefixes = <String>{};
    String settingsNavSource = '';
    for (final entity in Directory('lib').listSync(recursive: true)) {
      if (entity is! File || !entity.path.endsWith('.dart')) continue;
      final path = entity.path.replaceAll('\\', '/');
      final content = entity.readAsStringSync();
      if (path == _settingsNavPath) settingsNavSource = content;
      for (final match in _fixedKeyPattern.allMatches(content)) {
        fixedKeys.add(match.group(2)!);
      }
      for (final match in _prefixedKeyPattern.allMatches(content)) {
        keyPrefixes.add(match.group(2)!);
      }
    }

    final missing = <String>[];
    var checkedKeys = 0;

    for (final file in recipeFiles) {
      final decoded = json.decode(file.readAsStringSync());
      final steps = decoded is List
          ? decoded
          : (decoded is Map ? decoded['steps'] as List? : null);
      expect(
        steps,
        isNotNull,
        reason: '${file.path} must contain a JSON array or {"steps": [...]}',
      );
      expect(steps, isNotEmpty, reason: '${file.path} has no steps');

      for (var i = 0; i < steps!.length; i++) {
        final step = steps[i] as Map;
        for (final field in _keyFields) {
          final raw = step[field];
          if (raw is! String || raw.isEmpty) continue;
          final key = raw.trim();

          // Pure placeholders (e.g. `{{model_option_key}}`) are supplied at runtime.
          if (RegExp(r'^\{\{\w+\}\}$').hasMatch(key)) continue;

          checkedKeys++;
          final placeholderMatch = _placeholderPattern.firstMatch(key);
          if (placeholderMatch != null) {
            final prefix = key.substring(0, placeholderMatch.start);
            if (prefix.isNotEmpty && !keyPrefixes.contains(prefix)) {
              missing.add(
                '${file.path}[$i].$field: key prefix "$prefix" is not constructed in lib/',
              );
            }
            continue;
          }

          if (fixedKeys.contains(key)) continue;

          if (key.startsWith('nav_tile_')) {
            final suffix = key.substring('nav_tile_'.length);
            final hasBuilder = settingsNavSource.contains("Key('nav_tile_\$navKey')");
            final navKeyPattern = RegExp(
              "(?:navKey:\\s*|\\bSettingsDestination\\.[^;\\n]*,\\s*)'${RegExp.escape(suffix)}'",
            );
            if (!hasBuilder || !navKeyPattern.hasMatch(settingsNavSource)) {
              missing.add(
                '${file.path}[$i].$field: navKey "$suffix" missing in $_settingsNavPath',
              );
            }
            continue;
          }

          missing.add(
            '${file.path}[$i].$field: fixed key "$key" is not constructed as a Key/ValueKey in lib/',
          );
        }
      }
    }

    expect(checkedKeys, greaterThan(0));
    expect(missing, isEmpty, reason: missing.join('\n'));
  });
}
