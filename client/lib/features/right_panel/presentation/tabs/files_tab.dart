import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../../../core/presentation/widgets/app_progress_indicator.dart';
import '../../../../l10n/app_localizations.dart';
import '../../../../shared/widgets/app_search_field.dart';
import '../../../../shared/widgets/markdown_view_switch.dart';
import '../../../conversations/domain/models/session_workspace_scope.dart';
import '../../../conversations/domain/models/workspace_tree_entry.dart';
import '../../../conversations/domain/models/workspace_tree_snapshot.dart';
import '../../../devices/domain/models/device_config.dart';
import '../../domain/right_panel_tab.dart';
import '../../domain/workspace_file_source.dart';
import '../right_panel_controller.dart';
import '../right_panel_widths.dart';
import '../widgets/file_content_view.dart' show isMarkdownFilePath;
import '../widgets/file_tree_row.dart';
import '../widgets/right_panel_files_header.dart';
import '../widgets/right_panel_resize_handle.dart';
import '../widgets/right_panel_sheet.dart';
import 'file_viewer_tab.dart';

/// Holds loaded snapshots, expanded folders, errors, and scroll position for
/// the right-panel Files tab across sheet dismiss, resize, and rotation.
class FilesTreeController extends ChangeNotifier {
  FilesTreeController({required WorkspaceFileSource source}) : _source = source;

  final WorkspaceFileSource _source;
  final Map<String, WorkspaceTreeSnapshot> _snapshots = {};
  final Set<String> _expandedPaths = {};
  final Set<String> _loadingPaths = {};
  final Map<String, Object> _errors = {};

  DeviceConfig? _device;
  String? _workspaceId;
  int _generation = 0;
  bool _disposed = false;
  double scrollOffset = 0;

  bool get hasWorkspace => _device != null && _workspaceId != null;
  bool get hasExpandedFolders => _expandedPaths.isNotEmpty;
  bool isExpanded(String path) => _expandedPaths.contains(path);
  bool isLoading(String path) => _loadingPaths.contains(path);
  Object? errorFor(String path) => _errors[path];
  WorkspaceTreeSnapshot? snapshotFor(String path) => _snapshots[path];
  bool get anyTruncated =>
      _snapshots['']?.truncated == true || _expandedPaths.any((path) => _snapshots[path]?.truncated == true);

  /// Binds this controller to a device and registered workspace id.
  /// Returns true when identity changed (silent reset for build-safety).
  bool bind({required DeviceConfig? device, required String? workspaceId}) {
    final trimmed = workspaceId?.trim();
    final registered = trimmed == null || trimmed.isEmpty || isExecRootWorkspaceId(trimmed) ? null : trimmed;
    final nextDevice = registered == null ? null : device;
    if (_device?.id == nextDevice?.id && _workspaceId == registered) {
      _device = nextDevice;
      return false;
    }
    _device = nextDevice;
    _workspaceId = registered;
    _resetScope();
    return true;
  }

  void _resetScope() {
    _generation++;
    _snapshots.clear();
    _expandedPaths.clear();
    _loadingPaths.clear();
    _errors.clear();
    scrollOffset = 0;
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  /// Loads the workspace root once when bound and not already loaded/errored.
  void ensureRootLoaded({bool notifyStart = true}) {
    if (!hasWorkspace) return;
    if (_snapshots.containsKey('') || _loadingPaths.contains('') || _errors.containsKey('')) return;
    unawaited(_load('', notifyStart: notifyStart));
  }

  void toggleDirectory(String path) {
    if (_expandedPaths.remove(path)) {
      _notify();
      return;
    }
    _expandedPaths.add(path);
    _notify();
    if (!_snapshots.containsKey(path) && !_loadingPaths.contains(path)) {
      unawaited(_load(path));
    }
  }

  /// Collapses every open folder without disturbing the search text or cache.
  void collapseAll() {
    if (_expandedPaths.isEmpty) return;
    _expandedPaths.clear();
    _notify();
  }

  void retry(String path) {
    if (!hasWorkspace || _loadingPaths.contains(path)) return;
    unawaited(_load(path));
  }

  void refresh() {
    if (!hasWorkspace) return;
    _resetScope();
    _notify();
    unawaited(_load(''));
  }

  Future<void> _load(String path, {bool notifyStart = true}) async {
    final device = _device;
    final workspaceId = _workspaceId;
    if (device == null || workspaceId == null || _loadingPaths.contains(path)) return;
    final generation = _generation;
    _errors.remove(path);
    _loadingPaths.add(path);
    if (notifyStart) _notify();
    try {
      final result = await _source.browseWorkspaceTree(
        device,
        workspaceId: workspaceId,
        path: path.isEmpty ? null : path,
      );
      if (generation != _generation) return;
      _snapshots[path] = result;
    } catch (error) {
      if (generation != _generation) return;
      _errors[path] = error;
    } finally {
      if (generation == _generation) {
        _loadingPaths.remove(path);
        _notify();
      }
    }
  }
}

/// A visible row: an entry, or a null entry marking the status of the folder
/// at [path] while it loads, fails, or is empty.
typedef _TreeNode = ({WorkspaceTreeEntry? entry, String path, int depth});

/// The one Files tab: the open file beside the workspace tree on wide panels,
/// and the tree first with a file opening over it on narrow ones.
class FilesTab extends StatefulWidget {
  const FilesTab({
    super.key,
    required this.treeController,
    required this.fileStore,
    required this.panel,
    required this.device,
    required this.sessionId,
    required this.workspaceId,
    this.workspaceRootPath,
    required this.tab,
  });

  final FilesTreeController treeController;
  final FileViewerStore fileStore;
  final RightPanelController panel;
  final DeviceConfig? device;
  final String? sessionId;
  final String? workspaceId;

  /// The Agent-reported workspace root path for the direct disk read.
  final String? workspaceRootPath;
  final RightPanelTab tab;

  @override
  State<FilesTab> createState() => _FilesTabState();
}

class _FilesTabState extends State<FilesTab> {
  final TextEditingController _searchController = TextEditingController();
  String _query = '';
  ScrollController? _scrollController;
  bool _isSheet = false;
  bool _restoredScroll = false;

  @override
  void initState() {
    super.initState();
    _isSheet = RightPanelSheet.isInSheet(context);
    if (!_isSheet) {
      _scrollController = ScrollController(initialScrollOffset: widget.treeController.scrollOffset)
        ..addListener(_saveScroll);
    }
    widget.treeController.bind(device: widget.device, workspaceId: widget.workspaceId);
    widget.treeController.ensureRootLoaded(notifyStart: false);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_isSheet && !_restoredScroll) {
      _restoredScroll = true;
      RightPanelSheet.restoreScroll(
        context,
        widget.treeController.scrollOffset,
        PrimaryScrollController.maybeOf(context),
      );
    }
  }

  @override
  void didUpdateWidget(covariant FilesTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    final changed = widget.treeController.bind(device: widget.device, workspaceId: widget.workspaceId);
    if (changed) widget.treeController.ensureRootLoaded(notifyStart: false);
  }

  @override
  void dispose() {
    _searchController.dispose();
    _scrollController?.dispose();
    super.dispose();
  }

  void _saveScroll() {
    final c = _scrollController;
    if (c != null && c.hasClients) widget.treeController.scrollOffset = c.offset;
  }

  void _setQuery(String value) {
    if (value == _query) return;
    setState(() => _query = value);
  }

  void _clearQuery() {
    _searchController.clear();
    setState(() => _query = '');
  }

  void _refreshFileAndTree() {
    final path = widget.tab.filePath;
    if (path != null) widget.fileStore.refresh(path);
    widget.treeController.refresh();
  }

  /// The canonical root the Agent's tree reported, or the session's workspace
  /// path while the tree is still loading.
  String? _viewerWorkspaceRootPath() {
    final treeRoot = widget.treeController.snapshotFor('')?.rootPath.trim() ?? '';
    if (treeRoot.isNotEmpty) return treeRoot;
    final sessionRoot = widget.workspaceRootPath?.trim() ?? '';
    return sessionRoot.isEmpty ? null : sessionRoot;
  }

  List<_TreeNode> _visibleNodes(String parentKey, int depth) {
    final snapshot = widget.treeController.snapshotFor(parentKey);
    if (snapshot == null) return const [];
    final nodes = <_TreeNode>[];
    for (final entry in snapshot.entries) {
      nodes.add((entry: entry, path: entry.path, depth: depth));
      if (entry.isDirectory && widget.treeController.isExpanded(entry.path)) {
        final children = _visibleNodes(entry.path, depth + 1);
        if (children.isEmpty) {
          nodes.add((entry: null, path: entry.path, depth: depth + 1));
        } else {
          nodes.addAll(children);
        }
      }
    }
    return nodes;
  }

  /// Matches the loaded part of the workspace tree by name or path.
  List<_TreeNode> _filteredNodes(String needle) {
    final nodes = <_TreeNode>[];
    final seen = <String>{};
    void visit(String key) {
      final snapshot = widget.treeController.snapshotFor(key);
      if (snapshot == null) return;
      for (final entry in snapshot.entries) {
        if (!seen.add(entry.path)) continue;
        if (entry.name.toLowerCase().contains(needle) || entry.relativePath.toLowerCase().contains(needle)) {
          nodes.add((entry: entry, path: entry.path, depth: 0));
        }
        if (entry.isDirectory) visit(entry.path);
      }
    }

    visit('');
    return nodes;
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: Listenable.merge([widget.treeController, widget.panel, widget.fileStore]),
      builder: (context, _) => LayoutBuilder(
        builder: (context, constraints) {
          final narrow =
              RightPanelSheet.isInSheet(context) || constraints.maxWidth < RightPanelFileTreeWidths.twoPaneMinimum;
          return narrow ? _buildNarrow(context) : _buildWide(context, constraints.maxWidth);
        },
      ),
    );
  }

  /// The rendered/code switch for an open Markdown file, beside copy path.
  Widget? _markdownSwitch(String? path) {
    if (path == null || !isMarkdownFilePath(path)) return null;
    return MarkdownViewSwitch(
      showMarkdown: widget.fileStore.entryFor(path).showMarkdown,
      onChanged: (value) => widget.fileStore.setShowMarkdown(path, value),
    );
  }

  Widget _buildWide(BuildContext context, double maxWidth) {
    final path = widget.tab.filePath;
    // A tab with no file is a tree tab: it always shows the tree, whatever the
    // owner's toggle stored, so an empty Files tab is never a blank pane. The
    // toggle still applies the moment a file is open in it.
    final showTree = widget.panel.treeVisible || path == null;
    final tree = widget.treeController;
    // The file side keeps its minimum even with no file open, so the
    // select-a-file hint is never squeezed into a vertical strip.
    final maxTreeWidth = math.max(
      RightPanelFileTreeWidths.minimum,
      maxWidth - (showTree ? RightPanelResizeHandle.width + RightPanelFileTreeWidths.fileMinimum : 0),
    );
    final treeWidth = widget.panel.treeWidth.clamp(RightPanelFileTreeWidths.minimum, maxTreeWidth).toDouble();
    return Column(
      children: [
        FilesHeaderBar(
          path: path,
          showCopy: true,
          showCollapseAll: true,
          showTreeToggle: true,
          treeVisible: showTree,
          canCopy: path != null,
          canCollapseAll: tree.hasExpandedFolders,
          onCollapseAll: tree.collapseAll,
          onRefresh: _refreshFileAndTree,
          onToggleTree: path == null ? null : () => widget.panel.setTreeVisible(!showTree),
          viewModeSwitch: _markdownSwitch(path),
          minTarget: 32,
          height: 36,
          isSheet: false,
        ),
        Expanded(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                key: const Key('right_panel_file_pane'),
                child: path == null
                    ? _buildEmptyFilePane(context)
                    : FileViewerTab(
                        store: widget.fileStore,
                        device: widget.device,
                        sessionId: widget.sessionId,
                        workspaceId: widget.workspaceId,
                        workspaceRootPath: _viewerWorkspaceRootPath(),
                        path: path,
                      ),
              ),
              if (showTree)
                RightPanelResizeHandle(
                  semanticsKey: const Key('right_panel_tree_resize_handle'),
                  semanticsLabel: AppLocalizations.of(context)!.rightPanelFilesTreeResizeLabel,
                  showIdleDivider: true,
                  value: treeWidth,
                  minValue: RightPanelFileTreeWidths.minimum,
                  maxValue: maxTreeWidth,
                  onChanged: widget.panel.setTreeWidth,
                ),
              if (showTree)
                SizedBox(
                  key: const Key('right_panel_tree_pane'),
                  width: treeWidth,
                  child: _buildTreePane(context, path: path),
                ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildNarrow(BuildContext context) {
    final path = widget.tab.filePath;
    final tree = widget.treeController;
    final minTarget = _isSheet ? RightPanelSheet.minTargetSize : 36.0;
    final headerHeight = _isSheet ? RightPanelSheet.minTargetSize : 36.0;
    if (path != null && widget.panel.compactFileOpen) {
      return Column(
        children: [
          FilesHeaderBar(
            path: path,
            onBack: () => widget.panel.setCompactFileOpen(false),
            showCopy: true,
            showCollapseAll: false,
            showTreeToggle: false,
            canCopy: true,
            onCollapseAll: tree.collapseAll,
            onRefresh: _refreshFileAndTree,
            viewModeSwitch: _markdownSwitch(path),
            minTarget: minTarget,
            height: headerHeight,
            isSheet: _isSheet,
          ),
          Expanded(
            child: FileViewerTab(
              store: widget.fileStore,
              device: widget.device,
              sessionId: widget.sessionId,
              workspaceId: widget.workspaceId,
              workspaceRootPath: _viewerWorkspaceRootPath(),
              path: path,
            ),
          ),
        ],
      );
    }
    return Column(
      children: [
        FilesHeaderBar(
          showCopy: false,
          showCollapseAll: true,
          showTreeToggle: false,
          canCollapseAll: tree.hasExpandedFolders,
          onCollapseAll: tree.collapseAll,
          onRefresh: _refreshFileAndTree,
          minTarget: minTarget,
          height: headerHeight,
          isSheet: _isSheet,
        ),
        Expanded(
          child: _buildTreePane(context, path: path),
        ),
      ],
    );
  }

  Widget _buildEmptyFilePane(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Center(
      key: const Key('right_panel_files_empty_pane'),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Text(
          l10n.rightPanelFilesSelectFileHint,
          key: const Key('right_panel_files_hint'),
          textAlign: TextAlign.center,
          style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
        ),
      ),
    );
  }

  Widget _buildTreePane(BuildContext context, {required String? path}) {
    final l10n = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final controller = widget.treeController;
    final minRowHeight = _isSheet ? RightPanelSheet.minTargetSize : 36.0;
    final sheetController = _isSheet ? PrimaryScrollController.maybeOf(context) : null;

    return LayoutBuilder(
      key: const Key('right_panel_files_tree_pane'),
      builder: (context, constraints) {
        // A dragged sheet temporarily lays the body out as short as 120 px;
        // hide the optional chrome so the fixed row and list never overflow.
        final short = constraints.maxHeight < 160;
        return Column(
          children: [
            Padding(
              padding: const EdgeInsetsDirectional.fromSTEB(8, 8, 8, 4),
              child: AppSearchField(
                hintFontSize: theme.textTheme.bodySmall?.fontSize,
                textFieldKey: const Key('right_panel_files_search_field'),
                clearButtonKey: const Key('right_panel_files_search_clear'),
                controller: _searchController,
                query: _query,
                hintText: l10n.rightPanelFilesSearchHint,
                onChanged: _setQuery,
                onClear: _clearQuery,
              ),
            ),
            Expanded(
              child: _buildTreeBody(
                context,
                minRowHeight: minRowHeight,
                sheetController: sheetController,
                openPath: path,
              ),
            ),
            if (controller.anyTruncated && !short)
              Padding(
                key: const Key('right_panel_files_truncated'),
                padding: const EdgeInsets.fromLTRB(12, 6, 12, 8),
                child: Text(
                  l10n.workspaceBrowserTruncated,
                  style: theme.textTheme.labelSmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                ),
              ),
          ],
        );
      },
    );
  }

  Widget _buildTreeBody(
    BuildContext context, {
    required double minRowHeight,
    required ScrollController? sheetController,
    required String? openPath,
  }) {
    final l10n = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final controller = widget.treeController;
    final root = controller.snapshotFor('');
    final query = _query.trim().toLowerCase();
    final nodes = root == null
        ? const <_TreeNode>[]
        : (query.isEmpty ? _visibleNodes('', 0) : _filteredNodes(query));
    if (!controller.hasWorkspace) {
      return RightPanelSheet.wrapNonScrollable(
        sheetController,
        Center(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Text(
              l10n.rightPanelFilesUnavailable,
              textAlign: TextAlign.center,
              style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
            ),
          ),
        ),
      );
    }
    if (controller.isLoading('') && root == null) {
      return RightPanelSheet.wrapNonScrollable(sheetController, const Center(child: AppProgressIndicator()));
    }
    if (controller.errorFor('') != null && root == null) {
      return RightPanelSheet.wrapNonScrollable(
        sheetController,
        Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(l10n.rightPanelFilesError, style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.error)),
              TextButton(onPressed: () => controller.retry(''), child: Text(l10n.retry)),
            ],
          ),
        ),
      );
    }
    if (query.isNotEmpty && nodes.isEmpty) {
      return RightPanelSheet.wrapNonScrollable(
        sheetController,
        Center(
          child: Text(
            l10n.rightPanelFilesNoMatches,
            key: const Key('right_panel_files_no_matches'),
            style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
          ),
        ),
      );
    }
    if (nodes.isEmpty) {
      return RightPanelSheet.wrapNonScrollable(
        sheetController,
        Center(
          child: Text(
            l10n.rightPanelFilesEmpty,
            style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
          ),
        ),
      );
    }
    if (sheetController != null) {
      RightPanelSheet.restoreScroll(context, controller.scrollOffset, sheetController);
    }
    final list = ListView.builder(
      controller: sheetController ?? _scrollController,
      itemCount: nodes.length,
      itemBuilder: (context, index) {
        final node = nodes[index];
        final entry = node.entry;
        if (entry == null) return _buildFolderStatus(node.path, node.depth, l10n, theme);
        final relativePath = entry.relativePath.isEmpty ? entry.name : entry.relativePath;
        return FileTreeRow(
          entry: entry,
          depth: node.depth,
          isExpanded: controller.isExpanded(entry.path),
          minHeight: minRowHeight,
          selected: openPath != null && openPath == relativePath,
          onTap: () {
            if (entry.isDirectory) {
              controller.toggleDirectory(entry.path);
            } else {
              widget.panel.openFileInActiveTab(relativePath);
            }
          },
        );
      },
    );
    if (sheetController == null) return list;
    return NotificationListener<ScrollNotification>(
      onNotification: (notification) {
        if (notification.depth == 0 && notification.metrics.axis == Axis.vertical) {
          controller.scrollOffset = math.max(0.0, notification.metrics.pixels);
        }
        return false;
      },
      child: list,
    );
  }

  Widget _buildFolderStatus(String path, int depth, AppLocalizations l10n, ThemeData theme) {
    final controller = widget.treeController;
    final Widget content;
    if (controller.errorFor(path) != null) {
      content = Row(
        children: [
          Expanded(
            child: Text(
              l10n.rightPanelFilesError,
              style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.error),
            ),
          ),
          TextButton(onPressed: () => controller.retry(path), child: Text(l10n.retry)),
        ],
      );
    } else if (controller.snapshotFor(path) != null) {
      content = Text(
        l10n.rightPanelFilesEmpty,
        style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
      );
    } else {
      content = const Align(
        alignment: AlignmentDirectional.centerStart,
        child: SizedBox(width: 16, height: 16, child: AppProgressIndicator(strokeWidth: 2)),
      );
    }
    return Padding(
      key: ValueKey('right_panel_tree_status_$path'),
      padding: EdgeInsetsDirectional.only(start: 36 + depth * 16.0, end: 8, top: 4, bottom: 4),
      child: content,
    );
  }
}
