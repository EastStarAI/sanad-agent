import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import 'package:sanad_dev/sanad_dev_cli.dart' as sanad_dev;
import 'package:sanad_dev/src/infrastructure/runtime_context.dart'
    as runtime_context;
import 'package:sanad_dev/src/infrastructure/secure_runtime_file.dart'
    as secure_runtime_file;
import 'package:sanad_dev/src/infrastructure/startup_attempt.dart'
    as startup_attempt;

void main() {
  test(
    'gateway discovery includes homes recorded by sibling runtimes',
    () async {
      final temp = await Directory.systemTemp.createTemp(
        'sanad-candidate-homes-',
      );
      addTearDown(() => temp.delete(recursive: true));
      final siblingHome = '${temp.path}${Platform.pathSeparator}sibling-home';
      final runtimeRoot = '${temp.path}${Platform.pathSeparator}runtimes';
      final current = runtime_context.SanadDevRuntime(
        workspaceRoot: '/repo/current',
        repositoryRoot: '/repo/current',
        worktreeId: 'current',
        isLinkedWorktree: true,
        usesPrimaryResources: false,
        agentPort: 58092,
        vmServicePort: 51092,
        sanadHome: '${temp.path}${Platform.pathSeparator}current-home',
        runtimeDirectory: '$runtimeRoot${Platform.pathSeparator}current',
        branch: 'codex/current',
      );
      final sibling = runtime_context.SanadDevRuntime(
        workspaceRoot: '/repo/sibling',
        repositoryRoot: '/repo/sibling',
        worktreeId: 'sibling',
        isLinkedWorktree: true,
        usesPrimaryResources: false,
        agentPort: 58093,
        vmServicePort: 51093,
        sanadHome: siblingHome,
        runtimeDirectory: '$runtimeRoot${Platform.pathSeparator}sibling',
        branch: 'codex/sibling',
      );
      await runtime_context.writeRuntimeRecord(sibling, sibling.toJson());

      final homes = await sanad_dev.discoverLocalGatewayCandidateHomes(current);

      expect(homes, contains(current.sanadHome));
      expect(homes, contains(siblingHome));
    },
  );

  test('gateway discovery restores the active explicit Home locator', () async {
    final temp = await Directory.systemTemp.createTemp(
      'sanad-active-home-locator-',
    );
    addTearDown(() => temp.delete(recursive: true));
    final customHome = '${temp.path}${Platform.pathSeparator}custom-home';
    final runtime = runtime_context.SanadDevRuntime(
      workspaceRoot: '/repo/current',
      repositoryRoot: '/repo/current',
      worktreeId: 'main-aabbccdd',
      isLinkedWorktree: false,
      usesPrimaryResources: true,
      agentPort: 58085,
      vmServicePort: 51085,
      sanadHome: '${temp.path}${Platform.pathSeparator}default-home',
      runtimeDirectory:
          '${temp.path}${Platform.pathSeparator}runtimes${Platform.pathSeparator}main',
      branch: 'main',
    );
    final attempt = startup_attempt.SanadDevStartupAttempt(
      attemptId: 'attempt-1',
      workspaceHash: 'aabbccdd',
      agentPort: 58091,
      requestedHome: customHome,
      resolvedHome: customHome,
      stage: startup_attempt.SanadDevStartupStage.managed,
      outcome: startup_attempt.SanadDevStartupOutcome.managed,
      updatedAt: DateTime.now().toUtc(),
    );
    await startup_attempt.writeSanadDevStartupAttempt(attempt);
    await startup_attempt.writeSanadDevStartupAttemptLocator(
      runtimeDirectory: runtime.runtimeDirectory,
      attempt: attempt,
    );

    final homes = await sanad_dev.discoverLocalGatewayCandidateHomes(runtime);

    expect(await sanad_dev.inferPostLaunchSanadHome(runtime), customHome);
    expect(homes, contains(customHome));
  });

  test('explicit Home restricts gateway credential discovery', () async {
    final temp = await Directory.systemTemp.createTemp('sanad-explicit-home-');
    addTearDown(() => temp.delete(recursive: true));
    final explicitHome = '${temp.path}${Platform.pathSeparator}explicit-home';
    final runtime = runtime_context.SanadDevRuntime(
      workspaceRoot: '/repo/current',
      repositoryRoot: '/repo/current',
      worktreeId: 'main-aabbccdd',
      isLinkedWorktree: false,
      usesPrimaryResources: false,
      agentPort: 58091,
      vmServicePort: 51091,
      sanadHome: explicitHome,
      runtimeDirectory:
          '${temp.path}${Platform.pathSeparator}runtimes${Platform.pathSeparator}main',
      branch: 'main',
    );

    final homes = await sanad_dev.discoverLocalGatewayCandidateHomes(
      runtime,
      sanadHomeOverride: explicitHome,
    );

    expect(homes, equals({explicitHome}));
  });

  test('foreign active Home locator is ignored', () async {
    final temp = await Directory.systemTemp.createTemp(
      'sanad-foreign-home-locator-',
    );
    addTearDown(() => temp.delete(recursive: true));
    final foreignHome = '${temp.path}${Platform.pathSeparator}foreign-home';
    final runtime = runtime_context.SanadDevRuntime(
      workspaceRoot: '/repo/current',
      repositoryRoot: '/repo/current',
      worktreeId: 'main-aabbccdd',
      isLinkedWorktree: false,
      usesPrimaryResources: true,
      agentPort: 58085,
      vmServicePort: 51085,
      sanadHome: '${temp.path}${Platform.pathSeparator}default-home',
      runtimeDirectory:
          '${temp.path}${Platform.pathSeparator}runtimes${Platform.pathSeparator}main',
      branch: 'main',
    );
    final attempt = startup_attempt.SanadDevStartupAttempt(
      attemptId: 'attempt-1',
      workspaceHash: 'different-hash',
      agentPort: 58091,
      requestedHome: foreignHome,
      resolvedHome: foreignHome,
      stage: startup_attempt.SanadDevStartupStage.managed,
      outcome: startup_attempt.SanadDevStartupOutcome.managed,
      updatedAt: DateTime.now().toUtc(),
    );
    await startup_attempt.writeSanadDevStartupAttempt(attempt);
    await startup_attempt.writeSanadDevStartupAttemptLocator(
      runtimeDirectory: runtime.runtimeDirectory,
      attempt: attempt,
    );

    final homes = await sanad_dev.discoverLocalGatewayCandidateHomes(runtime);

    expect(await sanad_dev.inferPostLaunchSanadHome(runtime), isNull);
    expect(homes, isNot(contains(foreignHome)));
  });

  test('malformed active Home locator is ignored', () async {
    final temp = await Directory.systemTemp.createTemp(
      'sanad-malformed-home-locator-',
    );
    addTearDown(() => temp.delete(recursive: true));
    final defaultHome = '${temp.path}${Platform.pathSeparator}default-home';
    final runtime = runtime_context.SanadDevRuntime(
      workspaceRoot: '/repo/current',
      repositoryRoot: '/repo/current',
      worktreeId: 'main-aabbccdd',
      isLinkedWorktree: false,
      usesPrimaryResources: true,
      agentPort: 58085,
      vmServicePort: 51085,
      sanadHome: defaultHome,
      runtimeDirectory:
          '${temp.path}${Platform.pathSeparator}runtimes${Platform.pathSeparator}main',
      branch: 'main',
    );
    await secure_runtime_file.secureRuntimeAtomicWrite(
      runtime.runtimeDirectory,
      startup_attempt.sanadDevStartupAttemptLocatorPath(
        runtime.runtimeDirectory,
      ),
      '{"version":1,"resolved_home":42}',
    );

    final homes = await sanad_dev.discoverLocalGatewayCandidateHomes(runtime);

    expect(await sanad_dev.inferPostLaunchSanadHome(runtime), isNull);
    expect(homes, contains(defaultHome));
  });

  group('slow fake Agent health probe', () {
    Future<(Directory, runtime_context.SanadDevRuntime, HttpServer)>
    startFakeAgent({
      required Duration responseDelay,
      String launcherId = 'launcher-slow',
      String runtimeNonce = 'nonce-slow',
      String workspaceHash = 'aabbccdd',
    }) async {
      final temp = await Directory.systemTemp.createTemp('sanad-slow-agent-');
      addTearDown(() => temp.delete(recursive: true));
      final home = Directory('${temp.path}${Platform.pathSeparator}home');
      await home.create(recursive: true);
      await secure_runtime_file.secureRuntimeAtomicWrite(
        home.path,
        '${home.path}${Platform.pathSeparator}.local_token',
        'slow-agent-token\n',
      );
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((request) async {
        if (responseDelay > Duration.zero) {
          await Future<void>.delayed(responseDelay);
        }
        try {
          request.response
            ..statusCode = HttpStatus.ok
            ..headers.contentType = ContentType.json
            ..write(
              jsonEncode({
                'status': 'ok',
                'workspace_hash': workspaceHash,
                'state_mode': 'worktree',
                'dev_launcher_id': launcherId,
                'dev_runtime_nonce': runtimeNonce,
              }),
            );
          await request.response.close();
        } on SocketException {
          // A short-timeout probe intentionally disconnects early.
        } on HttpException {
          // Same: the client closed the socket when its timeout fired.
        }
      });
      final runtime = runtime_context.SanadDevRuntime(
        workspaceRoot: '/repo/current',
        repositoryRoot: '/repo/current',
        worktreeId: 'task-$workspaceHash',
        isLinkedWorktree: true,
        usesPrimaryResources: false,
        agentPort: server.port,
        vmServicePort: 51091,
        sanadHome: home.path,
        runtimeDirectory:
            '${temp.path}${Platform.pathSeparator}runtimes${Platform.pathSeparator}task',
        branch: 'fix/322-busy-agent',
      );
      return (home, runtime, server);
    }

    test('default probe records timeout without reporting a stopped port', () async {
      final (home, runtime, server) = await startFakeAgent(
        responseDelay: const Duration(milliseconds: 300),
      );
      final timedOut = <int>{};
      final agents = await sanad_dev.discoverAgentInstances(
        sanadHomeOverride: home.path,
        runtime: runtime,
        candidatePorts: [server.port],
        timedOutPorts: timedOut,
      );
      expect(agents, isEmpty);
      expect(timedOut, equals({server.port}));

      final closedServer = await HttpServer.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      final closedPort = closedServer.port;
      await closedServer.close(force: true);
      final closedTimedOut = <int>{};
      final closedAgents = await sanad_dev.discoverAgentInstances(
        sanadHomeOverride: home.path,
        runtime: runtime,
        candidatePorts: [closedPort],
        timedOutPorts: closedTimedOut,
      );
      expect(closedAgents, isEmpty);
      expect(closedTimedOut, isEmpty);
    });

    test('bounded retry finds a slow fake Agent and clears timeout', () async {
      final (home, runtime, server) = await startFakeAgent(
        responseDelay: const Duration(milliseconds: 300),
      );
      final timedOut = <int>{};
      final agents = await sanad_dev.discoverAgentInstances(
        sanadHomeOverride: home.path,
        runtime: runtime,
        candidatePorts: [server.port],
        retryWait: const Duration(seconds: 2),
        timedOutPorts: timedOut,
      );
      expect(agents, hasLength(1));
      expect(agents.single.port, server.port);
      expect(timedOut, isEmpty);
    });

    test('bounded retry stops at deadline for a hung Agent', () async {
      final (home, runtime, server) = await startFakeAgent(
        responseDelay: const Duration(milliseconds: 900),
      );
      final timedOut = <int>{};
      final watch = Stopwatch()..start();
      final agents = await sanad_dev.discoverAgentInstances(
        sanadHomeOverride: home.path,
        runtime: runtime,
        candidatePorts: [server.port],
        retryWait: const Duration(milliseconds: 400),
        timedOutPorts: timedOut,
      );
      watch.stop();
      expect(agents, isEmpty);
      expect(timedOut, equals({server.port}));
      expect(watch.elapsed, lessThan(const Duration(milliseconds: 900)));
    });

    test('selectAgentInstance passes busy wait when startup grace is on', () async {
      final (home, runtime, server) = await startFakeAgent(
        responseDelay: const Duration(milliseconds: 300),
      );
      Duration? observedRetryWait;
      final selected = await sanad_dev.selectAgentInstance(
        server.port,
        allowStartupGrace: true,
        sanadHomePath: home.path,
        exitOnError: false,
        discoverAgents: ({
          String? sanadHomeOverride,
          Duration retryWait = Duration.zero,
          Set<int>? timedOutPorts,
        }) {
          observedRetryWait = retryWait;
          return sanad_dev.discoverAgentInstances(
            sanadHomeOverride: sanadHomeOverride,
            runtime: runtime,
            candidatePorts: [server.port],
            retryWait: retryWait,
            timedOutPorts: timedOutPorts,
          );
        },
      );
      expect(observedRetryWait, sanad_dev.sanadDevAgentBusyWait);
      expect(selected, isNotNull);
      expect(selected!.port, server.port);
    });
  });
}
