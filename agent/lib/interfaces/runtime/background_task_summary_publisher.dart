import 'package:logging/logging.dart';
import 'package:sanad_agent/evolution/db/runtime/background_tool_task_repository.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/protocol/canonical_events.dart';

/// The per-session background counts carried by `sessions_list` and the live
/// `session_updated` signal (Task 927).
abstract final class BackgroundTaskSummary {
  static const String key = BackgroundTaskSourceWire.summaryKey;

  /// The live form always carries both counts, so ending the last task clears
  /// the Client's count instead of leaving the field out.
  static Map<String, dynamic> counts(int running, int awaiting) => {
    BackgroundTaskSourceWire.running: running,
    BackgroundTaskSourceWire.awaiting: awaiting,
  };

  /// `sessions_list` omits a summary whose counts are both zero.
  static Map<String, dynamic>? whenLive(int running, int awaiting) =>
      running == 0 && awaiting == 0 ? null : counts(running, awaiting);
}

/// Publishes a session's background counts on the existing `session_updated`
/// live path whenever its running and awaiting counts change.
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
  final Map<String, ({int running, int awaiting})> _lastPublished = {};
  static final Logger _logger = Logger('BackgroundTaskSummaryPublisher');

  void publishFor(String sessionId) {
    final repository = _repository();
    if (repository == null) return;
    try {
      final counts = repository.unfinishedCountsForSession(sessionId);
      final previous = _lastPublished[sessionId];
      if (previous != null &&
          previous.running == counts.running &&
          previous.awaiting == counts.awaiting) {
        return;
      }
      _lastPublished[sessionId] = counts;
      _publishFamilyEvent(
        CanonicalEvent(
          type: CanonicalEventTypes.sessionUpdated,
          sessionId: sessionId,
          payload: {
            'session_id': sessionId,
            BackgroundTaskSummary.key: BackgroundTaskSummary.counts(
              counts.running,
              counts.awaiting,
            ),
          },
        ),
      );
    } catch (error) {
      // A failed publish must never fail the durable write that caused it.
      _logger.warning(
        'Background task summary publish failed: ${error.runtimeType}',
      );
    }
  }
}
