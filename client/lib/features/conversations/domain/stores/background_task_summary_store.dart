import 'dart:async';

import 'package:sanad_client/features/conversations/domain/models/background_task_summary.dart';

/// The Agent-reported background task counts of every session this device
/// knows, from `sessions_list` rows and `session.background_tasks_changed`.
///
/// One owner of those counts: the sidebar reads them through the store's
/// attention projection, and the shown conversation's list owner refreshes on
/// [changed] instead of polling. Both zero removes the entry.
class BackgroundTaskSummaryStore {
  final Map<String, BackgroundTaskSummary> _bySession = {};
  final StreamController<String> _changedController = StreamController<String>.broadcast();

  /// The session ids that carry non-zero counts.
  Iterable<String> get sessionIds => _bySession.keys;

  Stream<String> get changed => _changedController.stream;

  BackgroundTaskSummary forSession(String sessionId) => _bySession[sessionId] ?? BackgroundTaskSummary.zero;

  /// Applies one session's wire object; returns whether the counts changed.
  bool apply(String sessionId, dynamic raw) {
    final next = BackgroundTaskSummary.fromWire(raw);
    final previous = _bySession[sessionId] ?? BackgroundTaskSummary.zero;
    if (previous == next) return false;
    if (next.isEmpty) {
      _bySession.remove(sessionId);
    } else {
      _bySession[sessionId] = next;
    }
    if (!_changedController.isClosed) _changedController.add(sessionId);
    return true;
  }

  void dispose() => unawaited(_changedController.close());
}
