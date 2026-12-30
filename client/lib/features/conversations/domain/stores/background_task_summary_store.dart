import 'dart:async';

import 'package:sanad_client/features/conversations/domain/models/background_task_summary.dart';

class _SummaryEntry {
  const _SummaryEntry({required this.summary, required this.epoch});

  final BackgroundTaskSummary summary;
  final int epoch;
}

/// The Agent-reported background task counts of every session this device
/// knows, from `sessions_list` rows and `session.background_tasks_changed`.
///
/// One owner of those counts: the sidebar reads them through the store's
/// attention projection, and the shown conversation's list owner refreshes on
/// [changed] instead of polling. Both zero removes the entry.
class BackgroundTaskSummaryStore {
  final Map<String, _SummaryEntry> _bySession = {};
  final Map<String, int> _versions = {};
  int _version = 0;
  int _epoch = 0;

  int get version => _version;

  /// Advanced whenever the connection epoch changes; a reply from an earlier
  /// epoch may not apply its stale answer.
  int get epoch => _epoch;

  final StreamController<String> _changedController = StreamController<String>.broadcast();

  /// The session ids that carry non-zero counts.
  Iterable<String> get sessionIds => _bySession.keys;

  Stream<String> get changed => _changedController.stream;

  bool isStale(String sessionId) {
    final entry = _bySession[sessionId];
    return entry != null && entry.epoch != _epoch;
  }

  BackgroundTaskSummary forSession(String sessionId) => _bySession[sessionId]?.summary ?? BackgroundTaskSummary.zero;

  /// Counts of every summary applied to the session so far; a read issued at
  /// one version may not overwrite a summary applied since.
  int versionFor(String sessionId) => _versions[sessionId] ?? 0;

  /// Marks every count learned over the previous connection as stale without
  /// clearing it; a row or live event in the new epoch replaces it.
  void markConnectionChanged() {
    _epoch++;
    _versions.clear();
  }

  /// Applies one session's wire object; returns whether the counts changed.
  bool apply(String sessionId, dynamic raw, {bool notify = true}) {
    final next = BackgroundTaskSummary.fromWire(raw);
    final entry = _bySession[sessionId];
    final previous = entry?.summary ?? BackgroundTaskSummary.zero;
    _versions[sessionId] = ++_version;
    if (previous == next) {
      if (entry != null && entry.epoch != _epoch) {
        _bySession[sessionId] = _SummaryEntry(summary: next, epoch: _epoch);
      }
      return false;
    }
    if (next.isEmpty) {
      _bySession.remove(sessionId);
    } else {
      _bySession[sessionId] = _SummaryEntry(summary: next, epoch: _epoch);
    }
    if (notify && !_changedController.isClosed) _changedController.add(sessionId);
    return true;
  }

  /// Clears old-epoch counts for sessions outside [keepSessionIds] after a full
  /// list reply settled the sessions it named.
  bool clearStaleExcept(Set<String> keepSessionIds, {bool notify = true}) {
    final removed = <String>[];
    _bySession.removeWhere((sessionId, entry) {
      if (entry.epoch == _epoch || keepSessionIds.contains(sessionId)) return false;
      removed.add(sessionId);
      return true;
    });
    if (removed.isEmpty) return false;
    final stamp = ++_version;
    for (final sessionId in removed) {
      _versions[sessionId] = stamp;
      if (notify && !_changedController.isClosed) _changedController.add(sessionId);
    }
    return true;
  }

  void dispose() => unawaited(_changedController.close());
}
