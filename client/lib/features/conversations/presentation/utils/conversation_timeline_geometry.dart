import 'package:flutter/widgets.dart' show EdgeInsets;

import '../widgets/sidebar/sidebar_composition.dart';

/// Shared conversation timeline column geometry used by the live view and the
/// standalone Markdown profile benchmark.
abstract final class ConversationTimelineGeometry {
  static const double maxContentWidth = SidebarBreakpoints.maxConversationWidth;
  static const double outerHorizontalPadding = 8.0;
  static const double sliverHorizontalPadding = 8.0;
  static const double anchorSliverTopGap = 8.0;
  static const double topContentOffset = 48.0;
  static const double defaultComposerHeight = 140.0;
  static const double composerBottomGap = 12.0;

  static const EdgeInsets outerPadding = EdgeInsets.symmetric(
    horizontal: outerHorizontalPadding,
  );

  static double topContentInset(double mediaTopPadding) =>
      mediaTopPadding + topContentOffset;

  static double bottomContentInset(double composerHeight) =>
      composerHeight + composerBottomGap;

  static EdgeInsets sliverPadding({
    required double top,
    required double bottom,
  }) {
    return EdgeInsets.fromLTRB(
      sliverHorizontalPadding,
      top,
      sliverHorizontalPadding,
      bottom,
    );
  }
}
