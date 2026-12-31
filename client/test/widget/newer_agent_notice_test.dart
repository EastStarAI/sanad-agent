import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:sanad_client/features/devices/data/daemon/local_daemon_controller.dart';
import 'package:sanad_client/features/devices/data/device_connection_coordinator.dart';
import 'package:sanad_client/features/devices/presentation/widgets/installation_terminal_view.dart';
import 'package:sanad_client/features/devices/presentation/widgets/local_agent_lifecycle_notice.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

import '../mocks/mock_socket_service.dart';

class _ReadySocket extends FakeSanadSocketService {
  _ReadySocket() : super(hardwareId: 'device-1', isLocalTransport: true) {
    setConnected(true);
  }

  @override
  bool get isReady => true;
}

/// A controller whose stopped or running agent is newer than the Client.
class _NewerAgentController implements LocalDaemonController {
  @override
  bool get ownsStoppedAgentLifecycle => true;
  @override
  bool get shouldAutoStart => true;
  @override
  bool isServiceInstalled() => true;
  @override
  Future<bool> isDaemonRunning() async => true;
  @override
  Future<Map<String, dynamic>?> getDaemonHealth() async => {'version': '1.0.18'};
  @override
  Future<String?> getDaemonVersion() async => '1.0.18';
  @override
  Future<bool> install() async => true;
  @override
  Future<bool> restartDaemon() async => true;
  @override
  Future<bool> startDaemon() async => true;
  @override
  Future<bool> stopDaemon() async => true;
  @override
  Future<AgentLifecycleResult> updateDaemon({
    required String targetVersion,
    void Function(double progress)? onProgress,
    void Function()? onUpdateStarted,
  }) async => const AgentLifecycleResult(AgentLifecycleStatus.newerAgentInUse, agentVersion: '1.0.18');
}

/// A controller whose release chain is refused on this machine.
class _TlsTrustFailedController implements LocalDaemonController {
  @override
  bool get ownsStoppedAgentLifecycle => true;
  @override
  bool get shouldAutoStart => false;
  @override
  bool isServiceInstalled() => false;
  @override
  Future<bool> isDaemonRunning() async => false;
  @override
  Future<Map<String, dynamic>?> getDaemonHealth() async => null;
  @override
  Future<String?> getDaemonVersion() async => null;
  @override
  Future<bool> install() async => false;
  @override
  Future<bool> restartDaemon() async => false;
  @override
  Future<bool> startDaemon() async => false;
  @override
  Future<bool> stopDaemon() async => false;
  @override
  Future<AgentLifecycleResult> updateDaemon({
    required String targetVersion,
    void Function(double progress)? onProgress,
    void Function()? onUpdateStarted,
  }) async => const AgentLifecycleResult(AgentLifecycleStatus.tlsTrustFailed);
}

/// A running older agent whose update fails; [runningVersion] is what the
/// agent still reports afterwards (`null` when no agent runs at all).
class _ReconnectingSocket extends FakeSanadSocketService {
  _ReconnectingSocket() : super(hardwareId: 'device-1', isLocalTransport: true);

  @override
  Future<void> connect() async => setConnected(true);

  @override
  bool get isReady => isConnected;
}

class _FailedUpdateController implements LocalDaemonController {
  _FailedUpdateController({
    this.runningVersion = '1.0.16',
    this.status = AgentLifecycleStatus.networkFailed,
  });

  final String? runningVersion;
  AgentLifecycleStatus status;
  int updateCalls = 0;
  Completer<void>? updateGate;

  @override
  bool get ownsStoppedAgentLifecycle => true;
  @override
  bool get shouldAutoStart => true;
  @override
  bool isServiceInstalled() => true;
  @override
  Future<bool> isDaemonRunning() async => runningVersion != null;
  @override
  Future<Map<String, dynamic>?> getDaemonHealth() async => runningVersion == null ? null : {'version': runningVersion};
  @override
  Future<String?> getDaemonVersion() async => runningVersion;
  @override
  Future<bool> install() async => false;
  @override
  Future<bool> restartDaemon() async => false;
  @override
  Future<bool> startDaemon() async => false;
  @override
  Future<bool> stopDaemon() async => false;
  @override
  Future<AgentLifecycleResult> updateDaemon({
    required String targetVersion,
    void Function(double progress)? onProgress,
    void Function()? onUpdateStarted,
  }) async {
    updateCalls++;
    onUpdateStarted?.call();
    await updateGate?.future;
    return AgentLifecycleResult(status);
  }
}

Widget _app(Widget child, Locale locale) => MaterialApp(
  locale: locale,
  localizationsDelegates: AppLocalizations.localizationsDelegates,
  supportedLocales: AppLocalizations.supportedLocales,
  home: Scaffold(body: child),
);

void main() {
  late DeviceConnectionCoordinator coordinator;
  final controller = _NewerAgentController();

  setUp(() {
    coordinator = DeviceConnectionCoordinator(
      cloudSocketService: FakeSanadSocketService(hardwareId: 'device-1'),
      localSocketService: _ReadySocket(),
      currentDeviceId: 'device-1',
      daemonController: controller,
      expectedVersion: '1.0.17',
    );
    GetIt.instance
      ..registerSingleton<LocalDaemonController>(controller)
      ..registerSingleton<DeviceConnectionCoordinator>(coordinator);
  });

  tearDown(() async {
    await GetIt.instance.reset();
    coordinator.dispose();
  });

  for (final locale in const [Locale('en'), Locale('ar')]) {
    testWidgets('Run Sanad Locally treats a newer agent in use as success with a notice ($locale)', (tester) async {
      var completed = false;
      String? failure;
      await tester.pumpWidget(
        _app(
          InstallationTerminalView(
            versionTag: 'v1.0.17',
            onComplete: () => completed = true,
            onFailure: (error) => failure = error,
          ),
          locale,
        ),
      );
      await tester.pumpAndSettle();

      final l10n = await AppLocalizations.delegate.load(locale);
      expect(failure, isNull);
      expect(completed, isTrue);
      expect(find.textContaining(l10n.newerAgentInUseNotice('1.0.18', '1.0.17')), findsOneWidget);
      expect(find.textContaining('[ERROR]'), findsNothing);
    });

    testWidgets('Settings shows the localized newer-agent notice ($locale)', (tester) async {
      await tester.pumpWidget(_app(LocalAgentLifecycleNotice(coordinator: coordinator), locale));
      expect(find.byKey(const Key('local_agent_newer_notice')), findsNothing);

      await coordinator.checkAndStartLocalDaemon();
      await tester.pumpAndSettle();

      final l10n = await AppLocalizations.delegate.load(locale);
      expect(find.byKey(const Key('local_agent_newer_notice')), findsOneWidget);
      expect(find.text(l10n.newerAgentInUseNotice('1.0.18', '1.0.17')), findsOneWidget);
    });
  }

  group('refused release certificate', () {
    final tlsController = _TlsTrustFailedController();

    setUp(() async {
      // The outer scope registers its own controller; this group owns a
      // controller whose release chain is refused instead.
      await GetIt.instance.reset();
      coordinator = DeviceConnectionCoordinator(
        cloudSocketService: FakeSanadSocketService(hardwareId: 'device-1'),
        localSocketService: _ReadySocket(),
        currentDeviceId: 'device-1',
        daemonController: tlsController,
        expectedVersion: '1.0.23',
      );
      GetIt.instance
        ..registerSingleton<LocalDaemonController>(tlsController)
        ..registerSingleton<DeviceConnectionCoordinator>(coordinator);
    });

    tearDown(() async {
      await GetIt.instance.reset();
      coordinator.dispose();
    });

    for (final locale in const [Locale('en'), Locale('ar')]) {
      testWidgets('Run Sanad Locally names the cause and the remedies ($locale)', (tester) async {
        // The reported regression: a refused certificate surfaced as raw
        // BoringSSL text with no cause or remedy. The outcome stays a failure,
        // and the message is now localized and actionable.
        String? failure;
        await tester.pumpWidget(
          _app(
            InstallationTerminalView(
              versionTag: 'v1.0.23',
              onComplete: () {},
              onFailure: (error) => failure = error,
            ),
            locale,
          ),
        );
        await tester.pumpAndSettle();

        final l10n = await AppLocalizations.delegate.load(locale);
        expect(failure, l10n.agentInstallTlsTrustFailed);
        expect(find.textContaining(l10n.agentInstallTlsTrustFailed), findsOneWidget);
        expect(find.textContaining('HandshakeException'), findsNothing);
        expect(find.textContaining('CERTIFICATE_VERIFY_FAILED'), findsNothing);
      });
    }
  });

  group('restart notice', () {
    for (final locale in const [Locale('en'), Locale('ar')]) {
      testWidgets('shows one message when the agent did not come back ($locale)', (tester) async {
        await tester.pumpWidget(_app(const SizedBox(), locale));
        final context = tester.element(find.byType(SizedBox));

        await restartLocalAgentWithNotice(context, () async => false);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));

        final l10n = await AppLocalizations.delegate.load(locale);
        expect(find.byType(SnackBar), findsOneWidget);
        expect(find.text(l10n.localAgentRestartFailed), findsOneWidget);
      });

      testWidgets('shows nothing when the agent came back ($locale)', (tester) async {
        await tester.pumpWidget(_app(const SizedBox(), locale));
        final context = tester.element(find.byType(SizedBox));

        await restartLocalAgentWithNotice(context, () async => true);
        await tester.pump();

        expect(find.byType(SnackBar), findsNothing);
      });
    }
  });

  group('failed startup update with the old agent still running', () {
    late _FailedUpdateController failedController;

    setUp(() async {
      await GetIt.instance.reset();
      failedController = _FailedUpdateController();
      coordinator = DeviceConnectionCoordinator(
        cloudSocketService: FakeSanadSocketService(hardwareId: 'device-1'),
        localSocketService: _ReadySocket(),
        currentDeviceId: 'device-1',
        daemonController: failedController,
        expectedVersion: '1.0.23',
      );
    });

    tearDown(() async {
      await GetIt.instance.reset();
      coordinator.dispose();
    });

    for (final locale in const [Locale('en'), Locale('ar')]) {
      testWidgets('shows one notice naming the running version, and retry starts one update ($locale)', (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        await tester.pumpWidget(_app(LocalAgentLifecycleNotice(coordinator: coordinator), locale));
        expect(find.byKey(const Key('local_agent_update_failed_notice')), findsNothing);

        await coordinator.checkAndStartLocalDaemon();
        await tester.pumpAndSettle();

        final l10n = await AppLocalizations.delegate.load(locale);
        expect(find.byKey(const Key('local_agent_update_failed_notice')), findsOneWidget);
        expect(find.text(l10n.agentUpdateFailedRunningVersion('1.0.16')), findsOneWidget);
        expect(failedController.updateCalls, 1);

        // One tap starts the existing startup update under its busy state;
        // a second tap while it runs starts nothing more.
        failedController.updateGate = Completer<void>();
        await tester.tap(find.byKey(const Key('local_agent_update_retry_button')));
        await tester.pump();
        expect(failedController.updateCalls, 2);
        final retry = tester.widget<TextButton>(find.byKey(const Key('local_agent_update_retry_button')));
        expect(retry.onPressed, isNull, reason: 'busy while the retry update runs');
        await tester.tap(find.byKey(const Key('local_agent_update_retry_button')), warnIfMissed: false);
        expect(failedController.updateCalls, 2);

        failedController.updateGate!.complete();
        failedController.updateGate = null;
        await tester.pumpAndSettle();
        expect(failedController.updateCalls, 2);
      });

      testWidgets('an auth failure is not claimed as a failed update ($locale)', (tester) async {
        await GetIt.instance.reset();
        final authController = _FailedUpdateController(status: AgentLifecycleStatus.authFailed);
        coordinator.dispose();
        coordinator = DeviceConnectionCoordinator(
          cloudSocketService: FakeSanadSocketService(hardwareId: 'device-1'),
          localSocketService: _ReadySocket(),
          currentDeviceId: 'device-1',
          daemonController: authController,
          expectedVersion: '1.0.23',
        );

        await tester.pumpWidget(_app(LocalAgentLifecycleNotice(coordinator: coordinator), locale));
        await coordinator.checkAndStartLocalDaemon();
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('local_agent_update_failed_notice')), findsNothing);
      });

      testWidgets('one tap starts exactly one update with a disconnected socket (failure) ($locale)', (tester) async {
        await GetIt.instance.reset();
        final socket = _ReconnectingSocket();
        final failing = _FailedUpdateController();
        coordinator.dispose();
        coordinator = DeviceConnectionCoordinator(
          cloudSocketService: FakeSanadSocketService(hardwareId: 'device-1'),
          localSocketService: socket,
          currentDeviceId: 'device-1',
          daemonController: failing,
          expectedVersion: '1.0.23',
        );
        expect(socket.isConnected, isFalse);

        await tester.pumpWidget(_app(LocalAgentLifecycleNotice(coordinator: coordinator), locale));
        await coordinator.checkAndStartLocalDaemon();
        await tester.pumpAndSettle();
        expect(failing.updateCalls, 1);
        expect(socket.isConnected, isFalse);

        await tester.tap(find.byKey(const Key('local_agent_update_retry_button')));
        await tester.pumpAndSettle();
        expect(failing.updateCalls, 2, reason: 'one tap must not start a second update via reconnect');
      });

      testWidgets('one tap starts exactly one update and reconnects after success ($locale)', (tester) async {
        await GetIt.instance.reset();
        final socket = _ReconnectingSocket();
        final flaky = _FailedUpdateController();
        coordinator.dispose();
        coordinator = DeviceConnectionCoordinator(
          cloudSocketService: FakeSanadSocketService(hardwareId: 'device-1'),
          localSocketService: socket,
          currentDeviceId: 'device-1',
          daemonController: flaky,
          expectedVersion: '1.0.23',
        );

        await tester.pumpWidget(_app(LocalAgentLifecycleNotice(coordinator: coordinator), locale));
        await coordinator.checkAndStartLocalDaemon();
        await tester.pumpAndSettle();
        expect(flaky.updateCalls, 1);
        expect(socket.isConnected, isFalse);

        flaky.status = AgentLifecycleStatus.ready;
        await tester.tap(find.byKey(const Key('local_agent_update_retry_button')));
        await tester.pumpAndSettle();
        expect(flaky.updateCalls, 2, reason: 'one tap must not start a second update via reconnect');
        expect(socket.isConnected, isTrue, reason: 'the local socket reconnects after a successful retry');
        expect(find.byKey(const Key('local_agent_update_failed_notice')), findsNothing);
      });

      testWidgets('shows nothing when no agent runs after the failed update ($locale)', (tester) async {
        await GetIt.instance.reset();
        final stoppedController = _FailedUpdateController(runningVersion: null);
        coordinator.dispose();
        coordinator = DeviceConnectionCoordinator(
          cloudSocketService: FakeSanadSocketService(hardwareId: 'device-1'),
          localSocketService: _ReadySocket(),
          currentDeviceId: 'device-1',
          daemonController: stoppedController,
          expectedVersion: '1.0.23',
        );

        await tester.pumpWidget(_app(LocalAgentLifecycleNotice(coordinator: coordinator), locale));
        await coordinator.checkAndStartLocalDaemon();
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('local_agent_update_failed_notice')), findsNothing);
      });
    }
  });
}
