import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sanad_dev/sanad_dev_cli.dart';

/// Real-client and bounded-fixture smoke for the T22a shard scratch.
///
/// Every shard runs in its own detached process group. Ownership of that group
/// is recorded before the command's exit status is awaited, a failed command
/// status is kept separate from an unknown drain, and a scratch root is
/// disposed only after the group is proven gone. When the drain cannot be
/// proven the smoke fails and preserves the root for recovery instead of
/// deleting it under a live descendant.
///
/// Real mode (from the package directory):
///   fvm dart run test/support/t22a_scratch_smoke.dart \
///     --source ../.. --base "${TMPDIR:-/tmp}/smoke-<n>"
///
/// Fixture modes (bounded, no Flutter):
///   fvm dart run test/support/t22a_scratch_smoke.dart --fixture
///   fvm dart run test/support/t22a_scratch_smoke.dart --fixture-failure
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
  final script = p.join(sourceRoot, 'scripts', 'ci', 'list_test_shard.sh');
  final result = await Process.run('bash', [
    script,
    '.',
    '$index',
    '$total',
  ], workingDirectory: clientDir);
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
  const _CommandResult({
    required this.exitCode,
    required this.drained,
    required this.processGroupId,
    required this.output,
    this.error,
  });

  /// Null when the command never reported an exit status.
  final int? exitCode;

  /// True only when the whole owned process group is proven gone.
  final bool drained;
  final int? processGroupId;
  final String output;
  final String? error;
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

/// Reads the process group of the detached wrapper, bounded.
///
/// The wrapper publishes its own group id; while it is still alive the kernel's
/// answer for its pid is used as a fallback. Returns null when the wrapper is
/// gone without ever publishing a group, so the caller reports an unknown
/// drain instead of assuming absence.
Future<int?> _readProcessGroup(String groupFile, int wrapperPid) async {
  final deadline = DateTime.now().add(const Duration(seconds: 10));
  while (DateTime.now().isBefore(deadline)) {
    final file = File(groupFile);
    if (await file.exists()) {
      final published = int.tryParse((await file.readAsString()).trim());
      if (published != null) return published;
    }
    final probe = await Process.run('ps', ['-o', 'pgid=', '-p', '$wrapperPid']);
    final fromPid = int.tryParse(probe.stdout.toString().trim());
    if (fromPid != null) return fromPid;
    if (probe.exitCode == 1 && probe.stdout.toString().trim().isEmpty) {
      return null;
    }
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
  return null;
}

/// Waits until no process remains in [processGroupId], bounded.
///
/// Only a ps result with no members and no error proves absence: a nonzero
/// probe that reports an error is an unknown drain, never an empty group.
Future<void> _waitForProcessGroupExit(
  int processGroupId, {
  Duration timeout = const Duration(seconds: 60),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (DateTime.now().isBefore(deadline)) {
    final probe = await Process.run('ps', [
      '-o',
      'pid=',
      '-g',
      '$processGroupId',
    ]);
    final members = probe.stdout.toString().trim();
    if (members.isEmpty) {
      if (probe.exitCode <= 1 && probe.stderr.toString().trim().isEmpty) {
        return;
      }
      throw StateError(
        'cannot inspect process group $processGroupId: ${probe.stderr}',
      );
    }
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
  throw StateError(
    'process group $processGroupId still has members after $timeout',
  );
}

/// Runs [command] as the leader of a fresh process group and drains it.
///
/// The wrapper publishes its own pid as the group id: the pid returned by
/// [Process.start] for a detached process is not the group leader on macOS.
/// Ownership is recorded before the exit status is awaited, so a command that
/// never reports a status can still be drained; [drained] stays false when the
/// group cannot be identified or does not exit within [drainTimeout].
Future<_CommandResult> _runOwnedCommand({
  required List<String> command,
  required String workingDirectory,
  required String statusDir,
  Duration drainTimeout = const Duration(seconds: 60),
}) async {
  final stamp = DateTime.now().microsecondsSinceEpoch;
  final statusFile = p.join(statusDir, 'exit-$stamp.txt');
  final groupFile = p.join(statusDir, 'group-$stamp.txt');
  final process = await Process.start(
    'sh',
    [
      '-c',
      r'ps -o pgid= -p "$$" | tr -d " " > "$SANAD_SMOKE_GROUP"'
          '\n'
          r'"$@"'
          '\n'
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
  final wrapperPid = process.pid;
  final output = StringBuffer();
  final stdoutDone = process.stdout
      .transform(const SystemEncoding().decoder)
      .listen(output.write)
      .asFuture<void>();
  final stderrDone = process.stderr
      .transform(const SystemEncoding().decoder)
      .listen(output.write)
      .asFuture<void>();
  var error = <String>[];
  final processGroupId = await _readProcessGroup(groupFile, wrapperPid);
  if (processGroupId == null) {
    error.add('process group unknown for wrapper $wrapperPid');
  }
  int? exitCode;
  try {
    exitCode = await _waitForExitStatus(statusFile);
  } on Object catch (failure) {
    error.add('$failure');
  }
  var drained = false;
  if (processGroupId != null) {
    try {
      await _waitForProcessGroupExit(processGroupId, timeout: drainTimeout);
      drained = true;
    } on Object catch (failure) {
      error.add('$failure');
    }
  }
  await Future.wait([
    stdoutDone,
    stderrDone,
  ]).timeout(const Duration(seconds: 5), onTimeout: () => const []);
  return _CommandResult(
    exitCode: exitCode,
    drained: drained,
    processGroupId: processGroupId,
    output: output.toString(),
    error: error.isEmpty ? null : error.join('; '),
  );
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
    required this.drainProven,
    this.error,
  });

  final String name;
  final TestShardScratch? root;
  final List<String> files;
  final String? jsonPath;
  final int setupMs;
  final int wallMs;

  /// Null when the test command never reported an exit status.
  final int? exitCode;
  final bool complete;
  final List<String> reportFailures;
  final List<String> nativeAssetErrors;
  final String outputTail;

  /// True only when every command of this shard was proven drained, so the
  /// owned root may be disposed.
  final bool drainProven;
  final String? error;

  Map<String, Object?> toJson() => {
    'name': name,
    'root': root?.root,
    'files': files,
    'setupMs': setupMs,
    'wallMs': wallMs,
    'exitCode': exitCode,
    'drainProven': drainProven,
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
  var drainProven = true;
  try {
    scratch = await TestShardScratch.prepare(
      sourceRoot: sourceRoot,
      scratchBase: scratchBase,
      label: 't22a-$name',
      relativeInputs: _inputs,
    );
    final root = scratch.root;
    final clientDir = p.join(root, 'client');
    Future<_CommandResult> run(
      List<String> command, {
      required String workingDirectory,
    }) async {
      final result = await _runOwnedCommand(
        command: command,
        workingDirectory: workingDirectory,
        statusDir: root,
      );
      if (!result.drained) drainProven = false;
      return result;
    }

    final pub = await run([
      'fvm',
      'flutter',
      'pub',
      'get',
    ], workingDirectory: clientDir);
    if (!pub.drained) {
      throw StateError('pub get not drained in $name: ${pub.error}');
    }
    if (pub.exitCode != 0) {
      throw StateError('pub get failed in $name: ${pub.output}');
    }
    final gen = await run([
      'fvm',
      'flutter',
      'gen-l10n',
    ], workingDirectory: clientDir);
    if (!gen.drained) {
      throw StateError('gen-l10n not drained in $name: ${gen.error}');
    }
    if (gen.exitCode != 0) {
      throw StateError('gen-l10n failed in $name: ${gen.output}');
    }
    setupWatch.stop();
    final jsonPath = p.join(root, 'report-$name.json');
    final watch = Stopwatch()..start();
    final test = await run([
      'fvm',
      'flutter',
      'test',
      '--no-pub',
      '--concurrency',
      '2',
      '--file-reporter',
      'json:$jsonPath',
      ...files,
    ], workingDirectory: clientDir);
    if (!test.drained) {
      throw StateError('test not drained in $name: ${test.error}');
    }
    watch.stop();
    final report = await readTestQueueJsonReporterReport(
      jsonPath,
      plannedFiles: files,
      workingDirectory: clientDir,
    );
    final lines = test.output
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
      exitCode: test.exitCode,
      complete: report.complete,
      reportFailures: report.failures,
      nativeAssetErrors: [
        for (final marker in _nativeAssetMarkers)
          if (test.output.toLowerCase().contains(marker.toLowerCase())) marker,
      ],
      outputTail: lines
          .skip(lines.length > 25 ? lines.length - 25 : 0)
          .join('\n'),
      drainProven: drainProven,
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
      exitCode: null,
      complete: false,
      reportFailures: const [],
      nativeAssetErrors: const [],
      outputTail: '',
      drainProven: drainProven,
      error: '$error',
    );
  }
}

/// Bounded success fixture: a parent shell exits immediately while its
/// descendant, with closed streams, writes after a short sleep. The owned
/// command must not return before that descendant is gone, so the write lands
/// before the scratch is disposed.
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
  final disposed = result.drained && await scratch.dispose();
  final leftover = await Directory(scratch.root).exists();
  stdout.writeln(
    const JsonEncoder.withIndent('  ').convert({
      'fixture': 'descendant',
      'exitCode': result.exitCode,
      'drained': result.drained,
      'descendantFinishedBeforeDispose': descendantFinished,
      'cleanupSucceeded': disposed,
      'leftover': leftover,
    }),
  );
  final failed =
      result.exitCode != 0 ||
      !result.drained ||
      !descendantFinished ||
      !disposed ||
      leftover;
  exit(failed ? 1 : 0);
}

/// Bounded failure fixture: a descendant outlives a short drain timeout with
/// closed streams, so the drain cannot be proven and the root must be
/// preserved. The fixture then kills the group and removes the root itself,
/// reporting that the preservation happened first.
Future<void> _runFailureFixture(String sourceRoot, String smokeBase) async {
  final scratch = await TestShardScratch.prepare(
    sourceRoot: sourceRoot,
    scratchBase: smokeBase,
    label: 't22a-fixture-failure',
    relativeInputs: const ['AGENTS.md'],
  );
  final script = p.join(scratch.root, 'spawn-lingering.sh');
  await File(script).writeAsString(
    '#!/bin/sh\n'
    '( sleep 5 ) >/dev/null 2>&1 &\n'
    'exit 0\n',
  );
  final result = await _runOwnedCommand(
    command: ['sh', script],
    workingDirectory: scratch.root,
    statusDir: scratch.root,
    drainTimeout: const Duration(milliseconds: 500),
  );
  final preserved = !result.drained;
  final group = result.processGroupId;
  if (group != null) {
    await Process.run('kill', ['-KILL', '-$group']);
    try {
      await _waitForProcessGroupExit(
        group,
        timeout: const Duration(seconds: 10),
      );
    } on Object {
      // The recovery report below still records whatever is left.
    }
  }
  final disposed = await scratch.dispose();
  final leftover = await Directory(scratch.root).exists();
  stdout.writeln(
    const JsonEncoder.withIndent('  ').convert({
      'fixture': 'failure',
      'exitCode': result.exitCode,
      'drained': result.drained,
      'preservedBeforeRecovery': preserved,
      'recoveredCleanup': disposed,
      'leftover': leftover,
    }),
  );
  exit(preserved && disposed && !leftover ? 0 : 1);
}

Future<void> main(List<String> args) async {
  var fixture = false;
  var failureFixture = false;
  var sourceRoot = Directory.current.path;
  String? base;
  String? evidencePath;
  for (var index = 0; index < args.length; index++) {
    final arg = args[index];
    if (arg == '--fixture') {
      fixture = true;
    } else if (arg == '--fixture-failure') {
      failureFixture = true;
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
  if (failureFixture) {
    await _runFailureFixture(sourceRoot, smokeBase);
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
        !result.drainProven ||
        !result.complete ||
        result.reportFailures.isNotEmpty ||
        result.nativeAssetErrors.isNotEmpty) {
      failed = true;
    }
  }
  final diskListing = await Process.run('du', ['-sk', smokeBase]);
  var cleanupSucceeded = true;
  final preserved = <String>[];
  for (final result in results) {
    final root = result.root;
    if (root == null) continue;
    if (!result.drainProven) {
      // Never delete under a process group that may still be writing.
      preserved.add(root.root);
      continue;
    }
    cleanupSucceeded = await root.dispose() && cleanupSucceeded;
  }
  final leftovers = await Directory(smokeBase).exists()
      ? [
          await for (final entity in Directory(smokeBase).list())
            p.basename(entity.path),
        ]
      : const <String>[];
  if (!cleanupSucceeded || preserved.isNotEmpty || leftovers.isNotEmpty) {
    failed = true;
  }
  final evidence = {
    'smokeBase': smokeBase,
    'totalWallMs': totalMs,
    'duKb': diskListing.stdout.toString().trim(),
    'cleanupSucceeded': cleanupSucceeded,
    'preservedRoots': preserved,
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
    'cleanup: '
    '${cleanupSucceeded && preserved.isEmpty ? 'owned roots removed' : 'FAILED'}',
  );
  exit(failed ? 1 : 0);
}
