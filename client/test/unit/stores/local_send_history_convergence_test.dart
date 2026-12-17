import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/domain/models/optimistic_user_row.dart';
import 'package:sanad_client/features/conversations/domain/stores/device_conversation_store.dart';

void main() {
  late DeviceConversationStore store;
  final now = DateTime.utc(2026, 12, 17, 10);

  setUp(() {
    store = DeviceConversationStore()..activateSession('session-1');
  });

  tearDown(() => store.dispose());

  CanonicalEvent durableUserRow(String requestId, {String? id, String? sessionId}) => CanonicalEvent(
    id: id ?? 'user_$requestId',
    kind: EventKind.userMessage,
    status: EventStatus.done,
    text: 'hello',
    timestamp: now,
    sessionId: sessionId ?? 'session-1',
    metadata: {'request_id': requestId, 'input_kind': 'root_turn'},
  );

  test('a history page without the request keeps the pending local row in its live slot', () {
    store.projectLocalUserMessage(
      OptimisticUserRow.build(requestId: 'req-local', sessionId: 'session-1', text: 'hello', timestamp: now),
    );
    store.setHistory([durableUserRow('req-older', id: 'user_older')], hasMore: true, nextCursor: 'cursor-1');

    final messages = store.currentMessages;
    expect(messages.where(OptimisticUserRow.isProjected), hasLength(1));
    expect(messages.where((e) => e.requestId == 'req-older'), hasLength(1));
  });

  test('a history page carrying the durable row retires the local row in place', () {
    store.projectLocalUserMessage(
      OptimisticUserRow.build(requestId: 'req-local', sessionId: 'session-1', text: 'hello', timestamp: now),
    );
    store.setHistory([durableUserRow('req-local', id: 'server_user_1')]);

    expect(store.currentMessages.where(OptimisticUserRow.isProjected), isEmpty);
    expect(store.currentMessages.where((e) => e.requestId == 'req-local'), hasLength(1));
    expect(store.currentMessages.single.id, 'server_user_1');
  });

  test('prepending history never folds local rows into the durable slice', () {
    store.projectLocalUserMessage(
      OptimisticUserRow.build(requestId: 'req-local', sessionId: 'session-1', text: 'hello', timestamp: now),
    );
    store.setHistory([durableUserRow('req-page', id: 'user_page')], hasMore: true, nextCursor: 'c1');
    store.prependHistory([durableUserRow('req-older', id: 'user_older')], hasMore: false, nextCursor: null, requestedCursor: 'c1');

    expect(store.currentMessages.where(OptimisticUserRow.isProjected), hasLength(1));
    expect(store.currentMessages.where(OptimisticUserRow.isProjected).single.requestId, 'req-local');
  });

  test('a session switch never carries local rows into another session', () {
    store.projectLocalUserMessage(
      OptimisticUserRow.build(requestId: 'req-local', sessionId: 'session-1', text: 'hello', timestamp: now),
    );
    store.activateSession('session-2');
    store.setHistory([]);

    expect(store.currentMessages.where(OptimisticUserRow.isProjected), isEmpty);
  });
}
