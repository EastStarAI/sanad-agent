/// In-memory admission coordinate for conversation-title work.
///
/// One gate per [TitleService] instance (a DI singleton in the daemon) is
/// shared by the live admission-time refresher and startup recovery, so the
/// two never race the same session for a title and spend one bounded retry
/// budget. It is never durable state: a restart starts with a fresh gate.
class TitleAttemptGate {
  /// Total attempts a session may spend while it stays `pending` in one
  /// retained budget entry.
  static const int maxAttempts = 3;

  /// Upper bound on retained per-session budget entries. An entry exists only
  /// for a session that was actually charged; when the bound is reached the
  /// oldest tracked entry is evicted to make room for the new one. Eviction
  /// drops that session's entry, resetting its counted attempts (and any
  /// recorded timeout provider), so a later attempt for that session starts
  /// from zero: the three-attempt ceiling is per retained entry, not an
  /// absolute process-wide cap.
  static const int maxTrackedSessions = 512;

  final Set<String> _inFlight = {};
  final Map<String, _TitleAttemptBudget> _budgets = {};

  /// Number of sessions currently holding a charged attempt budget.
  int get trackedBudgetSessions => _budgets.length;

  /// Whether a title request for [sessionId] is already in flight.
  bool isInFlight(String sessionId) => _inFlight.contains(sessionId);

  /// Whether [sessionId] already spent its attempt ceiling.
  bool isExhausted(String sessionId) =>
      (_budgets[sessionId]?.attempts ?? 0) >= maxAttempts;

  /// Whether [sessionId] already recorded a provider that consumed its full
  /// timeout budget.
  bool hasTimedOutProvider(String sessionId) =>
      _budgets[sessionId]?.timedOutProviderInstanceId != null;

  /// Whether [sessionId]'s full timeout budget was already consumed on
  /// [resolvedProvider], the provider its route resolves to right now.
  bool suppressedForProvider(String sessionId, String? resolvedProvider) {
    if (resolvedProvider == null) return false;
    return _budgets[sessionId]?.timedOutProviderInstanceId == resolvedProvider;
  }

  /// Takes the per-session in-flight guard, or returns false when one is held.
  bool enter(String sessionId) => _inFlight.add(sessionId);

  /// Releases the per-session in-flight guard.
  void leave(String sessionId) => _inFlight.remove(sessionId);

  /// Charges one provider attempt to [sessionId].
  ///
  /// An entry is created only here, and only when the bound is already reached
  /// does the oldest tracked entry get evicted to make room; that eviction
  /// resets the evicted session's counted attempts.
  void charge(String sessionId) {
    final budget = _budgets.putIfAbsent(sessionId, () {
      if (_budgets.length >= maxTrackedSessions) {
        _budgets.remove(_budgets.keys.first);
      }
      return _TitleAttemptBudget();
    });
    budget.attempts++;
  }

  /// Records the provider that consumed [sessionId]'s full timeout budget on
  /// the already charged entry.
  void recordTimedOutProvider(String sessionId, String? providerInstanceId) {
    _budgets[sessionId]?.timedOutProviderInstanceId = providerInstanceId;
  }

  /// Forgets [sessionId]'s budget (session final, gone, or solved).
  void prune(String sessionId) => _budgets.remove(sessionId);
}

/// Per-session title attempt accounting. In memory only: it never becomes
/// durable state, and a process restart simply starts with a fresh budget for a
/// session that is still `pending`.
class _TitleAttemptBudget {
  int attempts = 0;

  /// The provider that already consumed this session's full timeout budget.
  String? timedOutProviderInstanceId;
}
