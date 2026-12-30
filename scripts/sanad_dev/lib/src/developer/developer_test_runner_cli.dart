part of '../../sanad_dev_cli.dart';

/// Handles the holder and test entry points before normal CLI parsing.
Future<bool> dispatchSanadDevTestRunnerEntry(List<String> args) async {
  if (args.isEmpty) return false;
  if (args.first == sharedTestRunnerHolderArgument) {
    exit(await runSharedTestRunnerHolderCommand(args.sublist(1)));
  }
  if (args.first == testAdmissionGroupLeaderArgument) {
    exit(await runTestAdmissionGroupLeaderCommand(args.sublist(1)));
  }
  if (args.first != 'test') return false;
  await handleSanadDevTestRunnerCommand(args.sublist(1));
  return true;
}

String printSharedTestRunnerUsage() => '''
Usage: sanad-dev test [--] <test args...>
       sanad-dev test --queue [on|off] [--limit N]

Runs one focused test in the caller's worktree through FVM.
  client/              -> fvm flutter test
  agent/, scripts/sanad_dev/, scripts/workflow_guards/,
  release/contract/, shared/*/ -> fvm dart test

Settings are machine-local under ~/.sanad/dev/test-runner/ (unset resolves to
queue off) and may change only while no runner-managed workload is running.
Runner options are never accepted on a test invocation; use -- before test
arguments that look like runner options.

POSIX-only (macOS/Linux).
''';

/// Dispatches `sanad-dev test` before Home inference or runtime discovery.
Future<bool> dispatchSanadDevTestRunnerCommand(
  SanadDevCliInvocation parsed,
  List<String> args,
) async {
  if (parsed.command != 'test') return false;
  await handleSanadDevTestRunnerCommand(
    args.length > 1 ? args.sublist(1) : const [],
  );
  return true;
}

Future<void> handleSanadDevTestRunnerCommand(List<String> args) async {
  try {
    final parsed = parseSharedTestRunnerArguments(args);
    if (parsed.help) {
      stdout.write(printSharedTestRunnerUsage());
      return;
    }
    final root = resolveSharedTestRunnerRoot(Platform.environment);
    switch (parsed.kind) {
      case SharedTestRunnerCommandKind.usage:
        stdout.write(printSharedTestRunnerUsage());
        return;
      case SharedTestRunnerCommandKind.settings:
        await _handleSharedTestRunnerSettings(root, parsed);
      case SharedTestRunnerCommandKind.run:
        await _handleSharedTestRunnerRun(root, parsed);
    }
  } on SharedTestRunnerException catch (error) {
    stderr.writeln(error.message);
    exitCode = error.exitStatus;
  }
}

Future<void> _handleSharedTestRunnerSettings(
  SharedTestRunnerRoot root,
  SharedTestRunnerArguments parsed,
) async {
  await withSharedTestRunnerCoordinationLock(root, () async {
    final current = await readSharedTestRunnerSettings(root);
    if (parsed.printOnly) {
      final held = await sharedTestRunnerHeldSlots(root, current.limit);
      stdout.writeln('queue: ${current.queueOn ? 'on' : 'off'}');
      stdout.writeln('limit: ${current.limit}');
      stdout.writeln('state: ${root.directory}');
      stdout.writeln('busy: ${held.length}/${current.limit}');
      return;
    }
    final held = await sharedTestRunnerHeldSlots(root, current.limit);
    if (held.isNotEmpty) {
      throw SharedTestRunnerException(
        'Shared test runner settings cannot change while '
        '${held.length} runner-managed workload(s) hold a slot; wait until idle.',
        exitStatus: sharedTestRunnerBusyExit,
      );
    }
    final next = current.copyWith(queueOn: parsed.queueOn, limit: parsed.limit);
    await writeSharedTestRunnerSettings(root, next);
    stdout.writeln(
      'Shared test runner settings: queue ${next.queueOn ? 'on' : 'off'}, '
      'limit ${next.limit}',
    );
  });
}

String _sharedTestRunnerRunId(DateTime now) {
  final stamp = now.toUtc().millisecondsSinceEpoch;
  final random = Random.secure().nextInt(0x100000).toRadixString(16);
  return '$stamp-${pid}-$random';
}

Future<void> _handleSharedTestRunnerRun(
  SharedTestRunnerRoot root,
  SharedTestRunnerArguments parsed,
) async {
  await prepareSharedTestRunnerRoot(root);
  final workspaceResult = await _sharedTestRunnerGit(_callerDirectory, [
    'rev-parse',
    '--show-toplevel',
  ]);
  if (workspaceResult.exitCode != 0) {
    throw const SharedTestRunnerException(
      'sanad-dev test must run inside a Git repository.',
      exitStatus: sharedTestRunnerUnsupportedExit,
    );
  }
  final workspaceRoot = workspaceResult.stdout.toString().trim();
  final package = resolveSharedTestRunnerPackage(
    callerDirectory: _callerDirectory,
    workspaceRoot: workspaceRoot,
  );
  final fvm = resolveSharedTestRunnerFvm(
    environment: Platform.environment,
    isExecutable: _sharedTestRunnerIsExecutable,
  );
  if (fvm == null) {
    throw const SharedTestRunnerException(
      'FVM is not available. Run: sanad-dev install',
      exitStatus: sharedTestRunnerUnsupportedExit,
    );
  }
  final runId = _sharedTestRunnerRunId(DateTime.now());
  final logPath = root.logPathFor(runId);
  final statusPath = root.statusPathFor(runId);
  final requestPath = root.requestPathFor(runId);
  final request = SharedTestRunnerRequest(
    rootDirectory: root.directory,
    packageDirectory: package.directory,
    packageKind: package.kind,
    flutter: package.flutter,
    fvm: fvm,
    testArguments: parsed.testArguments,
    logPath: logPath,
    statusPath: statusPath,
    runId: runId,
  );
  try {
    await secureRuntimeAtomicWrite(
      root.directory,
      requestPath,
      '${jsonEncode(request.toJson())}\n',
    );
  } on SecureRuntimeFileException catch (error) {
    throw SharedTestRunnerException(
      'Could not write the shared test runner request: ${error.code}',
      exitStatus: sharedTestRunnerStateErrorExit,
    );
  }
  try {
    await pruneSharedTestRunnerActiveFiles(root);
  } on Object {
    // Stale active artifacts are diagnostic only.
  }
  final int holderPid;
  try {
    holderPid = await startSharedTestRunnerHolderProcess(requestPath);
  } on ProcessException catch (error) {
    throw SharedTestRunnerException(
      'Could not start the shared test runner holder: ${error.message}',
      exitStatus: sharedTestRunnerStateErrorExit,
    );
  }

  String? announcedWait;
  SharedTestRunnerStatus? last;
  var statusStamp = '';
  final clock = Stopwatch()..start();
  var probeAt = Duration.zero;
  var rereadAt = Duration.zero;
  while (true) {
    final elapsed = clock.elapsed;
    final forced = elapsed >= rereadAt;
    if (forced) rereadAt = elapsed + const Duration(seconds: 5);
    final observed = readChangedSharedTestRunnerStatus(
      statusPath,
      statusStamp,
      force: forced,
    );
    statusStamp = observed.stamp;
    final status = observed.status;
    if (status != null) {
      last = status;
      final waitReason = status.message ?? '';
      if (status.state == 'waiting' && waitReason != announcedWait) {
        announcedWait = waitReason;
        stdout.writeln(_sharedTestRunnerWaitLine(status));
      }
      if (status.state == 'done') {
        await _reportSharedTestRunnerDone(status, logPath);
        exitCode = status.exit ?? sharedTestRunnerStateErrorExit;
        return;
      }
    }
    if (elapsed >= probeAt) {
      probeAt = elapsed + const Duration(seconds: 1);
      if (!sharedTestRunnerProcessAlive(holderPid)) {
        final finalStatus = readSharedTestRunnerStatusSync(statusPath);
        if (finalStatus != null && finalStatus.state == 'done') {
          await _reportSharedTestRunnerDone(finalStatus, logPath);
          exitCode = finalStatus.exit ?? sharedTestRunnerStateErrorExit;
          return;
        }
        throw SharedTestRunnerException(
          'Shared test runner holder exited before reporting a result.'
          '${last?.failure != null ? ' ${last!.failure}' : ''}',
          exitStatus: sharedTestRunnerStateErrorExit,
        );
      }
    }
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
}

Future<ProcessResult> _sharedTestRunnerGit(
  String directory,
  List<String> arguments,
) async {
  try {
    final count = _sharedTestRunnerGitConfigCount(
      Platform.environment['GIT_CONFIG_COUNT'],
    );
    return await Process.run(
      'git',
      ['-C', directory, ...arguments],
      environment: {'GIT_CONFIG_COUNT': '$count'},
    );
  } on ProcessException {
    throw const SharedTestRunnerException(
      'Git is not installed or could not be found in your PATH.',
      exitStatus: sharedTestRunnerUnsupportedExit,
    );
  }
}
