import '../models/canonical_event.dart';
import 'pending_suspended_request_registry.dart';

/// Decides which waiting cards end, over one session's registry and timeline.
///
/// The Agent stays the authority: an explicit resolution or a settled task
/// ends a card. This owner only recognizes the durable background task state
/// the timeline already carries, so an implicit clear never evicts a card the
/// Agent still waits on.
class PendingCardLifecycle {
  PendingCardLifecycle(this._registry);

  final PendingSuspendedRequestRegistry _registry;

  /// Request ids of [sessionId] whose call a live background task owns.
  ///
  /// The moved row carries the durable task state, so a card stays while that
  /// task runs or waits for the user, and stops being protected once the
  /// durable second entry settles it.
  Set<String> protectedIds(String sessionId, Iterable<CanonicalEvent> events) {
    final liveCallIds = <String>{
      for (final event in events)
        if (event.background?.isRunning == true &&
            (event.sessionId == null || event.sessionId == sessionId))
          if (event.toolCallId case final id? when id.isNotEmpty) id,
    };
    if (liveCallIds.isEmpty) return const {};
    return {
      for (final request in _registry.sortedFor(sessionId))
        if (liveCallIds.contains(request.toolCallId)) request.requestId,
    };
  }

  /// Clears [requestId] or every card of [sessionId].
  ///
  /// A clear-all never ends a card a live background task still owns: the
  /// Agent keeps waiting on it (its answer, its own cancel, or its deadline
  /// ends it), so a turn-terminal event or Stop cannot evict it. Returns true
  /// when anything changed.
  bool clearForSession(
    String sessionId, {
    String? requestId,
    required Iterable<CanonicalEvent> events,
  }) {
    if (requestId != null) {
      return _registry.remove(sessionId, requestId: requestId);
    }
    final liveOwned = protectedIds(sessionId, events);
    return liveOwned.isEmpty
        ? _registry.remove(sessionId)
        : _registry.retainLive(sessionId, liveOwned);
  }
}
