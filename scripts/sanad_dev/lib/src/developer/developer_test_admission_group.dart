part of '../../sanad_dev_cli.dart';

typedef _TestAdmissionOpenNative = Int32 Function(Pointer<Uint8>, Int32);
typedef _TestAdmissionOpenDart = int Function(Pointer<Uint8>, int);
typedef _TestAdmissionMallocNative = Pointer<Uint8> Function(IntPtr);
typedef _TestAdmissionMallocDart = Pointer<Uint8> Function(int);
typedef _TestAdmissionFreeNative = Void Function(Pointer<Uint8>);
typedef _TestAdmissionFreeDart = void Function(Pointer<Uint8>);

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

/// Opens [path] without close-on-exec so every descendant inherits it.
///
/// Returns the raw descriptor, or a negative value on failure. The descriptor
/// is deliberately never closed: it is escape evidence for the whole tree
/// until the reservation is verifiably complete.
int openInheritableDescriptor(String path) {
  final libc = DynamicLibrary.process();
  final open = libc
      .lookupFunction<_TestAdmissionOpenNative, _TestAdmissionOpenDart>('open');
  final malloc = libc
      .lookupFunction<_TestAdmissionMallocNative, _TestAdmissionMallocDart>(
        'malloc',
      );
  final free = libc
      .lookupFunction<_TestAdmissionFreeNative, _TestAdmissionFreeDart>('free');
  final bytes = utf8.encode(path);
  final pointer = malloc(bytes.length + 1);
  final view = pointer.asTypedList(bytes.length + 1);
  view.setRange(0, bytes.length, bytes);
  view[bytes.length] = 0;
  try {
    return open(pointer, 0); // O_RDONLY
  } finally {
    free(pointer);
  }
}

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

/// Drains one leader output stream, forwarding every chunk to [sink].
///
/// The workload inherits these pipes, so draining must start as soon as the
/// leader starts: an undrained pipe blocks the workload after one buffer.
Future<void> collectTestAdmissionGroupOutput(
  Stream<List<int>> output,
  void Function(List<int> bytes)? sink,
) async {
  try {
    await for (final chunk in output) {
      sink?.call(chunk);
    }
  } on Object {
    // A broken pipe after process exit is not a lifecycle failure.
  }
}

/// Runs the dedicated group leader for [TestAdmissionGroupSupervisor].
///
/// The leader makes itself a session and group leader, publishes that group id
/// atomically, opens the workload marker file without close-on-exec, and waits
/// for the start permit. It starts the workload only after the permit, so
/// setup, children and retries all inherit the group and the marker, and it
/// returns the workload's exit status. EOF before the permit means the
/// supervisor is gone: nothing is started and the group drains.
Future<int> runTestAdmissionGroupLeaderCommand(List<String> args) async {
  if (args.length < 3) {
    stderr.writeln(
      'usage: $testAdmissionGroupLeaderArgument <pgid-file> <marker-file> '
      '<command> [args...]',
    );
    return testAdmissionGroupUsageExit;
  }
  final pgidFile = args[0];
  final markerFile = args[1];
  final command = args.sublist(2);
  final int groupId;
  try {
    groupId = ensureTestQueueProcessGroupLeader();
  } on TestQueueException catch (error) {
    stderr.writeln(error.message);
    return testAdmissionGroupStateErrorExit;
  }
  // Inherited by every descendant; a descriptor that is later closed only
  // weakens escape evidence, it never changes the group.
  final markerDescriptor = openInheritableDescriptor(markerFile);
  if (markerDescriptor < 0) {
    stderr.writeln('Could not open the workload marker file: $markerFile');
    return testAdmissionGroupStateErrorExit;
  }
  try {
    // Atomic publish: a reader never sees a partial group id.
    final temporary = File('$pgidFile.tmp');
    await temporary.writeAsString('$groupId\n', flush: true);
    await temporary.rename(pgidFile);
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
    required this.markerFile,
    required this.pgidFile,
    required Future<void> stdoutDone,
    required Future<void> stderrDone,
    required TestAdmissionProcessProbe probe,
    required TestAdmissionEscapedWorkProbe escapedWorkProbe,
    required Future<void> Function(Duration duration) sleep,
    required Duration poll,
  }) : _stdoutDone = stdoutDone,
       _stderrDone = stderrDone,
       _probe = probe,
       _escapedWorkProbe = escapedWorkProbe,
       _sleep = sleep,
       _poll = poll;

  final TestAdmissionGroupIdentity identity;
  final TestAdmissionLedgerLease lease;
  final Process leader;
  final String marker;
  final String markerFile;
  final String pgidFile;
  final Future<void> _stdoutDone;
  final Future<void> _stderrDone;
  final TestAdmissionProcessProbe _probe;
  final TestAdmissionEscapedWorkProbe _escapedWorkProbe;
  final Future<void> Function(Duration duration) _sleep;
  final Duration _poll;

  int get processGroupId => identity.processGroupId;

  Future<int> get exitCode => leader.exitCode;

  /// Waits for the owned tree, then releases only on verified completion.
  ///
  /// [timeout] bounds the whole wait, including the leader's own exit and the
  /// output drains. Completion needs both a confirmed absent group and no
  /// surviving marked descendant, because a child may escape the group. On
  /// timeout, or any live/ambiguous evidence, the durable charge is kept.
  Future<TestAdmissionGroupFinish> finish({
    Duration timeout = testAdmissionGroupDrainTimeout,
  }) async {
    final deadline = DateTime.now().add(timeout);
    if (await _awaitLeaderExit(deadline) == null) {
      return const TestAdmissionGroupFinish(
        TestAdmissionGroupFinishState.kept,
        'leader-running',
      );
    }
    await _awaitOutputs(deadline);
    var reason = 'group-alive';
    while (true) {
      final groupState = _safeProbe(processGroupId, group: true);
      final escapedState = groupState == TestAdmissionProcessState.gone
          ? await _safeEscapedWorkProbe()
          : TestAdmissionProcessState.alive;
      if (groupState == TestAdmissionProcessState.gone &&
          escapedState == TestAdmissionProcessState.gone) {
        final removed = await lease.release();
        await _removeFiles();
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

  /// The leader's exit status, or null when the deadline expires first.
  Future<int?> _awaitLeaderExit(DateTime deadline) async {
    final remaining = deadline.difference(DateTime.now());
    try {
      return await leader.exitCode.timeout(
        remaining.isNegative ? Duration.zero : remaining,
      );
    } on TimeoutException {
      return null;
    }
  }

  /// Waits for both output drains within the remaining bound.
  Future<void> _awaitOutputs(DateTime deadline) async {
    final remaining = deadline.difference(DateTime.now());
    final bound = remaining.isNegative ? Duration.zero : remaining;
    for (final done in [_stdoutDone, _stderrDone]) {
      try {
        await done.timeout(bound);
      } on TimeoutException {
        // A descendant may still hold the pipe; the group probe decides.
      }
    }
  }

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

  /// Removes the scratch files only after the reservation is released.
  ///
  /// A kept charge keeps its marker file: reclaim in another process needs it
  /// to prove that no escaped work survives.
  Future<void> _removeFiles() async {
    for (final path in [pgidFile, markerFile]) {
      try {
        await File(path).delete();
      } on FileSystemException {
        // Diagnostic scratch only.
      }
    }
  }
}

/// Binds each reservation to a verified, dedicated test process group.
///
/// [start] publishes and verifies the group first, then takes the durable
/// reservation, and only then sends the start permit: no workload child can
/// exist before the charge is durable. Setup, children and retries inherit the
/// group, and the workload carries a unique environment marker and an
/// inherited marker descriptor so reclaim can prove that no descendant escaped
/// it.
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
    this.stdoutSink,
    this.stderrSink,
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

  /// Receives the workload's stdout/stderr bytes; undrained pipes deadlock a
  /// verbose workload, so both streams are always consumed.
  final void Function(List<int> bytes)? stdoutSink;
  final void Function(List<int> bytes)? stderrSink;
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
    final markerFile = p.join(directory.path, 'group-$runId.mark');
    await _removeFile(pgidFile);
    try {
      await File(markerFile).writeAsString('', flush: true);
    } on FileSystemException catch (error) {
      return TestAdmissionGroupStartOutcome.failed(
        'could not create the workload marker file: ${error.message}',
      );
    }

    final Process leader;
    try {
      leader = await _startLeader(pgidFile, markerFile, runMarker);
    } on ProcessException catch (error) {
      return TestAdmissionGroupStartOutcome.failed(
        'could not start the group leader: ${error.message}',
      );
    }
    // Drain immediately: the workload inherits these pipes.
    final stdoutDone = collectTestAdmissionGroupOutput(
      leader.stdout,
      stdoutSink,
    );
    final stderrDone = collectTestAdmissionGroupOutput(
      leader.stderr,
      stderrSink,
    );

    final published = await _awaitPublishedGroup(leader, pgidFile);
    final identity = published.identity;
    if (identity == null) {
      // Never signal a group that was not verified as ours.
      leader.kill(ProcessSignal.sigkill);
      await _awaitExit(leader);
      await _awaitDrained([stdoutDone, stderrDone]);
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
        workMarkerFile: markerFile,
        ceiling: ceiling,
      );
    } on Object catch (error) {
      await _discard(identity.processGroupId, leader);
      await _awaitDrained([stdoutDone, stderrDone]);
      await _removeFile(pgidFile);
      return TestAdmissionGroupStartOutcome.failed('admission failed: $error');
    }
    final lease = admission.lease;
    if (lease == null) {
      await _discard(identity.processGroupId, leader);
      await _awaitDrained([stdoutDone, stderrDone]);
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
      await leader.stdin.close();
    } on Object {
      await _discard(identity.processGroupId, leader);
      await lease.release();
      await _awaitDrained([stdoutDone, stderrDone]);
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
        markerFile: markerFile,
        pgidFile: pgidFile,
        stdoutDone: stdoutDone,
        stderrDone: stderrDone,
        probe: probe,
        escapedWorkProbe: escapedWorkProbe,
        sleep: _sleep,
        poll: poll,
      ),
    );
  }

  Future<Process> _startLeader(
    String pgidFile,
    String markerFile,
    String runMarker,
  ) {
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
        markerFile,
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

  Future<void> _awaitDrained(List<Future<void>> drains) async {
    for (final done in drains) {
      try {
        await done.timeout(testAdmissionGroupTerminateTimeout);
      } on TimeoutException {
        // The group was terminated; a lingering holder cannot keep it alive.
      }
    }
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
