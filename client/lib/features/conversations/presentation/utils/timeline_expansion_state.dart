import 'package:sanad_client/features/conversations/data/repositories/view_image_media_repository.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/presentation/utils/conversation_timeline_projection.dart';

/// Expansion state for the timeline's tool groups, child tools, and standalone
/// event rows, including the standalone media rows that start expanded until
/// the user explicitly collapses them.
class TimelineExpansionState {
  final Set<String> _expandedIds = {};
  final Set<String> _explicitlyInteractedEventIds = {};
  final Set<String> _explicitlyInteractedToolGroupIds = {};

  bool isEventExpanded(CanonicalEvent event) =>
      _expandedIds.contains(event.id) ||
      (!_explicitlyInteractedEventIds.contains(event.id) && event.isMediaToolEvent);

  bool isToolGroupExpanded(ConversationTimelineItem item) {
    final id = _toolGroupExpansionId(item);
    if (_explicitlyInteractedToolGroupIds.contains(id)) {
      return _expandedIds.contains(id);
    }
    if (item.events.any((event) => event.toolName == 'view_image' || event.toolName == 'show_image')) return false;
    if (item.events.any((event) => event.isMediaToolEvent)) return true;
    final firstEventId = item.events.firstOrNull?.id;
    if (firstEventId != null) {
      return _expandedIds.contains(firstEventId);
    }
    return false;
  }

  void toggleEvent(String eventId, bool expanded) {
    _explicitlyInteractedEventIds.add(eventId);
    _setExpanded(eventId, expanded);
  }

  void toggleToolGroup(ConversationTimelineItem item, bool expanded) {
    final id = _toolGroupExpansionId(item);
    _explicitlyInteractedToolGroupIds.add(id);
    _setExpanded(id, expanded);
  }

  void _setExpanded(String id, bool expanded) {
    if (expanded) {
      _expandedIds.add(id);
    } else {
      _expandedIds.remove(id);
    }
  }

  String _toolGroupExpansionId(ConversationTimelineItem item) => 'tool-group:${item.id}';
}
