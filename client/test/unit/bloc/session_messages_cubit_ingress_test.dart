import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/domain/models/timeline_snapshot.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_messages_cubit.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_state.dart';

import '../../helpers/fake_conversation_repository.dart';
import '../../helpers/fake_device_preferences_repository.dart';
import '../../helpers/fake_device_repository.dart';
import '../../helpers/fake_socket.dart';

class _MutableMessagesRepository extends FakeConversationRepository {
  final StreamController<List<CanonicalEvent>> controller =
      StreamController<List<CanonicalEvent>>.broadcast();
  List<CanonicalEvent> current = const [];

  @override
  Stream<List<CanonicalEvent>> watchMessages(DeviceConfig agent) =>
      controller.stream;

  @override
  List<CanonicalEvent> currentMessages(DeviceConfig agent) => current;

  void emitRaw(List<CanonicalEvent> list) {
    current = list;
    controller.add(list);
  }
}

CanonicalEvent _event(String id) => CanonicalEvent(
  id: id,
  kind: EventKind.userMessage,
  text: id,
  timestamp: DateTime.utc(2026, 12, 17),
);

void main() {
  late FakeSanadSocketService socket;
  late FakeDeviceRepository agentRepository;
  late TestDeviceCubit agentCubit;
  late _MutableMessagesRepository conversationRepository;
  late DeviceConfig agent;
  late SessionCubit sessionCubit;
  late SessionMessagesCubit messagesCubit;

  setUp(() {
    socket = FakeSanadSocketService()..setConnected(true);
    agentRepository = FakeDeviceRepository();
    agentCubit = TestDeviceCubit(
      socketService: socket,
      agentRepository: agentRepository,
      agentClientRegistry: FakeDeviceClientRegistry(),
    );
    conversationRepository = _MutableMessagesRepository();
    agent = DeviceConfig(id: 'agent-1', name: 'Agent 1', isOnline: true);
    agentRepository.seedAgents([agent], activeAgentId: agent.id);
    agentCubit.emitState(DeviceActive(activeAgent: agent, agents: [agent]));
    sessionCubit = SessionCubit(
      agentCubit: agentCubit,
      socketService: socket,
      conversationRepository: conversationRepository,
    );
    messagesCubit = SessionMessagesCubit(
      agentCubit: agentCubit,
      sessionCubit: sessionCubit,
      conversationRepository: conversationRepository,
      preferencesRepository: FakeDevicePreferencesRepository(),
    );
  });

  tearDown(() async {
    await messagesCubit.close();
    await sessionCubit.close();
    await agentCubit.close();
    await conversationRepository.controller.close();
    socket.dispose();
  });

  test('plain listener lists are snapshot-adopted and cannot mutate held state', () async {
    final raw = <CanonicalEvent>[_event('raw-1')];
    conversationRepository.emitRaw(raw);
    await Future<void>.delayed(Duration.zero);
    final held = messagesCubit.state.messages;
    expect(held, isA<TimelineSnapshot<CanonicalEvent>>());
    raw.add(_event('raw-2'));
    raw.removeAt(0);
    expect(held.map((event) => event.id), ['raw-1']);
    expect(messagesCubit.state.messages.map((event) => event.id), ['raw-1']);
  });

  test('owned snapshot publications are forwarded by identity', () async {
    final owned = TimelineSnapshot<CanonicalEvent>.fromList(
      <CanonicalEvent>[_event('owned-1')],
      lineage: Object(),
    );
    conversationRepository.emitRaw(owned);
    await Future<void>.delayed(Duration.zero);
    expect(identical(messagesCubit.state.messages, owned), isTrue);
  });
}
