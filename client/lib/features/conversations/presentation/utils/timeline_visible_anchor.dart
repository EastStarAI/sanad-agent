import 'package:flutter/widgets.dart';

import 'package:sanad_client/features/conversations/presentation/utils/conversation_timeline_projection.dart';

/// Resolves the topmost restorable event visible inside the timeline viewport.
String? topVisibleTimelineAnchorEventId({
  required RenderBox viewport,
  required double topInset,
  required double bottomInset,
  required List<ConversationTimelineItem> items,
  required Map<String, GlobalKey> eventViewportKeys,
  required String? Function(ConversationTimelineItem item) resolveAnchorEventId,
}) {
  final viewportOrigin = viewport.localToGlobal(Offset.zero).dy;
  final viewportTop = viewportOrigin + topInset;
  final viewportBottom = viewportOrigin + viewport.size.height - bottomInset;
  String? topEventId;
  double? topEventPosition;

  for (final item in items) {
    final eventBox = eventViewportKeys[item.id]?.currentContext?.findRenderObject() as RenderBox?;
    if (eventBox == null || !eventBox.attached) continue;
    final eventTop = eventBox.localToGlobal(Offset.zero).dy;
    final eventBottom = eventTop + eventBox.size.height;
    if (eventBottom <= viewportTop || eventTop >= viewportBottom) continue;
    final anchorEventId = resolveAnchorEventId(item);
    if (anchorEventId == null) continue;
    final visibleTop = eventTop < viewportTop ? viewportTop : eventTop;
    if (topEventPosition == null || visibleTop < topEventPosition) {
      topEventPosition = visibleTop;
      topEventId = anchorEventId;
    }
  }

  return topEventId;
}
