import 'dart:convert';

import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/interfaces/models/gateway_event.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/protocol/canonical_events.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/translators/agent_to_canonical.dart';
import 'package:test/test.dart';

void main() {
  group('AgentToCanonical failed_turn', () {
    test('translates a committed failed_turn response before isComplete', () {
      final canonical = AgentToCanonical.translate(
        GatewayResponse(
          sessionId: 'session-1',
          message: Message(
            role: MessageRole.assistant,
            content: 'Provider request failed.',
            metadata: const {
              'display_kind': 'failed_turn',
              'message_id': 'failed-1',
              'turn_id': 'turn-1',
              'history_status': 'active',
              'request_id': 'req-1',
              'replies_to_message_id': 'root-1',
              'provider_instance_id': 'inst-1',
              'provider_display_name': 'Provider One',
              'model': 'model-1',
              'reason': 'invalid_request',
              'retryable': false,
              'title': 'Provider request failed',
              'message': 'Provider request failed.',
              'provider_message':
                  'Invalid request: the request envelope was rejected.',
              'actions': ['change_provider', 'retry'],
              'created_at': '2026-12-17T10:00:00+02:00',
            },
          ),
          isComplete: true,
          runId: 'run-1',
          turnId: 'turn-1',
          requestId: 'req-1',
        ),
      );

      expect(canonical.type, CanonicalEventTypes.failedTurn);
      final payload = canonical.payload;
      expect(payload['id'], 'failed-1');
      expect(payload['sender'], 'ai');
      expect(payload['type'], 'failed_turn');
      expect(payload['content'], 'Provider request failed.');
      expect(payload['request_id'], 'req-1');
      expect(payload['replies_to_message_id'], 'root-1');
      expect(payload['provider_instance_id'], 'inst-1');
      expect(payload['provider_display_name'], 'Provider One');
      expect(payload['model'], 'model-1');
      expect(payload['reason'], 'invalid_request');
      expect(payload['retryable'], isFalse);
      expect(payload['title'], 'Provider request failed');
      expect(payload['message'], 'Provider request failed.');
      expect(
        payload['provider_message'],
        'Invalid request: the request envelope was rejected.',
      );
      expect(payload['actions'], ['change_provider', 'retry']);
      expect(payload['message_id'], 'failed-1');
      expect(payload['turn_id'], 'turn-1');
      expect(payload['run_id'], 'run-1');
      expect(payload['history_status'], 'active');
      expect(payload['replay_eligible'], isFalse);
      expect(
        payload['created_at'],
        DateTime.utc(2026, 12, 17, 8).toIso8601String(),
      );
      final metadata = payload['metadata'] as Map<String, dynamic>;
      expect(metadata['display_kind'], 'failed_turn');
    });

    test('old-Client unknown-type fixture ignores the additive failed_turn', () {
      final canonical = AgentToCanonical.translate(
        GatewayResponse(
          sessionId: 'session-1',
          message: Message(
            role: MessageRole.assistant,
            content: 'Provider request failed.',
            metadata: const {
              'display_kind': 'failed_turn',
              'message_id': 'failed-1',
              'turn_id': 'turn-1',
              'title': 'Provider request failed',
              'message': 'Provider request failed.',
              'created_at': '2026-12-17T10:00:00.000Z',
            },
          ),
          isComplete: true,
        ),
      );
      final decoded = CanonicalEvent.fromJson(
        jsonDecode(jsonEncode(canonical.toJson())) as Map<String, dynamic>,
      );

      // A pre-460a Client decoder switches on this fixed allowlist and skips
      // anything else, staying idle while the next message runs normally.
      const legacyKnownTypes = <String>{
        'thought',
        'thought_stream',
        'reasoning_stream',
        'reasoning',
        'tool_call',
        'final_answer',
      };
      Object? decodeLegacy(CanonicalEvent event) =>
          legacyKnownTypes.contains(event.type) ? event.payload : null;

      expect(decoded.type, 'failed_turn');
      expect(legacyKnownTypes, isNot(contains(decoded.type)));
      expect(decodeLegacy(decoded), isNull);
      expect(CanonicalEventTypes.failedTurn, isNot('final_answer'));
    });
  });
}
