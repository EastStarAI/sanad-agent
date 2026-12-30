import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as path;
import 'package:test/test.dart';

import 'package:sanad_dev/sanad_dev_cli.dart' as sanad_dev;
import 'package:sanad_dev/src/infrastructure/client_launch_profile.dart'
    as launch_profile;
import 'package:sanad_dev/src/infrastructure/command_options.dart'
    show SanadDevComponentTarget;
import 'package:sanad_dev/src/infrastructure/runtime_component_control.dart'
    as component_control;
import 'package:sanad_dev/src/infrastructure/runtime_context.dart'
    as runtime_context;
import 'package:sanad_dev/src/infrastructure/secure_runtime_file.dart'
    as secure_runtime_file;
import 'package:sanad_dev/src/runtime/ownership/runtime_ownership.dart'
    as runtime_ownership;
import '../../support/sanad_dev_caller_env.dart';
import '../../support/sanad_dev_test_fixtures.dart';

void main() {
  test('source match connected to another workspace is cross-owned', () {
    final client = sanad_dev.ClientInstance(
      51084,
      'token',
      testClientDirectory,
      'macos',
      pid: 12926,
      launchProfile: testOwnedProfile(gatewayPort: 58085),
    );
    final state = sanad_dev.selectRuntimeProcessState(
      activeAgents: [sanad_dev.AgentInstance(58085, 'aabbccdd', 'default')],
      activeClients: [client],
      runtime: testLinkedRuntime,
      pathMatches: (first, second) => first == second,
    );

    expect(state.agent, isNull);
    expect(state.crossOwnedClients, [client]);
    expect(state.mutationAllowed, isFalse);
    expect(sanad_dev.runtimeStatusLabel(state), contains('stop refused'));
    expect(sanad_dev.crossOwnedRunMessage(), isNot(contains('sanad-dev stop')));
  });

  test('missing or contradictory launch identity fails closed', () {
    final agent = sanad_dev.AgentInstance(58092, testWorkspaceHash, 'worktree');
    final missing = sanad_dev.ClientInstance(
      51084,
      'token',
      testClientDirectory,
      'macos',
      pid: 101,
    );
    final contradictory = sanad_dev.ClientInstance(
      51085,
      'token',
      testClientDirectory,
      'macos',
      pid: 102,
      launchProfile: testOwnedProfile(preferencesPrefix: 'sanad.wrong.'),
    );

    final state = sanad_dev.selectRuntimeProcessState(
      activeAgents: [agent],
      activeClients: [missing, contradictory],
      runtime: testLinkedRuntime,
      pathMatches: (first, second) => first == second,
    );

    expect(state.ownedClients, isEmpty);
    expect(state.ambiguousClients, [missing, contradictory]);
    expect(state.mutationAllowed, isFalse);
  });

  test('managed launch profile remains owned while Agent is paused', () {
    final client = sanad_dev.ClientInstance(
      51084,
      'token',
      testClientDirectory,
      'macos',
      pid: 101,
      launchProfile: testOwnedProfile(),
    );

    final state = sanad_dev.selectRuntimeProcessState(
      activeAgents: const [],
      activeClients: [client],
      runtime: testLinkedRuntime,
      pathMatches: (first, second) => first == second,
    );

    expect(state.agent, isNull);
    expect(state.ownedClients, [client]);
    expect(sanad_dev.runtimeStatusLabel(state), 'running (client only)');
  });

  test(
    'standalone clone fails closed while another primary owner is active',
    () {
      final conflict = sanad_dev.primaryResourceOwnershipConflict(
        testPrimaryRuntime,
        [sanad_dev.AgentInstance(58085, 'different', 'default')],
      );
      expect(conflict, contains('owned by another Git workspace'));
      expect(conflict, contains('absolute --home'));
      expect(
        sanad_dev.primaryResourceOwnershipConflict(testPrimaryRuntime, [
          sanad_dev.AgentInstance(58085, 'aabbccdd', 'default'),
        ]),
        isNull,
      );
      final foreignPrimaryClient = sanad_dev.ClientInstance(
        51002,
        'token',
        '/other/clone/client',
        'macos',
        launchProfile: launch_profile.extractClientLaunchProfile(const [
          'flutter',
          'run',
          '--dart-define=SANAD_HOME=/users/developer/.sanad',
        ]),
      );
      expect(
        sanad_dev.primaryResourceOwnershipConflict(
          testPrimaryRuntime,
          const [],
          activeClients: [foreignPrimaryClient],
        ),
        isNotNull,
      );
    },
  );

  test(
    'exact launcher lease stays managed across nested Git-root hashes',
    () async {
      final home = await Directory.systemTemp.createTemp('sanad-managed-home');
      addTearDown(() => home.delete(recursive: true));
      final runtime = createTestRuntime(
        vmServicePort: 51084,
        sanadHome: home.path,
        runtimeDirectory: '${home.path}${Platform.pathSeparator}runtime',
        platformNeutral: true,
      );
      final agent = sanad_dev.AgentInstance(
        58092,
        'public-submodule-hash',
        'worktree',
        launcherId: 'launcher-1',
        runtimeNonce: 'nonce-1',
      );
      final client = sanad_dev.ClientInstance(
        51084,
        'token',
        testClientDirectory,
        'macos',
        pid: 101,
        launchProfile: testOwnedProfile(sanadHome: home.path),
      );
      final state = sanad_dev.selectRuntimeProcessState(
        activeAgents: [agent],
        activeClients: [client],
        runtime: runtime,
        pathMatches: (first, second) => first == second,
      );
      await runtime_ownership.writeRuntimeLauncherRecord(
        runtime_ownership.RuntimeLauncherRecord(
          launcherId: 'launcher-1',
          runtimeNonce: 'nonce-1',
          launcherPid: 999,
          launcherProcessIdentity: 'process-999',
          workspaceHash: testWorkspaceHash,
          sourceRoot: runtime.repositoryRoot,
          agentPort: 58092,
          sanadHome: home.path,
          preferencesPrefix: runtime_context.deriveSanadDevPreferencesPrefix(
            home.path,
          ),
          clientPids: const [101],
          vmServicePorts: const [51084],
          status: 'running',
          updatedAt: DateTime.utc(2026, 7, 29),
        ),
      );

      final assessment = await sanad_dev.assessRuntimeOwnership(
        runtime: runtime,
        state: state,
        processRunning: (_) async => true,
        processIdentity: (_) async => 'process-999',
      );

      expect(
        assessment.classification,
        runtime_ownership.RuntimeOwnershipClass.managed,
      );
    },
  );

  test(
    'managed lease remains authoritative beside an unmanaged Client',
    () async {
      final home = await Directory.systemTemp.createTemp(
        'sanad-managed-with-manual-',
      );
      addTearDown(() => home.delete(recursive: true));
      final runtime = createTestRuntime(
        vmServicePort: 51084,
        sanadHome: home.path,
        runtimeDirectory: '${home.path}${Platform.pathSeparator}runtime',
        platformNeutral: true,
      );
      final managed = sanad_dev.ClientInstance(
        51084,
        'token',
        testClientDirectory,
        'macos',
        pid: 101,
        launchProfile: testOwnedProfile(sanadHome: home.path),
      );
      final unmanaged = sanad_dev.ClientInstance(
        51085,
        'token',
        testClientDirectory,
        'macos',
        pid: 102,
      );
      final state = sanad_dev.selectRuntimeProcessState(
        activeAgents: [
          sanad_dev.AgentInstance(
            58092,
            testWorkspaceHash,
            'worktree',
            launcherId: 'launcher-1',
            runtimeNonce: 'nonce-1',
          ),
        ],
        activeClients: [managed, unmanaged],
        runtime: runtime,
        pathMatches: (first, second) => first == second,
      );
      expect(state.mutationAllowed, isFalse);
      await runtime_ownership.writeRuntimeLauncherRecord(
        runtime_ownership.RuntimeLauncherRecord(
          launcherId: 'launcher-1',
          runtimeNonce: 'nonce-1',
          launcherPid: 999,
          launcherProcessIdentity: 'process-999',
          workspaceHash: testWorkspaceHash,
          sourceRoot: runtime.repositoryRoot,
          agentPort: 58092,
          sanadHome: home.path,
          preferencesPrefix: runtime_context.deriveSanadDevPreferencesPrefix(
            home.path,
          ),
          clientPids: const [101],
          vmServicePorts: const [51084],
          status: 'running',
          updatedAt: DateTime.utc(2026, 8, 2),
        ),
      );

      final assessment = await sanad_dev.assessRuntimeOwnership(
        runtime: runtime,
        state: state,
        processRunning: (_) async => true,
        processIdentity: (_) async => 'process-999',
      );

      expect(
        assessment.classification,
        runtime_ownership.RuntimeOwnershipClass.managed,
      );
      expect(assessment.state.ownedClients, [managed]);
      expect(assessment.state.blockedClients, isEmpty);
    },
  );

  test('source-switch status is explicitly historical', () {
    expect(
      sanad_dev.runtimeSourceSwitchLabel('complete'),
      'Last source switch: complete',
    );
  });

  group('busy Agent status and stop safety', () {
    setUp(() {
      exitCode = 0;
    });

    Future<
      (
        Directory,
        runtime_context.SanadDevRuntime,
        runtime_ownership.RuntimeLauncherRecord,
      )
    >
    prepareRuntime({
      int? agentPort,
      String ownerLauncherId = 'launcher-busy',
      String ownerNonce = 'nonce-busy',
      int ownerPid = 4242,
    }) async {
      final home = await Directory.systemTemp.createTemp('sanad-busy-status-');
      addTearDown(() => home.delete(recursive: true));
      final runtime = await resolveHandlerRuntime(sanadHomeOverride: home.path);
      final selectedPort = agentPort ?? runtime.agentPort;
      final record = runtime_ownership.RuntimeLauncherRecord(
        launcherId: 'launcher-busy',
        runtimeNonce: 'nonce-busy',
        launcherPid: 9991,
        launcherProcessIdentity: 'sanad-dev-launcher',
        workspaceHash: runtime.worktreeId.split('-').last,
        sourceRoot: runtime.repositoryRoot,
        agentPort: selectedPort,
        sanadHome: home.path,
        preferencesPrefix: runtime_context.deriveSanadDevPreferencesPrefix(
          home.path,
        ),
        clientPids: const [101],
        vmServicePorts: const [51084],
        status: 'running',
        updatedAt: DateTime.now().toUtc(),
      );
      await runtime_ownership.writeRuntimeLauncherRecord(record);
      await secure_runtime_file.secureRuntimeAtomicWrite(
        home.path,
        path.join(home.path, '.runtime-owner.json'),
        '${jsonEncode({'schema': 1, 'pid': ownerPid, 'launcher_id': ownerLauncherId, 'runtime_nonce': ownerNonce})}\n',
      );
      return (home, runtime, record);
    }

    sanad_dev.ClientInstance ownedClient({
      required runtime_context.SanadDevRuntime runtime,
      required String sanadHome,
      required int agentPort,
    }) => sanad_dev.ClientInstance(
      51084,
      'token',
      path.join(runtime.repositoryRoot, 'client'),
      'macos',
      pid: 101,
      launchProfile: launch_profile.extractClientLaunchProfile([
        'flutter',
        'run',
        '--dart-define=LOCAL_GATEWAY_URL=http://127.0.0.1:$agentPort',
        '--dart-define=SANAD_HOME=$sanadHome',
        '--dart-define=SANAD_DEV_LAUNCHER_ID=launcher-busy',
        '--dart-define=SANAD_DEV_RUNTIME_NONCE=nonce-busy',
        '--dart-define=SANAD_SHARED_PREFERENCES_PREFIX=${runtime_context.deriveSanadDevPreferencesPrefix(sanadHome)}',
        if (runtime.isLinkedWorktree) ...[
          '--dart-define=SANAD_DEV_WORKTREE_NAME=${runtime.worktreeDisplayName}',
          '--dart-define=SANAD_DEV_WORKTREE_BRANCH=${runtime.branch}',
        ],
      ]),
    );

    Future<String> captureStatusOutput(Future<void> Function() action) async {
      final lines = <String>[];
      await runZoned(
        action,
        zoneSpecification: ZoneSpecification(
          print: (_, _, _, line) => lines.add(line),
        ),
      );
      return lines.join('\n');
    }

    test('status reports alive, did not answer in time for busy matching Agent', () async {
      final (home, runtime, record) = await prepareRuntime(agentPort: 58170);
      final client = ownedClient(
        runtime: runtime,
        sanadHome: home.path,
        agentPort: record.agentPort,
      );
      final output = await captureStatusOutput(
        () => sanad_dev.handleRuntimeStatus(
          sanadHomePath: home.path,
          discoverAgents: ({
            String? sanadHomeOverride,
            runtime_context.SanadDevRuntime? runtime,
            Set<int>? timedOutPorts,
          }) async {
            timedOutPorts?.add(record.agentPort);
            return const [];
          },
          discoverClients: ({runtime_context.SanadDevRuntime? runtime}) async =>
              [client],
          processRunning: (pid) async => pid == 4242 || pid == 9991,
          processIdentity: (pid) async => pid == 4242
              ? 'dart bin/sanad_agent.dart daemon --child-process'
              : 'sanad-dev-launcher',
        ),
      );
      expect(output, contains('Status: alive, did not answer in time'));
      expect(
        output,
        contains('Agent PID: 4242 (alive, did not answer in time)'),
      );
      expect(output, isNot(contains('Runtime class: stopped')));
      expect(output, isNot(contains('(stopped)')));
      expect(output, isNot(contains('ownership conflict')));
    });

    test('status keeps the managed Client right after an Agent restart', () async {
      final (home, runtime, record) = await prepareRuntime();
      final client = ownedClient(
        runtime: runtime,
        sanadHome: home.path,
        agentPort: record.agentPort,
      );
      final output = await captureStatusOutput(
        () => sanad_dev.handleRuntimeStatus(
          sanadHomePath: home.path,
          discoverAgents: ({
            String? sanadHomeOverride,
            runtime_context.SanadDevRuntime? runtime,
            Set<int>? timedOutPorts,
          }) async => const [],
          discoverClients: ({runtime_context.SanadDevRuntime? runtime}) async =>
              [client],
          processRunning: (pid) async => pid == 9991,
          processIdentity: (pid) async =>
              pid == 9991 ? 'sanad-dev-launcher' : null,
        ),
      );
      expect(output, contains('Status: running (client only)'));
      expect(output, contains('Runtime class: managed'));
      expect(output, contains('Agent PID: - (stopped)'));
      expect(output, contains('Clients: 1'));
      expect(output, contains('pid=101'));
    });

    test('status still reports stopped for gone, reused, or foreign PID', () async {
      const cases = [
        (
          name: 'gone PID',
          ownerAlive: false,
          ownerIdentity: 'dart bin/sanad_agent.dart daemon',
          ownerLauncherId: 'launcher-busy',
        ),
        (
          name: 'reused foreign PID',
          ownerAlive: true,
          ownerIdentity: '/usr/bin/sleep 60',
          ownerLauncherId: 'launcher-busy',
        ),
        (
          name: 'foreign launcher identity',
          ownerAlive: true,
          ownerIdentity: 'dart bin/sanad_agent.dart daemon',
          ownerLauncherId: 'launcher-foreign',
        ),
      ];
      for (final c in cases) {
        final (home, _, record) = await prepareRuntime(
          agentPort: 58171,
          ownerLauncherId: c.ownerLauncherId,
        );
        final output = await captureStatusOutput(
          () => sanad_dev.handleRuntimeStatus(
            sanadHomePath: home.path,
            discoverAgents: ({
              String? sanadHomeOverride,
              runtime_context.SanadDevRuntime? runtime,
              Set<int>? timedOutPorts,
            }) async {
              timedOutPorts?.add(record.agentPort);
              return const [];
            },
            discoverClients:
                ({runtime_context.SanadDevRuntime? runtime}) async => const [],
            processRunning: (pid) async =>
                (pid == 4242 && c.ownerAlive) || pid == 9991,
            processIdentity: (pid) async =>
                pid == 4242 ? c.ownerIdentity : 'sanad-dev-launcher',
          ),
        );
        expect(output, contains('Agent PID: - (stopped)'), reason: c.name);
        expect(
          output,
          isNot(contains('alive, did not answer in time')),
          reason: c.name,
        );
      }
    });

    test('status keeps ownership conflict beside cross-owned client', () async {
      final (home, runtime, record) = await prepareRuntime(agentPort: 58172);
      final foreignClient = ownedClient(
        runtime: runtime,
        sanadHome: home.path,
        agentPort: 58085,
      );
      final output = await captureStatusOutput(
        () => sanad_dev.handleRuntimeStatus(
          sanadHomePath: home.path,
          discoverAgents: ({
            String? sanadHomeOverride,
            runtime_context.SanadDevRuntime? runtime,
            Set<int>? timedOutPorts,
          }) async {
            timedOutPorts?.add(record.agentPort);
            return [
              sanad_dev.AgentInstance(58085, 'other-workspace', 'default'),
            ];
          },
          discoverClients: ({runtime_context.SanadDevRuntime? runtime}) async =>
              [foreignClient],
          processRunning: (pid) async => pid == 4242 || pid == 9991,
          processIdentity: (pid) async => pid == 4242
              ? 'dart bin/sanad_agent.dart daemon'
              : 'sanad-dev-launcher',
        ),
      );
      expect(output, contains('Status: ownership conflict (stop refused)'));
      expect(
        output,
        contains('Agent PID: 4242 (alive, did not answer in time)'),
      );
    });

    test('stop client succeeds on first try against a slow fake Agent', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final (home, runtime, record) = await prepareRuntime(
        agentPort: server.port,
      );
      await secure_runtime_file.secureRuntimeAtomicWrite(
        home.path,
        path.join(home.path, '.local_token'),
        'slow-stop-token\n',
      );
      server.listen((request) async {
        await Future<void>.delayed(const Duration(milliseconds: 300));
        request.response
          ..statusCode = HttpStatus.ok
          ..headers.contentType = ContentType.json
          ..write(
            jsonEncode({
              'status': 'ok',
              'workspace_hash': runtime.worktreeId.split('-').last,
              'state_mode': 'worktree',
              'dev_launcher_id': record.launcherId,
              'dev_runtime_nonce': record.runtimeNonce,
            }),
          );
        await request.response.close();
      });
      final client = ownedClient(
        runtime: runtime,
        sanadHome: home.path,
        agentPort: record.agentPort,
      );
      final controlPath = component_control.runtimeComponentControlPath(
        home.path,
        record.agentPort,
      );
      final responder = Timer.periodic(const Duration(milliseconds: 25), (
        timer,
      ) async {
        final req = await component_control.readRuntimeComponentControl(
          controlPath,
        );
        if (req == null || req.isTerminal) return;
        await component_control.writeRuntimeComponentControl(
          controlPath,
          req.copyWith(status: 'complete'),
        );
        timer.cancel();
      });
      addTearDown(responder.cancel);

      await sanad_dev.handleRuntimeStop(
        target: SanadDevComponentTarget.client,
        vmServicePort: client.port,
        sanadHomePath: home.path,
        processRunning: (pid) async => pid == 9991,
        processIdentity: (pid) async =>
            pid == 9991 ? 'sanad-dev-launcher' : null,
        discoverAgents: ({sanadHomeOverride}) =>
            sanad_dev.discoverAgentInstances(
              sanadHomeOverride: sanadHomeOverride,
              runtime: runtime,
              candidatePorts: [server.port],
              retryWait: sanad_dev.sanadDevAgentBusyWait,
            ),
        discoverClients: () async => [client],
      );

      expect(exitCode, 0);
    });
  });
}
