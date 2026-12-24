/// A permission or clarification request that already ended in this daemon.
class ResolvedPermissionRecord {
  final String sessionId;
  final Map<String, dynamic> decision;
  final DateTime resolvedAt;

  /// Whether this request ended by cancellation. The cancellation already
  /// published the one resolution, so a late answer must not publish another
  /// `already_resolved` event but still receives the same failure.
  final bool cancelled;

  ResolvedPermissionRecord({
    required this.sessionId,
    required this.decision,
    this.cancelled = false,
    DateTime? resolvedAt,
  }) : resolvedAt = resolvedAt ?? DateTime.now();
}

/// Bounded in-memory record of recently resolved permission requests.
///
/// Retains enough request ids that a duplicate or late Client response is
/// answered as already resolved instead of being mistaken for a new wait.
class ResolvedPermissionStore {
  static const int _retention = 256;
  final Map<String, ResolvedPermissionRecord> _records = {};

  ResolvedPermissionRecord? find(String requestId) => _records[requestId];

  void remember(
    String requestId,
    Map<String, dynamic> decision, {
    required String sessionId,
    bool cancelled = false,
  }) {
    _records[requestId] = ResolvedPermissionRecord(
      sessionId: sessionId,
      decision: Map.unmodifiable(decision),
      cancelled: cancelled,
    );
    while (_records.length > _retention) {
      _records.remove(_records.keys.first);
    }
  }
}
