import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/data/repositories/conversation_cache_repository.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/domain/models/session.dart';
import 'package:sanad_client/features/conversations/domain/stores/conversation_cache_store.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_messages_cubit.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/devices/domain/stores/device_capabilities_store.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_state.dart';
import 'package:sanad_client/infrastructure/local_tools/workspace_tool_runtime_context.dart';

import '../../helpers/fake_conversation_repository.dart';
import '../../helpers/fake_device_preferences_repository.dart';
import '../../helpers/fake_device_repository.dart';
import '../../helpers/fake_socket.dart';

/// Issue 516 root cause B: the presentation guards must learn about a restored
/// pagination cursor from the store publication, not only from session
/// activation.
void main() {
  late FakeSanadSocketService socket;
  late FakeDeviceRepository agentRepository;
  late FakeDeviceClientRegistry agentClientRegistry;
  late TestDeviceCubit agentCubit;
  late FakeConversationRepository conversationRepository;
  late ConversationCacheRepository conversationCacheRepository;
  late DeviceCapabilitiesStore capabilitiesStore;
  late DeviceConfig agent;
  late Session session;
  late SessionCubit sessionCubit;
  late SessionMessagesCubit messagesCubit;

  setUp(() {
    socket = FakeSanadSocketService()..setConnected(true);
    agentRepository = FakeDeviceRepository();
    agentClientRegistry = FakeDeviceClientRegistry();
    agentCubit = TestDeviceCubit(
      socketService: socket,
      agentRepository: agentRepository,
      agentClientRegistry: agentClientRegistry,
    );
    conversationRepository = FakeConversationRepository();
    conversationCacheRepository = ConversationCacheRepository(
      cache: ConversationCacheStore(),
      transport: conversationRepository,
    );
    capabilitiesStore = DeviceCapabilitiesStore(
      createTestResolver(cloudSocket: socket, localSocket: socket),
    );

    agent = DeviceConfig(id: 'agent-1', name: 'Agent 1', isOnline: true);
    agentRepository.seedAgents([agent], activeAgentId: agent.id);
    session = Session(
      id: 'session-1',
      title: 'Session 1',
      deviceId: agent.id,
      createdAt: DateTime.now(),
      updatedAt: DateTime.now(),
    );
    conversationRepository.seedSessions(agent, [session]);
    agentCubit.emitState(DeviceActive(activeAgent: agent, agents: [agent]));

    sessionCubit = SessionCubit(
      agentCubit: agentCubit,
      socketService: socket,
      conversationRepository: conversationRepository,
      conversationCacheRepository: conversationCacheRepository,
    );
    messagesCubit = SessionMessagesCubit(
      agentCubit: agentCubit,
      sessionCubit: sessionCubit,
      conversationRepository: conversationRepository,
      conversationCacheRepository: conversationCacheRepository,
      preferencesRepository: FakeDevicePreferencesRepository(),
      capabilitiesStore: capabilitiesStore,
      workspaceRuntimeContext: WorkspaceToolRuntimeContext(),
    );
  });

  tearDown(() async {
    await messagesCubit.close();
    await sessionCubit.close();
    await agentCubit.close();
    socket.dispose();
  });

  test('a store publication re-enables older history from the store truth', () async {
    expect(conversationRepository.historyHasMoreValue, isFalse);
    await sessionCubit.selectSession(session);
    await _settle();

    expect(messagesCubit.state.activeSessionId, session.id);
    expect(messagesCubit.state.hasOlderHistory, isFalse);

    // The reconcile restored a cursor and has_more on the store; the store
    // publication is the only signal the presentation layer gets.
    conversationRepository.historyHasMoreValue = true;
    conversationRepository.historyHasNewerValue = false;
    conversationRepository.setMessages(agent, [
      CanonicalEvent(
        id: 'evt-1',
        kind: EventKind.userMessage,
        text: 'older page',
        timestamp: DateTime(2026, 1, 1),
      ),
    ]);
    await _settle();

    expect(messagesCubit.state.hasOlderHistory, isTrue);
    expect(messagesCubit.state.hasNewerHistory, isFalse);
  });

  test('a publication also clears older history when the store reports none', () async {
    conversationRepository.historyHasMoreValue = true;
    await sessionCubit.selectSession(session);
    await _settle();
    expect(messagesCubit.state.hasOlderHistory, isTrue);

    conversationRepository.historyHasMoreValue = false;
    conversationRepository.setMessages(agent, [
      CanonicalEvent(
        id: 'evt-1',
        kind: EventKind.userMessage,
        text: 'the only message',
        timestamp: DateTime(2026, 1, 1),
      ),
    ]);
    await _settle();

    expect(messagesCubit.state.hasOlderHistory, isFalse);
  });
}

Future<void> _settle() async {
  for (var i = 0; i < 4; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}
