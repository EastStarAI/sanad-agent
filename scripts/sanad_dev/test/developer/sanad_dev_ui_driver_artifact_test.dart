import 'dart:io';

import 'package:sanad_dev/sanad_dev_cli.dart' as sanad_dev;
import 'package:test/test.dart';

void main() {

  group('sanad-dev ui driver artifact cache', () {
    late Directory root;

    setUp(() {
      root = Directory.systemTemp.createTempSync('sanad-dev-ui-artifact');
      Directory(
        '${root.path}/scripts/flutter_driver_cli',
      ).createSync(recursive: true);
      File(
        '${root.path}/scripts/flutter_driver_cli.dart',
      ).writeAsStringSync('void main() {}');
      File(
        '${root.path}/scripts/flutter_driver_cli/cli_runner.dart',
      ).writeAsStringSync('// runner');
    });

    tearDown(() {
      if (root.existsSync()) root.deleteSync(recursive: true);
    });

    test('fingerprint follows content, not key order', () {
      final first = sanad_dev.uiDriverSourceFingerprint({
        'b.dart': 'bb',
        'a.dart': 'aa',
      });
      final reordered = sanad_dev.uiDriverSourceFingerprint({
        'a.dart': 'aa',
        'b.dart': 'bb',
      });
      final changed = sanad_dev.uiDriverSourceFingerprint({
        'a.dart': 'aa',
        'b.dart': 'bc',
      });

      expect(reordered, first);
      expect(changed, isNot(first));
    });

    test('artifact path carries the fingerprint and platform suffix', () {
      final posix = sanad_dev.uiDriverArtifactPath(
        repositoryRoot: '/repo',
        fingerprint: 'abc123',
        isWindows: false,
      );
      final windows = sanad_dev.uiDriverArtifactPath(
        repositoryRoot: '/repo',
        fingerprint: 'abc123',
        isWindows: true,
      );

      expect(posix, '/repo/.dart_tool/sanad-dev/flutter-driver-cli-abc123');
      expect(windows, endsWith('.exe'));
    });

    test('compiles once and reuses the matching artifact', () async {
      var compileCount = 0;
      Future<bool> compile(String outputPath) async {
        compileCount++;
        File(outputPath).writeAsStringSync('artifact');
        return true;
      }

      final first = await sanad_dev.ensureUiDriverArtifact(
        repositoryRoot: root.path,
        compile: compile,
        isWindows: false,
      );
      final second = await sanad_dev.ensureUiDriverArtifact(
        repositoryRoot: root.path,
        compile: compile,
        isWindows: false,
      );

      expect(first, isNotNull);
      expect(second, first);
      expect(File(first!).existsSync(), isTrue);
      expect(compileCount, 1);
    });

    test(
      'a source change produces a new artifact and prunes the stale one',
      () async {
        Future<bool> compile(String outputPath) async {
          File(outputPath).writeAsStringSync('artifact');
          return true;
        }

        final stale = await sanad_dev.ensureUiDriverArtifact(
          repositoryRoot: root.path,
          compile: compile,
          isWindows: false,
        );
        File(
          '${root.path}/scripts/flutter_driver_cli/cli_runner.dart',
        ).writeAsStringSync('// runner changed');
        final fresh = await sanad_dev.ensureUiDriverArtifact(
          repositoryRoot: root.path,
          compile: compile,
          isWindows: false,
        );

        expect(fresh, isNotNull);
        expect(fresh, isNot(stale));
        expect(File(stale!).existsSync(), isFalse);
        expect(File(fresh!).existsSync(), isTrue);
      },
    );

    test(
      'a failed compilation falls back without leaving a partial file',
      () async {
        final artifact = await sanad_dev.ensureUiDriverArtifact(
          repositoryRoot: root.path,
          compile: (outputPath) async {
            File(outputPath).writeAsStringSync('broken');
            return false;
          },
          isWindows: false,
        );

        expect(artifact, isNull);
        final leftovers =
            Directory('${root.path}/.dart_tool/sanad-dev').existsSync()
            ? Directory(
                '${root.path}/.dart_tool/sanad-dev',
              ).listSync().map((entity) => entity.path).toList()
            : <String>[];
        expect(leftovers, isEmpty);
      },
    );

    test('a dependency change rebuilds the artifact', () async {
      Directory('${root.path}/client/.dart_tool').createSync(recursive: true);
      File(
        '${root.path}/client/.dart_tool/package_config.json',
      ).writeAsStringSync('{"packages":[]}');
      File(
        '${root.path}/client/pubspec.lock',
      ).writeAsStringSync('flutter_driver: 0.1.0');
      File('${root.path}/.fvmrc').writeAsStringSync('{"flutter":"3.35.0"}');
      var compileCount = 0;
      Future<bool> compile(String outputPath) async {
        compileCount++;
        File(outputPath).writeAsStringSync('artifact');
        return true;
      }

      final first = await sanad_dev.ensureUiDriverArtifact(
        repositoryRoot: root.path,
        compile: compile,
        isWindows: false,
        sdkVersion: '3.9.0',
      );
      // An unchanged dependency set reuses the artifact.
      final second = await sanad_dev.ensureUiDriverArtifact(
        repositoryRoot: root.path,
        compile: compile,
        isWindows: false,
        sdkVersion: '3.9.0',
      );
      expect(second, first);
      expect(compileCount, 1);

      File(
        '${root.path}/client/pubspec.lock',
      ).writeAsStringSync('flutter_driver: 0.2.0');
      final afterDependency = await sanad_dev.ensureUiDriverArtifact(
        repositoryRoot: root.path,
        compile: compile,
        isWindows: false,
        sdkVersion: '3.9.0',
      );
      expect(afterDependency, isNot(first));
      expect(compileCount, 2);

      final afterSdk = await sanad_dev.ensureUiDriverArtifact(
        repositoryRoot: root.path,
        compile: compile,
        isWindows: false,
        sdkVersion: '3.10.0',
      );
      expect(afterSdk, isNot(afterDependency));
      expect(compileCount, 3);

      File(
        '${root.path}/client/.dart_tool/package_config.json',
      ).writeAsStringSync('{"packages":[{"name":"changed"}]}');
      final afterConfig = await sanad_dev.ensureUiDriverArtifact(
        repositoryRoot: root.path,
        compile: compile,
        isWindows: false,
        sdkVersion: '3.10.0',
      );
      expect(afterConfig, isNot(afterSdk));
      expect(compileCount, 4);
    });

    test(
      'fingerprint covers the SDK and the resolved package configuration',
      () {
        final sources = sanad_dev.readUiDriverSources(root.path);
        expect(sources.keys, contains('dart-sdk'));

        Directory('${root.path}/client').createSync(recursive: true);
        File('${root.path}/client/.dart_tool/package_config.json')
          ..createSync(recursive: true)
          ..writeAsStringSync('{"packages":[]}');
        final withConfig = sanad_dev.readUiDriverSources(root.path);
        expect(
          withConfig.keys,
          contains('client/.dart_tool/package_config.json'),
        );
        expect(
          sanad_dev.uiDriverSourceFingerprint(withConfig),
          isNot(sanad_dev.uiDriverSourceFingerprint(sources)),
        );
      },
    );

    test('prune keeps another live invocation staging file', () async {
      final artifact = await sanad_dev.ensureUiDriverArtifact(
        repositoryRoot: root.path,
        compile: (outputPath) async {
          File(outputPath).writeAsStringSync('artifact');
          return true;
        },
        isWindows: false,
      );
      final staging = File(
        '${File(artifact!).parent.path}/flutter-driver-cli-other.$pid.tmp',
      )..writeAsStringSync('in-flight');

      File(
        '${root.path}/scripts/flutter_driver_cli/cli_runner.dart',
      ).writeAsStringSync('// runner changed again');
      await sanad_dev.ensureUiDriverArtifact(
        repositoryRoot: root.path,
        compile: (outputPath) async {
          File(outputPath).writeAsStringSync('artifact');
          return true;
        },
        isWindows: false,
      );

      expect(staging.existsSync(), isTrue);
    });

    test('uses the JIT path when the artifact vanished before the spawn', () {
      const artifact = '/repo/.dart_tool/sanad-dev/flutter-driver-cli-abc';
      final missing = sanad_dev.planUiDriverInvocation(
        artifactPath: artifact,
        artifactExists: false,
        packageConfig: '/repo/client/.dart_tool/package_config.json',
        toolScript: '/repo/scripts/flutter_driver_cli.dart',
        driverArguments: const ['tap', '--key', 'send_button'],
        extraArguments: const ['--vm-url', 'http://127.0.0.1:51000/t/'],
      );
      expect(missing.usesJit, isTrue);
      expect(missing.executable, 'fvm');
      expect(missing.arguments.take(3), [
        'dart',
        '--packages=/repo/client/.dart_tool/package_config.json',
        '/repo/scripts/flutter_driver_cli.dart',
      ]);

      final present = sanad_dev.planUiDriverInvocation(
        artifactPath: artifact,
        artifactExists: true,
        packageConfig: '/repo/client/.dart_tool/package_config.json',
        toolScript: '/repo/scripts/flutter_driver_cli.dart',
        driverArguments: const ['tap', '--key', 'send_button'],
        extraArguments: const [],
      );
      expect(present.usesJit, isFalse);
      expect(present.executable, artifact);
      expect(present.arguments, ['tap', '--key', 'send_button']);
    });

    test('help requests never compile an artifact', () async {
      var compiled = false;
      final artifact = await sanad_dev.ensureUiDriverArtifact(
        repositoryRoot: root.path,
        compile: (outputPath) async {
          compiled = true;
          return true;
        },
        isWindows: false,
        allowCompile: false,
      );

      expect(artifact, isNull);
      expect(compiled, isFalse);
    });
  });
}
