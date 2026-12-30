import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/core/di/injection.dart';
import 'package:sanad_client/features/conversations/data/repositories/conversation_cache_repository.dart';
import 'package:sanad_client/features/conversations/domain/models/conversation_draft.dart';
import 'package:sanad_client/features/conversations/domain/models/message_delivery_intent.dart';
import 'package:sanad_client/features/conversations/domain/models/session.dart';
import 'package:sanad_client/features/conversations/domain/models/stop_draft_recovery.dart';
import 'package:sanad_client/features/conversations/domain/stores/conversation_cache_store.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_messages_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/conversation_input_panel.dart';
import 'package:sanad_client/features/devices/data/device_connection_coordinator.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/devices/domain/stores/device_capabilities_store.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_state.dart';

import '../helpers/fake_conversation_repository.dart';
import '../helpers/fake_device_preferences_repository.dart';
import '../helpers/fake_device_repository.dart';
import '../helpers/fake_socket.dart';
import '../helpers/pump_app.dart';

/// F1 (Task 125 round 2): while the composer waits for the daemon to accept a
/// send it shows an acceptance indicator and refuses a second send. A refused
/// turn never produces that acceptance, so the waiting state must end when the
/// daemon answers with a typed refusal, and the user's text must stay editable.
///
/// A queued send (Cmd+Enter during another operation) is the other answer the
/// wait can receive: its canonical acknowledgement ends the wait too, so the
/// composer cannot stay blocked after the daemon accepted the message.
void main() {
  late FakeSanadSocketService socket;
  late FakeDeviceRepository agentRepository;
  late FakeDeviceClientRegistry agentClientRegistry;
  late TestDeviceCubit agentCubit;
  late DeviceCapabilitiesStore capabilities;
  late DeviceConnectionCoordinator resolver;
  late FakeConversationRepository conversationRepository;
  late SessionCubit sessionCubit;
  late SessionMessagesCubit messagesCubit;
  late DeviceConfig agent;
  late ConversationCacheStore cacheStore;
  late ConversationCacheRepository cacheRepository;

  const sessionId = 'session-refused';
  const requestId = 'request-refused-1';
  const text = 'Reply with exactly: G2-S1-MSG1';

  setUp(() async {
    await getIt.reset();
    socket = FakeSanadSocketService();
    socket.setConnected(true);
    socket.autoCapabilitiesPayload = const {
      'supports_workspaces': true,
      'supports_workspace_selection': true,
      'workspace_required': false,
    };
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
    cacheStore = ConversationCacheStore();
    cacheRepository = ConversationCacheRepository(
      cache: cacheStore,
      transport: conversationRepository,
    );
    agent = DeviceConfig(id: 'agent-1', name: 'SanadAgent', isOnline: true);
    agentRepository.seedAgents([agent], activeAgentId: agent.id);
    agentCubit.emitState(DeviceActive(activeAgent: agent, agents: [agent]));
    sessionCubit = SessionCubit(
      agentCubit: agentCubit,
      socketService: socket,
      conversationRepository: conversationRepository,
      conversationCacheRepository: cacheRepository,
    );
    messagesCubit = SessionMessagesCubit(
      agentCubit: agentCubit,
      sessionCubit: sessionCubit,
      conversationRepository: conversationRepository,
      conversationCacheRepository: cacheRepository,
      preferencesRepository: FakeDevicePreferencesRepository(),
    );
  });

  tearDown(() async {
    await messagesCubit.close();
    await sessionCubit.close();
    await agentCubit.close();
    capabilities.dispose();
    resolver.dispose();
    await conversationRepository.dispose();
    cacheStore.dispose();
    socket.dispose();
    await getIt.reset();
  });

  testWidgets('a refused send ends the acceptance wait and keeps the text', (tester) async {
    // The composer had sent this text and is now waiting for canonical
    // acceptance of [requestId], exactly like the live refused first send.
    cacheRepository.setSessionDraft(
      agent.id,
      sessionId,
      ConversationDraft(
        text: text,
        workspaceId: null,
        providerId: null,
        model: null,
        thinkingMode: null,
        permissionMode: null,
        pendingRequestId: requestId,
        updatedAt: DateTime.now().toUtc(),
      ),
    );

    await pumpTestApp(
      tester,
      agentCubit: agentCubit,
      sessionCubit: sessionCubit,
      sessionMessagesCubit: messagesCubit,
      capabilities: capabilities,
      conversationCacheRepository: cacheRepository,
      child: ConversationInputPanel(
        sessionId: sessionId,
        onSendMessage: (_, {intent = MessageDeliveryIntent.auto, sendStamp}) {},
      ),
    );
    await tester.pump();

    expect(
      find.byKey(const Key('send_message_acceptance_indicator')),
      findsOneWidget,
      reason: 'the composer is waiting for the daemon to accept the send',
    );

    // The daemon refused the turn before it started: nothing was accepted.
    cacheRepository.releaseRefusedDraft(agent.id, sessionId, requestId);
    await tester.pump();

    expect(
      find.byKey(const Key('send_message_acceptance_indicator')),
      findsNothing,
      reason: 'no acceptance will ever arrive, so the wait must end',
    );
    expect(
      find.text(text),
      findsOneWidget,
      reason: 'the user’s refused text stays in the composer for a retry',
    );
  });

  testWidgets('a queued acknowledgement ends the acceptance wait', (
    tester,
  ) async {
    // The composer sent this text with Cmd+Enter and waits for acceptance of
    // [requestId] while another operation (a compaction) owns the session.
    cacheRepository.setSessionDraft(
      agent.id,
      sessionId,
      ConversationDraft(
        text: text,
        workspaceId: null,
        providerId: null,
        model: null,
        thinkingMode: null,
        permissionMode: null,
        pendingRequestId: requestId,
        updatedAt: DateTime.now().toUtc(),
      ),
    );

    await pumpTestApp(
      tester,
      agentCubit: agentCubit,
      sessionCubit: sessionCubit,
      sessionMessagesCubit: messagesCubit,
      capabilities: capabilities,
      conversationCacheRepository: cacheRepository,
      child: ConversationInputPanel(
        sessionId: sessionId,
        onSendMessage: (_, {intent = MessageDeliveryIntent.auto, sendStamp}) {},
      ),
    );
    await tester.pump();

    expect(
      find.byKey(const Key('send_message_acceptance_indicator')),
      findsOneWidget,
    );

    // The daemon accepted the message into its FIFO and acknowledged it with
    // the canonical queued user row (the shape the Agent emits).
    socket.debugEmitEvent({
      'device_id': agent.id,
      'event': 'user_message',
      'session_id': sessionId,
      'payload': {
        'session_id': sessionId,
        'request_id': requestId,
        'content': text,
        'metadata': {'queued': true, 'request_id': requestId},
      },
    });
    await tester.pump();
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pump();

    expect(
      find.byKey(const Key('send_message_acceptance_indicator')),
      findsNothing,
      reason: 'the queued acknowledgement is an acceptance, not a refusal',
    );
    expect(
      cacheRepository.sessionDraft(agent.id, sessionId),
      isNull,
      reason: 'the accepted draft releases its pending request',
    );
  });

  testWidgets('Stop recovery of the waiting text lets the next Enter send it', (
    tester,
  ) async {
    // The composer sent this text (Cmd+Enter during a compaction) and waits for
    // acceptance of [requestId]; the draft was cleared on dispatch.
    cacheRepository.setSessionDraft(
      agent.id,
      sessionId,
      ConversationDraft(
        text: '',
        workspaceId: null,
        providerId: null,
        model: null,
        thinkingMode: null,
        permissionMode: null,
        pendingRequestId: requestId,
        updatedAt: DateTime.now().toUtc(),
      ),
    );

    final sent = <String>[];
    messagesCubit.setNextMessagePreferences(
      providerId: 'provider-1',
      model: 'model-1',
    );
    await pumpTestApp(
      tester,
      agentCubit: agentCubit,
      sessionCubit: sessionCubit,
      sessionMessagesCubit: messagesCubit,
      capabilities: capabilities,
      conversationCacheRepository: cacheRepository,
      child: ConversationInputPanel(
        sessionId: sessionId,
        onSendMessage: (value, {intent = MessageDeliveryIntent.auto, sendStamp}) {
          sent.add(value);
        },
      ),
    );
    await tester.pump();

    expect(
      find.byKey(const Key('send_message_acceptance_indicator')),
      findsOneWidget,
    );

    // Stop cancelled the queued send and returned its text to the composer.
    cacheRepository.prependStopRecovery(
      agent.id,
      sessionId,
      stopRequestId: 'stop-1',
      texts: [text],
      requestIds: [requestId],
    );
    await tester.pump();

    expect(
      find.byKey(const Key('send_message_acceptance_indicator')),
      findsNothing,
      reason: 'Stop cancelled the send it was waiting for, so the wait ends',
    );
    expect(
      find.text(text),
      findsOneWidget,
      reason: 'the cancelled message text is back in the composer',
    );

    await tester.tap(find.byKey(const Key('chat_input')));
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();

    expect(
      sent,
      [text],
      reason: 'the next Enter sends the recovered text instead of nothing',
    );
  });

  // Card 698 round 2: text typed just before a queued delete recovery lands
  // must survive it, and the recovery must arrive with it — whichever of the
  // 500 ms draft save and the recovery comes first.
  Future<void> pumpPanelWithMarkedDraft(tester) async {
    final session = Session(
      id: sessionId,
      title: 'Session',
      deviceId: agent.id,
      createdAt: DateTime.utc(2026),
      updatedAt: DateTime.utc(2026),
    );
    conversationRepository.seedSessions(agent, [session]);
    await sessionCubit.selectSession(session);
    cacheRepository.setSessionDraft(
      agent.id,
      sessionId,
      ConversationDraft(
        text: 'saved words',
        workspaceId: null,
        providerId: null,
        model: null,
        thinkingMode: null,
        permissionMode: null,
        updatedAt: DateTime.now().toUtc(),
      ),
    );
    await cacheRepository.markStopRecoveryPendingAndFlush(
      agent.id,
      sessionId,
      'cmd-queued-delete-1',
      ownerToken: 'owner-1',
    );
    await pumpTestApp(
      tester,
      agentCubit: agentCubit,
      sessionCubit: sessionCubit,
      sessionMessagesCubit: messagesCubit,
      capabilities: capabilities,
      conversationCacheRepository: cacheRepository,
      child: ConversationInputPanel(
        sessionId: sessionId,
        onSendMessage: (_, {intent = MessageDeliveryIntent.auto, sendStamp}) {},
      ),
    );
    await tester.pump();
  }

  void emitQueuedDeleteRecovery() {
    conversationRepository.emitStopRecovery(
      StopDraftRecovery(
        sessionId: sessionId,
        stopRequestId: 'cmd-queued-delete-1',
        recoveryReason: 'pending_delete',
        inputs: const [
          RecoveredInput(
            requestId: 'req-queued-1',
            source: 'queued',
            text: 'recovered queued words',
            receivedAt: null,
          ),
        ],
      ),
    );
  }

  Future<void> settleRecovery(tester) async {
    await tester.pump();
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pump();
  }

  testWidgets('recovery inside the draft-save debounce keeps typed text and recovered text', (tester) async {
    await pumpPanelWithMarkedDraft(tester);

    // The user types (the 500 ms save is now pending) ...
    await tester.enterText(find.byKey(const Key('chat_input')), 'saved words typed just now');
    // ... and the queued-delete recovery lands before that save fires.
    emitQueuedDeleteRecovery();
    await settleRecovery(tester);
    // The pending save now fires; it must not overwrite the recovery.
    await tester.pump(const Duration(milliseconds: 600));
    await settleRecovery(tester);

    final draft = cacheRepository.sessionDraft(agent.id, sessionId)!;
    expect(draft.text, contains('recovered queued words'));
    expect(draft.text, contains('typed just now'));
    expect(draft.stopRecoveryOwnerTokens['cmd-queued-delete-1'], 'owner-1');
    expect(draft.appliedStopRecoveryIds, contains('cmd-queued-delete-1'));
    expect(
      conversationRepository.acknowledgedStopRecoveries.single['recoveryOwnerToken'],
      'owner-1',
    );
    final field = tester.widget<TextField>(find.byKey(const Key('chat_input')));
    expect(field.controller!.text, contains('recovered queued words'));
    expect(field.controller!.text, contains('typed just now'));
  });

  testWidgets('a draft save before recovery keeps the owner marker so recovery applies', (tester) async {
    await pumpPanelWithMarkedDraft(tester);

    await tester.enterText(find.byKey(const Key('chat_input')), 'saved words typed just now');
    // The 500 ms save wins this time; it must not erase the owner marker.
    await tester.pump(const Duration(milliseconds: 600));

    emitQueuedDeleteRecovery();
    await settleRecovery(tester);

    final draft = cacheRepository.sessionDraft(agent.id, sessionId)!;
    expect(draft.text, contains('recovered queued words'));
    expect(draft.text, contains('typed just now'));
    expect(
      conversationRepository.acknowledgedStopRecoveries.single['recoveryOwnerToken'],
      'owner-1',
    );
  });
}
