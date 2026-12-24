import 'package:flutter/widgets.dart';

import 'package:sanad_client/features/conversations/presentation/utils/conversation_timeline_geometry.dart';
import 'package:sanad_client/features/conversations/presentation/utils/conversation_timeline_projection.dart';

/// Prefix of the identity key every timeline row carries.
const String timelineRowKeyPrefix = 'timeline-row:';

/// The two lazy sliver lists of one conversation timeline, split at
/// [anchorIndex]: older rows grow upward from the anchor and newer rows grow
/// downward from it.
///
/// Every row carries an identity key derived from its item id, and each sliver
/// remaps a moved row by that key. Inserting, relocating or answering a row
/// therefore keeps the elements - and so the state, selection and semantics -
/// of the rows that stay, instead of rebuilding the index positions.
List<Widget> buildConversationTimelineSlivers({
  required List<ConversationTimelineItem> items,
  required int anchorIndex,
  required double topPadding,
  required double bottomPadding,
  required GlobalKey anchorKey,
  required Widget Function(ConversationTimelineItem item) contentBuilder,
}) {
  Widget row(ConversationTimelineItem item) => Center(
    key: ValueKey('$timelineRowKeyPrefix${item.id}'),
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: ConversationTimelineGeometry.maxContentWidth),
      child: contentBuilder(item),
    ),
  );

  int itemIndexByKey(Key key) {
    if (key is! ValueKey<String>) return -1;
    final value = key.value;
    if (!value.startsWith(timelineRowKeyPrefix)) return -1;
    final id = value.substring(timelineRowKeyPrefix.length);
    return items.indexWhere((item) => item.id == id);
  }

  final anchor = anchorIndex.clamp(0, items.length).toInt();

  return [
    SliverPadding(
      padding: ConversationTimelineGeometry.sliverPadding(
        top: topPadding,
        bottom: 0,
      ),
      sliver: SliverList.builder(
        itemCount: anchor,
        findChildIndexCallback: (key) {
          final itemIndex = itemIndexByKey(key);
          if (itemIndex < 0 || itemIndex >= anchor) return null;
          return anchor - itemIndex - 1;
        },
        itemBuilder: (context, index) => row(items[anchor - index - 1]),
      ),
    ),
    SliverPadding(
      key: anchorKey,
      padding: ConversationTimelineGeometry.sliverPadding(
        top: ConversationTimelineGeometry.anchorSliverTopGap,
        bottom: bottomPadding,
      ),
      sliver: SliverList.builder(
        itemCount: items.length - anchor,
        findChildIndexCallback: (key) {
          final itemIndex = itemIndexByKey(key);
          if (itemIndex < anchor) return null;
          return itemIndex - anchor;
        },
        itemBuilder: (context, index) => row(items[anchor + index]),
      ),
    ),
  ];
}
