import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sanad_dev/sanad_dev_cli.dart';

/// Real-client and bounded-fixture smoke for the T22a shard scratch.
///
/// Every shard runs in its own detached process group and its scratch is
/// disposed only after that group is proven gone, so a descendant that
/// outlives its parent cannot race the cleanup. A shard that throws still
/// disposes its owned root, and a failed cleanup fails the smoke.
///
/// Real mode (from the package directory):
///   fvm dart run test/support/t22a_scratch_smoke.dart \
///     --source ../.. --base "${TMPDIR:-/tmp}/smoke-<n>"
///
/// Fixture mode (bounded, no Flutter):
///   fvm dart run test/support/t22a_scratch_smoke.dart --fixture
const _inputs = [
  '.fvmrc',
  'client',
  'docs',
  'shared/client_identity',
  'release/contract',
  'shared/auth_lock',
  'shared/public_service_endpoints',
];

const _nativeAssetMarkers = [
  'native_assets',
  'native assets',
  'install_name_tool',
  'Failed to build native',
];

Future<List<String>> _listPartition(
  String sourceRoot,
  String clientDir,
  int index,
  int total,
) async {
  final script = p.join(
    sourceRoot,
    'scripts',
    'ci',
    'list_test_shard.sh',
  );
  final result = await Process.run(
    'bash',
    [script, '.', '$index', '$total'],
    workingDirectory: clientDir,
  );
  if (result.exitCode != 0) {
    throw StateError('listing failed: ${result.stderr}');
  }
  return result.stdout
      .toString()
      .split('\n')
      .map((line) => line.trim())
      .where((line) => line.isNotEmpty)
      .toList();
}

class _CommandResult {
  const _CommandResult({required this.exitCode, required this.output});

  final int exitCode;
  final String output;
}

/// Waits for the marker file the detached wrapper writes with the command's
/// exit status, because a detached process has no exit-code future.
Future<int> _waitForExitStatus(String statusFile) async {
  final deadline = DateTime.now().add(const Duration(minutes: 20));
  while (DateTime.now().isBefore(deadline)) {
    final file = File(statusFile);
    if (await file.exists()) {
      final text = (await file.readAsString()).trim();
      final code = int.tryParse(text);
      if (code != null) return code;
    }
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
  throw StateError('command exit status never appeared: $statusFile');
}

/// Waits until no process remains in [processGroupId], bounded.
Future<void> _waitForProcessGroupExit(
  int processGroupId, {
  Duration timeout = const Duration(seconds: 60),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (DateTime.now().isBefore(deadline)) {
    final probe = await Process.run('kill', ['-0', '-$processGroupId']);
    if (probe.exitCode != 0) return;
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
  throw StateError(
    'process group $processGroupId still has members after $timeout',
  );
}

/// Runs [command] as the leader of a fresh process group and returns only
/// after the whole group is gone.
///
/// The wrapper publishes its own pid as the group id: the pid returned by
/// [Process.start] for a detached process is not the group leader on macOS.
Future<_CommandResult> _runOwnedCommand({
  required List<String> command,
  required String workingDirectory,
  required String statusDir,
}) async {
  final stamp = DateTime.now().microsecondsSinceEpoch;
  final statusFile = p.join(statusDir, 'exit-$stamp.txt');
  final groupFile = p.join(statusDir, 'group-$stamp.txt');
  final process = await Process.start(
    'sh',
    [
      '-c',
      r'ps -o pgid= -p "$$" | tr -d " " > "$SANAD_SMOKE_GROUP"' '\n'
          r'"$@"' '\n'
          r'printf "%s" "$?" > "$SANAD_SMOKE_STATUS"',
      'sh',
      ...command,
    ],
    workingDirectory: workingDirectory,
    environment: {
      'SANAD_SMOKE_STATUS': statusFile,
      'SANAD_SMOKE_GROUP': groupFile,
    },
    mode: ProcessStartMode.detachedWithStdio,
  );
  final output = StringBuffer();
  final stdoutDone = process.stdout
      .transform(const SystemEncoding().decoder)
      .listen(output.write)
      .asFuture<void>();
  final stderrDone = process.stderr
      .transform(const SystemEncoding().decoder)
      .listen(output.write)
      .asFuture<void>();
  final exitCode = await _waitForExitStatus(statusFile);
  final processGroupId = int.parse(
    (await File(groupFile).readAsString()).trim(),
  );
  await _waitForProcessGroupExit(processGroupId);
  await Future.wait([
    stdoutDone,
    stderrDone,
  ]).timeout(const Duration(seconds: 5), onTimeout: () => const []);
  return _CommandResult(exitCode: exitCode, output: output.toString());
}

class _ShardRun {
  _ShardRun({
    required this.name,
    required this.root,
    required this.files,
    required this.jsonPath,
    required this.setupMs,
    required this.wallMs,
    required this.exitCode,
    required this.complete,
    required this.reportFailures,
    required this.nativeAssetErrors,
    required this.outputTail,
    this.error,
  });

  final String name;
  final TestShardScratch? root;
  final List<String> files;
  final String? jsonPath;
  final int setupMs;
  final int wallMs;
  final int exitCode;
  final bool complete;
  final List<String> reportFailures;
  final List<String> nativeAssetErrors;
  final String outputTail;
  final String? error;

  Map<String, Object?> toJson() => {
    'name': name,
    'root': root?.root,
    'files': files,
    'setupMs': setupMs,
    'wallMs': wallMs,
    'exitCode': exitCode,
    'reportComplete': complete,
    'reportFailures': reportFailures,
    'nativeAssetErrors': nativeAssetErrors,
    'copyOnWrite': root?.usedCopyOnWrite,
    'logicalDiskBytes': root?.diskBytes,
    'scratchSetupMs': root?.setupDuration.inMilliseconds,
    'outputTail': outputTail,
    if (error != null) 'error': error,
  };
}

Future<_ShardRun> _runShard({
  required String name,
  required String sourceRoot,
  required String scratchBase,
  required List<String> files,
}) async {
  final setupWatch = Stopwatch()..start();
  TestShardScratch? scratch;
  try {
    scratch = await TestShardScratch.prepare(
      sourceRoot: sourceRoot,
      scratchBase: scratchBase,
      label: 't22a-$name',
      relativeInputs: _inputs,
    );
    final clientDir = p.join(scratch.root, 'client');
    final pub = await _runOwnedCommand(
      command: ['fvm', 'flutter', 'pub', 'get'],
      workingDirectory: clientDir,
      statusDir: scratch.root,
    );
    if (pub.exitCode != 0) {
      throw StateError('pub get failed in $name: ${pub.output}');
    }
    final gen = await _runOwnedCommand(
      command: ['fvm', 'flutter', 'gen-l10n'],
      workingDirectory: clientDir,
      statusDir: scratch.root,
    );
    if (gen.exitCode != 0) {
      throw StateError('gen-l10n failed in $name: ${gen.output}');
    }
    setupWatch.stop();
    final jsonPath = p.join(scratch.root, 'report-$name.json');
    final watch = Stopwatch()..start();
    final run = await _runOwnedCommand(
      command: [
        'fvm',
        'flutter',
        'test',
        '--no-pub',
        '--concurrency',
        '2',
        '--file-reporter',
        'json:$jsonPath',
        ...files,
      ],
      workingDirectory: clientDir,
      statusDir: scratch.root,
    );
    watch.stop();
    final report = await readTestQueueJsonReporterReport(
      jsonPath,
      plannedFiles: files,
      workingDirectory: clientDir,
    );
    final lines = run.output
        .split('\n')
        .where((line) => line.isNotEmpty)
        .toList();
    return _ShardRun(
      name: name,
      root: scratch,
      files: files,
      jsonPath: jsonPath,
      setupMs: setupWatch.elapsedMilliseconds,
      wallMs: watch.elapsedMilliseconds,
      exitCode: run.exitCode,
      complete: report.complete,
      reportFailures: report.failures,
      nativeAssetErrors: [
        for (final marker in _nativeAssetMarkers)
          if (run.output.toLowerCase().contains(marker.toLowerCase())) marker,
      ],
      outputTail: lines
          .skip(lines.length > 25 ? lines.length - 25 : 0)
          .join('\n'),
    );
  } on Object catch (error) {
    setupWatch.stop();
    return _ShardRun(
      name: name,
      root: scratch,
      files: files,
      jsonPath: null,
      setupMs: setupWatch.elapsedMilliseconds,
      wallMs: 0,
      exitCode: -1,
      complete: false,
      reportFailures: const [],
      nativeAssetErrors: const [],
      outputTail: '',
      error: '$error',
    );
  }
}

/// Bounded fixture: a parent shell exits immediately while its descendant,
/// with closed streams, writes after a short sleep. The owned command must
/// not return before that descendant is gone, so the write lands before the
/// scratch is disposed.
Future<void> _runFixture(String sourceRoot, String smokeBase) async {
  final scratch = await TestShardScratch.prepare(
    sourceRoot: sourceRoot,
    scratchBase: smokeBase,
    label: 't22a-fixture',
    relativeInputs: const ['AGENTS.md'],
  );
  final marker = p.join(scratch.root, 'descendant.txt');
  final script = p.join(scratch.root, 'spawn-descendant.sh');
  await File(script).writeAsString(
    '#!/bin/sh\n'
    '( sleep 1; printf "descendant\\n" > "\$1" ) >/dev/null 2>&1 &\n'
    'exit 0\n',
  );
  final result = await _runOwnedCommand(
    command: ['sh', script, marker],
    workingDirectory: scratch.root,
    statusDir: scratch.root,
  );
  final descendantFinished = await File(marker).exists();
  final disposed = await scratch.dispose();
  final leftover = await Directory(scratch.root).exists();
  stdout.writeln(
    const JsonEncoder.withIndent('  ').convert({
      'fixture': true,
      'exitCode': result.exitCode,
      'descendantFinishedBeforeDispose': descendantFinished,
      'cleanupSucceeded': disposed,
      'leftover': leftover,
    }),
  );
  final failed = result.exitCode != 0 || !descendantFinished || !disposed ||
      leftover;
  exit(failed ? 1 : 0);
}

Future<void> main(List<String> args) async {
  var fixture = false;
  var sourceRoot = Directory.current.path;
  String? base;
  String? evidencePath;
  for (var index = 0; index < args.length; index++) {
    final arg = args[index];
    if (arg == '--fixture') {
      fixture = true;
    } else if (arg == '--source') {
      sourceRoot = p.absolute(args[++index]);
    } else if (arg == '--base') {
      base = p.absolute(args[++index]);
    } else if (arg == '--evidence') {
      evidencePath = p.absolute(args[++index]);
    } else {
      throw FormatException('unknown argument: $arg');
    }
  }
  final smokeBase =
      base ??
      p.join(
        Directory.systemTemp.path,
        't22a-smoke-${DateTime.now().microsecondsSinceEpoch}',
      );
  if (fixture) {
    await _runFixture(sourceRoot, smokeBase);
    return;
  }
  final clientDir = p.join(sourceRoot, 'client');
  final first = (await _listPartition(
    sourceRoot,
    clientDir,
    0,
    2,
  )).take(2).toList();
  final second = (await _listPartition(
    sourceRoot,
    clientDir,
    1,
    2,
  )).take(2).toList();
  stdout.writeln('smoke base: $smokeBase');
  stdout.writeln('shard A files: $first');
  stdout.writeln('shard B files: $second');
  final started = DateTime.now();
  final results = await Future.wait([
    _runShard(
      name: 'a',
      sourceRoot: sourceRoot,
      scratchBase: smokeBase,
      files: first,
    ),
    _runShard(
      name: 'b',
      sourceRoot: sourceRoot,
      scratchBase: smokeBase,
      files: second,
    ),
  ]);
  final totalMs = DateTime.now().difference(started).inMilliseconds;
  var failed = false;
  for (final result in results) {
    if (result.error != null ||
        result.exitCode != 0 ||
        !result.complete ||
        result.reportFailures.isNotEmpty ||
        result.nativeAssetErrors.isNotEmpty) {
      failed = true;
    }
  }
  final diskListing = await Process.run('du', ['-sk', smokeBase]);
  var cleanupSucceeded = true;
  for (final result in results) {
    final root = result.root;
    if (root == null) continue;
    cleanupSucceeded = await root.dispose() && cleanupSucceeded;
  }
  final leftovers = await Directory(smokeBase).exists()
      ? [
          await for (final entity in Directory(smokeBase).list())
            p.basename(entity.path),
        ]
      : const <String>[];
  if (!cleanupSucceeded || leftovers.isNotEmpty) failed = true;
  final evidence = {
    'smokeBase': smokeBase,
    'totalWallMs': totalMs,
    'duKb': diskListing.stdout.toString().trim(),
    'cleanupSucceeded': cleanupSucceeded,
    'leftovers': leftovers,
    'shards': [for (final result in results) result.toJson()],
  };
  final encoded = const JsonEncoder.withIndent('  ').convert(evidence);
  if (evidencePath != null) {
    await Directory(p.dirname(evidencePath)).create(recursive: true);
    await File(evidencePath).writeAsString(encoded);
  }
  stdout.writeln(encoded);
  stdout.writeln(
    'cleanup: ${cleanupSucceeded ? 'owned roots removed' : 'FAILED'}',
  );
  exit(failed ? 1 : 0);
}
