part of '../../../sanad_dev_cli.dart';

/// Source commit `status` reports for the live runtime.
///
/// The launcher lease is authoritative when it recorded a commit. A lease from
/// before that field, or no lease at all, falls back to the worktree `HEAD`
/// rather than printing a placeholder, so the line always names a real commit.
Future<String> resolveStatusSourceCommit({
  required String recordedCommit,
  required Future<String> Function() readHeadCommit,
}) async {
  final recorded = recordedCommit.trim();
  if (recorded.isNotEmpty) return recorded;
  return (await readHeadCommit()).trim();
}

/// The `worktree=` value `status` prints for one managed Client.
///
/// A linked worktree carries its own name define; a non-linked checkout prints
/// `primary`, the same namespace its runtime id uses. The old `main` fallback
/// read like a branch fact and hid the rename a detached HEAD caused.
String runtimeWorktreeLabel(String? marker, {required bool isLinkedWorktree}) {
  final label = marker?.trim() ?? '';
  if (label.isNotEmpty) return label;
  return isLinkedWorktree ? 'main' : 'primary';
}

/// Returns the recorded Agent PID only when its port timed out, the Home
/// owner record matches the launcher lease, the PID is alive, and its command
/// is an Agent daemon. A gone, reused, or foreign process returns null.
Future<int?> readUnansweredRecordedAgentPid({
  required String sanadHome,
  required Iterable<int> candidatePorts,
  Future<bool> Function(int? pid) processRunning = isProcessRunning,
  Future<String?> Function(int pid) processIdentity = readProcessIdentity,
}) async {
  final holder = await readAgentOwnershipSnapshot(sanadHome);
  final holderPid = holder?.pid;
  if (holder == null || holderPid == null || !holder.isManaged) return null;
  for (final port in candidatePorts.toSet()) {
    if (port <= 0) continue;
    final record = await _readRuntimeLauncherRecordSafely(sanadHome, port);
    if (record == null ||
        record.agentPort != port ||
        !equivalentPaths(record.sanadHome, sanadHome)) {
      continue;
    }
    if (holder.launcherId != record.launcherId ||
        holder.runtimeNonce != record.runtimeNonce) {
      continue;
    }
    if (!await processRunning(holderPid)) return null;
    if (!isAgentRuntimeCommand(await processIdentity(holderPid))) return null;
    return holderPid;
  }
  return null;
}

/// `sanad-dev status` is strictly read-only.
///
/// It performs discovery, reads the launcher lease, and prints the runtime
/// projection. It never starts, stops, restarts, repairs, or bootstraps
/// anything, so it is always safe to call while another agent is working in the
/// same worktree.
Future<void> handleRuntimeStatus({
  int? portOverride,
  String? sanadHomePath,
  Future<List<AgentInstance>> Function({
    String? sanadHomeOverride,
    SanadDevRuntime? runtime,
    Set<int>? timedOutPorts,
  })?
  discoverAgents,
  Future<List<ClientInstance>> Function({SanadDevRuntime? runtime})?
  discoverClients,
  Future<bool> Function(int? pid) processRunning = isProcessRunning,
  Future<String?> Function(int pid) processIdentity = readProcessIdentity,
}) async {
  final runtime = await discoverSanadDevRuntime(
    callerDirectory: _callerDirectory,
    sanadHomeOverride: sanadHomePath,
  );
  final timedOutPorts = <int>{};
  final agentsFuture = discoverAgents != null
      ? discoverAgents(
          sanadHomeOverride: sanadHomePath,
          runtime: runtime,
          timedOutPorts: timedOutPorts,
        )
      : discoverAgentInstances(
          sanadHomeOverride: sanadHomePath,
          runtime: runtime,
          timedOutPorts: timedOutPorts,
        );
  final clientsFuture = discoverClients != null
      ? discoverClients(runtime: runtime)
      : discoverClientInstances(runtime: runtime);
  final activeAgents = await agentsFuture;
  final activeClients = await clientsFuture;
  final processState = selectRuntimeProcessState(
    activeAgents: activeAgents,
    activeClients: activeClients,
    runtime: runtime,
    requestedAgentPort: portOverride,
  );
  final matchingAgent = processState.agent;
  final runtimeClients = processState.pairedClients;
  final visibleClients = processState.relevantClients;
  final activeSanadHome = resolveActiveSanadHome(runtime, processState);
  final ownership = await assessRuntimeOwnership(
    runtime: runtime,
    state: processState,
    sanadHome: activeSanadHome,
    processRunning: processRunning,
    processIdentity: processIdentity,
  );
  final sourcePaths =
      visibleClients
          .map((client) => client.path)
          .where((path) => path.isNotEmpty)
          .map((path) => Directory(path).parent.path)
          .toSet()
          .toList()
        ..sort();
  final runtimeBranches =
      visibleClients
          .map(
            (client) =>
                client.launchProfile?.define('SANAD_DEV_WORKTREE_BRANCH') ??
                'main',
          )
          .toSet()
          .toList()
        ..sort();

  print('Command worktree: ${runtime.repositoryRoot}');
  print('Command branch: ${runtime.branch}');
  print(
    'Runtime source: ${sourcePaths.isEmpty ? (matchingAgent == null ? '-' : runtime.repositoryRoot) : sourcePaths.join(', ')}',
  );
  print(
    'Runtime branch: ${runtimeBranches.isEmpty ? (matchingAgent == null ? '-' : runtime.branch) : runtimeBranches.join(', ')}',
  );
  print('Worktree: ${runtime.worktreeId}');
  print('Branch: ${runtime.branch}');

  final sourceCommit = await resolveStatusSourceCommit(
    recordedCommit: await readReportedRuntimeSourceCommit(ownership.record),
    readHeadCommit: () => readRuntimeSourceCommit(runtime.repositoryRoot),
  );
  print('Runtime source commit: ${sourceCommit.isEmpty ? '-' : sourceCommit}');
  print('Runtime version: ${readRepositoryVersion(runtime.repositoryRoot)}');

  print(
    'Cloud gateway: ${matchingAgent?.gatewayEnabled == true ? 'enabled' : 'disabled'}',
  );
  print(
    'Agent gateway: ${matchingAgent == null ? '-' : 'http://127.0.0.1:${matchingAgent.port}'}',
  );
  print('Sanad home: $activeSanadHome');
  SanadDevStartupAttempt? startupAttempt;
  try {
    startupAttempt = await readLocatedSanadDevStartupAttempt(
      runtimeDirectory:
          await legacyRuntimeRecordDirectory(runtime) ??
          runtime.runtimeDirectory,
      workspaceHash: runtime.worktreeId.split('-').last,
    );
    if (startupAttempt != null) {
      print('Startup requested home: ${startupAttempt.requestedHome}');
      print('Startup resolved home: ${startupAttempt.resolvedHome}');
      print(
        'Startup attempt: ${startupAttempt.outcome.name} '
        '(stage=${startupAttempt.stage.name}, '
        'exit=${startupAttempt.exitStatus ?? '-'})',
      );
      if (startupAttempt.failureReason != null) {
        print('Startup failure: ${startupAttempt.failureReason}');
      }
    }
  } on Object catch (error) {
    print('Startup attempt: invalid ($error)');
  }
  final startupInProgress = isSanadDevStartupAttemptInProgress(startupAttempt);
  int? unansweredAgentPid;
  if (matchingAgent == null && !startupInProgress && timedOutPorts.isNotEmpty) {
    final answeredPorts = activeAgents.map((agent) => agent.port).toSet();
    final candidatePorts = timedOutPorts.where(
      (port) =>
          !answeredPorts.contains(port) &&
          (portOverride == null || port == portOverride),
    );
    unansweredAgentPid = await readUnansweredRecordedAgentPid(
      sanadHome: activeSanadHome,
      candidatePorts: candidatePorts,
      processRunning: processRunning,
      processIdentity: processIdentity,
    );
  }
  final runtimeClassLabel = startupInProgress
      ? 'starting'
      : unansweredAgentPid != null &&
            ownership.classification == RuntimeOwnershipClass.stopped
      ? RuntimeOwnershipClass.unverifiable.name
      : ownership.classification.name;
  print(
    startupInProgress
        ? 'Status: starting (stage=${startupAttempt!.stage.name})'
        : unansweredAgentPid != null && processState.crossOwnedClients.isEmpty
        ? 'Status: alive, did not answer in time'
        : 'Status: ${runtimeStatusLabel(ownership.isManaged ? ownership.state : processState)}',
  );
  print('Runtime class: $runtimeClassLabel');
  if (!startupInProgress && ownership.reason != null) {
    print('Ownership detail: ${ownership.reason}');
  }
  if (ownership.record != null) {
    print(
      'Launcher: PID ${ownership.record!.launcherPid} '
      'id=${ownership.record!.launcherId}',
    );
  }

  if (matchingAgent == null) {
    print(
      unansweredAgentPid == null
          ? 'Agent PID: - (stopped)'
          : 'Agent PID: $unansweredAgentPid (alive, did not answer in time)',
    );
  } else {
    print('Agent (external): running on port ${matchingAgent.port}');
  }
  print('Clients: ${runtimeClients.length}');
  for (final client in runtimeClients) {
    final profile = client.launchProfile;
    final marker = profile?.define('SANAD_DEV_WORKTREE_NAME');
    final worktreeLabel = runtimeWorktreeLabel(
      marker,
      isLinkedWorktree: runtime.isLinkedWorktree,
    );
    final webOrigin = profile?.webOrigin;
    print(
      '  - device=${client.deviceId ?? 'unknown'} vm=${client.port} '
      'pid=${client.pid ?? '-'} source=${client.path} '
      'worktree=$worktreeLabel '
      'switch_capable=${profile?.define('SANAD_DEV_SWITCH_CAPABLE') == 'true'}'
      '${webOrigin == null ? '' : ' web_origin=$webOrigin'}',
    );
  }
  print('Cross-owned clients: ${processState.crossOwnedClients.length}');
  for (final client in processState.crossOwnedClients) {
    print('  - ${runtimeClientSummary(client)} (stop refused)');
  }
  print('Unverifiable clients: ${processState.ambiguousClients.length}');
  for (final client in processState.ambiguousClients) {
    print('  - ${runtimeClientSummary(client)} (stop refused)');
  }

  if (matchingAgent != null) {
    print('Agent log: Stream logs via "sanad-dev logs agent"');
    try {
      final handoff = await readRuntimeSwitchRequest(
        runtimeSwitchManifestPath(activeSanadHome, matchingAgent.port),
      );
      if (handoff != null) {
        print(runtimeSourceSwitchLabel(handoff.status, handoff.message));
      }
    } on Object {
      print('Last source switch: invalid handoff record');
    }
  } else {
    print('Agent log: -');
  }
}
