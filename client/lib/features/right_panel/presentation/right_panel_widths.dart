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
}

/// Width budget of the Files tab's tree column beside its open file.
abstract final class RightPanelFileTreeWidths {
  /// The width the tree column starts at, and the one a restart returns to.
  static const double preferred = 180;

  /// The narrowest the tree column shrinks to; it has no maximum of its own.
  static const double minimum = 140;

  /// The narrowest the file side beside the tree shrinks to — an open file,
  /// or the select-a-file hint while none is open — so dragging the tree to
  /// its maximum never squeezes it to zero width.
  static const double fileMinimum = 200;

  /// Below this panel width (and inside the sheet) two columns do not fit, so
  /// the tree and the file share the panel as two views instead.
  static const double twoPaneMinimum = 360;
}
