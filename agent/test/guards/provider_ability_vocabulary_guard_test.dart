// Plan 746a: ability and place names are one closed vocabulary.
//
// The distinctive wire tokens live only in the vocabulary owner; a second
// spelling anywhere else in lib/ is a second authority.

import 'dart:io';

import 'package:test/test.dart';

const String _vocabularyPath =
    'lib/core/provider_runtime/provider_abilities.dart';

/// Wire tokens that only the vocabulary file may spell.
const List<String> _protectedTokens = [
  'read_aloud',
  'image_generation',
  'video_generation',
  'inside_sanad',
];

void main() {
  test('ability and place wire tokens live only in the vocabulary file', () {
    final offenders = <String>[];
    final lib = Directory('lib');
    for (final entity in lib.listSync(recursive: true)) {
      if (entity is! File || !entity.path.endsWith('.dart')) continue;
      final relative = entity.path.replaceFirst(RegExp(r'^\./'), '');
      if (relative == _vocabularyPath) continue;
      final source = entity.readAsStringSync();
      for (final token in _protectedTokens) {
        if (source.contains("'$token'") || source.contains('"$token"')) {
          offenders.add('$relative — $token');
        }
      }
    }
    expect(offenders, isEmpty, reason: offenders.join('\n'));
  });
}
