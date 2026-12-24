import 'package:flutter/foundation.dart';

/// A tab family of the right panel.
///
/// `files` is the one file tab kind: a tab shows one open file beside its
/// workspace tree, or the tree alone when no file is open.
enum RightPanelTabKind { conversationDetails, files }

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

  /// The Files tab showing [path]; the same tab kind as [RightPanelTab.files].
  const RightPanelTab.file(String path) : kind = RightPanelTabKind.files, id = path;

  static const String conversationDetailsId = 'conversationDetails';
  static const String filesId = 'files';

  /// The file open in this Files tab, or null for the tree-only tab.
  String? get filePath => kind == RightPanelTabKind.files && id != filesId ? id : null;

  @override
  bool operator ==(Object other) => other is RightPanelTab && other.kind == kind && other.id == id;

  @override
  int get hashCode => Object.hash(kind, id);

  @override
  String toString() => 'RightPanelTab(${kind.name}, $id)';
}
