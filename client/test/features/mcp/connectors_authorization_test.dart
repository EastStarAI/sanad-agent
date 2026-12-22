import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logging/logging.dart';
import 'package:provider/provider.dart';
import 'package:toastification/toastification.dart';

import 'package:sanad_client/core/di/injection.dart';
import 'package:sanad_client/features/devices/data/device_command_client.dart';
import 'package:sanad_client/features/devices/data/device_connection_coordinator.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/mcp/data/mcp_runtime_client.dart';
import 'package:sanad_client/features/mcp/domain/models/connector_catalog_models.dart';
import 'package:sanad_client/features/mcp/domain/models/mcp_runtime_models.dart';
import 'package:sanad_client/features/mcp/domain/models/mcp_server_config.dart';
import 'package:sanad_client/features/mcp/presentation/screens/connectors_tab_screen.dart';
import 'package:sanad_client/infrastructure/local_tools/workspace_tool_runtime_context.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:sanad_client/utils/toast_utils.dart';

import '../../mocks/mock_socket_service.dart';

/// Task 546g — granted scopes, reauthorization, and revocation on the
/// connector directory.
void main() {
  late FakeSanadSocketService cloudSocket;
  late FakeSanadSocketService localSocket;
  late DeviceConnectionCoordinator coordinator;
  late _StubMcpClient client;
  late DeviceConfig device;
  late String? copiedText;
  late List<String> logLines;
  late List<String> errors;
  late List<String> notices;
  StreamSubscription<LogRecord>? logRecords;
  Level originalLevel = Level.INFO;

  setUp(() async {
    copiedText = null;
    logLines = <String>[];
    errors = <String>[];
    notices = <String>[];
    originalLevel = Logger.root.level;
    Logger.root.level = Level.ALL;
    logRecords = Logger.root.onRecord.listen(
      (record) => logLines.add(record.message),
    );
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
          if (call.method == 'Clipboard.setData') {
            copiedText = (call.arguments as Map)['text']?.toString();
          }
          return null;
        });
    ToastUtils.debugOnShowError = errors.add;
    ToastUtils.debugOnShowInfo = notices.add;
    await getIt.reset();
    getIt.registerSingleton<WorkspaceToolRuntimeContext>(
      WorkspaceToolRuntimeContext(),
    );
    cloudSocket = FakeSanadSocketService();
    localSocket = FakeSanadSocketService();
    coordinator = DeviceConnectionCoordinator(
      cloudSocketService: cloudSocket,
      localSocketService: localSocket,
      currentDeviceId: 'device-1',
    );
    device = DeviceConfig(
      id: 'agent-1',
      name: 'Test device',
      hardwareId: 'device-1',
      isOnline: true,
    );
    client = _StubMcpClient(coordinator);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/url_launcher'),
          (call) async => call.method == 'launch',
        );
  });

  tearDown(() async {
    await getIt.reset();
    await logRecords?.cancel();
    Logger.root.level = originalLevel;
    ToastUtils.debugOnShowError = null;
    ToastUtils.debugOnShowInfo = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/url_launcher'),
          null,
        );
    coordinator.dispose();
    cloudSocket.dispose();
    localSocket.dispose();
  });

  Future<void> pumpTab(
    WidgetTester tester, {
    Size size = const Size(1100, 1600),
    Future<bool> Function(Uri url)? launcher,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      Provider<McpRuntimeClient>.value(
        value: client,
        child: ToastificationWrapper(
          child: MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: const [Locale('en'), Locale('ar')],
            home: Scaffold(
              body: ConnectorsTabScreen(
                device: device,
                authorizationLauncher: launcher,
              ),
            ),
          ),
        ),
      ),
    );
    await _pumpFrames(tester);
  }

  group('authorization transparency', () {
    testWidgets('shows granted scopes and the connection state', (tester) async {
      client.catalog = _catalog([
        _entry(
          id: 'azure-devops',
          state: 'connected',
          authorization: const {'kind': 'oauth_user_client'},
          grantedScopes: const ['vso.work', 'vso.build'],
        ),
      ]);

      await pumpTab(tester);
      await tester.tap(find.byKey(const Key('connectors_entry_azure-devops')));
      await _pumpFrames(tester);
      final l10n = await AppLocalizations.delegate.load(const Locale('en'));

      expect(
  find.descendant(
    of: find.byKey(const Key('connectors_card_azure-devops')),
    matching: find.byTooltip(l10n.connectorsStateConnected),
  ),
  findsOneWidget,
);
      expect(
        find.text(l10n.connectorsScopesGranted),
        findsOneWidget,
        reason: 'the provider confirmed the scopes',
      );
      expect(find.text('vso.work'), findsOneWidget);
      expect(find.text('vso.build'), findsOneWidget);
    });

    testWidgets('falls back to the declared scopes and labels them as requested', (
      tester,
    ) async {
      client.catalog = _catalog([
        _entry(
          id: 'linear',
          state: 'connected',
          authorization: const {'kind': 'oauth_dynamic_registration'},
          scopes: const ['read', 'write'],
        ),
      ]);

      await pumpTab(tester);
      await tester.tap(find.byKey(const Key('connectors_entry_linear')));
      await _pumpFrames(tester);
      final l10n = await AppLocalizations.delegate.load(const Locale('en'));

      expect(find.text(l10n.connectorsScopesRequested), findsOneWidget);
      expect(find.text(l10n.connectorsScopesGranted), findsNothing);
      expect(find.text('read'), findsOneWidget);
    });

    testWidgets('an entry with no scopes at all renders no scope block', (
      tester,
    ) async {
      client.catalog = _catalog([
        _entry(id: 'deepwiki', state: 'connected', authorization: const {'kind': 'none'}),
      ]);

      await pumpTab(tester);
      await tester.tap(find.byKey(const Key('connectors_entry_deepwiki')));
      await _pumpFrames(tester);

      expect(find.byKey(const Key('connectors_scopes_deepwiki')), findsNothing);
    });

    testWidgets('states the exact redirect and that the browser must run beside '
        'the agent', (tester) async {
      client.catalog = _catalog([
        _entry(
          id: 'azure-devops',
          state: 'not_connected',
          authorization: {
            'kind': 'oauth_user_client',
            'setup_note': 'Create an app registration.',
            'redirect': const {
              'host': '127.0.0.1',
              'port': 27418,
              'uri': 'http://127.0.0.1:27418/callback',
            },
          },
        ),
      ]);

      await pumpTab(tester);
      await tester.tap(find.byKey(const Key('connectors_entry_azure-devops')));
      await _pumpFrames(tester);
      final l10n = await AppLocalizations.delegate.load(const Locale('en'));

      expect(find.byKey(const Key('connectors_redirect_azure-devops')), findsOneWidget);
      expect(find.text('http://127.0.0.1:27418/callback'), findsOneWidget);
      expect(find.text(l10n.connectorsRedirectSameMachine), findsOneWidget);
    });
  });

  group('reauthorization', () {
    testWidgets('signs in again without asking for the application ID and '
        'without creating a second connector', (tester) async {
      client.catalog = _catalog([
        _entry(
          id: 'azure-devops',
          state: 'connected',
          authorization: const {'kind': 'oauth_user_client'},
        ),
      ]);
      client.serverSnapshot = _serverSnapshot('azure-devops');
      client.onConnect = (entryId) => ConnectorConnectResult(
        entryId: entryId,
        connectionState: ConnectorConnectionState.authorizationRequired,
        authorization: ConnectorAuthorizationKind.userSuppliedClient,
        config: const {'name': 'azure-devops'},
        oauth: const {
          'flow_id': 'flow-1',
          'status': 'authorization_required',
          'authorization_url': 'https://login.example/authorize?client_id=app-1',
        },
      );
      client.onStatus = () => McpOAuthFlow.fromJson({
        'flow_id': 'flow-1',
        'status': 'approved',
      });
      client.onComplete = () {
        client.catalog = _catalog([
          _entry(
            id: 'azure-devops',
            state: 'connected',
            authorization: const {'kind': 'oauth_user_client'},
          ),
        ]);
      };

      await pumpTab(tester);
      await tester.tap(find.byKey(const Key('connectors_entry_azure-devops')));
      await _pumpFrames(tester);
      await tester.tap(find.byKey(const Key('connectors_reauthorize_azure-devops')));
      await _pumpFrames(tester);

      // No application-ID dialog: the daemon stored the client the user
      // entered once, so reauthorizing asks for nothing.
      expect(find.byType(AlertDialog), findsNothing);
      expect(client.connectCalls.single.entryId, 'azure-devops');
      expect(client.connectCalls.single.clientId, isNull);

      await tester.pump(const Duration(seconds: 2));
      await _pumpFrames(tester);

      expect(client.completeCalls.single.flowId, 'flow-1');
      final l10n = await AppLocalizations.delegate.load(const Locale('en'));
      expect(
  find.descendant(
    of: find.byKey(const Key('connectors_card_azure-devops')),
    matching: find.byTooltip(l10n.connectorsStateConnected),
  ),
  findsOneWidget,
);
    });
  });

  group('revocation', () {
    testWidgets('confirmation states what is removed, and the entry disconnects '
        'while its configuration stays', (tester) async {
      client.catalog = _catalog([
        _entry(
          id: 'azure-devops',
          state: 'connected',
          authorization: const {'kind': 'oauth_user_client'},
        ),
      ]);
      client.serverSnapshot = _serverSnapshot('azure-devops');
      client.onRevoke = (entryId) {
        client.catalog = _catalog([
          _entry(
            id: 'azure-devops',
            state: 'authorization_required',
            authorization: const {'kind': 'oauth_user_client'},
          ),
        ]);
        // The configuration stays; only the credentials are gone.
        client.serverSnapshot = _serverSnapshot('azure-devops');
        return ConnectorRevocationResult(
          entryId: entryId,
          connectionState: ConnectorConnectionState.authorizationRequired,
          removed: const ['access_token', 'refresh_token', 'granted_scopes'],
        );
      };

      await pumpTab(tester);
      await tester.tap(find.byKey(const Key('connectors_entry_azure-devops')));
      await _pumpFrames(tester);

      await tester.tap(find.byKey(const Key('connectors_revoke_azure-devops')));
      await _pumpFrames(tester);

      final l10n = await AppLocalizations.delegate.load(const Locale('en'));
      expect(find.text(l10n.connectorsRevokeBody('Azure-devops')), findsOneWidget);
      expect(find.byKey(const Key('connectors_revoke_confirm')), findsOneWidget);
      // Nothing was removed before the user confirmed.
      expect(client.revokedEntries, isEmpty);

      await tester.tap(find.byKey(const Key('connectors_revoke_confirm')));
      await _pumpFrames(tester);

      expect(client.revokedEntries, ['azure-devops']);
      expect(
  find.descendant(
    of: find.byKey(const Key('connectors_card_azure-devops')),
    matching: find.byTooltip(l10n.connectorsStateAuthorizationRequired),
  ),
  findsOneWidget,
);
      // The entry still exists: its card is on the directory, and its tools are
      // no longer listed because the daemon no longer reports a session.
      expect(find.byKey(const Key('connectors_entry_azure-devops')), findsOneWidget);
      expect(find.byKey(const Key('connectors_tools_azure-devops')), findsNothing);
      // Let the confirmation toast expire before the tree is disposed.
      await tester.pump(const Duration(seconds: 6));
    });

    testWidgets('a sign-in that stays connected is not removed when the user '
        'cancels', (tester) async {
      client.catalog = _catalog([
        _entry(
          id: 'linear',
          state: 'connected',
          authorization: const {'kind': 'oauth_dynamic_registration'},
        ),
      ]);
      client.serverSnapshot = _serverSnapshot('linear');

      await pumpTab(tester);
      await tester.tap(find.byKey(const Key('connectors_entry_linear')));
      await _pumpFrames(tester);
      await tester.tap(find.byKey(const Key('connectors_revoke_linear')));
      await _pumpFrames(tester);

      await tester.tap(find.text('Cancel'));
      await _pumpFrames(tester);

      expect(client.revokedEntries, isEmpty);
    });

    testWidgets('a failed revocation shows one bounded message and reloads '
        'daemon truth', (tester) async {
      client.catalog = _catalog([
        _entry(
          id: 'linear',
          state: 'connected',
          authorization: const {'kind': 'oauth_dynamic_registration'},
        ),
      ]);
      client.serverSnapshot = _serverSnapshot('linear');
      client.failRevoke = true;

      await pumpTab(tester);
      await tester.tap(find.byKey(const Key('connectors_entry_linear')));
      await _pumpFrames(tester);
      await tester.tap(find.byKey(const Key('connectors_revoke_linear')));
      await _pumpFrames(tester);
      await tester.tap(find.byKey(const Key('connectors_revoke_confirm')));
      await _pumpFrames(tester);

      final l10n = await AppLocalizations.delegate.load(const Locale('en'));
      expect(find.text(l10n.connectorsRevokeFailed), findsOneWidget);
      expect(client.revokedEntries, ['linear']);
      // The entry is still connected because the daemon refused the removal.
      expect(
  find.descendant(
    of: find.byKey(const Key('connectors_card_linear')),
    matching: find.byTooltip(l10n.connectorsStateConnected),
  ),
  findsOneWidget,
);
      await tester.pump(const Duration(seconds: 6));
    });
  });

  group('bounded failure copy', () {
    testWidgets('a denied scope is reported in plain language', (tester) async {
      client.catalog = _catalog([
        _entry(
          id: 'linear',
          state: 'not_connected',
          authorization: const {'kind': 'oauth_dynamic_registration'},
        ),
      ]);
      client.onConnect = (entryId) => ConnectorConnectResult(
        entryId: entryId,
        connectionState: ConnectorConnectionState.authorizationRequired,
        authorization: ConnectorAuthorizationKind.dynamicRegistration,
        config: const {'name': 'linear'},
        oauth: const {
          'flow_id': 'flow-1',
          'status': 'authorization_required',
          'authorization_url': 'https://linear.example/authorize',
        },
      );
      client.onStatus = () => McpOAuthFlow.fromJson({
        'flow_id': 'flow-1',
        'status': 'error',
        'error_code': 'scope_denied',
        'error': 'The provider did not grant the requested permissions.',
      });

      await pumpTab(tester);
      await tester.tap(find.byKey(const Key('connectors_connect_linear')));
      await _pumpFrames(tester);
      await tester.pump(const Duration(seconds: 2));
      await _pumpFrames(tester);

      final l10n = await AppLocalizations.delegate.load(const Locale('en'));
      expect(find.text(l10n.connectorsErrorScopeDenied), findsOneWidget);
      // The daemon's own sentence is never rendered verbatim.
      expect(
        find.text('The provider did not grant the requested permissions.'),
        findsNothing,
      );
      expect(find.byKey(const Key('connectors_retry_linear')), findsOneWidget);
    });

    testWidgets('a redirect mismatch is reported with the failure copy', (
      tester,
    ) async {
      client.catalog = _catalog([
        _entry(
          id: 'azure-devops',
          state: 'connected',
          authorization: const {'kind': 'oauth_user_client'},
        ),
      ]);
      client.serverSnapshot = _serverSnapshot('azure-devops');
      client.onConnect = (entryId) => throw _commandError(
        'connector_redirect_mismatch',
        'Could not open the sign-in redirect.',
      );

      await pumpTab(tester);
      await tester.tap(find.byKey(const Key('connectors_entry_azure-devops')));
      await _pumpFrames(tester);
      await tester.tap(find.byKey(const Key('connectors_reauthorize_azure-devops')));
      await _pumpFrames(tester);

      final l10n = await AppLocalizations.delegate.load(const Locale('en'));
      expect(find.text(l10n.connectorsErrorRedirectMismatch), findsWidgets);
      expect(find.text('Could not open the sign-in redirect.'), findsNothing);
    });
  });
  group('a host without a browser handler', () {
    // A distinctive address: the flow's own state token is what must never
    // reach a log, a toast, or a snapshot.
    const authUrl =
        'https://login.example/authorize?client_id=app-1&state=SECRET-STATE';

    ConnectorConnectResult authorizationRequired(String entryId) =>
        ConnectorConnectResult(
          entryId: entryId,
          connectionState: ConnectorConnectionState.authorizationRequired,
          authorization: ConnectorAuthorizationKind.dynamicRegistration,
          config: const {'name': 'linear'},
          oauth: const {
            'flow_id': 'flow-1',
            'status': 'authorization_required',
            'authorization_url': authUrl,
          },
        );

    Future<void> connectLinear(
      WidgetTester tester, {
      required Future<bool> Function(Uri url) launcher,
    }) async {
      client.catalog = _catalog([
        _entry(
          id: 'linear',
          state: 'not_connected',
          authorization: const {'kind': 'oauth_dynamic_registration'},
        ),
      ]);
      client.onConnect = authorizationRequired;
      await pumpTab(tester, launcher: launcher);
      await tester.tap(find.byKey(const Key('connectors_connect_linear')));
      await _pumpFrames(tester);
    }

    testWidgets('shows the address and keeps the flow instead of aborting', (
      tester,
    ) async {
      await connectLinear(tester, launcher: (_) async => false);

      final l10n = await AppLocalizations.delegate.load(const Locale('en'));
      expect(
        find.byKey(const Key('connectors_auth_url_dialog_linear')),
        findsOneWidget,
      );
      expect(find.byKey(const Key('connectors_auth_url_value')), findsOneWidget);
      expect(find.text(authUrl), findsOneWidget);
      // Nothing failed and nothing was cancelled: the daemon flow is still
      // pending for its own timeout.
      expect(find.text(l10n.connectorsConnectFailed), findsNothing);
      expect(errors, isEmpty);
      expect(client.cancelledFlows, isEmpty);
      expect(
        find.byKey(const Key('connectors_authorizing_linear')),
        findsOneWidget,
      );
    });

    testWidgets('a launcher that throws is the same fact as one that answers '
        'false', (tester) async {
      await connectLinear(
        tester,
        launcher: (_) async => throw StateError('no handler'),
      );

      expect(
        find.byKey(const Key('connectors_auth_url_dialog_linear')),
        findsOneWidget,
      );
      expect(client.cancelledFlows, isEmpty);
    });

    testWidgets('copy puts the exact address on the clipboard', (tester) async {
      await connectLinear(tester, launcher: (_) async => false);

      await tester.tap(find.byKey(const Key('connectors_auth_url_copy')));
      await _pumpFrames(tester);

      expect(copiedText, authUrl);
      expect(find.byKey(const ValueKey('copied')), findsOneWidget);
      // Let the copy confirmation expire before the tree is disposed.
      await tester.pump(const Duration(seconds: 8));
    });

    testWidgets('checks the same flow again instead of starting a second '
        'authorization', (tester) async {
      var checks = 0;
      client.onStatus = () {
        checks++;
        return McpOAuthFlow.fromJson({
          'flow_id': 'flow-1',
          'status': checks == 1 ? 'pending' : 'approved',
        });
      };
      client.onComplete = () {
        client.catalog = _catalog([
          _entry(
            id: 'linear',
            state: 'connected',
            authorization: const {'kind': 'oauth_dynamic_registration'},
          ),
        ]);
        client.serverSnapshot = _serverSnapshot('linear');
      };

      await connectLinear(tester, launcher: (_) async => false);

      await tester.tap(find.byKey(const Key('connectors_auth_url_check')));
      await _pumpFrames(tester);

      final l10n = await AppLocalizations.delegate.load(const Locale('en'));
      expect(find.text(l10n.connectorsAuthUrlWaiting), findsOneWidget);
      expect(
        find.byKey(const Key('connectors_auth_url_dialog_linear')),
        findsOneWidget,
        reason: 'a pending flow keeps the address on screen',
      );
      // Checking is not a second authorization.
      expect(client.connectCalls, hasLength(1));

      await tester.tap(find.byKey(const Key('connectors_auth_url_check')));
      await _pumpFrames(tester);

      expect(client.completeCalls.single.flowId, 'flow-1');
      expect(
        find.byKey(const Key('connectors_auth_url_dialog_linear')),
        findsNothing,
      );
      expect(
  find.descendant(
    of: find.byKey(const Key('connectors_card_linear')),
    matching: find.byTooltip(l10n.connectorsStateConnected),
  ),
  findsOneWidget,
);
    });

    testWidgets('returning to the app re-checks the pending flow', (
      tester,
    ) async {
      client.onStatus = () => McpOAuthFlow.fromJson({
        'flow_id': 'flow-1',
        'status': 'approved',
      });
      client.onComplete = () {};

      await connectLinear(tester, launcher: (_) async => false);

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await _pumpFrames(tester);

      expect(client.completeCalls.single.flowId, 'flow-1');
      expect(
        find.byKey(const Key('connectors_auth_url_dialog_linear')),
        findsNothing,
      );
      await tester.pump(const Duration(seconds: 6));
    });

    testWidgets('a failed check leaves the address on screen', (tester) async {
      client.onStatus = () => throw _commandError('command_failed', 'refused');

      await connectLinear(tester, launcher: (_) async => false);
      await tester.tap(find.byKey(const Key('connectors_auth_url_check')));
      await _pumpFrames(tester);

      final l10n = await AppLocalizations.delegate.load(const Locale('en'));
      expect(find.text(l10n.connectorsAuthUrlCheckFailed), findsOneWidget);
      expect(find.text(authUrl), findsOneWidget);
      expect(client.cancelledFlows, isEmpty);
    });

    testWidgets('cancelling the prompt cancels the daemon flow', (tester) async {
      await connectLinear(tester, launcher: (_) async => false);

      await tester.tap(find.byKey(const Key('connectors_auth_url_cancel')));
      await _pumpFrames(tester);

      final l10n = await AppLocalizations.delegate.load(const Locale('en'));
      expect(client.cancelledFlows, ['flow-1']);
      expect(client.completeCalls, isEmpty);
      expect(
        find.byKey(const Key('connectors_auth_url_dialog_linear')),
        findsNothing,
      );
      // No orphaned spinner and no failure sentence: the user ended the flow.
      expect(
        find.byKey(const Key('connectors_authorizing_linear')),
        findsNothing,
      );
      expect(find.text(l10n.connectorsConnectFailed), findsNothing);
      // The address is gone with the prompt.
      expect(find.text(authUrl), findsNothing);
    });

    testWidgets('the address never reaches a log, a toast, or the surface', (
      tester,
    ) async {
      // Prove the capture itself works before trusting a negative result.
      Logger('auth.url.probe').info('log-capture-live');

      await connectLinear(tester, launcher: (_) async => false);
      await tester.tap(find.byKey(const Key('connectors_auth_url_copy')));
      await _pumpFrames(tester);
      await tester.tap(find.byKey(const Key('connectors_auth_url_check')));
      await _pumpFrames(tester);
      await tester.tap(find.byKey(const Key('connectors_auth_url_cancel')));
      await _pumpFrames(tester);
      await tester.pump(const Duration(seconds: 8));

      expect(logLines, contains('log-capture-live'));
      final leaks = [...logLines, ...errors, ...notices]
          .where((line) => line.contains('SECRET-STATE'))
          .toList(growable: false);
      expect(leaks, isEmpty, reason: 'no log, toast, or message carries it');
      expect(find.textContaining('SECRET-STATE'), findsNothing);
    });
  });

  group('a host with a browser handler', () {
    testWidgets('launches the address and shows no prompt', (tester) async {
      final launched = <Uri>[];
      client.catalog = _catalog([
        _entry(
          id: 'linear',
          state: 'not_connected',
          authorization: const {'kind': 'oauth_dynamic_registration'},
        ),
      ]);
      client.onConnect = (entryId) => ConnectorConnectResult(
        entryId: entryId,
        connectionState: ConnectorConnectionState.authorizationRequired,
        authorization: ConnectorAuthorizationKind.dynamicRegistration,
        config: const {'name': 'linear'},
        oauth: const {
          'flow_id': 'flow-1',
          'status': 'authorization_required',
          'authorization_url': 'https://linear.example/authorize',
        },
      );
      client.onStatus = () => McpOAuthFlow.fromJson({
        'flow_id': 'flow-1',
        'status': 'approved',
      });
      client.onComplete = () {};

      await pumpTab(
        tester,
        launcher: (url) async {
          launched.add(url);
          return true;
        },
      );
      await tester.tap(find.byKey(const Key('connectors_connect_linear')));
      await _pumpFrames(tester);

      expect(launched.single.toString(), 'https://linear.example/authorize');
      expect(find.byType(AlertDialog), findsNothing);

      await tester.pump(const Duration(seconds: 2));
      await _pumpFrames(tester);

      expect(client.completeCalls.single.flowId, 'flow-1');
      expect(client.cancelledFlows, isEmpty);
      await tester.pump(const Duration(seconds: 6));
    });

    testWidgets('an address that is not http or https is never launched', (
      tester,
    ) async {
      final launched = <Uri>[];
      client.catalog = _catalog([
        _entry(
          id: 'linear',
          state: 'not_connected',
          authorization: const {'kind': 'oauth_dynamic_registration'},
        ),
      ]);
      client.onConnect = (entryId) => ConnectorConnectResult(
        entryId: entryId,
        connectionState: ConnectorConnectionState.authorizationRequired,
        authorization: ConnectorAuthorizationKind.dynamicRegistration,
        config: const {'name': 'linear'},
        oauth: const {
          'flow_id': 'flow-1',
          'status': 'authorization_required',
          'authorization_url': 'file:///etc/passwd',
        },
      );
      client.onStatus = () => McpOAuthFlow.fromJson({
        'flow_id': 'flow-1',
        'status': 'pending',
      });

      await pumpTab(
        tester,
        launcher: (url) async {
          launched.add(url);
          return true;
        },
      );
      await tester.tap(find.byKey(const Key('connectors_connect_linear')));
      await _pumpFrames(tester);

      // The platform handler is only ever handed a web address; anything else
      // stays on screen for the user to read and copy.
      expect(launched, isEmpty);
      expect(
        find.byKey(const Key('connectors_auth_url_dialog_linear')),
        findsOneWidget,
      );

      await tester.tap(find.byKey(const Key('connectors_auth_url_cancel')));
      await _pumpFrames(tester);
    });
  });
}

Future<void> _pumpFrames(WidgetTester tester) async {
  for (var i = 0; i < 24; i++) {
    await tester.pump(const Duration(milliseconds: 20));
  }
}

DeviceCommandException _commandError(String code, String message) =>
    DeviceCommandException(message, code: code);

Map<String, dynamic> _entry({
  required String id,
  required String state,
  required Map<String, dynamic> authorization,
  List<String> scopes = const <String>[],
  List<String> grantedScopes = const <String>[],
}) => {
  'id': id,
  'name': id[0].toUpperCase() + id.substring(1),
  'description': 'Connector $id.',
  'category': 'developer_tools',
  'transport': {'kind': 'streamable_http', 'url': 'https://$id.test/mcp'},
  'authorization': authorization,
  'connection_state': state,
  'connector_name': id,
  if (scopes.isNotEmpty) 'scopes': scopes,
  if (grantedScopes.isNotEmpty) 'granted_scopes': grantedScopes,
  'tool_selection': const <String, dynamic>{},
  'tool_selection_source': 'all',
  'source': 'https://$id.test/docs',
};

ConnectorCatalogSnapshot _catalog(List<Map<String, dynamic>> entries) =>
    ConnectorCatalogSnapshot.fromJson({
      'entries': entries,
      'catalog_size': entries.length,
      'skipped_entries': 0,
    });

McpRuntimeSnapshot _serverSnapshot(String serverName) {
  Map<String, dynamic> server(String name) => {
    'name': name,
    'source': 'global',
    'config': {
      'name': name,
      'url': 'https://$name.test/mcp',
      'transport': 'streamableHttp',
      'authType': 'oauth',
    },
  };
  final servers = [server(serverName)];
  return McpRuntimeSnapshot.fromJson({
    'global': {'scope': 'global', 'document': {'mcpServers': {}}, 'servers': servers},
    'workspace': const {
      'scope': 'workspace',
      'document': {'mcpServers': {}},
      'servers': [],
    },
    'effective': {
      'scope': 'effective',
      'document': {'mcpServers': {}},
      'servers': servers,
    },
  });
}

class _StubMcpClient extends McpRuntimeClient {
  _StubMcpClient(DeviceConnectionCoordinator coordinator)
    : super(connectionCoordinator: coordinator);

  ConnectorCatalogSnapshot catalog = ConnectorCatalogSnapshot.empty;
  McpRuntimeSnapshot serverSnapshot = McpRuntimeSnapshot.fromJson({
    'global': const {'scope': 'global', 'document': {}, 'servers': []},
    'workspace': const {'scope': 'workspace', 'document': {}, 'servers': []},
    'effective': const {'scope': 'effective', 'document': {}, 'servers': []},
  });

  bool failRevoke = false;
  final List<({String entryId, String? clientId})> connectCalls = [];
  final List<({String flowId, ConnectorToolSelection? toolSelection})>
  completeCalls = [];
  final List<String> revokedEntries = [];
  final List<String> cancelledFlows = [];

  ConnectorConnectResult Function(String entryId)? onConnect;
  McpOAuthFlow Function()? onStatus;
  void Function()? onComplete;
  ConnectorRevocationResult Function(String entryId)? onRevoke;

  @override
  Future<ConnectorCatalogSnapshot> listConnectorCatalog({
    DeviceConfig? device,
    String? workspaceId,
  }) async => catalog;

  @override
  Future<McpRuntimeSnapshot> listServers({
    DeviceConfig? device,
    String? workspaceId,
  }) async => serverSnapshot;

  @override
  Future<McpServerInspection> inspectServer({
    DeviceConfig? device,
    required String serverName,
    McpConfigScope scope = McpConfigScope.effective,
    String? workspaceId,
    McpServerConfig? draft,
    Map<String, dynamic> secrets = const {},
  }) async => McpServerInspection(
    name: serverName,
    success: true,
    tools: const [
      McpRuntimeTool(
        name: 'wit_query',
        description: 'Query work items.',
        inputSchema: {},
      ),
    ],
    scope: scope,
  );

  @override
  Future<ConnectorConnectResult> connectConnector({
    DeviceConfig? device,
    required String entryId,
    McpConfigScope scope = McpConfigScope.global,
    String? workspaceId,
    String? clientId,
    String? clientSecret,
  }) async {
    connectCalls.add((entryId: entryId, clientId: clientId));
    final handler = onConnect;
    if (handler == null) throw StateError('unexpected connect');
    return handler(entryId);
  }

  @override
  Future<McpOAuthFlow> oauthStatus({
    DeviceConfig? device,
    required String flowId,
  }) async {
    final handler = onStatus;
    if (handler == null) throw StateError('unexpected status poll');
    return handler();
  }

  @override
  Future<McpOAuthFlow> cancelOAuth({
    DeviceConfig? device,
    required String flowId,
  }) async {
    cancelledFlows.add(flowId);
    return McpOAuthFlow.fromJson({
      'flow_id': flowId,
      'status': 'cancelled',
    });
  }

  @override
  Future<McpRuntimeSnapshot> completeOAuth({
    DeviceConfig? device,
    required String flowId,
    required McpServerConfig config,
    required McpConfigScope scope,
    String? workspaceId,
    ConnectorToolSelection? toolSelection,
  }) async {
    completeCalls.add((flowId: flowId, toolSelection: toolSelection));
    onComplete?.call();
    return serverSnapshot;
  }

  @override
  Future<ConnectorRevocationResult> revokeConnectorAuthorization({
    DeviceConfig? device,
    required String entryId,
    McpConfigScope scope = McpConfigScope.global,
    String? workspaceId,
  }) async {
    revokedEntries.add(entryId);
    if (failRevoke) {
      throw _commandError('command_failed', 'refused');
    }
    final handler = onRevoke;
    if (handler == null) throw StateError('unexpected revoke');
    return handler(entryId);
  }
}
