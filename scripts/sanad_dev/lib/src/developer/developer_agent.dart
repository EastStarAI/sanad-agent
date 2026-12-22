part of '../../sanad_dev_cli.dart';

bool _agentInteractiveRestartInProgress = false;

Future<void> _sendManagedAgentInteractiveKey({
  required String sanadHome,
  required int agentPort,
  required String key,
}) async {
  if (key == 'r' || key == 'R') {
    if (_agentInteractiveRestartInProgress) {
      print('\n[sanad-dev] Agent restart already in progress, ignoring key.');
      return;
    }
    _agentInteractiveRestartInProgress = true;
    try {
      await handleAgentRestart(agentPort, exitOnError: false);
    } finally {
      _agentInteractiveRestartInProgress = false;
    }
    return;
  }
  if (key != 's' && key != 'q') return;

  final record = await _readRuntimeLauncherRecordSafely(sanadHome, agentPort);
  if (record == null) {
    stderr.writeln('Agent stop refused: managed ownership is unavailable.');
    exitCode = 1;
    return;
  }
  print('\n[sanad-dev] Safe Agent stop requested.');
  final succeeded = await requestManagedComponentAction(
    record,
    action: RuntimeComponentAction.stop,
    target: RuntimeComponentTarget.agent,
  );
  if (!succeeded) exitCode = 1;
}

Future<bool> handleAgentRestart(
  int? portOverride, {
  bool force = false,
  int timeoutSeconds = 60,
  String? sanadHomePath,
  bool exitOnError = true,
  bool guardForeignActivity = true,
  bool Function() isAgentToolCall = hasAgentToolRequester,
  ForeignActivityDetector? detectActivity,
}) async {
  final instance = await selectAgentInstance(
    portOverride,
    allowStartupGrace: true,
    sanadHomePath: sanadHomePath,
    exitOnError: exitOnError,
  );
  if (instance == null) {
    if (exitOnError) exit(1);
    return false;
  }
  final runtime = await discoverSanadDevRuntime(
    callerDirectory: _callerDirectory,
    sanadHomeOverride: sanadHomePath,
  );
  if (guardForeignActivity &&
      await refuseRestartDuringForeignActivity(
        runtime: runtime,
        force: force,
        detectActivity: detectActivity,
      )) {
    return false;
  }
  final workspaceHash = runtime.worktreeId.split('-').last;
  if (instance.workspaceHash != workspaceHash) {
    stderr.writeln(
      'Agent restart aborted: port ${instance.port} belongs to workspace '
      '${instance.workspaceHash}, not ${runtime.worktreeId}. Explicit ports '
      'are diagnostic selectors and do not grant mutation ownership.',
    );
    if (exitOnError) exitCode = 1;
    return false;
  }
  final clients = await discoverClientInstances();
  final processState = selectRuntimeProcessState(
    activeAgents: [instance],
    activeClients: clients,
    runtime: runtime,
    requestedAgentPort: instance.port,
  );
  final activeHome = resolveActiveSanadHome(runtime, processState);
  final ownership = await assessRuntimeOwnership(
    runtime: runtime,
    state: processState,
    sanadHome: activeHome,
  );
  if (!ownership.isManaged) {
    stderr.writeln(
      'Agent restart aborted: runtime class is '
      '${ownership.classification.name}; a live matching sanad-dev launcher '
      'lease is required.',
    );
    // A refusal that names only the class leaves the operator without a
    // subject: the Home owner record says which process (and which launcher)
    // is actually holding the state root.
    final holder = await describeHomeHolder(activeHome);
    if (holder != null) stderr.writeln(holder);
    if (exitOnError) exitCode = 1;
    return false;
  }

  // The daemon answering now is the one about to be asked to exit. Its pid is
  // the only evidence that separates it from the replacement that inherits the
  // same launcher identity, so it is captured before the request.
  final previousDaemonPid = await readRestartBaselineDaemonPid(
    activeHome,
    instance.port,
  );

  print(
    'Sending restart request to local agent daemon on port ${instance.port}...',
  );
  final client = HttpClient();
  try {
    final restartUri = Uri.parse('http://localhost:${instance.port}/restart')
        .replace(
          queryParameters: {
            'force': force.toString(),
            'timeout_seconds': timeoutSeconds.toString(),
          },
        );
    final request = await client.postUrl(restartUri);
    await authorizeLocalGatewayRequest(request, activeHome);
    final requesterSessionId =
        Platform.environment['SANAD_REQUESTER_SESSION_ID'];
    final requesterToolCallId =
        Platform.environment['SANAD_REQUESTER_TOOL_CALL_ID'];
    if (requesterSessionId?.isNotEmpty == true) {
      request.headers.set('x-sanad-requester-session-id', requesterSessionId!);
    }
    if (requesterToolCallId?.isNotEmpty == true) {
      request.headers.set(
        'x-sanad-requester-tool-call-id',
        requesterToolCallId!,
      );
    }
    final response = await request.close().timeout(
      Duration(seconds: timeoutSeconds + 5),
    );
    final body = await response.transform(utf8.decoder).join();
    Map<String, dynamic>? data;
    try {
      final decoded = json.decode(body);
      if (decoded is Map) {
        data = Map<String, dynamic>.from(decoded);
      }
    } on FormatException {
      // Handled below as a failed restart response.
    }
    final responseData = data;
    if (response.statusCode == 200 && responseData?['success'] == true) {
      print('✓ Daemon Response: ${responseData?['message'] ?? body}');
      // A restart requested from inside one of the daemon's own sessions has a
      // circular dependency no probe can break: the daemon exits only after
      // this command's tool result is durable, and that result cannot be
      // persisted until this command returns. Waiting for the replacement here
      // would therefore wait on itself until both sides time out, so a
      // tool-origin call reports the accepted handoff and lets the supervisor
      // finish the restart. Replacement proof stays available to the operator
      // through the supervisor journal and `sanad-dev status`; every external
      // caller keeps the generation-verified probe below.
      if (isAgentToolCall()) {
        print(
          'Agent restart accepted for the requesting tool call '
          '(pre-restart owner pid ${previousDaemonPid ?? 'unknown'}); the '
          'supervisor completes it once this tool result is durable.',
        );
        print(
          'Verify the replacement with "sanad-dev status" or the supervisor '
          'journal at ${p.join(activeHome, 'logs', 'agent-supervisor.log')}.',
        );
        return true;
      }
      print(
        'Waiting for local agent daemon on port ${instance.port} to complete restart...',
      );
      // Health is not ownership. The lease names the launcher id and runtime
      // nonce that must answer here; a daemon carrying another identity is a
      // foreign owner of this port, and reporting it as a successful restart is
      // how one incident hid a two-day-old orphan supervisor.
      final record = ownership.record!;
      final probe = await waitForRestartedAgentIdentity(
        port: instance.port,
        workspaceHash: workspaceHash,
        launcherId: record.launcherId,
        runtimeNonce: record.runtimeNonce,
        sanadHome: activeHome,
        previousDaemonPid: previousDaemonPid,
        timeout: Duration(seconds: timeoutSeconds),
      );
      if (probe.matched) {
        try {
          await recordAgentRestartSourceCommit(
            record: record,
            commit: await readRuntimeSourceCommit(runtime.repositoryRoot),
          );
        } on Object catch (error) {
          // The restart is already proved; an unwritable lease only leaves the
          // reported commit stale until the next successful write.
          stderr.writeln(
            'Warning: the restarted Agent source commit was not recorded: '
            '$error',
          );
        }
        print('✓ Agent daemon restarted and healthy on port ${instance.port}.');
        return true;
      }
      if (probe.sawForeignHolder) {
        // The Home itself was handed to another process. That is the failure
        // the original incident produced for minutes, so it is named with the
        // holder rather than left to the operator's process list.
        final holder = probe.recordedHolder;
        stderr.writeln(
          'Restart failed: the Sanad Home served by port ${instance.port} is '
          'held by ${holder == null ? 'an unreadable owner record' : holder.describe()}, '
          'not by launcher ${record.launcherId} with nonce '
          '${record.runtimeNonce}; the restart did not take effect.',
        );
        stderr.writeln(
          'Stop the recorded holder from a human terminal before retrying: a '
          'foreign Agent keeps winning the Home lock on every restart.',
        );
        if (exitOnError) exitCode = 1;
        return false;
      }
      if (probe.sawForeignIdentity) {
        final foreignPid = await readRecordedDaemonPid(
          activeHome,
          instance.port,
        );
        stderr.writeln(
          'Restart failed: port ${instance.port} is served by a foreign Agent '
          '(${probe.describeObserved(pid: foreignPid)}), but the live lease '
          'names launcher ${record.launcherId} with nonce '
          '${record.runtimeNonce}; the restart did not take effect.',
        );
        stderr.writeln(
          'Check for an unrelated Agent supervision for this Sanad Home before '
          'retrying: an orphaned supervisor keeps winning the Home lock and '
          'will answer here again.',
        );
        if (exitOnError) exitCode = 1;
        return false;
      }
      stderr.writeln(
        'Restart failed: daemon accepted the request, but no replacement Agent '
        'proved launcher ${record.launcherId} on port ${instance.port} within '
        '${timeoutSeconds}s (${probe.describeStalledRestart()}).',
      );
      if (exitOnError) exitCode = 1;
      return false;
    } else {
      stderr.writeln(
        'Restart failed: '
        '${data?['message'] ?? (body.isEmpty ? 'HTTP ${response.statusCode}' : 'invalid daemon response')}',
      );
      final blockers = data?['blockers'];
      if (blockers != null) stderr.writeln('Blockers: $blockers');
      if (exitOnError) exitCode = 1;
      return false;
    }
  } on Object catch (e) {
    stderr.writeln('Agent restart request failed: $e');
    if (exitOnError) exitCode = 1;
    return false;
  } finally {
    client.close(force: true);
  }
}
