part of '../../sanad_dev_cli.dart';

/// Request written by the invoking CLI for the holder process.
class SharedTestRunnerRequest {
  const SharedTestRunnerRequest({
    required this.rootDirectory,
    required this.packageDirectory,
    required this.packageKind,
    required this.flutter,
    required this.fvm,
    required this.testArguments,
    required this.logPath,
    required this.statusPath,
    required this.runId,
  });

  final String rootDirectory;
  final String packageDirectory;
  final String packageKind;
  final bool flutter;
  final String fvm;
  final List<String> testArguments;
  final String logPath;
  final String statusPath;
  final String runId;

  Map<String, Object?> toJson() => {
    'root': rootDirectory,
    'package_directory': packageDirectory,
    'package_kind': packageKind,
    'flutter': flutter,
    'fvm': fvm,
    'test_arguments': testArguments,
    'log_path': logPath,
    'status_path': statusPath,
    'run_id': runId,
  };

  static SharedTestRunnerRequest fromJson(Map<String, dynamic> json) =>
      SharedTestRunnerRequest(
        rootDirectory: json['root'] as String,
        packageDirectory: json['package_directory'] as String,
        packageKind: json['package_kind'] as String,
        flutter: json['flutter'] as bool,
        fvm: json['fvm'] as String,
        testArguments: (json['test_arguments'] as List).cast<String>(),
        logPath: json['log_path'] as String,
        statusPath: json['status_path'] as String,
        runId: json['run_id'] as String,
      );
}

/// Holder status written atomically for the waiting CLI.
class SharedTestRunnerStatus {
  const SharedTestRunnerStatus({
    required this.state,
    this.busy = 0,
    this.limit = 0,
    this.queueOn = false,
    this.exit,
    this.slot,
    this.failure,
    this.waitMs = 0,
    this.durationMs = 0,
    this.logPath,
    this.message,
  });

  final String state;
  final int busy;
  final int limit;
  final bool queueOn;
  final int? exit;
  final int? slot;
  final String? failure;
  final int waitMs;
  final int durationMs;
  final String? logPath;
  final String? message;

  Map<String, Object?> toJson() => {
    'state': state,
    'busy': busy,
    'limit': limit,
    'queue_on': queueOn,
    if (exit != null) 'exit': exit,
    if (slot != null) 'slot': slot,
    if (failure != null) 'failure': failure,
    'wait_ms': waitMs,
    'duration_ms': durationMs,
    if (logPath != null) 'log_path': logPath,
    if (message != null) 'message': message,
  };

  static SharedTestRunnerStatus fromJson(Map<String, dynamic> json) =>
      SharedTestRunnerStatus(
        state: json['state'] as String,
        busy: (json['busy'] as num?)?.toInt() ?? 0,
        limit: (json['limit'] as num?)?.toInt() ?? 0,
        queueOn: json['queue_on'] as bool? ?? false,
        exit: (json['exit'] as num?)?.toInt(),
        slot: (json['slot'] as num?)?.toInt(),
        failure: json['failure'] as String?,
        waitMs: (json['wait_ms'] as num?)?.toInt() ?? 0,
        durationMs: (json['duration_ms'] as num?)?.toInt() ?? 0,
        logPath: json['log_path'] as String?,
        message: json['message'] as String?,
      );
}

Future<void> writeSharedTestRunnerStatus(
  SharedTestRunnerRoot root,
  String statusPath,
  SharedTestRunnerStatus status,
) => secureRuntimeAtomicWrite(
  root.directory,
  statusPath,
  '${jsonEncode(status.toJson())}\n',
);

/// Status message while waiting for another test's package build-root lock.
const String _sharedTestRunnerPackageLockWait =
    'package-lock: another test holds this package build root';

/// What one waiting status waits for, derived only from its own fields.
enum _SharedTestRunnerWaitPhase { slot, packageLock, admission }

_SharedTestRunnerWaitPhase _sharedTestRunnerWaitPhase(
  SharedTestRunnerStatus status,
) {
  final reason = status.message;
  if (reason == null) return _SharedTestRunnerWaitPhase.slot;
  if (reason == _sharedTestRunnerPackageLockWait) {
    return _SharedTestRunnerWaitPhase.packageLock;
  }
  return _SharedTestRunnerWaitPhase.admission;
}

/// One bounded wait line naming the phase and elapsed time.
///
/// The documented ten-minute limit belongs only to an admission wait; a slot
/// or package-lock wait is reported without it.
String _sharedTestRunnerWaitLine(
  SharedTestRunnerStatus status,
  _SharedTestRunnerWaitPhase phase,
  Duration elapsed,
) {
  final clock = _formatAdmissionElapsed(elapsed);
  switch (phase) {
    case _SharedTestRunnerWaitPhase.slot:
      return 'test queue: waiting for a slot $clock '
          '(busy ${status.busy}/${status.limit}, limit ${status.limit})';
    case _SharedTestRunnerWaitPhase.packageLock:
      return 'test queue: waiting for the package lock $clock';
    case _SharedTestRunnerWaitPhase.admission:
      return 'test queue: waiting for admission $clock of '
          '${_formatAdmissionElapsed(testQueueAdmissionWaitLimit)}: '
          '${status.message}';
  }
}

/// Turns polled holder statuses into at most one wait notice per phase change
/// or notice interval, so a long wait stays visible without flooding.
class _SharedTestRunnerWaitNotice {
  String _key = '';
  DateTime _since = DateTime.now();
  Duration _noticed = Duration.zero;
  String? _reason;

  /// The line to print for [status], or null while no notice is due.
  String? observe(SharedTestRunnerStatus status) {
    if (status.state != 'waiting') {
      _key = '';
      return null;
    }
    final phase = _sharedTestRunnerWaitPhase(status);
    final key = phase.name;
    final now = DateTime.now();
    if (key != _key) {
      _key = key;
      _since = now;
      _noticed = Duration.zero;
      _reason = status.message;
      return _sharedTestRunnerWaitLine(status, phase, Duration.zero);
    }
    final elapsed = now.difference(_since);
    if (status.message == _reason &&
        elapsed - _noticed < testQueueAdmissionNoticeInterval) {
      return null;
    }
    _reason = status.message;
    _noticed = elapsed;
    return _sharedTestRunnerWaitLine(status, phase, elapsed);
  }
}

SharedTestRunnerStatus? readSharedTestRunnerStatusSync(String statusPath) {
  try {
    final file = File(statusPath);
    if (!file.existsSync()) return null;
    final decoded = jsonDecode(file.readAsStringSync());
    if (decoded is! Map<String, dynamic> && decoded is! Map) return null;
    return SharedTestRunnerStatus.fromJson(
      Map<String, dynamic>.from(decoded as Map),
    );
  } on Object {
    return null;
  }
}

/// Maps a child exit to a shell exit status (signals become 128 + signal).
int sharedTestRunnerShellExit(int exit) => exit < 0 ? 128 + (-exit) : exit;

/// Reads the bounded tail of a log file.
///
/// Reads at most [sharedTestRunnerLogTailByteLimit] bytes from the end of the
/// file instead of loading the whole log, then returns the last [lines].
Future<List<String>> readSharedTestRunnerLogTail(
  String path, {
  int lines = 5,
}) async {
  RandomAccessFile? handle;
  try {
    final file = File(path);
    if (!await file.exists()) return const [];
    handle = await file.open(mode: FileMode.read);
    final length = await handle.length();
    final start = length > sharedTestRunnerLogTailByteLimit
        ? length - sharedTestRunnerLogTailByteLimit
        : 0;
    await handle.setPosition(start);
    final bytes = await handle.read(length - start);
    final text = utf8.decode(bytes, allowMalformed: true);
    final all = const LineSplitter().convert(text);
    return all.length <= lines ? all : all.sublist(all.length - lines);
  } on Object {
    return const [];
  } finally {
    try {
      await handle?.close();
    } on Object {
      // Reading the tail is diagnostic only.
    }
  }
}
