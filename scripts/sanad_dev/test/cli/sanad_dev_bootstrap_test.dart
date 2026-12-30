import 'dart:io';

import 'package:test/test.dart';

import '../support/sanad_dev_bootstrap_harness.dart';

void main() {
  final harness = SanadDevBootstrapHarness();
  late Directory fixture;
  late Directory fakeBin;
  late Directory userBin;
  late File calls;

  Future<ProcessResult> runBootstrap(
    List<String> arguments, {
    Map<String, String> environment = const {},
  }) => harness.run(arguments, environment: environment);

  setUp(() async {
    await harness.setUp();
    fixture = harness.fixture;
    fakeBin = harness.fakeBin;
    userBin = harness.userBin;
    calls = harness.calls;
  });

  tearDown(() => harness.tearDown());

  group('POSIX bootstrap', () {
    test('fresh setup resolves Contract before Agent and Client', () async {
      final result = await runBootstrap(['setup']);

      expect(result.exitCode, 0, reason: '${result.stdout}\n${result.stderr}');
      final invocations = await calls.readAsLines();
      expect(invocations[0], contains('install 3.41.9'));
      expect(invocations[1], contains('release/contract|dart pub get'));
      expect(invocations[2], contains('scripts/sanad_dev|dart pub get'));
      expect(invocations[3], contains('agent|dart pub get'));
      expect(invocations[4], contains('client|flutter pub get'));
      expect(result.stdout, isNot(contains('Checking FVM')));
      expect(result.stdout, contains('live:'));
      expect(result.stdout, contains('ready ('));
      expect(
        invocations[5],
        contains('dart compile exe lib/sanad_dev_cli.dart -o'),
      );
      // A fresh checkout ends by preparing native dictation: the acquisition
      // tool is the one owner of download/build/verify, and `setup` awaits it so
      // the checkout reaches a runtime without a manual Dart command.
      expect(invocations, hasLength(7));
      expect(
        invocations[6],
        contains('agent|dart run tool/ensure_native_stt.dart'),
      );
      // The stage reports what the tool actually said, so a wrapper that only
      // looked at an exit status cannot pass this.
      expect(
        await File(
          '${fixture.path}${Platform.pathSeparator}agent'
          '${Platform.pathSeparator}native'
          '${Platform.pathSeparator}.stt-prepare.log',
        ).readAsString(),
        contains('native_stt_result=ready'),
      );
      final runtimeArtifacts =
          await Directory(
            '${fixture.path}${Platform.pathSeparator}.dart_tool${Platform.pathSeparator}sanad-dev',
          ).list().where((entity) {
            final name = entity.path.split(Platform.pathSeparator).last;
            return entity is File && name.startsWith('sanad-dev-runtime-');
          }).toList();
      expect(runtimeArtifacts, hasLength(1));
      final shim = Link('${userBin.path}${Platform.pathSeparator}sanad-dev');
      expect(await shim.exists(), isTrue);
      expect(await shim.target(), contains(fixture.path));
      expect(result.stdout, contains('PATH configured for new terminals'));
    });

    test('a failed dictation preparation never fails setup', () async {
      // Dictation is optional: the Agent must keep installing and starting even
      // when the native runtime cannot be acquired. The failure is reported with
      // its durable log and the managed retry instead of a manual command.
      final result = await runBootstrap(
        const ['setup'],
        environment: const {'FAIL_DICTATION': '1'},
      );

      expect(result.exitCode, 0, reason: '${result.stdout}\n${result.stderr}');
      expect(result.stdout, contains('Preparing native dictation'));
      expect(
        result.stderr,
        contains('Dictation is unavailable; the Agent runs without it.'),
      );
      expect(result.stderr, contains('agent/native/.stt-prepare.log'));
      expect(result.stderr, contains('retry: sanad-dev setup'));
      expect(result.stderr, contains('cmake is not installed'));
      // The log is the durable evidence: a wrapper that ignored the tool's
      // machine keys would report success here, so the content is asserted.
      final log = await File(
        '${fixture.path}${Platform.pathSeparator}agent'
        '${Platform.pathSeparator}native'
        '${Platform.pathSeparator}.stt-prepare.log',
      ).readAsString();
      expect(log, contains('native_stt_result=failed'));
      expect(log, contains('native_stt_failure=prerequisite_missing'));
    });

    test('a busy dictation preparation reports a concurrent attempt', () async {
      // Another attempt holds the claim. Nothing was prepared, so `setup` must
      // say so instead of reporting a ready runtime it never acquired.
      final result = await runBootstrap(
        const ['setup'],
        environment: const {'FAIL_DICTATION': 'busy'},
      );

      expect(result.exitCode, 0, reason: '${result.stdout}\n${result.stderr}');
      expect(result.stdout, contains('already running'));
      expect(result.stderr, isNot(contains('Dictation is unavailable')));
    });

    test(
      'second setup skips dependency resolution with a valid stamp',
      () async {
        expect((await runBootstrap(['setup'])).exitCode, 0);
        await calls.writeAsString('');

        final result = await runBootstrap(['setup']);

        expect(result.exitCode, 0);
        expect(result.stdout, isNot(contains('Installing Flutter')));
        expect(
          result.stdout,
          isNot(contains('Resolving package dependencies')),
        );
        // Only the dictation stage runs again: install, dependency resolution,
        // and the runtime compile are all idempotent and silent when current.
        final invocations = await calls.readAsLines();
        expect(invocations, hasLength(1));
        expect(invocations.single, contains('tool/ensure_native_stt.dart'));
      },
    );

    test(
      'setup reuses a fingerprint-matched artifact with a stale stamp',
      () async {
        expect((await runBootstrap(['setup'])).exitCode, 0);
        final runtimeRoot = Directory(
          '${fixture.path}${Platform.pathSeparator}.dart_tool${Platform.pathSeparator}sanad-dev',
        );
        final stamp = File(
          '${runtimeRoot.path}${Platform.pathSeparator}runtime-cli.stamp',
        );
        final expectedFingerprint = await stamp.readAsString();
        await stamp.writeAsString('stale-fingerprint');
        await calls.writeAsString('');

        final result = await runBootstrap(['setup']);

        expect(
          result.exitCode,
          0,
          reason: '${result.stdout}\n${result.stderr}',
        );
        expect(await stamp.readAsString(), expectedFingerprint);
        final invocations = await calls.readAsLines();
        expect(invocations, hasLength(1));
        expect(invocations.single, contains('tool/ensure_native_stt.dart'));
      },
    );

    test('a stale runtime command fails closed instead of auto-setup', () async {
      expect((await runBootstrap(['setup'])).exitCode, 0);
      await calls.writeAsString('');
      final source = File(
        '${fixture.path}${Platform.pathSeparator}scripts${Platform.pathSeparator}sanad_dev${Platform.pathSeparator}lib${Platform.pathSeparator}sanad_dev_cli.dart',
      );
      await source.writeAsString('void main() { print(1); }');

      final result = await runBootstrap(const ['apply']);

      expect(result.exitCode, isNot(0));
      expect(
        result.stderr,
        contains('Project runtime is stale for ${fixture.path}. Run: sanad-dev setup'),
      );
      expect(result.stderr, isNot(contains('auto-setup')));
      final invocations = await calls.readAsLines();
      expect(
        invocations,
        isEmpty,
        reason: 'a mutating runtime command never bootstraps implicitly',
      );
    });

    test(
      'stop, status and logs keep working on a stale prepared runtime',
      () async {
        expect((await runBootstrap(['setup'])).exitCode, 0);
        final source = File(
          '${fixture.path}${Platform.pathSeparator}scripts${Platform.pathSeparator}sanad_dev${Platform.pathSeparator}lib${Platform.pathSeparator}sanad_dev_cli.dart',
        );
        final fingerprint = await File(
          '${fixture.path}${Platform.pathSeparator}.dart_tool${Platform.pathSeparator}sanad-dev${Platform.pathSeparator}runtime-cli.stamp',
        ).readAsString();
        await source.writeAsString('void main() { print(1); }');

        for (final command in const ['status', 'stop', 'logs']) {
          await calls.writeAsString('');
          final result = await runBootstrap([command]);

          expect(
            result.exitCode,
            0,
            reason:
                '$command must not refuse just because the tree moved on: '
                '${result.stdout}\n${result.stderr}',
          );
          expect(
            result.stderr,
            contains('running the last prepared CLI'),
            reason: '$command must say it used the prepared runtime',
          );
          final invocations = await calls.readAsLines();
          expect(
            invocations,
            hasLength(1),
            reason: '$command must not rebuild anything',
          );
          expect(invocations.single, contains('runtime|$command'));
          expect(
            await File(
              '${fixture.path}${Platform.pathSeparator}.dart_tool${Platform.pathSeparator}sanad-dev${Platform.pathSeparator}runtime-cli.stamp',
            ).readAsString(),
            fingerprint,
            reason: 'the prepared stamp is never rewritten by a read-only run',
          );
        }
      },
    );

    test('run rebuilds a stale runtime before entering the CLI', () async {
      expect((await runBootstrap(['setup'])).exitCode, 0);
      await calls.writeAsString('');
      final source = File(
        '${fixture.path}${Platform.pathSeparator}scripts${Platform.pathSeparator}sanad_dev${Platform.pathSeparator}lib${Platform.pathSeparator}sanad_dev_cli.dart',
      );
      await source.writeAsString('void main() { print(2); }');

      final result = await runBootstrap(const ['run']);

      expect(result.exitCode, 0, reason: '${result.stdout}\n${result.stderr}');
      final invocations = await calls.readAsLines();
      expect(invocations, hasLength(2));
      expect(invocations.first, contains('dart compile exe'));
      expect(invocations.last, contains('runtime|run'));
    });

    test(
      'explicit run repairs package graphs before entering runtime CLI',
      () async {
        final result = await runBootstrap([
          'run',
          '--force',
          '--config',
          'config/dev.json',
        ]);

        expect(
          result.exitCode,
          0,
          reason: '${result.stdout}\n${result.stderr}',
        );
        final invocations = await calls.readAsLines();
        expect(invocations[1], contains('release/contract|dart pub get'));
        expect(invocations[2], contains('scripts/sanad_dev|dart pub get'));
        expect(invocations[3], contains('agent|dart pub get'));
        expect(invocations[4], contains('client|flutter pub get'));
        expect(
          invocations[5],
          contains('dart compile exe lib/sanad_dev_cli.dart -o'),
        );
        expect(
          invocations[6],
          contains('runtime|run --config config/dev.json'),
        );
        // `run` never waits for dictation: the launcher prepares the runtime in
        // the background, so the bootstrap stages stay identical to `setup`'s.
        expect(
          invocations.any((line) => line.contains('ensure_native_stt')),
          isFalse,
        );
        expect(
          await Link(
            '${userBin.path}${Platform.pathSeparator}sanad-dev',
          ).exists(),
          isTrue,
        );
      },
    );

    test(
      'run accepts an existing command shim owned by another checkout',
      () async {
        final shim = Link('${userBin.path}${Platform.pathSeparator}sanad-dev');
        final foreign =
            '${fixture.path}${Platform.pathSeparator}other-checkout';
        await shim.create(foreign);

        final result = await runBootstrap(const ['run']);

        expect(
          result.exitCode,
          0,
          reason: '${result.stdout}\n${result.stderr}',
        );
        expect(await shim.target(), foreign);
        expect((await calls.readAsLines()).last, contains('runtime|run'));
      },
    );

    test(
      'setup accepts an existing command shim owned by another checkout',
      () async {
        final shim = Link('${userBin.path}${Platform.pathSeparator}sanad-dev');
        final foreign =
            '${fixture.path}${Platform.pathSeparator}other-checkout';
        await shim.create(foreign);

        final result = await runBootstrap(const ['setup']);

        expect(
          result.exitCode,
          0,
          reason: '${result.stdout}\n${result.stderr}',
        );
        expect(await shim.target(), foreign);
        final invocations = await calls.readAsLines();
        // The shim belongs to another checkout, so this setup still resolves
        // every package and compiles the runtime CLI, then awaits exactly one
        // dictation preparation — the same stage list as a fresh setup.
        expect(
          invocations.any(
            (line) => line.contains('dart compile exe lib/sanad_dev_cli.dart -o'),
          ),
          isTrue,
          reason: 'setup still compiles the runtime CLI',
        );
        expect(
          invocations.where((line) => line.contains('ensure_native_stt')),
          hasLength(1),
          reason: 'setup prepares dictation once, and never twice',
        );
        expect(invocations.last, contains('agent|dart run tool/ensure_native_stt.dart'));
      },
    );

    test(
      'switch prepares an unready target before entering runtime CLI',
      () async {
        final shim = Link('${userBin.path}${Platform.pathSeparator}sanad-dev');
        final foreign =
            '${fixture.path}${Platform.pathSeparator}other-checkout';
        await shim.create(foreign);

        final result = await runBootstrap(const [
          'switch',
          '--runtime',
          'current',
        ]);

        expect(
          result.exitCode,
          0,
          reason: '${result.stdout}\n${result.stderr}',
        );
        final invocations = await calls.readAsLines();
        expect(invocations[1], contains('release/contract|dart pub get'));
        expect(invocations[2], contains('scripts/sanad_dev|dart pub get'));
        expect(invocations[3], contains('agent|dart pub get'));
        expect(invocations[4], contains('client|flutter pub get'));
        expect(
          invocations[5],
          contains('dart compile exe lib/sanad_dev_cli.dart -o'),
        );
        expect(invocations[6], contains('runtime|switch --runtime current'));
        expect(await shim.target(), foreign);
      },
    );

    test('failed switch preparation never enters runtime CLI', () async {
      final result = await runBootstrap(
        const ['switch', '--runtime', 'current'],
        environment: const {'FAIL_STAGE': 'dart-pub'},
      );

      expect(result.exitCode, isNonZero);
      final invocations = await calls.readAsLines();
      expect(invocations, hasLength(2));
      expect(invocations.last, contains('release/contract|dart pub get'));
      expect(
        invocations.any((line) => line.contains('sanad_dev_cli.dart switch')),
        isFalse,
      );
    });

    test('foreign wrapper redispatches to the caller Git worktree', () async {
      final gitInit = await Process.run('git', [
        'init',
        '--quiet',
      ], workingDirectory: fixture.path);
      expect(gitInit.exitCode, 0, reason: '${gitInit.stderr}');
      final foreign = await Directory.systemTemp.createTemp(
        'sanad-bootstrap-foreign-',
      );
      addTearDown(() => foreign.delete(recursive: true));
      final foreignScripts = Directory(
        '${foreign.path}${Platform.pathSeparator}scripts',
      );
      await foreignScripts.create(recursive: true);
      final foreignWrapper = File(
        '${foreignScripts.path}${Platform.pathSeparator}sanad-dev',
      );
      await foreignWrapper.writeAsString(
        await File('../sanad-dev').readAsString(),
      );
      await File(
        '${foreignScripts.path}${Platform.pathSeparator}sanad_dev.dart',
      ).writeAsString('');
      await Process.run('chmod', ['+x', foreignWrapper.path]);

      final result = await Process.run(
        foreignWrapper.path,
        const ['run'],
        workingDirectory: fixture.path,
        environment: {
          'PATH': '${fakeBin.path}:${Platform.environment['PATH']}',
          'HOME': fixture.path,
          'XDG_BIN_HOME': userBin.path,
        },
      );

      expect(result.exitCode, 0, reason: '${result.stdout}\n${result.stderr}');
      expect((await calls.readAsLines()).last, contains('runtime|run'));
    });

    test('checkout collision fails unless force is explicit', () async {
      final shim = Link('${userBin.path}${Platform.pathSeparator}sanad-dev');
      await shim.create(
        '${fixture.path}${Platform.pathSeparator}other-checkout',
      );

      final rejected = await runBootstrap(['install']);
      expect(rejected.exitCode, isNonZero);
      expect(rejected.stderr, contains('another checkout'));

      final forced = await runBootstrap(['install', '--force']);
      expect(forced.exitCode, 0);
      expect(
        await shim.target(),
        contains(
          '${Platform.pathSeparator}scripts${Platform.pathSeparator}sanad-dev',
        ),
      );
    });

    test('failed stage blocks dependent setup and runtime launch', () async {
      final result = await runBootstrap(
        const ['run'],
        environment: const {'FAIL_STAGE': 'dart-pub'},
      );

      expect(result.exitCode, isNonZero);
      final invocations = await calls.readAsLines();
      expect(invocations, hasLength(2));
      expect(invocations.last, contains('release/contract|dart pub get'));
      expect(
        invocations.any((line) => line.contains('flutter pub get')),
        isFalse,
      );
      expect(
        invocations.any((line) => line.contains('sanad_dev_cli.dart')),
        isFalse,
      );
    });

    test(
      'install prepares tools and shim without package setup or run',
      () async {
        final result = await runBootstrap(const ['install']);

        expect(
          result.exitCode,
          0,
          reason: '${result.stdout}\n${result.stderr}',
        );
        final invocations = await calls.readAsLines();
        expect(invocations, hasLength(1));
        expect(invocations.single, contains('install 3.41.9'));
        expect(
          await Link(
            '${userBin.path}${Platform.pathSeparator}sanad-dev',
          ).exists(),
          isTrue,
        );
      },
    );

    test(
      'non-run runtime command directs missing prepared state to setup',
      () async {
        final result = await runBootstrap(const ['status']);

        expect(result.exitCode, isNonZero);
        expect(result.stderr, contains('sanad-dev setup'));
        expect(await calls.exists(), isFalse);
      },
    );

    test('no arguments shows help without mutation', () async {
      final result = await runBootstrap(const []);

      expect(result.exitCode, 0);
      expect(result.stdout, contains('Official source run:'));
      expect(result.stdout, contains('sanad-dev run'));
      expect(await calls.exists(), isFalse);
      expect(
        await Link(
          '${userBin.path}${Platform.pathSeparator}sanad-dev',
        ).exists(),
        isFalse,
      );
    });
  }, skip: Platform.isWindows);

  test('Windows setup executes all stages with a user-scoped shim', () async {
    final executable = Platform.environment['SystemRoot'] == null
        ? 'powershell.exe'
        : '${Platform.environment['SystemRoot']}\\System32\\WindowsPowerShell\\v1.0\\powershell.exe';
    final result = await Process.run(
      executable,
      [
        '-NoProfile',
        '-ExecutionPolicy',
        'Bypass',
        '-File',
        '${fixture.path}${Platform.pathSeparator}scripts${Platform.pathSeparator}sanad-dev.ps1',
        'setup',
      ],
      workingDirectory: fixture.path,
      environment: {
        ...Platform.environment,
        'PATH': '${fakeBin.path};${Platform.environment['PATH']}',
        'LOCALAPPDATA': fixture.path,
      },
    );

    expect(result.exitCode, 0, reason: '${result.stdout}\n${result.stderr}');
    final invocations = await calls.readAsLines();
    expect(invocations.any((line) => line.contains('install 3.41.9')), isTrue);
    expect(
      invocations.any(
        (line) => line.contains(
          'release${Platform.pathSeparator}contract|dart pub get',
        ),
      ),
      isTrue,
    );
    expect(
      invocations.any(
        (line) => line.contains(
          'scripts${Platform.pathSeparator}sanad_dev|dart pub get',
        ),
      ),
      isTrue,
    );
    expect(
      invocations.any((line) => line.contains('agent|dart pub get')),
      isTrue,
    );
    expect(
      invocations.any((line) => line.contains('client|flutter pub get')),
      isTrue,
    );
    expect(
      invocations.any(
        (line) => line.contains('dart compile exe lib/sanad_dev_cli.dart -o'),
      ),
      isTrue,
    );
    final runtimeArtifacts =
        await Directory(
          '${fixture.path}${Platform.pathSeparator}.dart_tool${Platform.pathSeparator}sanad-dev',
        ).list().where((entity) {
          final name = entity.path.split(Platform.pathSeparator).last;
          return entity is File &&
              name.startsWith('sanad-dev-runtime-') &&
              name.endsWith('.exe');
        }).toList();
    expect(runtimeArtifacts, hasLength(1));
    final runtimeStamp = File(
      '${fixture.path}${Platform.pathSeparator}.dart_tool${Platform.pathSeparator}sanad-dev${Platform.pathSeparator}runtime-cli.stamp',
    );
    expect(runtimeStamp.existsSync(), isTrue);
    final expectedFingerprint = await runtimeStamp.readAsString();
    await runtimeStamp.writeAsString('stale-fingerprint');
    final installedShim = File(
      '${fixture.path}${Platform.pathSeparator}SanadDev${Platform.pathSeparator}bin${Platform.pathSeparator}sanad-dev.cmd',
    );
    await installedShim.writeAsString('@echo foreign checkout');
    await calls.writeAsString('');
    final reuseResult = await Process.run(
      executable,
      [
        '-NoProfile',
        '-ExecutionPolicy',
        'Bypass',
        '-File',
        '${fixture.path}${Platform.pathSeparator}scripts${Platform.pathSeparator}sanad-dev.ps1',
        'setup',
      ],
      workingDirectory: fixture.path,
      environment: {
        ...Platform.environment,
        'PATH': '${fakeBin.path};${Platform.environment['PATH']}',
        'LOCALAPPDATA': fixture.path,
      },
    );
    expect(
      reuseResult.exitCode,
      0,
      reason: '${reuseResult.stdout}\n${reuseResult.stderr}',
    );
    expect(await runtimeStamp.readAsString(), expectedFingerprint);
    // A ready runtime is never rebuilt, so the only stage a repeated `setup`
    // runs is the dictation preparation, which is always attempted.
    final reuseInvocations = await calls.readAsLines();
    expect(reuseInvocations, hasLength(1));
    expect(
      reuseInvocations.single,
      contains('agent|dart run tool/ensure_native_stt.dart'),
    );
    expect(installedShim.existsSync(), isTrue);
    expect(await installedShim.readAsString(), '@echo foreign checkout');
  }, skip: !Platform.isWindows, timeout: const Timeout(Duration(minutes: 2)));

  test('PowerShell bootstrap pins verified user-scoped artifacts', () async {
    final source = await File('../sanad-dev.ps1').readAsString();

    expect(source, contains("\$FvmVersion = '4.1.2'"));
    expect(source, contains('Get-FileHash -Algorithm SHA256'));
    expect(source, contains("[Environment]::SetEnvironmentVariable('Path'"));
    expect(source, contains("'User')"));
    expect(source, contains("\$command -in @('run', 'switch')"));
    expect(source, isNot(contains('Start-Process -Verb RunAs')));
  });
}
