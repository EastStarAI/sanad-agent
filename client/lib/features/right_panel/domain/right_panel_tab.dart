import 'package:flutter/foundation.dart';

/// A tab family of the right panel.
///
/// The panel's builder registry is keyed by it, so a new kind is one
/// registration. `files` and `file` are part of the locked tab model even
/// though only `conversationDetails` has a registered builder today.
enum RightPanelTabKind { conversationDetails, files, file, backgroundTasks }

/// One open tab of the right panel.
///
/// [id] is a stable instance id inside [kind]: the kind's own name for a
/// singleton tab, and the workspace-relative path for a file tab, so opening
/// the same file twice activates the existing tab instead of duplicating it.
@immutable
class RightPanelTab {
  final RightPanelTabKind kind;
  final String id;

  const RightPanelTab({required this.kind, required this.id});

  const RightPanelTab.conversationDetails() : kind = RightPanelTabKind.conversationDetails, id = conversationDetailsId;

  const RightPanelTab.files() : kind = RightPanelTabKind.files, id = filesId;

  /// The one Background tasks tab; the conversation scopes its content.
  const RightPanelTab.backgroundTasks() : kind = RightPanelTabKind.backgroundTasks, id = backgroundTasksId;

  /// One tab per workspace-relative [path].
  RightPanelTab.file(String path) : kind = RightPanelTabKind.file, id = path;

  static const String conversationDetailsId = 'conversationDetails';
  static const String filesId = 'files';
  static const String backgroundTasksId = 'backgroundTasks';

  @override
  bool operator ==(Object other) => other is RightPanelTab && other.kind == kind && other.id == id;

  @override
  int get hashCode => Object.hash(kind, id);

  @override
  String toString() => 'RightPanelTab(${kind.name}, $id)';
}
