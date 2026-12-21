part of '../../sanad_dev_cli.dart';

/// The minimal environment handed to every Graphify child phase.
///
/// The queue never passes its own environment: credentials, `SANAD_HOME`,
/// runtime overrides and other Graphify tuning variables are absent. Only
/// locale, a fixed PATH, a private HOME/TMPDIR/cache and the T19 code-only
/// flags survive.
Map<String, String> testQueueGraphChildEnvironment({
  required String home,
  required String tmpDir,
  required String cacheDir,
  required String workingDirectory,
  Map<String, String>? base,
}) {
  final source = base ?? Platform.environment;
  const keep = ['LANG', 'LC_ALL', 'LC_CTYPE', 'TZ', 'SYSTEMROOT', 'WINDIR'];
  return <String, String>{
    for (final key in keep)
      if (source[key] != null) key: source[key]!,
    'PATH': '/usr/bin:/bin:/usr/sbin:/sbin',
    'HOME': home,
    'TMPDIR': tmpDir,
    'XDG_CACHE_HOME': cacheDir,
    'PWD': workingDirectory,
    'PYTHONNOUSERSITE': '1',
    'GRAPHIFY_NO_BACKUP': '1',
    'GRAPHIFY_NO_AUTO_REFRESH': '1',
  };
}

class _TestQueueGraphRun {
  const _TestQueueGraphRun({
    required this.exitCode,
    required this.timedOut,
    required this.stdout,
    required this.stderr,
    this.leftBehindGroup,
  });

  final int exitCode;
  final bool timedOut;
  final String stdout;
  final String stderr;

  /// Group id that was still alive when the reaping bound expired.
  final int? leftBehindGroup;

  String get combined => '$stdout$stderr'.trim();
}

/// Keeps only the last [limit] characters of streamed output.
class _TailText {
  _TailText(this.limit);

  final int limit;
  final StringBuffer _buffer = StringBuffer();

  void add(String chunk) {
    _buffer.write(chunk);
    final text = _buffer.toString();
    if (text.length <= limit) return;
    _buffer
      ..clear()
      ..write(text.substring(text.length - limit));
  }

  @override
  String toString() => _buffer.toString();
}

const _graphProcessWrapper = r'''
pgid_file="$1"
shift
if command -v perl >/dev/null 2>&1; then
  # perl makes this process a session and group leader; its pid, known to the
  # parent before any child exists, stays the group id across exec.
  printf '%s\n' "$$" > "$pgid_file"
  exec perl -MPOSIX -e 'POSIX::setsid() or die "setsid: $!"; exec @ARGV or exit 127;' -- "$@"
fi
set -m
"$@" &
child=$!
set +m
printf '%s\n' "$child" > "$pgid_file"
wait "$child"
exit $?
''';

void _killTestQueueProcessGroup(int pgid) {
  if (pgid <= 0) return;
  try {
    Process.killPid(-pgid, ProcessSignal.sigkill);
  } on Object {
    // Group already gone.
  }
}

Future<bool> testQueueProcessGroupAlive(int pgid) async {
  if (pgid <= 0) return false;
  try {
    final result = await Process.run('/bin/kill', ['-0', '--', '-$pgid']);
    return result.exitCode == 0;
  } on Object {
    return false;
  }
}

/// Kills a recorded process group and waits until the OS no longer reports it,
/// bounded by [reapTimeout]. Returns true when the group is gone.
Future<bool> terminateTestQueueProcessGroup(
  int pgid, {
  Duration reapTimeout = const Duration(seconds: 5),
}) async {
  _killTestQueueProcessGroup(pgid);
  final deadline = DateTime.now().add(reapTimeout);
  while (await testQueueProcessGroupAlive(pgid)) {
    if (!DateTime.now().isBefore(deadline)) {
      _killTestQueueProcessGroup(pgid);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      return !await testQueueProcessGroupAlive(pgid);
    }
    await Future<void>.delayed(const Duration(milliseconds: 25));
  }
  return true;
}

/// Runs [executable] in its own POSIX process group under [timeout].
///
/// The child group is recorded in [pgidFile] so a dead worker can clean it up.
/// On timeout the whole group is killed and reaped; after normal completion any
/// surviving descendant group member is also terminated, so nothing can keep
/// writing after the caller releases its lock.
Future<_TestQueueGraphRun> runTestQueueGraphChildGroup({
  required String executable,
  required List<String> arguments,
  required String workingDirectory,
  required Map<String, String> environment,
  required Duration timeout,
  required String pgidFile,
  Duration reapTimeout = const Duration(seconds: 3),
}) async {
  final Process process;
  try {
    process = await Process.start(
      '/bin/bash',
      [
        '-c',
        _graphProcessWrapper,
        'sanad-graph',
        pgidFile,
        executable,
        ...arguments,
      ],
      workingDirectory: workingDirectory,
      environment: environment,
      includeParentEnvironment: false,
    );
  } on ProcessException catch (error) {
    return _TestQueueGraphRun(
      exitCode: -1,
      timedOut: false,
      stdout: '',
      stderr: 'could not start child: ${error.message}',
    );
  }
  final stdoutTail = _TailText(4000);
  final stderrTail = _TailText(4000);
  final outSub = process.stdout
      .transform(const Utf8Decoder(allowMalformed: true))
      .listen(stdoutTail.add);
  final errSub = process.stderr
      .transform(const Utf8Decoder(allowMalformed: true))
      .listen(stderrTail.add);
  var timedOut = false;

  Future<void> killRecordedGroup() async {
    final pgid = await testQueueReadRecordedPgid(pgidFile);
    if (pgid != null) {
      await terminateTestQueueProcessGroup(pgid, reapTimeout: reapTimeout);
    }
  }

  final exitCode = await process.exitCode.timeout(
    timeout,
    onTimeout: () async {
      timedOut = true;
      // The wrapper becomes the group leader before it starts the tool, so its
      // pid is the group id even when the record was never written.
      await terminateTestQueueProcessGroup(
        process.pid,
        reapTimeout: reapTimeout,
      );
      await killRecordedGroup();
      try {
        process.kill(ProcessSignal.sigkill);
      } on Object {
        // Wrapper already gone.
      }
      final code = await process.exitCode;
      // The wrapper may have spawned the child just as the timeout fired.
      await killRecordedGroup();
      return code;
    },
  );
  try {
    await Future.wait([
      outSub.asFuture<void>().catchError((Object _) {}),
      errSub.asFuture<void>().catchError((Object _) {}),
    ]).timeout(const Duration(milliseconds: 200));
  } on Object {
    // Streams close when the group is killed; bounded anyway.
  }
  await outSub.cancel();
  await errSub.cancel();
  final recorded = await testQueueReadRecordedPgid(pgidFile);
  int? leftBehind;
  if (recorded != null) {
    if (await testQueueProcessGroupAlive(recorded)) {
      final gone = await terminateTestQueueProcessGroup(
        recorded,
        reapTimeout: reapTimeout,
      );
      if (!gone) leftBehind = recorded;
    }
  }
  if (leftBehind == null) {
    try {
      await File(pgidFile).delete();
    } on FileSystemException {
      // Scratch record already gone.
    }
  }
  return _TestQueueGraphRun(
    exitCode: exitCode,
    timedOut: timedOut,
    stdout: stdoutTail.toString(),
    stderr: stderrTail.toString(),
    leftBehindGroup: leftBehind,
  );
}

/// Reads the child group id recorded by the wrapper; null while absent.
Future<int?> testQueueReadRecordedPgid(String pgidFile) async {
  try {
    final file = File(pgidFile);
    if (!await file.exists()) return null;
    final value = int.tryParse((await file.readAsString()).trim());
    if (value != null && value > 0) return value;
  } on Object {
    // Unreadable record: treat as not recorded yet.
  }
  return null;
}

/// Crash cleanup: terminates a graph process group recorded in the queue state
/// directory by a previous worker that died mid-refresh, then clears its
/// isolated run directory. Called by the worker before claiming any job.
Future<void> cleanupAbandonedTestQueueGraphGroup(
  TestQueueContext context,
) async {
  final file = File(context.graphRebuildPgidFile);
  if (await file.exists()) {
    final pgid = await testQueueReadRecordedPgid(file.path);
    if (pgid != null && !await terminateTestQueueProcessGroup(pgid)) {
      // The group survived the reap bound: keep the record and its scratch
      // directory so the next sweep can try again.
      return;
    }
    try {
      await file.delete();
    } on FileSystemException {
      // Already removed.
    }
  }
  final runDir = Directory(context.graphRebuildRunDir);
  if (await runDir.exists()) {
    try {
      await runDir.delete(recursive: true);
    } on FileSystemException {
      // Best-effort scratch cleanup.
    }
  }
}
