import 'package:sanad_client/features/devices/data/device_connection_coordinator.dart';
import 'package:sanad_client/features/devices/domain/device_repository.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/conversations/domain/models/device_workspace.dart';
import 'package:sanad_client/features/conversations/domain/models/session.dart';
import 'package:sanad_client/features/devices/domain/stores/device_capabilities_store.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_sidebar_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_state.dart';
import 'package:sanad_client/features/conversations/data/repositories/conversation_cache_repository.dart';
import 'package:sanad_client/features/conversations/domain/stores/conversation_cache_store.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_state.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/sidebar/device_workspace_sidebar.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/sidebar/sidebar_composition.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/sidebar/sidebar_conversation_row.dart';
import 'package:sanad_client/core/di/injection.dart';
import 'package:sanad_client/core/navigation/navigation_history_controller.dart';
import 'package:sanad_client/core/navigation/conversation_destination.dart';
import 'package:sanad_client/core/navigation/device_product_surface.dart';
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/devices/data/daemon/local_daemon_controller.dart';
import 'package:sanad_client/features/devices/presentation/widgets/local_agent_lifecycle_notice.dart';
import 'package:sanad_client/features/settings/data/device_agent_update_flow.dart';
import 'package:sanad_client/features/settings/data/device_control_client.dart';
import 'package:sanad_client/utils/toast_utils.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:go_router/go_router.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter/gestures.dart';
import 'package:sanad_client/features/devices/domain/models/capability.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_capabilities_cubit.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_capabilities_state.dart';
import 'package:sanad_client/features/home/presentation/widgets/conversation_workspace_layout.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_cubit.dart';
import 'package:sanad_client/utils/app_platform.dart';
import 'package:sanad_client/features/conversations/domain/models/workspace_tree_entry.dart';
import 'package:sanad_client/features/conversations/domain/models/workspace_tree_snapshot.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/workspace_browser_dialog.dart';

import '../helpers/fake_device_repository.dart';
import '../helpers/fake_conversation_repository.dart';
import '../helpers/fake_socket.dart';
import '../helpers/pump_app.dart';

/// Device workspace sidebar structure and intent wiring tests.
///
/// Verifies:
/// - The persistent device selector + settings icon are always present.
/// - Workspaces and Conversations headings render with their section data.
/// - The `+` (create-workspace) and per-workspace `+` (new-conversation) emit
///   the correct intents without creating a Session.
/// - Expansion is persisted; toggling an unloaded workspace triggers a lazy
///   first-page fetch.
/// - Switching device renders only that device's data.
/// - Session selection navigates to the correct route.
void main() {
  late FakeSanadSocketService socket;
  late FakeDeviceRepository agentRepository;
  late FakeDeviceClientRegistry agentClientRegistry;
  late TestDeviceCubit agentCubit;
  late DeviceCapabilitiesStore capabilities;
  late DeviceConnectionCoordinator resolver;
  late FakeConversationRepository conversationRepository;
  late ConversationCacheStore cacheStore;
  late ConversationCacheRepository cacheRepository;
  late _TestSessionCubit sessionCubit;
  late SessionSidebarCubit sessionSidebarCubit;
  late DeviceConfig device;
  late DeviceWorkspace workspace;

  setUp(() async {
    socket = FakeSanadSocketService()..setConnected(true);
    agentRepository = FakeDeviceRepository();
    agentClientRegistry = FakeDeviceClientRegistry();
    agentCubit = TestDeviceCubit(
      socketService: socket,
      agentRepository: agentRepository,
      agentClientRegistry: agentClientRegistry,
    );
    resolver = createTestResolver(cloudSocket: socket, localSocket: socket);
    capabilities = DeviceCapabilitiesStore(resolver);
    conversationRepository = FakeConversationRepository();
    device = DeviceConfig(
      id: 'device-1',
      name: 'Sanad Desktop',
      metadata: const {'is_local_reachable': true, 'preferred_connection_scope': 'local'},
      isOnline: true,
    );
    workspace = const DeviceWorkspace(id: 'ws-1', name: 'Project A', path: '/tmp/a');
    agentRepository.seedAgents([device], activeAgentId: device.id);
    conversationRepository.workspaces.add(workspace);
    agentCubit.emitState(DeviceActive(activeAgent: device, agents: [device]));
    cacheStore = ConversationCacheStore();
    cacheRepository = ConversationCacheRepository(cache: cacheStore, transport: conversationRepository);
    // Seed workspaces + a scoped + an unscoped session.
    final scoped = Session(
      id: 's-scoped',
      title: 'Scoped chat',
      deviceId: device.id,
      workspaceId: 'ws-1',
      createdAt: DateTime(2026, 1, 1),
      updatedAt: DateTime(2026, 1, 1),
      lastMessageAt: DateTime(2026, 1, 1),
    );
    final unscoped = Session(
      id: 's-unscoped',
      title: 'Free chat',
      deviceId: device.id,
      createdAt: DateTime(2026, 1, 2),
      updatedAt: DateTime(2026, 1, 2),
      lastMessageAt: DateTime(2026, 1, 2),
    );
    conversationRepository.seedSessions(device, [scoped, unscoped]);
    sessionCubit = _TestSessionCubit(
      agentCubit: agentCubit,
      socketService: socket,
      conversationRepository: conversationRepository,
      conversationCacheRepository: cacheRepository,
    );
    cacheStore.setActiveDevice(device.id);
    cacheStore.applyWorkspacesRefreshed(device.id, [
      workspace,
    ], generation: cacheStore.advanceWorkspacesGeneration(device.id));
    cacheStore.applySessionCreated(device.id, scoped);
    cacheStore.applySessionCreated(device.id, unscoped);
    sessionSidebarCubit = SessionSidebarCubit(cacheRepository: cacheRepository);
    await Future<void>.delayed(Duration.zero);
  });

  tearDown(() async {
    await sessionSidebarCubit.close();
    await sessionCubit.close();
    await agentCubit.close();
    capabilities.dispose();
    resolver.dispose();
    await conversationRepository.dispose();
    socket.dispose();
  });

  Future<void> pumpSidebar(
    WidgetTester tester, {
    GoRouter? router,
    bool isDrawerMode = false,
    DeviceProductSurface productSurface = DeviceProductSurface.conversation,
    Locale? locale,
    double? width,
  }) {
    return pumpTestApp(
      tester,
      router: router,
      locale: locale,
      agentCubit: agentCubit,
      sessionCubit: sessionCubit,
      sessionSidebarCubit: sessionSidebarCubit,
      capabilities: capabilities,
      conversationCacheRepository: cacheRepository,
      conversationRepository: conversationRepository,
      child: DeviceProductSurfaceScope(
        surface: productSurface,
        child: DeviceWorkspaceSidebar(
          showChrome: false,
          key: const Key('sidebar'),
          isDrawerMode: isDrawerMode,
          width: width,
        ),
      ),
    );
  }

  Future<void> setSurfaceSize(WidgetTester tester, Size size) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = size;
    addTearDown(tester.view.reset);
  }

  testWidgets('a product surface owns the sidebar selection and hides the conversation highlight', (tester) async {
    final opened = Session(
      id: 's-unscoped',
      title: 'Free chat',
      deviceId: device.id,
      createdAt: DateTime(2026, 1, 2),
      updatedAt: DateTime(2026, 1, 2),
      lastMessageAt: DateTime(2026, 1, 2),
    );
    await sessionCubit.selectSession(opened);
    expect(sessionCubit.state.selectedSession?.id, 's-unscoped');

    Color rowColor(WidgetTester tester, Key key) => tester.widget<Material>(find.byKey(key)).color!;
    bool conversationSelected(WidgetTester tester) =>
        tester
            .widget<Semantics>(
              find.descendant(
                of: find.byKey(const ValueKey('unscoped:s-unscoped')),
                matching: find.byWidgetPredicate(
                  (widget) => widget is Semantics && widget.properties.label == 'Conversation Free chat',
                ),
              ),
            )
            .properties
            .selected ??
        false;

    await pumpSidebar(tester);
    await tester.pump();
    final scheme = Theme.of(
      tester.element(find.byKey(const Key('schedules_sidebar_row'))),
    ).colorScheme;
    expect(rowColor(tester, const Key('schedules_sidebar_row')), Colors.transparent);
    expect(sessionCubit.state.selectedSession?.id, 's-unscoped');
    expect(conversationSelected(tester), isTrue);

    await pumpSidebar(tester, productSurface: DeviceProductSurface.schedules);
    await tester.pump();
    expect(rowColor(tester, const Key('schedules_sidebar_row')), scheme.surfaceContainer);
    expect(rowColor(tester, const Key('capabilities_sidebar_row')), Colors.transparent);
    expect(conversationSelected(tester), isFalse);

    await pumpSidebar(tester, productSurface: DeviceProductSurface.capabilities);
    await tester.pump();
    expect(rowColor(tester, const Key('schedules_sidebar_row')), Colors.transparent);
    expect(rowColor(tester, const Key('capabilities_sidebar_row')), scheme.surfaceContainer);
    expect(conversationSelected(tester), isFalse);

    await pumpSidebar(tester);
    await tester.pump();
    expect(rowColor(tester, const Key('schedules_sidebar_row')), Colors.transparent);
    expect(conversationSelected(tester), isTrue);
  });

  testWidgets('session titles follow their first strong character', (tester) async {
    final arabicFirst = Session(
      id: 's-arabic-direction',
      title: 'مرحبا this title continues mostly in English',
      deviceId: device.id,
      createdAt: DateTime(2026, 1, 3),
      updatedAt: DateTime(2026, 1, 3),
    );
    final englishFirst = Session(
      id: 's-english-direction',
      title: 'Hello هذا العنوان يكمل باللغة العربية',
      deviceId: device.id,
      createdAt: DateTime(2026, 1, 4),
      updatedAt: DateTime(2026, 1, 4),
    );
    cacheStore.applySessionCreated(device.id, arabicFirst);
    cacheStore.applySessionCreated(device.id, englishFirst);

    await pumpSidebar(tester);
    await tester.pump();

    final arabicFinder = find.text(arabicFirst.title);
    final englishFinder = find.text(englishFirst.title);
    final arabicTitle = tester.widget<Text>(arabicFinder);
    final englishTitle = tester.widget<Text>(englishFinder);
    expect(arabicTitle.textDirection, TextDirection.rtl);
    expect(arabicTitle.textAlign, TextAlign.start);
    expect(englishTitle.textDirection, TextDirection.ltr);
    expect(englishTitle.textAlign, TextAlign.start);

    final arabicAlign = tester.widget<Align>(
      find.ancestor(of: arabicFinder, matching: find.byType(Align)).first,
    );
    final englishAlign = tester.widget<Align>(
      find.ancestor(of: englishFinder, matching: find.byType(Align)).first,
    );
    expect(arabicAlign.alignment, AlignmentDirectional.centerStart);
    expect(englishAlign.alignment, AlignmentDirectional.centerStart);
    expect(tester.getTopLeft(arabicFinder).dx, closeTo(tester.getTopLeft(englishFinder).dx, 0.1));
  });

  testWidgets('device selector header is always present and dropdown exposes Device Settings', (tester) async {
    await pumpSidebar(tester);
    expect(find.textContaining('Sanad Desktop'), findsOneWidget);
    expect(find.byKey(const Key('sidebar_create_workspace_btn')), findsOneWidget);
    // The create-workspace affordance reads as "new folder", while the other
    // section buttons keep their plain plus icon.
    expect(
      find.descendant(
        of: find.byKey(const Key('sidebar_create_workspace_btn')),
        matching: find.byIcon(Icons.create_new_folder_outlined),
      ),
      findsOneWidget,
    );

    // Open dropdown to find settings option
    await tester.tap(find.textContaining('Sanad Desktop'));
    await tester.pumpAndSettle();
    expect(find.text('Device Settings'), findsOneWidget);
  });

  testWidgets('empty device header distinguishes loading from a settled empty inventory', (tester) async {
    agentCubit.emitState(const DeviceNoActive(isLoadingFromBackend: true));
    await pumpSidebar(tester);

    expect(find.text('Loading devices…'), findsOneWidget);
    expect(find.text('No devices'), findsNothing);

    agentCubit.emitState(const DeviceNoActive());
    await tester.pump();

    expect(find.text('Loading devices…'), findsNothing);
    expect(find.text('No devices'), findsOneWidget);
  });

  testWidgets('Workspaces heading and workspace-scoped session render', (tester) async {
    await pumpSidebar(tester);
    expect(find.text('Workspaces'), findsOneWidget);
    expect(find.text('Project A'), findsOneWidget);
    expect(find.text('Scoped chat'), findsOneWidget);
  });

  testWidgets('workspace gear appears on hover and opens scoped settings', (tester) async {
    Uri? openedSettings;
    final router = GoRouter(
      initialLocation: '/',
      routes: [
        GoRoute(
          path: '/',
          builder: (context, state) => const Scaffold(
            body: DeviceWorkspaceSidebar(
              showChrome: false,
              key: Key('sidebar'),
            ),
          ),
        ),
        GoRoute(
          path: '/settings',
          builder: (context, state) {
            openedSettings = state.uri;
            return const Text('Workspace settings');
          },
        ),
      ],
    );
    await pumpSidebar(tester, router: router);

    final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await gesture.addPointer(location: Offset.zero);
    await gesture.moveTo(tester.getCenter(find.text('Project A')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('workspace_settings_btn')));
    await tester.pumpAndSettle();

    expect(openedSettings?.queryParameters['section'], 'workspace');
    expect(openedSettings?.queryParameters['device_id'], device.id);
    expect(openedSettings?.queryParameters['workspace_id'], workspace.id);
  });

  testWidgets('Conversations section heading and unscoped session render', (tester) async {
    await pumpSidebar(tester);
    expect(find.text('Conversations'), findsOneWidget);
    expect(find.text('Free chat'), findsOneWidget);
  });

  testWidgets('session selection defers activation and navigates to its route', (tester) async {
    final router = GoRouter(
      initialLocation: '/',
      routes: [
        GoRoute(
          path: '/',
          builder: (context, state) => const Scaffold(
            body: DeviceWorkspaceSidebar(showChrome: false, key: Key('sidebar')),
          ),
        ),
        GoRoute(
          path: '/conversations/:deviceId/:sessionId',
          builder: (context, state) => const Text('Selected route'),
        ),
      ],
    );
    await pumpSidebar(tester, router: router);

    await tester.tap(find.text('Scoped chat'));
    await tester.pumpAndSettle();

    expect(conversationRepository.activatedSessionIds, isEmpty);
    expect(find.text('Selected route'), findsOneWidget);
  });

  testWidgets('switching active device renders only that device data', (tester) async {
    // Switch the cache active device to a second device with no overlapping data.
    final device2 = DeviceConfig(id: 'device-2', name: 'Cloud', isOnline: true);
    cacheStore.setActiveDevice(device2.id);
    await tester.pump();
    // agentCubit still considers device-1 the active agent so the sidebar appears;
    // only the body comes from cacheStore. Verify the cubit projection.
    expect(sessionSidebarCubit.state.activeDeviceId, device2.id);
    // device-1's session titles are absent in the new device's snapshot.
    final groups = sessionSidebarCubit.state.snapshot?.conversationGroups ?? const [];
    final hasFreeChat = groups.any((g) => g.sessions.any((s) => s.id == 's-unscoped'));
    expect(hasFreeChat, isFalse);
  });

  testWidgets('restored cloud cache renders after DeviceNoActive resolves', (tester) async {
    final cloud = DeviceConfig(id: 'cloud-device', name: 'Cloud device', isOnline: false);
    final cached = Session(
      id: 'cloud-session',
      title: 'Cloud cached chat',
      deviceId: cloud.id,
      createdAt: DateTime(2026, 2, 1),
      updatedAt: DateTime(2026, 2, 1),
    );
    cacheStore.applySessionCreated(cloud.id, cached);
    cacheStore.setActiveDevice(cloud.id);
    agentCubit.emitState(DeviceNoActive(agents: [device]));

    await pumpSidebar(tester);
    await tester.pump();
    expect(find.text('No device selected'), findsOneWidget);

    agentCubit.emitState(DeviceActive(activeAgent: cloud, agents: [device, cloud]));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 20));

    expect(find.text('No device selected'), findsNothing);
    expect(find.text('Cloud cached chat'), findsOneWidget);
  });

  testWidgets('cached cloud row dispatches through its snapshot device, not a stale active device', (tester) async {
    final cloud = DeviceConfig(id: 'cloud-device', name: 'Cloud device', isOnline: false);
    final cached = Session(
      id: 'cloud-session',
      title: 'Cloud cached chat',
      deviceId: cloud.id,
      createdAt: DateTime(2026, 2, 1),
      updatedAt: DateTime(2026, 2, 1),
    );
    agentRepository.seedAgents([device, cloud], activeAgentId: device.id);
    agentCubit.emitState(DeviceActive(activeAgent: device, agents: [device, cloud]));
    await tester.idle();
    cacheStore.applySessionCreated(cloud.id, cached);
    cacheStore.setActiveDevice(cloud.id);
    await tester.idle();

    await pumpSidebar(tester);
    await tester.pump();

    final row = tester.widget<SidebarConversationRow>(
      find.byType(SidebarConversationRow).first,
    );
    expect(row.session.id, cached.id);
    expect(row.device.id, cloud.id);
    expect((agentCubit.state as DeviceActive).activeAgent.id, device.id);
  });

  testWidgets(
    'remote add-workspace browses and creates on the sidebar device, not the active session device',
    (tester) async {
      final remote = DeviceConfig(id: 'remote-device', name: 'Sanad Agent Test2 (macOS)', isOnline: true);
      agentRepository.seedAgents([device, remote], activeAgentId: device.id);
      agentCubit.emitState(DeviceActive(activeAgent: device, agents: [device, remote]));
      await sessionCubit.selectSession(
        Session(
          id: 's-scoped',
          title: 'Scoped chat',
          deviceId: device.id,
          workspaceId: 'ws-1',
          createdAt: DateTime(2026, 1, 1),
          updatedAt: DateTime(2026, 1, 1),
        ),
      );
      await tester.idle();
      cacheStore.setActiveDevice(remote.id);
      await tester.idle();
      const root = '/remote-home/workspaces';
      conversationRepository.browseWorkspaceTreeHandler = ({agent, workspaceId, path}) async {
        if (path == '$root/projects') {
          return const WorkspaceTreeSnapshot(
            workspaceId: '',
            rootPath: root,
            path: '$root/projects',
            parentPath: root,
            entries: [],
            truncated: false,
          );
        }
        return const WorkspaceTreeSnapshot(
          workspaceId: '',
          rootPath: root,
          path: root,
          parentPath: null,
          entries: [
            WorkspaceTreeEntry(name: 'projects', path: '$root/projects', relativePath: '', isDirectory: true),
          ],
          truncated: false,
        );
      };

      await pumpSidebar(tester);
      await tester.pump();
      await tester.tap(find.byKey(const Key('sidebar_create_workspace_btn')));
      await tester.pumpAndSettle();

      expect(find.byType(WorkspaceBrowserDialog), findsOneWidget);
      await tester.tap(find.byKey(const Key('workspace_browser_new_folder_button')));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextFormField), 'fresh');
      await tester.tap(find.byKey(const Key('workspace_folder_dialog_confirm_button')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('projects'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('workspace_browser_use_folder_button')));
      await tester.pumpAndSettle();

      expect(conversationRepository.browseWorkspaceTreeRequests, isNotEmpty);
      expect(
        conversationRepository.browseWorkspaceTreeRequests.map((request) => request['device_id']).toSet(),
        {remote.id},
      );
      expect(conversationRepository.folderMutations.single, {
        'op': 'create',
        'device_id': remote.id,
        'path': root,
        'name': 'fresh',
      });
      final created = conversationRepository.createdWorkspaces.single;
      expect(created['device_id'], remote.id);
      expect(created['path'], '$root/projects');
      expect(created['name'], isNull);
      expect((agentCubit.state as DeviceActive).activeAgent.id, device.id);
    },
  );

  testWidgets('background refresh with cached rows has no loading chrome', (tester) async {
    await pumpSidebar(tester);
    cacheStore.setSectionLoading(device.id, null);
    await tester.pump();

    expect(find.text('Free chat'), findsOneWidget);
    expect(find.textContaining('Refreshing'), findsNothing);
    expect(find.byType(CircularProgressIndicator), findsNothing);
  });

  testWidgets('search action sits beside New Session as a compact icon', (
    tester,
  ) async {
    await pumpSidebar(tester);

    final search = find.byKey(const Key('conversation_search_button'));
    final newSession = find.byKey(const Key('sidebar_new_session_btn'));
    expect(search, findsOneWidget);
    expect(newSession, findsOneWidget);
    // Same row, with Search trailing the primary action.
    expect(
      tester.getCenter(search).dy,
      tester.getCenter(newSession).dy,
    );
    expect(
      tester.getTopLeft(search).dx,
      greaterThan(tester.getTopLeft(newSession).dx),
    );
    // A compact icon button, not a second full-width primary action.
    expect(
      tester.getSize(search).width,
      lessThan(tester.getSize(newSession).width),
    );
    expect(find.byTooltip('Search conversations'), findsOneWidget);
  });

  testWidgets('top New Session routes intent without creating a daemon session', (tester) async {
    final router = GoRouter(
      initialLocation: '/',
      routes: [
        GoRoute(
          path: '/',
          builder: (context, state) => const Scaffold(
            body: DeviceWorkspaceSidebar(showChrome: false, key: Key('sidebar')),
          ),
        ),
        GoRoute(
          path: '/conversations/:deviceId',
          builder: (context, state) => const SizedBox(),
        ),
      ],
    );
    await pumpSidebar(tester, router: router);

    await tester.tap(find.byKey(const Key('sidebar_new_session_btn')));
    await tester.pump();

    expect(conversationRepository.createdSessionRequests, isEmpty);
    expect(conversationRepository.beginNewSessionCalls, 1);
  });

  testWidgets('new conversation intent inside a workspace sets draft workspaceId without creating a session', (
    tester,
  ) async {
    final router = GoRouter(
      initialLocation: '/',
      routes: [
        GoRoute(
          path: '/',
          builder: (context, state) => const Scaffold(
            body: DeviceWorkspaceSidebar(showChrome: false, key: Key('sidebar')),
          ),
        ),
        GoRoute(
          path: '/conversations/:deviceId',
          builder: (context, state) => const SizedBox(),
        ),
      ],
    );
    await pumpSidebar(tester, router: router);
    expect(conversationRepository.createdSessionRequests.length, 0);
    expect(conversationRepository.beginNewSessionCalls, 0);
    final plusButton = find.byKey(const Key('sidebar_new_conversation_btn:ws-1'));
    expect(plusButton, findsOneWidget);
    await tester.tap(plusButton);
    await tester.pump();
    expect(conversationRepository.createdSessionRequests.length, 0);
    expect(conversationRepository.beginNewSessionCalls, 1);
    final draft = cacheRepository.newConversationDraft(device.id);
    expect(draft.workspaceId, 'ws-1');
  });

  testWidgets('unscoped Conversations plus button starts a New Conversation with no workspace binding', (
    tester,
  ) async {
    final router = GoRouter(
      initialLocation: '/',
      routes: [
        GoRoute(
          path: '/',
          builder: (context, state) => const Scaffold(
            body: DeviceWorkspaceSidebar(showChrome: false, key: Key('sidebar')),
          ),
        ),
        GoRoute(
          path: '/conversations/:deviceId',
          builder: (context, state) => const SizedBox(),
        ),
      ],
    );
    await pumpSidebar(tester, router: router);

    // Pre-seed a workspace-bound draft to prove the button clears it.
    cacheRepository.setNewConversationDraft(device.id, workspaceId: 'ws-1');
    await tester.pump();

    final plusButton = find.byKey(const Key('sidebar_new_unscoped_conversation_btn'));
    expect(plusButton, findsOneWidget);
    await tester.tap(plusButton);
    await tester.pump();

    expect(
      conversationRepository.createdSessionRequests,
      isEmpty,
      reason: 'the plus button must not create a session before send',
    );
    expect(conversationRepository.beginNewSessionCalls, 1);
    final draft = cacheRepository.newConversationDraft(device.id);
    expect(draft.workspaceId, isNull, reason: 'the New Conversation draft must be unscoped (no workspace)');
  });

  testWidgets('macOS drawer reserves traffic-light height plus visual gap', (
    tester,
  ) async {
    await setSurfaceSize(tester, const Size(500, 874));
    await pumpSidebar(tester, isDrawerMode: true);
    await tester.pump();

    final spacer = find.byKey(
      const Key('macos_drawer_traffic_lights_spacer'),
    );
    if (AppPlatform.isMacOS) {
      expect(spacer, findsOneWidget);
      expect(
        tester.getSize(spacer).height,
        SidebarBreakpoints.macOSTrafficLightsHeight + SidebarBreakpoints.macOSDrawerTopGap,
      );
    } else {
      expect(spacer, findsNothing);
    }
  });

  testWidgets('desktop and drawer layouts keep the sidebar interactive without overflow', (tester) async {
    for (final scenario in [
      (size: const Size(1280, 900), isDrawerMode: false),
      (size: const Size(390, 844), isDrawerMode: true),
    ]) {
      await setSurfaceSize(tester, scenario.size);
      await pumpSidebar(tester, isDrawerMode: scenario.isDrawerMode);
      await tester.pump();

      expect(find.byKey(const Key('sidebar')), findsOneWidget);
      expect(find.text('Workspaces'), findsOneWidget);
      expect(find.text('Conversations'), findsOneWidget);
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('drawer mode keeps primary actions at accessible touch sizes', (tester) async {
    await setSurfaceSize(tester, const Size(390, 844));
    await pumpSidebar(tester, isDrawerMode: true);
    await tester.pump();

    expect(tester.getSize(find.byKey(const Key('sidebar_create_workspace_btn'))).height, greaterThanOrEqualTo(44));
    expect(tester.getSize(find.byKey(const Key('sidebar_new_conversation_btn:ws-1'))).height, greaterThanOrEqualTo(44));
  });

  testWidgets('offline stale banner keeps cached sessions visible with retry affordance', (tester) async {
    final offlineDevice = device.copyWith(isOnline: false);
    agentCubit.emitState(DeviceActive(activeAgent: offlineDevice, agents: [offlineDevice]));
    final generation = cacheStore.advanceGeneration(device.id, null);
    cacheStore.applySectionRefreshed(
      device.id,
      null,
      [
        Session(
          id: 'cached-1',
          title: 'Cached conversation',
          deviceId: device.id,
          createdAt: DateTime(2026, 1, 3),
          updatedAt: DateTime(2026, 1, 3),
          lastMessageAt: DateTime(2026, 1, 3),
        ),
      ],
      nextCursor: null,
      hasMore: false,
      generation: generation,
    );
    cacheStore.applySectionError(
      device.id,
      null,
      'offline',
      generation: generation,
    );

    await pumpSidebar(tester);
    await tester.pump();

    expect(find.text('Cached conversation'), findsOneWidget);
    expect(find.textContaining('Offline — showing cached conversations'), findsOneWidget);
    expect(find.text('Retry'), findsWidgets);
  });

  testWidgets('desktop header exposes Back, Forward, and compact window controls', (tester) async {
    final history = ConversationHistoryController();
    final d1 = ConversationDestination.session(deviceId: 'device-1', sessionId: 's-1');
    final d2 = ConversationDestination.session(deviceId: 'device-1', sessionId: 's-2');
    final d3 = ConversationDestination.session(deviceId: 'device-1', sessionId: 's-3');
    history.navigateTo(d1);
    history.navigateTo(d2);
    history.navigateTo(d3);
    history.goBack(); // now back (d1) and forward (d3) are both available

    getIt.registerSingleton<ConversationHistoryController>(history);
    addTearDown(() => getIt.unregister<ConversationHistoryController>());

    var navigatedRoute = '';
    final router = GoRouter(
      initialLocation: '/',
      routes: [
        GoRoute(
          path: '/',
          builder: (context, state) => const Scaffold(
            body: ConversationWorkspaceLayout(
              showChrome: false,
              child: SizedBox(),
            ),
          ),
        ),
        GoRoute(
          path: '/conversations/:deviceId/:sessionId',
          builder: (context, state) {
            navigatedRoute = state.uri.toString();
            return const Scaffold(
              body: ConversationWorkspaceLayout(
                showChrome: false,
                child: SizedBox(),
              ),
            );
          },
        ),
      ],
    );

    await pumpSidebar(tester, router: router);
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('desktop_compact_window_btn')), findsOneWidget);
    expect(
      tester.getSize(find.byKey(const Key('desktop_compact_window_btn'))),
      tester.getSize(find.byKey(const Key('sidebar_toggle_btn'))),
    );

    final wordmarkFinder = find.byKey(const Key('sidebar_wordmark_logo'));
    expect(wordmarkFinder, findsOneWidget);
    expect(
      tester.getTopLeft(wordmarkFinder).dx,
      greaterThan(tester.getTopRight(find.byKey(const Key('sidebar_forward_btn'))).dx),
    );

    await tester.tap(find.byKey(const Key('sidebar_back_btn')));
    await tester.pumpAndSettle();
    expect(navigatedRoute, '/conversations/device-1/s-1');

    await tester.tap(find.byKey(const Key('sidebar_forward_btn')));
    await tester.pumpAndSettle();
    expect(navigatedRoute, '/conversations/device-1/s-2');
    expect(tester.takeException(), isNull);
  });

  testWidgets('ConversationWorkspaceLayout reveals hover trigger when unpinned and reacts to hover', (tester) async {
    final history = ConversationHistoryController();
    getIt.registerSingleton<ConversationHistoryController>(history);
    addTearDown(() => getIt.unregister<ConversationHistoryController>());

    await pumpSidebar(
      tester,
      router: GoRouter(
        initialLocation: '/',
        routes: [
          GoRoute(
            path: '/',
            builder: (context, state) => const Scaffold(
              body: ConversationWorkspaceLayout(
                showChrome: false,
                child: SizedBox(),
              ),
            ),
          ),
        ],
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('sidebar_edge_hover_trigger')), findsNothing);

    await tester.tap(find.byKey(const Key('sidebar_toggle_btn')));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('sidebar_edge_hover_trigger')), findsOneWidget);

    final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await gesture.addPointer(location: Offset.zero);
    addTearDown(gesture.removePointer);

    await gesture.moveTo(tester.getCenter(find.byKey(const Key('sidebar_edge_hover_trigger'))));
    await tester.pumpAndSettle();

    final state = tester.state<ConversationWorkspaceLayoutState>(find.byType(ConversationWorkspaceLayout));
    expect(state.isPinned, isFalse);
  });

  testWidgets('options menu works when hover exits row to pop up menu', (tester) async {
    final capsCubit = _FakeDeviceCapabilitiesCubit(
      DeviceCapabilitiesState(
        capabilitiesByAgentId: {
          device.id: const Capability(
            supportsUpdateSessionName: true,
            supportsDeleteSession: true,
          ),
        },
      ),
    );

    await pumpTestApp(
      tester,
      agentCubit: agentCubit,
      sessionCubit: sessionCubit,
      sessionSidebarCubit: sessionSidebarCubit,
      deviceCapabilitiesCubit: capsCubit,
      conversationCacheRepository: cacheRepository,
      conversationRepository: conversationRepository,
      child: const DeviceWorkspaceSidebar(
        showChrome: false,
        key: Key('sidebar'),
      ),
    );

    await tester.pumpAndSettle();

    // The options button (more_vert icon) should not be visible initially.
    expect(find.byIcon(Icons.more_vert), findsNothing);

    // Hover over the first session ("Scoped chat").
    final rowFinder = find.text('Scoped chat');
    final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await gesture.addPointer(location: Offset.zero);
    await gesture.moveTo(tester.getCenter(rowFinder));
    await tester.pump();

    // Now options button should be visible.
    expect(find.byIcon(Icons.more_vert), findsOneWidget);

    // Click on options button to open the popup menu.
    await tester.tap(find.byIcon(Icons.more_vert));
    await tester.pumpAndSettle();

    // Simulate mouse leaving the row to go to the popup menu.
    await gesture.moveTo(Offset.zero);
    await tester.pumpAndSettle();

    // Verify "Rename" popup item is visible.
    expect(find.text('Rename'), findsOneWidget);

    // Tap "Rename".
    await tester.tap(find.text('Rename'));
    await tester.pumpAndSettle();

    // Verify the rename dialog is shown.
    expect(find.text('Rename Session'), findsOneWidget);

    // Close the dialog.
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();

    await gesture.removePointer();
    await capsCubit.close();
  });

  testWidgets('double-clicking a session title opens the rename dialog', (tester) async {
    final capsCubit = _FakeDeviceCapabilitiesCubit(
      DeviceCapabilitiesState(
        capabilitiesByAgentId: {
          device.id: const Capability(supportsUpdateSessionName: true),
        },
      ),
    );

    await pumpTestApp(
      tester,
      agentCubit: agentCubit,
      sessionCubit: sessionCubit,
      sessionSidebarCubit: sessionSidebarCubit,
      deviceCapabilitiesCubit: capsCubit,
      conversationCacheRepository: cacheRepository,
      conversationRepository: conversationRepository,
      child: const DeviceWorkspaceSidebar(showChrome: false, key: Key('sidebar')),
    );
    await tester.pumpAndSettle();

    final title = find.byKey(const ValueKey('sidebar_session_title:s-scoped'));
    await tester.tap(title);
    await tester.pump(kDoubleTapMinTime);
    await tester.tap(title);
    await tester.pumpAndSettle();

    expect(find.text('Rename Session'), findsOneWidget);
    expect(find.text('Scoped chat'), findsWidgets);

    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    await capsCubit.close();
  });

  testWidgets(
    'expanding a restored collapsed workspace revalidates its first page exactly once',
    (tester) async {
      // Restored cache: the section was loaded in an earlier session, its
      // expansion preference is collapsed, and one conversation arrived while
      // the app was closed.
      final restored = Session(
        id: 's-scoped',
        title: 'Scoped chat',
        deviceId: device.id,
        workspaceId: workspace.id,
        createdAt: DateTime(2026, 1, 1),
        updatedAt: DateTime(2026, 1, 1),
        lastMessageAt: DateTime(2026, 1, 1),
      );
      final arrivedWhileClosed = Session(
        id: 's-arrived',
        title: 'Arrived while closed',
        deviceId: device.id,
        workspaceId: workspace.id,
        createdAt: DateTime(2026, 3, 1),
        updatedAt: DateTime(2026, 3, 1),
        lastMessageAt: DateTime(2026, 3, 1),
      );
      conversationRepository.seedSessions(device, [restored, arrivedWhileClosed]);
      cacheStore.applySectionRefreshed(
        device.id,
        workspace.id,
        [restored],
        nextCursor: null,
        hasMore: false,
        generation: cacheStore.advanceGeneration(device.id, workspace.id),
      );
      cacheStore.setWorkspaceExpansion(device.id, workspace.id, false);

      // Cache notifications travel through async broadcast streams, so each
      // intent needs a real event-loop turn before the sidebar re-renders.
      Future<void> settle() async {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
        await tester.pumpAndSettle();
      }

      await pumpSidebar(tester);
      await settle();

      int workspaceQueries() =>
          conversationRepository.refreshSessionQueries.where((query) => query?.workspaceId == workspace.id).length;

      // Rendering a collapsed, restored section is not a fetch intent. The
      // baseline absorbs the device-level refresh the session cubit issued
      // before the section was collapsed.
      final beforeExpand = workspaceQueries();
      expect(find.text('Arrived while closed'), findsNothing);

      await tester.tap(find.text('Project A'));
      await settle();

      expect(workspaceQueries(), beforeExpand + 1);
      expect(conversationRepository.refreshSessionQueries.last!.workspaceId, workspace.id);
      expect(find.text('Arrived while closed'), findsOneWidget);

      // A rebuild/resize of the sidebar is not a fetch intent either.
      await setSurfaceSize(tester, const Size(1200, 900));
      await settle();
      expect(workspaceQueries(), beforeExpand + 1);
      expect(find.text('Arrived while closed'), findsOneWidget);

      // Collapsing issues no request.
      await tester.tap(find.text('Project A'));
      await settle();
      expect(workspaceQueries(), beforeExpand + 1);
      expect(find.text('Arrived while closed'), findsNothing);
    },
  );

  group('failed local agent update notice', () {
    late _FailedUpdateDaemon failedDaemon;
    late DeviceConnectionCoordinator failedCoordinator;

    Future<void> seedFailedUpdate({required bool ownDevice}) async {
      failedDaemon = _FailedUpdateDaemon();
      failedCoordinator = DeviceConnectionCoordinator(
        cloudSocketService: FakeSanadSocketService(hardwareId: 'test-device-id'),
        localSocketService: FakeSanadSocketService(hardwareId: 'test-device-id')..setConnected(true),
        currentDeviceId: 'test-device-id',
        daemonController: failedDaemon,
        expectedVersion: '1.0.23',
      );
      getIt.registerSingleton<DeviceConnectionCoordinator>(failedCoordinator);
      addTearDown(() async {
        await getIt.unregister<DeviceConnectionCoordinator>();
        failedCoordinator.dispose();
      });
      await failedCoordinator.checkAndStartLocalDaemon();
      final seeded = ownDevice ? device.copyWith(hardwareId: 'test-device-id') : device;
      agentRepository.seedAgents([seeded], activeAgentId: seeded.id);
      agentCubit.emitState(DeviceActive(activeAgent: seeded, agents: [seeded]));
      cacheStore.setActiveDevice(seeded.id);
    }

    testWidgets('shows the failed-update notice for this computer and retry starts one update', (tester) async {
      await seedFailedUpdate(ownDevice: true);
      await pumpSidebar(tester);
      await tester.pump();

      final l10n = await AppLocalizations.delegate.load(const Locale('en'));
      expect(find.byKey(const Key('sidebar_local_agent_update_failed_notice')), findsOneWidget);
      expect(find.text(l10n.agentUpdateFailedShort), findsOneWidget);
      expect(
        find.byTooltip('${l10n.agentUpdateFailedRunningVersion('1.0.16')} ${l10n.tryAgain}'),
        findsOneWidget,
        reason: 'one tooltip only (the row) shows version + Try again',
      );
      expect(
        tester.widget<IconButton>(find.byKey(const Key('sidebar_local_agent_update_retry_button'))).tooltip,
        isNull,
        reason: 'no nested button tooltip',
      );

      final before = failedDaemon.updateCalls;
      await tester.tap(find.byKey(const Key('sidebar_local_agent_update_retry_button')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(failedDaemon.updateCalls, before + 1, reason: 'one tap starts exactly one update');
    });

    testWidgets('stays one line with ellipsis at narrow sidebar width (ar RTL)', (tester) async {
      await seedFailedUpdate(ownDevice: true);
      await pumpSidebar(tester, locale: const Locale('ar'), width: 240);
      await tester.pump();

      final l10n = await AppLocalizations.delegate.load(const Locale('ar'));
      final text = tester.widget<Text>(find.text(l10n.agentUpdateFailedShort));
      expect(text.maxLines, 1);
      expect(text.overflow, TextOverflow.ellipsis);
      final row = tester.getRect(find.byType(CompactNoticeRow));
      expect(row.height, lessThanOrEqualTo(37), reason: 'no taller than the device selector box');
      final selector = tester.getRect(find.byKey(const Key('sidebar_device_switcher_btn')));
      expect(row.width, selector.width, reason: 'same width and side margins as the device selector box');
      final iconCenter = tester.getCenter(find.byIcon(Icons.warning_amber_outlined)).dy;
      final textCenter = tester.getCenter(find.text(l10n.agentUpdateFailedShort)).dy;
      expect((iconCenter - textCenter).abs(), lessThan(4), reason: 'icon and text share the one line');
    });

    testWidgets('shows a spinner in place of the retry icon while busy', (tester) async {
      await seedFailedUpdate(ownDevice: true);
      await pumpSidebar(tester);
      await tester.pump();

      failedDaemon.updateGate = Completer<void>();
      await tester.tap(find.byKey(const Key('sidebar_local_agent_update_retry_button')));
      await tester.pump();
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(find.byIcon(Icons.refresh), findsNothing);
      expect(
        tester.widget<IconButton>(find.byKey(const Key('sidebar_local_agent_update_retry_button'))).onPressed,
        isNull,
      );

      failedDaemon.updateGate!.complete();
      failedDaemon.updateGate = null;
      await tester.pumpAndSettle();
      expect(find.byType(CircularProgressIndicator), findsNothing);
    });

    testWidgets('never shows both banners, and unsuppresses the status banner once cleared', (tester) async {
      await seedFailedUpdate(ownDevice: true);
      // Rebuild the failed state from scratch on an offline device so the
      // status banner has its own cause while the update failure lands.
      await getIt.unregister<DeviceConnectionCoordinator>();
      failedCoordinator.dispose();
      failedDaemon = _FailedUpdateDaemon();
      failedCoordinator = DeviceConnectionCoordinator(
        cloudSocketService: FakeSanadSocketService(hardwareId: 'test-device-id'),
        localSocketService: FakeSanadSocketService(hardwareId: 'test-device-id')..setConnected(true),
        currentDeviceId: 'test-device-id',
        daemonController: failedDaemon,
        expectedVersion: '1.0.23',
      );
      getIt.registerSingleton<DeviceConnectionCoordinator>(failedCoordinator);
      final offlineOwn = device.copyWith(hardwareId: 'test-device-id', isOnline: false);
      agentRepository.seedAgents([offlineOwn], activeAgentId: offlineOwn.id);
      agentCubit.emitState(DeviceActive(activeAgent: offlineOwn, agents: [offlineOwn]));
      cacheStore.setActiveDevice(offlineOwn.id);

      await pumpSidebar(tester);
      await tester.pump();
      expect(find.textContaining('Offline'), findsOneWidget, reason: 'status banner owns the offline cause first');
      expect(find.byKey(const Key('sidebar_local_agent_update_failed_notice')), findsNothing);

      await failedCoordinator.checkAndStartLocalDaemon();
      await tester.pump();
      expect(find.byKey(const Key('sidebar_local_agent_update_failed_notice')), findsOneWidget);
      expect(find.textContaining('Offline'), findsNothing, reason: 'never both banners for the failed update');

      failedDaemon.status = AgentLifecycleStatus.ready;
      await failedCoordinator.checkAndStartLocalDaemon();
      await tester.pump();
      expect(find.byKey(const Key('sidebar_local_agent_update_failed_notice')), findsNothing);
      expect(find.textContaining('Offline'), findsOneWidget, reason: 'suppression lifts once the failure clears');
    });

    testWidgets('hides the failed-update notice for a remote device', (tester) async {
      await seedFailedUpdate(ownDevice: false);
      await pumpSidebar(tester);
      await tester.pump();

      expect(find.byKey(const Key('sidebar_local_agent_update_failed_notice')), findsNothing);
    });
  });

  group('old agent version notice', () {
    late _FakeDeviceControlClient controlClient;
    late _FailedUpdateDaemon oldDaemon;
    late DeviceConnectionCoordinator oldCoordinator;

    Future<DeviceConfig> seedOldAgent({String? version, bool online = true, DeviceConfig? base}) async {
      final seeded = (base ?? device).copyWith(
        hardwareId: 'test-device-id',
        isOnline: online,
        metadata: {...device.metadata!, if (version != null) 'version': version},
      );
      agentRepository.seedAgents([seeded], activeAgentId: seeded.id);
      agentCubit.emitState(DeviceActive(activeAgent: seeded, agents: [seeded]));
      cacheStore.setActiveDevice(seeded.id);
      return seeded;
    }

    setUp(() {
      controlClient = _FakeDeviceControlClient();
      oldDaemon = _FailedUpdateDaemon();
      oldCoordinator = DeviceConnectionCoordinator(
        cloudSocketService: FakeSanadSocketService(hardwareId: 'test-device-id'),
        localSocketService: FakeSanadSocketService(hardwareId: 'test-device-id')..setConnected(true),
        currentDeviceId: 'test-device-id',
        daemonController: oldDaemon,
        expectedVersion: '1.0.23',
      );
      getIt
        ..registerSingleton<DeviceConnectionCoordinator>(oldCoordinator)
        ..registerSingleton<DeviceAgentUpdateFlow>(DeviceAgentUpdateFlow(controlClient));
      addTearDown(() async {
        await getIt.unregister<DeviceConnectionCoordinator>();
        await getIt.unregister<DeviceAgentUpdateFlow>();
        oldCoordinator.dispose();
      });
    });

    for (final (name, version, online) in <(String, String?, bool)>[
      ('older', '1.0.16', true),
      ('equal', '1.0.23', true),
      ('newer', '1.0.30', true),
      ('unknown', null, true),
      ('unparsable', 'garbage', true),
      ('offline older', '1.0.16', false),
    ]) {
      testWidgets('shows the old-version notice only for an online older agent ($name)', (tester) async {
        await seedOldAgent(version: version, online: online);
        await pumpSidebar(tester);
        await tester.pump();

        final l10n = await AppLocalizations.delegate.load(const Locale('en'));
        if (name == 'older') {
          expect(find.byKey(const Key('sidebar_old_agent_version_notice')), findsOneWidget);
          expect(find.text(l10n.agentVersionOldShort), findsOneWidget);
          expect(
            find.byTooltip('${l10n.agentVersionOlderThanClient('1.0.16', '1.0.23')} ${l10n.pressToUpdateAgent}'),
            findsOneWidget,
            reason: 'one tooltip only (the row), no nested button tooltip',
          );
        } else {
          expect(find.byKey(const Key('sidebar_old_agent_version_notice')), findsNothing, reason: name);
        }
      });
    }

    testWidgets('failed local update wins over the old-version notice', (tester) async {
      await seedOldAgent(version: '1.0.16');
      await oldCoordinator.checkAndStartLocalDaemon();
      await pumpSidebar(tester);
      await tester.pump();

      expect(find.byKey(const Key('sidebar_local_agent_update_failed_notice')), findsOneWidget);
      expect(find.byKey(const Key('sidebar_old_agent_version_notice')), findsNothing);
    });

    testWidgets('cancelling the confirmation dialog applies nothing', (tester) async {
      await seedOldAgent(version: '1.0.16');
      await pumpSidebar(tester);
      await tester.pump();

      await tester.tap(find.byKey(const Key('sidebar_old_agent_update_button')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.byKey(const Key('dialog_cancel_update_button')), findsOneWidget);

      await tester.tap(find.byKey(const Key('dialog_cancel_update_button')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(controlClient.applyCalls, 0);
    });

    testWidgets('confirming applies exactly once and the notice leaves on the new version', (tester) async {
      await seedOldAgent(version: '1.0.16');
      await pumpSidebar(tester);
      await tester.pump();

      controlClient.applyGate = Completer<void>();
      await tester.tap(find.byKey(const Key('sidebar_old_agent_update_button')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.tap(find.byKey(const Key('dialog_confirm_update_button')));
      await tester.pump();
      expect(controlClient.applyCalls, 1);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);

      controlClient.applyGate!.complete();
      controlClient.applyGate = null;
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(controlClient.applyCalls, 1);
      // The agent now reports the client version: notice gone.
      final updated = device.copyWith(
        hardwareId: 'test-device-id',
        metadata: {...device.metadata!, 'version': '1.0.23'},
      );
      agentRepository.seedAgents([updated], activeAgentId: updated.id);
      agentCubit.emitState(DeviceActive(activeAgent: updated, agents: [updated]));
      await tester.pump();
      expect(find.byKey(const Key('sidebar_old_agent_version_notice')), findsNothing);
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
    });

    testWidgets('a failed apply shows the error and leaves the notice', (tester) async {
      final errors = <String>[];
      ToastUtils.debugOnShowError = errors.add;
      addTearDown(() => ToastUtils.debugOnShowError = null);
      await seedOldAgent(version: '1.0.16');
      await pumpSidebar(tester);
      await tester.pump();

      controlClient.applyError = StateError('apply failed');
      await tester.tap(find.byKey(const Key('sidebar_old_agent_update_button')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.tap(find.byKey(const Key('dialog_confirm_update_button')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));

      expect(controlClient.applyCalls, 1);
      expect(errors, contains(contains('apply failed')));
      expect(find.byKey(const Key('sidebar_old_agent_version_notice')), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
    });

    testWidgets('switching device during the run starts no second run for the new device', (tester) async {
      await seedOldAgent(version: '1.0.16');
      await pumpSidebar(tester);
      await tester.pump();

      controlClient.applyGate = Completer<void>();
      await tester.tap(find.byKey(const Key('sidebar_old_agent_update_button')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.tap(find.byKey(const Key('dialog_confirm_update_button')));
      await tester.pump();
      expect(controlClient.applyCalls, 1);

      final other = DeviceConfig(id: 'device-2', name: 'Other PC', isOnline: true);
      agentRepository.seedAgents([other], activeAgentId: other.id);
      agentCubit.emitState(DeviceActive(activeAgent: other, agents: [other]));
      cacheStore.setActiveDevice(other.id);
      await tester.pump();

      controlClient.applyGate!.complete();
      controlClient.applyGate = null;
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(controlClient.applyCalls, 1);
      expect(controlClient.appliedDeviceIds, [device.id]);
      expect(controlClient.checkCalls, 1, reason: 'no run started for the switched-to device');
      await tester.pump(const Duration(seconds: 5));
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('device B stays idle while A updates in flight, and B can run concurrently', (tester) async {
      final seededA = await seedOldAgent(version: '1.0.16');
      await pumpSidebar(tester);
      await tester.pump();

      controlClient.applyGates[device.id] = Completer<void>();
      await tester.tap(find.byKey(const Key('sidebar_old_agent_update_button')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.tap(find.byKey(const Key('dialog_confirm_update_button')));
      await tester.pump();
      expect(controlClient.applyCalls, 1);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);

      final other = seededA.copyWith(
        id: 'device-2',
        name: 'Other PC',
        hardwareId: 'hw-2',
        metadata: {...device.metadata!, 'version': '1.0.16'},
      );
      final otherSession = Session(
        id: 's-other',
        title: 'Other chat',
        deviceId: other.id,
        createdAt: DateTime(2026, 1, 3),
        updatedAt: DateTime(2026, 1, 3),
        lastMessageAt: DateTime(2026, 1, 3),
      );
      cacheStore.setActiveDevice(other.id);
      cacheStore.applyWorkspacesRefreshed(other.id, [
        workspace,
      ], generation: cacheStore.advanceWorkspacesGeneration(other.id));
      cacheStore.applySessionCreated(other.id, otherSession);
      agentRepository.seedAgents([seededA, other], activeAgentId: other.id);
      agentCubit.emitState(DeviceActive(activeAgent: other, agents: [seededA, other]));
      await tester.pump();

      // B shows its own idle notice: no spinner, button enabled.
      expect(find.byKey(const Key('sidebar_old_agent_version_notice')), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsNothing, reason: 'B is not running');
      expect(
        tester.widget<IconButton>(find.byKey(const Key('sidebar_old_agent_update_button'))).onPressed,
        isNotNull,
      );

      // B starts its own run while A is still in flight.
      controlClient.applyGates[other.id] = Completer<void>();
      await tester.tap(find.byKey(const Key('sidebar_old_agent_update_button')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.tap(find.byKey(const Key('dialog_confirm_update_button')));
      await tester.pump();
      expect(controlClient.appliedDeviceIds, [device.id, other.id]);
      expect(controlClient.checkCalls, 2);

      controlClient.applyGates[device.id]!.complete();
      controlClient.applyGates[other.id]!.complete();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.byType(CircularProgressIndicator), findsNothing);
      await tester.pump(const Duration(seconds: 5));
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('concurrent flow runs resolve with their own device outcomes', (tester) async {
      late BuildContext captured;
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Builder(
            builder: (context) {
              captured = context;
              return const Scaffold();
            },
          ),
        ),
      );
      final flow = getIt<DeviceAgentUpdateFlow>();
      final other = device.copyWith(id: 'device-2', name: 'Other PC');
      controlClient.applyGates[device.id] = Completer<void>();
      controlClient.applyGates[other.id] = Completer<void>();
      final outcomes = <String, String?>{};

      final runA = flow
          .update(context: captured, device: device, inventory: agentRepository)
          .then((outcome) => outcomes['a'] = outcome.deviceId);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.tap(find.byKey(const Key('dialog_confirm_update_button')));
      await tester.pump();

      final runB = flow
          .update(context: captured, device: other, inventory: agentRepository)
          .then((outcome) => outcomes['b'] = outcome.deviceId);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.tap(find.byKey(const Key('dialog_confirm_update_button')));
      await tester.pump();
      expect(controlClient.appliedDeviceIds, [device.id, other.id]);

      controlClient.applyGates[device.id]!.complete();
      controlClient.applyGates[other.id]!.complete();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await runA;
      await runB;
      expect(outcomes, {'a': device.id, 'b': other.id});
      await tester.pump(const Duration(seconds: 5));
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('reopening the sidebar during a run shows the spinner until the run ends', (tester) async {
      await seedOldAgent(version: '1.0.16');
      await pumpSidebar(tester);
      await tester.pump();

      controlClient.applyGate = Completer<void>();
      await tester.tap(find.byKey(const Key('sidebar_old_agent_update_button')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.tap(find.byKey(const Key('dialog_confirm_update_button')));
      await tester.pump();
      expect(find.byType(CircularProgressIndicator), findsOneWidget);

      // Drawer closes (sidebar unmounts) and reopens mid-run.
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      await pumpSidebar(tester);
      await tester.pump();
      expect(
        find.byType(CircularProgressIndicator),
        findsOneWidget,
        reason: 'remounted sidebar reflects the running update',
      );

      controlClient.applyGate!.complete();
      controlClient.applyGate = null;
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.byType(CircularProgressIndicator), findsNothing, reason: 'spinner clears when the run ends');
      expect(
        tester.widget<IconButton>(find.byKey(const Key('sidebar_old_agent_update_button'))).onPressed,
        isNotNull,
      );
      await tester.pump(const Duration(seconds: 5));
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('no old-version notice when the coordinator knows the local agent is source-managed', (tester) async {
      oldDaemon.status = AgentLifecycleStatus.sourceManaged;
      await seedOldAgent(version: '1.0.16');
      await oldCoordinator.checkAndStartLocalDaemon();
      await pumpSidebar(tester);
      await tester.pump();

      expect(find.byKey(const Key('sidebar_old_agent_version_notice')), findsNothing);
    });

    testWidgets('notice button tap target is at least 44px at phone width', (tester) async {
      await setSurfaceSize(tester, const Size(390, 700));
      await seedOldAgent(version: '1.0.16');
      await pumpSidebar(tester, width: 360);
      await tester.pump();

      final size = tester.getSize(find.byKey(const Key('sidebar_old_agent_update_button')));
      expect(size.width, greaterThanOrEqualTo(44));
      expect(size.height, greaterThanOrEqualTo(44));
    });
  });
}

/// Records update calls for the shared agent-update flow tests.
class _FakeDeviceControlClient implements DeviceControlClient {
  int checkCalls = 0;
  int applyCalls = 0;
  final appliedDeviceIds = <String>[];
  Completer<void>? applyGate;
  final applyGates = <String, Completer<void>>{};
  Object? applyError;

  @override
  Future<DeviceUpdateCheckSnapshot> checkForUpdates(DeviceConfig device) async {
    checkCalls++;
    return const DeviceUpdateCheckSnapshot(
      status: 'update_available',
      currentVersion: '1.0.16',
      availableVersion: '1.0.23',
      confirmationToken: 'token',
      manifestRevision: 'rev-1',
      manifestFingerprint: 'fp-1',
    );
  }

  @override
  Future<Map<String, dynamic>> applyUpdate(DeviceConfig device, {required DeviceUpdateCheckSnapshot check}) async {
    applyCalls++;
    appliedDeviceIds.add(device.id);
    await (applyGates[device.id] ?? applyGate)?.future;
    if (applyError != null) throw applyError!;
    return const <String, dynamic>{};
  }

  @override
  Future<DeviceConfig> waitForReconnect({
    required IDeviceRepository inventory,
    required String deviceId,
    String? expectedVersion,
    Duration timeout = const Duration(minutes: 2),
    Duration capabilityRefreshTimeout = DeviceCapabilitiesStore.requestTimeout,
  }) async => DeviceConfig(id: deviceId, name: deviceId);

  @override
  Future<Map<String, dynamic>> restartAgent(DeviceConfig device, {bool force = false}) async =>
      const <String, dynamic>{};
}

/// A running older agent whose begun update fails; the old version stays up.
class _FailedUpdateDaemon implements LocalDaemonController {
  int updateCalls = 0;
  AgentLifecycleStatus status = AgentLifecycleStatus.networkFailed;
  Completer<void>? updateGate;

  @override
  bool get ownsStoppedAgentLifecycle => true;
  @override
  bool get shouldAutoStart => true;
  @override
  bool isServiceInstalled() => true;
  @override
  Future<bool> isDaemonRunning() async => true;
  @override
  Future<Map<String, dynamic>?> getDaemonHealth() async => {'version': '1.0.16'};
  @override
  Future<String?> getDaemonVersion() async => '1.0.16';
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

class _FakeDeviceCapabilitiesCubit extends Cubit<DeviceCapabilitiesState> implements DeviceCapabilitiesCubit {
  _FakeDeviceCapabilitiesCubit(super.initialState);

  @override
  DeviceCapabilitiesStore get capabilities => throw UnimplementedError();

  @override
  DeviceCubit get agentCubit => throw UnimplementedError();

  @override
  Stream<String> get refreshedDevices => const Stream.empty();

  @override
  Future<void> ensureFreshForAgent(DeviceConfig agent, {bool force = false}) async {}
}

class _TestSessionCubit extends SessionCubit {
  _TestSessionCubit({
    required super.agentCubit,
    required super.socketService,
    required super.conversationRepository,
    super.conversationCacheRepository,
  });

  void emitState(SessionState state) {
    emit(state);
  }
}
