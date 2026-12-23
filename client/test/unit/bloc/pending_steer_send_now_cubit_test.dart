import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/data/repositories/conversation_cache_repository.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/domain/models/conversation_draft.dart';
import 'package:sanad_client/features/conversations/domain/models/pending_steer_send_now_result.dart';
import 'package:sanad_client/features/conversations/domain/models/session.dart';
import 'package:sanad_client/features/conversations/domain/stores/conversation_cache_store.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_messages_cubit.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/devices/domain/stores/device_capabilities_store.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_state.dart';
import 'package:sanad_client/infrastructure/local_tools/workspace_tool_runtime_context.dart';
import 'package:sanad_client/utils/toast_utils.dart';

import '../../helpers/fake_conversation_repository.dart';
import '../../helpers/fake_device_preferences_repository.dart';
import '../../helpers/fake_device_repository.dart';
import '../../helpers/fake_socket.dart';

void main() {
  late FakeSanadSocketService socket;
  late FakeDeviceRepository agentRepository;
  late FakeDeviceClientRegistry agentClientRegistry;
  late TestDeviceCubit agentCubit;
  late FakeConversationRepository conversationRepository;
  late ConversationCacheStore conversationCacheStore;
  late ConversationCacheRepository conversationCacheRepository;
  late FakeDevicePreferencesRepository preferencesRepository;
  late DeviceCapabilitiesStore capabilitiesStore;
  late WorkspaceToolRuntimeContext workspaceRuntimeContext;
  late DeviceConfig agent;
  late Session session;
  late SessionCubit sessionCubit;
  late SessionMessagesCubit messagesCubit;

  CanonicalEvent pendingEvent({String messageId = 'message-1', String requestId = 'steer-1'}) =>
      CanonicalEvent(
        id: 'user_$requestId',
        kind: EventKind.userMessage,
        text: 'pending steer',
        timestamp: DateTime.utc(2026, 12, 15),
        sessionId: session.id,
        metadata: {
          'request_id': requestId,
          'message_id': messageId,
          'pending_steer_state': 'pending',
          'revision': 1,
        },
      );

  PendingSteerSendNowResult result({
    required String outcome,
    String requestId = 'command-1',
    String targetMessageId = 'message-1',
    String? errorCode,
  }) => PendingSteerSendNowResult(
    requestId: requestId,
    sessionId: session.id,
    targetMessageId: targetMessageId,
    outcome: PendingSteerSendNowOutcome.fromWire(outcome),
    errorCode: errorCode,
  );

  Future<void> selectPendingSession() async {
    await sessionCubit.selectSession(session);
    await Future<void>.delayed(Duration.zero);
    conversationRepository.setMessages(agent, [pendingEvent()]);
    await Future<void>.delayed(Duration.zero);
  }

  setUp(() async {
    socket = FakeSanadSocketService()..setConnected(true);
    socket.autoCapabilitiesPayload = const {'pending_steer_send_now_v1': true};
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
    preferencesRepository = FakeDevicePreferencesRepository();
    final resolver = createTestResolver(cloudSocket: socket, localSocket: socket);
    capabilitiesStore = DeviceCapabilitiesStore(resolver);
    workspaceRuntimeContext = WorkspaceToolRuntimeContext();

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
    await capabilitiesStore.ensureFreshForAgent(agent, force: true);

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
      preferencesRepository: preferencesRepository,
      capabilitiesStore: capabilitiesStore,
      workspaceRuntimeContext: workspaceRuntimeContext,
    );
  });

  tearDown(() async {
    await messagesCubit.close();
    await sessionCubit.close();
    await agentCubit.close();
    capabilitiesStore.dispose();
    socket.dispose();
  });

  test('send-now is intent-only, in-flight per target, and ignores duplicate presses', () async {
    await selectPendingSession();
    conversationCacheRepository.setSessionDraft(
      agent.id,
      session.id,
      ConversationDraft.empty().copyWith(text: 'keep my draft'),
    );
    expect(messagesCubit.state.activeSessionId, session.id);
    expect(conversationRepository.sendPendingSteerNowRequests, isEmpty);

    await messagesCubit.sendPendingSteerNow(messageId: 'message-1');

    expect(conversationRepository.sendPendingSteerNowRequests, hasLength(1));
    final request = conversationRepository.sendPendingSteerNowRequests.single;
    expect(request['device_id'], agent.id);
    expect(request['session_id'], session.id);
    expect(request['message_id'], 'message-1');
    expect(request['request_id'], isNotEmpty);
    expect(
      messagesCubit.state.pendingSteerSendNowInFlightMessageIds,
      contains('message-1'),
    );
    expect(messagesCubit.state.messages, hasLength(1));
    expect(messagesCubit.state.messages.single.metadata?['pending_steer_state'], 'pending');
    expect(conversationRepository.stopCalls, 0);
    expect(conversationRepository.steerMessageRequests, isEmpty);
    expect(conversationRepository.sentMessages, isEmpty);
    expect(
      conversationCacheRepository.sessionDraft(agent.id, session.id)?.text,
      'keep my draft',
    );

    await messagesCubit.sendPendingSteerNow(messageId: 'message-1');
    expect(conversationRepository.sendPendingSteerNowRequests, hasLength(1));
    expect(
      conversationCacheRepository.sessionDraft(agent.id, session.id)?.text,
      'keep my draft',
    );
  });

  test('authoritative result settles in-flight; error keeps the row retryable', () async {
    await selectPendingSession();
    await messagesCubit.sendPendingSteerNow(messageId: 'message-1');
    expect(
      messagesCubit.state.pendingSteerSendNowInFlightMessageIds,
      contains('message-1'),
    );

    // A multi-client result for the same target settles the local intent even
    // when another client issued the command request id.
    conversationRepository.emitPendingSteerSendNowResult(
      result(outcome: 'already_delivered', requestId: 'other-client-command'),
    );
    await Future<void>.delayed(Duration.zero);
    expect(messagesCubit.state.pendingSteerSendNowInFlightMessageIds, isEmpty);
    expect(messagesCubit.state.messages, hasLength(1));

    await messagesCubit.sendPendingSteerNow(messageId: 'message-1');
    expect(
      messagesCubit.state.pendingSteerSendNowInFlightMessageIds,
      contains('message-1'),
    );
    conversationRepository.emitPendingSteerSendNowResult(
      result(outcome: 'error', errorCode: 'storage_unavailable'),
    );
    await Future<void>.delayed(Duration.zero);
    expect(messagesCubit.state.pendingSteerSendNowInFlightMessageIds, isEmpty);
    expect(messagesCubit.state.messages.single.metadata?['pending_steer_state'], 'pending');
    expect(conversationRepository.stopCalls, 0);
    expect(conversationRepository.steerMessageRequests, isEmpty);
    expect(conversationRepository.sentMessages, isEmpty);
  });

  test('authoritative pending-change removal clears in-flight without a result', () async {
    await selectPendingSession();
    await messagesCubit.sendPendingSteerNow(messageId: 'message-1');
    expect(
      messagesCubit.state.pendingSteerSendNowInFlightMessageIds,
      contains('message-1'),
    );

    conversationRepository.setMessages(agent, const []);
    await Future<void>.delayed(Duration.zero);

    expect(messagesCubit.state.pendingSteerSendNowInFlightMessageIds, isEmpty);
    expect(messagesCubit.state.messages, isEmpty);
  });

  test('capability-absent daemon sends no command and composes no fallback', () async {
    socket.autoCapabilitiesPayload = const <String, dynamic>{};
    await capabilitiesStore.ensureFreshForAgent(agent, force: true);
    await selectPendingSession();
    expect(capabilitiesStore.getForAgent(agent.id).supportsPendingSteerSendNow, isFalse);

    await messagesCubit.sendPendingSteerNow(messageId: 'message-1');

    expect(conversationRepository.sendPendingSteerNowRequests, isEmpty);
    expect(messagesCubit.state.pendingSteerSendNowInFlightMessageIds, isEmpty);
    expect(messagesCubit.state.messages.single.metadata?['pending_steer_state'], 'pending');
    expect(conversationRepository.stopCalls, 0);
    expect(conversationRepository.steerMessageRequests, isEmpty);
    expect(conversationRepository.sentMessages, isEmpty);
    expect(conversationRepository.stoppedSessionIds, isEmpty);
  });

  test('a running compaction keeps Send now on the pending row: one intent, no Stop, no resend', () async {
    await sessionCubit.selectSession(session);
    await Future<void>.delayed(Duration.zero);
    conversationRepository.setMessages(agent, [
      CanonicalEvent(
        id: 'compaction_cmp-running',
        kind: EventKind.informational,
        status: EventStatus.running,
        text: 'Context compacting',
        timestamp: DateTime.utc(2026, 12, 15),
        sessionId: session.id,
        metadata: const {
          'compaction_event': true,
          'compaction_id': 'cmp-running',
          'compaction_status': 'running',
          'compaction_trigger': 'manual',
        },
      ),
      pendingEvent(),
    ]);
    await Future<void>.delayed(Duration.zero);

    final notices = <String>[];
    ToastUtils.debugOnShowInfo = notices.add;
    ToastUtils.debugOnShowError = notices.add;
    addTearDown(() {
      ToastUtils.debugOnShowInfo = null;
      ToastUtils.debugOnShowError = null;
    });

    await messagesCubit.sendPendingSteerNow(messageId: 'message-1');

    expect(conversationRepository.sendPendingSteerNowRequests, hasLength(1));
    expect(conversationRepository.stopCalls, 0);
    expect(conversationRepository.steerMessageRequests, isEmpty);
    expect(conversationRepository.sentMessages, isEmpty);

    final delivered = pendingEvent().copyWith(
      metadata: {...pendingEvent().metadata!, 'pending_steer_state': 'delivered'},
    );
    conversationRepository.setMessages(agent, [delivered]);
    await Future<void>.delayed(Duration.zero);

    expect(
      messagesCubit.state.messages.where((event) => event.metadata?['pending_steer_state'] == 'pending'),
      isEmpty,
    );
    expect(messagesCubit.state.messages, hasLength(1));
    expect(notices, isEmpty);
  });

  test('disconnected repository rejection clears in-flight without fallback', () async {
    await selectPendingSession();
    conversationRepository.sendPendingSteerNowDisconnected = true;

    await messagesCubit.sendPendingSteerNow(messageId: 'message-1');

    expect(conversationRepository.sendPendingSteerNowRequests, hasLength(1));
    expect(messagesCubit.state.pendingSteerSendNowInFlightMessageIds, isEmpty);
    expect(conversationRepository.stopCalls, 0);
    expect(conversationRepository.steerMessageRequests, isEmpty);
    expect(conversationRepository.sentMessages, isEmpty);
  });
}
