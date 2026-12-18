// Issue 653 — the driver-only attach hook must exist for the driver entry and
// must be absent from release builds. Presence is asserted first so this guard
// fails before the hook exists; absence is asserted against every non-driver
// `lib/` source so a release import path can never reach the hook.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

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

  test('release entry never imports the driver entry or driver modules', () {
    final offenders = <String>[];
    for (final entity in libRoot.listSync(recursive: true)) {
      if (entity is! File || !entity.path.endsWith('.dart')) continue;
      final relative = entity.path.substring(libRoot.path.length + 1);
      if (relative == 'driver_main.dart' || relative.startsWith('driver/')) {
        continue;
      }
      final source = entity.readAsStringSync();
      if (source.contains('package:sanad_client/driver/') ||
          source.contains('driver_main.dart')) {
        offenders.add(relative);
      }
    }
    expect(
      offenders,
      isEmpty,
      reason: 'non-driver lib files must never import lib/driver/ or driver_main: $offenders',
    );

    final mainSource = File('${libRoot.path}/main.dart').readAsStringSync();
    expect(mainSource, isNot(contains('package:sanad_client/driver/')));
    expect(mainSource, isNot(contains('driver_main.dart')));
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

Directory _findPackageRoot() {
  var dir = Directory.current;
  while (true) {
    final pubspec = File('${dir.path}/pubspec.yaml');
    if (pubspec.existsSync()) {
      final content = pubspec.readAsStringSync();
      if (content.contains('name: sanad_client')) return dir;
    }
    final parent = dir.parent;
    if (parent.path == dir.path) {
      throw StateError('Could not locate the sanad_client package root.');
    }
    dir = parent;
  }
}
