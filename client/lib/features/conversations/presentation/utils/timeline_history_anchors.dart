import 'package:sanad_client/features/conversations/presentation/utils/conversation_timeline_projection.dart';

/// Resolves restorable history anchors for a presented timeline session.
class TimelineHistoryAnchors {
  static bool isRestorable(String? sessionId, String eventId) {
    return sessionId != null && eventId.startsWith('history:$sessionId:');
  }

  static String? restorableFor(String? sessionId, ConversationTimelineItem item) {
    for (final event in item.events) {
      final eventId = event.eventId;
      if (eventId != null && isRestorable(sessionId, eventId)) {
        return eventId;
      }
    }
    return null;
  }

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
      if (distance > 0 && after < items.length && restorableFor(sessionId, items[after]) != null) {
        return after;
      }
    }
    return null;
  }

  static String? nearestRestorable(
    String? sessionId,
    List<ConversationTimelineItem> items,
    int origin,
  ) {
    final index = nearestRestorableIndex(sessionId, items, origin);
    return index == null ? null : restorableFor(sessionId, items[index]);
  }
}
