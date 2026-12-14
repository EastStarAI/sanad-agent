import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/data/repositories/conversation_cache_repository.dart';
import 'package:sanad_client/features/conversations/domain/models/device_workspace.dart';
import 'package:sanad_client/features/conversations/domain/models/device_suspended_request.dart';
import 'package:sanad_client/features/conversations/domain/models/session.dart';
import 'package:sanad_client/features/conversations/domain/models/session_attention_state.dart';
import 'package:sanad_client/features/conversations/domain/models/session_execution_snapshot.dart';
import 'package:sanad_client/features/conversations/domain/stores/conversation_cache_store.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_sidebar_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_state.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/conversation_state_indicator.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/sidebar/device_workspace_sidebar.dart';
import 'package:sanad_client/features/devices/data/device_connection_coordinator.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/devices/domain/stores/device_capabilities_store.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_state.dart';
import 'package:sanad_client/features/home/data/sidebar_preferences.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/fake_conversation_repository.dart';
import '../helpers/fake_device_repository.dart';
import '../helpers/fake_socket.dart';
import '../helpers/pump_app.dart';

class _TestSessionCubit extends SessionCubit {
  _TestSessionCubit({
    required super.agentCubit,
    required super.socketService,
    required super.conversationRepository,
    required super.conversationCacheRepository,
  });

  void emitState(SessionState state) {
    emit(state);
  }
}

/// The two list shapes are peer groupings of one conversation set.
///
/// Flat mode must render every conversation of the active device exactly once,
/// with the workspace name under the title, and must hide the workspace tree
/// instead of stacking above it.
void main() {
  late FakeSanadSocketService socket;
  late FakeDeviceRepository agentRepository;
  late FakeDeviceClientRegistry clientRegistry;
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
    clientRegistry = FakeDeviceClientRegistry();
    agentCubit = TestDeviceCubit(
      socketService: socket,
      agentRepository: agentRepository,
      agentClientRegistry: clientRegistry,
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

    final scoped = Session(
      id: 's-scoped',
      title: 'Scoped chat',
      deviceId: device.id,
      workspaceId: 'ws-1',
      workspaceName: 'Project A',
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
    cacheStore.applyWorkspacesRefreshed(
      device.id,
      [workspace],
      generation: cacheStore.advanceWorkspacesGeneration(device.id),
    );
    cacheStore.applySessionCreated(device.id, scoped);
    cacheStore.applySessionCreated(device.id, unscoped);
    sessionSidebarCubit = SessionSidebarCubit(cacheRepository: cacheRepository);
    await Future<void>.delayed(Duration.zero);

    SharedPreferences.setMockInitialValues(<String, Object>{});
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

  Future<void> pumpSidebar(WidgetTester tester) {
    return pumpTestApp(
      tester,
      agentCubit: agentCubit,
      sessionCubit: sessionCubit,
      sessionSidebarCubit: sessionSidebarCubit,
      capabilities: capabilities,
      conversationCacheRepository: cacheRepository,
      conversationRepository: conversationRepository,
      child: const SizedBox(
        width: 320,
        height: 640,
        child: DeviceWorkspaceSidebar(showChrome: false, key: Key('sidebar')),
      ),
    );
  }

  testWidgets('workspace mode shows the tree and the no-workspace group', (tester) async {
    await pumpSidebar(tester);
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('sidebar_view_mode_switch')), findsOneWidget);
    expect(find.byKey(const ValueKey('workspace-group:ws-1')), findsOneWidget);
    expect(find.text('No workspace'), findsOneWidget);
  });

  testWidgets('all-conversations mode lists every conversation once and hides the tree', (tester) async {
    await pumpSidebar(tester);
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('sidebar_view_mode_all')));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('sidebar_recent_list')), findsOneWidget);
    expect(find.text('Scoped chat'), findsOneWidget);
    expect(find.text('Free chat'), findsOneWidget);
    // The workspace name is the metadata line of the scoped row.
    expect(find.textContaining('Project A'), findsOneWidget);
    // The tree is replaced, not stacked: no workspace group, no no-workspace group.
    expect(find.byKey(const ValueKey('workspace-group:ws-1')), findsNothing);
    expect(find.text('No workspace'), findsNothing);
  });

  testWidgets('the all-conversations list shows the live conversation state, not just a title', (tester) async {
    await pumpSidebar(tester);
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('sidebar_view_mode_all')));
    await tester.pumpAndSettle();

    sessionCubit.emitState(
      sessionCubit.state.copyWith(
        attentionStates: {
          device.id: {
            's-scoped': _attention('s-scoped', request: _request('s-scoped', toolName: 'system_ask_user')),
          },
        },
      ),
    );
    // The list rebuilds through its own animation column, so let the frame
    // that carries the new attention land before asserting.
    await tester.pump();
    await tester.pump();

    // The flat list binds its rows to the same attention slice as the window,
    // so the same question renders here without a second implementation.
    expect(
      find.descendant(of: find.byKey(const Key('sidebar_recent_list')), matching: find.byType(ConversationStateIndicator)),
      findsNWidgets(2),
    );
    expect(find.byIcon(Icons.help_outline), findsOneWidget);
  });

  testWidgets('switching back restores the workspace tree unchanged', (tester) async {
    await pumpSidebar(tester);
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('sidebar_view_mode_all')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('sidebar_view_mode_workspaces')));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('sidebar_recent_list')), findsNothing);
    expect(find.byKey(const ValueKey('workspace-group:ws-1')), findsOneWidget);
    expect(find.text('No workspace'), findsOneWidget);
  });

  testWidgets('an unresolved workspace shows its folder, never its identifier', (tester) async {
    const opaqueId = 'c4963f85-df10-4897-90f-8c5addec8cf2';
    final opaqueSession = Session(
      id: 's-opaque',
      title: 'Probe 440 run',
      deviceId: device.id,
      workspaceId: opaqueId,
      workspaceName: opaqueId,
      createdAt: DateTime(2026, 1, 3),
      updatedAt: DateTime(2026, 1, 3),
      lastMessageAt: DateTime(2026, 1, 3),
    );
    final folderOnly = Session(
      id: 's-folder',
      title: 'Probe 440 rerun',
      deviceId: device.id,
      workspaceId: opaqueId,
      workspaceName: opaqueId,
      workspacePath: '/home/sanad/projects/prompt-test',
      createdAt: DateTime(2026, 1, 4),
      updatedAt: DateTime(2026, 1, 4),
      lastMessageAt: DateTime(2026, 1, 4),
    );
    conversationRepository.seedSessions(device, [opaqueSession, folderOnly]);
    cacheStore.applySessionCreated(device.id, opaqueSession);
    cacheStore.applySessionCreated(device.id, folderOnly);

    await pumpSidebar(tester);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('sidebar_view_mode_all')));
    await tester.pumpAndSettle();

    // The live report showed `1w · c4963f85-…` here.
    expect(find.textContaining(opaqueId), findsNothing);
    expect(find.textContaining('prompt-test'), findsOneWidget);
    expect(find.text('Probe 440 run'), findsOneWidget);
  });

  test('the selected mode is remembered across launches', () async {
    final preferences = SidebarPreferences(await SharedPreferences.getInstance());

    expect(preferences.sidebarViewMode, SidebarViewMode.workspaces);

    await preferences.setSidebarViewMode(SidebarViewMode.allConversations);

    expect(preferences.sidebarViewMode, SidebarViewMode.allConversations);
  });
}

SessionAttentionState _attention(String sessionId, {DeviceSuspendedRequest? request}) => SessionAttentionState(
  sessionId: sessionId,
  executionSnapshot: SessionExecutionSnapshot(
    sessionId: sessionId,
    state: SessionExecutionState.running,
    workItemId: 'work-$sessionId',
    requestId: 'request-$sessionId',
    revision: 1,
    updatedAt: null,
  ),
  runtimeNotice: null,
  pendingSuspendedRequest: request,
);

DeviceSuspendedRequest _request(String sessionId, {String toolName = 'shell'}) => DeviceSuspendedRequest(
  requestId: 'permission-$sessionId',
  sessionId: sessionId,
  toolName: toolName,
  permissionClass: 'workspace_write',
  scope: 'workspace',
  workspaceId: null,
  workspaceName: null,
  workspacePath: null,
  toolInput: const {},
  tool: const {},
);
