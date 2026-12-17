import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/domain/models/optimistic_user_row.dart';
import 'package:sanad_client/features/conversations/domain/stores/conversation_state.dart';

void main() {
  final now = DateTime.utc(2026, 12, 17, 10);

  CanonicalEvent localRow({String requestId = 'req-1', String text = 'hello'}) => OptimisticUserRow.build(
    requestId: requestId,
    sessionId: 'session-1',
    text: text,
    timestamp: now,
  );

  CanonicalEvent echo({
    String id = 'user_req-1',
    required String requestId,
    String text = 'hello',
    Map<String, dynamic>? metadata,
    String? sessionId = 'session-1',
  }) => CanonicalEvent(
    id: id,
    kind: EventKind.userMessage,
    status: EventStatus.done,
    text: text,
    timestamp: now.add(const Duration(seconds: 2)),
    sessionId: sessionId,
    metadata: {'request_id': requestId, ...?metadata},
  );

  test('projected row carries only raw request identity and local state', () {
    final row = localRow();
    expect(row.id, 'user_req-1');
    expect(row.kind, EventKind.userMessage);
    expect(row.metadata?['optimistic'], isTrue);
    expect(row.metadata?['request_id'], 'req-1');
    expect(row.metadata?['local_send_state'], 'sending');
    expect(row.metadata?['message_id'], isNull);
    expect(row.metadata?['turn_id'], isNull);
    expect(row.isReplayableRootTurn, isFalse);
    expect(row.isForkableFinalAnswer, isFalse);
  });

  test('ordinary-root echo upgrades the projected row exactly once', () {
    final state = ConversationState();
    state.insertLocalUserRow(localRow());
    expect(state.events, hasLength(1));
    expect(OptimisticUserRow.isProjected(state.events.single), isTrue);

    state.apply(echo(requestId: 'req-1'));
    expect(state.events, hasLength(1));
    expect(OptimisticUserRow.isProjected(state.events.single), isFalse);
    expect(state.events.single.requestId, 'req-1');

    state.apply(echo(requestId: 'req-1', id: 'user_req-1_dup'));
    expect(state.events, hasLength(1));
  });

  test('a distinct request with identical text stays distinct', () {
    final state = ConversationState();
    state.insertLocalUserRow(localRow(requestId: 'req-1'));
    state.apply(echo(requestId: 'req-2', id: 'user_req-2'));
    expect(state.events, hasLength(2));
    expect(OptimisticUserRow.isProjected(state.events.first), isTrue);
  });

  test('an event naming another request never matches a projected row', () {
    final state = ConversationState();
    state.insertLocalUserRow(localRow(requestId: 'req-1'));
    state.apply(echo(requestId: 'req-other', id: 'user_req-other'));
    expect(state.events, hasLength(2));
    expect(OptimisticUserRow.isProjected(state.events.first), isTrue);
  });

  test('a steer echo for the same request withdraws the projected row and leaves the daemon row', () {
    final state = ConversationState();
    state.insertLocalUserRow(localRow(requestId: 'req-1'));
    state.apply(
      CanonicalEvent(
        id: 'steer_req-1',
        kind: EventKind.userMessage,
        status: EventStatus.done,
        text: 'hello',
        timestamp: now.add(const Duration(seconds: 1)),
        sessionId: 'session-1',
        metadata: const {'request_id': 'req-1', 'input_kind': 'steer'},
      ),
    );
    expect(state.events.where(OptimisticUserRow.isProjected), isEmpty);
    expect(state.events, hasLength(1));
    expect(state.events.single.inputKind, 'steer');
  });

  test('generic paths never match a projected row and legacy fallback stays', () {
    final state = ConversationState();
    state.insertLocalUserRow(localRow(requestId: 'req-1', text: 'legacy text'));
    state.apply(echo(requestId: 'req-1'));
    expect(state.events, hasLength(1));

    final legacy = ConversationState();
    legacy.apply(
      CanonicalEvent(
        id: 'user_legacy',
        kind: EventKind.userMessage,
        status: EventStatus.done,
        text: 'same words',
        timestamp: now,
        sessionId: 'session-1',
        metadata: const {'request_id': 'legacy-req', 'optimistic': true},
      ),
    );
    legacy.apply(
      CanonicalEvent(
        id: 'user_server_echo',
        kind: EventKind.userMessage,
        status: EventStatus.done,
        text: 'same words',
        timestamp: now.add(const Duration(seconds: 3)),
        sessionId: 'session-1',
      ),
    );
    expect(legacy.events, hasLength(1));
    expect(legacy.events.single.id, 'user_server_echo');
  });

  test('projected rows never survive setHistory', () {
    final state = ConversationState();
    state.setHistory([localRow(requestId: 'req-1'), echo(requestId: 'req-2', id: 'user_req-2')]);
    expect(state.events.where(OptimisticUserRow.isProjected), isEmpty);
    expect(state.events, hasLength(1));
  });

  test('a queued row for the same request withdraws the projected row', () {
    final state = ConversationState();
    state.insertLocalUserRow(localRow(requestId: 'req-1'));
    state.apply(
      CanonicalEvent(
        id: 'queued_req-1',
        kind: EventKind.userMessage,
        status: EventStatus.done,
        text: 'hello',
        timestamp: now.add(const Duration(seconds: 1)),
        sessionId: 'session-1',
        metadata: const {'request_id': 'req-1', 'queued': true},
      ),
    );
    expect(state.events.where(OptimisticUserRow.isProjected), isEmpty);
    expect(state.events, hasLength(1));
    expect(state.events.single.metadata?['queued'], isTrue);
  });

  test('an explicit event_id echo keeps the slot key and a different request id after upgrade stays distinct', () {
    final state = ConversationState();
    state.insertLocalUserRow(localRow(requestId: 'req-1'));
    state.apply(
      CanonicalEvent(
        id: 'server_event_1',
        eventId: 'evt-1',
        kind: EventKind.userMessage,
        status: EventStatus.done,
        text: 'hello',
        timestamp: now.add(const Duration(seconds: 2)),
        sessionId: 'session-1',
        metadata: const {'request_id': 'req-1', 'event_id': 'evt-1', 'input_kind': 'root_turn'},
      ),
    );
    expect(state.events.single.id, 'server_event_1');
    expect(state.events.single.metadata?[OptimisticUserRow.slotKey], 'req-1');

    state.apply(echo(requestId: 'req-2', id: 'server_event_2'));
    expect(state.events, hasLength(2));
    expect(state.events.where((e) => e.requestId == 'req-2'), hasLength(1));
  });
}
