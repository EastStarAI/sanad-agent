// Issue 653 — the driver-only attach hook must exist for the driver entry and
// must be absent from release builds. Presence is asserted first so this guard
// fails before the hook exists; absence resolves every import/export/part URI
// (relative, package, and conditional branches) for every non-driver source so
// a release import path can never reach the hook.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

const String _packageName = 'sanad_client';

void main() {
  final packageRoot = _findPackageRoot();
  final libRoot = Directory('${packageRoot.path}/lib');

  test('the driver-only attach extension is registered from driver_main', () {
    final extensionFile = File(
      '${libRoot.path}/driver/attachment_driver_extension.dart',
    );
    expect(
      extensionFile.existsSync(),
      isTrue,
      reason: 'the driver-only attach extension module must exist',
    );
    final extensionSource = extensionFile.readAsStringSync();
    expect(
      extensionSource,
      contains("registerExtension('ext.sanad_client.attach'"),
    );
    expect(extensionSource, contains('void registerAttachExtension()'));

    final driverMainSource = File(
      '${libRoot.path}/driver_main.dart',
    ).readAsStringSync();
    expect(driverMainSource, contains('registerAttachExtension()'));
  });

  test('directive resolution rejects relative, package, export, part, and conditional driver imports', () {
    expect(
      findDriverImportOffenders(const {
        'main.dart': "import 'driver/attachment_driver_extension.dart';",
      }),
      isNotEmpty,
      reason: 'a relative import from the release entry must be caught',
    );
    expect(
      findDriverImportOffenders(const {
        'features/x.dart': "import '../driver/attachment_driver_extension.dart';",
      }),
      isNotEmpty,
      reason: 'a nested relative import must resolve to lib/driver/',
    );
    expect(
      findDriverImportOffenders(const {
        'main.dart':
            "import 'package:sanad_client/driver/attachment_driver_extension.dart';",
      }),
      isNotEmpty,
      reason: 'a package import must resolve to lib/driver/',
    );
    expect(
      findDriverImportOffenders(const {
        'features/x.dart': "export 'package:sanad_client/driver/foo.dart';",
      }),
      isNotEmpty,
      reason: 'an export must be treated like an import',
    );
    expect(
      findDriverImportOffenders(const {
        'features/x.dart': "part '../driver/foo.dart';",
      }),
      isNotEmpty,
      reason: 'a part directive must be treated like an import',
    );
    expect(
      findDriverImportOffenders(const {
        'features/x.dart':
            "import 'stub.dart' if (dart.library.io) '../driver/foo.dart';",
      }),
      isNotEmpty,
      reason: 'every conditional URI branch must be resolved',
    );
    expect(
      findDriverImportOffenders(const {
        'main.dart':
            "import 'package:sanad_client/driver_main.dart';",
      }),
      isNotEmpty,
      reason: 'the driver entry itself is driver-only',
    );
    expect(
      findDriverImportOffenders(const {
        'main.dart': "import 'package:sanad_client/features/x.dart';",
        'features/x.dart': "import 'dart:io';",
      }),
      isEmpty,
    );
  });

  test('release entry never imports the driver entry or driver modules', () {
    final sources = <String, String>{};
    for (final entity in libRoot.listSync(recursive: true)) {
      if (entity is! File || !entity.path.endsWith('.dart')) continue;
      final relative = p.posix.joinAll(
        p.split(entity.path.substring(libRoot.path.length + 1)),
      );
      sources[relative] = entity.readAsStringSync();
    }

    final offenders = findDriverImportOffenders(sources);
    expect(
      offenders,
      isEmpty,
      reason: 'non-driver lib files must never reach lib/driver/ or driver_main: $offenders',
    );

    final mainSource = sources['main.dart'] ?? '';
    expect(mainSource, isNot(contains('ext.sanad_client.attach')));
    expect(mainSource, isNot(contains('registerAttachExtension')));
  });

  test('the attach extension surface only lives in driver sources', () {
    final offenders = <String>[];
    for (final entity in libRoot.listSync(recursive: true)) {
      if (entity is! File || !entity.path.endsWith('.dart')) continue;
      final relative = entity.path.substring(libRoot.path.length + 1);
      if (relative == 'driver_main.dart' || relative.startsWith('driver/')) {
        continue;
      }
      final source = entity.readAsStringSync();
      if (source.contains('ext.sanad_client.attach') ||
          source.contains('registerAttachExtension')) {
        offenders.add(relative);
      }
    }
    expect(offenders, isEmpty, reason: 'driver-only surface leaked into: $offenders');
  });
}

/// Every URI referenced by a Dart import/export/part/part-of directive,
/// including each conditional URI branch.
Iterable<String> directiveUris(String source) sync* {
  final directive = RegExp(
    r'''(?:^|\n)\s*(?:import|export|part(?:\s+of)?)\s+([^;]+);''',
    multiLine: true,
  );
  final quoted = RegExp(r"""['"]([^'"]+)['"]""");
  for (final match in directive.allMatches(source)) {
    final body = match.group(1) ?? '';
    for (final uri in quoted.allMatches(body)) {
      final value = uri.group(1);
      if (value != null && value.isNotEmpty) yield value;
    }
  }
}

/// Resolves [uri] declared in [sourcePath] (package-relative, e.g.
/// `features/x.dart`) to a package-relative path, or null for URIs outside
/// this package (`dart:`, other packages, unsupported schemes).
String? resolveDirectiveTarget(String sourcePath, String uri) {
  if (uri.startsWith('package:$_packageName/')) {
    final target = p.posix.normalize(
      'lib/${uri.substring('package:$_packageName/'.length)}',
    );
    return target;
  }
  if (uri.contains(':')) return null;
  final sourceAbsolute = p.posix.normalize('lib/$sourcePath');
  final dir = p.posix.dirname(sourceAbsolute);
  return p.posix.normalize(p.posix.join(dir, uri));
}

bool _isDriverOnlyTarget(String packageRelativeTarget) {
  final normalized = p.posix.normalize(packageRelativeTarget);
  return normalized == 'lib/driver_main.dart' ||
      normalized.startsWith('lib/driver/');
}

/// Non-driver package sources that reference the driver entry or a driver
/// module through any directive URI.
Set<String> findDriverImportOffenders(Map<String, String> sources) {
  final offenders = <String>{};
  for (final entry in sources.entries) {
    final file = p.posix.normalize(entry.key);
    if (file == 'driver_main.dart' || file.startsWith('driver/')) continue;
    for (final uri in directiveUris(entry.value)) {
      final target = resolveDirectiveTarget(file, uri);
      if (target != null && _isDriverOnlyTarget(target)) {
        offenders.add(file);
        break;
      }
    }
  }
  return offenders;
}

Directory _findPackageRoot() {
  var dir = Directory.current;
  while (true) {
    final pubspec = File('${dir.path}/pubspec.yaml');
    if (pubspec.existsSync()) {
      final content = pubspec.readAsStringSync();
      if (content.contains('name: $_packageName')) return dir;
    }
    final parent = dir.parent;
    if (parent.path == dir.path) {
      throw StateError('Could not locate the $_packageName package root.');
    }
    dir = parent;
  }
}
