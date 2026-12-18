import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/data/mappers/unified_device_mapper.dart';
import 'package:sanad_client/features/conversations/data/repositories/conversation_cache_repository.dart';
import 'package:sanad_client/features/conversations/domain/models/device_workspace.dart';
import 'package:sanad_client/features/conversations/domain/models/session.dart';
import 'package:sanad_client/features/conversations/domain/stores/conversation_cache_store.dart';
import 'package:sanad_client/features/conversations/domain/stores/device_conversation_store.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_messages_cubit.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_state.dart';

import '../../helpers/fake_conversation_repository.dart';
import '../../helpers/fake_device_preferences_repository.dart';
import '../../helpers/fake_device_repository.dart';
import '../../helpers/fake_socket.dart';

/// Pinned-client guard for early root acceptance dispositions: duplicate,
/// conflict and expired dispositions arrive as typed `final_answer` refusals
/// with their request-correlated `error_code`; every one must release the
/// matching acceptance waiter without a timeline error row or stale wait.
void main() {
  late FakeSanadSocketService socket;
  late FakeDeviceRepository agentRepository;
  late FakeDeviceClientRegistry agentClientRegistry;
  late TestDeviceCubit agentCubit;
  late FakeConversationRepository conversationRepository;
  late ConversationCacheStore conversationCacheStore;
  late ConversationCacheRepository conversationCacheRepository;
  late SessionCubit sessionCubit;
  late SessionMessagesCubit messagesCubit;
  late DeviceConfig agent;

  const text = 'Reply with exactly: G2-S1-MSG1';
  final session = Session(
    id: 'session-refused',
    title: text,
    deviceId: 'agent-1',
    createdAt: DateTime(2026, 1, 1),
    updatedAt: DateTime(2026, 1, 1),
  );

  setUp(() {
    socket = FakeSanadSocketService();
    socket.setConnected(true);
    socket.autoCapabilitiesPayload = const {
      'supports_workspaces': true,
      'workspace_required': true,
      'supports_workspace_selection': true,
      'local_tool_runtime_scope': 'workspace',
      'tool_protocol_version': 'tools.v2',
    };
    agentRepository = FakeDeviceRepository();
    agentClientRegistry = FakeDeviceClientRegistry();
    agentCubit = TestDeviceCubit(
      socketService: socket,
      agentRepository: agentRepository,
      agentClientRegistry: agentClientRegistry,
    );
    conversationRepository = FakeConversationRepository();
    conversationCacheStore = ConversationCacheStore();
    conversationCacheRepository = ConversationCacheRepository(
      cache: conversationCacheStore,
      transport: conversationRepository,
    );
    agent = DeviceConfig(id: 'agent-1', name: 'Computer', isOnline: true);
    agentRepository.seedAgents([agent], activeAgentId: agent.id);
    conversationRepository.seedSessions(agent, [session]);
    conversationRepository.getWorkspacesHandler = (_) async => const [
      DeviceWorkspace(
        id: 'workspace-gone',
        name: 'g2-live-r1-ws',
        path: '/tmp/g2-live-r1-ws',
      ),
    ];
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
    );
  });

  tearDown(() async {
    await messagesCubit.close();
    await sessionCubit.close();
    await agentCubit.close();
    await conversationRepository.dispose();
    conversationCacheStore.dispose();
    socket.dispose();
  });

  Future<void> settle() async {
    for (var i = 0; i < 8; i++) {
      await Future<void>.delayed(Duration.zero);
    }
  }

  /// Sends the first message of a New Conversation and returns the request id
  /// the client is now waiting to see accepted.
  Future<String> sendFirstMessage() async {
    conversationCacheRepository.setNewConversationDraft(
      agent.id,
      text: text,
      workspaceId: 'workspace-gone',
    );
    await settle();
    expect(await messagesCubit.sendMessage(text), isTrue);
    await settle();
    final draft = conversationCacheRepository.sessionDraft(
      agent.id,
      'session-1',
    );
    expect(
      draft?.pendingRequestId,
      'fake-request-1',
      reason: 'the send awaits canonical acceptance',
    );
    return draft!.pendingRequestId!;
  }

  /// The wire envelope the gateway bridge emits for one acceptance
  /// disposition: an existing request-correlated `session.message_classified`
  /// command result, never a conversation-stream `final_answer`.
  Map<String, dynamic> dispositionEnvelope({
    required String requestId,
    required String code,
  }) => {
    'device_id': agent.id,
    'hardware_id': agent.id,
    'type': 'event',
    'event': 'session.message_classified',
    'session_id': 'session-1',
    'request_id': requestId,
    'event_id': 'evt-disposition-$code',
    'payload': {
      'session_id': 'session-1',
      'request_id': requestId,
      'classification': 'rejected',
      'code': code,
      'outcome': code,
      'target_request_id': requestId,
      'target_turn_id': 'turn-disposition-$code',
      'target_message_id': 'message-disposition-$code',
    },
  };

  for (final code in const [
    'duplicate_request',
    'request_id_conflict',
    'acceptance_evidence_expired',
  ]) {
    test('$code releases the matching waiter without an error timeline row', () async {
      final pendingRequestId = await sendFirstMessage();

      final envelope = dispositionEnvelope(
        requestId: pendingRequestId,
        code: code,
      );
      final mapped = UnifiedDeviceMapper().mapLiveEvent(envelope);
      expect(
        mapped,
        isNull,
        reason: 'a command-result disposition is not a live timeline event',
      );
      final store = DeviceConversationStore()
        ..adoptCreatedSession(createdSessionId: 'session-1', requestId: null);
      if (mapped != null) store.apply(mapped);
      store.setHistory(const []);
      expect(
        store.currentMessages,
        isEmpty,
        reason: 'no timeline row or retained refusal survives hydration',
      );
      store.dispose();
      sessionCubit.handleGlobalSessionEventForTesting(envelope);
      await settle();

      final released = conversationCacheRepository.sessionDraft(
        agent.id,
        'session-1',
      );
      expect(
        released?.pendingRequestId,
        isNull,
        reason: 'the bounded disposition terminates the acceptance wait',
      );
      expect(released?.text, text);
      expect(
        messagesCubit.state.messages,
        isEmpty,
        reason: 'no timeline row is added for a command-result disposition',
      );
      final hydrated = conversationRepository.currentMessages(agent);
      expect(
        hydrated,
        isEmpty,
        reason: 'no retained refusal survives hydration',
      );
    });
  }
}
