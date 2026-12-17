import '../../core/models/message.dart';

/// Exact result of one history write: base/committed revision, whether any
/// durable row actually mutated, displayed-generation rewrite outcome, exact
/// changed identities and the committed message list built without a second
/// full-history read.
class SessionHistoryWriteResult {
  final int baseRevision;
  final int committedRevision;
  final bool changed;
  final bool rewritesDisplayedRows;
  final int? displayedGeneration;
  final Set<String> changedMessageIds;
  final List<Message> committedMessages;

  const SessionHistoryWriteResult({
    required this.baseRevision,
    required this.committedRevision,
    required this.changed,
    required this.rewritesDisplayedRows,
    required this.displayedGeneration,
    required this.changedMessageIds,
    required this.committedMessages,
  });
}
