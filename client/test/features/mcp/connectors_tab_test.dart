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

/// Task 546e — connector directory, connect flow, tool panel, custom servers.
void main() {
  late FakeSanadSocketService cloudSocket;
  late FakeSanadSocketService localSocket;
  late DeviceConnectionCoordinator coordinator;
  late _StubMcpClient client;
  late DeviceConfig device;
  late List<String> launchedUrls;

  setUp(() async {
    await getIt.reset();
    getIt.registerSingleton<WorkspaceToolRuntimeContext>(
      WorkspaceToolRuntimeContext(),
    );
    launchedUrls = <String>[];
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
          (call) async {
            if (call.method == 'launch') {
              launchedUrls.add((call.arguments as Map)['url'].toString());
              return true;
            }
            return false;
          },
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

  Future<void> pumpTab(
    WidgetTester tester, {
    Size size = const Size(1100, 1500),
    DeviceConfig? target,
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
              body: ConnectorsTabScreen(device: target ?? device),
            ),
          ),
        ),
      ),
    );
    await _pumpFrames(tester);
  }

  group('directory', () {
    testWidgets('groups entries by outcome, keeps connection state, and searches', (
      tester,
    ) async {
      client.catalog = _catalog(
        entries: [
          _entry(id: 'gmail', category: 'mail_calendar', state: 'not_connected'),
          _entry(id: 'deepwiki', category: 'documentation'),
          _entry(id: 'slack', category: 'chat', state: 'not_connected'),
          _entry(id: 'linear', category: 'project_management'),
          _entry(id: 'github', category: 'developer_tools', state: 'disabled'),
          _entry(id: 'postgres', category: 'data', state: 'not_connected'),
        ],
      );

      await pumpTab(tester);
      final l10n = await AppLocalizations.delegate.load(const Locale('en'));

      // Every outcome group the plan names renders, in its fixed order, and no
      // group is invented for a category the daemon does not send.
      for (final key in [
        'connectors_group_mail_calendar',
        'connectors_group_files_and_docs',
        'connectors_group_chat',
        'connectors_group_work_tracking',
        'connectors_group_code',
        'connectors_group_data',
      ]) {
        expect(find.byKey(Key(key)), findsOneWidget, reason: key);
      }
      final groupTops = [
        tester.getTopLeft(find.byKey(const Key('connectors_group_mail_calendar'))).dy,
        tester.getTopLeft(find.byKey(const Key('connectors_group_files_and_docs'))).dy,
        tester.getTopLeft(find.byKey(const Key('connectors_group_chat'))).dy,
        tester.getTopLeft(find.byKey(const Key('connectors_group_work_tracking'))).dy,
        tester.getTopLeft(find.byKey(const Key('connectors_group_code'))).dy,
        tester.getTopLeft(find.byKey(const Key('connectors_group_data'))).dy,
      ];
      for (var index = 1; index < groupTops.length; index++) {
        expect(
          groupTops[index],
          greaterThan(groupTops[index - 1]),
          reason: 'each outcome group renders below the previous one',
        );
      }

      // Connection state is on the card, not implied by an action.
      expect(
        tester
            .widget<Text>(find.descendant(
              of: find.byKey(const Key('connectors_state_linear')),
              matching: find.byType(Text),
            ))
            .data,
        l10n.connectorsStateConnected,
      );
      expect(
        tester
            .widget<Text>(find.descendant(
              of: find.byKey(const Key('connectors_state_github')),
              matching: find.byType(Text),
            ))
            .data,
        l10n.connectorsStateDisabled,
      );

      await tester.enterText(find.byKey(const Key('connectors_search')), 'wiki');
      await _pumpFrames(tester);

      expect(find.byKey(const Key('connectors_entry_deepwiki')), findsOneWidget);
      expect(find.byKey(const Key('connectors_entry_linear')), findsNothing);
      expect(find.byKey(const Key('connectors_group_work_tracking')), findsNothing);

      await tester.enterText(find.byKey(const Key('connectors_search')), 'nothing-here');
      await _pumpFrames(tester);
      expect(
        find.text(l10n.connectorsSearchEmpty('nothing-here')),
        findsOneWidget,
      );
    });

    testWidgets('a failed catalog read is bounded and retryable', (tester) async {
      client.failCatalog = true;
      await pumpTab(tester);

      final l10n = await AppLocalizations.delegate.load(const Locale('en'));
      expect(find.text(l10n.connectorsDirectoryFailed), findsOneWidget);
      expect(find.byKey(const Key('connectors_directory_retry')), findsOneWidget);

      client.failCatalog = false;
      await tester.tap(find.byKey(const Key('connectors_directory_retry')));
      await _pumpFrames(tester);

      expect(find.text(l10n.connectorsDirectoryFailed), findsNothing);
      expect(find.byKey(const Key('connectors_entry_linear')), findsOneWidget);
    });

    testWidgets('the narrowest supported window renders the card without overflow', (
      tester,
    ) async {
      // `WindowManagerService.minimumWindowSize` is 450 logical pixels, so this
      // is the narrowest window the product can present.
      await pumpTab(tester, size: const Size(450, 900));
      await tester.tap(find.byKey(const Key('connectors_toggle_tools_linear')));
      await _pumpFrames(tester);

      // A narrow window renders the same card and tool rows instead of
      // overflowing: compact is a layout, not a different directory.
      expect(find.byKey(const Key('connectors_entry_linear')), findsOneWidget);
      expect(
        find.byKey(const Key('connectors_tool_toggle_linearcreate_issue')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('an offline device reads nothing and explains why', (tester) async {
      await pumpTab(
        tester,
        target: DeviceConfig(
          id: 'agent-1',
          name: 'Test device',
          hardwareId: 'device-1',
          isOnline: false,
        ),
      );

      final l10n = await AppLocalizations.delegate.load(const Locale('en'));
      expect(find.text(l10n.connectorsOffline), findsOneWidget);
      expect(client.catalogCalls, 0);
      expect(client.listServersCalls, 0);
    });
  });

  group('connect flow', () {
    testWidgets('a no-auth entry connects through the daemon and shows connected', (
      tester,
    ) async {
      client.onConnect = (entryId) {
        client.catalog = _catalog(
          entries: [_entry(id: 'deepwiki', category: 'documentation')],
        );
        client.serverSnapshot = _serverSnapshot(serverName: 'deepwiki');
        return ConnectorConnectResult(
          entryId: entryId,
          connectionState: ConnectorConnectionState.connected,
          authorization: ConnectorAuthorizationKind.none,
          config: {
            'name': 'deepwiki',
            'url': 'https://mcp.deepwiki.com/mcp',
            'transport': 'streamableHttp',
            'authType': 'none',
          },
          snapshot: client.serverSnapshot.toJson(),
        );
      };

      await pumpTab(tester);
      final l10n = await AppLocalizations.delegate.load(const Locale('en'));

      await tester.tap(find.byKey(const Key('connectors_connect_deepwiki')));
      await _pumpFrames(tester);

      expect(client.connectCalls, [
        (entryId: 'deepwiki', clientId: null, clientSecret: null),
      ]);
      expect(
        tester
            .widget<Text>(find.descendant(
              of: find.byKey(const Key('connectors_state_deepwiki')),
              matching: find.byType(Text),
            ))
            .data,
        l10n.connectorsStateConnected,
      );
      // The tools panel follows the connect without a manual reload.
      expect(find.byKey(const Key('connectors_tools_deepwiki')), findsOneWidget);
    });

    testWidgets('an OAuth entry opens the URL, polls, and completes in the client', (
      tester,
    ) async {
      client.catalog = _catalog(
        entries: [
          _entry(
            id: 'linear',
            category: 'project_management',
            state: 'authorization_required',
          ),
        ],
      );
      client.onConnect = (entryId) {
        client.catalog = _catalog(
          entries: [
            _entry(
              id: 'linear',
              category: 'project_management',
              state: 'authorization_required',
            ),
          ],
        );
        return ConnectorConnectResult(
          entryId: entryId,
          connectionState: ConnectorConnectionState.authorizationRequired,
          authorization: ConnectorAuthorizationKind.dynamicRegistration,
          config: {
            'name': 'linear',
            'url': 'https://mcp.linear.app/mcp',
            'transport': 'streamableHttp',
            'authType': 'oauth',
          },
          oauth: {
            'flow_id': 'flow-1',
            'status': 'authorization_required',
            'authorization_url': 'https://linear.app/oauth/authorize?client_id=abc',
            'expires_at': '2026-12-14T00:00:00Z',
          },
        );
      };
      client.onStatus = () => McpOAuthFlow.fromJson({
        'flow_id': 'flow-1',
        'status': 'approved',
      });
      client.onComplete = () {
        client.catalog = _catalog(
          entries: [_entry(id: 'linear', category: 'project_management')],
        );
        client.serverSnapshot = _serverSnapshot(serverName: 'linear');
      };

      await pumpTab(tester);
      await tester.tap(find.byKey(const Key('connectors_connect_linear')));
      await _pumpFrames(tester);

      // The browser was opened with the daemon-provided URL and the card says
      // what is happening instead of freezing on a spinner.
      expect(launchedUrls, ['https://linear.app/oauth/authorize?client_id=abc']);
      expect(
        find.byKey(const Key('connectors_authorizing_linear')),
        findsOneWidget,
      );

      await tester.pump(const Duration(seconds: 2));
      await _pumpFrames(tester);

      expect(client.statusFlowIds, ['flow-1']);
      expect(client.completeCalls.single.flowId, 'flow-1');
      expect(client.completeCalls.single.configName, 'linear');
      // The daemon resolved no narrowing for this entry, so the completion
      // sends none and leaves the stored selection as the daemon has it.
      expect(client.completeCalls.single.toolSelection, isNull);
      final l10n = await AppLocalizations.delegate.load(const Locale('en'));
      expect(
        tester
            .widget<Text>(find.descendant(
              of: find.byKey(const Key('connectors_state_linear')),
              matching: find.byType(Text),
            ))
            .data,
        l10n.connectorsStateConnected,
      );
      expect(find.byKey(const Key('connectors_authorizing_linear')), findsNothing);
    });

    testWidgets('a completed OAuth entry keeps the selection the daemon resolved', (
      tester,
    ) async {
      client.catalog = _catalog(
        entries: [
          _entry(
            id: 'linear',
            category: 'project_management',
            state: 'not_connected',
            authorization: const {'kind': 'oauth_dynamic_registration'},
          ),
        ],
      );
      client.onConnect = (entryId) => ConnectorConnectResult.fromJson({
        'entry_id': entryId,
        'connection_state': 'authorization_required',
        'authorization': 'oauth_dynamic_registration',
        'tool_selection': const {
          'include': ['read_*'],
        },
        'config': {
          'name': 'linear',
          'url': 'https://mcp.linear.app/mcp',
          'transport': 'streamableHttp',
          'authType': 'oauth',
        },
        'oauth': {
          'flow_id': 'flow-1',
          'status': 'authorization_required',
          'authorization_url': 'https://linear.app/oauth/authorize?client_id=abc',
        },
      });
      client.onStatus = () => McpOAuthFlow.fromJson({
        'flow_id': 'flow-1',
        'status': 'approved',
      });
      client.onComplete = () {
        client.catalog = _catalog(
          entries: [_entry(id: 'linear', category: 'project_management')],
        );
        client.serverSnapshot = _serverSnapshot(serverName: 'linear');
      };

      await pumpTab(tester);
      await tester.tap(find.byKey(const Key('connectors_connect_linear')));
      await _pumpFrames(tester);
      await tester.pump(const Duration(seconds: 2));
      await _pumpFrames(tester);

      // The completion writes the stored configuration, so the selection the
      // daemon resolved travels with it instead of widening to every tool.
      expect(client.completeCalls.single.toolSelection?.toJson(), {
        'include': ['read_*'],
      });
    });

    testWidgets('a refused authorization start keeps the entry and retries without duplicating', (
      tester,
    ) async {
      var attempts = 0;
      client.catalog = _catalog(
        entries: [
          _entry(
            id: 'linear',
            category: 'project_management',
            state: 'not_connected',
          ),
        ],
      );
      client.onConnect = (entryId) {
        attempts++;
        if (attempts == 1) {
          throw _commandError(
            'connector_authorization_unavailable',
            'Could not start authorization.',
          );
        }
        client.catalog = _catalog(
          entries: [_entry(id: 'linear', category: 'project_management')],
        );
        return ConnectorConnectResult(
          entryId: entryId,
          connectionState: ConnectorConnectionState.connected,
          authorization: ConnectorAuthorizationKind.dynamicRegistration,
          config: {'name': 'linear'},
        );
      };

      await pumpTab(tester);
      final l10n = await AppLocalizations.delegate.load(const Locale('en'));

      await tester.tap(find.byKey(const Key('connectors_connect_linear')));
      await _pumpFrames(tester);

      expect(
        find.text(l10n.connectorsErrorAuthorizationUnavailable),
        findsOneWidget,
      );
      expect(find.byKey(const Key('connectors_retry_linear')), findsOneWidget);

      await tester.tap(find.byKey(const Key('connectors_retry_linear')));
      await _pumpFrames(tester);

      // The retry reuses the same entry id, so the daemon updates the one
      // configuration instead of creating a second server.
      expect(client.connectCalls.map((call) => call.entryId), [
        'linear',
        'linear',
      ]);
      expect(find.text(l10n.connectorsErrorAuthorizationUnavailable), findsNothing);
    });

    testWidgets('a user-supplied client asks for the application ID and sends it', (
      tester,
    ) async {
      client.catalog = _catalog(
        entries: [
          _entry(
            id: 'azure-devops',
            category: 'developer_tools',
            state: 'not_connected',
            authorization: {
              'kind': 'oauth_user_client',
              'setup_note': 'Create an app registration and paste its ID.',
            },
          ),
        ],
      );
      await pumpTab(tester);

      await tester.tap(find.byKey(const Key('connectors_connect_azure-devops')));
      await _pumpFrames(tester);

      // The dialog collects a public application ID only; no secret field
      // exists on this surface.
      final dialogField = find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(TextField),
      );
      expect(dialogField, findsOneWidget);
      final secretFields = tester
          .widgetList<TextField>(dialogField)
          .where((field) => field.obscureText);
      expect(secretFields, isEmpty);

      await tester.enterText(dialogField, 'app-123');
      await tester.tap(find.byKey(const Key('connectors_client_id_confirm')));
      await _pumpFrames(tester);

      expect(client.connectCalls.single.clientId, 'app-123');
      expect(client.connectCalls.single.clientSecret, isNull);
    });

    testWidgets(
      'an entry that requires a secret asks for it masked after the ID',
      (tester) async {
        const secret = 'gocspx-CLIENT-SECRET-CANARY-1234';
        client.catalog = _catalog(
          entries: [
            _entry(
              id: 'googledrive',
              category: 'documentation',
              state: 'not_connected',
              authorization: {
                'kind': 'oauth_user_client',
                'setup_note': 'Create an app and register the redirect.',
                'requires_client_secret': true,
                'redirect': {
                  'host': '127.0.0.1',
                  'port': 27419,
                  'uri': 'http://127.0.0.1:27419/callback',
                },
              },
            ),
          ],
        );
        client.onConnect = (entryId) => ConnectorConnectResult(
          entryId: entryId,
          connectionState: ConnectorConnectionState.connected,
          authorization: ConnectorAuthorizationKind.userSuppliedClient,
          config: const <String, dynamic>{},
        );
        await pumpTab(tester);

        await tester.tap(
          find.byKey(const Key('connectors_connect_googledrive')),
        );
        await _pumpFrames(tester);

        // The ID is asked for first, and that dialog still has no secret field.
        await tester.enterText(
          find.byKey(const Key('connectors_client_id_field')),
          'app-123',
        );
        await tester.tap(find.byKey(const Key('connectors_client_id_confirm')));
        await _pumpFrames(tester);

        final secretField = find.byKey(
          const Key('connectors_client_secret_field'),
        );
        expect(secretField, findsOneWidget);
        expect(
          tester.widget<TextField>(secretField).obscureText,
          isTrue,
          reason: 'the value is never rendered back in clear text',
        );
        expect(client.connectCalls, isEmpty);

        await tester.enterText(secretField, secret);
        await tester.tap(
          find.byKey(const Key('connectors_client_secret_confirm')),
        );
        await _pumpFrames(tester);

        expect(client.connectCalls.single.entryId, 'googledrive');
        expect(client.connectCalls.single.clientId, 'app-123');
        expect(client.connectCalls.single.clientSecret, secret);
      },
    );

    testWidgets(
      'a reconnect after revocation asks for the secret again',
      (tester) async {
        // Revocation deletes the client secret and keeps the client ID, so the
        // entry still reads as installed while the requirement is unsatisfied.
        // Asking again is the only way back; without it the daemon refuses the
        // connect and this surface has no field left to offer.
        const secret = 'gocspx-REVOKED-SECRET-5678';
        client.catalog = _catalog(
          entries: [
            _entry(
              id: 'googledrive',
              category: 'documentation',
              state: 'authorization_required',
              authorization: {
                'kind': 'oauth_user_client',
                'requires_client_secret': true,
              },
            ),
          ],
        );
        client.onConnect = (entryId) => ConnectorConnectResult(
          entryId: entryId,
          connectionState: ConnectorConnectionState.connected,
          authorization: ConnectorAuthorizationKind.userSuppliedClient,
          config: const <String, dynamic>{},
        );
        await pumpTab(tester);

        await tester.tap(
          find.byKey(const Key('connectors_connect_googledrive')),
        );
        await _pumpFrames(tester);

        // No application-ID dialog: the daemon kept that identity.
        expect(
          find.byKey(const Key('connectors_client_id_field')),
          findsNothing,
        );
        final secretField = find.byKey(
          const Key('connectors_client_secret_field'),
        );
        expect(secretField, findsOneWidget);
        expect(client.connectCalls, isEmpty);

        await tester.enterText(secretField, secret);
        await tester.tap(
          find.byKey(const Key('connectors_client_secret_confirm')),
        );
        await _pumpFrames(tester);

        expect(client.connectCalls.single.entryId, 'googledrive');
        expect(client.connectCalls.single.clientId, isNull);
        expect(client.connectCalls.single.clientSecret, secret);
      },
    );

    testWidgets('a stored secret is never asked for again on reconnect', (
      tester,
    ) async {
      client.catalog = _catalog(
        entries: [
          Map<String, dynamic>.from(
            _entry(
              id: 'googledrive',
              category: 'documentation',
              state: 'authorization_required',
              authorization: {
                'kind': 'oauth_user_client',
                'requires_client_secret': true,
              },
            ),
          )..['client_secret_configured'] = true,
        ],
      );
      client.onConnect = (entryId) => ConnectorConnectResult(
        entryId: entryId,
        connectionState: ConnectorConnectionState.connected,
        authorization: ConnectorAuthorizationKind.userSuppliedClient,
        config: const <String, dynamic>{},
      );
      await pumpTab(tester);

      await tester.tap(find.byKey(const Key('connectors_connect_googledrive')));
      await _pumpFrames(tester);

      expect(find.byType(AlertDialog), findsNothing);
      expect(client.connectCalls.single.clientSecret, isNull);
    });

    testWidgets('cancelling the secret prompt sends no command', (tester) async {
      client.catalog = _catalog(
        entries: [
          _entry(
            id: 'googledrive',
            category: 'documentation',
            state: 'not_connected',
            authorization: {
              'kind': 'oauth_user_client',
              'setup_note': 'Create an app and register the redirect.',
              'requires_client_secret': true,
            },
          ),
        ],
      );
      client.onConnect = (entryId) => ConnectorConnectResult(
        entryId: entryId,
        connectionState: ConnectorConnectionState.connected,
        authorization: ConnectorAuthorizationKind.userSuppliedClient,
        config: const <String, dynamic>{},
      );
      await pumpTab(tester);

      await tester.tap(find.byKey(const Key('connectors_connect_googledrive')));
      await _pumpFrames(tester);
      await tester.enterText(
        find.byKey(const Key('connectors_client_id_field')),
        'app-123',
      );
      await tester.tap(find.byKey(const Key('connectors_client_id_confirm')));
      await _pumpFrames(tester);

      await tester.tap(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text('Cancel'),
        ),
      );
      await _pumpFrames(tester);

      // The connect command was never sent, so no partial connector state and
      // no half-collected identity exist anywhere.
      expect(client.connectCalls, isEmpty);
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.byKey(const Key('connectors_connect_googledrive')), findsOneWidget);
    });
  });

  group('tool panel', () {
    testWidgets('lists real tools with plain names, access hints, and writes a switch', (
      tester,
    ) async {
      client.serverSnapshot = _serverSnapshot(serverName: 'linear');
      await pumpTab(tester);

      await tester.tap(find.byKey(const Key('connectors_toggle_tools_linear')));
      await _pumpFrames(tester);

      expect(find.text('Read wiki structure'), findsOneWidget);
      expect(find.text('read_wiki_structure'), findsOneWidget);
      expect(find.text('Create issue'), findsOneWidget);

      final l10n = await AppLocalizations.delegate.load(const Locale('en'));
      expect(find.text(l10n.connectorsToolRead), findsOneWidget);
      expect(find.text(l10n.connectorsToolWrite), findsOneWidget);

      await tester.tap(
        find.byKey(const Key('connectors_tool_toggle_linearcreate_issue')),
      );
      await _pumpFrames(tester);

      final saved = client.savedConfigs.single;
      expect(saved['name'], 'linear');
      expect(saved['disabledTools'], ['create_issue']);
      // Disabling keeps the stored selection so later server tools stay visible.
      expect(client.savedSelections.single, isNull);

      final switchWidget = tester.widget<Switch>(
        find.byKey(const Key('connectors_tool_toggle_linearcreate_issue')),
      );
      expect(switchWidget.value, isFalse);
    });

    testWidgets('enabling a tool the selection excluded pins an explicit include list', (
      tester,
    ) async {
      client.catalog = _catalog(
        entries: [
          _entry(
            id: 'linear',
            category: 'project_management',
            toolSelection: const {'include': ['read_*']},
          ),
        ],
      );
      client.serverSnapshot = _serverSnapshot(serverName: 'linear');
      await pumpTab(tester);

      await tester.tap(find.byKey(const Key('connectors_toggle_tools_linear')));
      await _pumpFrames(tester);

      final createSwitch = find.byKey(
        const Key('connectors_tool_toggle_linearcreate_issue'),
      );
      expect(tester.widget<Switch>(createSwitch).value, isFalse);

      await tester.tap(createSwitch);
      await _pumpFrames(tester);

      expect(client.savedSelections.single?.toJson(), {
        'include': ['create_issue', 'read_wiki_structure'],
      });
    });

    testWidgets('an unreachable server shows a bounded error and keeps the previous tools', (
      tester,
    ) async {
      client.serverSnapshot = _serverSnapshot(serverName: 'linear');
      await pumpTab(tester);

      await tester.tap(find.byKey(const Key('connectors_toggle_tools_linear')));
      await _pumpFrames(tester);
      expect(find.text('Create issue'), findsOneWidget);

      client.failInspection = true;
      await tester.tap(find.byKey(const Key('connectors_toggle_tools_linear')));
      await _pumpFrames(tester);
      await tester.tap(find.byKey(const Key('connectors_toggle_tools_linear')));
      await _pumpFrames(tester);

      expect(find.byKey(const Key('connectors_tools_retry_linear')), findsOneWidget);

      final l10n = await AppLocalizations.delegate.load(const Locale('en'));
      expect(find.text(l10n.connectorsToolsFailed), findsOneWidget);
      // The previous selection is unchanged: the same tools stay on screen and
      // the switches refuse to write against an unverifiable server.
      expect(find.text('Create issue'), findsOneWidget);
      expect(
        tester
            .widget<Switch>(
              find.byKey(const Key('connectors_tool_toggle_linearcreate_issue')),
            )
            .onChanged,
        isNull,
      );
      expect(client.savedConfigs, isEmpty);
    });
  });

  group('custom servers', () {
    testWidgets('the manual flows live in the secondary section and catalog entries stay out of it', (
      tester,
    ) async {
      client.serverSnapshot = _serverSnapshot(
        serverName: 'linear',
        extraServerName: 'my-own-server',
      );
      await pumpTab(tester);

      // The directory is the first surface, so a catalog connector has exactly
      // one card and one set of switches.
      expect(find.byKey(const Key('connectors_tab_directory')), findsOneWidget);
      expect(find.byKey(const Key('add-mcp-server')), findsNothing);

      await tester.tap(find.byKey(const Key('connectors_section_custom')));
      await _pumpFrames(tester);

      expect(find.byKey(const Key('add-mcp-server')), findsOneWidget);
      expect(find.text('my-own-server'), findsOneWidget);
      expect(find.text('linear'), findsNothing);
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
  required String category,
  String state = 'connected',
  Map<String, dynamic>? authorization,
  Map<String, dynamic>? toolSelection,
}) => {
  'id': id,
  'name': id[0].toUpperCase() + id.substring(1),
  'description': 'Connector $id.',
  'category': category,
  'transport': {'kind': 'streamable_http', 'url': 'https://$id.test/mcp'},
  'authorization': authorization ?? const {'kind': 'none'},
  'connection_state': state,
  'connector_name': id,
  'tool_selection': toolSelection ?? const <String, dynamic>{},
  'tool_selection_source': 'all',
  'source': 'https://$id.test/docs',
};

ConnectorCatalogSnapshot _catalog({
  required List<Map<String, dynamic>> entries,
}) => ConnectorCatalogSnapshot.fromJson({
  'entries': entries,
  'catalog_size': entries.length,
  'skipped_entries': 0,
});

McpRuntimeSnapshot _serverSnapshot({
  required String serverName,
  String? extraServerName,
  List<String> disabledTools = const <String>[],
}) {
  Map<String, dynamic> server(String name) => {
    'name': name,
    'source': 'global',
    'config': {
      'name': name,
      'url': 'https://$name.test/mcp',
      'transport': 'streamableHttp',
      'authType': 'none',
      if (disabledTools.isNotEmpty) 'disabledTools': disabledTools,
    },
  };
  final servers = [
    server(serverName),
    if (extraServerName != null) server(extraServerName),
  ];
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

const List<McpRuntimeTool> _tools = [
  McpRuntimeTool(
    name: 'read_wiki_structure',
    description: 'List the sections of a repository wiki.',
    inputSchema: {},
  ),
  McpRuntimeTool(
    name: 'create_issue',
    description: 'Create an issue in a project.',
    inputSchema: {},
  ),
];

class _StubMcpClient extends McpRuntimeClient {
  _StubMcpClient(DeviceConnectionCoordinator coordinator)
    : super(connectionCoordinator: coordinator);

  ConnectorCatalogSnapshot catalog = ConnectorCatalogSnapshot.fromJson({
    'entries': <Map<String, dynamic>>[
      {
        'id': 'linear',
        'name': 'Linear',
        'description': 'Search, read, and update issues.',
        'category': 'project_management',
        'transport': const {'kind': 'streamable_http', 'url': 'https://linear.test/mcp'},
        'authorization': const {'kind': 'oauth_dynamic_registration'},
        'connection_state': 'connected',
        'tool_selection': const <String, dynamic>{},
      },
      {
        'id': 'deepwiki',
        'name': 'DeepWiki',
        'description': 'Read public repository documentation.',
        'category': 'documentation',
        'transport': const {'kind': 'streamable_http', 'url': 'https://deepwiki.test/mcp'},
        'authorization': const {'kind': 'none'},
        'connection_state': 'not_connected',
        'tool_selection': const <String, dynamic>{},
      },
    ],
  });

  McpRuntimeSnapshot serverSnapshot = McpRuntimeSnapshot.fromJson({
    'global': const {'scope': 'global', 'document': {}, 'servers': []},
    'workspace': const {'scope': 'workspace', 'document': {}, 'servers': []},
    'effective': const {'scope': 'effective', 'document': {}, 'servers': []},
  });

  bool failCatalog = false;
  bool failInspection = false;
  int catalogCalls = 0;
  int listServersCalls = 0;
  int statusCalls = 0;
  final List<({String entryId, String? clientId, String? clientSecret})>
  connectCalls = [];
  final List<
    ({
      String flowId,
      String configName,
      ConnectorToolSelection? toolSelection,
    })
  >
  completeCalls = [];
  final List<Map<String, dynamic>> savedConfigs = [];
  final List<ConnectorToolSelection?> savedSelections = [];
  final List<String> statusFlowIds = [];
  final List<String> deletedServers = [];

  ConnectorConnectResult Function(String entryId)? onConnect;
  McpOAuthFlow Function()? onStatus;
  void Function()? onComplete;

  @override
  Future<ConnectorCatalogSnapshot> listConnectorCatalog({
    DeviceConfig? device,
    String? workspaceId,
  }) async {
    catalogCalls++;
    if (failCatalog) throw StateError('catalog unavailable');
    return catalog;
  }

  @override
  Future<McpRuntimeSnapshot> listServers({
    DeviceConfig? device,
    String? workspaceId,
  }) async {
    listServersCalls++;
    return serverSnapshot;
  }

  @override
  Future<McpServerInspection> inspectServer({
    DeviceConfig? device,
    required String serverName,
    McpConfigScope scope = McpConfigScope.effective,
    String? workspaceId,
    McpServerConfig? draft,
    Map<String, dynamic> secrets = const {},
  }) async {
    if (failInspection) throw StateError('server unreachable');
    return McpServerInspection(
      name: serverName,
      success: true,
      tools: _tools,
      scope: scope,
    );
  }

  @override
  Future<ConnectorConnectResult> connectConnector({
    DeviceConfig? device,
    required String entryId,
    McpConfigScope scope = McpConfigScope.global,
    String? workspaceId,
    String? clientId,
    String? clientSecret,
  }) async {
    connectCalls.add((
      entryId: entryId,
      clientId: clientId,
      clientSecret: clientSecret,
    ));
    final handler = onConnect;
    if (handler == null) {
      throw StateError('unexpected connect');
    }
    return handler(entryId);
  }

  @override
  Future<McpOAuthFlow> oauthStatus({
    DeviceConfig? device,
    required String flowId,
  }) async {
    statusCalls++;
    statusFlowIds.add(flowId);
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
    completeCalls.add((
      flowId: flowId,
      configName: config.name,
      toolSelection: toolSelection,
    ));
    onComplete?.call();
    return serverSnapshot;
  }

  @override
  Future<McpRuntimeSnapshot> saveServer({
    DeviceConfig? device,
    required McpConfigScope scope,
    required McpServerConfig config,
    String? workspaceId,
    Map<String, dynamic> secrets = const {},
    ConnectorToolSelection? toolSelection,
  }) async {
    savedConfigs.add({'name': config.name, ...config.toConfigJson()});
    savedSelections.add(toolSelection);
    // The daemon re-read is authoritative: the next snapshot reflects the
    // write, exactly like the real save_mcp_server response.
    serverSnapshot = _serverSnapshot(
      serverName: config.name,
      disabledTools: config.disabledTools,
    );
    return serverSnapshot;
  }

  @override
  Future<McpRuntimeSnapshot> deleteServer({
    DeviceConfig? device,
    required McpConfigScope scope,
    required String serverName,
    String? workspaceId,
  }) async {
    deletedServers.add(serverName);
    return serverSnapshot;
  }
}

extension on McpRuntimeSnapshot {
  Map<String, dynamic> toJson() => {
    'global': {'scope': 'global', 'document': {}, 'servers': []},
    'workspace': {'scope': 'workspace', 'document': {}, 'servers': []},
    'effective': {'scope': 'effective', 'document': {}, 'servers': []},
  };
}
