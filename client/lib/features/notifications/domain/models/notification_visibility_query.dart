import 'package:equatable/equatable.dart';
import 'package:sanad_client/features/notifications/domain/models/notification_kind.dart';

/// A silent Agent question asking whether this Client can see one item now.
///
/// The Client never displays this event: it answers with the same
/// "is it visible right now" decision the seen owner already owns.
class NotificationVisibilityQuery extends Equatable {
  const NotificationVisibilityQuery({
    required this.queryId,
    required this.sessionId,
    required this.kind,
    this.requestId,
    this.eventId,
  });

  static const eventName = 'notification.visibility_check';

  static NotificationVisibilityQuery? fromEvent(
    String eventName,
    Map<dynamic, dynamic> payload,
  ) {
    if (eventName.trim() != NotificationVisibilityQuery.eventName) return null;
    final queryId = payload['query_id']?.toString().trim() ?? '';
    final sessionId = payload['session_id']?.toString().trim() ?? '';
    final kind = NotificationKind.fromWire(payload['kind']?.toString());
    if (queryId.isEmpty || sessionId.isEmpty || kind == null) return null;
    final requestId = payload['request_id']?.toString().trim();
    final eventId = payload['event_id']?.toString().trim();
    return NotificationVisibilityQuery(
      queryId: queryId,
      sessionId: sessionId,
      kind: kind,
      requestId: requestId == null || requestId.isEmpty ? null : requestId,
      eventId: eventId == null || eventId.isEmpty ? null : eventId,
    );
  }

  final String queryId;
  final String sessionId;
  final NotificationKind kind;
  final String? requestId;
  final String? eventId;

  @override
  List<Object?> get props => [queryId, sessionId, kind, requestId, eventId];
}
