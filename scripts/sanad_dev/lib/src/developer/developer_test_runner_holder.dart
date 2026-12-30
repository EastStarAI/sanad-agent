part of '../../sanad_dev_cli.dart';

/// Delay between slot-wait samples.
///
/// A waiting holder takes the coordination lock, reads the settings and tries
/// one slot per turn; the delay only bounds how late a freed slot is noticed,
/// so it stays far below the admission notice interval.
const Duration _sharedTestRunnerSlotWaitDelay = Duration(seconds: 1);

class _SharedTestRunnerAdmission {
  const _SharedTestRunnerAdmission({required this.settings, this.slot});

  final SharedTestRunnerSettings settings;
  final SharedTestRunnerSlot? slot;
}

/// Reserves one admitted run for a runner workload from the shared ledger.
///
/// Each holder runs exactly one test process, so it requests a single run and
/// the stored limit keeps capping how many holders exist at once (slots). The
/// lease is the holder's: it is not released while the workload tree lives, and
/// a dead holder leaves it to reclaim instead of freeing it early.
/// [singleFileRun] marks one bare test file, the only shape that may use the
/// focused memory exception. [onWait] fires once per distinct wait reason, so
/// the caller can surface what the run waits for.
Future<TestAdmissionLedgerLease?> admitSharedTestRunnerWorkload({
  required TestAdmissionLedger ledger,
  required String runId,
  required String packageKind,
  required bool singleFileRun,
  TestAdmissionWaitPolicy policy = _focusedAdmissionWaitPolicy,
  void Function(String message)? log,
  Future<void> Function(String reason)? onWait,
}) async {
  final kind = sharedTestRunnerAdmissionKind(packageKind);
  String? announcedReason;
  final lease = await waitForTestQueueAdmission<TestAdmissionLedgerLease>(
    attempt: () async {
      final outcome = await ledger.admit(
        runId: runId,
        kind: kind,
        proposals: [
          TestAdmissionProposal(
            kind: kind,
            ceiling: 1,
            // One file schedules one suite; no --concurrency flag is forwarded.
            testerConcurrency: singleFileRun && kind == 'client' ? 1 : null,
          ),
        ],
        // Keep the pending ticket across samples so the common pending order
        // gives this run its turn instead of letting peers jump it.
        retainPending: true,
        singleFileRun: singleFileRun,
      );
      final reason = outcome.waitReason;
      if (outcome.lease == null && reason != null && reason != announcedReason) {
        announcedReason = reason;
        await onWait?.call(reason);
      }
      return (value: outcome.lease, waitReason: reason);
    },
    log: log ?? (_) {},
    policy: policy,
  );
  if (lease == null) {
    try {
      await ledger.releasePending(runId);
    } on Object {
      // The pending TTL reclaims an abandoned place anyway.
    }
  }
  return lease;
}

// Only a bare existing path proves Flutter will schedule one test suite.
Future<bool> _sharedTestRunnerSingleFile(
  String packageDirectory,
  List<String> arguments,
) async {
  if (arguments.length != 1) return false;
  final argument = arguments.single;
  if (argument.startsWith('-') || !argument.endsWith('_test.dart')) return false;
  final path = p.isAbsolute(argument)
      ? argument
      : p.join(packageDirectory, argument);
  return File(path).exists();
}

/// Runs the detached slot holder for one run request.
///
/// The holder, not the invoking CLI, owns the slot lock. It stamps every test
/// workload with a unique environment marker inherited by all descendants —
/// including ones that start a new process group or session — and releases the
/// slot only after a successful liveness probe finds no marked descendant. A
/// failed probe is never treated as completion.
///
/// With the queue switch on it also owns one ledger reservation for the
/// workload's lifetime and one path lock per canonical package root, so two
/// workloads can never share a writable build root. [admissionLedger] and
/// [admissionWait] are injectable for tests; production resolves the shared
/// ledger from the real user home.
Future<int> runSharedTestRunnerHolderCommand(
  List<String> args, {
  TestAdmissionLedger? admissionLedger,
  TestAdmissionWaitPolicy admissionWait = _focusedAdmissionWaitPolicy,
}) async {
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
  TestQueueOsLock? pathLock;
  TestAdmissionLedgerLease? lease;
  var settings = SharedTestRunnerSettings.defaultOff;
  try {
    var announcedLimit = -1;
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
      if (announcedLimit != settings.limit) {
        announcedLimit = settings.limit;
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
      }
      await Future<void>.delayed(_sharedTestRunnerSlotWaitDelay);
    }

    // Path safety is separate from resource safety: two workloads that resolve
    // to the same writable package/build root never overlap, even when the
    // queue switch is off. A symlinked alias takes the same lock as its target.
    final canonicalPackagePath = await sharedTestRunnerCanonicalPackagePath(
      request.packageDirectory,
    );
    pathLock = await _acquireSharedTestRunnerPathLock(
      root: root,
      request: request,
      settings: settings,
      canonicalPackagePath: canonicalPackagePath,
    );

    if (settings.queueOn) {
      final singleFile = await _sharedTestRunnerSingleFile(
        request.packageDirectory,
        request.testArguments,
      );
      final ledger =
          admissionLedger ??
          TestAdmissionLedger(
            root: resolveTestAdmissionLedgerRoot(Platform.environment),
            readCapacity: () => sharedTestRunnerCapacity(Platform.environment),
            costTable: testAdmissionDefaultCostTable,
            retry: const TestAdmissionRetry(attempts: 1),
          );
      lease = await admitSharedTestRunnerWorkload(
        ledger: ledger,
        runId: '$testAdmissionFocusedRunIdPrefix${request.runId}',
        packageKind: request.packageKind,
        singleFileRun: singleFile,
        policy: admissionWait,
        onWait: (reason) => writeSharedTestRunnerStatus(
          root,
          request.statusPath,
          SharedTestRunnerStatus(
            state: 'waiting',
            busy: settings.limit,
            limit: settings.limit,
            queueOn: true,
            message: reason,
            logPath: request.logPath,
          ),
        ),
      );
      if (lease == null) {
        throw const SharedTestRunnerException(
          'Test admission stayed denied up to the documented maximum; '
          'no test started.',
          exitStatus: sharedTestRunnerStateErrorExit,
        );
      }
    }

    final slotIndex = slot?.index;
    final slotAt = DateTime.now();
    final waitMs = slotAt.difference(startedAt).inMilliseconds;
    final capacityStart = sharedTestRunnerCapacityRecord(
      sharedTestRunnerCapacity(Platform.environment),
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
    Directory? homeParent;
    var exit = sharedTestRunnerStateErrorExit;
    String? failure;
    try {
      final home = await createUnpreparedTestSanadHome(Platform.environment);
      homeParent = home?.parent;
      exit = await _runSharedTestRunnerWorkload(
        request,
        root,
        marker,
        unpreparedHomePath: home?.path,
      );
    } on SharedTestRunnerException catch (error) {
      failure = error.message;
      exit = error.exitStatus;
    } on Object catch (error) {
      failure = 'Could not start the test workload: $error';
      exit = sharedTestRunnerStateErrorExit;
    }

    // Release the ledger charge and the slot only after a successful probe
    // proves no marked descendant remains; a failed or unprovable probe never
    // completes.
    await _waitForSharedTestRunnerTreeGone(marker);
    await removeUnpreparedTestSanadHome(homeParent);
    if (lease != null) {
      await lease.release();
      lease = null;
    }
    await pathLock.release();
    pathLock = null;
    await slot?.release();
    slot = null;

    final endedAt = DateTime.now();
    final capacityEnd = sharedTestRunnerCapacityRecord(
      sharedTestRunnerCapacity(Platform.environment),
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
    // Reached only before the workload (or after its tree was proven gone), so
    // no child can outlive these releases.
    await lease?.release();
    await pathLock?.release();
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

/// Waits for the exclusive lock of one canonical package root.
///
/// The wait is announced once through the status file so the caller can show
/// that the run is alive but serialized behind another workload.
Future<TestQueueOsLock> _acquireSharedTestRunnerPathLock({
  required SharedTestRunnerRoot root,
  required SharedTestRunnerRequest request,
  required SharedTestRunnerSettings settings,
  required String canonicalPackagePath,
}) async {
  final lockFile = File(root.pathLockFile(canonicalPackagePath));
  var announced = false;
  while (true) {
    final lock = await TestQueueOsLock.tryAcquire(lockFile);
    if (lock != null) return lock;
    if (!announced) {
      announced = true;
      await writeSharedTestRunnerStatus(
        root,
        request.statusPath,
        SharedTestRunnerStatus(
          state: 'waiting',
          busy: settings.limit,
          limit: settings.limit,
          queueOn: settings.queueOn,
          message: _sharedTestRunnerPackageLockWait,
          logPath: request.logPath,
        ),
      );
    }
    await Future<void>.delayed(const Duration(milliseconds: 50));
  }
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
  String marker, {
  String? unpreparedHomePath,
}) async {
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
      [request.flutter ? 'flutter' : 'dart', 'test', ...request.testArguments],
      workingDirectory: request.packageDirectory,
      environment: {
        ...Platform.environment,
        if (unpreparedHomePath != null) 'SANAD_HOME': unpreparedHomePath,
        sharedTestRunnerRunMarkerVariable: marker,
        ..._sharedTestRunnerFsmonitorDisabledEnvironment(Platform.environment),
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

/// Git environment that keeps `core.fsmonitor` off for the whole test tree.
///
/// A detached `git fsmonitor--daemon run --detach` started by the first Git
/// command inherits the run marker and stays alive for ever, holding the slot
/// after the tests exit. Environment config entries join any entries the caller
/// already passed, so existing overrides keep working.
Map<String, String> _sharedTestRunnerFsmonitorDisabledEnvironment(
  Map<String, String> environment,
) {
  final count = _sharedTestRunnerGitConfigCount(environment['GIT_CONFIG_COUNT']);
  return {
    'GIT_CONFIG_COUNT': '${count + 1}',
    'GIT_CONFIG_KEY_$count': 'core.fsmonitor',
    'GIT_CONFIG_VALUE_$count': 'false',
  };
}

// Git parses a decimal C int; leave room for the appended entry.
int _sharedTestRunnerGitConfigCount(String? raw) {
  if (raw == null || !RegExp(r'^[ \t\n\r\f\x0b]*\+?[0-9]+$').hasMatch(raw)) {
    return 0;
  }
  final count = int.tryParse(raw.trimLeft(), radix: 10);
  return count != null && count < 0x7fffffff ? count : 0;
}

/// Retains the final [byteLimit] bytes of child output in a ring buffer.
///
/// Storage and heap stay bounded by the same byte limit while the stored log
/// (and therefore the printed last five lines) is the true end of the output.
class _SharedTestRunnerBoundedLog {
  _SharedTestRunnerBoundedLog(this.file, this.byteLimit)
    : _ring = List<int>.filled(byteLimit, 0);

  final File file;
  final int byteLimit;
  final List<int> _ring;
  int _write = 0;
  int _length = 0;
  bool _truncated = false;
  String? _note;

  void add(List<int> bytes) {
    if (bytes.isEmpty) return;
    if (bytes.length >= byteLimit) {
      _truncated = true;
      _ring.setRange(0, byteLimit, bytes, bytes.length - byteLimit);
      _write = 0;
      _length = byteLimit;
      return;
    }
    final overflow = _length + bytes.length - byteLimit;
    if (overflow > 0) {
      _truncated = true;
      _length -= overflow;
    }
    for (final byte in bytes) {
      _ring[_write] = byte;
      _write = (_write + 1) % byteLimit;
      _length += 1;
    }
  }

  Future<void> writeNote(String message) async {
    _note = message;
  }

  List<int> _tailBytes() {
    final start = (_write - _length) % byteLimit;
    return [for (var i = 0; i < _length; i++) _ring[(start + i) % byteLimit]];
  }

  Future<void> close() async {
    try {
      final handle = await file.open(mode: FileMode.write);
      try {
        if (_truncated) {
          await handle.writeString(
            '[shared test runner: output truncated; showing final '
            '$byteLimit bytes]\n',
          );
        }
        final note = _note;
        if (note != null) await handle.writeString('$note\n');
        await handle.writeFrom(_tailBytes());
        await handle.flush();
      } finally {
        await handle.close();
      }
    } on Object {
      // A failed log write must never fail the workload.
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
/// Reads `/proc/<pid>/environ` on Linux and `ps -axww -E` on macOS, since
/// Linux `ps` has no `-E`. Returns `true` (still alive) whenever the probe
/// itself fails, because an unreadable process table can never prove
/// containment is gone.
Future<bool> sharedTestRunnerMarkerProcessAlive(
  String marker, {
  String variable = sharedTestRunnerRunMarkerVariable,
}) async {
  final token = '$variable=$marker';
  try {
    if (Platform.isLinux) {
      return await _linuxMarkerProcessAlive(token);
    }
    final result = await Process.run('ps', [
      '-axww',
      '-E',
      '-o',
      'pid=,command=',
    ]);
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

Future<bool> _linuxMarkerProcessAlive(String token) async {
  final proc = Directory('/proc');
  if (!await proc.exists()) return true;
  int? ownUid;
  try {
    ownUid = _linuxProcUid(File('/proc/self/status').readAsStringSync());
  } on FileSystemException {
    return true;
  }
  if (ownUid == null) return true;
  final candidates = <int>[];
  await for (final entity in proc.list(followLinks: false)) {
    final entryPid = int.tryParse(p.basename(entity.path));
    if (entryPid == null || entryPid == pid) continue;
    String status;
    try {
      status = await File('/proc/$entryPid/status').readAsString();
    } on FileSystemException catch (error) {
      if (sharedTestRunnerProcEntryVanished(error)) continue;
      throw error;
    }
    // Workload descendants inherit our uid; foreign-owned processes cannot
    // carry our marker and are unreadable by design.
    if (_linuxProcUid(status) != ownUid) continue;
    candidates.add(entryPid);
  }
  return sharedTestRunnerProcMarkerProcessAlive(
    token: token,
    candidatePids: candidates,
    ownPid: pid,
    readEnviron: (entryPid) => File('/proc/$entryPid/environ').readAsBytes(),
    reportDiagnostic: _reportSharedTestRunnerLinuxProbeFailure,
  );
}

/// Parses the real uid from a `/proc/<pid>/status` document, or null if absent.
int? _linuxProcUid(String status) {
  for (final line in const LineSplitter().convert(status)) {
    if (!line.startsWith('Uid:')) continue;
    final fields = line
        .substring(4)
        .trim()
        .split(RegExp(r'\s+'))
        .where((field) => field.isNotEmpty);
    if (fields.isEmpty) return null;
    return int.tryParse(fields.first);
  }
  return null;
}

/// True only when an OS read failure proves the process entry is gone.
bool sharedTestRunnerProcEntryVanished(FileSystemException error) {
  final code = error.osError?.errorCode;
  // ENOENT (2) on Linux/macOS and ESRCH (3) mean the PID vanished.
  return code == 2 || code == 3;
}

/// Scans candidate PIDs for [token], failing closed on unreadable entries.
///
/// A vanished PID (ENOENT/ESRCH) contributes nothing; any other read failure
/// reports the workload as alive and emits one diagnostic, so an unreadable
/// process can never be mistaken for completion.
Future<bool> sharedTestRunnerProcMarkerProcessAlive({
  required String token,
  required Iterable<int> candidatePids,
  required int ownPid,
  required Future<List<int>> Function(int entryPid) readEnviron,
  void Function(String message)? reportDiagnostic,
}) async {
  for (final entryPid in candidatePids) {
    if (entryPid == ownPid) continue;
    List<int> environ;
    try {
      environ = await readEnviron(entryPid);
    } on FileSystemException catch (error) {
      if (sharedTestRunnerProcEntryVanished(error)) continue;
      reportDiagnostic?.call(
        'Shared test runner liveness probe could not read process $entryPid '
        '(${error.osError?.errorCode ?? 'unknown'}); treating the workload as '
        'alive.',
      );
      return true;
    } on Object {
      reportDiagnostic?.call(
        'Shared test runner liveness probe could not read process $entryPid; '
        'treating the workload as alive.',
      );
      return true;
    }
    if (sharedTestRunnerEnvironHasToken(environ, token)) return true;
  }
  return false;
}

/// Emits one bounded diagnostic when the Linux liveness probe fails closed.
void _reportSharedTestRunnerLinuxProbeFailure(String message) {
  stderr.writeln(message);
}

/// True when NUL-separated environment bytes contain the exact [token] entry.
bool sharedTestRunnerEnvironHasToken(List<int> environ, String token) {
  final decoded = utf8.decode(environ, allowMalformed: true);
  return decoded.split('\u0000').contains(token);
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
    [if (!native) scriptPath, sharedTestRunnerHolderArgument, requestPath],
    workingDirectory: Directory.current.path,
    environment: Platform.environment,
    mode: ProcessStartMode.detached,
  );
  return process.pid;
}

/// True while [target] is a live process.
///
/// Only a reported absence proves death: EPERM means the process exists.
bool sharedTestRunnerProcessAlive(int target) {
  if (target <= 0) return false;
  try {
    final result = Process.runSync('kill', ['-0', '$target']);
    return result.exitCode == 0 ||
        !'${result.stderr}'.toLowerCase().contains('no such process');
  } on Object {
    return false;
  }
}
