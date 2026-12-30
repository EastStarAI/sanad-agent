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
  final Map<String, int> _versions = {};
  int _version = 0;
  int _epoch = 0;

  int get version => _version;

  /// Advanced whenever a connection-boundary reset forgets counts; a reply
  /// from an earlier epoch may not apply its stale answer.
  int get epoch => _epoch;
  final StreamController<String> _changedController = StreamController<String>.broadcast();

  /// The session ids that carry non-zero counts.
  Iterable<String> get sessionIds => _bySession.keys;

  Stream<String> get changed => _changedController.stream;

  BackgroundTaskSummary forSession(String sessionId) => _bySession[sessionId] ?? BackgroundTaskSummary.zero;

  /// Counts of every summary applied to the session so far; a read issued at
  /// one version may not overwrite a summary applied since.
  int versionFor(String sessionId) => _versions[sessionId] ?? 0;

  /// Forgets every count learned over a connection that was lost. The bumped
  /// versions stop an older in-flight list reply from restoring them.
  bool forgetAll() {
    _epoch++;
    if (_bySession.isEmpty) return false;
    _version++;
    for (final sessionId in _versions.keys.toList()) {
      _versions[sessionId] = _version;
    }
    _bySession.clear();
    return true;
  }

  /// Applies one session's wire object; returns whether the counts changed.
  bool apply(String sessionId, dynamic raw) {
    final next = BackgroundTaskSummary.fromWire(raw);
    final previous = _bySession[sessionId] ?? BackgroundTaskSummary.zero;
    _versions[sessionId] = ++_version;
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
