import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/data/repositories/conversation_cache_repository.dart';
import 'package:sanad_client/features/conversations/domain/models/conversation_resource_state.dart';
import 'package:sanad_client/features/conversations/domain/models/device_conversation_cache_snapshot.dart';
import 'package:sanad_client/features/conversations/domain/models/session.dart';
import 'package:sanad_client/features/conversations/domain/models/sidebar_conversation_group.dart';
import 'package:sanad_client/features/conversations/domain/stores/conversation_cache_store.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/sidebar/sidebar_conversation_row.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/sidebar/sidebar_sections.dart';
import 'package:sanad_client/features/devices/domain/models/capability.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/devices/domain/stores/device_capabilities_store.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_capabilities_cubit.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_capabilities_state.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_cubit.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_state.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:sanad_client/utils/toast_utils.dart';

import '../../../../../helpers/fake_conversation_repository.dart';
import '../../../../../helpers/fake_device_repository.dart';
import '../../../../../helpers/fake_socket.dart';
import '../../../../../helpers/pump_app.dart';

/// The sidebar's delete confirmation (issue #489): confirming closes the dialog
/// as soon as the intent is accepted, the deletion runs behind it, a refusal is
/// still announced, and the row leaves the list exactly once.
void main() {
  late FakeSanadSocketService socket;
  late FakeDeviceRepository agentRepository;
  late FakeDeviceClientRegistry agentClientRegistry;
  late TestDeviceCubit agentCubit;
  late FakeConversationRepository conversationRepository;
  late ConversationCacheStore cacheStore;
  late ConversationCacheRepository cacheRepository;
  late _TestSessionCubit sessionCubit;
  late _StaticCapabilitiesCubit capabilitiesCubit;
  late DeviceConfig agent;
  late Session firstSession;
  late Session secondSession;
  late List<String> errors;

  setUp(() async {
    errors = <String>[];
    ToastUtils.debugOnShowError = errors.add;
    socket = FakeSanadSocketService()..setConnected(true);
    agentRepository = FakeDeviceRepository();
    agentClientRegistry = FakeDeviceClientRegistry();
    agentCubit = TestDeviceCubit(
      socketService: socket,
      agentRepository: agentRepository,
      agentClientRegistry: agentClientRegistry,
    );
    agent = DeviceConfig(
      id: 'agent-1',
      name: 'SanadAgent',
      metadata: const {
        'is_local_reachable': true,
        'preferred_connection_scope': 'local',
        'is_local_candidate': true,
      },
      isOnline: true,
    );
    firstSession = Session(
      id: 'session-1',
      title: 'First session',
      deviceId: agent.id,
      createdAt: DateTime(2026, 1, 1),
      updatedAt: DateTime(2026, 1, 1),
    );
    secondSession = Session(
      id: 'session-2',
      title: 'Second session',
      deviceId: agent.id,
      createdAt: DateTime(2026, 1, 2),
      updatedAt: DateTime(2026, 1, 2),
    );
    agentRepository.seedAgents([agent], activeAgentId: agent.id);
    conversationRepository = FakeConversationRepository();
    conversationRepository.seedSessions(agent, <Session>[firstSession, secondSession]);
    agentCubit.emitState(DeviceActive(activeAgent: agent, agents: [agent]));
    cacheStore = ConversationCacheStore();
    cacheStore.setActiveDevice(agent.id);
    cacheStore.applySessionCreated(agent.id, firstSession);
    cacheStore.applySessionCreated(agent.id, secondSession);
    cacheRepository = ConversationCacheRepository(
      cache: cacheStore,
      transport: conversationRepository,
    );
    sessionCubit = _TestSessionCubit(
      agentCubit: agentCubit,
      socketService: socket,
      conversationRepository: conversationRepository,
      conversationCacheRepository: cacheRepository,
    );
    capabilitiesCubit = _StaticCapabilitiesCubit(
      DeviceCapabilitiesState(
        capabilitiesByAgentId: {
          agent.id: const Capability(
            supportsUpdateSessionName: true,
            supportsDeleteSession: true,
          ),
        },
      ),
    );
    await Future<void>.delayed(Duration.zero);
  });

  tearDown(() async {
    ToastUtils.debugOnShowError = null;
    SidebarConversationRow.debugOnSessionRowBuild = null;
    await sessionCubit.close();
    await capabilitiesCubit.close();
    await agentCubit.close();
    await conversationRepository.dispose();
    socket.dispose();
  });

  /// The unscoped conversation list as the sidebar renders it, fed by the cache.
  Widget sidebarRows() {
    return StreamBuilder<DeviceConversationCacheSnapshot>(
      stream: cacheRepository.snapshotStream,
      builder: (context, snapshot) => SidebarUnscopedConversationsSection(
        device: agent,
        group: SidebarConversationGroup(
          workspaceId: null,
          workspaceName: null,
          workspacePath: null,
          sessions: cacheRepository.sessionsForDevice(agent.id),
          state: ConversationResourceState.ready,
          hasMore: false,
          isLoadingMore: false,
        ),
        onLoadMore: () {},
        onRetry: () {},
        onNewConversation: () {},
        onSessionSelected: (_) {},
      ),
    );
  }

  Future<void> pumpSidebar(WidgetTester tester) async {
    await pumpTestApp(
      tester,
      locale: const Locale('en'),
      agentCubit: agentCubit,
      sessionCubit: sessionCubit,
      deviceCapabilitiesCubit: capabilitiesCubit,
      conversationCacheRepository: cacheRepository,
      conversationRepository: conversationRepository,
      wrapWithToastification: true,
      child: sidebarRows(),
    );
    await tester.pumpAndSettle();
    expect(find.text('First session'), findsOneWidget);
  }

  /// Long-presses the row (the platform-independent options affordance) and
  /// confirms deletion in the dialog the row opens.
  Future<void> confirmDelete(WidgetTester tester, {String title = 'First session'}) async {
    await tester.longPress(find.text(title));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(ListTile, 'Delete'));
    await tester.pumpAndSettle();
    expect(find.text('Delete Session'), findsOneWidget);
    await tester.tap(find.byKey(const Key('conversation_delete_confirm_btn')));
  }

  testWidgets('confirming closes the dialog before the delete round-trip returns', (tester) async {
    final roundTrip = Completer<void>();
    conversationRepository.deleteSessionHandler = (device, sessionId) => roundTrip.future;
    await pumpSidebar(tester);

    await confirmDelete(tester);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));

    expect(roundTrip.isCompleted, isFalse, reason: 'the deletion is still in flight');
    expect(find.text('Delete Session'), findsNothing, reason: 'the dialog never waits for the delete');
    expect(find.text('First session'), findsOneWidget, reason: 'the row leaves only when the daemon confirms');

    roundTrip.complete();
    await tester.pumpAndSettle();

    expect(find.text('First session'), findsNothing);
  });

  testWidgets('a refused delete still closes the dialog and announces the failure', (tester) async {
    final l10n = await AppLocalizations.delegate.load(const Locale('en'));
    conversationRepository.deleteSessionHandler = (device, sessionId) async {
      throw StateError('The daemon did not confirm the deletion');
    };
    await pumpSidebar(tester);

    await confirmDelete(tester);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));

    expect(find.text('Delete Session'), findsNothing, reason: 'a refusal must not keep the dialog alive');
    expect(errors, <String>[l10n.conversationDeleteFailed]);
    expect(find.text('First session'), findsOneWidget, reason: 'the refused deletion leaves the conversation in place');

    // The announcement is a toast with its own auto-close timer; let it finish
    // so the test leaves no pending timer behind.
    await tester.pump(ToastUtils.defaultDuration);
    await tester.pumpAndSettle();
  });

  testWidgets('the deleted row disappears once and is never reinserted', (tester) async {
    await pumpSidebar(tester);
    final sectionRefreshesBeforeDelete = conversationRepository.refreshSessionQueries.length;

    await confirmDelete(tester);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpAndSettle();

    expect(find.text('First session'), findsNothing);
    expect(find.text('Second session'), findsOneWidget, reason: 'only the confirmed conversation goes');
    expect(cacheRepository.sessionsForDevice(agent.id).map((session) => session.id), <String>[secondSession.id]);
    expect(errors, isEmpty);
    expect(
      conversationRepository.refreshSessionQueries,
      hasLength(sectionRefreshesBeforeDelete),
      reason: 'the row leaves the sidebar locally; a delete never issues a session-list refresh',
    );

    final rebuilds = <String>[];
    SidebarConversationRow.debugOnSessionRowBuild = (deviceId, sessionId) => rebuilds.add(sessionId);
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 1));

    expect(rebuilds, isNot(contains(firstSession.id)));
    expect(find.text('First session'), findsNothing);
  });
}

class _StaticCapabilitiesCubit extends Cubit<DeviceCapabilitiesState> implements DeviceCapabilitiesCubit {
  _StaticCapabilitiesCubit(super.initialState);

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
}
