import 'package:equatable/equatable.dart';
import 'package:sanad_client/features/conversations/domain/models/session_execution_snapshot.dart';

enum SessionExecutionApplyDisposition {
  applied,
  refreshedObservation,
  idempotent,
  rejectedStaleRevision,
  rejectedConflictingRevision,
}

class SessionExecutionApplyResult extends Equatable {
  final SessionExecutionApplyDisposition disposition;
  final SessionExecutionSnapshot current;
  final SessionExecutionSnapshot incoming;
  final String diagnostic;

  const SessionExecutionApplyResult({
    required this.disposition,
    required this.current,
    required this.incoming,
    required this.diagnostic,
  });

  bool get accepted =>
      disposition == SessionExecutionApplyDisposition.applied ||
      disposition == SessionExecutionApplyDisposition.refreshedObservation ||
      disposition == SessionExecutionApplyDisposition.idempotent;
  bool get changed =>
      disposition == SessionExecutionApplyDisposition.applied ||
      disposition == SessionExecutionApplyDisposition.refreshedObservation;

  @override
  List<Object?> get props => [disposition, current, incoming, diagnostic];
}

class _ExecutionEntry {
  const _ExecutionEntry({required this.snapshot, required this.epoch});

  final SessionExecutionSnapshot snapshot;
  final int epoch;
}

class SessionExecutionRegistry {
  final Map<String, _ExecutionEntry> _entries = {};
  int _epoch = 0;

  int get epoch => _epoch;

  Map<String, SessionExecutionSnapshot> get snapshotsBySessionId =>
      Map.unmodifiable({for (final entry in _entries.entries) entry.key: entry.value.snapshot});

  SessionExecutionSnapshot snapshotFor(String sessionId) =>
      _entries[sessionId]?.snapshot ?? SessionExecutionSnapshot.virtualIdle(sessionId);

  bool isStale(String sessionId) {
    final entry = _entries[sessionId];
    return entry != null && entry.epoch != _epoch;
  }

  /// Marks every snapshot learned over the previous connection as stale
  /// without clearing it; the next row, live event, or tail replaces it.
  void markConnectionChanged() => _epoch++;

  bool clearStaleExcept(Set<String> keepSessionIds) {
    final before = _entries.length;
    _entries.removeWhere(
      (sessionId, entry) => entry.epoch != _epoch && !keepSessionIds.contains(sessionId),
    );
    return _entries.length != before;
  }

  SessionExecutionApplyResult apply(SessionExecutionSnapshot incoming) {
    final entry = _entries[incoming.sessionId];
    final current = entry?.snapshot ?? SessionExecutionSnapshot.virtualIdle(incoming.sessionId);
    final staleEpoch = entry != null && entry.epoch != _epoch;
    if (!staleEpoch) {
      if (incoming.revision < current.revision) {
        return SessionExecutionApplyResult(
          disposition: SessionExecutionApplyDisposition.rejectedStaleRevision,
          current: current,
          incoming: incoming,
          diagnostic:
              'Rejected stale execution revision ${incoming.revision} for ${incoming.sessionId}; current revision is ${current.revision}.',
        );
      }

      if (incoming.revision == current.revision) {
        if (incoming == current) {
          return SessionExecutionApplyResult(
            disposition: SessionExecutionApplyDisposition.idempotent,
            current: current,
            incoming: incoming,
            diagnostic: 'Execution revision ${incoming.revision} for ${incoming.sessionId} is an identical replay.',
          );
        }
        if (incoming.hasSameAuthorityAs(current) && (incoming.elapsedMs ?? -1) >= (current.elapsedMs ?? -1)) {
          _entries[incoming.sessionId] = _ExecutionEntry(snapshot: incoming, epoch: _epoch);
          return SessionExecutionApplyResult(
            disposition: SessionExecutionApplyDisposition.refreshedObservation,
            current: incoming,
            incoming: incoming,
            diagnostic:
                'Refreshed elapsed observation for execution revision ${incoming.revision} of ${incoming.sessionId}.',
          );
        }
        return SessionExecutionApplyResult(
          disposition: SessionExecutionApplyDisposition.rejectedConflictingRevision,
          current: current,
          incoming: incoming,
          diagnostic:
              'Rejected conflicting execution payload at revision ${incoming.revision} for ${incoming.sessionId}.',
        );
      }
    }

    if (staleEpoch && incoming == current) {
      _entries[incoming.sessionId] = _ExecutionEntry(snapshot: current, epoch: _epoch);
      return SessionExecutionApplyResult(
        disposition: SessionExecutionApplyDisposition.idempotent,
        current: current,
        incoming: incoming,
        diagnostic: 'Execution revision ${incoming.revision} for ${incoming.sessionId} settled its old epoch.',
      );
    }
    _entries[incoming.sessionId] = _ExecutionEntry(snapshot: incoming, epoch: _epoch);
    return SessionExecutionApplyResult(
      disposition: SessionExecutionApplyDisposition.applied,
      current: incoming,
      incoming: incoming,
      diagnostic: 'Applied execution revision ${incoming.revision} for ${incoming.sessionId}.',
    );
  }

  SessionExecutionApplyResult applyPayload(
    Map<String, dynamic> payload, {
    String? expectedSessionId,
  }) {
    return apply(
      SessionExecutionSnapshot.fromJson(
        payload,
        expectedSessionId: expectedSessionId,
      ),
    );
  }
}
