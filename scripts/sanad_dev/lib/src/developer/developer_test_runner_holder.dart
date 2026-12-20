part of '../../sanad_dev_cli.dart';

class _SharedTestRunnerAdmission {
  const _SharedTestRunnerAdmission({required this.settings, this.slot});

  final SharedTestRunnerSettings settings;
  final SharedTestRunnerSlot? slot;
}

/// Runs the detached slot holder for one run request.
///
/// The holder, not the invoking CLI, owns the slot lock. It stamps every test
/// workload with a unique environment marker inherited by all descendants —
/// including ones that start a new process group or session — and releases the
/// slot only after a successful liveness probe finds no marked descendant. A
/// failed probe is never treated as completion.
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

    final marker = '${request.runId}-$pid';
    var exit = sharedTestRunnerStateErrorExit;
    String? failure;
    try {
      exit = await _runSharedTestRunnerWorkload(request, root, marker);
    } on SharedTestRunnerException catch (error) {
      failure = error.message;
      exit = error.exitStatus;
    } on Object catch (error) {
      failure = 'Could not start the test workload: $error';
      exit = sharedTestRunnerStateErrorExit;
    }

    // Release the slot only after a successful probe proves no marked
    // descendant remains; a failed or unprovable probe never completes.
    await _waitForSharedTestRunnerTreeGone(marker);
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
  String marker,
) async {
  try {
    await secureRuntimeAppendFile(root.directory, request.logPath);
  } on SecureRuntimeFileException catch (error) {
    throw SharedTestRunnerException(
      'Could not create the test log file: ${error.code}',
      exitStatus: sharedTestRunnerStateErrorExit,
    );
  }
  final info = _SharedTestRunnerBoundedLog(
    File(request.logPath),
    sharedTestRunnerLogByteLimit,
  );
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
      environment: {
        ...Platform.environment,
        sharedTestRunnerRunMarkerVariable: marker,
      },
    );
  } on ProcessException catch (error) {
    await info.writeNote(
      'Shared test runner could not start FVM: ${error.message}',
    );
    await info.close();
    throw SharedTestRunnerException(
      'Could not start the test workload through ${request.fvm}: '
      '${error.message}',
      exitStatus: sharedTestRunnerUnsupportedExit,
    );
  }
  final outputDone = process.stdout.listen(info.add).asFuture<void>();
  final errorDone = process.stderr.listen(info.add).asFuture<void>();
  final rawExit = await process.exitCode;
  await outputDone;
  await errorDone;
  await info.close();
  return sharedTestRunnerShellExit(rawExit);
}

/// Streams child output to the log up to its byte bound, dropping excess.
///
/// Queue memory is bounded by the same byte limit, so a noisy workload can
/// neither fill the disk nor grow the holder's heap without bound.
class _SharedTestRunnerBoundedLog {
  _SharedTestRunnerBoundedLog(this.file, this.byteLimit);

  final File file;
  final int byteLimit;
  RandomAccessFile? _handle;
  Future<void> _chain = Future<void>.value();
  int _accepted = 0;
  int _queued = 0;
  bool _dropped = false;

  Future<RandomAccessFile> _open() async {
    final existing = _handle;
    if (existing != null) return existing;
    final handle = await file.open(mode: FileMode.append);
    _handle = handle;
    return handle;
  }

  void add(List<int> bytes) {
    if (_accepted >= byteLimit || _queued >= byteLimit) {
      _dropped = true;
      return;
    }
    final remaining = byteLimit - _accepted;
    final chunk = bytes.length <= remaining
        ? List<int>.from(bytes)
        : List<int>.from(bytes.sublist(0, remaining));
    if (chunk.length < bytes.length) _dropped = true;
    _accepted += chunk.length;
    _queued += chunk.length;
    _chain = _chain.then((_) async {
      try {
        final handle = await _open();
        await handle.writeFrom(chunk);
      } on Object {
        // A failed log write must never fail the workload.
      } finally {
        _queued -= chunk.length;
      }
    });
  }

  Future<void> writeNote(String message) {
    _chain = _chain.then((_) async {
      try {
        final handle = await _open();
        await handle.writeString('$message\n');
      } on Object {
        // A failed log write must never fail the workload.
      }
    });
    return _chain;
  }

  Future<void> close() async {
    await _chain;
    try {
      final handle = await _open();
      if (_dropped) {
        await handle.writeString(
          '\n[shared test runner: output truncated at '
          '$sharedTestRunnerLogByteLimit bytes]\n',
        );
      }
      await handle.flush();
      await handle.close();
    } on Object {
      // A failed log write must never fail the workload.
    } finally {
      _handle = null;
    }
  }
}

/// Waits until a successful liveness probe finds no process carrying [marker].
///
/// Every probe must exit 0 and print its listing; a failed probe is treated as
/// "still alive" rather than completion, so an unobservable workload keeps its
/// slot instead of admitting a second one.
Future<void> _waitForSharedTestRunnerTreeGone(String marker) async {
  while (true) {
    final alive = await sharedTestRunnerMarkerProcessAlive(marker);
    if (!alive) return;
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
}

/// True while any process carries the workload marker.
///
/// Returns `true` (still alive) whenever the probe itself fails, because an
/// unreadable process table can never prove containment is gone.
Future<bool> sharedTestRunnerMarkerProcessAlive(String marker) async {
  final token = '$sharedTestRunnerRunMarkerVariable=$marker';
  try {
    final result = await Process.run('ps', ['-axww', '-E', '-o', 'pid=,command=']);
    if (result.exitCode != 0) return true;
    final listing = result.stdout.toString();
    if (listing.trim().isEmpty) return true;
    for (final line in listing.split('\n')) {
      if (!line.contains(token)) continue;
      final pidText = line.trim().split(RegExp(r'\s+')).first;
      if (int.tryParse(pidText) == pid) continue;
      return true;
    }
    return false;
  } on Object {
    return true;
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
