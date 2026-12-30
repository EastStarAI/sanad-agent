import 'package:sanad_agent/evolution/db/runtime/background_tool_task_repository.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/protocol/canonical_events.dart';

/// The per-session background counts carried by `sessions_list` and the live
/// `session_updated` signal (Task 927).
abstract final class BackgroundTaskSummary {
  static const String key = BackgroundTaskSourceWire.summaryKey;

  /// The live form always carries both counts, so ending the last task clears
  /// the Client's count instead of leaving the field out.
  static Map<String, dynamic> counts(
    int running,
    int awaiting, {
    Iterable<String> awaitingToolCallIds = const [],
  }) {
    final toolCallIds = [
      for (final id in awaitingToolCallIds)
        if (id.trim().isNotEmpty) id.trim(),
    ];
    return {
      BackgroundTaskSourceWire.running: running,
      BackgroundTaskSourceWire.awaiting: awaiting,
      if (toolCallIds.isNotEmpty)
        BackgroundTaskSourceWire.awaitingToolCallIds: toolCallIds,
    };
  }

  /// `sessions_list` omits a summary whose counts are both zero.
  static Map<String, dynamic>? whenLive(
    int running,
    int awaiting, {
    Iterable<String> awaitingToolCallIds = const [],
  }) => running == 0 && awaiting == 0
      ? null
      : counts(
          running,
          awaiting,
          awaitingToolCallIds: awaitingToolCallIds,
        );
}

/// Publishes a counts-only family event when running or awaiting counts change.
///
/// The durable repository is the one writer of `background_tool_tasks` and
/// reports every committed change, so one subscription covers a task that
/// moves, waits, resumes, ends, is cancelled or is removed. An unchanged count
/// (a deadline or fingerprint rewrite, the `delivered` transition) publishes
/// nothing.
class BackgroundTaskSummaryPublisher {
  BackgroundTaskSummaryPublisher({
    required BackgroundToolTaskRepository? Function() repository,
    required void Function(CanonicalEvent event) publishFamilyEvent,
  }) : _repository = repository,
       _publishFamilyEvent = publishFamilyEvent;

  final BackgroundToolTaskRepository? Function() _repository;
  final void Function(CanonicalEvent event) _publishFamilyEvent;
  final Map<String, ({int running, int awaiting, List<String> awaitingToolCallIds})> _lastPublished = {};

  void publishFor(String sessionId) {
    final repository = _repository();
    if (repository == null) return;
    final summary = repository.unfinishedSummaryForSession(sessionId);
    final previous = _lastPublished[sessionId];
    if (previous != null &&
        previous.running == summary.running &&
        previous.awaiting == summary.awaiting &&
        _sameIds(previous.awaitingToolCallIds, summary.awaitingToolCallIds)) {
      return;
    }
    _publishFamilyEvent(
      CanonicalEvent(
        type: CanonicalEventTypes.backgroundTasksChanged,
        sessionId: sessionId,
        payload: {
          'session_id': sessionId,
          BackgroundTaskSummary.key: BackgroundTaskSummary.counts(
            summary.running,
            summary.awaiting,
            awaitingToolCallIds: summary.awaitingToolCallIds,
          ),
        },
      ),
    );
    // Recorded only after a successful hand-over, so a failed publish repeats
    // on the next session change instead of being swallowed.
    _lastPublished[sessionId] = summary;
  }

  static bool _sameIds(List<String> left, List<String> right) {
    if (left.length != right.length) return false;
    for (var index = 0; index < left.length; index++) {
      if (left[index] != right[index]) return false;
    }
    return true;
  }
}
