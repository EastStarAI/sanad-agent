import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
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

import '../../mocks/mock_socket_service.dart';

/// Task 546g — granted scopes, reauthorization, and revocation on the
/// connector directory.
void main() {
  late FakeSanadSocketService cloudSocket;
  late FakeSanadSocketService localSocket;
  late DeviceConnectionCoordinator coordinator;
  late _StubMcpClient client;
  late DeviceConfig device;

  setUp(() async {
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
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/url_launcher'),
          null,
        );
    coordinator.dispose();
    cloudSocket.dispose();
    localSocket.dispose();
  });

  Future<void> pumpTab(WidgetTester tester, {Size size = const Size(1100, 1600)}) async {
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
            home: Scaffold(body: ConnectorsTabScreen(device: device)),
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
      final l10n = await AppLocalizations.delegate.load(const Locale('en'));

      expect(
        tester
            .widget<Text>(find.descendant(
              of: find.byKey(const Key('connectors_state_azure-devops')),
              matching: find.byType(Text),
            ))
            .data,
        l10n.connectorsStateConnected,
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
      await tester.tap(find.byKey(const Key('connectors_toggle_tools_azure-devops')));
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
        tester
            .widget<Text>(find.descendant(
              of: find.byKey(const Key('connectors_state_azure-devops')),
              matching: find.byType(Text),
            ))
            .data,
        l10n.connectorsStateConnected,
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
      await tester.tap(find.byKey(const Key('connectors_toggle_tools_azure-devops')));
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
        tester
            .widget<Text>(find.descendant(
              of: find.byKey(const Key('connectors_state_azure-devops')),
              matching: find.byType(Text),
            ))
            .data,
        l10n.connectorsStateAuthorizationRequired,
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
      await tester.tap(find.byKey(const Key('connectors_toggle_tools_linear')));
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
      await tester.tap(find.byKey(const Key('connectors_toggle_tools_linear')));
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
        tester
            .widget<Text>(find.descendant(
              of: find.byKey(const Key('connectors_state_linear')),
              matching: find.byType(Text),
            ))
            .data,
        l10n.connectorsStateConnected,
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
      await tester.tap(find.byKey(const Key('connectors_toggle_tools_azure-devops')));
      await _pumpFrames(tester);
      await tester.tap(find.byKey(const Key('connectors_reauthorize_azure-devops')));
      await _pumpFrames(tester);

      final l10n = await AppLocalizations.delegate.load(const Locale('en'));
      expect(find.text(l10n.connectorsErrorRedirectMismatch), findsOneWidget);
      expect(find.text('Could not open the sign-in redirect.'), findsNothing);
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
