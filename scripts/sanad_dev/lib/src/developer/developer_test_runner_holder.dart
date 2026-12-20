part of '../../sanad_dev_cli.dart';

class _SharedTestRunnerAdmission {
  const _SharedTestRunnerAdmission({required this.settings, this.slot});

  final SharedTestRunnerSettings settings;
  final SharedTestRunnerSlot? slot;
}

/// Runs the detached slot holder for one run request.
///
/// The holder, not the invoking CLI, owns the slot lock, starts and waits for
/// the complete test child-process tree, and releases the lock only after that
/// tree is gone. Killing the invoking CLI therefore never frees the slot early.
Future<int> runSharedTestRunnerHolderCommand(List<String> args) async {
  if (args.isEmpty) return sharedTestRunnerStateErrorExit;
  final requestPath = args.first;
  SharedTestRunnerRequest request;
  try {
    final decoded = jsonDecode(await File(requestPath).readAsString());
    request = SharedTestRunnerRequest.fromJson(
      Map<String, dynamic>.from(decoded as Map),
    );
  } on Object {
    return sharedTestRunnerStateErrorExit;
  }
  final root = SharedTestRunnerRoot(request.rootDirectory);
  try {
    await prepareSharedTestRunnerRoot(root);
  } on SharedTestRunnerException {
    return sharedTestRunnerStateErrorExit;
  }

  // Own a fresh session so the holder's process group contains only its own
  // workload tree, never the invoking CLI.
  try {
    ensureTestQueueProcessGroupLeader();
  } on Object {
    // Without a private group the holder still owns the slot lock.
  }

  final startedAt = DateTime.now();
  SharedTestRunnerSlot? slot;
  var settings = SharedTestRunnerSettings.defaultOff;
  try {
    while (true) {
      final admission = await withSharedTestRunnerCoordinationLock(
        root,
        () async {
          final current = await readSharedTestRunnerSettings(root);
          if (!current.queueOn) {
            return _SharedTestRunnerAdmission(settings: current);
          }
          final acquired = await tryAcquireSharedTestRunnerSlot(
            root,
            current.limit,
          );
          return _SharedTestRunnerAdmission(settings: current, slot: acquired);
        },
      );
      settings = admission.settings;
      if (!settings.queueOn || admission.slot != null) {
        slot = admission.slot;
        break;
      }
      await writeSharedTestRunnerStatus(
        root,
        request.statusPath,
        SharedTestRunnerStatus(
          state: 'waiting',
          busy: settings.limit,
          limit: settings.limit,
          queueOn: true,
          logPath: request.logPath,
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 250));
    }

    final slotIndex = slot?.index;
    final slotAt = DateTime.now();
    final waitMs = slotAt.difference(startedAt).inMilliseconds;
    final capacityStart = sharedTestRunnerCapacityRecord(
      readTestQueueSystemCapacity(),
    );
    await writeSharedTestRunnerStatus(
      root,
      request.statusPath,
      SharedTestRunnerStatus(
        state: 'running',
        limit: settings.limit,
        queueOn: settings.queueOn,
        slot: slotIndex,
        waitMs: waitMs,
        logPath: request.logPath,
      ),
    );

    var exit = sharedTestRunnerStateErrorExit;
    String? failure;
    try {
      exit = await _runSharedTestRunnerWorkload(request, root);
    } on SharedTestRunnerException catch (error) {
      failure = error.message;
      exit = error.exitStatus;
    } on Object catch (error) {
      failure = 'Could not start the test workload: $error';
      exit = sharedTestRunnerStateErrorExit;
    }

    // Release the slot only after the complete test child-process tree is gone.
    await _waitForSharedTestRunnerTreeGone();
    await slot?.release();
    slot = null;

    final endedAt = DateTime.now();
    final capacityEnd = sharedTestRunnerCapacityRecord(
      readTestQueueSystemCapacity(),
    );
    try {
      await appendSharedTestRunnerRecord(root, {
        'ts_start': startedAt.toUtc().toIso8601String(),
        'ts_slot': slotAt.toUtc().toIso8601String(),
        'ts_end': endedAt.toUtc().toIso8601String(),
        'wait_ms': waitMs,
        'duration_ms': endedAt.difference(slotAt).inMilliseconds,
        'exit': exit,
        'package': request.packageKind,
        'queue': settings.queueOn,
        'limit': settings.limit,
        'slot': slotIndex,
        'load_start': capacityStart['load'],
        'free_mem_ratio_start': capacityStart['free_mem_ratio'],
        'load_end': capacityEnd['load'],
        'free_mem_ratio_end': capacityEnd['free_mem_ratio'],
      });
      await pruneSharedTestRunnerLogs(root);
    } on SharedTestRunnerException {
      // Diagnostics must never change the test's exit status.
    } on FileSystemException {
      // Diagnostics must never change the test's exit status.
    }
    await writeSharedTestRunnerStatus(
      root,
      request.statusPath,
      SharedTestRunnerStatus(
        state: 'done',
        limit: settings.limit,
        queueOn: settings.queueOn,
        exit: exit,
        slot: slotIndex,
        failure: failure,
        waitMs: waitMs,
        durationMs: endedAt.difference(slotAt).inMilliseconds,
        logPath: request.logPath,
      ),
    );
  } on SharedTestRunnerException catch (error) {
    await slot?.release();
    await _tryWriteSharedTestRunnerStatus(
      root,
      request.statusPath,
      SharedTestRunnerStatus(
        state: 'done',
        limit: settings.limit,
        queueOn: settings.queueOn,
        exit: error.exitStatus,
        failure: error.message,
        logPath: request.logPath,
      ),
    );
    return error.exitStatus;
  }
  try {
    await File(requestPath).delete();
  } on FileSystemException {
    // The active-file prune removes a leftover request later.
  }
  return 0;
}

Future<void> _tryWriteSharedTestRunnerStatus(
  SharedTestRunnerRoot root,
  String statusPath,
  SharedTestRunnerStatus status,
) async {
  try {
    await writeSharedTestRunnerStatus(root, statusPath, status);
  } on Object {
    // Nothing else can report this holder failure.
  }
}

Future<int> _runSharedTestRunnerWorkload(
  SharedTestRunnerRequest request,
  SharedTestRunnerRoot root,
) async {
  try {
    await secureRuntimeAppendFile(root.directory, request.logPath);
  } on SecureRuntimeFileException catch (error) {
    throw SharedTestRunnerException(
      'Could not create the test log file: ${error.code}',
      exitStatus: sharedTestRunnerStateErrorExit,
    );
  }
  final logFile = File(request.logPath);
  Process process;
  try {
    process = await Process.start(
      request.fvm,
      [
        request.flutter ? 'flutter' : 'dart',
        'test',
        ...request.testArguments,
      ],
      workingDirectory: request.packageDirectory,
    );
  } on ProcessException catch (error) {
    await logFile.writeAsString(
      'Shared test runner could not start FVM: ${error.message}\n',
      mode: FileMode.append,
    );
    throw SharedTestRunnerException(
      'Could not start the test workload through ${request.fvm}: '
      '${error.message}',
      exitStatus: sharedTestRunnerUnsupportedExit,
    );
  }
  final sink = logFile.openWrite(mode: FileMode.append);
  final outputDone = process.stdout.listen(sink.add).asFuture<void>();
  final errorDone = process.stderr.listen(sink.add).asFuture<void>();
  final rawExit = await process.exitCode;
  await outputDone;
  await errorDone;
  await sink.flush();
  await sink.close();
  return sharedTestRunnerShellExit(rawExit);
}

/// Waits until no process other than this holder remains in the holder's
/// process group, which is the complete test child-process tree.
Future<void> _waitForSharedTestRunnerTreeGone() async {
  final leader = await _sharedTestRunnerProcessGroupOfPid(pid);
  if (leader == null || leader != pid) return;
  while (true) {
    final members = await _sharedTestRunnerGroupMembers(leader);
    if (members.isEmpty || members.every((member) => member == pid)) return;
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
}

Future<int?> _sharedTestRunnerProcessGroupOfPid(int target) async {
  try {
    final result = await Process.run('ps', [
      '-o',
      'pgid=',
      '-p',
      '$target',
    ]);
    if (result.exitCode != 0) return null;
    return int.tryParse(result.stdout.toString().trim());
  } on Object {
    return null;
  }
}

Future<List<int>> _sharedTestRunnerGroupMembers(int group) async {
  try {
    final process = await Process.start('ps', ['-ax', '-o', 'pid=,pgid=']);
    final probePid = process.pid;
    final output = await process.stdout
        .transform(const SystemEncoding().decoder)
        .join();
    await process.stderr.drain<void>();
    await process.exitCode;
    final members = <int>[];
    for (final line in output.split('\n')) {
      final parts = line.trim().split(RegExp(r'\s+'));
      if (parts.length < 2) continue;
      if (int.tryParse(parts[1]) != group) continue;
      final member = int.tryParse(parts[0]);
      // The ps probe itself inherits the holder's group and is never a
      // workload process.
      if (member != null && member != probePid) members.add(member);
    }
    return members;
  } on Object {
    return const [];
  }
}

/// Starts the detached holder process for [requestPath].
Future<int> startSharedTestRunnerHolderProcess(String requestPath) async {
  final scriptPath = Platform.script.toFilePath();
  final native = sanadDevUsesNativeRuntimeExecutable(
    executablePath: Platform.resolvedExecutable,
    scriptPath: scriptPath,
  );
  final process = await Process.start(
    Platform.resolvedExecutable,
    [
      if (!native) scriptPath,
      sharedTestRunnerHolderArgument,
      requestPath,
    ],
    workingDirectory: Directory.current.path,
    environment: Platform.environment,
    mode: ProcessStartMode.detached,
  );
  return process.pid;
}

/// True while [target] is a live process.
bool sharedTestRunnerProcessAlive(int target) {
  if (target <= 0) return false;
  try {
    final result = Process.runSync('kill', ['-0', '$target']);
    return result.exitCode == 0;
  } on Object {
    return false;
  }
}
