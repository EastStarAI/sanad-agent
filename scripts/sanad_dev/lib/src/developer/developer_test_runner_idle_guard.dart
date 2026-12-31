part of '../../sanad_dev_cli.dart';

/// Internal first argument that runs one workload as its own process-group
/// leader, so an idle test can be ended with its whole group.
const String sharedTestRunnerWorkloadLeaderArgument =
    '__test-runner-workload-leader';

/// Grace between SIGTERM and SIGKILL when the idle stop ends a group.
const Duration sharedTestRunnerIdleStopGrace = Duration(seconds: 5);

/// Idle stop policy from the diagnostic overrides, or the production defaults.
({Duration timeout, Duration poll}) sharedTestRunnerIdlePolicy(
  Map<String, String> environment,
) {
  Duration read(String name, Duration fallback) {
    final raw = environment[name]?.trim();
    if (raw == null || raw.isEmpty) return fallback;
    final millis = int.tryParse(raw);
    if (millis == null || millis < 1) {
      throw const SharedTestRunnerException(
        'SANAD_DEV_TEST_RUNNER_IDLE_TIMEOUT_MS and '
        'SANAD_DEV_TEST_RUNNER_IDLE_POLL_MS must be positive integers.',
        exitStatus: sharedTestRunnerStateErrorExit,
      );
    }
    return Duration(milliseconds: millis);
  }

  return (
    timeout: read(sharedTestRunnerIdleTimeoutVariable, sharedTestRunnerIdleTimeout),
    poll: read(sharedTestRunnerIdlePollVariable, sharedTestRunnerIdlePollInterval),
  );
}

/// Parses one `ps -o time=` CPU-time field into seconds.
num? parseSharedTestRunnerCpuTime(String raw) {
  final text = raw.trim();
  if (text.isEmpty) return null;
  var days = 0;
  var rest = text;
  final dash = text.indexOf('-');
  if (dash > 0) {
    days = int.tryParse(text.substring(0, dash)) ?? -1;
    if (days < 0) return null;
    rest = text.substring(dash + 1);
  }
  final parts = rest.split(':');
  if (parts.isEmpty || parts.length > 3) return null;
  var seconds = 0.0;
  for (final part in parts) {
    final value = double.tryParse(part);
    if (value == null || value < 0) return null;
    seconds = seconds * 60 + value;
  }
  return seconds + days * 86400;
}

/// Summed CPU seconds of every process in [processGroupId], or null when the
/// group has no process yet or the sample is unreadable.
Future<num?> sampleSharedTestRunnerGroupCpu(int processGroupId) async {
  try {
    final result = await Process.run('ps', ['-axww', '-o', 'pgid=,time=']);
    if (result.exitCode != 0) return null;
    num total = 0;
    var found = false;
    for (final line in result.stdout.toString().split('\n')) {
      final parts = line.trim().split(RegExp(r'\s+'));
      if (parts.length < 2) continue;
      if (int.tryParse(parts[0]) != processGroupId) continue;
      final seconds = parseSharedTestRunnerCpuTime(parts[1]);
      if (seconds != null) {
        total += seconds;
        found = true;
      }
    }
    return found ? total : null;
  } on Object {
    return null;
  }
}

/// Dispatches internal holder and leader entry points before normal parsing.
Future<bool> dispatchSharedTestRunnerInternalEntry(List<String> args) async {
  if (args.isEmpty) return false;
  if (args.first == sharedTestRunnerHolderArgument) {
    exit(await runSharedTestRunnerHolderCommand(args.sublist(1)));
  }
  if (args.first == testAdmissionGroupLeaderArgument) {
    exit(await runTestAdmissionGroupLeaderCommand(args.sublist(1)));
  }
  if (args.first == sharedTestRunnerWorkloadLeaderArgument) {
    exit(await runSharedTestRunnerWorkloadLeaderCommand(args.sublist(1)));
  }
  return false;
}

/// Runs one workload command as its own process-group leader.
Future<int> runSharedTestRunnerWorkloadLeaderCommand(List<String> args) async {
  if (args.isEmpty) return sharedTestRunnerUnsupportedExit;
  try {
    ensureTestQueueProcessGroupLeader();
  } on TestQueueException catch (error) {
    stderr.writeln(error.message);
    return sharedTestRunnerUnsupportedExit;
  }
  try {
    final process = await Process.start(
      args.first,
      args.sublist(1),
      mode: ProcessStartMode.inheritStdio,
    );
    return await process.exitCode;
  } on ProcessException catch (error) {
    stderr.writeln('Could not start the test workload: ${error.message}');
    return sharedTestRunnerUnsupportedExit;
  }
}

/// Supervises the started workload group until it exits, ending the whole
/// group when it writes no output and uses no CPU for the idle timeout.
///
/// Output is forwarded through [onOutput] and every output byte counts as
/// activity. The group is identified by the leader pid; the idle clock starts
/// only after the leader has published that group, and an unreadable or
/// vanished CPU sample is never proof of idleness.
Future<int> superviseSharedTestRunnerWorkload({
  required Process process,
  required ({Duration timeout, Duration poll}) idle,
  required void Function(List<int> bytes) onOutput,
  required Future<void> Function(String note) writeFinalNote,
  required String testLabel,
}) async {
  // The leader made itself the process-group leader, so its pid is the group.
  final groupId = process.pid;
  var lastActivityAt = DateTime.now();
  void touch() {
    lastActivityAt = DateTime.now();
  }

  final outputDone = process.stdout
      .listen((bytes) {
        touch();
        onOutput(bytes);
      })
      .asFuture<void>();
  final errorDone = process.stderr
      .listen((bytes) {
        touch();
        onOutput(bytes);
      })
      .asFuture<void>();
  final exitFuture = process.exitCode;
  var rawExit = sharedTestRunnerIdleStopExit;
  var exited = false;
  var idleStopped = false;
  // Wait until the leader published its own group: the idle clock starts when
  // the workload's group exists, never during leader startup.
  num? lastCpu;
  while (lastCpu == null && !exited) {
    final tick = await Future.any<Object?>([
      exitFuture.then<Object?>((value) => value),
      Future<Object?>.delayed(idle.poll, () => null),
    ]);
    if (tick is int) {
      rawExit = tick;
      exited = true;
      break;
    }
    lastCpu = await sampleSharedTestRunnerGroupCpu(groupId);
    if (lastCpu != null) lastActivityAt = DateTime.now();
  }
  while (!exited && !idleStopped) {
    final tick = await Future.any<Object?>([
      exitFuture.then<Object?>((value) => value),
      Future<Object?>.delayed(idle.poll, () => null),
    ]);
    if (tick is int) {
      rawExit = tick;
      exited = true;
      break;
    }
    final cpu = await sampleSharedTestRunnerGroupCpu(groupId);
    final now = DateTime.now();
    if (cpu == null) {
      // An unreadable or vanished group sample is never proof of idleness.
      continue;
    }
    if (lastCpu == null || cpu > lastCpu + 0.01) {
      lastCpu = cpu;
      lastActivityAt = now;
      continue;
    }
    if (now.difference(lastActivityAt) >= idle.timeout) {
      idleStopped = true;
    }
  }
  if (idleStopped) {
    try {
      Process.killPid(-groupId, ProcessSignal.sigterm);
    } on Object {
      // The group may already be gone.
    }
    var leaderExited = false;
    try {
      rawExit = await exitFuture.timeout(sharedTestRunnerIdleStopGrace);
      leaderExited = true;
    } on TimeoutException {
      rawExit = sharedTestRunnerIdleStopExit;
    }
    // A leader that exits on SIGTERM can leave a group member that ignores it
    // holding the pipes and the marker, so the rest of the group is killed
    // too; an already absent group is never signalled.
    if (await sampleSharedTestRunnerGroupCpu(groupId) != null) {
      try {
        Process.killPid(-groupId, ProcessSignal.sigkill);
      } on Object {
        // The group may already be gone.
      }
    }
    if (!leaderExited) {
      try {
        rawExit = await exitFuture.timeout(sharedTestRunnerIdleStopGrace);
      } on TimeoutException {
        rawExit = sharedTestRunnerIdleStopExit;
      }
    }
    if (rawExit == 0) rawExit = sharedTestRunnerIdleStopExit;
    final waited = idle.timeout.inMinutes >= 1
        ? '${idle.timeout.inMinutes} minutes'
        : '${idle.timeout.inMilliseconds} ms';
    await writeFinalNote(
      'test idle stop: $testLabel wrote no output and used no CPU for '
      '$waited; stopped process group $groupId',
    );
  }
  await outputDone;
  await errorDone;
  return rawExit;
}
