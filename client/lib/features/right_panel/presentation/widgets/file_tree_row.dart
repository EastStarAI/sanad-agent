import 'package:flutter/material.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../../../../core/presentation/utils/locale_date_time.dart';
import '../../../../core/theme/app_typography.dart';
import '../../../../l10n/app_localizations.dart';
import '../../../conversations/domain/models/workspace_tree_entry.dart';

/// One row of the right-panel workspace file tree.
class FileTreeRow extends StatelessWidget {
  const FileTreeRow({
    super.key,
    required this.entry,
    required this.depth,
    required this.isExpanded,
    required this.onTap,
    this.minHeight = 36,
  });

  final WorkspaceTreeEntry entry;
  final int depth;
  final bool isExpanded;
  final VoidCallback onTap;
  final double minHeight;

  static IconData _iconFor(WorkspaceTreeEntry entry, bool isExpanded) {
    if (entry.isDirectory) return isExpanded ? Symbols.folder_open : Symbols.folder;
    final dot = entry.name.lastIndexOf('.');
    final ext = dot < 0 ? '' : entry.name.substring(dot + 1).toLowerCase();
    return switch (ext) {
      'dart' || 'js' || 'ts' || 'tsx' || 'jsx' || 'py' || 'rs' || 'go' || 'rb' || 'sh' => Symbols.code,
      'json' || 'yaml' || 'yml' || 'toml' || 'xml' => Symbols.data_object,
      'md' || 'txt' || 'rst' => Symbols.description,
      'png' || 'jpg' || 'jpeg' || 'gif' || 'webp' || 'svg' => Symbols.image,
      _ => Symbols.draft,
    };
  }

  static String _formatSize(AppLocalizations l10n, int bytes) {
    if (bytes < 1024) return l10n.rightPanelFilesSizeBytes(bytes.toString());
    final kb = bytes / 1024;
    if (kb < 1024) return l10n.rightPanelFilesSizeKb(kb.toStringAsFixed(1));
    return l10n.rightPanelFilesSizeMb((kb / 1024).toStringAsFixed(1));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final l10n = AppLocalizations.of(context)!;
    final isRtl = Directionality.of(context) == TextDirection.rtl;
    final fileMeta = entry.isDirectory
        ? null
        : [
            _formatSize(l10n, entry.size),
            if (entry.modifiedAt != null) formatLocaleDateTime(context, entry.modifiedAt!, 'MMM d, HH:mm'),
          ].join(' · ');

    return InkWell(
      key: ValueKey('right_panel_tree_row_${entry.relativePath.isEmpty ? entry.name : entry.relativePath}'),
      onTap: onTap,
      child: ConstrainedBox(
        constraints: BoxConstraints(minHeight: minHeight),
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
              Icon(_iconFor(entry, isExpanded), size: 16, color: scheme.onSurfaceVariant),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      entry.name,
                      textDirection: TextDirection.ltr,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall,
                    ),
                    if (fileMeta != null)
                      Text(
                        fileMeta,
                        textDirection: TextDirection.ltr,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppTypography.mono(
                          textStyle: theme.textTheme.labelSmall,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
