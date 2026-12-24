import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:sanad_client/core/presentation/widgets/app_progress_indicator.dart';
import 'package:sanad_client/core/theme/app_typography.dart';
import 'package:sanad_client/features/conversations/domain/models/session_workspace_scope.dart';
import 'package:sanad_client/features/right_panel/domain/workspace_file_source.dart';
import 'package:sanad_client/features/conversations/domain/models/workspace_file_content.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/tools/code_highlighting.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/right_panel/presentation/widgets/file_content_view.dart';
import 'package:sanad_client/features/right_panel/presentation/widgets/file_tree_row.dart';
import 'package:sanad_client/features/right_panel/presentation/widgets/right_panel_sheet.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:sanad_client/shared/widgets/file_extension_icon.dart';

/// Control and bidi-override characters that could disguise a name or path.
final RegExp _unsafeDisplayChars = RegExp(
  r'[\u0000-\u001f\u007f-\u009f\u200e\u200f\u202a-\u202e\u2066-\u2069]',
);

/// Display-safe text: control and bidi characters are removed, never rendered.
String sanitizeFileDisplay(String value) => value.replaceAll(_unsafeDisplayChars, '');

/// Base name of a workspace-relative path using forward or back slashes.
String fileTabLabel(String path) {
  final idx = math.max(path.lastIndexOf('/'), path.lastIndexOf('\\'));
  return sanitizeFileDisplay(idx < 0 ? path : path.substring(idx + 1));
}

enum FileViewerStatus {
  loading,
  unavailable,
  content,
  binary,
  outsideWorkspace,
  tooLarge,
  missing,
  unsupported,
  refused,
  changed,
  failed,
}

/// In-memory view state of one open file tab. Never logged or persisted.
class FileViewerEntry {
  FileViewerEntry(this.path);

  final String path;
  FileViewerStatus status = FileViewerStatus.loading;
  int size = 0;
  bool redacted = false;
  bool truncated = false;
  int? nextOffset;
  String revision = '';
  bool loadingMore = false;
  bool displayCapReached = false;
  int contentLength = 0;
  int maxLineLength = 0;
  int generation = 0;
  double scrollOffset = 0;
  final List<String> lines = <String>[];
  StringBuffer? _smallBuffer = StringBuffer();

  /// Non-null only while the accumulated file stays inside the rich-render caps.
  String? get smallContent => _smallBuffer?.toString();

  void resetForLoad() {
    generation++;
    status = FileViewerStatus.loading;
    size = 0;
    redacted = false;
    truncated = false;
    nextOffset = null;
    revision = '';
    loadingMore = false;
    displayCapReached = false;
    contentLength = 0;
    maxLineLength = 0;
    scrollOffset = 0;
    lines.clear();
    _smallBuffer = StringBuffer();
  }

  /// Appends one Agent page without re-splitting or reprocessing prior pages.
  void appendPage(WorkspaceFileContent page) {
    final chunk = page.content;
    if (chunk.isNotEmpty) {
      final isFirst = contentLength == 0;
      final split = chunk.split('\n');
      lines.addAll(split);
      for (final line in split) {
        if (line.length > maxLineLength) maxLineLength = line.length;
      }
      contentLength += chunk.length + (isFirst ? 0 : 1);
      final maxRich = math.max(kHighlightedCodeMaxChars, kMarkdownRenderMaxChars);
      final buf = _smallBuffer;
      if (buf != null) {
        if (contentLength <= maxRich) {
          if (!isFirst) buf.write('\n');
          buf.write(chunk);
        } else {
          _smallBuffer = null;
        }
      }
    }
    size = page.size;
    redacted = redacted || page.redacted;
    revision = page.revision;
    if (contentLength >= kMaxDisplayChars) {
      displayCapReached = true;
      truncated = false;
      nextOffset = null;
    } else {
      truncated = page.truncated && page.nextOffset != null;
      nextOffset = page.nextOffset;
    }
    status = FileViewerStatus.content;
  }
}

/// Owns open file tab contents and scroll offsets for the active conversation.
class FileViewerStore extends ChangeNotifier {
  FileViewerStore({required WorkspaceFileSource source}) : _source = source;

  final WorkspaceFileSource _source;
  final Map<String, FileViewerEntry> _entries = <String, FileViewerEntry>{};
  DeviceConfig? _device;
  String? _sessionId;
  String? _workspaceId;
  int _generation = 0;
  bool _disposed = false;

  bool get hasScope => _device != null && _sessionId != null && _workspaceId != null;

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _generation++;
    super.dispose();
  }

  bool bind({
    required DeviceConfig? device,
    required String? sessionId,
    required String? workspaceId,
  }) {
    final trimmedSession = sessionId?.trim();
    final trimmedWorkspace = workspaceId?.trim();
    final validSession = trimmedSession == null || trimmedSession.isEmpty ? null : trimmedSession;
    final validWorkspace =
        trimmedWorkspace == null || trimmedWorkspace.isEmpty || isExecRootWorkspaceId(trimmedWorkspace)
        ? null
        : trimmedWorkspace;
    final validDevice = validSession == null || validWorkspace == null ? null : device;
    if (_device?.id == validDevice?.id && _sessionId == validSession && _workspaceId == validWorkspace) {
      _device = validDevice;
      return false;
    }
    _device = validDevice;
    _sessionId = validSession;
    _workspaceId = validWorkspace;
    _generation++;
    _entries.clear();
    return true;
  }

  /// Drops cached content for tabs the user closed.
  void syncOpenPaths(Iterable<String> openPaths) {
    final keep = openPaths.toSet();
    _entries.removeWhere((path, _) => !keep.contains(path));
  }

  FileViewerEntry entryFor(String path) => _entries.putIfAbsent(path, () => FileViewerEntry(path));

  void ensureLoaded(String path, {bool notifyStart = true}) {
    final entry = entryFor(path);
    if (!hasScope) {
      entry.status = FileViewerStatus.unavailable;
      if (notifyStart) _notify();
      return;
    }
    if (entry.contentLength > 0 ||
        entry.loadingMore ||
        (entry.status != FileViewerStatus.loading && entry.status != FileViewerStatus.unavailable)) {
      return;
    }
    if (entry.generation > 0 && entry.status == FileViewerStatus.loading) return;
    unawaited(_loadPage(entry, offset: 0, notifyStart: notifyStart));
  }

  void refresh(String path) {
    final entry = entryFor(path);
    if (!hasScope) {
      entry.status = FileViewerStatus.unavailable;
      _notify();
      return;
    }
    entry.resetForLoad();
    _notify();
    unawaited(_loadPage(entry, offset: 0));
  }

  void loadMore(String path) {
    final entry = entryFor(path);
    final nextOffset = entry.nextOffset;
    if (!hasScope || entry.loadingMore || entry.displayCapReached || !entry.truncated || nextOffset == null) {
      return;
    }
    entry.loadingMore = true;
    _notify();
    unawaited(_loadPage(entry, offset: nextOffset, expectedRevision: entry.revision));
  }

  Future<void> _loadPage(
    FileViewerEntry entry, {
    required int offset,
    String? expectedRevision,
    bool notifyStart = true,
  }) async {
    final device = _device;
    final sessionId = _sessionId;
    final workspaceId = _workspaceId;
    if (device == null || sessionId == null || workspaceId == null) return;
    final storeGen = _generation;
    if (offset == 0) {
      entry.generation++;
      entry.status = FileViewerStatus.loading;
      if (notifyStart) _notify();
    }
    final entryGen = entry.generation;
    try {
      final result = await _source.readWorkspaceFile(
        device,
        sessionId,
        workspaceId: workspaceId,
        path: entry.path,
        offset: offset,
        limit: kFileReadPageLines,
        expectedRevision: expectedRevision,
      );
      if (storeGen != _generation || entryGen != entry.generation) return;
      if (offset > 0 &&
          expectedRevision != null &&
          expectedRevision.isNotEmpty &&
          result.state == WorkspaceFileReadState.content &&
          result.revision.isNotEmpty &&
          result.revision != expectedRevision) {
        entry.status = FileViewerStatus.changed;
        entry.truncated = false;
        entry.nextOffset = null;
        return;
      }
      _applyResult(entry, result);
    } catch (_) {
      if (storeGen != _generation || entryGen != entry.generation) return;
      if (offset == 0) entry.status = FileViewerStatus.failed;
    } finally {
      if (storeGen == _generation && entryGen == entry.generation) {
        entry.loadingMore = false;
        _notify();
      }
    }
  }

  void _applyResult(FileViewerEntry entry, WorkspaceFileContent result) {
    if (result.state == WorkspaceFileReadState.content) {
      entry.appendPage(result);
      return;
    }
    entry.size = result.size;
    entry.status = switch (result.state) {
      WorkspaceFileReadState.binary => FileViewerStatus.binary,
      WorkspaceFileReadState.outsideWorkspace => FileViewerStatus.outsideWorkspace,
      WorkspaceFileReadState.tooLarge => FileViewerStatus.tooLarge,
      WorkspaceFileReadState.missing => FileViewerStatus.missing,
      WorkspaceFileReadState.unsupported => FileViewerStatus.unsupported,
      WorkspaceFileReadState.refused => FileViewerStatus.refused,
      WorkspaceFileReadState.content || WorkspaceFileReadState.failed => FileViewerStatus.failed,
    };
  }
}

/// Viewer tab for one workspace file inside the right panel.
class FileViewerTab extends StatefulWidget {
  const FileViewerTab({
    super.key,
    required this.store,
    required this.device,
    required this.sessionId,
    required this.workspaceId,
    required this.path,
    required this.onClose,
    this.leading,
  });

  final FileViewerStore store;
  final DeviceConfig? device;
  final String? sessionId;
  final String? workspaceId;
  final String path;
  final VoidCallback onClose;

  /// Optional control before the file icon: the tree toggle or, in a narrow
  /// panel, the back control to the tree.
  final Widget? leading;

  @override
  State<FileViewerTab> createState() => _FileViewerTabState();
}

class _FileViewerTabState extends State<FileViewerTab> {
  final CodeHighlightCache _highlightCache = CodeHighlightCache();
  ScrollController? _scrollController;
  bool _isSheet = false;
  bool _restoredScroll = false;
  bool? _lastIsDark;
  String? _lastRevision;

  @override
  void initState() {
    super.initState();
    _isSheet = RightPanelSheet.isInSheet(context);
    widget.store.bind(device: widget.device, sessionId: widget.sessionId, workspaceId: widget.workspaceId);
    final entry = widget.store.entryFor(widget.path);
    if (!_isSheet) {
      _scrollController = ScrollController(initialScrollOffset: entry.scrollOffset)..addListener(_saveScroll);
    }
    widget.store.ensureLoaded(widget.path, notifyStart: false);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final isDark = Theme.of(context).brightness == Brightness.dark;
    if (_lastIsDark != isDark) {
      _lastIsDark = isDark;
      _highlightCache.clear();
    }
    if (_isSheet && !_restoredScroll) {
      _restoredScroll = true;
      RightPanelSheet.restoreScroll(
        context,
        widget.store.entryFor(widget.path).scrollOffset,
        PrimaryScrollController.maybeOf(context),
      );
    }
  }

  @override
  void didUpdateWidget(covariant FileViewerTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    final changedScope = widget.store.bind(
      device: widget.device,
      sessionId: widget.sessionId,
      workspaceId: widget.workspaceId,
    );
    if (oldWidget.store != widget.store || oldWidget.path != widget.path) {
      _highlightCache.clear();
      final entry = widget.store.entryFor(widget.path);
      if (_isSheet) {
        RightPanelSheet.restoreScroll(context, entry.scrollOffset, PrimaryScrollController.maybeOf(context));
      } else {
        _scrollController?.dispose();
        _scrollController = ScrollController(initialScrollOffset: entry.scrollOffset)..addListener(_saveScroll);
      }
      widget.store.ensureLoaded(widget.path, notifyStart: false);
    } else if (changedScope) {
      _highlightCache.clear();
      widget.store.ensureLoaded(widget.path, notifyStart: false);
    }
  }

  @override
  void dispose() {
    _scrollController?.dispose();
    super.dispose();
  }

  void _saveScroll() {
    final c = _scrollController;
    if (c != null && c.hasClients) {
      widget.store.entryFor(widget.path).scrollOffset = c.offset;
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final isSheet = _isSheet;
    final sheetController = isSheet ? PrimaryScrollController.maybeOf(context) : null;
    final minTarget = isSheet ? RightPanelSheet.minTargetSize : 32.0;
    final name = fileTabLabel(widget.path);

    return AnimatedBuilder(
      animation: widget.store,
      builder: (context, _) {
        final entry = widget.store.entryFor(widget.path);
        final cacheKey = '${entry.revision}:${entry.contentLength}';
        if (_lastRevision != cacheKey) {
          _lastRevision = cacheKey;
          _highlightCache.clear();
        }
        return Column(
          children: [
            _buildHeader(entry, name, l10n, theme, minTarget, isSheet),
            if (entry.status == FileViewerStatus.content && entry.redacted)
              Padding(
                key: const Key('right_panel_file_redacted'),
                padding: const EdgeInsets.fromLTRB(12, 4, 12, 4),
                child: Text(
                  l10n.rightPanelFileRedacted,
                  style: theme.textTheme.labelSmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                ),
              ),
            Expanded(child: _buildBody(entry, name, l10n, theme, sheetController)),
            if (entry.status == FileViewerStatus.content && entry.truncated)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                child: TextButton(
                  key: const Key('right_panel_file_load_more_btn'),
                  onPressed: entry.loadingMore ? null : () => widget.store.loadMore(widget.path),
                  child: Text(l10n.rightPanelFileLoadMore),
                ),
              ),
            if (entry.status == FileViewerStatus.content && entry.displayCapReached)
              Padding(
                key: const Key('right_panel_file_display_cap'),
                padding: const EdgeInsets.fromLTRB(12, 6, 12, 8),
                child: Text(
                  l10n.rightPanelFileDisplayCap,
                  style: theme.textTheme.labelSmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                ),
              ),
          ],
        );
      },
    );
  }

  Widget _buildHeader(
    FileViewerEntry entry,
    String name,
    AppLocalizations l10n,
    ThemeData theme,
    double minTarget,
    bool isSheet,
  ) {
    final scheme = theme.colorScheme;
    final buttonConstraints = BoxConstraints(minWidth: minTarget, minHeight: minTarget);
    final density = isSheet ? VisualDensity.standard : VisualDensity.compact;
    return Container(
      padding: const EdgeInsetsDirectional.only(start: 12, end: 4, top: 4, bottom: 4),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: scheme.outline.withValues(alpha: 0.16))),
      ),
      child: Row(
        children: [
          if (widget.leading != null) widget.leading!,
          FileExtensionIcon(fileName: name, size: 16),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  name,
                  textDirection: TextDirection.ltr,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.labelMedium?.copyWith(fontWeight: FontWeight.w600),
                ),
                Text(
                  sanitizeFileDisplay(widget.path),
                  key: const Key('right_panel_file_header_path'),
                  textDirection: TextDirection.ltr,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppTypography.mono(textStyle: theme.textTheme.labelSmall, color: scheme.onSurfaceVariant),
                ),
              ],
            ),
          ),
          IconButton(
            key: const Key('right_panel_file_refresh_btn'),
            tooltip: l10n.rightPanelFileRefreshTooltip,
            onPressed: entry.status == FileViewerStatus.loading ? null : () => widget.store.refresh(widget.path),
            icon: const Icon(Symbols.refresh, size: 18),
            constraints: buttonConstraints,
            visualDensity: density,
          ),
          IconButton(
            key: const Key('right_panel_file_close_btn'),
            tooltip: l10n.rightPanelCloseTabTooltip,
            onPressed: widget.onClose,
            icon: const Icon(Symbols.close, size: 18),
            constraints: buttonConstraints,
            visualDensity: density,
          ),
        ],
      ),
    );
  }

  Widget _buildBody(
    FileViewerEntry entry,
    String name,
    AppLocalizations l10n,
    ThemeData theme,
    ScrollController? sheetController,
  ) {
    final scheme = theme.colorScheme;
    if (entry.status == FileViewerStatus.loading) {
      return RightPanelSheet.wrapNonScrollable(
        sheetController,
        const Center(key: Key('right_panel_file_loading'), child: AppProgressIndicator()),
      );
    }
    if (entry.status == FileViewerStatus.content) {
      if (entry.contentLength == 0 && !entry.truncated) {
        return RightPanelSheet.wrapNonScrollable(
          sheetController,
          _messageState(
            const Key('right_panel_file_empty'),
            l10n.rightPanelFileEmpty,
            theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
          ),
        );
      }
      final view = FileContentView(
        path: widget.path,
        storageScope: '${widget.device?.id ?? ''}/${widget.sessionId ?? ''}',
        lines: entry.lines,
        contentLength: entry.contentLength,
        maxLineLength: entry.maxLineLength,
        scrollController: sheetController ??
            (_scrollController ??= ScrollController(initialScrollOffset: entry.scrollOffset)..addListener(_saveScroll)),
        highlightCache: _highlightCache,
        smallContent: entry.smallContent,
      );
      if (sheetController == null) return view;
      return NotificationListener<ScrollNotification>(
        onNotification: (notification) {
          if (notification.metrics.axis == Axis.vertical && notification.metrics.maxScrollExtent > 0) {
            entry.scrollOffset = math.max(0.0, notification.metrics.pixels);
          }
          return false;
        },
        child: view,
      );
    }
    if (entry.status == FileViewerStatus.binary) {
      return RightPanelSheet.wrapNonScrollable(
        sheetController,
        Center(
          key: const Key('right_panel_file_binary'),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                FileExtensionIcon(fileName: name, size: 28),
                const SizedBox(height: 8),
                Text(name, textDirection: TextDirection.ltr, style: theme.textTheme.bodyMedium),
                const SizedBox(height: 4),
                Text(
                  FileTreeRow.formatSize(l10n, entry.size),
                  textDirection: TextDirection.ltr,
                  style: AppTypography.mono(textStyle: theme.textTheme.labelSmall, color: scheme.onSurfaceVariant),
                ),
                const SizedBox(height: 8),
                Text(
                  l10n.rightPanelFileBinary,
                  textAlign: TextAlign.center,
                  style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                ),
              ],
            ),
          ),
        ),
      );
    }
    final (key, message, canRetry) = switch (entry.status) {
      FileViewerStatus.unavailable => (
        const Key('right_panel_file_unavailable'),
        l10n.rightPanelFileUnavailable,
        false,
      ),
      FileViewerStatus.outsideWorkspace => (
        const Key('right_panel_file_outside_workspace'),
        l10n.rightPanelFileOutsideWorkspace,
        false,
      ),
      FileViewerStatus.missing => (
        const Key('right_panel_file_missing'),
        l10n.rightPanelFileMissing,
        false,
      ),
      FileViewerStatus.tooLarge => (
        const Key('right_panel_file_too_large'),
        l10n.rightPanelFileTooLarge,
        false,
      ),
      FileViewerStatus.unsupported => (
        const Key('right_panel_file_unsupported'),
        l10n.rightPanelFileUnsupported,
        false,
      ),
      FileViewerStatus.refused => (
        const Key('right_panel_file_refused'),
        l10n.rightPanelFileRefused,
        false,
      ),
      FileViewerStatus.changed => (
        const Key('right_panel_file_changed'),
        l10n.rightPanelFileChanged,
        false,
      ),
      _ => (
        const Key('right_panel_file_error'),
        l10n.rightPanelFileError,
        true,
      ),
    };
    return RightPanelSheet.wrapNonScrollable(
      sheetController,
      _messageState(
        key,
        message,
        theme.textTheme.bodySmall?.copyWith(color: canRetry ? scheme.error : scheme.onSurfaceVariant),
        onRetry: canRetry ? () => widget.store.refresh(widget.path) : null,
        retryLabel: l10n.retry,
      ),
    );
  }

  Widget _messageState(
    Key key,
    String message,
    TextStyle? style, {
    VoidCallback? onRetry,
    String? retryLabel,
  }) {
    return Center(
      key: key,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(message, textAlign: TextAlign.center, style: style),
            if (onRetry != null && retryLabel != null)
              TextButton(
                key: const Key('right_panel_file_retry_btn'),
                onPressed: onRetry,
                child: Text(retryLabel),
              ),
          ],
        ),
      ),
    );
  }
}
