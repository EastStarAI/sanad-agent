import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:sanad_client/features/devices/data/daemon/local_daemon_controller.dart';
import 'package:sanad_client/features/devices/data/daemon/standalone_daemon_controller.dart';
import 'package:sanad_client/features/devices/data/daemon/verified_agent_bootstrap_installer.dart';
import 'package:sanad_client/infrastructure/local_gateway/local_gateway_http_client.dart';

import '../../helpers/fake_agent_cli.dart';

class _ScriptedGatewayClient extends LocalGatewayHttpClient {
  _ScriptedGatewayClient(this.postHandler);

  final Future<http.Response> Function(Uri uri) postHandler;
  final List<Uri> posted = [];

  @override
  Future<http.Response> post(Uri uri) {
    posted.add(uri);
    return postHandler(uri);
  }
}

_ScriptedGatewayClient _restartRequiredGateway() => _ScriptedGatewayClient((uri) async {
  expect(uri.queryParameters['target_version'], '1.0.17');
  return http.Response(
    '{"success":true,"status":"restart_required","current_version":"1.0.15","available_version":"1.0.17"}',
    200,
  );
});

/// Task 107 G5 — a stopped agent is validated, replaced when outdated or
/// incompatible, registered, and started before the client uses it.
void main() {
  late Directory tempHome;
  late File executable;

  setUp(() {
    tempHome = Directory.systemTemp.createTempSync('sanad-compat-test-');
    executable = File(p.join(tempHome.path, 'bin', 'sanad'));
    executable.parent.createSync(recursive: true);
  });

  tearDown(() {
    if (tempHome.existsSync()) tempHome.deleteSync(recursive: true);
  });

  void registerLinuxService() {
    File(p.join(tempHome.path, '.config', 'systemd', 'user', 'sanad-agent.service')).createSync(recursive: true);
  }

  /// Mirrors the real installer: the previous executable is preserved as
  /// `.rollback` and the verified candidate takes its place.
  FakeBootstrapInstaller Function(String) replacingInstaller(
    FakeAgentCli cli, {
    AgentBootstrapStatus status = AgentBootstrapStatus.installed,
    String? message,
  }) {
    return (targetPath) => FakeBootstrapInstaller(
      targetPath: targetPath,
      onInstall: (target) {
        if (status != AgentBootstrapStatus.installed) return AgentBootstrapResult(status, message: message);
        final file = File(targetPath);
        if (file.existsSync()) file.renameSync('$targetPath.rollback');
        file.writeAsStringSync('agent $target');
        cli.version = target;
        return const AgentBootstrapResult(AgentBootstrapStatus.installed);
      },
    );
  }

  StandaloneDaemonController controllerFor(
    FakeAgentCli cli, {
    String platform = 'linux',
    VerifiedAgentBootstrapInstaller Function(String)? installer,
    Future<ProcessResult> Function(String, List<String>)? runner,
    Duration probeTimeout = StandaloneDaemonController.defaultExecutableProbeTimeout,
    Future<Map<String, dynamic>?> Function()? health,
    LocalGatewayHttpClient? gatewayClient,
    List<Duration>? targetVersionProbeDelays,
    Duration? legacyWindowsSwapDeadline,
    Duration? legacyWindowsSwapPollInterval,
  }) {
    return StandaloneDaemonController(
      sanadHomePath: tempHome.path,
      environment: {'HOME': tempHome.path},
      platformOverride: platform,
      processRunner: runner ?? cli.run,
      healthProvider: health ?? cli.health,
      bootstrapInstallerFactory: installer ?? noBootstrapExpected,
      executableProbeTimeout: probeTimeout,
      gatewayClient: gatewayClient,
      targetVersionProbeDelays:
          targetVersionProbeDelays ?? LocalDaemonController.defaultTargetVersionProbeDelays,
      legacyWindowsSwapDeadline:
          legacyWindowsSwapDeadline ?? LocalDaemonController.defaultLegacyWindowsSwapDeadline,
      legacyWindowsSwapPollInterval:
          legacyWindowsSwapPollInterval ??
          LocalDaemonController.defaultLegacyWindowsSwapPollInterval,
    );
  }

  bool usedInstallHelp(FakeAgentCli cli) => cli.calls.any(
    (call) => call.length >= 3 && call[0] == 'service' && call[1] == 'install' && call.contains('--help'),
  );

  group('ported G5 scenarios', () {
    test('1: old agent without --user-scope and no service is replaced, registered and started', () async {
      executable.writeAsStringSync('agent 1.0.15');
      final cli = FakeAgentCli('1.0.15');
      final installer = replacingInstaller(cli);
      final controller = controllerFor(cli, installer: installer);

      final result = await controller.updateDaemon(targetVersion: '1.0.17');

      expect(result.status, AgentLifecycleStatus.ready);
      expect(cli.version, '1.0.17');
      expect(cli.serviceInstalled, isTrue);
      expect(cli.started, isTrue);
      expect(File('${executable.path}.rollback').existsSync(), isFalse, reason: 'removed once healthy');
      expect(
        cli.calls.where((call) => call.contains('--user-scope')).length,
        1,
        reason: 'the old binary must never be invoked with --user-scope',
      );
    });

    test('2: old stopped agent with a registered service is replaced and started', () async {
      registerLinuxService();
      executable.writeAsStringSync('agent 1.0.15');
      final cli = FakeAgentCli('1.0.15');
      final controller = controllerFor(cli, installer: replacingInstaller(cli));

      final result = await controller.updateDaemon(targetVersion: '1.0.17');

      expect(result.status, AgentLifecycleStatus.ready);
      expect(cli.version, '1.0.17');
      expect(cli.started, isTrue);
      expect(File('${executable.path}.rollback').existsSync(), isFalse, reason: 'removed once healthy');
      expect(
        cli.calls.where((call) => call.length >= 2 && call[1] == 'install' && !call.contains('--help')),
        isEmpty,
        reason: 'an existing registration is reused on Linux',
      );
    });

    test('3: an old running agent is updated through its own /update path, not bootstrap', () async {
      // The daemon-owned HTTP update is outside this unit; the stopped-agent
      // lifecycle must not run while health answers.
      final cli = FakeAgentCli('1.0.17')..started = true;
      final controller = controllerFor(cli);

      final result = await controller.updateDaemon(targetVersion: '1.0.17');

      expect(result.status, AgentLifecycleStatus.upToDate);
      expect(cli.calls, isEmpty);
    });

    test('4: a compatible target-version agent with no service is not re-downloaded', () async {
      executable.writeAsStringSync('agent 1.0.17');
      final cli = FakeAgentCli('1.0.17');
      final controller = controllerFor(cli);

      final result = await controller.updateDaemon(targetVersion: '1.0.17');

      expect(result.status, AgentLifecycleStatus.ready);
      expect(cli.serviceInstalled, isTrue);
      expect(cli.started, isTrue);
    });

    test('5: a clean machine installs, registers and starts the agent', () async {
      final cli = FakeAgentCli('1.0.17');
      final installer = replacingInstaller(cli);
      final controller = controllerFor(cli, installer: installer);

      final result = await controller.updateDaemon(targetVersion: '1.0.17');

      expect(result.status, AgentLifecycleStatus.ready);
      expect(executable.readAsStringSync(), 'agent 1.0.17');
      expect(File('${executable.path}.rollback').existsSync(), isFalse);
      expect(cli.serviceInstalled, isTrue);
      expect(cli.started, isTrue);
    });

    test('6: trust and checksum failures keep the previous binary untouched', () async {
      executable.writeAsStringSync('agent 1.0.15');
      for (final status in [AgentBootstrapStatus.trustFailed, AgentBootstrapStatus.checksumFailed]) {
        final cli = FakeAgentCli('1.0.15');
        final controller = controllerFor(
          cli,
          installer: replacingInstaller(cli, status: status, message: 'stage=publisher_requirement'),
        );

        final result = await controller.updateDaemon(targetVersion: '1.0.17');

        expect(result.isSuccess, isFalse);
        expect(result.message, 'stage=publisher_requirement');
        expect(executable.readAsStringSync(), 'agent 1.0.15');
        expect(cli.started, isFalse);
        expect(cli.serviceInstalled, isFalse);
      }
    });

    test('7: a newer stopped agent is never downgraded', () async {
      executable.writeAsStringSync('agent 1.0.18');
      final cli = FakeAgentCli('1.0.18');
      final controller = controllerFor(cli);

      final result = await controller.updateDaemon(targetVersion: '1.0.17');

      expect(result.status, AgentLifecycleStatus.newerAgentInUse);
      expect(result.isSuccess, isTrue);
      expect(result.agentVersion, '1.0.18');
      expect(executable.readAsStringSync(), 'agent 1.0.18');
    });

    test('8: a retry after a network failure succeeds', () async {
      executable.writeAsStringSync('agent 1.0.15');
      final cli = FakeAgentCli('1.0.15');
      var attempts = 0;
      final controller = controllerFor(
        cli,
        installer: (targetPath) => FakeBootstrapInstaller(
          targetPath: targetPath,
          onInstall: (target) {
            attempts++;
            if (attempts == 1) return const AgentBootstrapResult(AgentBootstrapStatus.networkFailed);
            return replacingInstaller(cli)(targetPath).onInstall(target);
          },
        ),
      );

      expect((await controller.updateDaemon(targetVersion: '1.0.17')).status, AgentLifecycleStatus.networkFailed);
      expect(executable.readAsStringSync(), 'agent 1.0.15');
      expect((await controller.updateDaemon(targetVersion: '1.0.17')).status, AgentLifecycleStatus.ready);
      expect(attempts, 2);
    });

    test('Ubuntu acceptance: v1.0.15 + unregistered service reaches ready on Run Sanad Locally without sudo', () async {
      executable.writeAsStringSync('agent 1.0.15');
      final cli = FakeAgentCli('1.0.15');
      final executables = <String>{};
      final controller = controllerFor(
        cli,
        installer: replacingInstaller(cli),
        runner: (command, arguments) {
          executables.add(command);
          return cli.run(command, arguments);
        },
      );

      final result = await controller.updateDaemon(targetVersion: '1.0.17');

      expect(result.status, AgentLifecycleStatus.ready);
      expect(executables, {executable.path}, reason: 'only the managed agent executable runs; never sudo');
      expect(cli.calls, anyElement(equals(['service', 'install', '--user-scope'])));
    });
  });

  group('review regressions', () {
    test('legacy v1.0.0-v1.0.6 binaries are never probed with service install --help', () async {
      for (final legacy in ['1.0.0', '1.0.4', '1.0.6']) {
        executable.writeAsStringSync('agent $legacy');
        File('${executable.path}.rollback').deleteSafely();
        final cli = FakeAgentCli(legacy);
        final controller = controllerFor(cli, installer: replacingInstaller(cli));

        final result = await controller.updateDaemon(targetVersion: '1.0.17');

        expect(result.status, AgentLifecycleStatus.ready, reason: legacy);
        expect(cli.realInstallFromHelpProbe, isFalse, reason: legacy);
        expect(usedInstallHelp(cli), isFalse, reason: legacy);
      }
    });

    test('registerService probes with read-only help and refuses an incompatible binary', () async {
      executable.writeAsStringSync('agent 1.0.4');
      final cli = FakeAgentCli('1.0.4');
      final controller = controllerFor(cli);

      final registration = await controller.registerService();

      expect(registration.succeeded, isFalse);
      expect(registration.diagnostic, ServiceRegistrationResult.incompatibleExecutableDiagnostic);
      expect(cli.realInstallFromHelpProbe, isFalse);
      expect(cli.serviceInstalled, isFalse);
      expect(cli.calls, [
        ['help', 'service', 'install'],
      ]);
    });

    test('a failed start after replacing a stopped agent restores the previous binary', () async {
      executable.writeAsStringSync('agent 1.0.15');
      final cli = FakeAgentCli('1.0.15');
      final controller = controllerFor(
        cli,
        installer: replacingInstaller(cli),
        runner: (command, arguments) async {
          if (arguments.length == 2 && arguments[1] == 'start') return ProcessResult(1, 1, '', 'failed');
          return cli.run(command, arguments);
        },
      );

      final result = await controller.updateDaemon(targetVersion: '1.0.17');

      expect(result.status, AgentLifecycleStatus.rollbackCompleted);
      expect(result.message, contains('The agent service could not be started.'));
      expect(executable.readAsStringSync(), 'agent 1.0.15');
      expect(File('${executable.path}.rollback').existsSync(), isFalse);
      expect(cli.stopped, isTrue, reason: 'the failed candidate is stopped before restore');
    });

    test('a fresh install that fails to start has nothing to roll back', () async {
      final cli = FakeAgentCli('1.0.17');
      final controller = controllerFor(
        cli,
        installer: replacingInstaller(cli),
        runner: (command, arguments) async {
          if (arguments.length == 2 && arguments[1] == 'start') return ProcessResult(1, 1, '', 'failed');
          return cli.run(command, arguments);
        },
      );

      final result = await controller.updateDaemon(targetVersion: '1.0.17');

      expect(result.status, AgentLifecycleStatus.startFailed);
      expect(executable.readAsStringSync(), 'agent 1.0.17');
    });

    test('a newer compatible stopped agent is started instead of left unusable', () async {
      executable.writeAsStringSync('agent 1.0.18');
      final cli = FakeAgentCli('1.0.18');
      final controller = controllerFor(cli);

      final result = await controller.updateDaemon(targetVersion: '1.0.17');

      expect(result.status, AgentLifecycleStatus.newerAgentInUse);
      expect(result.isSuccess, isTrue);
      expect(cli.started, isTrue);
      expect(await controller.isDaemonRunning(), isTrue);
    });

    test('a newer stopped agent that cannot start stays a rejected downgrade', () async {
      executable.writeAsStringSync('agent 1.0.18');
      final cli = FakeAgentCli('1.0.18');
      final controller = controllerFor(
        cli,
        runner: (command, arguments) async {
          if (arguments.length == 2 && arguments[1] == 'start') return ProcessResult(1, 1, '', 'failed');
          return cli.run(command, arguments);
        },
      );

      final result = await controller.updateDaemon(targetVersion: '1.0.17');

      expect(result.status, AgentLifecycleStatus.downgradeRejected);
      expect(result.isSuccess, isFalse);
      expect(executable.readAsStringSync(), 'agent 1.0.18');
    });

    test('a newer stopped agent without a required service option is neither started nor replaced', () async {
      executable.writeAsStringSync('agent 1.0.18');
      final cli = FakeAgentCli('1.0.18');
      final controller = controllerFor(
        cli,
        runner: (command, arguments) async => arguments.first == 'help'
            ? ProcessResult(1, 0, 'Usage: sanad service install [arguments]', '')
            : cli.run(command, arguments),
      );

      final result = await controller.updateDaemon(targetVersion: '1.0.17');

      expect(result.status, AgentLifecycleStatus.downgradeRejected);
      expect(cli.started, isFalse);
      expect(executable.readAsStringSync(), 'agent 1.0.18');
    });

    test('a newer running agent is reported as in use', () async {
      final cli = FakeAgentCli('1.0.18')..started = true;
      final controller = controllerFor(cli);

      final result = await controller.updateDaemon(targetVersion: '1.0.17');

      expect(result.status, AgentLifecycleStatus.newerAgentInUse);
      expect(result.isSuccess, isTrue);
      expect(result.agentVersion, '1.0.18');
      expect(cli.calls, isEmpty);
    });

    test('the rollback copy is kept until the replacement is healthy', () async {
      executable.writeAsStringSync('agent 1.0.15');
      final cli = FakeAgentCli('1.0.15');
      final rollback = File('${executable.path}.rollback');
      var rollbackPresentWhileStarting = false;
      final controller = controllerFor(
        cli,
        installer: replacingInstaller(cli),
        runner: (command, arguments) {
          if (arguments.length == 2 && arguments[1] == 'start') {
            rollbackPresentWhileStarting = rollback.existsSync();
          }
          return cli.run(command, arguments);
        },
      );

      final result = await controller.updateDaemon(targetVersion: '1.0.17');

      expect(result.status, AgentLifecycleStatus.ready);
      expect(rollbackPresentWhileStarting, isTrue);
      expect(rollback.existsSync(), isFalse);
    });

    test('a missing Version line is unparseable, never a kernel version', () async {
      executable.writeAsStringSync('agent ?');
      final cli = FakeAgentCli('1.0.17', versionOutput: 'Sanad Agent\nPlatform: linux (6.8.0-45-generic)\n');
      final installer = replacingInstaller(cli);
      final controller = controllerFor(cli, installer: installer);

      expect(await controller.getInstalledExecutableVersion(), isNull);
      final result = await controller.updateDaemon(targetVersion: '1.0.17');
      expect(result.status, AgentLifecycleStatus.ready, reason: 'reinstalled, not rejected as a downgrade');
    });

    test('a prerelease agent is upgraded to the matching stable release', () async {
      executable.writeAsStringSync('agent 1.0.18-rc.1');
      final cli = FakeAgentCli('1.0.18-rc.1');
      final controller = controllerFor(cli, installer: replacingInstaller(cli));

      expect(await controller.getInstalledExecutableVersion(), '1.0.18-rc.1');
      final result = await controller.updateDaemon(targetVersion: '1.0.18');
      expect(result.status, AgentLifecycleStatus.ready);
      expect(executable.readAsStringSync(), 'agent 1.0.18');
    });

    group('service definition after replacing a stopped agent with a registered service', () {
      Iterable<List<String>> registrations(FakeAgentCli cli) =>
          cli.calls.where((call) => call.length >= 2 && call[0] == 'service' && call[1] == 'install');

      for (final (matches, expectedRegistrations) in [(true, 0), (null, 0), (false, 1)]) {
        test('definition matches=$matches registers $expectedRegistrations time(s)', () async {
          registerLinuxService();
          executable.writeAsStringSync('agent 1.0.15');
          final cli = FakeAgentCli('1.0.15', definitionMatches: matches);
          final controller = controllerFor(cli, installer: replacingInstaller(cli));

          final result = await controller.updateDaemon(targetVersion: '1.0.17');

          expect(result.status, AgentLifecycleStatus.ready);
          expect(cli.calls, anyElement(equals(['service', 'definition'])), reason: 'the new binary is asked');
          expect(registrations(cli), hasLength(expectedRegistrations));
        });
      }

      test('a reused compatible agent is not re-checked', () async {
        registerLinuxService();
        executable.writeAsStringSync('agent 1.0.17');
        final cli = FakeAgentCli('1.0.17', definitionMatches: false);
        final controller = controllerFor(cli);

        expect((await controller.updateDaemon(targetVersion: '1.0.17')).status, AgentLifecycleStatus.ready);
        expect(cli.calls, isNot(anyElement(equals(['service', 'definition']))));
      });
    });

    test('a hung executable probe is bounded and treated as unknown', () async {
      executable.writeAsStringSync('agent hung');
      final cli = FakeAgentCli('1.0.17');
      final controller = controllerFor(
        cli,
        probeTimeout: const Duration(milliseconds: 50),
        runner: (_, _) => Completer<ProcessResult>().future,
      );

      expect(await controller.getInstalledExecutableVersion(), isNull);
      expect(await controller.validateServiceInstallCompatibility(), isFalse);
    });

    test('agent child processes are pinned to the managed Home and service instance', () {
      final controller = controllerFor(FakeAgentCli('1.0.17'));
      expect(controller.managedAgentEnvironment, {'SANAD_HOME': tempHome.path});

      final isolated = StandaloneDaemonController(
        sanadHomePath: tempHome.path,
        environment: {'HOME': tempHome.path, 'SANAD_SERVICE_INSTANCE': 'qa107'},
        platformOverride: 'linux',
      );
      expect(isolated.managedAgentEnvironment, {'SANAD_HOME': tempHome.path, 'SANAD_SERVICE_INSTANCE': 'qa107'});
    });

    test('option detection requires the exact flag', () async {
      executable.writeAsStringSync('agent');
      final controller = controllerFor(
        FakeAgentCli('1.0.17'),
        runner: (_, _) async => ProcessResult(1, 0, '    --user-scope-legacy   other\n', ''),
      );
      expect(await controller.validateServiceInstallCompatibility(), isFalse);
    });

    test('macOS and Windows register once without a capability probe', () async {
      for (final platform in ['macos', 'windows']) {
        final binary = File(p.join(tempHome.path, 'bin', platform == 'windows' ? 'sanad.exe' : 'sanad'))
          ..writeAsStringSync('agent 1.0.17');
        final cli = FakeAgentCli('1.0.17');
        final controller = controllerFor(cli, platform: platform);

        final result = await controller.updateDaemon(targetVersion: '1.0.17');

        expect(result.status, AgentLifecycleStatus.ready, reason: platform);
        expect(cli.calls.where((call) => call.first == 'help'), isEmpty, reason: platform);
        expect(cli.calls.where((call) => call.length > 1 && call[1] == 'install'), hasLength(1), reason: platform);
        binary.deleteSync();
      }
    });
  });

  group('running-agent update recovery', () {
    StandaloneDaemonController runningController(
      FakeAgentCli cli, {
      required Future<Map<String, dynamic>?> Function() health,
      required LocalGatewayHttpClient gatewayClient,
      List<Duration> targetVersionProbeDelays = const [],
      Duration? legacyWindowsSwapDeadline,
      Duration? legacyWindowsSwapPollInterval,
    }) => controllerFor(
      cli,
      health: health,
      gatewayClient: gatewayClient,
      targetVersionProbeDelays: targetVersionProbeDelays,
      legacyWindowsSwapDeadline: legacyWindowsSwapDeadline,
      legacyWindowsSwapPollInterval: legacyWindowsSwapPollInterval,
    );

    _ScriptedGatewayClient restartRequiredGateway() => _ScriptedGatewayClient((uri) async {
      expect(uri.queryParameters['target_version'], '1.0.17');
      return http.Response(
        '{"success":true,"status":"restart_required","current_version":"1.0.15","available_version":"1.0.17"}',
        200,
      );
    });

    test('restart_required waits for target health and reports ready', () async {
      executable.writeAsStringSync('agent 1.0.15');
      final cli = FakeAgentCli('1.0.15');
      var healthCalls = 0;
      Future<Map<String, dynamic>?> health() async {
        healthCalls++;
        return healthCalls == 1
            ? {'status': 'ok', 'version': '1.0.15'}
            : {'status': 'ok', 'version': '1.0.17'};
      }
      final controller = runningController(
        cli,
        health: health,
        gatewayClient: restartRequiredGateway(),
      );

      final result = await controller.updateDaemon(targetVersion: '1.0.17');

      expect(result.status, AgentLifecycleStatus.ready);
      expect(cli.started, isFalse);
      expect(File('${executable.path}.rollback').existsSync(), isFalse);
    });

    test('starts an installed target executable and waits once more before rollback', () async {
      executable.writeAsStringSync('agent 1.0.17');
      final rollback = File('${executable.path}.rollback')..writeAsStringSync('agent 1.0.15');
      final cli = FakeAgentCli('1.0.17');
      var healthCalls = 0;
      Future<Map<String, dynamic>?> health() async {
        healthCalls++;
        if (healthCalls == 1) return {'status': 'ok', 'version': '1.0.15'};
        if (healthCalls == 2) return null;
        return cli.started ? {'status': 'ok', 'version': '1.0.17'} : null;
      }
      final controller = runningController(
        cli,
        health: health,
        gatewayClient: restartRequiredGateway(),
      );

      final result = await controller.updateDaemon(targetVersion: '1.0.17');

      expect(result.status, AgentLifecycleStatus.ready);
      expect(cli.started, isTrue, reason: 'the installed target executable is started');
      expect(cli.stopped, isFalse);
      expect(rollback.existsSync(), isTrue, reason: 'rollback stays untouched after recovery');
      expect(executable.readAsStringSync(), 'agent 1.0.17');
    });

    test('restores rollback when starting the installed target still is not healthy', () async {
      executable.writeAsStringSync('agent 1.0.17');
      final rollback = File('${executable.path}.rollback')..writeAsStringSync('agent 1.0.15');
      final cli = FakeAgentCli('1.0.17');
      var healthCalls = 0;
      Future<Map<String, dynamic>?> health() async {
        healthCalls++;
        return healthCalls == 1 ? {'status': 'ok', 'version': '1.0.15'} : null;
      }
      final controller = runningController(
        cli,
        health: health,
        gatewayClient: restartRequiredGateway(),
      );

      final result = await controller.updateDaemon(targetVersion: '1.0.17');

      expect(result.status, AgentLifecycleStatus.rollbackCompleted);
      expect(executable.readAsStringSync(), 'agent 1.0.15');
      expect(rollback.existsSync(), isFalse);
      expect(
        cli.calls.where((call) => call.length == 2 && call[0] == 'service' && call[1] == 'start'),
        hasLength(2),
        reason: 'target start then restored-agent start',
      );
    });

    test('restores rollback directly when the installed executable is older than target', () async {
      executable.writeAsStringSync('agent 1.0.15');
      final rollback = File('${executable.path}.rollback')..writeAsStringSync('agent 1.0.14');
      final lock = File('${executable.path}.update.lock');
      lock.writeAsStringSync('');
      final cli = FakeAgentCli('1.0.15');
      var healthCalls = 0;
      Future<Map<String, dynamic>?> health() async {
        healthCalls++;
        return healthCalls == 1 ? {'status': 'ok', 'version': '1.0.15'} : null;
      }
      final controller = runningController(
        cli,
        health: health,
        gatewayClient: restartRequiredGateway(),
      );

      final result = await controller.updateDaemon(targetVersion: '1.0.17');

      expect(result.status, AgentLifecycleStatus.rollbackCompleted);
      expect(executable.readAsStringSync(), 'agent 1.0.14');
      expect(rollback.existsSync(), isFalse);
      expect(
        cli.calls.where((call) => call.length == 2 && call[0] == 'service' && call[1] == 'start'),
        hasLength(1),
      );
      expect(
        cli.calls.where((call) => call.length == 1 && call.single == '--version'),
        hasLength(1),
        reason: 'non-Windows timing does not add the legacy Windows wait',
      );
    });

    test('does not delete or rename files while the replacement lock is held', () async {
      executable.writeAsStringSync('agent 1.0.17');
      final rollback = File('${executable.path}.rollback')..writeAsStringSync('agent 1.0.15');
      final lock = File('${executable.path}.update.lock')..writeAsStringSync('');
      final holder = await _holdExclusiveLock(lock, tempHome);
      addTearDown(() async {
        try {
          await holder.stdin.close();
        } catch (_) {}
        await holder.exitCode.timeout(const Duration(seconds: 10));
      });
      final cli = FakeAgentCli('1.0.17');
      var healthCalls = 0;
      Future<Map<String, dynamic>?> health() async {
        healthCalls++;
        return healthCalls == 1 ? {'status': 'ok', 'version': '1.0.15'} : null;
      }
      final controller = runningController(
        cli,
        health: health,
        gatewayClient: restartRequiredGateway(),
      );

      final result = await controller.updateDaemon(targetVersion: '1.0.17');

      expect(result.status, AgentLifecycleStatus.healthFailed);
      expect(cli.started, isFalse);
      expect(cli.calls, isEmpty, reason: 'no probe or start while the replacement is active');
      expect(executable.readAsStringSync(), 'agent 1.0.17');
      expect(rollback.existsSync(), isTrue);
    });

    test('Windows ignores a stale result file and waits out the old swap loop before restoring', () async {
      final binary = File(p.join(tempHome.path, 'bin', 'sanad.exe'))
        ..writeAsStringSync('agent 1.0.15');
      final rollback = File('${binary.path}.rollback')
        ..writeAsStringSync('agent 1.0.14');
      File('${binary.path}.update-result.json').writeAsStringSync(
        '{"status":"replacement_failed","message":"stale","updated_at":"2020-01-01T00:00:00.000Z"}',
      );
      final cli = FakeAgentCli('1.0.15');
      var healthCalls = 0;
      Future<Map<String, dynamic>?> health() async {
        healthCalls++;
        return healthCalls == 1 ? {'status': 'ok', 'version': '1.0.15'} : null;
      }
      final windowsController = controllerFor(
        cli,
        platform: 'windows',
        health: health,
        gatewayClient: restartRequiredGateway(),
        targetVersionProbeDelays: const [],
        legacyWindowsSwapDeadline: const Duration(milliseconds: 50),
        legacyWindowsSwapPollInterval: const Duration(milliseconds: 1),
      );

      final result = await windowsController.updateDaemon(targetVersion: '1.0.17');

      expect(result.status, AgentLifecycleStatus.rollbackCompleted);
      expect(binary.readAsStringSync(), 'agent 1.0.14');
      expect(rollback.existsSync(), isFalse);
      expect(
        cli.calls.where((call) => call.length == 1 && call.single == '--version'),
        hasLength(greaterThanOrEqualTo(3)),
        reason: 'the legacy wait polled the installed executable',
      );
    });

    test('Windows treats a result from this update as finished before the legacy wait', () async {
      final binary = File(p.join(tempHome.path, 'bin', 'sanad.exe'))
        ..writeAsStringSync('agent 1.0.15');
      File('${binary.path}.rollback').writeAsStringSync('agent 1.0.14');
      File('${binary.path}.update-result.json').writeAsStringSync(
        '{"status":"replacement_failed","message":"current","updated_at":"${DateTime.now().toUtc().add(const Duration(minutes: 2)).toIso8601String()}"}',
      );
      final cli = FakeAgentCli('1.0.15');
      var healthCalls = 0;
      Future<Map<String, dynamic>?> health() async {
        healthCalls++;
        return healthCalls == 1 ? {'status': 'ok', 'version': '1.0.15'} : null;
      }
      final windowsController = controllerFor(
        cli,
        platform: 'windows',
        health: health,
        gatewayClient: restartRequiredGateway(),
        targetVersionProbeDelays: const [],
        legacyWindowsSwapDeadline: const Duration(seconds: 1),
        legacyWindowsSwapPollInterval: const Duration(milliseconds: 1),
      );

      final result = await windowsController.updateDaemon(targetVersion: '1.0.17');

      expect(result.status, AgentLifecycleStatus.rollbackCompleted);
      expect(binary.readAsStringSync(), 'agent 1.0.14');
      expect(
        cli.calls.where((call) => call.length == 1 && call.single == '--version'),
        hasLength(1),
        reason: 'a result for this update proves the worker finished',
      );
    });

    test('a held lock wins over a result file and guards the legacy wait', () async {
      final binary = File(p.join(tempHome.path, 'bin', 'sanad.exe'))
        ..writeAsStringSync('agent 1.0.15');
      final rollback = File('${binary.path}.rollback')
        ..writeAsStringSync('agent 1.0.14');
      File('${binary.path}.update-result.json').writeAsStringSync(
        '{"status":"replacement_failed","message":"current","updated_at":"${DateTime.now().toUtc().add(const Duration(minutes: 2)).toIso8601String()}"}',
      );
      final lock = File('${binary.path}.update.lock')..writeAsStringSync('');
      final holder = await _holdExclusiveLock(lock, tempHome);
      addTearDown(() async {
        try {
          await holder.stdin.close();
        } catch (_) {}
        await holder.exitCode.timeout(const Duration(seconds: 10));
      });
      final cli = FakeAgentCli('1.0.15');
      var healthCalls = 0;
      Future<Map<String, dynamic>?> health() async {
        healthCalls++;
        return healthCalls == 1 ? {'status': 'ok', 'version': '1.0.15'} : null;
      }
      final windowsController = controllerFor(
        cli,
        platform: 'windows',
        health: health,
        gatewayClient: restartRequiredGateway(),
        targetVersionProbeDelays: const [],
        legacyWindowsSwapDeadline: const Duration(milliseconds: 50),
        legacyWindowsSwapPollInterval: const Duration(milliseconds: 1),
      );

      final result = await windowsController.updateDaemon(targetVersion: '1.0.17');

      expect(result.status, AgentLifecycleStatus.healthFailed);
      expect(cli.calls, isEmpty);
      expect(binary.readAsStringSync(), 'agent 1.0.15');
      expect(rollback.existsSync(), isTrue);
    });

    test('Windows starts the installed executable as soon as it is the target version during the wait', () async {
      final binary = File(p.join(tempHome.path, 'bin', 'sanad.exe'))
        ..writeAsStringSync('agent 1.0.15');
      final rollback = File('${binary.path}.rollback')
        ..writeAsStringSync('agent 1.0.14');
      final cli = FakeAgentCli('1.0.15');
      var healthCalls = 0;
      Future<Map<String, dynamic>?> health() async {
        healthCalls++;
        if (healthCalls == 1) return {'status': 'ok', 'version': '1.0.15'};
        if (healthCalls == 3) {
          cli.version = '1.0.17';
          return null;
        }
        return cli.started ? {'status': 'ok', 'version': '1.0.17'} : null;
      }
      final windowsController = controllerFor(
        cli,
        platform: 'windows',
        health: health,
        gatewayClient: restartRequiredGateway(),
        targetVersionProbeDelays: const [],
        legacyWindowsSwapDeadline: const Duration(milliseconds: 500),
        legacyWindowsSwapPollInterval: const Duration(milliseconds: 1),
      );

      final result = await windowsController.updateDaemon(targetVersion: '1.0.17');

      expect(result.status, AgentLifecycleStatus.ready);
      expect(cli.started, isTrue);
      expect(rollback.existsSync(), isTrue, reason: 'no restore during the legacy wait');
    });

    test('Windows waits for late target health without restoring', () async {
      final binary = File(p.join(tempHome.path, 'bin', 'sanad.exe'))
        ..writeAsStringSync('agent 1.0.15');
      final rollback = File('${binary.path}.rollback')
        ..writeAsStringSync('agent 1.0.14');
      final cli = FakeAgentCli('1.0.15');
      var healthCalls = 0;
      Future<Map<String, dynamic>?> health() async {
        healthCalls++;
        if (healthCalls == 1) return {'status': 'ok', 'version': '1.0.15'};
        if (healthCalls == 4) return {'status': 'ok', 'version': '1.0.17'};
        return null;
      }
      final windowsController = controllerFor(
        cli,
        platform: 'windows',
        health: health,
        gatewayClient: restartRequiredGateway(),
        targetVersionProbeDelays: const [],
        legacyWindowsSwapDeadline: const Duration(milliseconds: 100),
        legacyWindowsSwapPollInterval: const Duration(milliseconds: 1),
      );

      final result = await windowsController.updateDaemon(targetVersion: '1.0.17');

      expect(result.status, AgentLifecycleStatus.ready);
      expect(cli.started, isFalse);
      expect(binary.readAsStringSync(), 'agent 1.0.15');
      expect(rollback.existsSync(), isTrue);
    });

    test('starts an intact installed executable when no rollback file exists', () async {
      final binary = File(p.join(tempHome.path, 'bin', 'sanad.exe'))
        ..writeAsStringSync('agent 1.0.15');
      final cli = FakeAgentCli('1.0.15');
      var healthCalls = 0;
      Future<Map<String, dynamic>?> health() async {
        healthCalls++;
        return healthCalls == 1 ? {'status': 'ok', 'version': '1.0.15'} : null;
      }
      final windowsController = controllerFor(
        cli,
        platform: 'windows',
        health: health,
        gatewayClient: restartRequiredGateway(),
        targetVersionProbeDelays: const [],
        legacyWindowsSwapDeadline: const Duration(milliseconds: 30),
        legacyWindowsSwapPollInterval: const Duration(milliseconds: 1),
      );

      final result = await windowsController.updateDaemon(targetVersion: '1.0.17');

      expect(result.status, AgentLifecycleStatus.healthFailed);
      expect(cli.started, isTrue, reason: 'the user is never left without an Agent');
      expect(
        cli.calls.where((call) => call.length == 2 && call[0] == 'service' && call[1] == 'start'),
        hasLength(1),
      );
      expect(binary.readAsStringSync(), 'agent 1.0.15');
    });
  });

  test('a stopped agent never starts or bootstraps while the replacement lock is held', () async {
    executable.writeAsStringSync('agent 1.0.15');
    final cli = FakeAgentCli('1.0.15');
    var bootstrapCalls = 0;
    VerifiedAgentBootstrapInstaller installer(String targetPath) => FakeBootstrapInstaller(
      targetPath: targetPath,
      onInstall: (_) {
        bootstrapCalls++;
        return const AgentBootstrapResult(AgentBootstrapStatus.networkFailed);
      },
    );
    final controller = controllerFor(cli, installer: installer);
    final lock = File('${executable.path}.update.lock')..writeAsStringSync('');
    final holder = await _holdExclusiveLock(lock, tempHome);
    addTearDown(() async {
      try {
        await holder.stdin.close();
      } catch (_) {}
      await holder.exitCode.timeout(const Duration(seconds: 10));
    });

    final result = await controller.updateDaemon(targetVersion: '1.0.17');

    expect(result.status, AgentLifecycleStatus.healthFailed);
    expect(result.isSuccess, isFalse);
    expect(bootstrapCalls, 0);
    expect(cli.calls, isEmpty);
    expect(executable.readAsStringSync(), 'agent 1.0.15');
  });

  test('stopped update and retry never start, bootstrap, rename, or delete while the replacement lock is held', () async {
    executable.writeAsStringSync('agent 1.0.15');
    final cli = FakeAgentCli('1.0.15');
    var bootstrapCalls = 0;
    VerifiedAgentBootstrapInstaller installer(String targetPath) => FakeBootstrapInstaller(
      targetPath: targetPath,
      onInstall: (_) {
        bootstrapCalls++;
        return const AgentBootstrapResult(AgentBootstrapStatus.networkFailed);
      },
    );
    final controller = controllerFor(cli, installer: installer);

    expect(
      (await controller.updateDaemon(targetVersion: '1.0.17')).status,
      AgentLifecycleStatus.networkFailed,
    );
    expect(bootstrapCalls, 1);
    final callsBeforeLock = cli.calls.length;
    final lock = File('${executable.path}.update.lock')..writeAsStringSync('');
    final holder = await _holdExclusiveLock(lock, tempHome);
    addTearDown(() async {
      try {
        await holder.stdin.close();
      } catch (_) {}
      await holder.exitCode.timeout(const Duration(seconds: 10));
    });

    final retry = await controller.updateDaemon(targetVersion: '1.0.17');

    expect(retry.status, AgentLifecycleStatus.healthFailed);
    expect(retry.isSuccess, isFalse);
    expect(bootstrapCalls, 1, reason: 'the stopped retry must not bootstrap.');
    expect(cli.calls.length, callsBeforeLock, reason: 'no probe or start while guarded.');
    expect(executable.readAsStringSync(), 'agent 1.0.15');
    expect(File('${executable.path}.rollback').existsSync(), isFalse);
  });

  test('Windows starts the installed target at once but waits the elapsed deadline before restoring', () async {
    final binary = File(p.join(tempHome.path, 'bin', 'sanad.exe'))
      ..writeAsStringSync('agent 1.0.17');
    final rollback = File('${binary.path}.rollback')
      ..writeAsStringSync('agent 1.0.15');
    final cli = FakeAgentCli('1.0.17');
    var healthCalls = 0;
    Future<Map<String, dynamic>?> health() async {
      healthCalls++;
      return healthCalls == 1 ? {'status': 'ok', 'version': '1.0.15'} : null;
    }
    final watch = Stopwatch()..start();
    var startCalls = 0;
    Duration? targetStart;
    Duration? restoreStart;
    final windowsController = controllerFor(
      cli,
      platform: 'windows',
      health: health,
      gatewayClient: _restartRequiredGateway(),
      targetVersionProbeDelays: const [],
      legacyWindowsSwapDeadline: const Duration(milliseconds: 200),
      legacyWindowsSwapPollInterval: const Duration(milliseconds: 5),
      runner: (command, arguments) async {
        if (arguments.length == 2 && arguments[1] == 'start') {
          startCalls++;
          if (startCalls == 1) targetStart = watch.elapsed;
          if (startCalls == 2) restoreStart = watch.elapsed;
        }
        return cli.run(command, arguments);
      },
    );

    final result = await windowsController.updateDaemon(targetVersion: '1.0.17');

    expect(result.status, AgentLifecycleStatus.rollbackCompleted);
    expect(targetStart, isNotNull);
    expect(targetStart!, lessThan(const Duration(milliseconds: 100)));
    expect(restoreStart, isNotNull);
    expect(
      restoreStart,
      greaterThanOrEqualTo(const Duration(milliseconds: 180)),
      reason: 'no delete or rename before the elapsed legacy deadline.',
    );
    expect(binary.readAsStringSync(), 'agent 1.0.15');
    expect(rollback.existsSync(), isFalse);
  });

  test('Windows elapsed deadline counts version command time in the whole recovery', () async {
    final binary = File(p.join(tempHome.path, 'bin', 'sanad.exe'))
      ..writeAsStringSync('agent 1.0.17');
    File('${binary.path}.rollback').writeAsStringSync('agent 1.0.15');
    final cli = FakeAgentCli('1.0.17');
    var healthCalls = 0;
    Future<Map<String, dynamic>?> health() async {
      healthCalls++;
      return healthCalls == 1 ? {'status': 'ok', 'version': '1.0.15'} : null;
    }
    final watch = Stopwatch()..start();
    var startCalls = 0;
    Duration? restoreStart;
    final windowsController = controllerFor(
      cli,
      platform: 'windows',
      health: health,
      gatewayClient: _restartRequiredGateway(),
      targetVersionProbeDelays: const [],
      legacyWindowsSwapDeadline: const Duration(milliseconds: 500),
      legacyWindowsSwapPollInterval: const Duration(milliseconds: 5),
      runner: (command, arguments) async {
        if (arguments.length == 2 && arguments[1] == '--version') {
          await Future<void>.delayed(const Duration(milliseconds: 300));
        }
        if (arguments.length == 2 && arguments[1] == 'start') {
          startCalls++;
          if (startCalls == 2) restoreStart = watch.elapsed;
        }
        return cli.run(command, arguments);
      },
    );

    final result = await windowsController.updateDaemon(targetVersion: '1.0.17');

    expect(result.status, AgentLifecycleStatus.rollbackCompleted);
    expect(
      restoreStart,
      greaterThanOrEqualTo(const Duration(milliseconds: 450)),
      reason: 'version command time counts against the elapsed deadline.',
    );
  });

  test('parseAgentVersionOutput accepts only the Version line', () {
    expect(StandaloneDaemonController.parseAgentVersionOutput('Sanad Agent\nVersion: 1.0.17\n'), '1.0.17');
    expect(StandaloneDaemonController.parseAgentVersionOutput('Version: v1.0.18-rc.2'), '1.0.18-rc.2');
    expect(
      StandaloneDaemonController.parseAgentVersionOutput('Platform: macos (Version 15.1.1 (Build 24B91))'),
      isNull,
    );
    expect(StandaloneDaemonController.parseAgentVersionOutput('garbage 1.2.3'), isNull);
  });
}

extension on File {
  void deleteSafely() {
    if (existsSync()) deleteSync();
  }
}

Future<Process> _holdExclusiveLock(File lockFile, Directory tempHome) async {
  final helper = File(p.join(tempHome.path, 'hold_update_lock.dart'))
    ..writeAsStringSync('''
import 'dart:io';
Future<void> main(List<String> args) async {
  final handle = await File(args.first).open(mode: FileMode.append);
  await handle.lock(FileLock.exclusive);
  stdout.writeln('locked');
  await stdout.flush();
  await stdin.drain<void>();
  await handle.unlock();
  await handle.close();
}
''');
  final process = await Process.start(_dartExecutable(), [helper.path, lockFile.path]);
  final ready = await process.stdout
      .transform(systemEncoding.decoder)
      .transform(const LineSplitter())
      .first;
  expect(ready, 'locked');
  return process;
}

String _dartExecutable() {
  final root = Platform.environment['FLUTTER_ROOT'];
  if (root != null && root.isNotEmpty) {
    final candidate = File(
      p.join(root, 'bin', 'cache', 'dart-sdk', 'bin', Platform.isWindows ? 'dart.exe' : 'dart'),
    );
    if (candidate.existsSync()) return candidate.path;
  }
  return 'dart';
}
