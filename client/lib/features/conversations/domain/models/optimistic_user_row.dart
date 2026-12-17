import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';

/// Owns the identity and strict field-only matching rules for the local
/// (unconfirmed) user row painted at send time.
///
/// The only identity carried is the raw `request_id`. No message id, turn id,
/// or derived key is ever fabricated; a row that is not confirmed by the
/// daemon's own request id is withdrawn rather than guessed.
class OptimisticUserRow {
  const OptimisticUserRow._();

  static const String optimisticKey = 'optimistic';
  static const String requestIdKey = 'request_id';
  static const String localSendStateKey = 'local_send_state';
  static const String sendingState = 'sending';

  /// Stable slot key carried across the projected -> daemon upgrade so the row
  /// keeps its key and position without fabricating a message or turn id.
  static const String slotKey = 'local_send_slot';

  static bool isProjected(CanonicalEvent event) => event.metadata?[localSendStateKey] != null;

  static CanonicalEvent build({
    required String requestId,
    required String sessionId,
    required String text,
    required DateTime timestamp,
  }) => CanonicalEvent(
    id: 'user_$requestId',
    kind: EventKind.userMessage,
    status: EventStatus.done,
    text: text,
    timestamp: timestamp,
    sessionId: sessionId,
    metadata: {optimisticKey: true, requestIdKey: requestId, localSendStateKey: sendingState, slotKey: requestId},
  );

  /// A daemon-owned ordinary root user turn (not steer, not queued, not a
  /// non-root input kind).
  static bool isOrdinaryRoot(CanonicalEvent event) =>
      event.kind == EventKind.userMessage &&
      !event.isSteerInput &&
      event.metadata?['queued'] != true &&
      (event.inputKind == null || event.inputKind == 'root_turn');

  /// Index of the projected row addressed by [incoming] (same raw request id
  /// and, when both name one, the same session). Exact identity only: never
  /// text, timestamp, or turn/message ids.
  static int projectedIndexFor(List<CanonicalEvent> events, CanonicalEvent incoming) {
    final requestId = incoming.requestId;
    if (requestId == null) return -1;
    for (var i = 0; i < events.length; i++) {
      final existing = events[i];
      if (!isProjected(existing)) continue;
      if (existing.requestId != requestId) continue;
      if (existing.sessionId != null &&
          incoming.sessionId != null &&
          existing.sessionId != incoming.sessionId) {
        continue;
      }
      return i;
    }
    return -1;
  }
}
