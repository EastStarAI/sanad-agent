part of '../../sanad_dev_cli.dart';

/// Internal first argument that runs one dedicated test process-group leader.
///
/// The leader is the only member of a fresh session and group; it publishes
/// that group id and waits for the start permit before any workload child
/// exists.
const String testAdmissionGroupLeaderArgument = '__test-admission-group-leader';

/// The exact stdin line that permits the leader to start the workload.
const String testAdmissionGroupPermit = 'start';

/// Exit status for a malformed leader invocation.
const int testAdmissionGroupUsageExit = 64;

/// Exit status when the workload cannot be started on this host.
const int testAdmissionGroupUnsupportedExit = 69;

/// Exit status when the supervisor disappeared before the start permit.
///
/// No workload child was started, so the group drains instead of running work
/// without a durable reservation.
const int testAdmissionGroupAbandonedExit = 70;

/// Exit status when the leader cannot establish or publish its group.
const int testAdmissionGroupStateErrorExit = 74;

/// How often the supervisor and leader poll for a published file.
const Duration testAdmissionGroupPollInterval = Duration(milliseconds: 20);

/// Bound on waiting for the leader to publish a verified dedicated group id.
const Duration testAdmissionGroupPublishTimeout = Duration(seconds: 20);

/// Bound on waiting for the owned tree after the workload exits.
const Duration testAdmissionGroupDrainTimeout = Duration(seconds: 30);

/// Bound on terminating and reaping a group this process owns.
const Duration testAdmissionGroupTerminateTimeout = Duration(seconds: 5);

/// True only when [processGroupId] is a live group led by [leaderPid] and is
/// not the caller's own group.
///
/// A dedicated test group is never a borrowed group: not the interactive
/// shell's, the queue worker's, or the supervisor's. A reused or unverifiable
/// identity is rejected here and kept by reclaim later, never treated as free.
bool verifyTestAdmissionGroupIdentity({
  required int processGroupId,
  required int leaderPid,
  required int callerProcessGroupId,
  required TestAdmissionProcessProbe probe,
}) {
  if (processGroupId <= 0 || leaderPid <= 0) return false;
  if (processGroupId != leaderPid) return false;
  if (processGroupId == callerProcessGroupId) return false;
  final TestAdmissionProcessState state;
  try {
    state = probe(processGroupId, group: true);
  } on Object {
    return false;
  }
  return state == TestAdmissionProcessState.alive;
}

/// Waits for the start permit line; false on EOF or any other first line.
Future<bool> waitForTestAdmissionGroupPermit(Stream<List<int>> input) async {
  await for (final line
      in input.transform(utf8.decoder).transform(const LineSplitter())) {
    return line.trim() == testAdmissionGroupPermit;
  }
  return false;
}

/// Runs the dedicated group leader for [TestAdmissionGroupSupervisor].
///
/// The leader makes itself a session and group leader, publishes that group id,
/// and waits for the start permit. It starts the workload only after the
/// permit, so setup, children and retries all inherit the group, and it returns
/// the workload's exit status. EOF before the permit means the supervisor is
/// gone: nothing is started and the group drains.
Future<int> runTestAdmissionGroupLeaderCommand(List<String> args) async {
  if (args.length < 2) {
    stderr.writeln(
      'usage: $testAdmissionGroupLeaderArgument <pgid-file> <command> '
      '[args...]',
    );
    return testAdmissionGroupUsageExit;
  }
  final pgidFile = args.first;
  final command = args.sublist(1);
  final int groupId;
  try {
    groupId = ensureTestQueueProcessGroupLeader();
  } on TestQueueException catch (error) {
    stderr.writeln(error.message);
    return testAdmissionGroupStateErrorExit;
  }
  try {
    await File(pgidFile).writeAsString('$groupId\n', flush: true);
  } on FileSystemException catch (error) {
    stderr.writeln(
      'Could not publish the test process group: ${error.message}',
    );
    return testAdmissionGroupStateErrorExit;
  }
  if (!await waitForTestAdmissionGroupPermit(stdin)) {
    return testAdmissionGroupAbandonedExit;
  }
  try {
    final process = await Process.start(
      command.first,
      command.sublist(1),
      mode: ProcessStartMode.inheritStdio,
    );
    return await process.exitCode;
  } on ProcessException catch (error) {
    stderr.writeln('Could not start the test workload: ${error.message}');
    return testAdmissionGroupUnsupportedExit;
  }
}

/// The verified identity of one dedicated test process group.
class TestAdmissionGroupIdentity {
  const TestAdmissionGroupIdentity({
    required this.processGroupId,
    required this.leaderPid,
  });

  final int processGroupId;
  final int leaderPid;
}

/// Why a supervised group did or did not start.
enum TestAdmissionGroupStartState { started, denied, failed }

/// One bounded start attempt of a supervised group.
class TestAdmissionGroupStartOutcome {
  const TestAdmissionGroupStartOutcome._(this.state, {this.run, this.reason});

  const TestAdmissionGroupStartOutcome.started(TestAdmissionGroupRun run)
    : this._(TestAdmissionGroupStartState.started, run: run);

  const TestAdmissionGroupStartOutcome.denied(String reason)
    : this._(TestAdmissionGroupStartState.denied, reason: reason);

  const TestAdmissionGroupStartOutcome.failed(String reason)
    : this._(TestAdmissionGroupStartState.failed, reason: reason);

  final TestAdmissionGroupStartState state;
  final TestAdmissionGroupRun? run;
  final String? reason;

  bool get started => state == TestAdmissionGroupStartState.started;
}

/// Why a supervised group was or was not released.
enum TestAdmissionGroupFinishState { released, kept }

/// The result of checking one owned test tree.
class TestAdmissionGroupFinish {
  const TestAdmissionGroupFinish(this.state, this.reason);

  final TestAdmissionGroupFinishState state;
  final String reason;

  bool get released => state == TestAdmissionGroupFinishState.released;
}

/// One started workload bound to a durable reservation and its group.
///
/// Release is never automatic: only [finish] may release, and only after the
/// owned tree is verified complete. A crashed supervisor closes its ledger lock
/// but leaves the reservation charged, and reclaim later frees it only on the
/// same verified-completion evidence.
class TestAdmissionGroupRun {
  TestAdmissionGroupRun._({
    required this.identity,
    required this.lease,
    required this.leader,
    required this.marker,
    required this.pgidFile,
    required TestAdmissionProcessProbe probe,
    required TestAdmissionEscapedWorkProbe escapedWorkProbe,
    required Future<void> Function(Duration duration) sleep,
    required Duration poll,
  }) : _probe = probe,
       _escapedWorkProbe = escapedWorkProbe,
       _sleep = sleep,
       _poll = poll;

  final TestAdmissionGroupIdentity identity;
  final TestAdmissionLedgerLease lease;
  final Process leader;
  final String marker;
  final String pgidFile;
  final TestAdmissionProcessProbe _probe;
  final TestAdmissionEscapedWorkProbe _escapedWorkProbe;
  final Future<void> Function(Duration duration) _sleep;
  final Duration _poll;

  int get processGroupId => identity.processGroupId;

  Future<int> get exitCode => leader.exitCode;

  /// Waits for the owned tree, then releases only on verified completion.
  ///
  /// Completion needs both a confirmed absent group and no surviving marked
  /// descendant, because a child may escape the group. On timeout, or any
  /// live/ambiguous evidence, the durable charge is kept.
  Future<TestAdmissionGroupFinish> finish({
    Duration timeout = testAdmissionGroupDrainTimeout,
  }) async {
    await leader.exitCode;
    final deadline = DateTime.now().add(timeout);
    var reason = 'group-alive';
    while (true) {
      final groupState = _safeProbe(processGroupId, group: true);
      final escapedState = groupState == TestAdmissionProcessState.gone
          ? await _safeEscapedWorkProbe()
          : TestAdmissionProcessState.alive;
      if (groupState == TestAdmissionProcessState.gone &&
          escapedState == TestAdmissionProcessState.gone) {
        final removed = await lease.release();
        await _removePgidFile();
        return TestAdmissionGroupFinish(
          TestAdmissionGroupFinishState.released,
          removed ? 'verified-complete' : 'already-released',
        );
      }
      reason = _describeKeptTree(groupState, escapedState);
      if (!DateTime.now().isBefore(deadline)) {
        return TestAdmissionGroupFinish(
          TestAdmissionGroupFinishState.kept,
          reason,
        );
      }
      await _sleep(_poll);
    }
  }

  /// Leaves the reservation charged without releasing it.
  ///
  /// This is the explicit form of a crash: closing the ledger lock never
  /// removes a reservation, so only later reclaim can free it.
  Future<void> abandon() => _removePgidFile();

  String _describeKeptTree(
    TestAdmissionProcessState group,
    TestAdmissionProcessState escaped,
  ) {
    if (group == TestAdmissionProcessState.alive) return 'group-alive';
    if (group == TestAdmissionProcessState.ambiguous) {
      return 'group-unverifiable';
    }
    if (escaped == TestAdmissionProcessState.alive) {
      return 'escaped-work-alive';
    }
    return 'escaped-work-unverifiable';
  }

  TestAdmissionProcessState _safeProbe(int target, {required bool group}) {
    try {
      return _probe(target, group: group);
    } on Object {
      return TestAdmissionProcessState.ambiguous;
    }
  }

  Future<TestAdmissionProcessState> _safeEscapedWorkProbe() async {
    try {
      return await _escapedWorkProbe(lease.entry);
    } on Object {
      return TestAdmissionProcessState.ambiguous;
    }
  }

  Future<void> _removePgidFile() async {
    try {
      await File(pgidFile).delete();
    } on FileSystemException {
      // Diagnostic scratch only.
    }
  }
}

/// Binds each reservation to a verified, dedicated test process group.
///
/// [start] publishes and verifies the group first, then takes the durable
/// reservation, and only then sends the start permit: no workload child can
/// exist before the charge is durable. Setup, children and retries inherit the
/// group, and the workload carries a unique marker so reclaim can prove that no
/// descendant escaped it.
class TestAdmissionGroupSupervisor {
  TestAdmissionGroupSupervisor({
    required this.ledger,
    required this.command,
    required this.runId,
    required this.kind,
    required this.scratchDirectory,
    this.proposals = const [],
    this.ceiling,
    this.marker,
    this.environment,
    this.workingDirectory,
    this.leaderScript,
    this.dartExecutable,
    this.probe = probeTestAdmissionProcess,
    this.escapedWorkProbe = probeTestAdmissionEscapedWork,
    Future<void> Function(Duration duration)? sleep,
    this.poll = testAdmissionGroupPollInterval,
    this.publishTimeout = testAdmissionGroupPublishTimeout,
  }) : _sleep = sleep ?? Future<void>.delayed;

  final TestAdmissionLedger ledger;
  final List<String> command;
  final String runId;
  final String kind;
  final String scratchDirectory;
  final List<TestAdmissionProposal> proposals;
  final int? ceiling;
  final String? marker;
  final Map<String, String>? environment;
  final String? workingDirectory;

  /// Path of the CLI library when this process is not a native executable.
  final String? leaderScript;
  final String? dartExecutable;
  final TestAdmissionProcessProbe probe;
  final TestAdmissionEscapedWorkProbe escapedWorkProbe;
  final Future<void> Function(Duration duration) _sleep;
  final Duration poll;
  final Duration publishTimeout;

  /// Starts the gate, admits the reservation, and then permits the workload.
  Future<TestAdmissionGroupStartOutcome> start() async {
    ensureTestQueuePosixPlatform();
    final runMarker = marker ?? '$runId-$pid';
    final directory = Directory(scratchDirectory);
    try {
      await directory.create(recursive: true);
    } on FileSystemException catch (error) {
      return TestAdmissionGroupStartOutcome.failed(
        'could not create the group scratch directory: ${error.message}',
      );
    }
    final pgidFile = p.join(directory.path, 'group-$runId.pgid');
    await _removeFile(pgidFile);

    final Process leader;
    try {
      leader = await _startLeader(pgidFile, runMarker);
    } on ProcessException catch (error) {
      return TestAdmissionGroupStartOutcome.failed(
        'could not start the group leader: ${error.message}',
      );
    }

    final published = await _awaitPublishedGroup(leader, pgidFile);
    final identity = published.identity;
    if (identity == null) {
      // Never signal a group that was not verified as ours.
      leader.kill(ProcessSignal.sigkill);
      await _awaitExit(leader);
      await _removeFile(pgidFile);
      return TestAdmissionGroupStartOutcome.failed(
        'the group leader never published a verified dedicated process group: '
        '${published.reason ?? 'unknown'}',
      );
    }

    final TestAdmissionLedgerOutcome admission;
    try {
      admission = await ledger.admit(
        runId: runId,
        kind: kind,
        proposals: proposals,
        processGroupId: identity.processGroupId,
        workMarker: runMarker,
        ceiling: ceiling,
      );
    } on Object catch (error) {
      await _discard(identity.processGroupId, leader);
      await _removeFile(pgidFile);
      return TestAdmissionGroupStartOutcome.failed('admission failed: $error');
    }
    final lease = admission.lease;
    if (lease == null) {
      await _discard(identity.processGroupId, leader);
      await _removeFile(pgidFile);
      return TestAdmissionGroupStartOutcome.denied(
        admission.waitReason ?? 'no-capacity',
      );
    }

    // The start permit strictly follows the durable reservation. A failed
    // permit leaves no workload child, so the verified-empty group is safe to
    // terminate and the charge is released.
    try {
      leader.stdin.writeln(testAdmissionGroupPermit);
      await leader.stdin.flush();
    } on Object {
      await _discard(identity.processGroupId, leader);
      await lease.release();
      await _removeFile(pgidFile);
      return const TestAdmissionGroupStartOutcome.failed(
        'the group leader refused the start permit',
      );
    }

    return TestAdmissionGroupStartOutcome.started(
      TestAdmissionGroupRun._(
        identity: identity,
        lease: lease,
        leader: leader,
        marker: runMarker,
        pgidFile: pgidFile,
        probe: probe,
        escapedWorkProbe: escapedWorkProbe,
        sleep: _sleep,
        poll: poll,
      ),
    );
  }

  Future<Process> _startLeader(String pgidFile, String runMarker) {
    final scriptPath = leaderScript ?? Platform.script.toFilePath();
    final executable = dartExecutable ?? Platform.resolvedExecutable;
    final native = sanadDevUsesNativeRuntimeExecutable(
      executablePath: executable,
      scriptPath: scriptPath,
    );
    return Process.start(
      executable,
      [
        if (!native) scriptPath,
        testAdmissionGroupLeaderArgument,
        pgidFile,
        ...command,
      ],
      workingDirectory: workingDirectory ?? Directory.current.path,
      environment: {
        ...Platform.environment,
        ...?environment,
        testAdmissionWorkMarkerVariable: runMarker,
      },
    );
  }

  Future<({TestAdmissionGroupIdentity? identity, String? reason})>
  _awaitPublishedGroup(Process leader, String pgidFile) async {
    var leaderExited = false;
    unawaited(leader.exitCode.then((_) => leaderExited = true));
    final callerGroup = currentProcessGroupId();
    final deadline = DateTime.now().add(publishTimeout);
    while (!leaderExited && DateTime.now().isBefore(deadline)) {
      final file = File(pgidFile);
      if (await file.exists()) {
        final processGroupId = int.tryParse((await file.readAsString()).trim());
        if (processGroupId == null) {
          // The leader may still be writing the file; retry until the bound.
          await _sleep(poll);
          continue;
        }
        if (!verifyTestAdmissionGroupIdentity(
          processGroupId: processGroupId,
          leaderPid: leader.pid,
          callerProcessGroupId: callerGroup,
          probe: probe,
        )) {
          return (
            identity: null,
            reason:
                'group $processGroupId is not a live dedicated group led '
                'by ${leader.pid}',
          );
        }
        return (
          identity: TestAdmissionGroupIdentity(
            processGroupId: processGroupId,
            leaderPid: leader.pid,
          ),
          reason: null,
        );
      }
      await _sleep(poll);
    }
    if (leaderExited) {
      final exit = await leader.exitCode;
      return (identity: null, reason: 'leader exited with $exit');
    }
    return (identity: null, reason: 'publish timeout');
  }

  /// Terminates a group this supervisor verified, then reaps its leader.
  Future<void> _discard(int processGroupId, Process leader) async {
    if (processGroupId > 0) {
      try {
        Process.killPid(-processGroupId, ProcessSignal.sigkill);
      } on Object {
        // Group already gone.
      }
      final deadline = DateTime.now().add(testAdmissionGroupTerminateTimeout);
      while (DateTime.now().isBefore(deadline) &&
          _safeProbe(processGroupId, group: true) !=
              TestAdmissionProcessState.gone) {
        await _sleep(testAdmissionGroupPollInterval);
      }
    }
    await _awaitExit(leader);
  }

  Future<void> _awaitExit(Process process) async {
    try {
      await process.exitCode.timeout(testAdmissionGroupTerminateTimeout);
    } on TimeoutException {
      // The OS reaps it; nothing else can be proven here.
    }
  }

  Future<void> _removeFile(String path) async {
    try {
      await File(path).delete();
    } on FileSystemException {
      // Diagnostic scratch only.
    }
  }

  TestAdmissionProcessState _safeProbe(int target, {required bool group}) {
    try {
      return probe(target, group: group);
    } on Object {
      return TestAdmissionProcessState.ambiguous;
    }
  }
}
