// Failing-first behavioral probes recorded on the pre-change base (BEFORE).
//
// These probes use only pre-existing public APIs so their red failures are
// observed work/copy behavior, not a missing new class.
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/domain/stores/conversation_state.dart';
import 'package:sanad_client/features/conversations/domain/stores/device_conversation_store.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_messages_state.dart';
import 'package:sanad_client/features/conversations/presentation/utils/conversation_timeline_projection.dart';

CanonicalEvent _event(int index) => CanonicalEvent(
  id: 'event-$index',
  kind: EventKind.finalAnswer,
  text: 'answer-$index',
  timestamp: DateTime.utc(2026, 12, 17, 0, 0, index),
);

void main() {
  test('events getter returns the owned snapshot without per-read copies', () {
    final state = ConversationState()
      ..setHistory(List<CanonicalEvent>.generate(100, _event));
    expect(identical(state.events, state.events), isTrue);
  });

  test('store publication exposes the owned snapshot without per-publication copies', () async {
    final store = DeviceConversationStore();
    final published = <List<CanonicalEvent>>[];
    final sub = store.messages.listen(published.add);
    final current = store.currentMessages;
    store.apply(_event(1));
    await Future<void>.delayed(Duration.zero);
    expect(published, isNotEmpty);
    expect(identical(published.last, store.currentMessages), isTrue);
    expect(identical(store.snapshot.messages, store.currentMessages), isTrue);
    expect(identical(current, store.currentMessages), isFalse);
    await sub.cancel();
    store.dispose();
  });

  test('caller mutation after history load cannot alter held state contents', () {
    final input = List<CanonicalEvent>.generate(50, _event);
    final state = ConversationState()..setHistory(input);
    final held = state.events;
    input.removeAt(0);
    input.add(_event(999));
    expect(held.length, 50);
    expect(held.first.id, 'event-0');
  });

  test('event metadata map cannot be mutated after construction', () {
    final event = CanonicalEvent(
      id: 'mutable',
      kind: EventKind.userMessage,
      timestamp: DateTime.utc(2026, 12, 17),
      metadata: <String, dynamic>{'turn_id': 'turn-1'},
    );
    final metadata = event.metadata!;
    expect(() => metadata['turn_id'] = 'tampered', throwsUnsupportedError);
  });

  test('state equality does not traverse message lists through props', () {
    final messages = List<CanonicalEvent>.generate(400, _event);
    final state = SessionMessagesState(messages: messages);
    expect(state.props.first, isNot(same(messages)));
  });

  test('projected single-event item events collection is immutable', () {
    final event = _event(1);
    final item = ConversationTimelineItem.event(event);
    expect(() => item.events.add(_event(2)), throwsUnsupportedError);
  });

  test('tool and plan payloads are frozen and tool-group events reject mutation', () {
    final event = CanonicalEvent(
      id: 'tool-1',
      kind: EventKind.toolCall,
      timestamp: DateTime.utc(2026, 12, 17),
      tool: <String, dynamic>{'name': 'read_file', 'input': <String, dynamic>{'path': '/tmp/a'}},
      plan: <String, dynamic>{'title': 'plan'},
    );
    expect(() => event.tool!['name'] = 'tampered', throwsUnsupportedError);
    expect(() => event.plan!['title'] = 'tampered', throwsUnsupportedError);
    final group = ConversationTimelineItem.toolGroup([event, event.copyWith(id: 'tool-2')]);
    expect(() => group.events.add(event), throwsUnsupportedError);
  });

  test('store history adoption ignores caller mutation after publication', () async {
    final store = DeviceConversationStore()..activateSession('session-1');
    final input = List<CanonicalEvent>.generate(20, _event);
    final published = <List<CanonicalEvent>>[];
    final sub = store.messages.listen(published.add);
    store.setHistory(input);
    final held = store.currentMessages;
    input.removeAt(0);
    input.add(_event(999));
    await Future<void>.delayed(Duration.zero);
    expect(held.length, 20);
    expect(held.first.id, 'event-0');
    expect(identical(published.last, held), isTrue);
    await sub.cancel();
    store.dispose();
  });

  test('timeline getter identity and non-message state updates still deliver', () {
    final state = ConversationState()..setHistory(List<CanonicalEvent>.generate(10, _event));
    expect(identical(state.timeline, state.events), isTrue);
    expect(identical(state.timeline, state.timeline), isTrue);
    final base = SessionMessagesState(messages: state.events);
    expect(base, isNot(base.copyWith(error: 'boom')));
  });
}
