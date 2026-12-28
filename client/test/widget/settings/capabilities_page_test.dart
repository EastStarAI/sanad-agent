import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:sanad_client/core/di/injection.dart';
import 'package:sanad_client/features/conversations/domain/models/device_workspace.dart';
import 'package:sanad_client/features/devices/data/device_command_client.dart';
import 'package:sanad_client/features/devices/data/device_connection_coordinator.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_cubit.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_state.dart';
import 'package:sanad_client/features/mcp/data/mcp_runtime_client.dart';
import 'package:sanad_client/features/mcp/domain/models/connector_catalog_models.dart';
import 'package:sanad_client/features/mcp/domain/models/mcp_runtime_models.dart';
import 'package:sanad_client/features/mcp/domain/models/mcp_server_config.dart';
import 'package:sanad_client/features/settings/data/device_settings_client.dart';
import 'package:sanad_client/features/settings/data/device_skills_client.dart';
import 'package:sanad_client/features/settings/data/tool_groups_client.dart';
import 'package:sanad_client/features/settings/presentation/screens/capabilities_route_surface.dart';
import 'package:sanad_client/features/settings/presentation/widgets/settings_navigation.dart';
import 'package:sanad_client/features/settings/presentation/widgets/settings_pages/capabilities_page.dart';
import 'package:sanad_client/features/settings/presentation/widgets/settings_pages/capabilities_tools_tab.dart';
import 'package:sanad_client/features/settings/presentation/widgets/settings_pages/skills_page.dart';
import 'package:sanad_client/infrastructure/local_tools/workspace_tool_runtime_context.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:toastification/toastification.dart';

import '../../helpers/fake_device_repository.dart';
import '../../mocks/mock_socket_service.dart';

/// Task 546d/546f — one capabilities page with Skills, Connectors, and Tools,
/// and daemon-derived tool groups with their switches.
void main() {
  late FakeSanadSocketService cloudSocket;
  late FakeSanadSocketService localSocket;
  late DeviceConnectionCoordinator coordinator;
  late _StubMcpClient mcpClient;
  late _StubSkillsClient skillsClient;
  late _StubToolGroupsClient groupsClient;
  late _StubDeviceSettingsClient settingsClient;
  late DeviceConfig device;

  setUp(() async {
    await getIt.reset();
    getIt.registerSingleton<WorkspaceToolRuntimeContext>(WorkspaceToolRuntimeContext());
    cloudSocket = FakeSanadSocketService();
    localSocket = FakeSanadSocketService()..setConnected(true);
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
    mcpClient = _StubMcpClient(coordinator);
    getIt.registerSingleton<McpRuntimeClient>(mcpClient);
    skillsClient = _StubSkillsClient(
      coordinator,
      const [
        DeviceSkillEntry(
          name: 'release-notes',
          origin: 'device',
          active: true,
          description: 'Drafts release notes.',
        ),
      ],
    );
    getIt.registerSingleton<DeviceSkillsClient>(skillsClient);
    groupsClient = _StubToolGroupsClient(coordinator);
    getIt.registerSingleton<ToolGroupsClient>(groupsClient);
    settingsClient = _StubDeviceSettingsClient(coordinator);
    getIt.registerSingleton<DeviceSettingsClient>(settingsClient);
  });

  tearDown(() async {
    await getIt.reset();
    coordinator.dispose();
    cloudSocket.dispose();
    localSocket.dispose();
  });

  group('removed destinations resolve to the capabilities page', () {
    test('a legacy section token opens the tab that owns its content', () {
      expect(resolveCapabilityTab(section: 'mcp'), CapabilityTab.connectors);
      expect(resolveCapabilityTab(section: 'connectors'), CapabilityTab.connectors);
      expect(resolveCapabilityTab(section: 'skills'), CapabilityTab.skills);
      expect(resolveCapabilityTab(section: 'tools'), CapabilityTab.tools);
      expect(resolveCapabilityTab(section: 'capabilities'), CapabilityTab.connectors);
      expect(
        resolveCapabilityTab(section: 'capabilities', tab: 'tools'),
        CapabilityTab.tools,
      );
      expect(resolveCapabilityTab(section: 'providers'), isNull);
      expect(resolveCapabilityTab(section: null), isNull);
    });

    test('the capability destinations no longer exist', () {
      final names = SettingsDestination.values.map((value) => value.name);
      expect(names, contains('capabilities'));
      expect(names, isNot(contains('mcp')));
      expect(names, isNot(contains('skills')));
    });
  });

  group('device navigation', () {
    testWidgets('holds no capabilities entry and no removed entry', (tester) async {
      tester.view.physicalSize = const Size(420, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final selected = <SettingsDestination>[];
      await tester.pumpWidget(
        _localized(
          SettingsNavigation(
            devices: const <DeviceConfig>[],
            activeDeviceId: device.id,
            selectedDevice: device,
            selectedDestination: SettingsDestination.capabilities,
            workspaces: const [],
            selectedWorkspaceId: null,
            showAllWorkspaces: false,
            onSelectPersonal: (_) {},
            onSelectDevice: (_) {},
            onSelectDeviceSection: selected.add,
            onSelectWorkspace: (_) {},
            onToggleWorkspaces: () {},
          ),
        ),
      );

      final l10n = await AppLocalizations.delegate.load(const Locale('en'));
      // Capabilities moved to the sidebar, so Settings no longer lists it.
      expect(find.byKey(const Key('nav_tile_capabilities')), findsNothing);
      expect(find.text(l10n.capabilities), findsNothing);
      expect(find.text(l10n.deviceSettings), findsOneWidget);
      expect(find.text('${device.name} Settings'), findsNothing);
      // The removed destinations keep no navigation entry of their own, so no
      // setting is reachable through two entries.
      expect(find.byKey(const Key('nav_tile_mcp_servers')), findsNothing);
      expect(find.byKey(const Key('nav_tile_mcp')), findsNothing);
      expect(find.byKey(const Key('nav_tile_skills')), findsNothing);

      await tester.tap(find.byKey(const Key('nav_tile_providers')));
      expect(selected, [SettingsDestination.providers]);
    });
  });

  group('capabilities page', () {
    testWidgets('hosts the three tabs and each renders its existing content', (tester) async {
      await _pumpPage(tester);

      expect(find.byKey(const Key('capabilities_tab_skills')), findsOneWidget);
      expect(find.byKey(const Key('capabilities_tab_connectors')), findsOneWidget);
      expect(find.byKey(const Key('capabilities_tab_tools')), findsOneWidget);

      // Skills opens first and renders the unchanged skills content.
      expect(find.text('release-notes'), findsOneWidget);
      expect(find.byKey(const Key('add-mcp-server')), findsNothing);

      await tester.tap(find.byKey(const Key('capabilities_tab_connectors')));
      await _pumpFrames(tester);
      // The Connectors tab opens on the unified list of catalog connectors and
      // custom servers, with the add action on the list header.
      expect(find.byKey(const Key('connectors_tab_directory')), findsOneWidget);
      expect(find.byKey(const Key('connectors_add_custom_server')), findsOneWidget);
      expect(find.byKey(const Key('add-mcp-server')), findsNothing);
      expect(find.text('demo-server'), findsWidgets);

      await tester.tap(find.byKey(const Key('capabilities_tab_tools')));
      await _pumpFrames(tester);
      expect(
        find.byKey(const Key('capabilities_tool_group_connector:demo-server')),
        findsOneWidget,
      );
      expect(find.byKey(const Key('capabilities_tool_group_core:computer_use')), findsOneWidget);
    });

    testWidgets('opens on the tab a removed destination owned', (tester) async {
      await _pumpPage(tester, initialTab: CapabilityTab.connectors);

      expect(find.byKey(const Key('connectors_tab_directory')), findsOneWidget);
      expect(find.text('release-notes'), findsNothing);
    });

    testWidgets('compact strip scrolls and pushes the group detail', (tester) async {
      await _pumpPage(
        tester,
        initialTab: CapabilityTab.tools,
        size: const Size(700, 1200),
      );

      final strip = tester.widget<TabBar>(find.byKey(const Key('capabilities_tab_strip')));
      expect(strip.isScrollable, isTrue, reason: 'a compact strip scrolls horizontally');

      await tester.tap(find.byKey(const Key('capabilities_tool_group_connector:demo-server')));
      await _pumpFrames(tester);

      // Detail is pushed as its own page instead of sitting beside the list: it
      // carries its own route chrome, which the side pane never has.
      expect(find.byKey(const Key('capabilities_tool_group_detail')), findsOneWidget);
      expect(find.byType(BackButton), findsOneWidget);

      // The pushed detail leaves through its own back action.
      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('capabilities_tool_group_detail')), findsNothing);
      expect(find.byType(BackButton), findsNothing);
      expect(find.byKey(const Key('capabilities_tool_groups')), findsOneWidget);
    });

    testWidgets('wide layout renders the group detail beside the list', (tester) async {
      await _pumpPage(
        tester,
        initialTab: CapabilityTab.tools,
        size: const Size(1200, 1200),
      );

      final strip = tester.widget<TabBar>(find.byKey(const Key('capabilities_tab_strip')));
      expect(strip.isScrollable, isFalse);

      final l10n = await AppLocalizations.delegate.load(const Locale('en'));
      expect(find.text(l10n.capabilitiesToolGroupSelectHint), findsOneWidget);

      await tester.tap(find.byKey(const Key('capabilities_tool_group_core:files')));
      await _pumpFrames(tester);

      expect(find.byKey(const Key('capabilities_tool_group_detail')), findsOneWidget);
      // The list stays mounted next to the detail pane, and the pane is not a
      // pushed page.
      expect(find.byKey(const Key('capabilities_tool_groups')), findsOneWidget);
      expect(find.byType(BackButton), findsNothing);
      expect(find.byKey(const Key('capabilities_open_connectors_btn')), findsNothing);
    });

    testWidgets('the connector detail hands off to the Connectors tab', (tester) async {
      await _pumpPage(
        tester,
        initialTab: CapabilityTab.tools,
        size: const Size(1200, 1200),
      );

      await tester.tap(find.byKey(const Key('capabilities_tool_group_connector:demo-server')));
      await _pumpFrames(tester);
      await tester.tap(find.byKey(const Key('capabilities_open_connectors_btn')));
      await _pumpFrames(tester);

      // One writable control per setting: the group detail forwards to the tab
      // that owns connector enablement instead of toggling it.
      expect(find.byKey(const Key('connectors_tab_directory')), findsOneWidget);
    });

    testWidgets('a host rebuild reuses the skills list instead of re-reading it', (tester) async {
      final hostKey = GlobalKey<_CapabilitiesHostState>();
      await _pumpHost(tester, hostKey: hostKey);

      expect(skillsClient.listCalls, 1);
      final buildsBefore = hostKey.currentState!.buildCount;

      hostKey.currentState!.rebuild();
      await tester.pump();

      expect(skillsClient.listCalls, 1);
      expect(hostKey.currentState!.buildCount, buildsBefore + 1);
      expect(find.text('release-notes'), findsOneWidget);
    });

    testWidgets('tab switches keep visited tabs alive and do not refetch', (tester) async {
      await _pumpPage(tester);

      expect(skillsClient.listCalls, 1);

      await tester.tap(find.byKey(const Key('capabilities_tab_connectors')));
      await _pumpFrames(tester);
      expect(mcpClient.listConnectorCatalogCalls, 1);
      expect(mcpClient.listServersCalls, 1);
      expect(mcpClient.inspectServerCalls, 1);

      await tester.tap(find.byKey(const Key('capabilities_tab_skills')));
      await _pumpFrames(tester);
      expect(skillsClient.listCalls, 1);
      expect(find.byKey(const Key('connectors_tab_directory')), findsNothing);

      await tester.tap(find.byKey(const Key('capabilities_tab_connectors')));
      await _pumpFrames(tester);
      expect(mcpClient.listConnectorCatalogCalls, 1);
      expect(mcpClient.listServersCalls, 1);
      expect(mcpClient.inspectServerCalls, 1);
      expect(find.byKey(const Key('connectors_tab_directory')), findsOneWidget);

      await tester.tap(find.byKey(const Key('capabilities_tab_tools')));
      await _pumpFrames(tester);
      // One read from Skills (its per-skill controls) and one from Tools.
      expect(groupsClient.listCalls, 2);
      expect(settingsClient.loadCalls, 1);
      expect(mcpClient.listServersCalls, 2);

      await tester.tap(find.byKey(const Key('capabilities_tab_skills')));
      await _pumpFrames(tester);
      expect(skillsClient.listCalls, 1);

      await tester.tap(find.byKey(const Key('capabilities_tab_tools')));
      await _pumpFrames(tester);
      // Revisiting Tools issues no third read: both tabs stayed alive.
      expect(groupsClient.listCalls, 2);
      expect(settingsClient.loadCalls, 1);
      expect(mcpClient.listServersCalls, 2);
    });

    testWidgets('a settled tab tap reports the new tab once', (tester) async {
      final hostKey = GlobalKey<_CapabilitiesHostState>();
      final reported = <CapabilityTab>[];
      await _pumpHost(tester, hostKey: hostKey, onTabChanged: reported.add);

      await tester.tap(find.byKey(const Key('capabilities_tab_connectors')));
      await _pumpFrames(tester);

      expect(find.byKey(const Key('connectors_tab_directory')), findsOneWidget);
      expect(reported, [CapabilityTab.connectors]);
    });

    testWidgets('an external initialTab change selects the new tab', (tester) async {
      final hostKey = GlobalKey<_CapabilitiesHostState>();
      await _pumpHost(tester, hostKey: hostKey);

      expect(find.text('release-notes'), findsOneWidget);

      hostKey.currentState!.setInitialTab(CapabilityTab.connectors);
      await _pumpFrames(tester);

      expect(find.byKey(const Key('connectors_tab_directory')), findsOneWidget);
      expect(find.text('release-notes'), findsNothing);
    });

    testWidgets('returning from custom-server management keeps Connectors and reloads nothing', (tester) async {
      mcpClient.serverSnapshot = McpRuntimeSnapshot.fromJson({
        'global': {
          'scope': 'global',
          'document': {'mcpServers': {}},
          'servers': [
            {
              'name': 'custom-one',
              'source': 'global',
              'config': {'name': 'custom-one', 'url': 'https://custom.test/mcp'},
            },
          ],
        },
        'workspace': const {'scope': 'workspace', 'document': {'mcpServers': {}}, 'servers': []},
        'effective': {
          'scope': 'effective',
          'document': {'mcpServers': {}},
          'servers': [
            {
              'name': 'custom-one',
              'source': 'global',
              'config': {'name': 'custom-one', 'url': 'https://custom.test/mcp'},
            },
          ],
        },
      });
      await _pumpPage(tester, initialTab: CapabilityTab.connectors);

      final catalogBefore = mcpClient.listConnectorCatalogCalls;
      final listBefore = mcpClient.listServersCalls;
      final inspectBefore = mcpClient.inspectServerCalls;

      await tester.tap(find.byKey(const Key('connectors_manage_custom_servers')));
      await _pumpFrames(tester);
      expect(find.byKey(const Key('mcp_server_management_screen')), findsOneWidget);

      await tester.tap(find.byKey(const Key('mcp_server_management_back')));
      await _pumpFrames(tester);

      expect(find.byKey(const Key('connectors_tab_directory')), findsOneWidget);
      expect(find.byKey(const Key('connectors_entry_custom-one')), findsOneWidget);
      final tabBar = tester.widget<TabBar>(find.byKey(const Key('capabilities_tab_strip')));
      expect(tabBar.controller?.index, CapabilityTab.connectors.index);
      expect(mcpClient.listConnectorCatalogCalls, catalogBefore);
      expect(mcpClient.listServersCalls, listBefore);
      expect(mcpClient.inspectServerCalls, inspectBefore);
    });

    testWidgets('SkillsPage reloads only when its device or workspace scope changes', (
      tester,
    ) async {
      const workspaceA = DeviceWorkspace(id: 'ws-1', name: 'A', path: '/a');
      const workspaceB = DeviceWorkspace(id: 'ws-2', name: 'B', path: '/b');
      final otherDevice = DeviceConfig(
        id: 'agent-2',
        name: 'Other device',
        hardwareId: 'device-2',
        isOnline: true,
      );

      await tester.pumpWidget(
        _localized(SkillsPage(device: device, workspaceId: workspaceA.id)),
      );
      await _pumpFrames(tester);
      expect(skillsClient.listCalls, 1);

      await tester.pumpWidget(
        _localized(SkillsPage(device: device, workspaceId: workspaceA.id)),
      );
      await _pumpFrames(tester);
      expect(skillsClient.listCalls, 1);

      await tester.pumpWidget(
        _localized(SkillsPage(device: device, workspaceId: workspaceB.id)),
      );
      await _pumpFrames(tester);
      expect(skillsClient.listCalls, 2);

      await tester.pumpWidget(
        _localized(SkillsPage(device: otherDevice, workspaceId: workspaceB.id)),
      );
      await _pumpFrames(tester);
      expect(skillsClient.listCalls, 3);
    });
  });

  group('core tool groups', () {
    testWidgets('render the daemon groups with their counts and no row switch', (tester) async {
      await _pumpPage(
        tester,
        initialTab: CapabilityTab.tools,
        size: const Size(1200, 1200),
      );

      final l10n = await AppLocalizations.delegate.load(const Locale('en'));
      expect(find.text(l10n.capabilitiesToolGroupsAgent), findsOneWidget);
      expect(find.byKey(const Key('capabilities_tool_group_core:files')), findsOneWidget);
      expect(find.byKey(const Key('capabilities_tool_group_core:shell')), findsOneWidget);
      expect(find.byKey(const Key('capabilities_tool_group_core:web_search')), findsOneWidget);
      expect(find.byKey(const Key('capabilities_tool_group_core:computer_use')), findsOneWidget);
      // Counts are the daemon's, not a client-side inventory.
      expect(find.text(l10n.capabilitiesToolGroupToolCount(6)), findsWidgets);
      // The list states the scope its stored set belongs to.
      expect(find.byKey(const Key('capabilities_tool_groups_scope')), findsOneWidget);
      expect(find.text(l10n.capabilitiesToolGroupsWorkspace('Demo workspace')), findsOneWidget);
      // A row states the value; the writable control lives in the detail, so the
      // list itself never offers a second one.
      expect(find.byType(Switch), findsNothing);
    });

    testWidgets('an all-together row shows its count beside the one-switch note', (
      tester,
    ) async {
      groupsClient.extraGroups = const [
        ToolGroupEntry(
          id: 'discovery',
          toolCount: 3,
          enabled: true,
          kind: ToolGroupControlKind.allTogether,
          tools: [
            ToolGroupMemberEntry(
              id: 'tool_search',
              enabled: true,
              globalEnabled: true,
              workspaceEnabled: true,
              locked: false,
              editable: false,
            ),
          ],
        ),
      ];
      await _pumpToolsTab(tester, device);

      final l10n = await AppLocalizations.delegate.load(const Locale('en'));
      expect(
        find.byKey(const Key('capabilities_tool_group_core:discovery')),
        findsOneWidget,
      );
      // The row carries both facts: the family size and that it is one switch.
      expect(
        find.text(l10n.capabilitiesToolGroupToolCountOneSwitch(3)),
        findsOneWidget,
      );
      expect(find.text(l10n.capabilitiesToolGroupOneSwitch), findsNothing);

      await tester.tap(
        find.byKey(const Key('capabilities_tool_group_core:discovery')),
      );
      await _pumpFrames(tester);
      // The detail still explains the all-together control plainly.
      expect(
        find.text(l10n.capabilitiesToolGroupAllTogetherNote),
        findsOneWidget,
      );
    });

    testWidgets('the background group row localizes its copy, icon, and switch', (
      tester,
    ) async {
      groupsClient.extraGroups = const [
        ToolGroupEntry(
          id: 'background_tasks',
          toolCount: 1,
          enabled: true,
          kind: ToolGroupControlKind.allTogether,
          copyKey: 'tool_group.background_tasks',
          title: 'Agent fallback title',
          description: 'Agent fallback description',
          tools: [
            ToolGroupMemberEntry(
              id: 'background_task',
              enabled: true,
              globalEnabled: true,
              workspaceEnabled: true,
              locked: false,
              editable: false,
            ),
          ],
        ),
      ];
      await _pumpToolsTab(tester, device);

      final row = find.byKey(
        const Key('capabilities_tool_group_core:background_tasks'),
      );
      expect(row, findsOneWidget);
      expect(
        find.descendant(
          of: row,
          matching: find.text('Background tasks'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: row,
          matching: find.byIcon(Icons.layers_outlined),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: row,
          matching: find.text('1 tool · one switch'),
        ),
        findsOneWidget,
      );

      await tester.tap(row);
      await _pumpFrames(tester);
      expect(
        find.text(
          'Let the agent run tasks in the background and keep working while they finish.',
        ),
        findsOneWidget,
      );

      await tester.tap(
        find.byKey(const Key('capabilities_tool_group_switch_core:background_tasks')),
      );
      await _pumpFrames(tester);
      expect(groupsClient.lastWrittenGroupId, 'background_tasks');
      expect(groupsClient.lastWriteScope, ToolControlScope.workspace);
      expect(groupsClient.writtenValues, contains(false));
    });

    testWidgets('an empty group is not a row', (tester) async {
      groupsClient.extraGroups = const [
        ToolGroupEntry(id: 'other', toolCount: 0, enabled: true),
      ];
      await _pumpToolsTab(tester, device);

      expect(
        find.byKey(const Key('capabilities_tool_group_core:other')),
        findsNothing,
      );
    });

    testWidgets('an other group with a member is a row', (tester) async {
      groupsClient.extraGroups = const [
        ToolGroupEntry(
          id: 'other',
          toolCount: 1,
          enabled: true,
          tools: [
            ToolGroupMemberEntry(
              id: 'unplaced_tool',
              enabled: true,
              globalEnabled: true,
              workspaceEnabled: true,
              locked: false,
              editable: true,
            ),
          ],
        ),
      ];
      await _pumpToolsTab(tester, device);

      final l10n = await AppLocalizations.delegate.load(const Locale('en'));
      expect(
        find.byKey(const Key('capabilities_tool_group_core:other')),
        findsOneWidget,
      );
      expect(find.text(l10n.capabilitiesToolGroupToolCount(1)), findsWidgets);
    });

    testWidgets('read the workspace they are opened for', (tester) async {
      await _pumpToolsTab(tester, device, workspaceId: 'ws-1');
      expect(groupsClient.lastWorkspaceId, 'ws-1');
      expect(mcpClient.lastServersWorkspaceId, 'ws-1');
      expect(mcpClient.listServersCalls, 1);
      expect(
        find.byKey(const Key('capabilities_tool_group_connector:demo-server')),
        findsOneWidget,
      );

      mcpClient.serverSnapshot = _snapshot(name: 'ws-two-server');
      await _pumpToolsTab(tester, device, workspaceId: 'ws-2');
      expect(groupsClient.lastWorkspaceId, 'ws-2');
      expect(mcpClient.lastServersWorkspaceId, 'ws-2');
      expect(mcpClient.listServersCalls, 2);
      // Each workspace reads its own set: the second read is not served from the
      // first workspace's projection, and the connector snapshot follows it.
      expect(groupsClient.listCalls, greaterThanOrEqualTo(2));
      expect(
        find.byKey(const Key('capabilities_tool_group_connector:ws-two-server')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('capabilities_tool_group_connector:demo-server')),
        findsNothing,
      );
    });

    testWidgets('a switch writes, moves first, and reverts when the Agent rejects it', (tester) async {
      await _pumpPage(
        tester,
        initialTab: CapabilityTab.tools,
        size: const Size(1200, 1200),
      );

      await tester.tap(find.byKey(const Key('capabilities_tool_group_core:shell')));
      await _pumpFrames(tester);

      final switchFinder = find.byKey(const Key('capabilities_tool_group_switch_core:shell'));
      expect(switchFinder, findsOneWidget);
      expect(tester.widget<SwitchListTile>(switchFinder).value, isTrue);

      groupsClient.failWrites = true;
      groupsClient.writeDelay = const Duration(milliseconds: 100);
      await tester.tap(switchFinder);
      await tester.pump(const Duration(milliseconds: 10));
      // Optimistic: the row moves before the Agent answers.
      expect(tester.widget<SwitchListTile>(switchFinder).value, isFalse);

      await _pumpFrames(tester);
      // Reverted: the stored set is the only authority.
      expect(tester.widget<SwitchListTile>(switchFinder).value, isTrue);
      expect(groupsClient.writeCalls, 1);
      expect(groupsClient.lastWrittenGroupId, 'shell');
      // Let the failure toast drain so no timer outlives the test.
      await tester.pump(const Duration(seconds: 8));
      await tester.pumpAndSettle();
    });

    testWidgets('bulk actions reuse the single toggle path', (tester) async {
      await _pumpPage(
        tester,
        initialTab: CapabilityTab.tools,
        size: const Size(1200, 1200),
      );

      await tester.tap(find.byKey(const Key('capabilities_tool_groups_disable_all')));
      await _pumpFrames(tester);

      // One write per group, all through the same single-toggle path.
      expect(groupsClient.writeCalls, 4);
      expect(groupsClient.writtenGroupIds, ['files', 'shell', 'web_search', 'computer_use']);
      expect(groupsClient.writtenValues.every((value) => value == false), isTrue);

      await tester.tap(find.byKey(const Key('capabilities_tool_groups_enable_all')));
      await _pumpFrames(tester);
      expect(groupsClient.writeCalls, 8);
      expect(groupsClient.writtenValues.skip(4).every((value) => value == true), isTrue);
    });

    testWidgets('a bulk action never overlaps a write or a single toggle', (tester) async {
      await _pumpPage(
        tester,
        initialTab: CapabilityTab.tools,
        size: const Size(1200, 1200),
      );
      groupsClient.writeDelay = const Duration(milliseconds: 30);

      // Mount one group's switch, so the single-toggle path is reachable.
      await tester.tap(find.byKey(const Key('capabilities_tool_group_core:shell')));
      await _pumpFrames(tester);
      final switchFinder = find.byKey(
        const Key('capabilities_tool_group_switch_core:shell'),
      );
      expect(tester.widget<SwitchListTile>(switchFinder).onChanged, isNotNull);

      await tester.tap(find.byKey(const Key('capabilities_tool_groups_disable_all')));
      await tester.pump(const Duration(milliseconds: 5));

      // While the bulk write runs, the single-toggle path is closed.
      expect(tester.widget<SwitchListTile>(switchFinder).onChanged, isNull);

      await _pumpFrames(tester);

      expect(groupsClient.writeCalls, 4);
      // Every write waited for the previous one: the queue is the only writer, so
      // a bulk action cannot race the single-toggle path over one document.
      expect(groupsClient.maxConcurrentWrites, 1);
      expect(tester.widget<SwitchListTile>(switchFinder).onChanged, isNotNull);
    });

    testWidgets('global scope reads and writes the device baseline', (
      tester,
    ) async {
      await _pumpPage(
        tester,
        initialTab: CapabilityTab.tools,
        size: const Size(1200, 1200),
        scope: ToolControlScope.global,
      );

      expect(groupsClient.lastScope, ToolControlScope.global);
      final l10n = await AppLocalizations.delegate.load(const Locale('en'));
      expect(
        find.text(l10n.capabilitiesToolGroupsGlobalScope),
        findsOneWidget,
      );

      await tester.tap(
        find.byKey(const Key('capabilities_tool_group_core:shell')),
      );
      await _pumpFrames(tester);
      await tester.tap(
        find.byKey(const Key('capabilities_tool_group_switch_core:shell')),
      );
      await _pumpFrames(tester);

      // The device baseline is the document this surface wrote, not a workspace.
      expect(groupsClient.lastWriteScope, ToolControlScope.global);
    });

    testWidgets('a group the baseline switched off is locked in a workspace', (
      tester,
    ) async {
      groupsClient.lockedGroups.add('shell');
      await _pumpPage(
        tester,
        initialTab: CapabilityTab.tools,
        size: const Size(1200, 1200),
      );

      await tester.tap(
        find.byKey(const Key('capabilities_tool_group_core:shell')),
      );
      await _pumpFrames(tester);

      final switchFinder = find.byKey(
        const Key('capabilities_tool_group_switch_core:shell'),
      );
      // A workspace can only take capability away: the baseline owns the "on".
      expect(tester.widget<SwitchListTile>(switchFinder).onChanged, isNull);
      expect(
        find.byKey(const Key('capabilities_tool_group_locked_note')),
        findsOneWidget,
      );
    });

    testWidgets('skills report availability and lock a globally disabled skill', (
      tester,
    ) async {
      skillsClient.entries = const [
        DeviceSkillEntry(
          name: 'release-notes',
          origin: 'device',
          active: true,
          available: false,
        ),
      ];
      groupsClient.skillControls = const [
        ToolGroupSkillEntry(
          id: 'release-notes',
          enabled: false,
          globalEnabled: false,
          workspaceEnabled: true,
          locked: true,
        ),
      ];

      await tester.pumpWidget(
        _localized(SkillsPage(device: device, workspaceId: 'ws-1')),
      );
      await _pumpFrames(tester);

      final l10n = await AppLocalizations.delegate.load(const Locale('en'));
      // Availability is the effective answer the inventory already reports.
      expect(find.text(l10n.skillsUnavailable), findsOneWidget);
      final switchFinder = find.byKey(const Key('skill_switch_release-notes'));
      expect(tester.widget<Switch>(switchFinder).onChanged, isNull);
    });
  });

  group('computer use', () {
    testWidgets('has one writable control beside its permission state and grant action', (tester) async {
      await _pumpPage(
        tester,
        initialTab: CapabilityTab.tools,
        size: const Size(1200, 1200),
      );

      await tester.tap(find.byKey(const Key('capabilities_tool_group_core:computer_use')));
      await _pumpFrames(tester);

      // The group detail owns the only switch, and it is the computer-use one.
      expect(find.byType(Switch), findsOneWidget);
      expect(
        find.byKey(const Key('capabilities_tool_group_switch_core:computer_use')),
        findsOneWidget,
      );
      expect(find.byKey(const Key('capabilities_computer_use_access')), findsOneWidget);

      final l10n = await AppLocalizations.delegate.load(const Locale('en'));
      expect(find.text(l10n.capabilitiesComputerUseAccessRequired), findsOneWidget);

      // The grant action reports OS permission state; it is not a second switch.
      await tester.tap(find.byKey(const Key('capabilities_computer_use_grant')));
      await _pumpFrames(tester);

      expect(settingsClient.permissionRequests, 1);
      expect(settingsClient.lastUpdate, {'computer_use_enabled': true});
      expect(find.byType(Switch), findsOneWidget);
    });
  });

  group('tools tab loading state', () {
    testWidgets('a pending read paints a modest strip, not a filled surface', (tester) async {
      final pending = Completer<ToolGroupSnapshot>();
      groupsClient.pendingRead = pending;

      await _pumpToolsTab(tester, device);

      final indicator = find.byType(LinearProgressIndicator);
      expect(indicator, findsOneWidget);
      final size = tester.getSize(indicator);
      // The loading state is a strip at the top of the body, the way the other
      // Settings pages state one; it never paints the whole surface.
      expect(
        size.height,
        lessThanOrEqualTo(8),
        reason: 'the pending Tools tab body was ${size.height}px tall',
      );
      expect(size.width, greaterThan(0));
      // Nothing is claimed as current before the answer lands.
      expect(find.byKey(const Key('capabilities_tool_group_core:shell')), findsNothing);

      groupsClient.pendingRead = null;
      pending.complete(groupsClient._projection());
      await _pumpFrames(tester);

      expect(find.byKey(const Key('capabilities_tool_group_core:shell')), findsOneWidget);
      expect(find.byType(LinearProgressIndicator), findsNothing);
    });
  });

  group('tools tab device scope', () {
    testWidgets('an offline device reads nothing and a reconnected one refreshes', (tester) async {
      final offline = DeviceConfig(
        id: 'agent-1',
        name: 'Test device',
        hardwareId: 'device-1',
        isOnline: false,
      );

      await _pumpToolsTab(tester, offline);

      final l10n = await AppLocalizations.delegate.load(const Locale('en'));
      expect(find.text(l10n.capabilitiesToolsOffline), findsOneWidget);
      expect(mcpClient.listServersCalls, 0);
      expect(groupsClient.listCalls, 0);

      await _pumpToolsTab(tester, offline.copyWith(isOnline: true));

      expect(mcpClient.listServersCalls, 1);
      expect(groupsClient.listCalls, 1);
      expect(
        find.byKey(const Key('capabilities_tool_group_connector:demo-server')),
        findsOneWidget,
      );
    });
  });

  group('tools tab scope-aware writes', () {
    testWidgets('a skill member writes the skill key, not a tool key', (
      tester,
    ) async {
      groupsClient.skillMembers = const [
        ToolGroupMemberEntry(
          id: 'graphify',
          kind: ToolGroupMemberKind.skill,
          enabled: true,
          globalEnabled: true,
          workspaceEnabled: true,
          locked: false,
          editable: true,
        ),
      ];
      await _pumpToolsTab(tester, device);

      await tester.tap(
        find.byKey(const Key('capabilities_tool_group_core:skills')),
      );
      await _pumpFrames(tester);
      await tester.tap(
        find.byKey(
          const Key('capabilities_tool_member_switch_core:skills_graphify'),
        ),
      );
      await _pumpFrames(tester);

      expect(groupsClient.lastWrittenGroupId, 'skills');
      expect(groupsClient.lastWrittenSkillId, 'graphify');
      expect(groupsClient.lastWrittenToolId, isNull);
    });

    testWidgets('a global connector switch moves before the write lands', (
      tester,
    ) async {
      groupsClient.connectorControls = const [
        ToolGroupConnectorEntry(
          id: 'connector:demo-server',
          name: 'demo-server',
          enabled: true,
          globalEnabled: true,
          workspaceEnabled: true,
          locked: false,
        ),
      ];
      groupsClient.writeDelay = const Duration(milliseconds: 200);
      await _pumpPage(
        tester,
        initialTab: CapabilityTab.tools,
        size: const Size(1200, 1200),
        scope: ToolControlScope.global,
      );

      await tester.tap(
        find.byKey(const Key('capabilities_tool_group_connector:demo-server')),
      );
      await _pumpFrames(tester);
      final switchKey = const Key(
        'capabilities_tool_group_switch_connector:demo-server',
      );
      expect(tester.widget<SwitchListTile>(find.byKey(switchKey)).value, isTrue);

      await tester.tap(find.byKey(switchKey));
      await tester.pump();
      // The baseline switch moved optimistically: the Agent has not answered.
      expect(
        tester.widget<SwitchListTile>(find.byKey(switchKey)).value,
        isFalse,
      );

      await tester.pump(const Duration(milliseconds: 300));
      await _pumpFrames(tester);
      expect(groupsClient.lastWriteScope, ToolControlScope.global);
      expect(groupsClient.lastWrittenConnectorId, 'demo-server');
    });

    testWidgets('a connector detail lists its tools with one switch each', (
      tester,
    ) async {
      groupsClient.connectorControls = const [
        ToolGroupConnectorEntry(
          id: 'connector:demo-server',
          name: 'demo-server',
          enabled: true,
          globalEnabled: true,
          workspaceEnabled: true,
          locked: false,
          toolsKnown: true,
          tools: [
            ToolGroupMemberEntry(
              id: 'hello',
              enabled: true,
              globalEnabled: true,
              workspaceEnabled: true,
              locked: false,
              editable: true,
            ),
            ToolGroupMemberEntry(
              id: 'excluded',
              enabled: false,
              globalEnabled: false,
              workspaceEnabled: true,
              locked: true,
              editable: false,
            ),
          ],
        ),
      ];
      await _pumpPage(
        tester,
        initialTab: CapabilityTab.tools,
        size: const Size(1200, 1200),
      );

      await tester.tap(
        find.byKey(const Key('capabilities_tool_group_connector:demo-server')),
      );
      await _pumpFrames(tester);

      final hello = find.byKey(
        const Key('capabilities_tool_member_switch_connector:demo-server_hello'),
      );
      final excluded = find.byKey(
        const Key(
          'capabilities_tool_member_switch_connector:demo-server_excluded',
        ),
      );
      expect(hello, findsOneWidget);
      expect(excluded, findsOneWidget);
      // The connector configuration excludes `excluded`: this surface never
      // offers a switch for it.
      expect(tester.widget<SwitchListTile>(excluded).onChanged, isNull);

      await tester.tap(hello);
      await _pumpFrames(tester);
      expect(groupsClient.lastWrittenGroupId, 'connector:demo-server');
      expect(groupsClient.lastWrittenConnectorId, 'demo-server');
      expect(groupsClient.lastWrittenToolId, 'hello');
    });

    testWidgets('a failed connector inspection keeps known tools', (
      tester,
    ) async {
      mcpClient.failInspection = true;
      groupsClient.connectorControls = const [
        ToolGroupConnectorEntry(
          id: 'connector:demo-server',
          name: 'demo-server',
          enabled: true,
          globalEnabled: true,
          workspaceEnabled: true,
          locked: false,
          toolsKnown: false,
          tools: [
            ToolGroupMemberEntry(
              id: 'hello',
              enabled: true,
              globalEnabled: true,
              workspaceEnabled: true,
              locked: false,
              editable: true,
            ),
          ],
        ),
      ];
      await _pumpPage(
        tester,
        initialTab: CapabilityTab.tools,
        size: const Size(1200, 1200),
      );

      await tester.tap(
        find.byKey(const Key('capabilities_tool_group_connector:demo-server')),
      );
      await _pumpFrames(tester);

      // The lazy inspection ran once, failed, and the section kept the tools it
      // already knew instead of clearing them.
      expect(mcpClient.inspectServerCalls, 1);
      expect(
        find.byKey(const Key('capabilities_connector_tools_error')),
        findsOneWidget,
      );
      final hello = find.byKey(
        const Key(
          'capabilities_tool_member_switch_connector:demo-server_hello',
        ),
      );
      expect(hello, findsOneWidget);
      // A failed inspection disables writes: the inventory is not confirmed.
      expect(tester.widget<SwitchListTile>(hello).onChanged, isNull);
      final master = find.byKey(
        const Key('capabilities_tool_group_switch_connector:demo-server'),
      );
      expect(master, findsOneWidget);
      expect(tester.widget<SwitchListTile>(master).onChanged, isNull);
      // The master control and its handoff stay visible beside the note.
      expect(
        find.byKey(const Key('capabilities_open_connectors_btn')),
        findsOneWidget,
      );
    });

    testWidgets('a connector tool locked by the global baseline offers no write', (
      tester,
    ) async {
      groupsClient.connectorControls = const [
        ToolGroupConnectorEntry(
          id: 'connector:demo-server',
          name: 'demo-server',
          enabled: false,
          globalEnabled: false,
          workspaceEnabled: true,
          locked: true,
          toolsKnown: true,
          tools: [
            ToolGroupMemberEntry(
              id: 'hello',
              enabled: false,
              globalEnabled: false,
              workspaceEnabled: true,
              locked: true,
              editable: true,
            ),
          ],
        ),
      ];
      await _pumpPage(
        tester,
        initialTab: CapabilityTab.tools,
        size: const Size(1200, 1200),
      );

      await tester.tap(
        find.byKey(const Key('capabilities_tool_group_connector:demo-server')),
      );
      await _pumpFrames(tester);

      final master = find.byKey(
        const Key('capabilities_tool_group_switch_connector:demo-server'),
      );
      final hello = find.byKey(
        const Key('capabilities_tool_member_switch_connector:demo-server_hello'),
      );
      expect(tester.widget<SwitchListTile>(master).onChanged, isNull);
      expect(tester.widget<SwitchListTile>(hello).onChanged, isNull);
      expect(tester.widget<SwitchListTile>(hello).value, isFalse);
      expect(
        find.byKey(const Key('capabilities_tool_group_locked_note')),
        findsOneWidget,
      );
    });

    testWidgets('a connector inspection error clears when the workspace changes', (
      tester,
    ) async {
      mcpClient.failInspection = true;
      groupsClient.connectorControls = const [
        ToolGroupConnectorEntry(
          id: 'connector:demo-server',
          name: 'demo-server',
          enabled: true,
          globalEnabled: true,
          workspaceEnabled: true,
          locked: false,
          toolsKnown: false,
          tools: [
            ToolGroupMemberEntry(
              id: 'hello',
              enabled: true,
              globalEnabled: true,
              workspaceEnabled: true,
              locked: false,
              editable: true,
            ),
          ],
        ),
      ];
      await _pumpToolsTab(tester, device, workspaceId: 'ws-1');
      await tester.tap(
        find.byKey(const Key('capabilities_tool_group_connector:demo-server')),
      );
      await _pumpFrames(tester);
      expect(
        find.byKey(const Key('capabilities_connector_tools_error')),
        findsOneWidget,
      );

      // The same connector is already known in the next workspace: no new
      // failure can explain a note left over from the previous one.
      mcpClient.failInspection = false;
      groupsClient.connectorControls = const [
        ToolGroupConnectorEntry(
          id: 'connector:demo-server',
          name: 'demo-server',
          enabled: true,
          globalEnabled: true,
          workspaceEnabled: true,
          locked: false,
          toolsKnown: true,
          tools: [
            ToolGroupMemberEntry(
              id: 'hello',
              enabled: true,
              globalEnabled: true,
              workspaceEnabled: true,
              locked: false,
              editable: true,
            ),
          ],
        ),
      ];
      await _pumpToolsTab(tester, device, workspaceId: 'ws-2');
      await tester.tap(
        find.byKey(const Key('capabilities_tool_group_connector:demo-server')),
      );
      await _pumpFrames(tester);
      expect(
        find.byKey(const Key('capabilities_connector_tools_error')),
        findsNothing,
      );
      expect(mcpClient.inspectServerCalls, 1);
    });

    testWidgets('a failed connector inspection never disables a same-named agent group', (
      tester,
    ) async {
      mcpClient.failInspection = true;
      mcpClient.serverSnapshot = _snapshot(name: 'shell');
      groupsClient.connectorControls = const [
        ToolGroupConnectorEntry(
          id: 'connector:shell',
          name: 'shell',
          enabled: true,
          globalEnabled: true,
          workspaceEnabled: true,
          locked: false,
          toolsKnown: false,
          tools: [
            ToolGroupMemberEntry(
              id: 'run',
              enabled: true,
              globalEnabled: true,
              workspaceEnabled: true,
              locked: false,
              editable: true,
            ),
          ],
        ),
      ];
      await _pumpPage(
        tester,
        initialTab: CapabilityTab.tools,
        size: const Size(1200, 1200),
      );

      await tester.tap(
        find.byKey(const Key('capabilities_tool_group_connector:shell')),
      );
      await _pumpFrames(tester);
      expect(
        find.byKey(const Key('capabilities_connector_tools_error')),
        findsOneWidget,
      );
      final connectorMaster = find.byKey(
        const Key('capabilities_tool_group_switch_connector:shell'),
      );
      expect(tester.widget<SwitchListTile>(connectorMaster).onChanged, isNull);

      // The agent group with the same name keeps its own writable switch.
      await tester.tap(
        find.byKey(const Key('capabilities_tool_group_core:shell')),
      );
      await _pumpFrames(tester);
      final agentMaster = find.byKey(
        const Key('capabilities_tool_group_switch_core:shell'),
      );
      expect(agentMaster, findsOneWidget);
      expect(tester.widget<SwitchListTile>(agentMaster).onChanged, isNotNull);
      expect(
        find.byKey(const Key('capabilities_connector_tools_error')),
        findsNothing,
      );
    });

    testWidgets('a rejected connector tool write reverts its switch', (
      tester,
    ) async {
      groupsClient.failWrites = true;
      groupsClient.writeDelay = const Duration(milliseconds: 200);
      groupsClient.connectorControls = const [
        ToolGroupConnectorEntry(
          id: 'connector:demo-server',
          name: 'demo-server',
          enabled: true,
          globalEnabled: true,
          workspaceEnabled: true,
          locked: false,
          toolsKnown: true,
          tools: [
            ToolGroupMemberEntry(
              id: 'hello',
              enabled: true,
              globalEnabled: true,
              workspaceEnabled: true,
              locked: false,
              editable: true,
            ),
          ],
        ),
      ];
      await _pumpPage(
        tester,
        initialTab: CapabilityTab.tools,
        size: const Size(1200, 1200),
      );

      await tester.tap(
        find.byKey(const Key('capabilities_tool_group_connector:demo-server')),
      );
      await _pumpFrames(tester);
      final hello = find.byKey(
        const Key('capabilities_tool_member_switch_connector:demo-server_hello'),
      );

      await tester.tap(hello);
      await tester.pump();
      // Optimistic: the switch moved before the Agent answered.
      expect(tester.widget<SwitchListTile>(hello).value, isFalse);

      await tester.pump(const Duration(milliseconds: 300));
      await _pumpFrames(tester);
      // The refusal restored the previous value.
      expect(tester.widget<SwitchListTile>(hello).value, isTrue);
      expect(groupsClient.writeCalls, 1);
      // Let the failure toast drain so no timer outlives the test.
      await tester.pump(const Duration(seconds: 8));
      await tester.pumpAndSettle();
    });

    testWidgets('an unreadable device document explains its switches', (
      tester,
    ) async {
      groupsClient.failClosed = true;
      final l10n = await AppLocalizations.delegate.load(const Locale('en'));

      await _pumpToolsTab(
        tester,
        device,
        workspaceId: null,
        scope: ToolControlScope.global,
      );
      expect(find.text(l10n.capabilitiesToolGroupNewerAgent), findsOneWidget);

      await tester.pumpWidget(_localized(SkillsPage(device: device)));
      await _pumpFrames(tester);
      expect(find.text(l10n.capabilitiesToolGroupNewerAgent), findsOneWidget);
    });
  });
  group('capabilities route surface', () {
    testWidgets('opens on Connectors and leaves a gap under the tab strip', (
      tester,
    ) async {
      final deviceCubit = TestDeviceCubit(
        socketService: localSocket,
        agentRepository: FakeDeviceRepository()
          ..seedAgents([device], activeAgentId: device.id),
        agentClientRegistry: FakeDeviceClientRegistry(),
      )..emitState(DeviceActive(activeAgent: device, agents: [device]));
      addTearDown(deviceCubit.close);

      tester.view.physicalSize = const Size(1200, 1200);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        Provider<McpRuntimeClient>.value(
          value: mcpClient,
          child: BlocProvider<DeviceCubit>.value(
            value: deviceCubit,
            child: ToastificationWrapper(
              child: MaterialApp(
                localizationsDelegates: AppLocalizations.localizationsDelegates,
                supportedLocales: const [Locale('en'), Locale('ar')],
                home: Scaffold(
                  body: CapabilitiesRouteSurface(deviceId: device.id),
                ),
              ),
            ),
          ),
        ),
      );
      await _pumpFrames(tester);

      final tabStrip = find.byKey(const Key('capabilities_tab_strip'));
      expect(tabStrip, findsOneWidget);
      expect(
        tester.widget<TabBar>(tabStrip).controller!.index,
        CapabilityTab.connectors.index,
      );

      final search = find.byKey(const Key('connectors_search'));
      expect(search, findsOneWidget);
      expect(
        tester.getTopLeft(search).dy - tester.getBottomLeft(tabStrip).dy,
        greaterThanOrEqualTo(12),
      );
    });
  });
}

Widget _localized(Widget child) => MaterialApp(
  localizationsDelegates: AppLocalizations.localizationsDelegates,
  supportedLocales: const [Locale('en'), Locale('ar')],
  home: Scaffold(body: child),
);

class _CapabilitiesHost extends StatefulWidget {
  const _CapabilitiesHost({
    super.key,
    required this.device,
    this.onTabChanged,
  });

  final DeviceConfig device;
  final ValueChanged<CapabilityTab>? onTabChanged;

  @override
  State<_CapabilitiesHost> createState() => _CapabilitiesHostState();
}

class _CapabilitiesHostState extends State<_CapabilitiesHost> {
  int buildCount = 0;
  CapabilityTab _initialTab = CapabilityTab.skills;

  void rebuild() => setState(() {});

  void setInitialTab(CapabilityTab tab) => setState(() => _initialTab = tab);

  @override
  Widget build(BuildContext context) {
    buildCount++;
    return CapabilitiesPage(
      device: widget.device,
      initialTab: _initialTab,
      workspaceId: 'ws-1',
      workspaceName: 'Demo workspace',
      onTabChanged: widget.onTabChanged,
    );
  }
}

Future<void> _pumpHost(
  WidgetTester tester, {
  required GlobalKey<_CapabilitiesHostState> hostKey,
  ValueChanged<CapabilityTab>? onTabChanged,
}) async {
  tester.view.physicalSize = const Size(1200, 1200);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);

  final device = DeviceConfig(
    id: 'agent-1',
    name: 'Test device',
    hardwareId: 'device-1',
    isOnline: true,
  );
  await tester.pumpWidget(
    Provider<McpRuntimeClient>.value(
      value: getIt<McpRuntimeClient>(),
      child: ToastificationWrapper(
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: const [Locale('en'), Locale('ar')],
          home: Scaffold(
            body: _CapabilitiesHost(
              key: hostKey,
              device: device,
              onTabChanged: onTabChanged,
            ),
          ),
        ),
      ),
    ),
  );
  await _pumpFrames(tester);
}

Future<void> _pumpPage(
  WidgetTester tester, {
  CapabilityTab initialTab = CapabilityTab.skills,
  Size size = const Size(1200, 1200),
  ToolControlScope scope = ToolControlScope.workspace,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);

  final device = DeviceConfig(
    id: 'agent-1',
    name: 'Test device',
    hardwareId: 'device-1',
    isOnline: true,
  );
  await tester.pumpWidget(
    Provider<McpRuntimeClient>.value(
      value: getIt<McpRuntimeClient>(),
      child: ToastificationWrapper(
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: const [Locale('en'), Locale('ar')],
          home: Scaffold(
            body: CapabilitiesPage(
              device: device,
              initialTab: initialTab,
              workspaceId: 'ws-1',
              workspaceName: 'Demo workspace',
              scope: scope,
            ),
          ),
        ),
      ),
    ),
  );
  await _pumpFrames(tester);
}

Future<void> _pumpFrames(WidgetTester tester) async {
  for (var i = 0; i < 20; i++) {
    await tester.pump(const Duration(milliseconds: 20));
  }
}

Future<void> _pumpToolsTab(
  WidgetTester tester,
  DeviceConfig device, {
  String? workspaceId = 'ws-1',
  ToolControlScope scope = ToolControlScope.workspace,
}) async {
  tester.view.physicalSize = const Size(1200, 1200);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    Provider<McpRuntimeClient>.value(
      value: getIt<McpRuntimeClient>(),
      child: ToastificationWrapper(
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: const [Locale('en'), Locale('ar')],
          home: Scaffold(
            body: CapabilityToolsTab(
              device: device,
              compact: false,
              workspaceId: workspaceId,
              workspaceName: 'Demo workspace',
              scope: scope,
            ),
          ),
        ),
      ),
    ),
  );
  await _pumpFrames(tester);
}

/// A daemon snapshot with one enabled connector.
McpRuntimeSnapshot _snapshot({String name = 'demo-server'}) =>
    McpRuntimeSnapshot.fromJson({
      'workspace_id': null,
      'global': {
        'scope': 'global',
        'document': {
          'mcpServers': {
            name: {'url': 'https://example.test/mcp'},
          },
        },
        'servers': [
          {
            'name': name,
            'source': 'global',
            'config': {
              'name': name,
              'url': 'https://example.test/mcp',
              'transport': 'streamableHttp',
            },
          },
        ],
      },
      'workspace': const {'scope': 'workspace', 'document': {'mcpServers': {}}, 'servers': []},
      'effective': {
        'scope': 'effective',
        'document': {'mcpServers': <String, dynamic>{}},
        'servers': [
          {
            'name': name,
            'source': 'global',
            'config': {
              'name': name,
              'url': 'https://example.test/mcp',
              'transport': 'streamableHttp',
            },
          },
        ],
      },
    });

class _StubMcpClient extends McpRuntimeClient {
  _StubMcpClient(DeviceConnectionCoordinator coordinator)
    : super(connectionCoordinator: coordinator);

  int listServersCalls = 0;
  int listConnectorCatalogCalls = 0;
  int inspectServerCalls = 0;
  String? lastServersWorkspaceId;
  McpRuntimeSnapshot serverSnapshot = _snapshot();

  /// Makes the next inspection report a connector that cannot be reached.
  bool failInspection = false;

  @override
  Future<McpRuntimeSnapshot> listServers({DeviceConfig? device, String? workspaceId}) async {
    listServersCalls++;
    lastServersWorkspaceId = workspaceId;
    return serverSnapshot;
  }

  @override
  Future<ConnectorCatalogSnapshot> listConnectorCatalog({
    DeviceConfig? device,
    String? workspaceId,
  }) async {
    listConnectorCatalogCalls++;
    return ConnectorCatalogSnapshot.empty;
  }

  @override
  Future<McpServerInspection> inspectServer({
    required String serverName,
    DeviceConfig? device,
    McpConfigScope scope = McpConfigScope.effective,
    String? workspaceId,
    McpServerConfig? draft,
    Map<String, dynamic> secrets = const {},
  }) async {
    inspectServerCalls++;
    if (failInspection) {
      return McpServerInspection(
        name: serverName,
        success: false,
        tools: const [],
        scope: scope,
        workspaceId: workspaceId,
        error: 'connector unavailable',
      );
    }
    return McpServerInspection(
      name: serverName,
      success: true,
      tools: const [],
      scope: scope,
      workspaceId: workspaceId,
    );
  }
}

class _StubSkillsClient extends DeviceSkillsClient {
  _StubSkillsClient(DeviceConnectionCoordinator coordinator, this.entries)
    : super(DeviceCommandClient(connectionCoordinator: coordinator));

  List<DeviceSkillEntry> entries;
  int listCalls = 0;

  @override
  Future<List<DeviceSkillEntry>> list(DeviceConfig device, {String? workspaceId}) async {
    listCalls++;
    return entries;
  }
}

/// The Agent's tool-group projection, held in memory so a write can be rejected.
class _StubToolGroupsClient extends ToolGroupsClient {
  _StubToolGroupsClient(DeviceConnectionCoordinator coordinator)
    : super(connectionCoordinator: coordinator);

  int listCalls = 0;
  int writeCalls = 0;
  String? lastWorkspaceId;
  ToolControlScope? lastScope;
  String? lastWrittenGroupId;
  ToolControlScope? lastWriteScope;
  String? lastWrittenSkillId;
  String? lastWrittenToolId;
  String? lastWrittenConnectorId;
  final List<String> writtenGroupIds = [];
  final List<bool> writtenValues = [];
  bool failWrites = false;

  /// The document state the projection reports.
  bool failClosed = false;
  bool globalFailClosed = false;

  /// Members of the skills group, so a skill write can be exercised.
  List<ToolGroupMemberEntry> skillMembers = const [];

  /// Extra agent groups a test needs beyond the four core fixtures.
  List<ToolGroupEntry> extraGroups = const [];

  /// Connector controls reported beside the groups.
  List<ToolGroupConnectorEntry> connectorControls = const [];

  /// Groups the baseline switched off, so a workspace reports them locked.
  final Set<String> lockedGroups = {};

  /// The per-skill controls the projection reports.
  List<ToolGroupSkillEntry> skillControls = const [];

  /// How many writes are unanswered right now, and the worst overlap seen.
  ///
  /// Each write is a read-modify-write of one workspace document, so more than
  /// one in flight means two decisions can lose each other.
  int inFlightWrites = 0;
  int maxConcurrentWrites = 0;

  /// Delay applied before a write settles, so a test can observe the value the
  /// surface shows while the Agent has not answered yet.
  Duration writeDelay = Duration.zero;

  final Map<String, bool> _enabled = {
    'files': true,
    'shell': true,
    'web_search': true,
    'computer_use': true,
  };

  static const Map<String, int> _counts = {
    'files': 6,
    'shell': 1,
    'web_search': 2,
    'computer_use': 3,
  };

  ToolGroupSnapshot _projection() => ToolGroupSnapshot(
    groups: [
      for (final entry in _enabled.entries)
        ToolGroupEntry(
          id: entry.key,
          toolCount: _counts[entry.key] ?? 0,
          enabled: entry.value,
          globalEnabled: !lockedGroups.contains(entry.key),
          workspaceEnabled: entry.value,
          locked: lockedGroups.contains(entry.key),
        ),
      if (skillMembers.isNotEmpty)
        ToolGroupEntry(
          id: 'skills',
          toolCount: skillMembers.length,
          enabled: true,
          tools: skillMembers,
        ),
      ...extraGroups,
    ],
    connectors: connectorControls,
    skills: skillControls,
    workspaceId: lastWorkspaceId,
    scope: lastScope ?? ToolControlScope.workspace,
    canWrite: true,
    failClosed: failClosed,
    globalFailClosed: globalFailClosed,
    unresolvedGroupIds: const {},
  );

  /// When set, a read stays unanswered so a test can observe the pending state.
  Completer<ToolGroupSnapshot>? pendingRead;

  @override
  Future<ToolGroupSnapshot> list(
    DeviceConfig device, {
    String? workspaceId,
    ToolControlScope scope = ToolControlScope.workspace,
  }) {
    listCalls++;
    lastWorkspaceId = workspaceId;
    lastScope = scope;
    final pending = pendingRead;
    if (pending != null) return pending.future;
    return Future<ToolGroupSnapshot>.value(_projection());
  }

  @override
  Future<ToolGroupSnapshot> setGroup(
    DeviceConfig device, {
    required String groupId,
    required bool enabled,
    String? workspaceId,
    ToolControlScope scope = ToolControlScope.workspace,
    String? toolId,
    String? skillId,
    String? connectorId,
  }) async {
    writeCalls++;
    inFlightWrites++;
    if (inFlightWrites > maxConcurrentWrites) {
      maxConcurrentWrites = inFlightWrites;
    }
    lastWrittenGroupId = groupId;
    lastWorkspaceId = workspaceId;
    lastWriteScope = scope;
    lastWrittenSkillId = skillId;
    lastWrittenToolId = toolId;
    lastWrittenConnectorId = connectorId;
    writtenGroupIds.add(groupId);
    writtenValues.add(enabled);
    try {
      if (writeDelay > Duration.zero) {
        await Future<void>.delayed(writeDelay);
      }
      if (failWrites) {
        throw DeviceCommandException(
          'The tool group setting could not be saved.',
          code: 'write_failed',
          command: 'tools.set_group',
        );
      }
      _enabled[groupId] = enabled;
      return _projection();
    } finally {
      inFlightWrites--;
    }
  }
}

class _StubDeviceSettingsClient extends DeviceSettingsClient {
  _StubDeviceSettingsClient(DeviceConnectionCoordinator coordinator)
    : super(DeviceCommandClient(connectionCoordinator: coordinator));

  int permissionRequests = 0;
  int loadCalls = 0;
  Map<String, dynamic>? lastUpdate;

  ManagedToggleSetting get _off => const ManagedToggleSetting(
    enabled: false,
    managedExternally: false,
  );

  DeviceSettingsSnapshot _settings() => DeviceSettingsSnapshot(
    cloudConnection: _off,
    computerUse: const ManagedToggleSetting(
      enabled: false,
      managedExternally: false,
    ),
    computerUsePermissionsGranted: false,
    webSearchProvider: 'ddg',
    serperConfigured: false,
    webSearchProviderManagedExternally: false,
    serperKeyManagedExternally: false,
    providerAutoFailover: _off,
  );

  @override
  Future<DeviceSettingsSnapshot> load(DeviceConfig device) async {
    loadCalls++;
    return _settings();
  }

  @override
  Future<DeviceSettingsSnapshot> update(
    DeviceConfig device,
    Map<String, dynamic> changes,
  ) async {
    lastUpdate = changes;
    return _settings();
  }

  @override
  Future<bool> requestComputerUsePermissions(DeviceConfig device) async {
    permissionRequests++;
    return true;
  }
}
