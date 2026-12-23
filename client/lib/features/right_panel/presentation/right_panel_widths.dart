/// Width budget of the docked right panel.
abstract final class RightPanelWidths {
  /// The widest the panel grows, matching the approved look.
  static const double preferred = 380;

  /// The narrowest the panel shrinks before the sheet presents instead.
  static const double minimum = 320;

  /// The space the conversation always keeps beside the docked panel.
  static const double minimumConversation = 360;

  /// The widest the dock may be for [availableWidth] - the workspace width
  /// left after the pinned sidebar and its divider - or null when the
  /// conversation would fall under [minimumConversation] and the sheet must
  /// present instead.
  static double? maxDockWidth(double availableWidth) {
    if (availableWidth < minimumConversation + minimum) return null;
    return (availableWidth - minimumConversation).clamp(minimum, preferred).toDouble();
  }

  /// Docked panel width for [availableWidth] and the owner's [requested]
  /// width: the request kept inside 320-380 and inside the conversation
  /// budget.
  static double? dockWidth(double availableWidth, {double requested = preferred}) {
    final max = maxDockWidth(availableWidth);
    return max == null ? null : requested.clamp(minimum, max).toDouble();
  }
}
