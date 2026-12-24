import 'package:flutter/widgets.dart';

/// Keeps the reader's viewport still across a timeline projection change.
///
/// It captures the topmost visible row and its painted top before the change,
/// then, after the next frame, corrects the scroll offset by however far that
/// row moved. Rows above the viewport can be answered, relocated or inserted
/// without the visible message jumping.
class TimelineViewportPreserver {
  TimelineViewportPreserver({
    required this.scrollController,
    required this.viewportBox,
    required this.rowKeys,
    required this.isMounted,
  });

  final ScrollController scrollController;

  /// The timeline viewport box, resolved lazily because it mounts on the first
  /// layout.
  final RenderBox? Function() viewportBox;

  /// The viewport key of every timeline row, by item id.
  final Map<String, GlobalKey> rowKeys;

  final bool Function() isMounted;

  /// The topmost visible row of [itemIds] and its painted top, or null when
  /// nothing is visible yet.
  ({String id, double top})? capture({
    required Iterable<String> itemIds,
    required double topInset,
    required double bottomInset,
  }) {
    final viewport = viewportBox();
    if (viewport == null || !viewport.attached || !viewport.hasSize) return null;
    final origin = viewport.localToGlobal(Offset.zero).dy;
    final top = origin + topInset;
    final bottom = origin + viewport.size.height - bottomInset;
    String? id;
    double? visiblePosition;
    double? actualTop;
    for (final itemId in itemIds) {
      final box = rowKeys[itemId]?.currentContext?.findRenderObject() as RenderBox?;
      if (box == null || !box.attached || !box.hasSize) continue;
      final itemTop = box.localToGlobal(Offset.zero).dy;
      final itemBottom = itemTop + box.size.height;
      if (itemBottom <= top || itemTop >= bottom) continue;
      final visibleTop = itemTop < top ? top : itemTop;
      if (visiblePosition == null || visibleTop < visiblePosition) {
        visiblePosition = visibleTop;
        actualTop = itemTop;
        id = itemId;
      }
    }
    return id == null ? null : (id: id, top: actualTop!);
  }

  /// Scrolls by the distance the captured row moved after the next frame, so
  /// it returns to where it was before the projection change.
  void restore(({String id, double top})? reference) {
    if (reference == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!isMounted() || !scrollController.hasClients) return;
      final box = rowKeys[reference.id]?.currentContext?.findRenderObject() as RenderBox?;
      if (box == null || !box.attached || !box.hasSize) return;
      final moved = box.localToGlobal(Offset.zero).dy - reference.top;
      if (moved.abs() < 0.5) return;
      final position = scrollController.position;
      scrollController.jumpTo(
        (position.pixels + moved).clamp(position.minScrollExtent, position.maxScrollExtent),
      );
    });
  }
}
