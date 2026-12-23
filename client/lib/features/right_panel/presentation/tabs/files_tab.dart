import 'dart:async';

import 'package:flutter/material.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../../../../l10n/app_localizations.dart';
import '../../../../core/presentation/widgets/app_progress_indicator.dart';
import '../../../../utils/app_platform.dart';
import '../../../conversations/data/repositories/conversation_cache_repository.dart';
import '../../../conversations/domain/models/session_workspace_scope.dart';
import '../../../conversations/domain/models/workspace_tree_entry.dart';
import '../../../conversations/domain/models/workspace_tree_snapshot.dart';
import '../../../devices/domain/models/device_config.dart';
import '../widgets/file_tree_row.dart';
import '../widgets/right_panel_sheet.dart';

/// Holds loaded snapshots, expanded folders, errors, and scroll position for
/// the right-panel Files tab across sheet dismiss, resize, and rotation.
class FilesTreeController extends ChangeNotifier {
  FilesTreeController({required ConversationCacheRepository repository}) : _repository = repository;

  final ConversationCacheRepository _repository;
  final Map<String, WorkspaceTreeSnapshot> _snapshots = {};
  final Set<String> _expandedPaths = {};
  final Set<String> _loadingPaths = {};
  final Map<String, Object> _errors = {};

  DeviceConfig? _device;
  String? _workspaceId;
  int _generation = 0;
  double scrollOffset = 0;

  String? get workspaceId => _workspaceId;
  bool get hasWorkspace => _device != null && _workspaceId != null;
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
    _generation++;
    _snapshots.clear();
    _expandedPaths.clear();
    _loadingPaths.clear();
    _errors.clear();
    scrollOffset = 0;
    return true;
  }

  /// Loads the workspace root once when bound and not already loaded/errored.
  void ensureRootLoaded({bool notifyStart = true}) {
    if (!hasWorkspace) return;
    if (_snapshots.containsKey('') || _loadingPaths.contains('') || _errors.containsKey('')) return;
    unawaited(_load('', notifyStart: notifyStart));
  }

  void toggleDirectory(String path) {
    if (_expandedPaths.remove(path)) {
      notifyListeners();
      return;
    }
    _expandedPaths.add(path);
    notifyListeners();
    if (!_snapshots.containsKey(path) && !_loadingPaths.contains(path)) {
      unawaited(_load(path));
    }
  }

  void retry(String path) {
    if (!hasWorkspace || _loadingPaths.contains(path)) return;
    unawaited(_load(path));
  }

  void refresh() {
    if (!hasWorkspace) return;
    _generation++;
    _snapshots.clear();
    _expandedPaths.clear();
    _loadingPaths.clear();
    _errors.clear();
    scrollOffset = 0;
    notifyListeners();
    unawaited(_load(''));
  }

  Future<void> _load(String path, {bool notifyStart = true}) async {
    final device = _device;
    final workspaceId = _workspaceId;
    if (device == null || workspaceId == null || _loadingPaths.contains(path)) return;
    final generation = _generation;
    _errors.remove(path);
    _loadingPaths.add(path);
    if (notifyStart) notifyListeners();
    try {
      final result = await _repository.browseWorkspaceTree(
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
        notifyListeners();
      }
    }
  }
}

typedef _TreeNode = ({WorkspaceTreeEntry entry, int depth});

/// Lazy workspace file tree inside the right panel.
class FilesTab extends StatefulWidget {
  const FilesTab({
    super.key,
    required this.controller,
    required this.device,
    required this.workspaceId,
    required this.onOpenFile,
  });

  final FilesTreeController controller;
  final DeviceConfig? device;
  final String? workspaceId;
  final ValueChanged<String> onOpenFile;

  @override
  State<FilesTab> createState() => _FilesTabState();
}

class _FilesTabState extends State<FilesTab> {
  late ScrollController _scrollController;

  @override
  void initState() {
    super.initState();
    _scrollController = ScrollController(initialScrollOffset: widget.controller.scrollOffset)
      ..addListener(_saveScroll);
    widget.controller.bind(device: widget.device, workspaceId: widget.workspaceId);
    widget.controller.ensureRootLoaded(notifyStart: false);
  }

  @override
  void didUpdateWidget(covariant FilesTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      _scrollController.dispose();
      _scrollController = ScrollController(initialScrollOffset: widget.controller.scrollOffset)
        ..addListener(_saveScroll);
    }
    final changed = widget.controller.bind(device: widget.device, workspaceId: widget.workspaceId);
    if (changed) widget.controller.ensureRootLoaded(notifyStart: false);
  }

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  void _saveScroll() {
    if (_scrollController.hasClients) widget.controller.scrollOffset = _scrollController.offset;
  }

  List<_TreeNode> _visibleNodes(String parentKey, int depth) {
    final snapshot = widget.controller.snapshotFor(parentKey);
    if (snapshot == null) return const [];
    final nodes = <_TreeNode>[];
    for (final entry in snapshot.entries) {
      nodes.add((entry: entry, depth: depth));
      if (entry.isDirectory && widget.controller.isExpanded(entry.path)) {
        nodes.addAll(_visibleNodes(entry.path, depth + 1));
      }
    }
    return nodes;
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final controller = widget.controller;
    final isSheet = AppPlatform.isMobile || context.findAncestorWidgetOfExactType<RightPanelSheet>() != null;
    final minTarget = isSheet ? RightPanelSheet.minTargetSize : 32.0;
    final minRowHeight = isSheet ? RightPanelSheet.minTargetSize : 36.0;

    return AnimatedBuilder(
      animation: controller,
      builder: (context, _) {
        final root = controller.snapshotFor('');
        final nodes = root == null ? const <_TreeNode>[] : _visibleNodes('', 0);
        return Column(
          children: [
            if (controller.hasWorkspace)
              Padding(
                padding: const EdgeInsetsDirectional.only(start: 12, end: 4),
                child: Row(
                  children: [
                    if (root != null)
                      Expanded(
                        child: Text(
                          root.rootPath,
                          textDirection: TextDirection.ltr,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.labelSmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                        ),
                      )
                    else
                      const Spacer(),
                    IconButton(
                      key: const Key('right_panel_files_refresh_btn'),
                      tooltip: l10n.rightPanelFilesRefreshTooltip,
                      onPressed: controller.isLoading('') ? null : controller.refresh,
                      icon: const Icon(Symbols.refresh, size: 18),
                      constraints: BoxConstraints(minWidth: minTarget, minHeight: minTarget),
                      visualDensity: isSheet ? VisualDensity.standard : VisualDensity.compact,
                    ),
                  ],
                ),
              ),
            Expanded(child: _buildBody(context, root, nodes, l10n, theme, minRowHeight: minRowHeight)),
            if (controller.anyTruncated)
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

  Widget _buildBody(
    BuildContext context,
    WorkspaceTreeSnapshot? root,
    List<_TreeNode> nodes,
    AppLocalizations l10n,
    ThemeData theme, {
    required double minRowHeight,
  }) {
    final controller = widget.controller;
    if (!controller.hasWorkspace) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Text(
            l10n.rightPanelFilesUnavailable,
            textAlign: TextAlign.center,
            style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
          ),
        ),
      );
    }
    if (controller.isLoading('') && root == null) return const Center(child: AppProgressIndicator());
    if (controller.errorFor('') != null && root == null) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(l10n.rightPanelFilesError, style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.error)),
            TextButton(onPressed: () => controller.retry(''), child: Text(l10n.retry)),
          ],
        ),
      );
    }
    if (nodes.isEmpty) {
      return Center(
        child: Text(
          l10n.rightPanelFilesEmpty,
          style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
        ),
      );
    }
    return ListView.builder(
      controller: _scrollController,
      itemCount: nodes.length,
      itemBuilder: (context, index) {
        final node = nodes[index];
        final entry = node.entry;
        return FileTreeRow(
          entry: entry,
          depth: node.depth,
          isExpanded: controller.isExpanded(entry.path),
          minHeight: minRowHeight,
          onTap: () {
            if (entry.isDirectory) {
              controller.toggleDirectory(entry.path);
            } else {
              widget.onOpenFile(entry.relativePath.isEmpty ? entry.name : entry.relativePath);
            }
          },
        );
      },
    );
  }
}
