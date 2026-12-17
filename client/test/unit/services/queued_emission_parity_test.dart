import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/domain/stores/device_conversation_store.dart';

CanonicalEvent _event(
  String id, {
  bool queued = false,
  String? requestId,
  String text = 'text',
}) {
  return CanonicalEvent(
    id: id,
    kind: EventKind.userMessage,
    text: text,
    timestamp: DateTime.utc(2026, 12, 17),
    sessionId: 'session-1',
    metadata: <String, dynamic>{
      if (queued) 'queued': true,
      if (requestId != null) 'request_id': requestId,
    },
  );
}

void main() {
  test('non-queued request_id events emit no queued notification when queue is empty', () async {
    final store = DeviceConversationStore();
    final queuedEmits = <List<CanonicalEvent>>[];
    final messageEmits = <List<CanonicalEvent>>[];
    final queuedSub = store.queuedMessages.listen(queuedEmits.add);
    final messageSub = store.messages.listen(messageEmits.add);
    addTearDown(() async {
      await queuedSub.cancel();
      await messageSub.cancel();
      store.dispose();
    });

    store.apply(_event('plain', requestId: 'request-1'));
    await Future<void>.delayed(Duration.zero);
    expect(queuedEmits, isEmpty);
    expect(messageEmits, hasLength(1));
    expect(identical(messageEmits.single, store.currentMessages), isTrue);
    expect(identical(messageEmits.single, store.snapshot.messages), isTrue);

    store.setQueuedMessages([_event('q1', queued: true, requestId: 'r1')]);
    await Future<void>.delayed(Duration.zero);
    expect(queuedEmits, hasLength(1));
    expect(queuedEmits.last.single.requestId, 'r1');

    store.apply(_event('q2', queued: true, requestId: 'r2', text: 'added'));
    await Future<void>.delayed(Duration.zero);
    expect(queuedEmits, hasLength(2));
    expect(queuedEmits.last.map((event) => event.requestId), ['r1', 'r2']);

    store.apply(_event('q2-replaced', queued: true, requestId: 'r2', text: 'replaced'));
    await Future<void>.delayed(Duration.zero);
    expect(queuedEmits, hasLength(3));
    expect(queuedEmits.last.last.text, 'replaced');

    store.apply(_event('settled', requestId: 'r2'));
    await Future<void>.delayed(Duration.zero);
    expect(queuedEmits, hasLength(4));
    expect(queuedEmits.last.map((event) => event.requestId), ['r1']);

    store.apply(_event('unrelated', requestId: 'absent'));
    await Future<void>.delayed(Duration.zero);
    expect(queuedEmits, hasLength(4));
    expect(messageEmits, hasLength(3));

    store.applyQueueMutationOutcome('r1', 'accepted');
    await Future<void>.delayed(Duration.zero);
    expect(queuedEmits, hasLength(5));
    expect(
      queuedEmits.last.single.metadata?['queue_mutation_outcome'],
      'accepted',
    );

    store.removeQueuedMessage('absent');
    await Future<void>.delayed(Duration.zero);
    expect(queuedEmits, hasLength(5));

    store.removeQueuedMessage('r1');
    await Future<void>.delayed(Duration.zero);
    expect(queuedEmits, hasLength(6));
    expect(queuedEmits.last, isEmpty);
  });
}
