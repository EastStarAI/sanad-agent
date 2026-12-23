import 'package:sanad_agent/engine/compaction/compaction.dart';
import 'package:sanad_agent/engine/runtime/compaction_coordinator.dart';
import 'package:sanad_agent/interfaces/models/gateway_event.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/protocol/canonical_events.dart';
import 'package:sanad_agent/interfaces/runtime/compaction_lifecycle_broadcaster.dart';
import 'package:test/test.dart';

void main() {
  test('lifecycle transitions use distinct transport event ids', () {
    final responses = <GatewayResponse>[];
    final broadcaster = CompactionLifecycleBroadcaster(responses.add);
    final startedAt = DateTime.utc(2026, 8, 30);

    broadcaster.handle(
      CompactionLifecycleEvent(
        compactionId: 'cmp-1',
        sessionId: 'session-1',
        trigger: CompactionTrigger.auto,
        status: CompactionStatus.started,
        startedAt: startedAt,
      ),
    );
    broadcaster.handle(
      CompactionLifecycleEvent(
        compactionId: 'cmp-1',
        sessionId: 'session-1',
        trigger: CompactionTrigger.auto,
        status: CompactionStatus.completed,
        providerInstanceId: 'provider-1',
        modelId: 'gpt-5.6-sol',
        startedAt: startedAt,
        completedAt: startedAt.add(const Duration(seconds: 1)),
      ),
    );
    broadcaster.handle(
      CompactionLifecycleEvent(
        compactionId: 'cmp-1',
        sessionId: 'session-1',
        trigger: CompactionTrigger.auto,
        status: CompactionStatus.failed,
        failureReason: CompactionFailureReason.summarizationFailed,
        startedAt: startedAt,
        completedAt: startedAt.add(const Duration(seconds: 2)),
      ),
    );

    expect(responses, hasLength(3));
    expect(responses.map((response) => response.eventId), [
      'context_compaction:cmp-1:started',
      'context_compaction:cmp-1:completed',
      'context_compaction:cmp-1:failed',
    ]);
    for (final response in responses) {
      final payload = response.message.metadata?['canonical_payload'] as Map;
      expect(payload['compaction_id'], 'cmp-1');
    }
    final completedPayload =
        responses[1].message.metadata?['canonical_payload'] as Map;
    expect(completedPayload['provider_instance_id'], 'provider-1');
    expect(completedPayload['model_id'], 'gpt-5.6-sol');
    final failedPayload =
        responses[2].message.metadata?['canonical_payload'] as Map;
    expect(failedPayload['status'], 'failed');
    expect(failedPayload.containsKey('operation_status'), isFalse);
    expect(
      responses[2].message.metadata?['canonical_event_type'],
      CanonicalEventTypes.contextCompactionFailed,
    );
  });

  test('a cancelled terminal keeps the legacy failed projection', () {
    final responses = <GatewayResponse>[];
    final broadcaster = CompactionLifecycleBroadcaster(responses.add);
    final startedAt = DateTime.utc(2026, 8, 30);

    broadcaster.handle(
      CompactionLifecycleEvent(
        compactionId: 'cmp-2',
        sessionId: 'session-1',
        trigger: CompactionTrigger.manual,
        status: CompactionStatus.cancelled,
        startedAt: startedAt,
        completedAt: startedAt.add(const Duration(seconds: 3)),
      ),
    );

    final response = responses.single;
    expect(response.isComplete, isTrue);
    expect(response.eventId, 'context_compaction:cmp-2:cancelled');
    final metadata = response.message.metadata!;
    expect(
      metadata['canonical_event_type'],
      CanonicalEventTypes.contextCompactionFailed,
      reason: 'an old Client must render a terminal failed tile',
    );
    final payload = metadata['canonical_payload'] as Map;
    expect(payload['compaction_id'], 'cmp-2');
    expect(payload['status'], 'failed');
    expect(payload['operation_status'], 'cancelled');
    expect(payload.containsKey('failure_reason'), isFalse);
    expect(payload.containsKey('estimated_request_tokens_before'), isFalse);
  });
}
