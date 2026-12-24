import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';

/// Keeps the latest typed refusal (`final_answer.error_code`) of each session.
///
/// A turn refused before it starts persists no durable history, so the
/// refusal can only be delivered live. It is retained until the conversation
/// moves on with an accepted user message, so an authoritative history swap
/// cannot silently drop the user's only record of the send.
class RefusedTurnRetention {
  final Map<String, CanonicalEvent> _refusedTurnsBySession = {};

  /// Records [event] as its session's retained refusal, or clears it when an
  /// accepted user message moves the conversation on.
  void track(CanonicalEvent event) {
    final sessionId = event.sessionId;
    if (sessionId == null || sessionId.isEmpty) return;
    if (event.kind == EventKind.finalAnswer &&
        event.metadata?['error_code']?.toString().isNotEmpty == true) {
      _refusedTurnsBySession[sessionId] = event;
      return;
    }
    if (event.kind == EventKind.userMessage) {
      _refusedTurnsBySession.remove(sessionId);
    }
  }

  /// Re-append the retained refusal of [sessionId] when the hydrated history
  /// does not already represent the same request.
  List<CanonicalEvent> withRetainedRefusal(
    List<CanonicalEvent> events,
    String? sessionId,
  ) {
    if (sessionId == null) return events;
    final retained = _refusedTurnsBySession[sessionId];
    if (retained == null) return events;
    final requestId = retained.requestId;
    final represented = events.any(
      (event) =>
          event.id == retained.id ||
          (requestId != null && event.requestId == requestId),
    );
    if (represented) {
      _refusedTurnsBySession.remove(sessionId);
      return events;
    }
    return [...events, retained];
  }
}
