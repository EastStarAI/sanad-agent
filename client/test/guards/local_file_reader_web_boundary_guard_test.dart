// Guard: local file access must never reach the Web build.
//
// The direct workspace read uses `dart:io` and is reached only through the
// conditional import in `local_workspace_file_reader.dart`. Every other file
// in the seam stays platform-neutral, and the native implementation is
// imported on the `dart.library.io` branch only.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  final packageRoot = _findPackageRoot();

  test('the reader facade selects the native implementation only under dart.library.io', () {
    final facade = File(
      '${packageRoot.path}/lib/features/right_panel/domain/local_workspace_file_reader.dart',
    ).readAsStringSync();
    expect(facade, isNot(matches(RegExp(r"(import|export)\s+'dart:io'"))));
    expect(facade, contains("if (dart.library.io) 'local_workspace_file_reader_io.dart'"));
    expect(facade, contains("'local_workspace_file_reader_stub.dart'"));
  });

  test('no other file in the seam imports dart:io', () {
    const files = <String>[
      'lib/features/right_panel/domain/local_workspace_file_reader.dart',
      'lib/features/right_panel/domain/local_workspace_file_reader_stub.dart',
      'lib/features/right_panel/domain/local_workspace_file_policy.dart',
      'lib/features/right_panel/domain/workspace_file_sensitivity.dart',
      'lib/features/right_panel/domain/workspace_file_source.dart',
      'lib/features/devices/domain/same_machine_agent.dart',
    ];
    for (final path in files) {
      final source = File('${packageRoot.path}/$path').readAsStringSync();
      expect(source, isNot(matches(RegExp(r"(import|export)\s+'dart:io'"))), reason: path);
    }
  });

  test('the native reader is referenced only by the facade conditional import', () {
    final libRoot = Directory('${packageRoot.path}/lib');
    final offenders = <String>[];
    for (final entity in libRoot.listSync(recursive: true).whereType<File>()) {
      if (!entity.path.endsWith('.dart')) continue;
      final lines = entity.readAsLinesSync();
      for (final line in lines) {
        if (!line.contains('local_workspace_file_reader_io.dart')) continue;
        if (line.contains('if (dart.library.io)')) continue;
        offenders.add('${entity.path}: $line');
      }
    }
    expect(offenders, isEmpty, reason: offenders.join('\n'));
  });
}

Directory _findPackageRoot() {
  var directory = Directory.current;
  while (true) {
    if (File('${directory.path}/pubspec.yaml').existsSync() && Directory('${directory.path}/lib').existsSync()) {
      return directory;
    }
    final parent = directory.parent;
    if (parent.path == directory.path) {
      throw StateError('Could not locate the Client package root.');
    }
    directory = parent;
  }
}
