import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Placeholder syntax supported by `sanad-dev ui batch --var`.
final RegExp _placeholderPattern = RegExp(r'\{\{(\w+)\}\}');

/// Dynamic key prefixes constructed via Dart string interpolation in `client/lib`.
const Map<String, String> _dynamicKeyOwners = {
  'nav_tile_': 'lib/features/settings/presentation/widgets/settings_navigation.dart',
  'provider_card_item_': 'lib/features/provider_setup/presentation/widgets/provider_picker_view.dart',
  'model_option_': 'lib/features/provider_setup/presentation/widgets/model_selection_view.dart',
  'sidebar_new_conversation_btn:':
      'lib/features/conversations/presentation/widgets/sidebar/sidebar_workspace_group_tile.dart',
};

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

    final libSources = <String, String>{};
    for (final entity in Directory('lib').listSync(recursive: true)) {
      if (entity is File && entity.path.endsWith('.dart')) {
        libSources[entity.path.replaceAll('\\', '/')] = entity.readAsStringSync();
      }
    }
    final allLibText = libSources.values.join('\n');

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
            if (prefix.isNotEmpty && !allLibText.contains("'$prefix")) {
              missing.add('${file.path}[$i].$field: prefix "$prefix" not found in lib/');
            }
            continue;
          }

          if (allLibText.contains("'$key'") || allLibText.contains('"$key"')) {
            continue;
          }

          // Dynamic keys built via string interpolation must match their owner prefix
          // and (for `nav_tile_*`) the exact navKey literal in that owner file.
          String? matchedPrefix;
          for (final prefix in _dynamicKeyOwners.keys) {
            if (key.startsWith(prefix)) {
              matchedPrefix = prefix;
              break;
            }
          }
          if (matchedPrefix == null) {
            missing.add('${file.path}[$i].$field: fixed key "$key" not found in lib/');
            continue;
          }
          final ownerPath = _dynamicKeyOwners[matchedPrefix]!;
          final ownerSource = libSources[ownerPath] ?? '';
          if (!ownerSource.contains("'$matchedPrefix")) {
            missing.add(
              '${file.path}[$i].$field: dynamic prefix "$matchedPrefix" missing in $ownerPath',
            );
            continue;
          }
          if (matchedPrefix == 'nav_tile_') {
            final suffix = key.substring(matchedPrefix.length);
            if (!ownerSource.contains("'$suffix'")) {
              missing.add(
                '${file.path}[$i].$field: navKey "$suffix" missing in $ownerPath',
              );
            }
          }
        }
      }
    }

    expect(checkedKeys, greaterThan(0));
    expect(missing, isEmpty, reason: missing.join('\n'));
  });
}
