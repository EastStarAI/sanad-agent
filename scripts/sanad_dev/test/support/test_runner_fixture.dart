import 'dart:io';

import 'package:path/path.dart' as p;

/// Isolated HOME, workspace packages, and fake `fvm` for test runner probes.
///
/// Every `fvm` call records its working directory, product, and arguments, then
/// runs the shell script named by [fakeTestScript] instead of a real test
/// suite. A call that asks FVM to run the sanad-dev CLI itself (`dart run
/// <cli>`) re-executes the real CLI through Dart so wrapper probes reach the
/// production code path.
class SharedTestRunnerFixture {
  SharedTestRunnerFixture();

  late Directory root;
  late Directory home;
  late Directory fakeBin;
  late Directory workspace;
  late File callsFile;
  late File fakeTestScript;

  String get stateRoot => p.join(home.path, '.sanad', 'dev', 'test-runner');
  String get settingsPath => p.join(stateRoot, 'settings.json');

  String get fvmPath => p.join(fakeBin.path, 'fvm');
  String get dartExecutable => Platform.resolvedExecutable;
  String get cliPath => p.normalize(
    p.join(Directory.current.path, 'lib', 'sanad_dev_cli.dart'),
  );
  String get repoWrapperSource => p.normalize(
    p.join(Directory.current.path, '..', 'sanad-dev'),
  );

  Future<void> setUp() async {
    root = await Directory.systemTemp.createTemp('sanad-test-runner-');
    home = Directory(p.join(root.path, 'home'))..createSync(recursive: true);
    fakeBin = Directory(p.join(root.path, 'bin'))..createSync(recursive: true);
    workspace = Directory(p.join(root.path, 'workspace'));
    for (final package in const [
      'client',
      'agent',
      'scripts/sanad_dev',
      'scripts/workflow_guards',
      'release/contract',
      'shared/widgets',
      'other',
    ]) {
      final dir = Directory(p.join(workspace.path, package))
        ..createSync(recursive: true);
      Directory(p.join(dir.path, 'lib')).createSync();
      Directory(p.join(dir.path, 'test')).createSync();
      await File(p.join(dir.path, 'pubspec.yaml')).writeAsString('name: x\n');
    }
    callsFile = File(p.join(root.path, 'fvm-calls.log'));
    fakeTestScript = File(p.join(root.path, 'fake_test.sh'));
    await fakeTestScript.writeAsString('''
#!/bin/sh
printf 'line-1\\nline-2\\nline-3\\nline-4\\nline-5\\nline-6\\n'
printf 'stderr-line\\n' >&2
exit 0
''');
    final fvm = File(fvmPath);
    await fvm.writeAsString('''
#!/bin/sh
product="\$1"
shift
if [ "\$product" = dart ] && [ "\${1:-}" = run ]; then
  shift
fi
case "\${1:-}" in
  *sanad_dev_cli.dart)
    cli="\$1"
    shift
    exec "${Platform.resolvedExecutable}" "\$cli" "\$@"
    ;;
esac
printf '%s|%s|%s\\n' "\$PWD" "\$product" "\$*" >> "${callsFile.path}"
exec /bin/sh "${fakeTestScript.path}" "\$@"
''');
    await Process.run('chmod', ['+x', fvm.path]);
  }

  Future<void> tearDown() async {
    try {
      if (await root.exists()) await root.delete(recursive: true);
    } on Object {
      // Best-effort cleanup of a test-owned fixture.
    }
  }

  /// Capacity injected into every CLI run unless a test overrides it.
  ///
  /// The holder runs in a subprocess, so it cannot receive an in-process fake
  /// reading; a fixed eight-core idle machine keeps admission tests independent
  /// of the load of the machine running them. Tests that exercise denial pass
  /// their own smaller value.
  static const String defaultCapacity = '8,0.5,8589934592,17179869184,0';

  Map<String, String> environment({String? extraPath}) => {
    ...Platform.environment,
    'HOME': home.path,
    'PATH': [
      fakeBin.path,
      if (extraPath != null) extraPath,
      Platform.environment['PATH'] ?? '',
    ].join(':'),
    'SANAD_DEV_FVM_BIN': fvmPath,
    'SANAD_DEV_TEST_RUNNER_CAPACITY': defaultCapacity,
  };

  Future<ProcessResult> runCli(
    List<String> args, {
    required String callerDirectory,
    Map<String, String>? environment,
    Duration? timeout,
  }) async {
    final process = await Process.start(
      dartExecutable,
      [cliPath, ...args],
      workingDirectory: callerDirectory,
      environment: {
        ...this.environment(),
        ...?environment,
        'SANAD_DEV_CALLER_DIR': callerDirectory,
      },
    );
    return _collect(process, timeout);
  }

  /// Runs the repository's POSIX wrapper from [callerDirectory] on PATH.
  Future<ProcessResult> runWrapper(
    List<String> args, {
    required String wrapperPath,
    required String callerDirectory,
    Map<String, String>? environment,
  }) async {
    final process = await Process.start(
      wrapperPath,
      args,
      workingDirectory: callerDirectory,
      environment: {
        ...this.environment(),
        ...?environment,
      },
    );
    return _collect(process, null);
  }

  Future<ProcessResult> _collect(Process process, Duration? timeout) async {
    final out = process.stdout.transform(const SystemEncoding().decoder).join();
    final err = process.stderr.transform(const SystemEncoding().decoder).join();
    final exitCode = timeout == null
        ? await process.exitCode
        : await process.exitCode.timeout(timeout);
    return ProcessResult(0, exitCode, await out, await err);
  }

  Future<List<String>> calls() async {
    if (!await callsFile.exists()) return const [];
    return callsFile.readAsLines();
  }
}
