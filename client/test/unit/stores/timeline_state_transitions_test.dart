import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/domain/models/timeline_snapshot.dart';
import 'package:sanad_client/features/conversations/domain/stores/conversation_state.dart';
import 'package:sanad_client/features/conversations/presentation/utils/conversation_timeline_projection.dart';
import 'package:sanad_client/features/conversations/presentation/utils/timeline_apply_plan.dart';

CanonicalEvent _root(
  String id, {
  required String turnId,
  String? requestId,
  String? messageId,
  bool replayable = true,
}) {
  return CanonicalEvent(
    id: id,
    kind: EventKind.userMessage,
    text: id,
    timestamp: DateTime.utc(2026, 12, 17),
    sessionId: 'session-1',
    runId: 'run-$turnId',
    metadata: <String, dynamic>{
      'turn_id': turnId,
      if (requestId != null) 'request_id': requestId,
      if (messageId != null) 'message_id': messageId,
      if (replayable) 'input_kind': 'root_turn',
      if (replayable) 'replay_eligible': true,
    },
  );
}

CanonicalEvent _answer(
  String id,
  String text, {
  String? turnId,
  EventStatus status = EventStatus.done,
}) {
  return CanonicalEvent(
    id: id,
    kind: EventKind.finalAnswer,
    status: status,
    text: text,
    timestamp: DateTime.utc(2026, 12, 17),
    sessionId: 'session-1',
    metadata: <String, dynamic>{if (turnId != null) 'turn_id': turnId},
  );
}

void main() {
  test('promoted-root sequence keeps stable suffix identities and lexical hydrated order', () {
    final state = ConversationState();
    final rootA = _root(
      'root-a',
      turnId: 'turn-a',
      requestId: 'req-a',
      messageId: 'msg-a',
    );
    final rootB = _root(
      'root-b',
      turnId: 'turn-b',
      requestId: 'req-b',
      messageId: 'msg-b',
    );
    state.apply(rootA);
    state.apply(rootB);
    state.apply(_answer('answer-a', 'chunk-0', turnId: 'turn-a', status: EventStatus.running));
    expect(state.events.map((event) => event.id), ['root-a', 'answer-a', 'root-b']);

    var previousEvents = state.timeline;
    var previousItems = projectConversationTimeline(
      previousEvents,
      includeActivityItem: false,
    );
    final heldAfterFirstRow = previousEvents;
    final heldTailItem = previousItems.last;
    final heldRootItem = previousItems.first;

    for (var index = 1; index <= 240; index++) {
      state.apply(
        _answer('answer-a', 'chunk-$index', turnId: 'turn-a', status: EventStatus.running),
      );
      final nextEvents = state.timeline;
      final plan = buildTimelineApplyPlan(
        previousEvents: previousEvents,
        nextEvents: nextEvents,
        previousItems: previousItems,
        openAnchorIndex: 0,
        isOpeningSession: false,
        isHistoricalAppend: false,
        hasNewerHistory: false,
        savedAnchorEventId: null,
        anchorPresentBefore: false,
        activityEligible: false,
        includeActivityItem: false,
      );
      expect(plan.work.fastPath, TimelineFastPath.sameIdUpdate);
      expect(plan.work.fallbackReason, isNull);
      expect(plan.items.length, 3);
      expect(identical(plan.items.first, heldRootItem), isTrue);
      expect(identical(plan.items.last, heldTailItem), isTrue);
      expect(plan.items[1].id, 'answer-a');
      previousEvents = nextEvents;
      previousItems = plan.items;
    }

    expect(heldAfterFirstRow.length, 3);
    expect(heldAfterFirstRow[1].text, 'chunk-0');
    expect(state.events.map((event) => event.id), ['root-a', 'answer-a', 'root-b']);

    final hydrated = ConversationState()
      ..setHistory([
        rootA,
        _answer('answer-a', 'chunk-240', turnId: 'turn-a'),
        rootB,
      ]);
    expect(
      state.events.map((event) => event.id),
      hydrated.events.map((event) => event.id),
    );
    expect(state.events[1].text, contains('chunk-240'));
  });

  test('pending-steer tail suffix keeps its identity while earlier turn rows arrive', () {
    final state = ConversationState();
    state.apply(_root('root-a', turnId: 'turn-a', requestId: 'req-a', messageId: 'msg-a'));
    state.apply(_answer('answer-a', 'done', turnId: 'turn-a'));
    final steer = CanonicalEvent(
      id: 'steer-1',
      kind: EventKind.userMessage,
      text: 'pending steer',
      timestamp: DateTime.utc(2026, 12, 17),
      sessionId: 'session-1',
      metadata: const <String, dynamic>{
        'request_id': 'steer-req',
        'steer': true,
        'pending_steer_state': 'pending',
      },
    );
    state.apply(steer);
    expect(state.events.last.id, 'steer-1');

    final previousEvents = state.timeline;
    final previousItems = projectConversationTimeline(previousEvents, includeActivityItem: false);
    final tailSteerItem = previousItems.last;
    state.apply(_answer('answer-a-2', 'late reply', turnId: 'turn-a'));
    state.moveToEnd('steer-1');
    expect(state.events.map((event) => event.id), ['root-a', 'answer-a', 'answer-a-2', 'steer-1']);
    expect(state.events.last.id, 'steer-1');
    final nextItems = projectConversationTimeline(
      state.events,
      previousItems: previousItems,
      includeActivityItem: false,
    );
    expect(identical(nextItems.last, tailSteerItem), isTrue);
    expect(nextItems.map((item) => item.id).toList(), state.events.map((e) => e.id).toList());
  });

  test('scoped replay retains earlier rows, blocks late events, and keeps held snapshots', () {
    final state = ConversationState();
    final rootA = _root('root-a', turnId: 'turn-a', requestId: 'req-a', messageId: 'msg-a');
    final answerA = _answer('answer-a', 'earlier answer', turnId: 'turn-a');
    final rootB = _root('root-b', turnId: 'turn-b', requestId: 'req-b', messageId: 'msg-b');
    final answerB = _answer('answer-b', 'replayed answer', turnId: 'turn-b');
    state.setHistory([rootA, answerA, rootB, answerB]);
    state.moveToEnd('answer-a');
    final held = state.events;
    final heldSnapshot = TimelineSnapshot<CanonicalEvent>.fromList(
      held,
      lineage: Object(),
      revision: 7,
    );

    final removed = state.hideSupersededTail(
      sessionId: 'session-1',
      targetRequestId: 'req-b',
      turnId: 'turn-b',
      messageId: 'msg-b',
    );
    expect(removed, isTrue);
    expect(state.events.map((event) => event.id), ['root-a', 'answer-a']);
    expect(held.map((event) => event.id), ['root-a', 'root-b', 'answer-b', 'answer-a']);
    expect(heldSnapshot.map((event) => event.id), ['root-a', 'root-b', 'answer-b', 'answer-a']);

    final beforeBlocked = state.events;
    state.apply(_answer('late-by-turn', 'late', turnId: 'turn-b'));
    expect(identical(state.events, beforeBlocked), isTrue);
    state.apply(
      CanonicalEvent(
        id: 'late-legacy-tool',
        kind: EventKind.toolCall,
        timestamp: DateTime.utc(2026, 12, 17),
        sessionId: 'session-1',
        tool: const <String, dynamic>{'name': 'legacy'},
      ),
    );
    expect(state.events.map((event) => event.id), ['root-a', 'answer-a']);
  });

  test('clearing an empty replayed timeline clears replay side-state', () {
    final state = ConversationState();
    final root = _root(
      'root-replay',
      turnId: 'turn-replay',
      requestId: 'req-replay',
      messageId: 'msg-replay',
    );
    state.setHistory([
      root,
      _answer('answer-replay', 'replayed', turnId: 'turn-replay'),
    ]);
    state.hideSupersededTail(
      sessionId: 'session-1',
      targetRequestId: 'req-replay',
      turnId: 'turn-replay',
      messageId: 'msg-replay',
    );
    expect(state.events, isEmpty);

    state.clear();
    state.apply(
      CanonicalEvent(
        id: 'after-clear-legacy',
        kind: EventKind.finalAnswer,
        text: 'accepted after reset',
        timestamp: DateTime.utc(2026, 12, 17),
        sessionId: 'session-1',
      ),
    );
    state.apply(_answer('after-clear-turn', 'accepted turn', turnId: 'turn-replay'));
    expect(
      state.events.map((event) => event.id),
      ['after-clear-legacy', 'after-clear-turn'],
    );
  });

  test('no-op and rejected applies return the identical snapshot', () {
    final state = ConversationState();
    state.apply(_root('root-a', turnId: 'turn-a', requestId: 'req-a', messageId: 'msg-a'));
    final before = state.events;
    state.hideSupersededTail(
      sessionId: 'session-1',
      targetRequestId: 'req-a',
      turnId: 'turn-a',
      messageId: 'msg-a',
    );
    final afterHide = state.events;
    expect(afterHide, isEmpty);
    final blocked = _answer('late', 'late', turnId: 'turn-a');
    state.apply(blocked);
    expect(identical(state.events, afterHide), isTrue);
    state.apply(blocked);
    expect(identical(state.events, afterHide), isTrue);
    expect(identical(before, afterHide), isFalse);
  });
}
