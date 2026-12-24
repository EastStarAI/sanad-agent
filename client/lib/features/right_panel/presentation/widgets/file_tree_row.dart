import 'package:flutter/material.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../../../../l10n/app_localizations.dart';
import '../../../../shared/widgets/file_extension_icon.dart';
import '../../../conversations/domain/models/workspace_tree_entry.dart';

/// One row of the right-panel workspace file tree: the file's type icon from
/// the shared library and its name only.
class FileTreeRow extends StatelessWidget {
  const FileTreeRow({
    super.key,
    required this.entry,
    required this.depth,
    required this.isExpanded,
    required this.onTap,
    this.minHeight = 36,
    this.selected = false,
  });

  final WorkspaceTreeEntry entry;
  final int depth;
  final bool isExpanded;
  final VoidCallback onTap;
  final double minHeight;
  final bool selected;

  static String formatSize(AppLocalizations l10n, int bytes) {
    if (bytes < 1024) return l10n.rightPanelFilesSizeBytes(bytes.toString());
    final kb = bytes / 1024;
    if (kb < 1024) return l10n.rightPanelFilesSizeKb(kb.toStringAsFixed(1));
    return l10n.rightPanelFilesSizeMb((kb / 1024).toStringAsFixed(1));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final isRtl = Directionality.of(context) == TextDirection.rtl;

    return InkWell(
      key: ValueKey('right_panel_tree_row_${entry.relativePath.isEmpty ? entry.name : entry.relativePath}'),
      onTap: onTap,
      child: ConstrainedBox(
        constraints: BoxConstraints(minHeight: minHeight),
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: selected ? scheme.surfaceContainerHighest : Colors.transparent,
          ),
          child: Padding(
            padding: EdgeInsetsDirectional.only(start: 8 + depth * 16.0, end: 8, top: 4, bottom: 4),
            child: Row(
              children: [
                SizedBox(
                  width: 20,
                  child: entry.isDirectory
                      ? Transform.flip(
                          flipX: isRtl && !isExpanded,
                          child: Icon(
                            isExpanded ? Symbols.expand_more : Symbols.chevron_right,
                            size: 16,
                            color: scheme.onSurfaceVariant,
                          ),
                        )
                      : null,
                ),
                if (entry.isDirectory)
                  Icon(isExpanded ? Symbols.folder_open : Symbols.folder, size: 16, color: scheme.onSurfaceVariant)
                else
                  FileExtensionIcon(fileName: entry.name, size: 16),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    entry.name,
                    textDirection: TextDirection.ltr,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
