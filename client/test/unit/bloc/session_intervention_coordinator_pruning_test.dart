// Gate 2 failing-first: single-pass pending pruning visit counts on the
// pre-change base.
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_intervention_coordinator.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_messages_state.dart';

import '../../helpers/fake_conversation_repository.dart';
import '../../helpers/fake_device_preferences_repository.dart';
import '../../helpers/fake_device_repository.dart';
import '../../helpers/fake_socket.dart';

class _CountingMessages extends Iterable<CanonicalEvent> {
  _CountingMessages(this._items);
  final List<CanonicalEvent> _items;
  int visits = 0;

  @override
  Iterator<CanonicalEvent> get iterator => _items.map((event) {
    visits += 1;
    return event;
  }).iterator;

  @override
  int get length => _items.length;
}

CanonicalEvent _cancellable(String requestId) => CanonicalEvent(
  id: 'steer-$requestId',
  kind: EventKind.userMessage,
  timestamp: DateTime.utc(2026, 12, 17),
  metadata: <String, dynamic>{
    'request_id': requestId,
    'pending_steer_state': 'pending',
  },
);

CanonicalEvent _filler(int index) => CanonicalEvent(
  id: 'event-$index',
  kind: EventKind.finalAnswer,
  text: 'answer-$index',
  timestamp: DateTime.utc(2026, 12, 17),
);

SessionInterventionCoordinator _coordinator(SessionMessagesState state) {
  final socket = FakeSanadSocketService()..setConnected(true);
  final agentRepository = FakeDeviceRepository();
  final agentClientRegistry = FakeDeviceClientRegistry();
  final agentCubit = TestDeviceCubit(
    socketService: socket,
    agentRepository: agentRepository,
    agentClientRegistry: agentClientRegistry,
  );
  final conversationRepository = FakeConversationRepository();
  final sessionCubit = SessionCubit(
    agentCubit: agentCubit,
    socketService: socket,
    conversationRepository: conversationRepository,
  );
  addTearDown(() async {
    await sessionCubit.close();
    await agentCubit.close();
    socket.dispose();
  });
  return SessionInterventionCoordinator(
    conversationRepository: conversationRepository,
    sessionCubit: sessionCubit,
    preferencesRepository: FakeDevicePreferencesRepository(),
    getCurrentAgent: () => null,
    getState: () => state,
    emit: (_) {},
    getIsClosed: () => false,
    setPendingRouteSelection: ({required String sessionId, String? providerId, String? modelId}) {},
    nextMessageProviderByAgentId: const {},
    nextMessageModelByAgentId: const {},
    nextMessageThinkingByAgentId: const {},
    selectedWorkspaceForAgent: (_) => null,
  );
}

void main() {
  test('pending cancellation pruning visits each message at most once for multiple ids', () {
    for (final fillerCount in [397, 637]) {
      final messages = _CountingMessages(<CanonicalEvent>[
        _cancellable('req-1'),
        _cancellable('req-2'),
        for (var i = 0; i < fillerCount; i++) _filler(i),
        _cancellable('req-3'),
      ]);
      final coordinator = _coordinator(
        const SessionMessagesState(
          pendingSteerCancellationRequestIds: {'req-1', 'req-2', 'req-3'},
        ),
      );
      final retained = coordinator.prunePendingSteerCancellations(messages);
      expect(retained, {'req-1', 'req-2', 'req-3'});
      expect(messages.visits, lessThanOrEqualTo(messages.length));
      expect(messages.length, fillerCount + 3);
    }
  });

  test('pending cancellation pruning does zero work when none pending', () {
    final messages = _CountingMessages(
      List<CanonicalEvent>.generate(400, _filler),
    );
    const pending = <String>{};
    final coordinator = _coordinator(
      const SessionMessagesState(pendingSteerCancellationRequestIds: pending),
    );
    final retained = coordinator.prunePendingSteerCancellations(messages);
    expect(identical(retained, pending), isTrue);
    expect(messages.visits, 0);
  });

  test('send-now in-flight pruning does zero message work when empty', () {
    final messages = _CountingMessages(
      List<CanonicalEvent>.generate(400, _filler),
    );
    const inFlight = <String>{};
    final coordinator = _coordinator(
      const SessionMessagesState(pendingSteerSendNowInFlightMessageIds: inFlight),
    );
    final retained = coordinator.prunePendingSteerSendNowInFlight(messages);
    expect(identical(retained, inFlight), isTrue);
    expect(messages.visits, 0);
  });

  test('send-now in-flight pruning filters pending targets in one pass', () {
    final pendingSteer = CanonicalEvent(
      id: 'steer-pending',
      kind: EventKind.userMessage,
      timestamp: DateTime.utc(2026, 12, 17),
      metadata: <String, dynamic>{
        'message_id': 'msg-1',
        'pending_steer_state': 'pending',
      },
    );
    final settledSteer = CanonicalEvent(
      id: 'steer-settled',
      kind: EventKind.userMessage,
      timestamp: DateTime.utc(2026, 12, 17),
      metadata: <String, dynamic>{
        'message_id': 'msg-2',
        'pending_steer_state': 'delivered',
      },
    );
    final messages = _CountingMessages(<CanonicalEvent>[
      for (var i = 0; i < 398; i++) _filler(i),
      pendingSteer,
      settledSteer,
    ]);
    final coordinator = _coordinator(
      const SessionMessagesState(
        pendingSteerSendNowInFlightMessageIds: {'msg-1', 'msg-2', 'msg-absent'},
      ),
    );
    final retained = coordinator.prunePendingSteerSendNowInFlight(messages);
    expect(retained, {'msg-1'});
    expect(messages.visits, lessThanOrEqualTo(messages.length));
  });
  test('steer and queued delete publish queuedMutationRequestIds before outcome', () async {
    final agent = DeviceConfig(id: 'agent-1', name: 'SanadAgent', isOnline: true);
    final socket = FakeSanadSocketService()..setConnected(true);
    final agentRepository = FakeDeviceRepository();
    final agentClientRegistry = FakeDeviceClientRegistry();
    final agentCubit = TestDeviceCubit(
      socketService: socket,
      agentRepository: agentRepository,
      agentClientRegistry: agentClientRegistry,
    );
    final conversationRepository = FakeConversationRepository();
    final sessionCubit = SessionCubit(
      agentCubit: agentCubit,
      socketService: socket,
      conversationRepository: conversationRepository,
    );
    addTearDown(() async {
      await sessionCubit.close();
      await agentCubit.close();
      socket.dispose();
    });
    var state = const SessionMessagesState(activeSessionId: 'session-1');
    final emitted = <SessionMessagesState>[];
    final coordinator = SessionInterventionCoordinator(
      conversationRepository: conversationRepository,
      sessionCubit: sessionCubit,
      preferencesRepository: FakeDevicePreferencesRepository(),
      getCurrentAgent: () => agent,
      getState: () => state,
      emit: (next) {
        state = next;
        emitted.add(next);
      },
      getIsClosed: () => false,
      setPendingRouteSelection: ({required String sessionId, String? providerId, String? modelId}) {},
      nextMessageProviderByAgentId: const {},
      nextMessageModelByAgentId: const {},
      nextMessageThinkingByAgentId: const {},
      selectedWorkspaceForAgent: (_) => null,
    );

    await coordinator.steerMessage('steer text', requestId: 'steer-1');
    expect(emitted.first.queuedMutationRequestIds, {'steer-1'});
    expect(conversationRepository.steerMessageRequests.single['request_id'], 'steer-1');

    await coordinator.deleteQueuedMessage(requestId: 'queued-1');
    expect(state.queuedMutationRequestIds, {'steer-1', 'queued-1'});
  });
}
