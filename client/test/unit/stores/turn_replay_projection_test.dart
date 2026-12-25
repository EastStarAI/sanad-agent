import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/domain/stores/conversation_state.dart';
import 'package:sanad_client/features/conversations/domain/stores/device_conversation_store.dart';

void main() {
  CanonicalEvent user({
    required String id,
    required String requestId,
    String? messageId,
    String? turnId,
    String? inputKind,
    bool? replayEligible,
    bool steer = false,
    String? sessionId,
    String? runId,
  }) {
    return CanonicalEvent(
      id: id,
      kind: EventKind.userMessage,
      text: id,
      timestamp: DateTime.utc(2026, 7, 18),
      sessionId: sessionId,
      runId: runId,
      metadata: {
        'request_id': requestId,
        if (messageId != null) 'message_id': messageId,
        if (turnId != null) 'turn_id': turnId,
        if (inputKind != null) 'input_kind': inputKind,
        if (replayEligible != null) 'replay_eligible': replayEligible,
        if (steer) 'steer': true,
      },
    );
  }

  test('durable live echo upgrades an optimistic root with replay identity', () {
    final state = ConversationState();
    state.apply(
      CanonicalEvent(
        id: 'optimistic-request-1',
        kind: EventKind.userMessage,
        text: 'hello',
        timestamp: DateTime.utc(2026, 7, 18),
        metadata: const {
          'request_id': 'request-1',
          'optimistic': true,
        },
      ),
    );

    state.apply(
      user(
        id: 'durable-message-1',
        requestId: 'request-1',
        messageId: 'message-1',
        turnId: 'turn-1',
        inputKind: 'root_turn',
        replayEligible: true,
      ),
    );

    expect(state.events, hasLength(1));
    expect(state.events.single.id, 'durable-message-1');
    expect(state.events.single.isReplayableRootTurn, isTrue);
  });

  test('accepted replay hides superseded identities without truncating earlier turns', () {
    final state = ConversationState();
    state.setHistory([
      user(id: 'user-1', requestId: 'request-1', messageId: 'msg-1', turnId: 'turn-1'),
      CanonicalEvent(
        id: 'answer-1',
        kind: EventKind.finalAnswer,
        text: 'first answer',
        timestamp: DateTime.utc(2026, 7, 18),
        metadata: const {'turn_id': 'turn-1'},
      ),
      user(id: 'user-2', requestId: 'request-2', messageId: 'msg-2', turnId: 'turn-2'),
      CanonicalEvent(
        id: 'answer-2',
        kind: EventKind.finalAnswer,
        text: 'second answer',
        timestamp: DateTime.utc(2026, 7, 18),
        metadata: const {'turn_id': 'turn-2'},
      ),
    ]);

    expect(
      state.hideSupersededIdentities(turnId: 'turn-2', messageId: 'msg-2'),
      isTrue,
    );
    expect(state.events.map((event) => event.id), ['user-1', 'answer-1']);
  });

  test('late live events for a superseded turn are ignored', () {
    final state = ConversationState();
    state.setHistory([
      user(id: 'user-1', requestId: 'request-1', messageId: 'msg-1', turnId: 'turn-1'),
    ]);
    state.hideSupersededIdentities(turnId: 'turn-1', messageId: 'msg-1');
    state.apply(
      CanonicalEvent(
        id: 'late-1',
        kind: EventKind.finalAnswer,
        text: 'should not resurrect',
        timestamp: DateTime.utc(2026, 7, 18),
        metadata: const {'turn_id': 'turn-1'},
      ),
    );
    expect(state.events, isEmpty);
  });

  test('reconnect history cannot resurrect a locally superseded turn', () {
    final state = ConversationState();
    final oldRoot = user(
      id: 'old-root',
      requestId: 'request-old',
      messageId: 'message-old',
      turnId: 'turn-old',
    );
    state.setHistory([
      oldRoot,
      CanonicalEvent(
        id: 'old-answer',
        kind: EventKind.finalAnswer,
        text: 'old answer',
        timestamp: DateTime.utc(2026, 7, 18),
        metadata: const {'turn_id': 'turn-old'},
      ),
    ]);
    state.hideSupersededIdentities(
      turnId: 'turn-old',
      messageId: 'message-old',
    );

    state.setHistory([
      oldRoot,
      CanonicalEvent(
        id: 'old-answer',
        kind: EventKind.finalAnswer,
        text: 'stale snapshot answer',
        timestamp: DateTime.utc(2026, 7, 18),
        metadata: const {'turn_id': 'turn-old'},
      ),
      user(
        id: 'replacement-root',
        requestId: 'request-new',
        messageId: 'message-new',
        turnId: 'turn-new',
      ),
    ]);

    expect(state.events.map((event) => event.id), ['replacement-root']);
  });

  test('accepted replay removes the visible tail and tombstones late run and legacy events', () {
    final state = ConversationState();
    state.setHistory([
      user(
        id: 'prior-root',
        requestId: 'prior-request',
        messageId: 'prior-message',
        turnId: 'prior-turn',
        sessionId: 'session-1',
      ),
      user(
        id: 'old-root',
        requestId: 'old-request',
        messageId: 'old-message',
        turnId: 'old-turn',
        sessionId: 'session-1',
        runId: 'old-run',
      ),
      CanonicalEvent(
        id: 'legacy-tool',
        kind: EventKind.toolCall,
        timestamp: DateTime.utc(2026, 7, 18),
        sessionId: 'session-1',
        tool: const {'name': 'legacy'},
      ),
    ]);

    state.hideSupersededTail(
      sessionId: 'session-1',
      targetRequestId: 'old-request',
      turnId: 'old-turn',
      runId: 'old-run',
      messageId: 'old-message',
    );
    state.apply(
      CanonicalEvent(
        id: 'late-by-run',
        kind: EventKind.finalAnswer,
        timestamp: DateTime.utc(2026, 7, 18),
        sessionId: 'session-1',
        runId: 'old-run',
      ),
    );
    state.apply(
      CanonicalEvent(
        id: 'late-legacy-tool',
        kind: EventKind.toolCall,
        timestamp: DateTime.utc(2026, 7, 18),
        sessionId: 'session-1',
        tool: const {'name': 'legacy'},
      ),
    );

    expect(state.events.map((event) => event.id), ['prior-root']);
  });

  test('live turn rows place under their own root matching hydrated history order', () {
    final live = ConversationState();
    final rootOne = user(
      id: 'user-1',
      requestId: 'request-1',
      messageId: 'msg-1',
      turnId: 'turn-1',
      inputKind: 'root_turn',
      replayEligible: true,
      sessionId: 'session-1',
    );
    final rootTwo = user(
      id: 'user-2',
      requestId: 'request-2',
      messageId: 'msg-2',
      turnId: 'turn-2',
      inputKind: 'root_turn',
      replayEligible: true,
      sessionId: 'session-1',
    );
    final answerOne = CanonicalEvent(
      id: 'answer-1',
      kind: EventKind.finalAnswer,
      text: 'first answer',
      timestamp: DateTime.utc(2026, 7, 18),
      sessionId: 'session-1',
      metadata: const {'turn_id': 'turn-1'},
    );
    final answerTwo = CanonicalEvent(
      id: 'answer-2',
      kind: EventKind.finalAnswer,
      text: 'second answer',
      timestamp: DateTime.utc(2026, 7, 18),
      sessionId: 'session-1',
      metadata: const {'turn_id': 'turn-2'},
    );

    live.apply(rootOne);
    live.apply(rootTwo);
    live.apply(answerOne);
    live.apply(answerTwo);

    final hydrated = ConversationState()
      ..setHistory([rootOne, answerOne, rootTwo, answerTwo]);

    expect(live.events.map((event) => event.id), ['user-1', 'answer-1', 'user-2', 'answer-2']);
    expect(
      live.events.map((event) => event.id),
      hydrated.events.map((event) => event.id),
    );
  });

  test('accepted replay keeps an earlier turn row that sits after the replayed root', () {
    final state = ConversationState();
    state.setHistory([
      user(
        id: 'user-1',
        requestId: 'request-1',
        messageId: 'msg-1',
        turnId: 'turn-1',
        sessionId: 'session-1',
      ),
      CanonicalEvent(
        id: 'answer-1',
        kind: EventKind.finalAnswer,
        text: 'first answer',
        timestamp: DateTime.utc(2026, 7, 18),
        sessionId: 'session-1',
        metadata: const {'turn_id': 'turn-1'},
      ),
      user(
        id: 'user-2',
        requestId: 'request-2',
        messageId: 'msg-2',
        turnId: 'turn-2',
        sessionId: 'session-1',
      ),
      CanonicalEvent(
        id: 'answer-2',
        kind: EventKind.finalAnswer,
        text: 'second answer',
        timestamp: DateTime.utc(2026, 7, 18),
        sessionId: 'session-1',
        metadata: const {'turn_id': 'turn-2'},
      ),
    ]);
    state.moveToEnd('answer-1');

    state.hideSupersededTail(
      sessionId: 'session-1',
      targetRequestId: 'request-2',
      turnId: 'turn-2',
      messageId: 'msg-2',
    );

    expect(state.events.map((event) => event.id), ['user-1', 'answer-1']);
  });

  test('only daemon-eligible roots are replayable across steer projections', () {
    expect(
      user(
        id: 'delivered-steer',
        requestId: 'steer-req',
        messageId: 'msg-steer',
        turnId: 'turn-root',
        inputKind: 'steer',
        replayEligible: false,
      ).isReplayableRootTurn,
      isFalse,
    );
    expect(
      user(
        id: 'late-steer-user-row',
        requestId: 'late-steer-req',
        messageId: 'msg-late-steer',
        turnId: 'turn-root',
        inputKind: 'steer',
        replayEligible: false,
        steer: true,
      ).isReplayableRootTurn,
      isFalse,
    );
    expect(
      user(
        id: 'embedded-steer-projection',
        requestId: 'embedded-steer-req',
        messageId: 'msg-embedded-steer',
        turnId: 'turn-root',
        inputKind: 'steer',
        replayEligible: false,
      ).isReplayableRootTurn,
      isFalse,
    );
    expect(
      CanonicalEvent(
        id: 'pending-1',
        kind: EventKind.userMessage,
        text: 'nudge',
        timestamp: DateTime.utc(2026, 7, 18),
        metadata: const {
          'request_id': 'pending-req',
          'message_id': 'pending-message',
          'turn_id': 'turn-root',
          'input_kind': 'steer',
          'replay_eligible': false,
          'pending_steer_state': 'pending',
        },
      ).isReplayableRootTurn,
      isFalse,
    );
    expect(
      user(
        id: 'root-1',
        requestId: 'root-req',
        messageId: 'msg-root',
        turnId: 'turn-root',
        inputKind: 'root_turn',
        replayEligible: true,
      ).isReplayableRootTurn,
      isTrue,
    );
    expect(
      user(
        id: 'daemon-ineligible-root',
        requestId: 'ineligible-req',
        messageId: 'msg-ineligible',
        turnId: 'turn-ineligible',
        inputKind: 'root_turn',
        replayEligible: false,
      ).isReplayableRootTurn,
      isFalse,
    );
    expect(
      user(
        id: 'unclassified-user',
        requestId: 'unclassified-req',
        messageId: 'msg-unclassified',
        turnId: 'turn-unclassified',
        replayEligible: true,
      ).isReplayableRootTurn,
      isFalse,
    );
    expect(
      user(id: 'legacy-1', requestId: 'legacy-req').isReplayableRootTurn,
      isFalse,
    );
  });

  test('promoted and steered first-class rows are replayable while legacy steer stays excluded', () {
    expect(
      user(
        id: 'promoted-steer',
        requestId: 'steer-req',
        messageId: 'msg-steer',
        turnId: 'turn-promoted',
        inputKind: 'root_turn',
        replayEligible: true,
      ).isReplayableRootTurn,
      isTrue,
    );
    expect(
      user(
        id: 'steered-user-row',
        requestId: 'steer-req-2',
        messageId: 'msg-steer-2',
        turnId: 'turn-active',
        inputKind: 'root_turn',
        replayEligible: true,
      ).isReplayableRootTurn,
      isTrue,
    );
    expect(
      user(
        id: 'legacy-steer-row',
        requestId: 'legacy-req',
        messageId: 'legacy-msg',
        turnId: 'legacy-turn',
        inputKind: 'steer',
        replayEligible: true,
      ).isReplayableRootTurn,
      isFalse,
    );
  });

  test('store hides the superseded turn only after accepted replay', () {
    final store = DeviceConversationStore();
    addTearDown(store.dispose);
    store.activateSession('session-1');
    store.setHistory([
      user(id: 'user-1', requestId: 'request-1', messageId: 'msg-1', turnId: 'turn-1'),
      CanonicalEvent(
        id: 'answer-1',
        kind: EventKind.finalAnswer,
        text: 'first answer',
        timestamp: DateTime.utc(2026, 7, 18),
        metadata: const {'turn_id': 'turn-1'},
      ),
      user(id: 'user-2', requestId: 'request-2', messageId: 'msg-2', turnId: 'turn-2'),
      CanonicalEvent(
        id: 'answer-2',
        kind: EventKind.finalAnswer,
        text: 'second answer',
        timestamp: DateTime.utc(2026, 7, 18),
        metadata: const {'turn_id': 'turn-2'},
      ),
    ]);

    store.applyTurnReplayAccepted(
      sessionId: 'other-session',
      targetRequestId: 'request-2',
      targetTurnId: 'turn-2',
      targetMessageId: 'msg-2',
    );
    expect(store.currentMessages.map((event) => event.id), [
      'user-1',
      'answer-1',
      'user-2',
      'answer-2',
    ]);

    store.applyTurnReplayAccepted(
      sessionId: 'session-1',
      targetRequestId: 'request-2',
      targetTurnId: 'turn-2',
      targetMessageId: 'msg-2',
    );
    expect(store.currentMessages.map((event) => event.id), ['user-1', 'answer-1']);
  });

  test(
    'shared turn replay of the latest root keeps its earlier same-turn row live and hydrated',
    () {
      final state = ConversationState();
      final userOne = user(
        id: 'user-1',
        requestId: 'request-1',
        messageId: 'msg-1',
        turnId: 'turn-shared',
        inputKind: 'root_turn',
        replayEligible: true,
        sessionId: 'session-1',
      );
      final userTwo = user(
        id: 'user-2',
        requestId: 'request-2',
        messageId: 'msg-2',
        turnId: 'turn-shared',
        inputKind: 'root_turn',
        replayEligible: true,
        sessionId: 'session-1',
      );
      final answer = CanonicalEvent(
        id: 'answer-1',
        kind: EventKind.finalAnswer,
        text: 'batch answer',
        timestamp: DateTime.utc(2026, 7, 18),
        sessionId: 'session-1',
        metadata: const {'turn_id': 'turn-shared'},
      );
      state.setHistory([userOne, userTwo, answer]);

      expect(
        state.hideSupersededTail(
          sessionId: 'session-1',
          targetRequestId: 'request-2',
          turnId: 'turn-shared',
          messageId: 'msg-2',
        ),
        isTrue,
      );
      expect(state.events.map((event) => event.id), ['user-1']);

      state.apply(userTwo);
      state.apply(answer);
      state.apply(
        CanonicalEvent(
          id: 'late-answer',
          kind: EventKind.finalAnswer,
          text: 'late old answer',
          timestamp: DateTime.utc(2026, 7, 18),
          sessionId: 'session-1',
          metadata: const {'turn_id': 'turn-shared'},
        ),
      );
      expect(state.events.map((event) => event.id), ['user-1']);

      final replacement = user(
        id: 'replacement',
        requestId: 'request-3',
        messageId: 'msg-3',
        turnId: 'turn-replacement',
        inputKind: 'root_turn',
        replayEligible: true,
        sessionId: 'session-1',
      );
      state.setHistory([
        userOne,
        replacement,
        CanonicalEvent(
          id: 'user-2-superseded',
          kind: EventKind.userMessage,
          text: 'stale second root',
          timestamp: DateTime.utc(2026, 7, 18),
          sessionId: 'session-1',
          metadata: const {
            'request_id': 'request-2',
            'message_id': 'msg-2',
            'turn_id': 'turn-shared',
            'input_kind': 'root_turn',
            'replay_eligible': true,
            'history_status': 'superseded',
          },
        ),
        CanonicalEvent(
          id: 'answer-superseded',
          kind: EventKind.finalAnswer,
          text: 'stale answer',
          timestamp: DateTime.utc(2026, 7, 18),
          sessionId: 'session-1',
          metadata: const {
            'turn_id': 'turn-shared',
            'history_status': 'superseded',
          },
        ),
      ]);
      expect(state.events.map((event) => event.id), [
        'user-1',
        'replacement',
      ]);
    },
  );

  test(
    'replaying an earlier root hides its exact tail including compaction events',
    () {
      final state = ConversationState();
      final prior = user(
        id: 'prior',
        requestId: 'prior-request',
        messageId: 'prior-message',
        turnId: 'prior-turn',
        inputKind: 'root_turn',
        replayEligible: true,
        sessionId: 'session-1',
      );
      final target = user(
        id: 'target',
        requestId: 'target-request',
        messageId: 'target-message',
        turnId: 'target-turn',
        inputKind: 'root_turn',
        replayEligible: true,
        sessionId: 'session-1',
      );
      state.setHistory([
        prior,
        CanonicalEvent(
          id: 'prior-answer',
          kind: EventKind.finalAnswer,
          text: 'prior',
          timestamp: DateTime.utc(2026, 7, 18),
          sessionId: 'session-1',
          metadata: const {'turn_id': 'prior-turn'},
        ),
        target,
        CanonicalEvent(
          id: 'target-answer',
          kind: EventKind.finalAnswer,
          text: 'target',
          timestamp: DateTime.utc(2026, 7, 18),
          sessionId: 'session-1',
          metadata: const {'turn_id': 'target-turn'},
        ),
        CanonicalEvent(
          id: 'compaction-1',
          kind: EventKind.informational,
          status: EventStatus.done,
          text: 'Context compacted',
          timestamp: DateTime.utc(2026, 7, 18),
          sessionId: 'session-1',
          metadata: const {
            'compaction_event': true,
            'compaction_status': 'done',
          },
        ),
        user(
          id: 'later',
          requestId: 'later-request',
          messageId: 'later-message',
          turnId: 'later-turn',
          inputKind: 'root_turn',
          replayEligible: true,
          sessionId: 'session-1',
        ),
        CanonicalEvent(
          id: 'later-answer',
          kind: EventKind.finalAnswer,
          text: 'later',
          timestamp: DateTime.utc(2026, 7, 18),
          sessionId: 'session-1',
          metadata: const {'turn_id': 'later-turn'},
        ),
      ]);

      expect(
        state.hideSupersededTail(
          sessionId: 'session-1',
          targetRequestId: 'target-request',
          turnId: 'target-turn',
          messageId: 'target-message',
        ),
        isTrue,
      );
      expect(state.events.map((event) => event.id), ['prior', 'prior-answer']);
      state.apply(
        CanonicalEvent(
          id: 'late-target-answer',
          kind: EventKind.finalAnswer,
          text: 'late',
          timestamp: DateTime.utc(2026, 7, 18),
          sessionId: 'session-1',
          metadata: const {'turn_id': 'target-turn'},
        ),
      );
      expect(state.events.map((event) => event.id), ['prior', 'prior-answer']);
    },
  );

  test(
    'accepted replay admits the task-scoped background result but keeps stale turn events blocked',
    () {
      final state = ConversationState();
      state.setHistory([
        user(
          id: 'prior-root',
          requestId: 'prior-request',
          messageId: 'prior-message',
          turnId: 'prior-turn',
          sessionId: 'session-1',
        ),
        CanonicalEvent(
          id: 'moved-call',
          kind: EventKind.toolCall,
          status: EventStatus.running,
          timestamp: DateTime.utc(2026, 7, 18),
          sessionId: 'session-1',
          toolCallId: 'call-1',
          tool: const {'name': 'system_ask_user'},
          metadata: const {
            'background': {'state': 'awaiting_user', 'task_id': 'task-1'},
          },
        ),
        user(
          id: 'replayed-root',
          requestId: 'replayed-request',
          messageId: 'replayed-message',
          turnId: 'replayed-turn',
          sessionId: 'session-1',
        ),
        CanonicalEvent(
          id: 'replayed-answer',
          kind: EventKind.finalAnswer,
          text: 'replayed answer',
          timestamp: DateTime.utc(2026, 7, 18),
          sessionId: 'session-1',
          metadata: const {'turn_id': 'replayed-turn'},
        ),
      ]);

      state.hideSupersededTail(
        sessionId: 'session-1',
        targetRequestId: 'replayed-request',
        turnId: 'replayed-turn',
        messageId: 'replayed-message',
      );

      state.apply(
        CanonicalEvent(
          id: 'background:task-1',
          kind: EventKind.informational,
          status: EventStatus.done,
          text: 'Background task task-1 finished.',
          timestamp: DateTime.utc(2026, 7, 18, 1),
          sessionId: 'session-1',
          metadata: const {
            'origin_kind': 'background_result',
            'informational': true,
            'informational_kind': 'background_result',
            'message_id': 'background:task-1',
            'background_task_id': 'task-1',
            'background_task_status': 'done',
          },
        ),
      );

      final movedRow = state.events.firstWhere((event) => event.id == 'moved-call');
      expect(movedRow.background?.state, 'done');

      state.apply(
        CanonicalEvent(
          id: 'late-legacy-tool',
          kind: EventKind.toolCall,
          timestamp: DateTime.utc(2026, 7, 18),
          sessionId: 'session-1',
          tool: const {'name': 'legacy'},
        ),
      );
      expect(state.events.where((event) => event.id == 'late-legacy-tool'), isEmpty);
    },
  );
}
