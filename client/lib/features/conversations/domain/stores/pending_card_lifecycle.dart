import '../models/canonical_event.dart';
import '../models/device_suspended_request.dart';
import 'conversation_state.dart';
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

  /// Reads one session payload's waiting-card snapshot into the registry.
  ///
  /// [retainedEvents] is the timeline already shown and [authorityEvents] the
  /// newest read, when the caller has one: a call the fresh read describes is
  /// judged by that row alone, so a settled task stops protecting its card,
  /// while a call it omits keeps the retained timeline's verdict. Returns true
  /// when the registry changed.
  bool reconcilePayload(
    Map<String, dynamic> payload, {
    required String sessionId,
    int? sinceSeq,
    Iterable<CanonicalEvent> retainedEvents = const [],
    Iterable<CanonicalEvent>? authorityEvents,
  }) {
    final rawAttention = payload['attention_state'];
    final attention = rawAttention is Map
        ? Map<String, dynamic>.from(rawAttention)
        : const <String, dynamic>{};
    final rawPendingIds = payload.containsKey('pending_permission_request_ids')
        ? payload['pending_permission_request_ids']
        : attention['pending_permission_request_ids'];
    final hasCompletePendingIds =
        rawPendingIds is List && rawPendingIds.every((id) => id is String && id.isNotEmpty);
    final hasSingletonField =
        payload.containsKey('pending_permission_request') ||
        attention.containsKey('pending_permission_request');
    final rawPermission = hasSingletonField
        ? (payload['pending_permission_request'] ?? attention['pending_permission_request'])
        : null;
    final singleton = rawPermission is Map
        ? DeviceSuspendedRequest.fromJson({
            ...Map<String, dynamic>.from(rawPermission),
            'session_id': sessionId,
          })
        : null;
    final rawRequests = payload.containsKey('pending_permission_requests')
        ? payload['pending_permission_requests']
        : attention['pending_permission_requests'];
    // A malformed list is ignored whole: a partial trusted set could clear a
    // card the Agent still waits on.
    final pendingRequests = rawRequests is List && rawRequests.every((raw) => raw is Map)
        ? [
            for (final raw in rawRequests.cast<Map>())
              DeviceSuspendedRequest.fromJson({
                ...Map<String, dynamic>.from(raw),
                'session_id': sessionId,
              }),
          ]
        : null;
    return _registry.reconcileSnapshot(
      sessionId,
      completeIds: hasCompletePendingIds ? rawPendingIds.cast<String>().toSet() : null,
      singleton: singleton,
      hasSingletonField: hasSingletonField,
      pendingRequests: pendingRequests,
      sinceSeq: sinceSeq,
      protectedIds: protectedIds(
        sessionId,
        retainedEvents,
        authorityEvents: authorityEvents,
      ),
    );
  }

  /// Request ids of [sessionId] whose call a live background task owns.
  ///
  /// The moved row carries the durable task state, so a card stays while that
  /// task runs or waits for the user, and stops being protected once the
  /// durable second entry settles it. A fresh [authorityEvents] read supersedes
  /// the retained row of every call it describes.
  Set<String> protectedIds(
    String sessionId,
    Iterable<CanonicalEvent> events, {
    Iterable<CanonicalEvent>? authorityEvents,
  }) {
    final liveCallIds = _liveCallIds(sessionId, events);
    if (authorityEvents != null) {
      final described = _describedCallIds(sessionId, authorityEvents);
      liveCallIds
        ..removeWhere(described.contains)
        ..addAll(_liveCallIds(sessionId, authorityEvents));
    }
    if (liveCallIds.isEmpty) return const {};
    return {
      for (final request in _registry.sortedFor(sessionId))
        if (liveCallIds.contains(request.toolCallId)) request.requestId,
    };
  }

  /// Ends every card of [sessionId] whose call belongs to the settled task
  /// [taskId]. The result entry names the task while the moved row names the
  /// call, so this is how a live settlement reaches the card in one pass.
  bool clearSettledTask(
    String sessionId,
    String taskId,
    Iterable<CanonicalEvent> events,
  ) {
    final callIds = {
      for (final event in events)
        if (event.background?.taskId == taskId)
          if (event.toolCallId case final id? when id.isNotEmpty) id,
    };
    if (callIds.isEmpty) return false;
    var changed = false;
    for (final request in _registry.sortedFor(sessionId)) {
      if (!callIds.contains(request.toolCallId)) continue;
      if (_registry.remove(sessionId, requestId: request.requestId)) changed = true;
    }
    return changed;
  }

  /// The tool call id of [requestId] in [sessionId], if still open.
  String? toolCallIdFor(String sessionId, String requestId) {
    for (final request in _registry.sortedFor(sessionId)) {
      if (request.requestId == requestId) return request.toolCallId;
    }
    return null;
  }

  /// Clears [requestId] or every card of [sessionId].
  ///
  /// A clear-all never ends a card a live background task still owns: the
  /// Agent keeps waiting on it (its answer, its own cancel, or its deadline
  /// ends it), so a turn-terminal event or Stop cannot evict it. When
  /// [resumeAwaitingTask] is true and [requestId] resolves an open card, its
  /// `awaiting_user` background row on [conversation] moves back to `running`.
  ({bool cleared, bool messagesChanged}) clearForSession(
    String sessionId, {
    String? requestId,
    required Iterable<CanonicalEvent> events,
    ConversationState? conversation,
    bool resumeAwaitingTask = false,
  }) {
    if (requestId != null) {
      final resolvedCallId = resumeAwaitingTask ? toolCallIdFor(sessionId, requestId) : null;
      final cleared = _registry.remove(sessionId, requestId: requestId);
      final messagesChanged =
          cleared &&
          resolvedCallId != null &&
          (conversation?.resumeAwaitingBackgroundRow(
                sessionId: sessionId,
                toolCallId: resolvedCallId,
              ) ??
              false);
      return (cleared: cleared, messagesChanged: messagesChanged);
    }
    final liveOwned = protectedIds(sessionId, events);
    final cleared = liveOwned.isEmpty
        ? _registry.remove(sessionId)
        : _registry.retainLive(sessionId, liveOwned);
    return (cleared: cleared, messagesChanged: false);
  }

  Set<String> _liveCallIds(String sessionId, Iterable<CanonicalEvent> events) => {
    for (final event in events)
      if (event.background?.isRunning == true &&
          (event.sessionId == null || event.sessionId == sessionId))
        if (event.toolCallId case final id? when id.isNotEmpty) id,
  };

  /// Call ids the read says anything about, running or settled.
  Set<String> _describedCallIds(String sessionId, Iterable<CanonicalEvent> events) => {
    for (final event in events)
      if (event.background != null &&
          (event.sessionId == null || event.sessionId == sessionId))
        if (event.toolCallId case final id? when id.isNotEmpty) id,
  };
}
