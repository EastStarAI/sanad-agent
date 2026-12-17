import 'package:sanad_client/features/conversations/presentation/utils/conversation_timeline_projection.dart';

/// Owns history-anchor eligibility and nearest-restorable-anchor lookup for
/// the conversation timeline view. Extracted so the view does not carry anchor
/// scan rules alongside layout, and so the rules stay unit-testable.
class TimelineHistoryAnchor {
  const TimelineHistoryAnchor._();

  /// A saved anchor is restorable when it names a history row of this session.
  static bool isRestorable(String? sessionId, String eventId) {
    return sessionId != null && eventId.startsWith('history:$sessionId:');
  }

  /// First restorable history event id inside one projected timeline item.
  static String? restorableFor(
    String? sessionId,
    ConversationTimelineItem item,
  ) {
    for (final event in item.events) {
      final eventId = event.eventId;
      if (eventId != null && isRestorable(sessionId, eventId)) {
        return eventId;
      }
    }
    return null;
  }

  /// Nearest item index around [origin] that carries a restorable history id.
  static int? nearestRestorableIndex(
    String? sessionId,
    List<ConversationTimelineItem> items,
    int origin,
  ) {
    if (items.isEmpty) return null;
    final boundedOrigin = origin.clamp(0, items.length - 1).toInt();
    for (var distance = 0; distance < items.length; distance++) {
      final before = boundedOrigin - distance;
      if (before >= 0 && restorableFor(sessionId, items[before]) != null) {
        return before;
      }
      final after = boundedOrigin + distance;
      if (distance > 0 &&
          after < items.length &&
          restorableFor(sessionId, items[after]) != null) {
        return after;
      }
    }
    return null;
  }

  /// Nearest restorable history anchor id around [origin], or null.
  static String? nearestRestorable(
    String? sessionId,
    List<ConversationTimelineItem> items,
    int origin,
  ) {
    final index = nearestRestorableIndex(sessionId, items, origin);
    return index == null ? null : restorableFor(sessionId, items[index]);
  }
}
