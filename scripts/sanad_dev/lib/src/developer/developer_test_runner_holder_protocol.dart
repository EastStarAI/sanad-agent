part of '../../sanad_dev_cli.dart';

/// Builds one holder request with the caller's worktree, branch and bounded
/// test arguments, so the CLI stays a thin parser.
Future<SharedTestRunnerRequest> buildSharedTestRunnerRequest({
  required String rootDirectory,
  required String packageDirectory,
  required String packageKind,
  required bool flutter,
  required String fvm,
  required List<String> testArguments,
  required String logPath,
  required String statusPath,
  required String runId,
  required String workspaceRoot,
}) async {
  String? branch;
  try {
    final count = _sharedTestRunnerGitConfigCount(
      Platform.environment['GIT_CONFIG_COUNT'],
    );
    final result = await Process.run(
      'git',
      ['-C', workspaceRoot, 'rev-parse', '--abbrev-ref', 'HEAD'],
      environment: {'GIT_CONFIG_COUNT': '$count'},
    );
    if (result.exitCode == 0) {
      final raw = result.stdout.toString().trim();
      if (raw.isNotEmpty && raw != 'HEAD') branch = raw;
    }
  } on ProcessException {
    branch = null;
  }
  return SharedTestRunnerRequest(
    rootDirectory: rootDirectory,
    packageDirectory: packageDirectory,
    packageKind: packageKind,
    flutter: flutter,
    fvm: fvm,
    testArguments: testArguments,
    logPath: logPath,
    statusPath: statusPath,
    runId: runId,
    worktree: workspaceRoot,
    branch: branch,
    tests: sharedTestRunnerRecordTests(
      packageDirectory: packageDirectory,
      arguments: testArguments,
    ),
  );
}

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
    this.worktree = '',
    this.branch,
    this.tests = '',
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

  /// Worktree directory and branch the run belonged to, and the bounded
  /// package-relative test arguments, recorded for the timing report.
  final String worktree;
  final String? branch;
  final String tests;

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
    if (worktree.isNotEmpty) 'worktree': worktree,
    if (branch != null) 'branch': branch,
    if (tests.isNotEmpty) 'tests': tests,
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
        worktree: json['worktree'] as String? ?? '',
        branch: json['branch'] as String?,
        tests: json['tests'] as String? ?? '',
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

String _sharedTestRunnerWaitLine(SharedTestRunnerStatus status) {
  final reason = status.message;
  if (reason == null) {
    return 'test queue: waiting for a slot '
        '(busy ${status.busy}/${status.limit})';
  }
  if (reason == _sharedTestRunnerPackageLockWait) {
    return 'test queue: waiting for the package lock';
  }
  return 'test queue: waiting for admission (up to '
      '${testQueueAdmissionWaitLimit.inMinutes} min): $reason';
}

/// Reads the status only when [stamp] changed, when [force]d, or after a
/// failed read, which keeps [stamp] so the next poll retries it.
({String stamp, SharedTestRunnerStatus? status})
readChangedSharedTestRunnerStatus(
  String statusPath,
  String stamp, {
  bool force = false,
}) {
  final stat = File(statusPath).statSync();
  final current = stat.type == FileSystemEntityType.notFound
      ? ''
      : '${stat.modified.microsecondsSinceEpoch}:${stat.size}';
  if (!force && current == stamp) return (stamp: stamp, status: null);
  final status = readSharedTestRunnerStatusSync(statusPath);
  return (stamp: status == null ? stamp : current, status: status);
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

/// Prints one finished run's bounded log tail and final status line.
Future<void> _reportSharedTestRunnerDone(
  SharedTestRunnerStatus status,
  String logPath,
) async {
  for (final line in await readSharedTestRunnerLogTail(logPath)) {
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
