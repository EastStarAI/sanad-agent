part of '../../sanad_dev_cli.dart';

const sanadDevAgentProbeTimeout = Duration(milliseconds: 150);
const sanadDevAgentBusyWait = Duration(seconds: 5);
const sanadDevAgentBusyRetryTimeout = Duration(seconds: 2);

class AgentInstance {
  final int port;
  final String workspaceHash;
  final String stateMode;
  final bool gatewayEnabled;
  final String? launcherId;
  final String? runtimeNonce;
  final String? sanadHome;
  AgentInstance(
    this.port,
    this.workspaceHash,
    this.stateMode, {
    this.gatewayEnabled = false,
    this.launcherId,
    this.runtimeNonce,
    this.sanadHome,
  });
}

Future<List<AgentInstance>> discoverAgentInstances({
  String? sanadHomeOverride,
  SanadDevRuntime? runtime,
  Iterable<int>? candidatePorts,
  Iterable<String> additionalHomes = const [],
  Duration requestTimeout = sanadDevAgentProbeTimeout,
  Duration retryWait = Duration.zero,
  Set<int>? timedOutPorts,
}) async {
  final instances = <AgentInstance>[];
  final activeRuntime =
      runtime ??
      await discoverSanadDevRuntime(
        callerDirectory: _callerDirectory,
        sanadHomeOverride: sanadHomeOverride,
      );
  final candidateHomes = await discoverLocalGatewayCandidateHomes(
    activeRuntime,
    sanadHomeOverride: sanadHomeOverride,
    additionalHomes: additionalHomes,
  );
  final credentials = <({String home, String value})>[];
  for (final home in candidateHomes) {
    try {
      credentials.add((
        home: home,
        value: await readLocalGatewayCredential(home),
      ));
    } on LocalGatewayCredentialUnavailable {
      // A runtime without a started daemon may not have generated a token yet.
    }
  }
  if (credentials.isEmpty) {
    return instances;
  }
  final credentialCounts = <String, int>{};
  for (final credential in credentials) {
    credentialCounts.update(
      credential.value,
      (count) => count + 1,
      ifAbsent: () => 1,
    );
  }
  credentials.removeWhere(
    (credential) => credentialCounts[credential.value] != 1,
  );

  final timedOut = <int>{};
  Future<void> probePorts(
    Iterable<int> targetPorts,
    Duration attemptTimeout,
  ) async {
    final client = HttpClient()..connectionTimeout = attemptTimeout;
    try {
      final futures = <Future<void>>[];
      // Scan the default and worktree allocation range, or the caller's candidates.
      for (final port in targetPorts) {
        futures.add(() async {
          for (final credential in credentials) {
            try {
              final request = await client
                  .getUrl(Uri.parse('http://localhost:$port/health'))
                  .timeout(attemptTimeout);
              request.headers.set(
                localGatewayCredentialHeader,
                credential.value,
              );
              final response = await request.close().timeout(attemptTimeout);
              if (response.statusCode == 200) {
                final body = await response
                    .transform(utf8.decoder)
                    .join()
                    .timeout(attemptTimeout);
                final data = json.decode(body);
                if (data['status'] == 'ok') {
                  final workspaceHash =
                      data['workspace_hash'] as String? ?? 'unknown';
                  final stateMode = data['state_mode'] as String? ?? 'default';
                  final gatewayEnabled = data['gateway_enabled'] == true;
                  instances.add(
                    AgentInstance(
                      port,
                      workspaceHash,
                      stateMode,
                      gatewayEnabled: gatewayEnabled,
                      launcherId: data['dev_launcher_id'] as String?,
                      runtimeNonce: data['dev_runtime_nonce'] as String?,
                      sanadHome: credential.home,
                    ),
                  );
                  timedOut.remove(port);
                  return;
                }
              } else {
                await response.drain<void>().timeout(attemptTimeout);
              }
              timedOut.remove(port);
            } on TimeoutException {
              timedOut.add(port);
              return;
            } catch (_) {
              timedOut.remove(port);
            }
          }
        }());
      }
      await Future.wait(futures);
    } finally {
      client.close(force: true);
    }
  }

  final ports =
      candidatePorts ?? [for (int port = 58085; port <= 58185; port++) port];
  await probePorts(ports, requestTimeout);
  if (retryWait > Duration.zero && timedOut.isNotEmpty) {
    final deadline = DateTime.now().add(retryWait);
    while (timedOut.isNotEmpty && DateTime.now().isBefore(deadline)) {
      final remaining = deadline.difference(DateTime.now());
      if (remaining <= Duration.zero) break;
      final attemptTimeout = remaining < sanadDevAgentBusyRetryTimeout
          ? remaining
          : sanadDevAgentBusyRetryTimeout;
      await probePorts(timedOut.toList(growable: false), attemptTimeout);
    }
  }
  timedOutPorts?.addAll(timedOut);
  return instances;
}

Future<String?> inferPostLaunchSanadHome(SanadDevRuntime runtime) async {
  try {
    final activeAttempt = await readLocatedSanadDevStartupAttempt(
      runtimeDirectory:
          await legacyRuntimeRecordDirectory(runtime) ??
          runtime.runtimeDirectory,
      workspaceHash: runtime.worktreeId.split('-').last,
    );
    final home = activeAttempt?.resolvedHome;
    return home != null && isAbsoluteFileSystemPath(home) ? home : null;
  } on Object {
    return null;
  }
}

Future<Set<String>> discoverLocalGatewayCandidateHomes(
  SanadDevRuntime runtime, {
  String? sanadHomeOverride,
  Iterable<String> additionalHomes = const [],
}) async {
  final explicitHome = sanadHomeOverride?.trim();
  if (explicitHome != null && explicitHome.isNotEmpty) {
    return {runtime.sanadHome};
  }

  final primaryHome = resolveDefaultUserSanadHome(Platform.environment);
  final homes = <String>{runtime.sanadHome, primaryHome};
  for (final home in additionalHomes) {
    final trimmed = home.trim();
    if (trimmed.isNotEmpty && isAbsoluteFileSystemPath(trimmed)) {
      homes.add(trimmed);
    }
  }
  final inferredHome = await inferPostLaunchSanadHome(runtime);
  if (inferredHome != null) homes.add(inferredHome);

  final linkedHomes = Directory(
    '$primaryHome${Platform.pathSeparator}dev${Platform.pathSeparator}homes',
  );
  if (await linkedHomes.exists()) {
    await for (final entity in linkedHomes.list(followLinks: false)) {
      if (await FileSystemEntity.type(entity.path, followLinks: false) ==
          FileSystemEntityType.directory) {
        homes.add(entity.path);
      }
    }
  }

  final runtimeRoot = Directory(runtime.runtimeDirectory).parent;
  if (await runtimeRoot.exists()) {
    await for (final entity in runtimeRoot.list(followLinks: false)) {
      if (await FileSystemEntity.type(entity.path, followLinks: false) !=
          FileSystemEntityType.directory) {
        continue;
      }
      final metadata = File(
        '${entity.path}${Platform.pathSeparator}runtime.json',
      );
      try {
        final decoded = jsonDecode(
          await secureRuntimeReadText(entity.path, metadata.path),
        );
        if (decoded is Map) {
          final home = decoded['sanad_home']?.toString().trim();
          if (home != null && home.isNotEmpty) homes.add(home);
        }
      } on Object {
        // Stale, missing, or unsafe metadata cannot grant discovery access.
      }
    }
  }
  return homes;
}
