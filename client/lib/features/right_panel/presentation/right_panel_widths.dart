/// Width budget of the docked right panel.
abstract final class RightPanelWidths {
  /// The width the dock starts at, and the one a restart returns to.
  static const double preferred = 380;

  /// The narrowest the panel shrinks before the sheet presents instead.
  static const double minimum = 320;

  /// The space the conversation always keeps beside the docked panel.
  static const double minimumConversation = 360;

  /// The widest the dock may be for [availableWidth] - the workspace width
  /// left after the pinned sidebar and its divider - or null when the
  /// conversation would fall under [minimumConversation] and the sheet must
  /// present instead. The panel has no maximum of its own: it grows as far as
  /// the conversation budget allows.
  static double? maxDockWidth(double availableWidth) {
    if (availableWidth < minimumConversation + minimum) return null;
    return availableWidth - minimumConversation;
  }

  /// Docked panel width for [availableWidth] and the owner's [requested]
  /// width: the request kept above [minimum] and inside the conversation
  /// budget.
  static double? dockWidth(double availableWidth, {double requested = preferred}) {
    final max = maxDockWidth(availableWidth);
    return max == null ? null : requested.clamp(minimum, max).toDouble();
  }
}
