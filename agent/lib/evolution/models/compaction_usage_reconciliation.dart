import 'package:sanad_agent/engine/compaction/compaction.dart';

import 'compaction_operation_record.dart';

/// Result of one write-once compaction usage reconciliation.
///
/// [changed] is true only when this call performed the fresh write-once
/// confirmation; an accepted idempotent repeat returns the existing [record]
/// with [changed] false.
class CompactionUsageReconciliation {
  final CompactionOperationRecord record;
  final bool changed;

  const CompactionUsageReconciliation._({
    required this.record,
    required this.changed,
  });

  const CompactionUsageReconciliation.confirmed(
    CompactionOperationRecord record,
  ) : this._(record: record, changed: true);

  const CompactionUsageReconciliation.unchanged(
    CompactionOperationRecord record,
  ) : this._(record: record, changed: false);
}

/// Target outcome of the first confirmed post-boundary input (Task 118
/// Stage3A): met when the complete request fits the target recorded over
/// the full window `W`. Operations recorded under the earlier usable-budget
/// tail-only scope, or without a target, stay `unknown`.
TargetOutcome postBoundaryTargetOutcome(
  CompactionOperationRecord operation,
  int inputTokens,
) {
  final snapshot = operation.diagnostics?.decisionSnapshot;
  final target = snapshot?['target_request_tokens'];
  if (snapshot?['target_scope'] != 'context_window' ||
      target is! num ||
      target <= 0) {
    return TargetOutcome.unknown;
  }
  return inputTokens <= target ? TargetOutcome.met : TargetOutcome.notMet;
}
