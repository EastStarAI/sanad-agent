import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/domain/models/session.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_messages_cubit.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/devices/domain/stores/device_capabilities_store.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_state.dart';

import '../../helpers/fake_conversation_repository.dart';
import '../../helpers/fake_device_preferences_repository.dart';
import '../../helpers/fake_device_repository.dart';
import '../../helpers/fake_socket.dart';

/// The conversation notification switch in `SessionMessagesCubit`.
///
/// Covers the optimistic move, the single-key request it sends through the
/// existing preferences path, and the exact revert when the Agent refuses.
void main() {
  late FakeSanadSocketService socket;
  late TestDeviceCubit agentCubit;
  late FakeConversationRepository conversationRepository;
  late FakeDevicePreferencesRepository preferencesRepository;
  late DeviceCapabilitiesStore capabilitiesStore;
  late DeviceConfig localAgent;
  late SessionCubit sessionCubit;
  late SessionMessagesCubit messagesCubit;

  setUp(() async {
    socket = FakeSanadSocketService();
    socket.setConnected(true);
    final agentRepository = FakeDeviceRepository();
    final agentClientRegistry = FakeDeviceClientRegistry();
    agentCubit = TestDeviceCubit(
      socketService: socket,
      agentRepository: agentRepository,
      agentClientRegistry: agentClientRegistry,
    );
    conversationRepository = FakeConversationRepository();
    preferencesRepository = FakeDevicePreferencesRepository();
    capabilitiesStore = DeviceCapabilitiesStore(
      createTestResolver(cloudSocket: socket, localSocket: socket),
    );

    localAgent = DeviceConfig(
      id: 'local-hardware-1',
      hardwareId: 'local-hardware-1',
      name: 'Local Agent',
      isOnline: true,
    );
    agentRepository.seedAgents([localAgent], activeAgentId: localAgent.id);
    agentCubit.emitState(
      DeviceActive(activeAgent: localAgent, agents: [localAgent]),
    );

    sessionCubit = SessionCubit(
      agentCubit: agentCubit,
      socketService: socket,
      conversationRepository: conversationRepository,
    );
    messagesCubit = SessionMessagesCubit(
      agentCubit: agentCubit,
      sessionCubit: sessionCubit,
      conversationRepository: conversationRepository,
      preferencesRepository: preferencesRepository,
      capabilitiesStore: capabilitiesStore,
    );
    await pumpEventQueue();
  });

  tearDown(() async {
    await messagesCubit.close();
    await sessionCubit.close();
    await agentCubit.close();
    socket.dispose();
  });

  Session conversation({Map<String, dynamic>? metadata}) => Session(
    id: 'sess-1',
    title: 'Conversation',
    deviceId: localAgent.id,
    metadata: metadata,
    createdAt: DateTime(2026, 1, 1),
    updatedAt: DateTime(2026, 1, 1),
  );

  Future<void> open(Session session) async {
    conversationRepository.seedSessions(localAgent, [session]);
    await sessionCubit.selectSession(session);
    await pumpEventQueue();
  }

  test('moves at once and sends only the switch through the preferences path', () async {
    await open(conversation());
    final gate = conversationRepository.updateSessionPreferencesGate = Completer<void>();

    final result = messagesCubit.setNotificationsEnabled(false);
    await pumpEventQueue();

    expect(
      sessionCubit.state.selectedSession?.notificationsEnabled,
      isFalse,
      reason: 'the switch moves before the Agent answers',
    );
    final request = conversationRepository.updatedSessionPreferences.single;
    expect(request['notifications_enabled'], isFalse);
    expect(request['provider_id'], isNull);
    expect(request['model'], isNull);
    expect(request['thinking_mode'], isNull);

    gate.complete();
    expect(await result, isNull);
  });

  test('goes back to the exact previous value when the Agent refuses', () async {
    await open(conversation(metadata: const {'client_owned_key': 'keep-me'}));
    conversationRepository.updateSessionPreferencesError = StateError(
      'Failed to update session preferences',
    );

    final result = await messagesCubit.setNotificationsEnabled(false);

    final restored = sessionCubit.state.selectedSession!;
    expect(restored.notificationsEnabled, isTrue);
    expect(
      restored.metadata?.containsKey('notifications_enabled'),
      isFalse,
      reason: 'absent metadata is restored as absent, not as true',
    );
    expect(restored.metadata?['client_owned_key'], 'keep-me');
    expect(result, contains('Failed to update session preferences'));
    expect(messagesCubit.state.error, contains('Failed to update session preferences'));
  });

  test('two refused taps end on the Agent value, not the first optimistic one', () async {
    await open(conversation());
    conversationRepository.updateSessionPreferencesError = StateError('refused');

    final first = messagesCubit.setNotificationsEnabled(false);
    final second = messagesCubit.setNotificationsEnabled(true);

    expect(await first, contains('refused'));
    expect(await second, contains('refused'));
    final restored = sessionCubit.state.selectedSession!;
    expect(restored.notificationsEnabled, isTrue);
    expect(
      restored.metadata?.containsKey('notifications_enabled'),
      isFalse,
      reason: 'the Agent never stored a value',
    );
  });

  test('an accepted off tap stays off when the next tap is refused', () async {
    await open(conversation());
    final gate = conversationRepository.updateSessionPreferencesGate = Completer<void>();

    final first = messagesCubit.setNotificationsEnabled(false);
    final second = messagesCubit.setNotificationsEnabled(true);
    gate.complete();
    expect(await first, isNull);
    conversationRepository.updateSessionPreferencesError = StateError('refused');

    expect(await second, contains('refused'));
    expect(sessionCubit.state.selectedSession?.notificationsEnabled, isFalse);
  });

  test('an update from another device during the wait is what a refusal restores', () async {
    await open(conversation(metadata: const {'notifications_enabled': false}));
    final gate = conversationRepository.updateSessionPreferencesGate = Completer<void>();

    final request = messagesCubit.setNotificationsEnabled(true);
    await pumpEventQueue();
    expect(sessionCubit.state.selectedSession?.notificationsEnabled, isTrue);

    // Another device turns the conversation on while our request waits.
    socket.debugEmitEvent({
      'type': 'device_event',
      'event': 'session_updated',
      'device_id': localAgent.id,
      'payload': {
        'session_id': 'sess-1',
        'metadata': {'notifications_enabled': true},
      },
    });
    await pumpEventQueue();
    conversationRepository.updateSessionPreferencesError = StateError('refused');
    gate.complete();

    expect(await request, contains('refused'));
    expect(
      sessionCubit.state.selectedSession?.metadata?['notifications_enabled'],
      isTrue,
      reason: 'the other device value is the Agent truth, not the pre-tap value',
    );
  });
}
