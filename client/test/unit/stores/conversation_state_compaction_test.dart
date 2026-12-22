import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/domain/models/llm_usage_snapshot.dart';
import 'package:sanad_client/features/conversations/domain/stores/conversation_state.dart';

CanonicalEvent _compactionEvent({
  required String compactionId,
  required EventStatus status,
  String? text,
  Map<String, dynamic>? metadata,
  DateTime? timestamp,
}) {
  return CanonicalEvent(
    id: 'compaction_$compactionId',
    kind: EventKind.informational,
    status: status,
    text: text ?? 'compaction ${status.name}',
    timestamp: timestamp ?? DateTime.utc(2026, 8, 29),
    sessionId: 'session-1',
    metadata: {
      'compaction_event': true,
      'compaction_id': compactionId,
      'compaction_status': status.name,
      'compaction_trigger': 'manual',
      ...?metadata,
    },
  );
}

CanonicalEvent _toolEvent({
  required EventStatus status,
  String toolCallId = 'tool-1',
  Map<String, dynamic>? tool,
}) {
  return CanonicalEvent(
    id: 'tool_$toolCallId',
    kind: EventKind.toolCall,
    status: status,
    text: '',
    timestamp: DateTime.utc(2026, 8, 29),
    sessionId: 'session-1',
    toolCallId: toolCallId,
    tool: {'tool': 'search', ...?tool},
  );
}

void main() {
  group('ConversationState compaction terminal guard', () {
    test('a completed terminal replaces the running row for the same id', () {
      final state = ConversationState();
      state.apply(
        _compactionEvent(
          compactionId: 'cmp-1',
          status: EventStatus.running,
          text: 'Context compacting',
        ),
      );
      state.apply(
        _compactionEvent(
          compactionId: 'cmp-1',
          status: EventStatus.done,
          text: 'Context compacted',
        ),
      );

      expect(state.events, hasLength(1));
      expect(state.events.single.text, 'Context compacted');
      expect(state.events.single.status, EventStatus.done);
      expect(state.events.single.metadata?['compaction_status'], 'done');
    });

    test('a late running row never revives a terminal', () {
      final state = ConversationState();
      state.apply(_compactionEvent(compactionId: 'cmp-2', status: EventStatus.done));
      state.apply(_compactionEvent(compactionId: 'cmp-2', status: EventStatus.running));

      expect(state.events, hasLength(1));
      expect(state.events.single.status, EventStatus.done);
    });

    test('a lower-ranked conflicting terminal is rejected', () {
      final state = ConversationState();
      state.apply(_compactionEvent(compactionId: 'cmp-3', status: EventStatus.error));
      state.apply(_compactionEvent(compactionId: 'cmp-3', status: EventStatus.done));

      expect(state.events, hasLength(1));
      expect(state.events.single.status, EventStatus.error);
    });

    test('a higher-ranked terminal supersedes exactly as it does for a tool', () {
      final state = ConversationState();
      state.apply(_compactionEvent(compactionId: 'cmp-4', status: EventStatus.done));
      state.apply(_compactionEvent(compactionId: 'cmp-4', status: EventStatus.error));
      state.apply(_toolEvent(status: EventStatus.done));
      state.apply(_toolEvent(status: EventStatus.error));

      expect(state.events, hasLength(2));
      expect(state.events[0].status, EventStatus.error);
      expect(state.events[1].status, EventStatus.error);
    });

    test('a duplicate terminal keeps one row and same-terminal enrichment merges metadata in place', () {
      final state = ConversationState();
      state.apply(_toolEvent(status: EventStatus.done, toolCallId: 'tool-before'));
      state.apply(_compactionEvent(compactionId: 'cmp-5', status: EventStatus.done));
      state.apply(
        _compactionEvent(
          compactionId: 'cmp-5',
          status: EventStatus.done,
          metadata: const {'provider_confirmed_request_tokens_after': 1234},
        ),
      );

      expect(state.events, hasLength(2));
      expect(state.events[1].metadata?['compaction_id'], 'cmp-5');
      expect(state.events[1].metadata?['provider_confirmed_request_tokens_after'], 1234);
    });

    test('a cancelled replay merges to one cancelled terminal', () {
      final state = ConversationState();
      state.apply(
        _compactionEvent(
          compactionId: 'cmp-6',
          status: EventStatus.running,
          text: 'Context compacting',
        ),
      );
      state.apply(
        _compactionEvent(
          compactionId: 'cmp-6',
          status: EventStatus.cancelled,
          text: 'Context compaction cancelled',
        ),
      );
      // A replay of the started row and a conflicting completed terminal must
      // not replace the cancelled outcome.
      state.apply(_compactionEvent(compactionId: 'cmp-6', status: EventStatus.running));
      state.apply(_compactionEvent(compactionId: 'cmp-6', status: EventStatus.done));

      expect(state.events, hasLength(1));
      expect(state.events.single.status, EventStatus.cancelled);
      expect(state.events.single.text, 'Context compaction cancelled');
    });

    test('#616 keeps identical completed usage to one row and accepts enrichment', () {
      final state = ConversationState();
      final completed = _compactionEvent(
        compactionId: 'cmp-7',
        status: EventStatus.done,
        metadata: const {
          'context_window_tokens': 128000,
          'estimated_request_tokens_after': 8977,
        },
      );
      state.apply(completed);
      state.apply(completed);

      expect(state.events, hasLength(1));
      expect(latestContextUsage(state.events)?.inputTokens, 8977);

      state.apply(
        _compactionEvent(
          compactionId: 'cmp-7',
          status: EventStatus.done,
          metadata: const {
            'context_window_tokens': 128000,
            'estimated_request_tokens_after': 8977,
            'provider_confirmed_request_tokens_after': 8500,
          },
        ),
      );

      expect(state.events, hasLength(1));
      expect(latestContextUsage(state.events)?.inputTokens, 8500);
    });

    test('the usage checkpoint advances only for a completed compaction', () {
      final state = ConversationState();
      state.apply(
        CanonicalEvent(
          id: 'answer-1',
          kind: EventKind.finalAnswer,
          status: EventStatus.done,
          text: 'answer',
          timestamp: DateTime.utc(2026, 8, 29),
          contextUsage: const LlmUsageSnapshot(inputTokens: 500, contextWindowTokens: 1000),
        ),
      );
      state.apply(
        _compactionEvent(
          compactionId: 'cmp-8',
          status: EventStatus.running,
          metadata: const {
            'context_window_tokens': 128000,
            'estimated_request_tokens_after': 100,
          },
        ),
      );

      expect(latestContextUsage(state.events)?.inputTokens, 500);

      state.apply(
        _compactionEvent(
          compactionId: 'cmp-8',
          status: EventStatus.done,
          metadata: const {
            'context_window_tokens': 128000,
            'estimated_request_tokens_after': 100,
          },
        ),
      );

      expect(latestContextUsage(state.events)?.inputTokens, 100);
    });

    test('history hydration folds started then cancelled into one tile', () {
      final state = ConversationState();
      state.setHistory([
        _compactionEvent(compactionId: 'cmp-9', status: EventStatus.running),
        _compactionEvent(compactionId: 'cmp-9', status: EventStatus.cancelled),
      ]);

      expect(state.events, hasLength(1));
      expect(state.events.single.status, EventStatus.cancelled);
    });
  });
}
