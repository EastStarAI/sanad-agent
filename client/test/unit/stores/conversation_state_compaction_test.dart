import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/data/mappers/unified_device_mapper.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/domain/stores/conversation_state.dart';

CanonicalEvent _compactionEvent({
  required String compactionId,
  required String status,
  required String text,
  EventStatus eventStatus = EventStatus.running,
}) {
  return CanonicalEvent(
    id: 'compaction_$compactionId',
    kind: EventKind.informational,
    status: eventStatus,
    text: text,
    timestamp: DateTime.utc(2026, 8, 29),
    sessionId: 'session-1',
    metadata: {
      'compaction_event': true,
      'compaction_id': compactionId,
      'compaction_status': status,
      'compaction_trigger': 'manual',
    },
  );
}

/// A live compaction lifecycle row produced by the real mapper from the wire
/// payload the Agent broadcasts, so the store sees exactly what the socket
/// delivers.
CanonicalEvent _liveCompaction({
  required String compactionId,
  required String status,
  String trigger = 'auto',
}) {
  final mapped = UnifiedDeviceMapper().mapLiveEvent({
    'event': 'context_compaction.$status',
    'payload': {
      'session_id': 'session-1',
      'compaction_id': compactionId,
      'trigger': trigger,
      'status': status,
      'started_at': '2026-08-29T00:00:00.000Z',
      if (status != 'started') 'completed_at': '2026-08-29T00:00:02.000Z',
    },
  });
  return mapped!;
}

CanonicalEvent _rootTurnRow() => CanonicalEvent(
  id: 'user-root',
  kind: EventKind.userMessage,
  text: 'root turn',
  timestamp: DateTime.utc(2026, 8, 29),
  sessionId: 'session-1',
  metadata: const {
    'request_id': 'request-root',
    'message_id': 'message-root',
    'turn_id': 'turn-root',
    'input_kind': 'root_turn',
  },
);

/// Arms the legacy replay barrier for `session-1` exactly as an accepted turn
/// replay does, which removes the matched visible tail.
void _armReplayBarrier(ConversationState state) {
  state.setHistory([_rootTurnRow()]);
  state.hideSupersededTail(
    sessionId: 'session-1',
    targetRequestId: 'request-root',
    turnId: 'turn-root',
    messageId: 'message-root',
  );
}

void main() {
  group('ConversationState compaction lifecycle', () {
    test('completed replaces started for the same compaction id', () {
      final state = ConversationState();
      state.apply(
        _compactionEvent(
          compactionId: 'cmp-1',
          status: 'started',
          text: 'Context compacting',
        ),
      );
      state.apply(
        _compactionEvent(
          compactionId: 'cmp-1',
          status: 'completed',
          text: 'Context compacted',
          eventStatus: EventStatus.done,
        ),
      );

      expect(state.events, hasLength(1));
      expect(state.events.single.text, 'Context compacted');
      expect(state.events.single.status, EventStatus.done);
      expect(state.events.single.metadata?['compaction_status'], 'completed');
    });

    test('rejects terminal regression when completed already applied', () {
      final state = ConversationState();
      state.apply(
        _compactionEvent(
          compactionId: 'cmp-2',
          status: 'completed',
          text: 'Context compacted',
          eventStatus: EventStatus.done,
        ),
      );
      state.apply(
        _compactionEvent(
          compactionId: 'cmp-2',
          status: 'started',
          text: 'Context compacting',
        ),
      );

      expect(state.events, hasLength(1));
      expect(state.events.single.metadata?['compaction_status'], 'completed');
    });

    test('rejects conflicting terminal transition after failure', () {
      final state = ConversationState();
      state.apply(
        _compactionEvent(
          compactionId: 'cmp-terminal',
          status: 'failed',
          text: 'Context compaction failed',
          eventStatus: EventStatus.error,
        ),
      );
      state.apply(
        _compactionEvent(
          compactionId: 'cmp-terminal',
          status: 'completed',
          text: 'Context compacted',
          eventStatus: EventStatus.done,
        ),
      );

      expect(state.events, hasLength(1));
      expect(state.events.single.text, 'Context compaction failed');
      expect(state.events.single.metadata?['compaction_status'], 'failed');
    });

    test('history hydration folds started then completed into one tile', () {
      final state = ConversationState();
      state.setHistory([
        _compactionEvent(
          compactionId: 'cmp-3',
          status: 'started',
          text: 'Auto context compacting',
        ),
        _compactionEvent(
          compactionId: 'cmp-3',
          status: 'completed',
          text: 'Auto context compacted',
          eventStatus: EventStatus.done,
        ),
      ]);

      expect(state.events, hasLength(1));
      expect(state.events.single.text, 'Auto context compacted');
    });

    // Issue #478: a session-scoped lifecycle row carries neither turn nor run
    // identity by design, so an armed replay barrier must not treat it as a
    // legacy replay artifact. Live and hydrated forms must agree.
    test('live started and completed yield one completed row behind an armed replay barrier', () {
      final state = ConversationState();
      _armReplayBarrier(state);
      expect(state.events, isEmpty);

      state.apply(_liveCompaction(compactionId: 'cmp-live', status: 'started'));
      expect(state.events, hasLength(1));
      expect(state.events.single.metadata?['compaction_status'], 'started');

      state.apply(_liveCompaction(compactionId: 'cmp-live', status: 'completed'));

      expect(state.events, hasLength(1));
      expect(state.events.single.metadata?['compaction_status'], 'completed');
      expect(state.events.single.text, 'Auto context compacted');
      expect(state.events.single.status, EventStatus.done);
    });

    test('live compaction failure still reaches the timeline behind an armed replay barrier', () {
      final state = ConversationState();
      _armReplayBarrier(state);

      state.apply(_liveCompaction(compactionId: 'cmp-failed', status: 'failed'));

      expect(state.events, hasLength(1));
      expect(state.events.single.metadata?['compaction_status'], 'failed');
      expect(state.events.single.status, EventStatus.error);
    });
  });

  group('ConversationState legacy replay barrier', () {
    test('a live session.forked row reaches the timeline behind an armed replay barrier', () {
      final state = ConversationState();
      _armReplayBarrier(state);
      final forked = UnifiedDeviceMapper().mapLiveEvent({
        'event': 'session.forked',
        'payload': {
          'session_id': 'session-1',
          'event_id': 'fork-event-1',
        },
      })!;

      state.apply(forked);

      expect(state.events, hasLength(1));
      expect(state.events.single.kind, EventKind.informational);
      expect(state.events.single.metadata?['informational_kind'], 'session_fork');
      expect(state.events.single.turnId, isNull);
      expect(state.events.single.runId, isNull);
    });

    test('a live session_route_transition row reaches the timeline behind an armed replay barrier', () {
      final state = ConversationState();
      _armReplayBarrier(state);
      final transition = UnifiedDeviceMapper().mapLiveEvent({
        'event': 'session_route_transition',
        'payload': {
          'session_id': 'session-1',
          'source': 'auto_failover',
          'previous_provider_instance_id': 'provider-old',
          'provider_instance_id': 'provider-new',
          'model': 'glm-5.2-exact',
          'reason': 'provider_rate_limit',
          'route_revision': 5,
          'created_at': '2026-08-29T00:00:01Z',
        },
      })!;

      state.apply(transition);

      expect(state.events, hasLength(1));
      expect(state.events.single.kind, EventKind.informational);
      expect(state.events.single.id, 'route_session-1_5');
    });

    test('a genuine legacy re-stream of a user or assistant row stays dropped', () {
      CanonicalEvent legacyAssistant() => CanonicalEvent(
        id: 'answer_legacy',
        kind: EventKind.finalAnswer,
        text: 'legacy assistant re-stream',
        timestamp: DateTime.utc(2026, 8, 29, 0, 0, 5),
        sessionId: 'session-1',
      );
      CanonicalEvent legacyUser() => CanonicalEvent(
        id: 'user_legacy',
        kind: EventKind.userMessage,
        text: 'legacy user re-stream',
        timestamp: DateTime.utc(2026, 8, 29, 0, 0, 6),
        sessionId: 'session-1',
      );

      // Without a replay the same identity-incomplete rows are ordinary live
      // rows, so the block below is caused by the barrier and not by the rows.
      final unarmed = ConversationState();
      unarmed.apply(legacyAssistant());
      unarmed.apply(legacyUser());
      expect(unarmed.events, hasLength(2));

      final armed = ConversationState();
      _armReplayBarrier(armed);
      armed.apply(legacyAssistant());
      armed.apply(legacyUser());

      expect(armed.events, isEmpty);
    });
  });
}
