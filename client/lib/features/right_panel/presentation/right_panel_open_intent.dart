import 'package:flutter/widgets.dart';

/// Carries the right panel's open-file intent down to the conversation rows.
///
/// A tool row sits deep inside the timeline, so the intent travels through the
/// tree instead of through every intermediate widget's constructor. It only
/// forwards a path to the panel controller: nothing here reads a file, and the
/// path stays untrusted text that the viewer's request hands to the Agent.
class RightPanelOpenIntent extends InheritedWidget {
  /// Opens (or activates) one file tab; null when no panel is reachable.
  final ValueChanged<String>? openFile;

  const RightPanelOpenIntent({super.key, required this.openFile, required super.child});

  static ValueChanged<String>? maybeOpenFile(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<RightPanelOpenIntent>()?.openFile;

  @override
  bool updateShouldNotify(RightPanelOpenIntent oldWidget) => openFile != oldWidget.openFile;
}
