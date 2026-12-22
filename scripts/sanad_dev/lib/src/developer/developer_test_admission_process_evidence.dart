part of '../../sanad_dev_cli.dart';

/// Whether an OS process or process group is provably gone.
enum TestAdmissionProcessState { alive, gone, ambiguous }

/// Probes a process or process group without signalling it.
///
/// Only a confirmed `ESRCH` may report [TestAdmissionProcessState.gone];
/// `EPERM`, a missing probe, or any other failure is
/// [TestAdmissionProcessState.ambiguous] and keeps the reservation.
typedef TestAdmissionProcessProbe =
    TestAdmissionProcessState Function(int target, {bool group});

/// Probes a reservation for test work that escaped its recorded group.
///
/// A descendant may start a new session, so an absent group alone never proves
/// the work is gone. Only a confirmed absence may report
/// [TestAdmissionProcessState.gone]; a live or unverifiable scan keeps the
/// reservation.
typedef TestAdmissionEscapedWorkProbe =
    Future<TestAdmissionProcessState> Function(TestAdmissionLedgerEntry entry);

/// System `lsof` used to list the holders of the workload marker file.
const String testAdmissionLsofPath = '/usr/sbin/lsof';

/// Probes the workload marker file for surviving holders.
///
/// Every descendant inherits the open descriptor unless it explicitly closes
/// it, and `lsof` reports holders for every binary class - including macOS
/// platform binaries whose environment the kernel hides. Absence is proof only
/// when the file still exists and `lsof` reports no holder without errors.
Future<TestAdmissionProcessState> probeTestAdmissionMarkerFile(
  String path,
) async {
  if (!Platform.isMacOS) return TestAdmissionProcessState.ambiguous;
  if (!await File(path).exists()) {
    // An unlinked descriptor cannot be found by path, so absence is unproven.
    return TestAdmissionProcessState.ambiguous;
  }
  final ProcessResult result;
  try {
    result = await Process.run(testAdmissionLsofPath, ['-t', '--', path]);
  } on Object {
    return TestAdmissionProcessState.ambiguous;
  }
  if (result.exitCode == 0) return TestAdmissionProcessState.alive;
  // lsof exits 1 both for "no holder" and for scan errors; only a silent
  // failure is proof that nobody holds the file.
  if (result.exitCode == 1 && '${result.stderr}'.trim().isEmpty) {
    return TestAdmissionProcessState.gone;
  }
  return TestAdmissionProcessState.ambiguous;
}

/// Default escaped-work probe.
///
/// A descendant may start a new session, so an absent group alone never proves
/// the work is gone. Two channels are consulted:
///
/// * The workload marker file, held open by every descendant that did not
///   explicitly close it. On macOS `lsof` reports holders for every binary
///   class, including platform binaries whose environment is hidden.
/// * The workload environment marker. On Linux `/proc` exposes environments,
///   so absence there is proof; on macOS the environment scan is trusted only
///   when it finds the marker.
///
/// Only a channel that can actually observe absence may report
/// [TestAdmissionProcessState.gone]; otherwise the result is
/// [TestAdmissionProcessState.ambiguous] and the reservation is kept. A group
/// reservation without any marker is ambiguous too: group absence alone is
/// never safe.
Future<TestAdmissionProcessState> probeTestAdmissionEscapedWork(
  TestAdmissionLedgerEntry entry,
) async {
  final marker = entry.workMarker;
  final markerFile = entry.workMarkerFile;
  if (marker == null && markerFile == null) {
    return entry.processGroupId == null
        ? TestAdmissionProcessState.gone
        : TestAdmissionProcessState.ambiguous;
  }
  final fileState = markerFile == null
      ? null
      : await probeTestAdmissionMarkerFile(markerFile);
  final environmentAlive =
      marker != null &&
      await sharedTestRunnerMarkerProcessAlive(
        marker,
        variable: testAdmissionWorkMarkerVariable,
      );
  if (environmentAlive || fileState == TestAdmissionProcessState.alive) {
    return TestAdmissionProcessState.alive;
  }
  // The descriptor channel is sound on macOS; `/proc` makes the environment
  // channel sound on Linux. Any other combination is unproven.
  if (fileState == TestAdmissionProcessState.gone ||
      (marker != null && Platform.isLinux)) {
    return TestAdmissionProcessState.gone;
  }
  return TestAdmissionProcessState.ambiguous;
}

typedef _KillNative = Int32 Function(Int32 pid, Int32 signal);
typedef _KillDart = int Function(int pid, int signal);

_KillDart? _killProbe;
bool _killProbeResolved = false;

/// Resolves `kill(2)` once so liveness checks are a syscall, not a process.
_KillDart? _resolveKillProbe() {
  if (!_killProbeResolved) {
    _killProbeResolved = true;
    if (Platform.isMacOS || Platform.isLinux) {
      try {
        _killProbe = DynamicLibrary.process()
            .lookupFunction<_KillNative, _KillDart>('kill');
      } on Object {
        _killProbe = null;
      }
    }
  }
  return _killProbe;
}

/// True while [target] is a live process.
///
/// The CLI polls this every 50 ms while a holder runs, so POSIX uses the
/// signal-0 syscall directly and only falls back to the `kill` command when the
/// symbol is unavailable.
bool sharedTestRunnerProcessAlive(int target) {
  if (target <= 0) return false;
  final probe = _resolveKillProbe();
  if (probe != null) return probe(target, 0) == 0;
  try {
    final result = Process.runSync('kill', ['-0', '$target']);
    return result.exitCode == 0;
  } on Object {
    return false;
  }
}

/// Default probe: `kill -0` on the pid or the negated process-group id.
TestAdmissionProcessState probeTestAdmissionProcess(
  int target, {
  bool group = false,
}) {
  if (target <= 0) return TestAdmissionProcessState.ambiguous;
  final ProcessResult result;
  try {
    result = Process.runSync('kill', [
      '-0',
      '--',
      group ? '-$target' : '$target',
    ]);
  } on Object {
    return TestAdmissionProcessState.ambiguous;
  }
  if (result.exitCode == 0) return TestAdmissionProcessState.alive;
  // ESRCH is the only failure that proves absence; EPERM and every other
  // error keep the reservation because the target may still exist.
  if ('${result.stderr}'.toLowerCase().contains('no such process')) {
    return TestAdmissionProcessState.gone;
  }
  return TestAdmissionProcessState.ambiguous;
}
