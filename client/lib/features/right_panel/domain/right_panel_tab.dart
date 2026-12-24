import 'package:flutter/foundation.dart';

/// A tab family of the right panel.
///
/// The panel's builder registry is keyed by it, so a new kind is one
/// registration. `files` is the one file tab kind: a tab shows one open file
/// beside its workspace tree, or the tree alone when no file is open.
/// `backgroundTasks` is the conversation-scoped list of background tasks.
enum RightPanelTabKind { conversationDetails, files, backgroundTasks }

/// One open tab of the right panel.
///
/// [id] is a stable instance id inside [kind]: the kind's own name for a
/// singleton tab, and the workspace-relative path for the Files tab's open
/// file, so opening the same file twice fronts its tab instead of duplicating
/// it. A Files tab without a file keeps [filesId].
@immutable
class RightPanelTab {
  final RightPanelTabKind kind;
  final String id;

  const RightPanelTab({required this.kind, required this.id});

  const RightPanelTab.conversationDetails()
      : kind = RightPanelTabKind.conversationDetails,
        id = conversationDetailsId;

  /// The Files tab with no open file: only the tree and its hint.
  const RightPanelTab.files() : kind = RightPanelTabKind.files, id = filesId;

  /// The one Background tasks tab; the conversation scopes its content.
  const RightPanelTab.backgroundTasks() : kind = RightPanelTabKind.backgroundTasks, id = backgroundTasksId;

  /// The Files tab showing [path]; the same tab kind as [RightPanelTab.files].
  const RightPanelTab.file(String path) : kind = RightPanelTabKind.files, id = path;

  static const String conversationDetailsId = 'conversationDetails';
  static const String filesId = 'files';
  static const String backgroundTasksId = 'backgroundTasks';

  /// The file open in this Files tab, or null for the tree-only tab.
  String? get filePath => kind == RightPanelTabKind.files && id != filesId ? id : null;

  @override
  bool operator ==(Object other) => other is RightPanelTab && other.kind == kind && other.id == id;

  @override
  int get hashCode => Object.hash(kind, id);

  @override
  String toString() => 'RightPanelTab(${kind.name}, $id)';
}
