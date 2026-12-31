part of '../../sanad_dev_cli.dart';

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
