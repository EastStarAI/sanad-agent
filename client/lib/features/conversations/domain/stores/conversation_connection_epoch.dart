import 'package:sanad_client/features/conversations/domain/stores/background_task_summary_store.dart';
import 'package:sanad_client/features/conversations/domain/stores/session_execution_registry.dart';

/// Owns the connection epoch of one device conversation store: counts and
/// execution snapshots learned over an older connection stay visible until a
/// row, live event, or tail reply settles them in the current epoch.
class ConversationConnectionEpoch {
  const ConversationConnectionEpoch({
    required BackgroundTaskSummaryStore summaries,
    required SessionExecutionRegistry executions,
  }) : _summaries = summaries,
       _executions = executions;

  final BackgroundTaskSummaryStore _summaries;
  final SessionExecutionRegistry _executions;

  void markConnectionChanged() {
    _summaries.markConnectionChanged();
    _executions.markConnectionChanged();
  }

  ({bool summaries, bool executions}) clearStaleExcept(Set<String> keepSessionIds) => (
    summaries: _summaries.clearStaleExcept(keepSessionIds),
    executions: _executions.clearStaleExcept(keepSessionIds),
  );
}
