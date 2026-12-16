// Wire-instant guard for protocol translation, projection, and session payload
// owners: every timestamp emitted to the wire must be encoded through
// `WireInstant`, never a raw `toIso8601String()` on a possibly local value.

import 'dart:io';

import 'package:test/test.dart';

const List<String> _scannedSources = <String>[
  'lib/interfaces/platforms/sanad_gateway/translators',
  'lib/interfaces/platforms/sanad_gateway/handlers/session_history',
  'lib/interfaces/session_payload_builder.dart',
];

const String _allowedEncoderToken = 'WireInstant.';

void main() {
  test('protocol owners encode every wire instant through WireInstant', () {
    final packageRoot = _findPackageRoot();
    final offenders = <String>[];

    for (final source in _scannedSources) {
      for (final file in _sourceFiles(packageRoot, source)) {
        final lines = file.readAsLinesSync();
        for (var index = 0; index < lines.length; index++) {
          final line = lines[index];
          final trimmed = line.trim();
          if (trimmed.startsWith('//')) continue;
          if (!line.contains('.toIso8601String()')) continue;
          if (line.contains(_allowedEncoderToken)) continue;
          offenders.add(
            '${_relativePath(packageRoot, file)}:${index + 1}: $trimmed',
          );
        }
      }
    }

    expect(
      offenders,
      isEmpty,
      reason:
          'Wire timestamps in protocol translation/projection must use '
          'WireInstant.encode/encodeOrNull/normalize so they stay UTC with Z.'
          '${offenders.isEmpty ? '' : '\n${offenders.join('\n')}'}',
    );
  });
}

Iterable<File> _sourceFiles(Directory packageRoot, String source) {
  final fullPath = '${packageRoot.path}/$source';
  if (FileSystemEntity.isFileSync(fullPath)) {
    return [File(fullPath)];
  }
  final directory = Directory(fullPath);
  if (!directory.existsSync()) {
    fail('Scanned wire-instant source does not exist: $source');
  }
  return directory
      .listSync(recursive: true)
      .whereType<File>()
      .where((file) => file.path.endsWith('.dart'));
}

String _relativePath(Directory packageRoot, File file) {
  final rootPath = packageRoot.absolute.path;
  final filePath = file.absolute.path;
  return filePath.startsWith('$rootPath/')
      ? filePath.substring(rootPath.length + 1)
      : filePath;
}

Directory _findPackageRoot() {
  var directory = Directory.current;
  for (var depth = 0; depth < 4; depth++) {
    final hasPubspec = File('${directory.path}/pubspec.yaml').existsSync();
    final hasLib = Directory('${directory.path}/lib').existsSync();
    if (hasPubspec && hasLib) return directory;

    final parent = directory.parent;
    if (parent.path == directory.path) break;
    directory = parent;
  }

  fail(
    'Could not locate the Agent package root from ${Directory.current.path}. '
    'Run this guard from the Agent package root.',
  );
}
