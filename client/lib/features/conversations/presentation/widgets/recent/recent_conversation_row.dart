import 'package:flutter/material.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../../../../../l10n/app_localizations.dart';
import '../../../domain/models/recent_conversation.dart';
import '../../utils/text_utils.dart';
import '../sidebar/sidebar_conversation_row.dart'
    show formatCompactRelativeTime;

/// One recent conversation row, shared by the cross-device switcher and the
/// sidebar "all conversations" view.
///
/// The two surfaces differ only in which metadata they reveal: the switcher
/// names the owning device, the sidebar view does not, because it is already
/// scoped to one device. The row itself stays one implementation so both
/// surfaces keep the same order, density, and disabled semantics.
class RecentConversationRow extends StatelessWidget {
  final RecentConversation entry;
  final bool isHighlighted;
  final bool showDeviceName;
  final bool showWorkspaceName;

  /// Kept for touch layouts: a taller row keeps the same anatomy.
  final bool isCompact;

  final VoidCallback? onTap;

  const RecentConversationRow({
    super.key,
    required this.entry,
    this.isHighlighted = false,
    this.showDeviceName = false,
    this.showWorkspaceName = true,
    this.isCompact = false,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = AppLocalizations.of(context)!;
    final title = entry.session.title.replaceAll(RegExp(r'\n'), ' ').trim();
    final isPlaceholder =
        title.isEmpty ||
        entry.session.isIdentityPlaceholder ||
        title == 'New Chat';
    final displayTitle = isPlaceholder ? l10n.untitledConversation : title;

    final metaParts = <String>[
      formatCompactRelativeTime(
        entry.recency,
        localeOverride: Localizations.localeOf(context),
      ),
      if (showDeviceName) entry.deviceName,
      if (showWorkspaceName && entry.workspaceName.isNotEmpty)
        entry.workspaceName,
    ];

    final row = Container(
      margin: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
      decoration: BoxDecoration(
        color: isHighlighted
            ? theme.colorScheme.surfaceContainer
            : Colors.transparent,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(6),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: entry.deviceOnline ? onTap : null,
          hoverColor: theme.colorScheme.surfaceContainer.withValues(alpha: 0.8),
          child: Padding(
            padding: EdgeInsets.symmetric(
              horizontal: 8,
              vertical: isCompact ? 8 : 5,
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  width: 16,
                  height: 16,
                  child: Center(
                    child: entry.deviceOnline
                        ? Icon(
                            Symbols.chat_bubble,
                            size: 13,
                            color: theme.colorScheme.onSurface.withValues(
                              alpha: isHighlighted ? 0.7 : 0.35,
                            ),
                          )
                        : Icon(
                            Icons.cloud_off_outlined,
                            size: 13,
                            color: theme.colorScheme.onSurfaceVariant
                                .withValues(alpha: 0.6),
                          ),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        displayTitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        textDirection: TextUtils.getTextDirection(displayTitle),
                        style: TextStyle(
                          color: entry.deviceOnline
                              ? theme.colorScheme.onSurface
                              : theme.colorScheme.onSurface.withValues(
                                  alpha: 0.55,
                                ),
                          fontSize: 12,
                          fontStyle: isPlaceholder
                              ? FontStyle.italic
                              : FontStyle.normal,
                          fontWeight: isHighlighted
                              ? FontWeight.w600
                              : FontWeight.w500,
                        ),
                      ),
                      const SizedBox(height: 1),
                      Text(
                        metaParts.join(' · '),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: theme.colorScheme.onSurfaceVariant.withValues(
                            alpha: 0.75,
                          ),
                          fontSize: 10,
                        ),
                      ),
                    ],
                  ),
                ),
                if (!entry.deviceOnline)
                  Padding(
                    padding: const EdgeInsets.only(left: 6, top: 1),
                    child: Text(
                      l10n.deviceOffline,
                      style: TextStyle(
                        color: theme.colorScheme.onSurfaceVariant.withValues(
                          alpha: 0.7,
                        ),
                        fontSize: 10,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );

    return Semantics(
      button: true,
      selected: isHighlighted,
      enabled: entry.deviceOnline,
      label: showDeviceName
          ? '${entry.session.title}, ${entry.deviceName}'
          : entry.session.title,
      child: row,
    );
  }
}
