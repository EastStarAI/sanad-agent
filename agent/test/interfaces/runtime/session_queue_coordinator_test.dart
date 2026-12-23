// The promoted-batch marker is daemon-owned: the queue arms the runner only
// when the claimed durable work item carries it together with the Send now
// promotion that wrote it, never from client-supplied event metadata.

import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:sanad_agent/evolution/db/persisted_runtime_state_repository.dart';
import 'package:sanad_agent/evolution/models/pending_steer_send_now.dart';
import 'package:sanad_agent/interfaces/models/agent_turn_request.dart';
import 'package:sanad_agent/interfaces/models/gateway_event.dart';
import 'package:sanad_agent/interfaces/runtime/session_queue_coordinator.dart';
import 'package:test/test.dart';

void main() {
  late AgentStateDatabase state;
  late PersistedRuntimeStateRepository store;

  setUp(() {
    state = AgentStateDatabase.inMemory();
    state.db.execute(
      "INSERT INTO sessions (session_id, model, created_at, updated_at) "
      "VALUES ('s-promoted', 'gpt-4o', '2026-01-01', '2026-01-01')",
    );
    store = PersistedRuntimeStateRepository.fromState(state);
  });

  tearDown(() => state.dispose());

  SessionQueueCoordinator queue() => SessionQueueCoordinator(
    getPersistedState: () => store,
    defaultModelForProvider: (_) => null,
  );

  GatewayEvent event({required Map<String, dynamic> metadata}) => GatewayEvent(
    sessionId: 's-promoted',
    platformId: '',
    message: Message(role: MessageRole.user, content: 'continue'),
    metadata: metadata,
  );

  AgentTurnRequest request(String requestId) => AgentTurnRequest(
    sessionId: 's-promoted',
    message: 'continue',
    requestId: requestId,
  );

  void promotePendingSteer({required String requestId}) {
    store.pendingInputs.insertPending(
      sessionId: 's-promoted',
      requestId: requestId,
      runId: 'run-1',
      generation: 1,
      text: 'steer text',
      receivedAt: DateTime.utc(2026, 1, 1),
    );
    store.pendingInputs.markPromoted(
      sessionId: 's-promoted',
      requestId: requestId,
      commandRequestId: 'cmd-send-now',
      messageId: 'msg-$requestId',
      turnId: 'turn-$requestId',
      historyRevision: 1,
    );
  }

  test('a client-supplied marker alone never arms the continuation', () {
    final coordinator = queue();
    coordinator.enqueue(
      's-promoted',
      event(metadata: const {'compaction_cancel_promoted': true}),
      request('req-client'),
      SessionWorkState.queued,
    );

    final claimed = coordinator.claimNext('s-promoted');

    expect(claimed, isNotNull);
    expect(
      claimed!.request.metadata[compactionCancelPromotedKey],
      isNot(true),
      reason: 'event metadata alone is not the daemon promotion',
    );
  });

  test('the marker arms the continuation only with its Send now promotion', () {
    promotePendingSteer(requestId: 'req-promoted');
    final coordinator = queue();
    coordinator.enqueue(
      's-promoted',
      event(metadata: const {'compaction_cancel_promoted': true}),
      request('req-promoted'),
      SessionWorkState.queued,
    );

    final claimed = coordinator.claimNext('s-promoted');

    expect(claimed?.request.metadata[compactionCancelPromotedKey], isTrue);
  });

  test('an ordinary delivered steer does not arm the continuation', () {
    store.pendingInputs.insertPending(
      sessionId: 's-promoted',
      requestId: 'req-ordinary',
      runId: 'run-1',
      generation: 1,
      text: 'steer text',
      receivedAt: DateTime.utc(2026, 1, 1),
    );
    store.pendingInputs.reserve(
      sessionId: 's-promoted',
      requestId: 'req-ordinary',
      runId: 'run-1',
      generation: 1,
    );
    store.pendingInputs.markDelivered(
      sessionId: 's-promoted',
      requestId: 'req-ordinary',
      runId: 'run-1',
      generation: 1,
      deliveryMode: 'user_row',
    );
    final coordinator = queue();
    coordinator.enqueue(
      's-promoted',
      event(metadata: const {'compaction_cancel_promoted': true}),
      request('req-ordinary'),
      SessionWorkState.queued,
    );

    final claimed = coordinator.claimNext('s-promoted');

    expect(claimed?.request.metadata[compactionCancelPromotedKey], isNot(true));
  });

  test('a client-supplied marker on the queued request is stripped', () {
    final coordinator = queue();
    coordinator.enqueue(
      's-promoted',
      event(metadata: const {}),
      request('req-client-request-marker').copyWith(
        metadata: const {'compaction_cancel_promoted': true},
      ),
      SessionWorkState.queued,
    );

    final claimed = coordinator.claimNext('s-promoted');

    expect(claimed, isNotNull);
    expect(
      claimed!.request.metadata[compactionCancelPromotedKey],
      isNot(true),
      reason: 'only the validated durable promotion may arm the runner',
    );
  });
}
