/// Prints one JSON document per compaction terminal in both wire forms.
///
/// The live document comes from the real [CompactionLifecycleBroadcaster] and
/// the history document from the real [compactionLifecycleHistoryRow], so the
/// joint Client/Agent handoff test in 619c reads production mappings instead of
/// hand-written fixtures. It persists no artifact and generates no file.
library;

import 'dart:convert';

import 'package:sanad_agent/core/agent_runtime_service.dart';
import 'package:sanad_agent/engine/compaction/compaction.dart';
import 'package:sanad_agent/engine/runtime/compaction_coordinator.dart';
import 'package:sanad_agent/evolution/models/compaction_operation_record.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/handlers/session_history/history_row_placement.dart';
import 'package:sanad_agent/interfaces/runtime/compaction_lifecycle_broadcaster.dart';

const _route = RouteSignature(
  providerInstanceId: 'provider-sample',
  templateId: 'openai',
  protocol: 'openai_compatible',
  normalizedBaseUrl: 'https://api.example.com/v1',
  modelId: 'gpt-4o',
  configRevision: 1,
  credentialRevision: 1,
);

final _startedAt = DateTime.utc(2026, 12, 15, 9);
final _completedAt = _startedAt.add(const Duration(seconds: 12));

void main() {
  for (final status in [
    CompactionStatus.completed,
    CompactionStatus.failed,
    CompactionStatus.cancelled,
  ]) {
    final operation = _operation(status);

    Map<String, dynamic>? live;
    CompactionLifecycleBroadcaster((response) {
      final metadata = response.message.metadata ?? const {};
      live = {
        'event_id': response.eventId,
        'event_type': metadata['canonical_event_type'],
        ...?(metadata['canonical_payload'] as Map<String, dynamic>?),
      };
    }).handle(_lifecycleEvent(operation));

    print(
      jsonEncode({
        'terminal': status.wireValue,
        'live': live,
        'history': compactionLifecycleHistoryRow(operation),
      }),
    );
  }
}

CompactionOperationRecord _operation(CompactionStatus status) {
  const summary = CompactionInternalSummary(
    currentGoal: 'Ship compaction',
    latestUserRequest: 'Verify the wire samples',
    activeState: 'running',
    criticalContext: 'One cancellation scope per compaction',
    remainingWork: 'Hand the terminals to the Client test',
  );
  final metrics = CompactionMetrics(
    contextWindowTokens: 100000,
    effectiveInputBudgetTokens: 95000,
    autoThresholdTokens: 76000,
    estimatedRequestTokensBefore: 80000,
    estimatedRequestTokensAfter: 20000,
    retainedTailTokens: 5000,
    beforeMeasurementKind: CompactionMeasurementKind.estimated,
    duration: Duration(seconds: 12),
  );
  return CompactionOperationRecord(
    compactionId: 'cmp-sample',
    sessionId: 'session-sample',
    trigger: CompactionTrigger.manual,
    status: status,
    sourceHistoryRevision: const CompactionHistoryRevision(1),
    sourceRange: CompactionMessageRange(
      start: const CompactionMessageIdentity(1),
      end: const CompactionMessageIdentity(1),
    ),
    retainedTailRange: CompactionMessageRange(
      start: const CompactionMessageIdentity(2),
      end: const CompactionMessageIdentity(3),
    ),
    routeSignature: _route,
    metrics: status == CompactionStatus.completed ? metrics : null,
    internalSummary: status == CompactionStatus.completed ? summary : null,
    failureReason: status == CompactionStatus.failed
        ? CompactionFailureReason.summarizationFailed
        : null,
    startedAt: _startedAt,
    completedAt: _completedAt,
  );
}

CompactionLifecycleEvent _lifecycleEvent(CompactionOperationRecord operation) {
  return CompactionLifecycleEvent(
    compactionId: operation.compactionId,
    sessionId: operation.sessionId,
    trigger: operation.trigger,
    status: operation.status,
    failureReason: operation.failureReason,
    metrics: operation.metrics,
    providerInstanceId: operation.routeSignature.providerInstanceId,
    modelId: operation.routeSignature.modelId,
    startedAt: operation.startedAt,
    completedAt: operation.completedAt,
  );
}
