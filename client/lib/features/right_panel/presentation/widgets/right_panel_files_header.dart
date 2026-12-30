import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:sanad_client/core/theme/app_typography.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:sanad_client/utils/toast_utils.dart';

import '../tabs/file_viewer_tab.dart' show sanitizeFileDisplay;

/// The workspace-relative path at the start of the Files header: folders dim
/// and the file name bright, always laid out left to right. Folders give way
/// first when the bar is too narrow, keeping the file name readable.
class FilesHeaderPath extends StatelessWidget {
  const FilesHeaderPath({super.key, required this.path});

  final String path;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final clean = sanitizeFileDisplay(path).replaceAll(r'\', '/');
    final parts = clean.split('/').where((part) => part.isNotEmpty).toList(growable: false);
    final base = parts.isEmpty ? clean : parts.last;
    final folders = parts.length > 1 ? '${parts.sublist(0, parts.length - 1).join(' / ')} / ' : '';
    final folderStyle = AppTypography.mono(
      textStyle: theme.textTheme.labelSmall,
      fontSize: 12,
      color: scheme.onSurfaceVariant.withValues(alpha: 0.72),
    );
    final fileStyle = AppTypography.mono(
      textStyle: theme.textTheme.labelSmall,
      fontSize: 12,
      fontWeight: FontWeight.w500,
      color: scheme.onSurface,
    );
    return Semantics(
      label: clean,
      child: LayoutBuilder(
        key: const Key('right_panel_files_header_path'),
        builder: (context, constraints) {
          final maxWidth = constraints.maxWidth;
          final scaler = MediaQuery.textScalerOf(context);
          double measure(String text, TextStyle style) {
            if (text.isEmpty) return 0;
            final painter = TextPainter(
              text: TextSpan(text: text, style: style),
              maxLines: 1,
              textDirection: TextDirection.ltr,
              textScaler: scaler,
            )..layout();
            final width = painter.width;
            painter.dispose();
            return width;
          }

          final baseWidth = math.min(measure(base, fileStyle), maxWidth);
          final folderWidth = math.max(0.0, math.min(measure(folders, folderStyle), maxWidth - baseWidth));
          return Align(
            alignment: AlignmentDirectional.centerStart,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              textDirection: TextDirection.ltr,
              children: [
                if (folders.isNotEmpty && folderWidth > 0)
                  SizedBox(
                    width: folderWidth,
                    child: Text(
                      folders,
                      key: const Key('right_panel_files_header_folders'),
                      maxLines: 1,
                      softWrap: false,
                      overflow: TextOverflow.ellipsis,
                      textDirection: TextDirection.ltr,
                      style: folderStyle,
                    ),
                  ),
                SizedBox(
                  width: baseWidth,
                  child: Text(
                    base,
                    key: const Key('right_panel_files_header_name'),
                    maxLines: 1,
                    softWrap: false,
                    overflow: TextOverflow.ellipsis,
                    textDirection: TextDirection.ltr,
                    style: fileStyle,
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}

/// The Files tab's single header bar, shared by the wide file+tree layout and
/// the narrow/phone views. It carries the open file path at the start and the
/// file/tree actions at the end.
class FilesHeaderBar extends StatefulWidget {
  const FilesHeaderBar({
    super.key,
    this.path,
    this.onBack,
    this.showCopy = true,
    this.showCollapseAll = true,
    this.showTreeToggle = true,
    this.treeVisible = true,
    this.canCopy = true,
    this.canCollapseAll = true,
    required this.onCollapseAll,
    required this.onRefresh,
    this.onToggleTree,
    this.viewModeSwitch,
    required this.minTarget,
    required this.height,
    required this.isSheet,
  });

  final String? path;
  final VoidCallback? onBack;
  final bool showCopy;
  final bool showCollapseAll;
  final bool showTreeToggle;
  final bool treeVisible;
  final bool canCopy;
  final bool canCollapseAll;
  final VoidCallback onCollapseAll;
  final VoidCallback onRefresh;
  final VoidCallback? onToggleTree;

  /// Optional rendered/code switch shown immediately before the copy button.
  final Widget? viewModeSwitch;
  final double minTarget;
  final double height;
  final bool isSheet;

  static const Duration copiedResetDelay = Duration(seconds: 2);

  @override
  State<FilesHeaderBar> createState() => _FilesHeaderBarState();
}

class _FilesHeaderBarState extends State<FilesHeaderBar> {
  bool _copied = false;
  Timer? _resetTimer;

  @override
  void dispose() {
    _resetTimer?.cancel();
    super.dispose();
  }

  Future<void> _copyPath(AppLocalizations l10n) async {
    final path = widget.path;
    if (path == null) return;
    try {
      await Clipboard.setData(ClipboardData(text: sanitizeFileDisplay(path).replaceAll(r'\', '/')));
    } catch (_) {
      if (!mounted) return;
      ToastUtils.showError(context, l10n.copyFailedToClipboard);
      return;
    }
    if (!mounted) return;
    setState(() => _copied = true);
    ToastUtils.showSuccess(context, l10n.copied);
    _resetTimer?.cancel();
    _resetTimer = Timer(FilesHeaderBar.copiedResetDelay, () {
      if (mounted) setState(() => _copied = false);
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = AppLocalizations.of(context)!;
    final scheme = theme.colorScheme;
    final iconSize = widget.isSheet ? 20.0 : 18.0;
    final density = widget.isSheet ? VisualDensity.standard : VisualDensity.compact;
    final showDivider = widget.showCopy && widget.showCollapseAll && widget.showTreeToggle;

    Widget button({
      required Key key,
      required String tooltip,
      required VoidCallback? onPressed,
      required IconData icon,
      Color? color,
      Color? background,
    }) {
      return SizedBox(
        width: widget.minTarget,
        height: widget.minTarget,
        child: IconButton(
          key: key,
          tooltip: tooltip,
          onPressed: onPressed,
          icon: Icon(icon, size: iconSize),
          color: color,
          padding: EdgeInsets.zero,
          constraints: BoxConstraints.tightFor(width: widget.minTarget, height: widget.minTarget),
          visualDensity: density,
          style: IconButton.styleFrom(
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            padding: EdgeInsets.zero,
            backgroundColor: background,
            disabledBackgroundColor: Colors.transparent,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
          ),
        ),
      );
    }

    return Container(
      key: const Key('right_panel_files_header_bar'),
      height: widget.height,
      padding: EdgeInsetsDirectional.only(start: widget.onBack != null ? 4 : 12, end: 4),
      foregroundDecoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: scheme.outline.withValues(alpha: 0.16))),
      ),
      child: Row(
        children: [
          if (widget.onBack != null)
            button(
              key: const Key('right_panel_files_back_btn'),
              tooltip: l10n.rightPanelFilesBackToTreeTooltip,
              onPressed: widget.onBack,
              icon: Symbols.arrow_back_rounded,
              color: scheme.onSurfaceVariant,
            ),
          Expanded(
            child: widget.path == null ? const SizedBox.shrink() : FilesHeaderPath(path: widget.path!),
          ),
          if (widget.viewModeSwitch != null) ...[
            widget.viewModeSwitch!,
            const SizedBox(width: 8),
          ],
          if (widget.showCopy)
            button(
              key: const Key('right_panel_files_copy_path_btn'),
              tooltip: _copied ? l10n.copied : l10n.rightPanelFilesCopyPathTooltip,
              onPressed: widget.canCopy ? () => _copyPath(l10n) : null,
              icon: _copied ? Symbols.check_rounded : Symbols.content_copy_rounded,
              color: _copied ? scheme.primary : scheme.onSurfaceVariant,
            ),
          if (showDivider)
            Padding(
              padding: EdgeInsets.symmetric(horizontal: widget.isSheet ? 2 : 4),
              child: Container(
                key: const Key('right_panel_files_header_divider'),
                width: 1,
                height: widget.isSheet ? 20 : 16,
                color: scheme.outline.withValues(alpha: 0.35),
              ),
            ),
          if (widget.showCollapseAll)
            button(
              key: const Key('right_panel_files_collapse_all_btn'),
              tooltip: l10n.rightPanelFilesCollapseAllTooltip,
              onPressed: widget.canCollapseAll ? widget.onCollapseAll : null,
              icon: Symbols.collapse_all_rounded,
              color: scheme.onSurfaceVariant,
            ),
          if (widget.showTreeToggle)
            button(
              key: const Key('right_panel_files_tree_toggle_btn'),
              tooltip: widget.treeVisible ? l10n.rightPanelFilesHideTreeTooltip : l10n.rightPanelFilesShowTreeTooltip,
              onPressed: widget.onToggleTree,
              icon: Symbols.format_list_bulleted_rounded,
              color: scheme.onSurfaceVariant,
              background: widget.treeVisible ? scheme.surfaceContainerHighest : Colors.transparent,
            ),
          button(
            key: const Key('right_panel_files_refresh_btn'),
            tooltip: l10n.rightPanelFilesRefreshTooltip,
            onPressed: widget.onRefresh,
            icon: Symbols.refresh_rounded,
            color: scheme.onSurfaceVariant,
          ),
        ],
      ),
    );
  }
}
