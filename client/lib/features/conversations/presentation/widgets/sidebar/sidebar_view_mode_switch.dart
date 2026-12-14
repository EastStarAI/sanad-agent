import 'package:flutter/material.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../../../../../l10n/app_localizations.dart';
import '../../../../home/data/sidebar_preferences.dart';

/// Pinned switch between the two conversation-list shapes.
///
/// It lives above the scrolling list so it is always reachable, and it labels
/// the grouping dimension rather than a time window: the same conversations are
/// grouped by workspace or listed flat by recency, never duplicated.
class SidebarViewModeSwitch extends StatelessWidget {
  final SidebarViewMode mode;
  final bool isDrawerMode;
  final ValueChanged<SidebarViewMode> onChanged;

  const SidebarViewModeSwitch({
    super.key,
    required this.mode,
    required this.onChanged,
    this.isDrawerMode = false,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = AppLocalizations.of(context)!;
    return Container(
      key: const Key('sidebar_view_mode_switch'),
      height: isDrawerMode ? 34 : 28,
      padding: const EdgeInsets.all(2),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest.withValues(
          alpha: 0.45,
        ),
        borderRadius: BorderRadius.circular(7),
      ),
      child: Row(
        children: [
          Expanded(
            child: _Segment(
              segmentKey: const Key('sidebar_view_mode_workspaces'),
              icon: Symbols.account_tree,
              label: l10n.workspaces,
              selected: mode == SidebarViewMode.workspaces,
              onTap: () => onChanged(SidebarViewMode.workspaces),
            ),
          ),
          Expanded(
            child: _Segment(
              segmentKey: const Key('sidebar_view_mode_all'),
              icon: Symbols.history,
              label: l10n.allConversations,
              selected: mode == SidebarViewMode.allConversations,
              onTap: () => onChanged(SidebarViewMode.allConversations),
            ),
          ),
        ],
      ),
    );
  }
}

class _Segment extends StatelessWidget {
  final Key segmentKey;
  final IconData icon;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  const _Segment({
    required this.segmentKey,
    required this.icon,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final color = selected
        ? theme.colorScheme.onSurface
        : theme.colorScheme.onSurfaceVariant;
    return Semantics(
      button: true,
      selected: selected,
      child: Material(
        key: segmentKey,
        color: selected ? theme.colorScheme.surface : Colors.transparent,
        borderRadius: BorderRadius.circular(5),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(icon, size: 13, color: color),
                const SizedBox(width: 5),
                Flexible(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: color,
                      fontSize: 10.5,
                      fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                    ),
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
