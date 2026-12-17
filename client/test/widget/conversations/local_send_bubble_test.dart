import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/core/di/injection.dart';
import 'package:sanad_client/features/conversations/data/repositories/conversation_cache_repository.dart';
import 'package:sanad_client/features/conversations/domain/models/conversation_draft.dart';
import 'package:sanad_client/features/conversations/domain/models/message_delivery_intent.dart';
import 'package:sanad_client/features/conversations/domain/stores/composer_outbox.dart';
import 'package:sanad_client/features/conversations/domain/stores/conversation_cache_store.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_messages_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/conversation_input_panel.dart';
import 'package:sanad_client/features/devices/data/device_connection_coordinator.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/devices/domain/stores/device_capabilities_store.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_state.dart';

import '../../helpers/fake_conversation_repository.dart';
import '../../helpers/fake_device_preferences_repository.dart';
import '../../helpers/fake_device_repository.dart';
import '../../helpers/fake_socket.dart';
import '../../helpers/pump_app.dart';

class _SeededOutboxPersistence implements ComposerOutboxPersistence {
  _SeededOutboxPersistence([List<ComposerOutboxEntry>? seeded]) : stored = List.of(seeded ?? const []);

  List<ComposerOutboxEntry> stored;

  @override
  Future<List<ComposerOutboxEntry>> load() async => List.of(stored);

  @override
  Future<void> save(List<ComposerOutboxEntry> entries) async {
    stored = List.of(entries);
  }
}

/// Issue #527: the local send bubble is the one visible surface while the
/// daemon confirms the request; a proven refusal brings the text back to the
/// composer, and a hydrated outbox entry hides pending draft text at startup.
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
  late ComposerOutbox outbox;

  const sessionId = 'session-local';
  const requestId = 'request-local-1';
  const text = 'hello from the local send bubble';

  Future<void> seed({required List<ComposerOutboxEntry> seeded}) async {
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
    outbox = ComposerOutbox(persistence: _SeededOutboxPersistence(seeded));
    await outbox.hydrate();
    cacheRepository = ConversationCacheRepository(
      cache: cacheStore,
      transport: conversationRepository,
      outbox: outbox,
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
  }

  tearDown(() async {
    await messagesCubit.close();
    await sessionCubit.close();
    await agentCubit.close();
    capabilities.dispose();
    resolver.dispose();
    await conversationRepository.dispose();
    cacheStore.dispose();
    outbox.dispose();
    socket.dispose();
    await getIt.reset();
  });

  ConversationDraft draft({String? pendingRequestId}) => ConversationDraft(
    text: text,
    workspaceId: null,
    providerId: null,
    model: null,
    thinkingMode: null,
    permissionMode: null,
    pendingRequestId: pendingRequestId,
    updatedAt: DateTime.now().toUtc(),
  );

  testWidgets('the composer clears its copy while a local send is pending and restores on refusal', (tester) async {
    await tester.runAsync(() => seed(seeded: const []));
    cacheRepository.setSessionDraft(agent.id, sessionId, draft(pendingRequestId: requestId));
    outbox.beginLocalSend(deviceId: agent.id, sessionId: sessionId, requestId: requestId, text: text);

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

    expect(find.text(text), findsNothing, reason: 'the local bubble is the one visible copy of the message');
    expect(find.byKey(const Key('send_message_acceptance_indicator')), findsOneWidget);

    await tester.runAsync(() async {
      cacheRepository.releaseRefusedDraft(agent.id, sessionId, requestId);
      await Future<void>.delayed(Duration.zero);
    });
    await tester.pump();

    expect(find.text(text), findsOneWidget, reason: 'the refused text returns to the composer');
  });

  testWidgets('a hydrated pending outbox entry hides draft text before the composer decides visibility', (tester) async {
    await tester.runAsync(
      () => seed(
        seeded: [
          ComposerOutboxEntry(
            deviceId: 'agent-1',
            sessionId: sessionId,
            requestId: requestId,
            text: text,
            state: ComposerOutboxState.sending,
            shownAt: DateTime.now().toUtc(),
          ),
        ],
      ),
    );
    cacheRepository.setSessionDraft(agent.id, sessionId, draft(pendingRequestId: requestId));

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

    expect(find.text(text), findsNothing, reason: 'hydrated pending draft stays hidden behind the bubble');
    expect(cacheRepository.hasLocalSend(agent.id, sessionId, requestId), isTrue);
  });
}
