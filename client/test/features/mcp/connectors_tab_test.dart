import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_svg/flutter_svg.dart';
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
import 'package:sanad_client/features/mcp/presentation/screens/add_mcp_server_screen.dart';
import 'package:sanad_client/features/mcp/presentation/screens/connectors_tab_screen.dart';
import 'package:sanad_client/features/mcp/presentation/screens/mcp_server_management_screen.dart';
import 'package:sanad_client/features/mcp/presentation/widgets/connector_tool_panel.dart';
import 'package:sanad_client/infrastructure/local_tools/workspace_tool_runtime_context.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:sanad_client/shared/widgets/glass_backdrop_filter.dart';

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
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/url_launcher'),
      (call) async {
        if (call.method == 'launch') {
          launchedUrls.add((call.arguments as Map)['url'].toString());
          return true;
        }
        return false;
      },
    );
    client = _StubMcpClient(coordinator);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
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
    String? workspaceId,
    String? workspaceName,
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
              // Tight, like the expanded body of the Capabilities page.
              body: SizedBox.expand(
                child: ConnectorsTabScreen(
                  device: target ?? device,
                  workspaceId: workspaceId,
                  workspaceName: workspaceName,
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await _pumpFrames(tester);
  }

  group('directory', () {
    testWidgets('a pending read paints a strip, not the whole page', (
      tester,
    ) async {
      final pending = Completer<void>();
      client.pendingCatalog = pending;
      await pumpTab(tester);

      final indicator = find.byType(LinearProgressIndicator);
      expect(indicator, findsOneWidget);
      expect(tester.getSize(indicator).height, lessThanOrEqualTo(8));
      expect(tester.getTopLeft(indicator).dy, lessThan(40));

      pending.complete();
      await _pumpFrames(tester);
      expect(indicator, findsNothing);
    });

    testWidgets(
      'Google Drive row resolves its real catalog id to a bundled icon',
      (tester) async {
      client.catalog = _catalog(
        entries: [
          _entry(
            id: 'googledrive',
            category: 'documentation',
            state: 'authorization_required',
          ),
        ],
      );
      await pumpTab(tester);

      final row = find.byKey(const Key('connectors_entry_googledrive'));
      expect(row, findsOneWidget);
      expect(
        find.descendant(of: row, matching: find.byType(SvgPicture)),
        findsOneWidget,
      );
      expect(
        find.descendant(of: row, matching: find.text('G')),
        findsNothing,
      );
      },
    );

    testWidgets('status filter stays centered on a wide directory', (
      tester,
    ) async {
      client.catalog = _catalog(
        entries: [
          _entry(id: 'linear', category: 'productivity', state: 'connected'),
        ],
      );
      await pumpTab(tester);

      final pill = find.byKey(const Key('connectors_state_filter_btn'));
      expect(pill, findsOneWidget);
      expect(
        tester.getCenter(pill).dx,
        moreOrLessEquals(
          tester.getCenter(find.byKey(const Key('connectors_list'))).dx,
          epsilon: 1,
        ),
      );
    });

    testWidgets('category filter is an icon-only menu with an active mark', (
      tester,
    ) async {
      client.catalog = _catalog(
        entries: [
          _entry(id: 'linear', category: 'productivity', state: 'connected'),
          _entry(id: 'slack', category: 'chat', state: 'connected'),
        ],
      );
      await pumpTab(tester);

      final button = find.byKey(const Key('connectors_category_filter_btn'));
      expect(button, findsOneWidget);
      // The category name lives in the menu, never inside the button.
      expect(
        find.descendant(of: button, matching: find.text('All categories')),
        findsNothing,
      );
      expect(
        find.descendant(
          of: button,
          matching: find.byIcon(Icons.filter_alt_outlined),
        ),
        findsOneWidget,
      );

      await tester.tap(button);
      await _pumpFrames(tester);
      expect(
        find.byKey(const Key('connectors_category_filter_all')),
        findsOneWidget,
      );

      await tester.tap(
        find.byKey(const Key('connectors_category_filter_chat')),
      );
      await _pumpFrames(tester);

      // An active choice is marked on the icon, still without text.
      expect(
        find.descendant(of: button, matching: find.byIcon(Icons.filter_alt)),
        findsOneWidget,
      );
      expect(
        find.descendant(of: button, matching: find.text('Chat')),
        findsNothing,
      );
    });

    testWidgets('the enable switch keeps on/off semantics and a 44px target', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      client.serverSnapshot = _serverSnapshot(serverName: 'linear');
      await pumpTab(tester);

      final enableSwitch = find.byKey(
        const Key('connectors_enabled_linear'),
      );
      expect(tester.getSize(enableSwitch).height, greaterThanOrEqualTo(44));
      expect(
        tester.getSemantics(enableSwitch),
        isSemantics(
          hasToggledState: true,
          isToggled: true,
          hasEnabledState: true,
          isEnabled: true,
          hasTapAction: true,
        ),
      );
      handle.dispose();
    });

    testWidgets('row icon actions keep a 44px touch target', (tester) async {
      client.catalog = _catalog(
        entries: [
          _entry(
            id: 'slack',
            category: 'chat',
            state: 'authorization_required',
          ),
        ],
      );
      client.serverSnapshot = _serverSnapshot(serverName: 'slack');
      await pumpTab(tester);

      for (final key in [
        const Key('connectors_connect_slack'),
        const Key('connectors_enabled_slack'),
      ]) {
        final target = find.byKey(key);
        expect(target, findsOneWidget);
        expect(tester.getSize(target).height, greaterThanOrEqualTo(44));
      }
    });

    testWidgets('renders one unified list with source badges and search', (
      tester,
    ) async {
      client.catalog = _catalog(
        entries: [
          _entry(
            id: 'gmail',
            category: 'mail_calendar',
            state: 'not_connected',
          ),
          _entry(id: 'deepwiki', category: 'documentation'),
          _entry(id: 'linear', category: 'project_management'),
        ],
      );
      client.serverSnapshot = _serverSnapshot(
        serverName: 'linear',
        extraServerName: 'my-own-server',
      );

      await pumpTab(tester);
      final l10n = await AppLocalizations.delegate.load(const Locale('en'));

      for (final id in ['gmail', 'deepwiki', 'linear', 'my-own-server']) {
        expect(
          find.byKey(Key('connectors_entry_$id')),
          findsOneWidget,
          reason: id,
        );
      }
      expect(find.byKey(const Key('connectors_list')), findsOneWidget);
      expect(
        find.byKey(const Key('connectors_state_filter_btn')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('connectors_add_custom_server')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('connectors_manage_custom_servers')),
        findsOneWidget,
      );

      // Entries are grouped into category sections, and a connected row
      // carries a subtle state dot instead of a repeated state label.
      expect(
        find.byKey(const Key('connectors_category_heading_mail_calendar')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('connectors_category_heading_documentation')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('connectors_category_heading_project_management')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('connectors_category_heading_custom')),
        findsOneWidget,
      );
      expect(find.byKey(const Key('connectors_state_linear')), findsOneWidget);
      expect(find.byKey(const Key('connectors_state_gmail')), findsNothing);

      await tester.enterText(
        find.byKey(const Key('connectors_search')),
        'wiki',
      );
      await _pumpFrames(tester);

      expect(
        find.byKey(const Key('connectors_entry_deepwiki')),
        findsOneWidget,
      );
      expect(find.byKey(const Key('connectors_entry_linear')), findsNothing);

      // Search also matches the configured remote URL.
      await tester.enterText(
        find.byKey(const Key('connectors_search')),
        'linear.test',
      );
      await _pumpFrames(tester);
      expect(find.byKey(const Key('connectors_entry_linear')), findsOneWidget);
      expect(find.byKey(const Key('connectors_entry_deepwiki')), findsNothing);

      await tester.enterText(
        find.byKey(const Key('connectors_search')),
        'nothing-here',
      );
      await _pumpFrames(tester);
      expect(
        find.text(l10n.connectorsSearchEmpty('nothing-here')),
        findsOneWidget,
      );
    });

    testWidgets('an empty state filter names the active filter', (
      tester,
    ) async {
      client.catalog = _catalog(
        entries: [
          _entry(id: 'linear', category: 'project_management'),
        ],
      );
      await pumpTab(tester);
      final l10n = await AppLocalizations.delegate.load(const Locale('en'));

      await tester.tap(
        find.byKey(const Key('connectors_filter_needs_attention')),
      );
      await _pumpFrames(tester);

      expect(
        find.text(
          l10n.connectorsFilterEmpty(l10n.connectorsFilterNeedsAttention),
        ),
        findsOneWidget,
      );
    });

    testWidgets('filters by state and orders needs-attention entries first', (
      tester,
    ) async {
      client.catalog = _catalog(
        entries: [
          _entry(
            id: 'gmail',
            category: 'mail_calendar',
            state: 'not_connected',
          ),
          _entry(id: 'linear', category: 'project_management'),
          _entry(
            id: 'slack',
            category: 'chat',
            state: 'authorization_required',
          ),
          _entry(id: 'github', category: 'developer_tools', state: 'disabled'),
        ],
      );
      await pumpTab(tester);

      List<double> tops(List<String> ids) => [
        for (final id in ids)
          tester.getTopLeft(find.byKey(Key('connectors_entry_$id'))).dy,
      ];

      // Needs attention first, then connected, then not connected; disabled
      // folds into Not connected and keeps its catalog order.
      final allTops = tops(['slack', 'linear', 'gmail', 'github']);
      for (var index = 1; index < allTops.length; index++) {
        expect(allTops[index], greaterThan(allTops[index - 1]));
      }

      await tester.tap(find.byKey(const Key('connectors_filter_connected')));
      await _pumpFrames(tester);
      expect(find.byKey(const Key('connectors_entry_linear')), findsOneWidget);
      expect(find.byKey(const Key('connectors_entry_slack')), findsNothing);
      expect(find.byKey(const Key('connectors_entry_gmail')), findsNothing);
      expect(find.byKey(const Key('connectors_entry_github')), findsNothing);

      await tester.tap(
        find.byKey(const Key('connectors_filter_needs_attention')),
      );
      await _pumpFrames(tester);
      expect(find.byKey(const Key('connectors_entry_slack')), findsOneWidget);
      expect(find.byKey(const Key('connectors_entry_linear')), findsNothing);

      await tester.tap(
        find.byKey(const Key('connectors_filter_not_connected')),
      );
      await _pumpFrames(tester);
      expect(find.byKey(const Key('connectors_entry_gmail')), findsOneWidget);
      expect(find.byKey(const Key('connectors_entry_github')), findsOneWidget);
      expect(find.byKey(const Key('connectors_entry_linear')), findsNothing);
      expect(find.byKey(const Key('connectors_entry_slack')), findsNothing);

      await tester.tap(find.byKey(const Key('connectors_filter_all')));
      await _pumpFrames(tester);
      expect(find.byKey(const Key('connectors_entry_linear')), findsOneWidget);
      expect(find.byKey(const Key('connectors_entry_slack')), findsOneWidget);
    });

    testWidgets('orders curated rank first, then existing state rules', (
      tester,
    ) async {
      client.catalog = _catalog(
        entries: [
          _entry(
            id: 'gmail',
            category: 'mail_calendar',
            state: 'not_connected',
          ),
          _entry(id: 'linear', category: 'project_management', rank: 2),
          _entry(
            id: 'notion',
            category: 'documentation',
            state: 'not_connected',
            rank: 1,
          ),
          _entry(
            id: 'slack',
            category: 'chat',
            state: 'authorization_required',
          ),
          _entry(id: 'github', category: 'developer_tools', state: 'disabled'),
        ],
      );
      await pumpTab(tester);

      List<double> tops(List<String> ids) => [
        for (final id in ids)
          tester.getTopLeft(find.byKey(Key('connectors_entry_$id'))).dy,
      ];

      // Ranked entries lead in rank order; unranked rows keep needs-attention
      // first, then connected, then not connected, then catalog order.
      final allTops = tops(['notion', 'linear', 'slack', 'gmail', 'github']);
      for (var index = 1; index < allTops.length; index++) {
        expect(allTops[index], greaterThan(allTops[index - 1]));
      }
    });

    testWidgets('a catalog-only failure keeps custom connectors manageable', (
      tester,
    ) async {
      client.failCatalog = true;
      client.serverSnapshot = _serverSnapshot(serverName: 'my-own-server');
      await pumpTab(tester);

      final l10n = await AppLocalizations.delegate.load(const Locale('en'));
      // The server listing still answered, so its connector is listed and the
      // directory is not replaced by a failure view.
      expect(
        find.byKey(const Key('connectors_entry_my-own-server')),
        findsOneWidget,
      );
      expect(find.text(l10n.connectorsCatalogUnavailable), findsOneWidget);
      expect(find.text(l10n.connectorsDirectoryFailed), findsNothing);

      // It stays manageable: its detail opens with the custom actions.
      await tester.tap(
        find.byKey(const Key('connectors_entry_my-own-server')),
      );
      await _pumpFrames(tester);
      expect(
        find.byKey(const Key('connectors_detail_dialog_my-own-server')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('connectors_detail_edit_my-own-server')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('connectors_remove_my-own-server')),
        findsOneWidget,
      );

      await tester.tap(find.byKey(const Key('connectors_detail_close')));
      await _pumpFrames(tester);

      // Retrying after the Agent answers again restores the catalog rows.
      client.failCatalog = false;
      await tester.tap(find.byKey(const Key('connectors_catalog_retry')));
      await _pumpFrames(tester);
      expect(find.text(l10n.connectorsCatalogUnavailable), findsNothing);
      expect(find.byKey(const Key('connectors_entry_linear')), findsOneWidget);
    });

    testWidgets(
      'the narrowest supported window renders the card without overflow',
      (tester) async {
      // `WindowManagerService.minimumWindowSize` is 450 logical pixels, so this
      // is the narrowest window the product can present.
      await pumpTab(tester, size: const Size(450, 900));
      await tester.tap(find.byKey(const Key('connectors_entry_linear')));
      await _pumpFrames(tester);

      // A narrow window renders the same row and detail tool rows instead of
      // overflowing: compact is a layout, not a different directory.
        expect(
          find.byKey(const Key('connectors_entry_linear')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('connectors_detail_dialog_linear')),
          findsOneWidget,
        );
      expect(
        find.byKey(const Key('connectors_tool_toggle_linearcreate_issue')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
      },
    );

    testWidgets('a compact width renders rows and detail without overflow', (
      tester,
    ) async {
      client.catalog = _catalog(
        entries: [
          _entry(
            id: 'slack',
            category: 'chat',
            state: 'authorization_required',
            authorization: const {'kind': 'oauth_dynamic_registration'},
          ),
          _entry(
            id: 'gmail',
            category: 'mail_calendar',
            state: 'not_connected',
          ),
        ],
      );
      client.serverSnapshot = _serverSnapshot(
        serverName: 'slack',
        extraServerName: 'my-own-server',
      );
      await pumpTab(tester, size: const Size(320, 900));

      // A row with an inline switch, Reconnect action, and overflow menu still
      // fits a compact width without a layout exception.
      expect(find.byKey(const Key('connectors_enabled_slack')), findsOneWidget);
      expect(find.byKey(const Key('connectors_connect_slack')), findsOneWidget);
      expect(
        find.byKey(const Key('connectors_overflow_slack')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);

      await tester.tap(find.byKey(const Key('connectors_entry_slack')));
      await _pumpFrames(tester);
      expect(
        find.byKey(const Key('connectors_detail_dialog_slack')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('an offline device reads nothing and explains why', (
      tester,
    ) async {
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

  group('rows', () {
    testWidgets('shows the inline enable switch and overflow', (tester) async {
      client.serverSnapshot = _serverSnapshot(
        serverName: 'linear',
        disabledTools: ['create_issue'],
      );
      await pumpTab(tester);

      // The connected state is a subtle dot; tool counts live in the detail.
      expect(find.byKey(const Key('connectors_state_linear')), findsOneWidget);
      expect(
        find.byKey(const Key('connectors_tools_summary_row_linear')),
        findsNothing,
      );

      final description = tester.widget<Text>(
        find.text('Search, read, and update issues.'),
      );
      expect(description.maxLines, 1);
      expect(description.overflow, TextOverflow.ellipsis);

      final enableSwitch = find.byKey(const Key('connectors_enabled_linear'));
      expect(tester.widget<Switch>(enableSwitch).value, isTrue);
      expect(tester.widget<Switch>(enableSwitch).onChanged, isNotNull);
      // Row controls are siblings of the tappable content, not nested inside
      // its InkWell.
      expect(
        find.ancestor(
          of: enableSwitch,
          matching: find.byKey(const Key('connectors_entry_linear')),
        ),
        findsNothing,
      );
      expect(find.byKey(const Key('connectors_connect_linear')), findsNothing);
      expect(
        find.byKey(const Key('connectors_overflow_linear')),
        findsOneWidget,
      );

      await tester.tap(enableSwitch);
      await _pumpFrames(tester);

      expect(client.savedConfigs.last['name'], 'linear');
      expect(client.savedConfigs.last['disabled'], isTrue);
      expect(tester.widget<Switch>(enableSwitch).value, isFalse);
      expect(
        find.byKey(const Key('connectors_detail_dialog_linear')),
        findsNothing,
      );
    });

    testWidgets('primary action follows the connection state', (tester) async {
      client.catalog = _catalog(
        entries: [
          _entry(
            id: 'deepwiki',
            category: 'documentation',
            state: 'not_connected',
          ),
          _entry(id: 'linear', category: 'project_management'),
          _entry(
            id: 'slack',
            category: 'chat',
            state: 'authorization_required',
            authorization: const {'kind': 'oauth_dynamic_registration'},
          ),
        ],
      );
      client.serverSnapshot = _serverSnapshot(serverName: 'linear');
      await pumpTab(tester);
      final l10n = await AppLocalizations.delegate.load(const Locale('en'));

      final deepwikiButton = find.byKey(
        const Key('connectors_connect_deepwiki'),
      );
      expect(deepwikiButton, findsOneWidget);
      expect(
        find.descendant(
          of: deepwikiButton,
          matching: find.byTooltip(l10n.connectorsConnect),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(of: deepwikiButton, matching: find.byIcon(Icons.add)),
        findsOneWidget,
      );

      final slackButton = find.byKey(const Key('connectors_connect_slack'));
      expect(slackButton, findsOneWidget);
      expect(
        find.descendant(
          of: slackButton,
          matching: find.byTooltip(l10n.connectorsReconnect),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(of: slackButton, matching: find.byIcon(Icons.refresh)),
        findsOneWidget,
      );

      expect(find.byKey(const Key('connectors_connect_linear')), findsNothing);
    });

    testWidgets('overflow menu offers show tools, sign out, and remove', (
      tester,
    ) async {
      client.catalog = _catalog(
        entries: [
          _entry(
            id: 'linear',
            category: 'project_management',
            authorization: const {'kind': 'oauth_dynamic_registration'},
          ),
        ],
      );
      client.serverSnapshot = _serverSnapshot(serverName: 'linear');
      await pumpTab(tester);

      await tester.tap(find.byKey(const Key('connectors_overflow_linear')));
      await _pumpFrames(tester);

      expect(
        find.byKey(const Key('connectors_menu_show_tools_linear')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('connectors_menu_sign_out_linear')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('connectors_menu_remove_linear')),
        findsOneWidget,
      );

      await tester.tap(
        find.byKey(const Key('connectors_menu_show_tools_linear')),
      );
      await _pumpFrames(tester);

      expect(
        find.byKey(const Key('connectors_detail_dialog_linear')),
        findsOneWidget,
      );
      expect(find.byKey(const Key('connectors_tools_linear')), findsOneWidget);
    });
  });

  group('connect flow', () {
    testWidgets(
      'a no-auth entry connects through the daemon and shows connected',
      (tester) async {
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
        find.descendant(
          of: find.byKey(const Key('connectors_card_deepwiki')),
          matching: find.byTooltip(l10n.connectorsStateConnected),
        ),
        findsOneWidget,
      );
      // The tools panel follows the connect without a manual reload.
        expect(
          find.byKey(const Key('connectors_tools_deepwiki')),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'an OAuth entry opens the URL, polls, and completes in the client',
      (tester) async {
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
        client.onStatus = () => McpOAuthFlow.fromJson({'flow_id': 'flow-1', 'status': 'approved'});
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
        expect(launchedUrls, [
          'https://linear.app/oauth/authorize?client_id=abc',
        ]);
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
        find.descendant(
          of: find.byKey(const Key('connectors_card_linear')),
          matching: find.byTooltip(l10n.connectorsStateConnected),
        ),
        findsOneWidget,
      );
        expect(
          find.byKey(const Key('connectors_authorizing_linear')),
          findsNothing,
        );
      },
    );

    testWidgets(
      'a completed OAuth entry keeps the selection the daemon resolved',
      (tester) async {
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
        client.onStatus = () => McpOAuthFlow.fromJson({'flow_id': 'flow-1', 'status': 'approved'});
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
      },
    );

    testWidgets(
      'a refused authorization start keeps the entry and retries without duplicating',
      (tester) async {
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
        expect(
          find.byKey(const Key('connectors_retry_linear')),
          findsOneWidget,
        );

      await tester.tap(find.byKey(const Key('connectors_retry_linear')));
      await _pumpFrames(tester);

      // The retry reuses the same entry id, so the daemon updates the one
      // configuration instead of creating a second server.
      expect(client.connectCalls.map((call) => call.entryId), [
        'linear',
        'linear',
      ]);
        expect(
          find.text(l10n.connectorsErrorAuthorizationUnavailable),
          findsNothing,
        );
      },
    );

    testWidgets(
      'a user-supplied client asks for the application ID and sends it',
      (tester) async {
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

        await tester.tap(
          find.byKey(const Key('connectors_connect_azure-devops')),
        );
      await _pumpFrames(tester);

      // The dialog collects a public application ID only; no secret field
      // exists on this surface.
      final dialogField = find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(TextField),
      );
      expect(dialogField, findsOneWidget);
        final secretFields = tester.widgetList<TextField>(dialogField).where((field) => field.obscureText);
      expect(secretFields, isEmpty);

      await tester.enterText(dialogField, 'app-123');
      await tester.tap(find.byKey(const Key('connectors_client_id_confirm')));
      await _pumpFrames(tester);

      expect(client.connectCalls.single.clientId, 'app-123');
      expect(client.connectCalls.single.clientSecret, isNull);
      },
    );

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
      (
        tester,
      ) async {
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
        expect(find.byKey(const Key('connectors_client_id_field')), findsNothing);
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

    testWidgets('cancelling the secret prompt sends no command', (
      tester,
    ) async {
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
      expect(
        find.byKey(const Key('connectors_connect_googledrive')),
        findsOneWidget,
      );
    });
  });

  group('tool panel', () {
    testWidgets(
      'lists real tools with plain names, access hints, and writes a switch',
      (tester) async {
      client.serverSnapshot = _serverSnapshot(serverName: 'linear');
      await pumpTab(tester);

      await tester.tap(find.byKey(const Key('connectors_entry_linear')));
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
      },
    );

    testWidgets(
      'enabling a tool the selection excluded pins an explicit include list',
      (tester) async {
      client.catalog = _catalog(
        entries: [
          _entry(
            id: 'linear',
            category: 'project_management',
              toolSelection: const {
                'include': ['read_*'],
              },
          ),
        ],
      );
      client.serverSnapshot = _serverSnapshot(serverName: 'linear');
      await pumpTab(tester);

      await tester.tap(find.byKey(const Key('connectors_entry_linear')));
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
      },
    );

    testWidgets(
      'an unreachable server shows a bounded error and keeps the previous tools',
      (tester) async {
      client.serverSnapshot = _serverSnapshot(serverName: 'linear');
      await pumpTab(tester);

      await tester.tap(find.byKey(const Key('connectors_entry_linear')));
      await _pumpFrames(tester);
      expect(find.text('Create issue'), findsOneWidget);

      // Close the detail, make the server unreachable, and open it again.
      await tester.tap(find.byKey(const Key('connectors_detail_close')));
      await _pumpFrames(tester);
        expect(
          find.byKey(const Key('connectors_detail_dialog_linear')),
          findsNothing,
        );

      client.failInspection = true;
      await tester.tap(find.byKey(const Key('connectors_entry_linear')));
      await _pumpFrames(tester);

        expect(
          find.byKey(const Key('connectors_tools_retry_linear')),
          findsOneWidget,
        );

      final l10n = await AppLocalizations.delegate.load(const Locale('en'));
      expect(find.text(l10n.connectorsToolsFailed), findsOneWidget);
      // The previous selection is unchanged: the same tools stay on screen and
      // the switches refuse to write against an unverifiable server.
      expect(find.text('Create issue'), findsOneWidget);
      expect(
        tester
            .widget<Switch>(
                find.byKey(
                  const Key('connectors_tool_toggle_linearcreate_issue'),
                ),
            )
            .onChanged,
        isNull,
      );
      expect(client.savedConfigs, isEmpty);
      },
    );
  });

  group('detail sheet', () {
    testWidgets('shows overview, authorization, tools, and settings sections', (
      tester,
    ) async {
      client.catalog = _catalog(
        entries: [
          _entry(
            id: 'linear',
            category: 'project_management',
            description: 'Search, read, and update issues.',
            authorization: const {'kind': 'oauth_dynamic_registration'},
            scopes: const ['read', 'write'],
            grantedScopes: const ['read'],
            setupNote: 'Create an OAuth app with the provider.',
            redirect: const {
              'host': '127.0.0.1',
              'port': 27418,
              'uri': 'http://127.0.0.1:27418/callback',
            },
            postConnect: 'Ask about an issue in your workspace.',
          ),
        ],
      );
      client.serverSnapshot = _serverSnapshot(serverName: 'linear');
      await pumpTab(tester);
      final l10n = await AppLocalizations.delegate.load(const Locale('en'));

      await tester.tap(find.byKey(const Key('connectors_entry_linear')));
      await _pumpFrames(tester);

      expect(
        find.byKey(const Key('connectors_detail_dialog_linear')),
        findsOneWidget,
      );
      // The detail window is the shared glass dialog surface: one blur over
      // the page behind it, never the plain theme dialog with sharp text
      // showing through.
      final glass = find.descendant(
        of: find.byKey(const Key('connectors_detail_dialog_linear')),
        matching: find.byType(GlassDialogSurface),
      );
      expect(glass, findsOneWidget);
      final blur = find.descendant(of: glass, matching: find.byType(BackdropFilter));
      expect(blur, findsOneWidget);
      expect(tester.widget<BackdropFilter>(blur).filter, AppGlass.dialogFilter);
      expect(
        tester.widget<Dialog>(find.byKey(const Key('connectors_detail_dialog_linear'))).backgroundColor,
        Colors.transparent,
      );
      for (final section in [
        'connectors_detail_section_overview',
        'connectors_detail_section_authorization',
        'connectors_detail_section_tools',
        'connectors_detail_section_settings',
      ]) {
        expect(find.byKey(Key(section)), findsOneWidget, reason: section);
      }

      // Overview: name, description, source, and state.
      expect(
        find.descendant(
          of: find.byKey(const Key('connectors_detail_dialog_linear')),
          matching: find.text('Linear'),
        ),
        findsWidgets,
      );
      expect(find.text('Search, read, and update issues.'), findsWidgets);
      expect(
        tester
            .widget<Text>(find.descendant(
              of: find.byKey(const Key('connectors_detail_source_linear')),
              matching: find.byType(Text),
            ))
            .data,
        l10n.connectorsSourceCatalog,
      );
      expect(
        find.descendant(
          of: find.byKey(const Key('connectors_detail_state_linear')),
          matching: find.text(l10n.connectorsStateConnected),
        ),
        findsOneWidget,
      );

      // Authorization: granted scopes, setup note, redirect, and actions.
      expect(find.text(l10n.connectorsScopesGranted), findsOneWidget);
      expect(find.text('read'), findsOneWidget);
      expect(find.text('write'), findsNothing);
      expect(
        find.text('Create an OAuth app with the provider.'),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('connectors_redirect_linear')),
        findsOneWidget,
      );
      expect(find.text('http://127.0.0.1:27418/callback'), findsOneWidget);
      expect(
        find.byKey(const Key('connectors_reauthorize_linear')),
        findsOneWidget,
      );
      expect(find.byKey(const Key('connectors_revoke_linear')), findsOneWidget);
      expect(
        find.byKey(const Key('connectors_post_connect_linear')),
        findsOneWidget,
      );

      // Tools: search, summary, and per-tool switch with access hints.
      expect(
        find.byKey(const Key('connectors_tools_search_linear')),
        findsOneWidget,
      );
      expect(find.text(l10n.connectorsToolsSummary(2, 2)), findsWidgets);
      expect(
        find.byKey(const Key('connectors_tool_toggle_linearcreate_issue')),
        findsOneWidget,
      );
      expect(find.text(l10n.connectorsToolRead), findsOneWidget);
      expect(find.text(l10n.connectorsToolWrite), findsOneWidget);

      await tester.enterText(
        find.byKey(const Key('connectors_tools_search_linear')),
        'create',
      );
      await _pumpFrames(tester);
      expect(find.text('Create issue'), findsOneWidget);
      expect(find.text('Read wiki structure'), findsNothing);
      expect(
        tester
            .widget<Text>(
              find.byKey(const Key('connectors_tools_summary_linear')),
            )
            .data,
        l10n.connectorsToolsSummary(1, 1),
      );

      // Settings: enable switch, sign out, and remove.
      expect(
        find.byKey(const Key('connectors_detail_enabled_linear')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('connectors_detail_sign_out_linear')),
        findsOneWidget,
      );
      expect(find.byKey(const Key('connectors_remove_linear')), findsOneWidget);
    });

    testWidgets(
      'large tool lists stay bounded while settings stays reachable above tools',
      (tester) async {
      client.catalog = _catalog(
        entries: [
          _entry(
            id: 'linear',
            category: 'project_management',
            state: 'connected',
            authorization: const {'kind': 'oauth_dynamic_registration'},
            postConnect: 'Ask about an issue in your workspace.',
          ),
        ],
      );
      client.serverSnapshot = _serverSnapshot(serverName: 'linear');
      client.tools = List<McpRuntimeTool>.generate(
        81,
        (index) => McpRuntimeTool(
          name: 'tool_$index',
          description: 'Description for tool $index.',
          inputSchema: const {},
        ),
      );
      await pumpTab(tester);

      await tester.tap(find.byKey(const Key('connectors_entry_linear')));
      await _pumpFrames(tester);

      final settings = find.byKey(
        const Key('connectors_detail_section_settings'),
      );
      final tools = find.byKey(const Key('connectors_detail_section_tools'));
      final list = find.byKey(const Key('connectors_tools_list_linear'));
      expect(settings, findsOneWidget);
      expect(tools, findsOneWidget);
      expect(list, findsOneWidget);

        final screenHeight = tester.view.physicalSize.height / tester.view.devicePixelRatio;
      final settingsRect = tester.getRect(settings);
      final toolsRect = tester.getRect(tools);
      expect(
        settingsRect.bottom,
        lessThanOrEqualTo(screenHeight),
        reason: 'Settings is visible without scrolling past the tool list.',
      );
      expect(
        settingsRect.top,
        lessThan(toolsRect.top),
        reason: 'Settings renders above Tools.',
      );
      expect(
        tester.getSize(list).height,
        lessThanOrEqualTo(ConnectorToolPanel.maxListHeight),
      );

      final toggle = find.byKey(
        const Key('connectors_tool_toggle_lineartool_0'),
      );
      await tester.ensureVisible(toggle);
      await tester.pump();
      await tester.tap(toggle);
      await _pumpFrames(tester);
      expect(client.savedConfigs.single['disabledTools'], ['tool_0']);

      final scrollable = tester.state<ScrollableState>(
        find.descendant(of: list, matching: find.byType(Scrollable)),
      );
      expect(scrollable.position.maxScrollExtent, greaterThan(0));
      final search = find.byKey(const Key('connectors_tools_search_linear'));
      final searchTop = tester.getRect(search).top;
      await tester.drag(list, const Offset(0, -180));
      await tester.pump();
      expect(scrollable.position.pixels, greaterThan(0));
      expect(
        tester.getRect(search).top,
        searchTop,
        reason: 'The search field stays fixed while the tool list scrolls.',
      );

      // The panel builds rows lazily: an offscreen tool is reached by
      // scrolling the panel's list, not by forcing every row to build.
      await tester.scrollUntilVisible(
        find.byKey(const Key('connectors_tool_toggle_lineartool_80')),
        400,
        scrollable: find.descendant(of: list, matching: find.byType(Scrollable)),
      );
      expect(
        find.byKey(const Key('connectors_tool_toggle_lineartool_80')),
        findsOneWidget,
      );
      },
    );

    testWidgets('remove asks for confirmation and deletes the server', (
      tester,
    ) async {
      client.serverSnapshot = _serverSnapshot(serverName: 'linear');
      await pumpTab(tester);

      await tester.tap(find.byKey(const Key('connectors_entry_linear')));
      await _pumpFrames(tester);
      await tester.tap(find.byKey(const Key('connectors_remove_linear')));
      await _pumpFrames(tester);

      expect(
        find.byKey(const Key('connectors_remove_confirm')),
        findsOneWidget,
      );
      expect(client.deletedServers, isEmpty);

      await tester.tap(find.byKey(const Key('connectors_remove_confirm')));
      await _pumpFrames(tester);

      expect(client.deletedServers, ['linear']);
      expect(
        find.byKey(const Key('connectors_detail_dialog_linear')),
        findsNothing,
      );
      await tester.pump(const Duration(seconds: 6));
    });
  });

  group('custom servers', () {
    testWidgets('share the unified list with source badges and detail', (
      tester,
    ) async {
      client.serverSnapshot = _serverSnapshot(
        serverName: 'linear',
        extraServerName: 'my-own-server',
      );
      await pumpTab(tester);
      final l10n = await AppLocalizations.delegate.load(const Locale('en'));

      expect(find.byKey(const Key('connectors_entry_linear')), findsOneWidget);
      expect(
        find.byKey(const Key('connectors_entry_my-own-server')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('connectors_category_heading_custom')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('connectors_add_custom_server')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('connectors_manage_custom_servers')),
        findsOneWidget,
      );

      await tester.tap(find.byKey(const Key('connectors_entry_my-own-server')));
      await _pumpFrames(tester);

      expect(
        find.byKey(const Key('connectors_detail_dialog_my-own-server')),
        findsOneWidget,
      );
      expect(find.text(l10n.connectorsCustomServerAuthNote), findsOneWidget);
      expect(
        find.byKey(const Key('connectors_detail_edit_my-own-server')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('connectors_remove_my-own-server')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('connectors_tools_my-own-server')),
        findsOneWidget,
      );
    });
  });

  group('custom server management round trip', () {
    testWidgets('opening and closing without changes makes no extra calls', (
      tester,
    ) async {
      client.serverSnapshot = _serverSnapshot(
        serverName: 'alpha',
        extraServerName: 'beta',
      );
      await pumpTab(tester);

      final catalogBefore = client.catalogCalls;
      final listBefore = client.listServersCalls;
      final inspectBefore = client.inspectCalls;

      await tester.tap(
        find.byKey(const Key('connectors_manage_custom_servers')),
      );
      await _pumpFrames(tester);
      expect(
        find.byKey(const Key('mcp_server_management_screen')),
        findsOneWidget,
      );

      // System back reports the same unmutated result as the back button.
      await tester.binding.handlePopRoute();
      await _pumpFrames(tester);

      expect(
        find.byKey(const Key('mcp_server_management_screen')),
        findsNothing,
      );
      expect(find.byKey(const Key('connectors_tab_directory')), findsOneWidget);
      expect(client.catalogCalls, catalogBefore);
      expect(client.listServersCalls, listBefore);
      expect(client.inspectCalls, inspectBefore);

      await tester.tap(
        find.byKey(const Key('connectors_manage_custom_servers')),
      );
      await _pumpFrames(tester);
      await tester.tap(find.byKey(const Key('mcp_server_management_back')));
      await _pumpFrames(tester);

      expect(find.byKey(const Key('connectors_tab_directory')), findsOneWidget);
      expect(client.catalogCalls, catalogBefore);
      expect(client.listServersCalls, listBefore);
      expect(client.inspectCalls, inspectBefore);
    });

    testWidgets('a real save refreshes only the affected server', (
      tester,
    ) async {
      client.preserveOtherServersOnSave = true;
      client.serverSnapshot = _snapshotFromConfigs([
        McpServerConfig(name: 'alpha', serverUrl: 'https://alpha.test/mcp'),
        McpServerConfig(name: 'beta', serverUrl: 'https://beta.test/mcp'),
      ]);
      await pumpTab(tester);
      final inspectBefore = client.inspectCalls;
      final catalogBefore = client.catalogCalls;
      final betaInspectsBefore = client.inspectedServers.where((name) => name == 'beta').length;

      await tester.tap(
        find.byKey(const Key('connectors_manage_custom_servers')),
      );
      await _pumpFrames(tester);
      expect(
        find.byKey(const Key('mcp_server_management_screen')),
        findsOneWidget,
      );
      expect(find.text('alpha'), findsOneWidget);
      await tester.tap(find.byType(Switch).first);
      await _pumpFrames(tester);
      await tester.tap(find.byKey(const Key('mcp_server_management_back')));
      await _pumpFrames(tester);

      expect(find.byKey(const Key('connectors_tab_directory')), findsOneWidget);
      expect(client.inspectedServers.last, 'alpha');
      expect(client.inspectCalls, inspectBefore + 1);
      expect(
        client.inspectedServers.where((name) => name == 'beta').length,
        betaInspectsBefore,
      );
      expect(client.catalogCalls, catalogBefore);
    });

    testWidgets('system back after a real save reports the mutation', (
      tester,
    ) async {
      client.preserveOtherServersOnSave = true;
      client.serverSnapshot = _snapshotFromConfigs([
        McpServerConfig(name: 'alpha', serverUrl: 'https://alpha.test/mcp'),
      ]);
      await pumpTab(tester);
      final listBefore = client.listServersCalls;
      final inspectBefore = client.inspectCalls;

      await tester.tap(
        find.byKey(const Key('connectors_manage_custom_servers')),
      );
      await _pumpFrames(tester);
      expect(
        find.byKey(const Key('mcp_server_management_screen')),
        findsOneWidget,
      );
      await tester.tap(find.byType(Switch).first);
      await _pumpFrames(tester);

      await tester.binding.handlePopRoute();
      await _pumpFrames(tester);

      expect(find.byKey(const Key('connectors_tab_directory')), findsOneWidget);
      expect(client.listServersCalls, greaterThan(listBefore));
      expect(client.inspectCalls, inspectBefore + 1);
    });

    testWidgets('a workspace tab threads its scope into the screens it opens', (
      tester,
    ) async {
      client.serverSnapshot = _serverSnapshot(serverName: 'alpha');
      await pumpTab(
        tester,
        // A wide surface keeps the Add screen's two-pane layout out of its
        // pre-existing narrow-pane overflow; this test asserts scope threading.
        size: const Size(1600, 1200),
        workspaceId: 'ws-1',
        workspaceName: 'Demo workspace',
      );

      // Every read resolves the workspace overlay.
      expect(client.lastCatalogWorkspaceId, 'ws-1');
      expect(client.lastServersWorkspaceId, 'ws-1');

      final listBefore = client.listServersCalls;
      await tester.tap(
        find.byKey(const Key('connectors_manage_custom_servers')),
      );
      await _pumpFrames(tester);

      final management = tester.widget<McpServerManagementScreen>(
        find.byType(McpServerManagementScreen),
      );
      expect(management.workspaceId, 'ws-1');
      expect(management.workspaceName, 'Demo workspace');
      // The tab's snapshot is already this workspace's projection, so opening
      // management does not read it again.
      expect(client.listServersCalls, listBefore);

      await tester.tap(find.byKey(const Key('mcp_server_management_back')));
      await _pumpFrames(tester);
      await tester.tap(find.byKey(const Key('connectors_add_custom_server')));
      await _pumpFrames(tester);

      final add = tester.widget<AddMcpServerScreen>(
        find.byType(AddMcpServerScreen),
      );
      expect(add.scope, McpConfigScope.workspace);
      expect(add.workspaceId, 'ws-1');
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
  String? description,
  List<String> scopes = const <String>[],
  List<String> grantedScopes = const <String>[],
  String? setupNote,
  Map<String, dynamic>? redirect,
  String? postConnect,
  int? rank,
}) => {
  'id': id,
  'name': id[0].toUpperCase() + id.substring(1),
  'description': description ?? 'Connector $id.',
  'category': category,
  if (rank != null) 'rank': rank,
  'transport': {'kind': 'streamable_http', 'url': 'https://$id.test/mcp'},
  'authorization': <String, dynamic>{
    if (authorization != null) ...authorization else 'kind': 'none',
    if (setupNote != null) 'setup_note': setupNote,
    if (redirect != null) 'redirect': redirect,
  },
  'connection_state': state,
  'connector_name': id,
  'tool_selection': toolSelection ?? const <String, dynamic>{},
  'tool_selection_source': 'all',
  'source': 'https://$id.test/docs',
  if (scopes.isNotEmpty) 'scopes': scopes,
  if (grantedScopes.isNotEmpty) 'granted_scopes': grantedScopes,
  if (postConnect != null) 'post_connect': postConnect,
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
  bool enabled = true,
}) {
  Map<String, dynamic> server(String name) => {
    'name': name,
    'source': 'global',
    'config': {
      'name': name,
      'url': 'https://$name.test/mcp',
      'transport': 'streamableHttp',
      'authType': 'none',
      if (!enabled) 'disabled': true,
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

McpRuntimeSnapshot _emptySnapshot() => McpRuntimeSnapshot.fromJson({
  'global': const {'scope': 'global', 'document': {'mcpServers': {}}, 'servers': []},
  'workspace': const {'scope': 'workspace', 'document': {'mcpServers': {}}, 'servers': []},
  'effective': const {'scope': 'effective', 'document': {'mcpServers': {}}, 'servers': []},
});

McpRuntimeSnapshot _snapshotFromConfigs(Iterable<McpServerConfig> configs) {
  final servers = [
    for (final config in configs)
      {
        'name': config.name,
        'source': 'global',
        'config': {
          'name': config.name,
          if (config.serverUrl.isNotEmpty) 'url': config.serverUrl,
          'transport': config.transport.name,
          if (!config.enabled) 'disabled': true,
          if (config.disabledTools.isNotEmpty) 'disabledTools': config.disabledTools,
        },
      },
  ];
  return McpRuntimeSnapshot.fromJson({
    'global': {'scope': 'global', 'document': {'mcpServers': {}}, 'servers': servers},
    'workspace': const {'scope': 'workspace', 'document': {'mcpServers': {}}, 'servers': []},
    'effective': {'scope': 'effective', 'document': {'mcpServers': {}}, 'servers': servers},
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
        'transport': const {
          'kind': 'streamable_http',
          'url': 'https://linear.test/mcp',
        },
        'authorization': const {'kind': 'oauth_dynamic_registration'},
        'connection_state': 'connected',
        'tool_selection': const <String, dynamic>{},
      },
      {
        'id': 'deepwiki',
        'name': 'DeepWiki',
        'description': 'Read public repository documentation.',
        'category': 'documentation',
        'transport': const {
          'kind': 'streamable_http',
          'url': 'https://deepwiki.test/mcp',
        },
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

  List<McpRuntimeTool> tools = _tools;
  bool failCatalog = false;
  Completer<void>? pendingCatalog;
  bool failInspection = false;
  bool preserveOtherServersOnSave = false;
  int catalogCalls = 0;
  int listServersCalls = 0;
  int inspectCalls = 0;
  int statusCalls = 0;
  String? lastCatalogWorkspaceId;
  String? lastServersWorkspaceId;
  final List<String> inspectedServers = [];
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
    lastCatalogWorkspaceId = workspaceId;
    await pendingCatalog?.future;
    if (failCatalog) throw StateError('catalog unavailable');
    return catalog;
  }

  @override
  Future<McpRuntimeSnapshot> listServers({
    DeviceConfig? device,
    String? workspaceId,
  }) async {
    listServersCalls++;
    lastServersWorkspaceId = workspaceId;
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
    inspectCalls++;
    inspectedServers.add(serverName);
    if (failInspection) throw StateError('server unreachable');
    return McpServerInspection(
      name: serverName,
      success: true,
      tools: tools,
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
    if (preserveOtherServersOnSave) {
      final others = serverSnapshot.effective.servers
          .where((entry) => entry.name != config.name)
          .map((entry) => entry.config);
      serverSnapshot = _snapshotFromConfigs([...others, config]);
    } else {
      serverSnapshot = _serverSnapshot(
        serverName: config.name,
        disabledTools: config.disabledTools,
        enabled: config.enabled,
      );
    }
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
    serverSnapshot = _emptySnapshot();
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
