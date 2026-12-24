import 'package:flutter/widgets.dart';

/// Carries the right panel's open intents down to the conversation rows.
///
/// A tool row sits deep inside the timeline, so the intents travel through the
/// tree instead of through every intermediate widget's constructor. They only
/// forward an intent to the panel controller: nothing here reads a file or an
/// event, and a path stays untrusted text that the viewer's request hands to
/// the Agent.
class RightPanelOpenIntent extends InheritedWidget {
  /// Opens (or activates) one file tab; null when no panel is reachable.
  final ValueChanged<String>? openFile;

  /// Opens (or activates) the Background tasks tab; null when no panel is
  /// reachable or the presented Agent has no background tool capability.
  final VoidCallback? openBackgroundTasks;

  const RightPanelOpenIntent({
    super.key,
    required this.openFile,
    this.openBackgroundTasks,
    required super.child,
  });

  static ValueChanged<String>? maybeOpenFile(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<RightPanelOpenIntent>()?.openFile;

  static VoidCallback? maybeOpenBackgroundTasks(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<RightPanelOpenIntent>()?.openBackgroundTasks;

  @override
  bool updateShouldNotify(RightPanelOpenIntent oldWidget) =>
      openFile != oldWidget.openFile || openBackgroundTasks != oldWidget.openBackgroundTasks;
}
