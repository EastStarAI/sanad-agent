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

/// One bounded wait line naming the phase, elapsed, limit and reason.
String _sharedTestRunnerWaitLine({
  required SharedTestRunnerStatus status,
  required Duration elapsed,
}) {
  final clock = _formatAdmissionElapsed(elapsed);
  final reason = status.message;
  if (reason == null || reason.isEmpty) {
    return 'test queue: waiting for a slot $clock '
        '(busy ${status.busy}/${status.limit}, limit ${status.limit})';
  }
  return 'test queue: waiting for admission $clock of '
      '${_formatAdmissionElapsed(testQueueAdmissionWaitLimit)}: $reason';
}

/// Prints wait notices for one focused test invocation.
///
/// A notice appears when the wait reason changes and then at most once per
/// admission notice interval, so a long admission wait stays visible without
/// flooding the terminal. The elapsed clock is per phase: a slot wait and an
/// admission wait each start their own, and the admission notice names the
/// documented 10-minute bound.
class SharedTestRunnerWaitReporter {
  SharedTestRunnerWaitReporter({required this.write, DateTime Function()? now})
    : _now = now ?? DateTime.now;

  final void Function(String line) write;
  final DateTime Function() _now;

  DateTime? _phaseStarted;
  String? _lastReason;
  Duration _lastNoticeAt = Duration.zero;

  /// Observes one polled status and prints only when a notice is due.
  void observe(SharedTestRunnerStatus status) {
    if (status.state != 'waiting') {
      _phaseStarted = null;
      _lastReason = null;
      _lastNoticeAt = Duration.zero;
      return;
    }
    final now = _now();
    final reason = status.message;
    final started = _phaseStarted;
    // A new phase (slot wait, then admission) restarts the elapsed clock.
    if (started == null || (reason != null) != (_lastReason != null)) {
      _phaseStarted = now;
      _lastReason = reason;
      _lastNoticeAt = Duration.zero;
      write(_sharedTestRunnerWaitLine(status: status, elapsed: Duration.zero));
      return;
    }
    final elapsed = now.difference(started);
    final reasonChanged = reason != _lastReason;
    final due = elapsed - _lastNoticeAt >= testQueueAdmissionNoticeInterval;
    if (!reasonChanged && !due) return;
    _lastReason = reason;
    _lastNoticeAt = elapsed;
    write(_sharedTestRunnerWaitLine(status: status, elapsed: elapsed));
  }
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

  SharedTestRunnerStatus? last;
  final waitReporter = SharedTestRunnerWaitReporter(write: stdout.writeln);
  while (true) {
    final status = readSharedTestRunnerStatusSync(statusPath);
    if (status != null) {
      last = status;
      waitReporter.observe(status);
      if (status.state == 'done') {
        await _reportSharedTestRunnerDone(status, logPath, runId);
        exitCode = status.exit ?? sharedTestRunnerStateErrorExit;
        return;
      }
    }
    if (!sharedTestRunnerProcessAlive(holderPid)) {
      final finalStatus = readSharedTestRunnerStatusSync(statusPath);
      if (finalStatus != null && finalStatus.state == 'done') {
        await _reportSharedTestRunnerDone(finalStatus, logPath, runId);
        exitCode = finalStatus.exit ?? sharedTestRunnerStateErrorExit;
        return;
      }
      throw SharedTestRunnerException(
        'Shared test runner holder exited before reporting a result.'
        '${last?.failure != null ? ' ${last!.failure}' : ''}',
        exitStatus: sharedTestRunnerStateErrorExit,
      );
    }
    await Future<void>.delayed(const Duration(milliseconds: 50));
  }
}

Future<void> _reportSharedTestRunnerDone(
  SharedTestRunnerStatus status,
  String logPath,
  String runId,
) async {
  final tail = await readSharedTestRunnerLogTail(logPath);
  for (final line in tail) {
    stdout.writeln(line);
  }
  if (status.failure != null) {
    stderr.writeln(status.failure);
  }
  final exit = status.exit ?? sharedTestRunnerStateErrorExit;
  stdout.writeln(
    'test [${status.queueOn ? 'queue on' : 'queue off'}] '
    'exit=$exit wait=${status.waitMs}ms duration=${status.durationMs}ms '
    'log=$logPath',
  );
}

Future<ProcessResult> _sharedTestRunnerGit(
  String directory,
  List<String> arguments,
) async {
  try {
    return await Process.run('git', ['-C', directory, ...arguments]);
  } on ProcessException {
    throw const SharedTestRunnerException(
      'Git is not installed or could not be found in your PATH.',
      exitStatus: sharedTestRunnerUnsupportedExit,
    );
  }
}
