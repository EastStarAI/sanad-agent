import '../../../core/models/message.dart';
import 'session_execution_state_coordinator.dart';

enum TerminalCommitMode { inserted, stamped }

/// Explicit terminal commit outcome: whether the durable assistant row was
/// inserted or an exact final row was stamped, its revision transition and
/// committed assistant identity.
class TerminalCommitResult {
  final TerminalCommitOutcome outcome;
  final TerminalCommitMode? mode;
  final int? baseRevision;
  final int? committedRevision;
  final Message? committedAssistant;
  final String? targetMessageId;

  const TerminalCommitResult({
    required this.outcome,
    this.mode,
    this.baseRevision,
    this.committedRevision,
    this.committedAssistant,
    this.targetMessageId,
  });

  factory TerminalCommitResult.nonCommitted(TerminalCommitOutcome outcome) =>
      TerminalCommitResult(outcome: outcome);

  bool get isCommitted => outcome == TerminalCommitOutcome.committed;

  /// True only when the committed terminal row actually mutated persisted
  /// history; an idempotent exact-row commit does not bump the revision.
  bool get changed =>
      isCommitted &&
      baseRevision != null &&
      committedRevision != null &&
      committedRevision != baseRevision;
}
