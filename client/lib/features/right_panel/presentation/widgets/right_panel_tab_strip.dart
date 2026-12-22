import 'package:flutter/material.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

import '../right_panel_controller.dart';
import '../right_panel_registry.dart';
import '../../domain/right_panel_tab.dart';

/// Horizontal tab strip shared by the docked host and the phone sheet.
///
/// The strip scrolls horizontally, keeps the active tab visible, and gives
/// every tab and its close control at least [minTargetSize] - 32 in the dock,
/// 48 in the sheet where it must stay a touch target.
class RightPanelTabStrip extends StatefulWidget {
  final RightPanelController controller;
  final RightPanelTabRegistry registry;
  final double minTargetSize;

  const RightPanelTabStrip({
    super.key,
    required this.controller,
    required this.registry,
    this.minTargetSize = 32,
  });

  @override
  State<RightPanelTabStrip> createState() => _RightPanelTabStripState();
}

class _RightPanelTabStripState extends State<RightPanelTabStrip> {
  final ScrollController _scrollController = ScrollController();
  final Map<String, GlobalKey> _tabKeys = <String, GlobalKey>{};
  String? _lastActiveId;

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  /// Brings the active tab into the strip's viewport after the frame that
  /// activated it, so a tab opened past the visible edge is never hidden.
  void _scheduleActiveVisibility(String? activeId) {
    if (activeId == null || activeId == _lastActiveId) return;
    _lastActiveId = activeId;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final tabContext = _tabKeys[activeId]?.currentContext;
      if (!mounted || tabContext == null) return;
      Scrollable.ensureVisible(tabContext, alignment: 0.5);
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = AppLocalizations.of(context)!;
    final tabs = widget.controller.tabs;
    final activeId = widget.controller.activeTabId;
    _scheduleActiveVisibility(activeId);

    return SingleChildScrollView(
      key: const Key('right_panel_tab_strip'),
      controller: _scrollController,
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsetsDirectional.symmetric(horizontal: 6, vertical: 2),
      child: Row(
        children: [
          for (final tab in tabs)
            _buildTab(
              context,
              tab,
              isActive: tab.id == activeId,
              theme: theme,
              l10n: l10n,
            ),
        ],
      ),
    );
  }

  Widget _buildTab(
    BuildContext context,
    RightPanelTab tab, {
    required bool isActive,
    required ThemeData theme,
    required AppLocalizations l10n,
  }) {
    final key = _tabKeys.putIfAbsent(tab.id, GlobalKey.new);
    return Padding(
      key: key,
      padding: const EdgeInsetsDirectional.only(end: 2),
      child: Material(
        color: isActive
            ? theme.colorScheme.surfaceContainerHighest
            : Colors.transparent,
        borderRadius: BorderRadius.circular(6),
        child: InkWell(
          key: Key('right_panel_tab_${tab.id}'),
          borderRadius: BorderRadius.circular(6),
          onTap: () => widget.controller.activate(tab.id),
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: widget.minTargetSize),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 180),
                  child: Padding(
                    padding: const EdgeInsetsDirectional.only(start: 8),
                    child: Text(
                      widget.registry.labelFor(context, tab),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelMedium?.copyWith(
                        color: isActive
                            ? theme.colorScheme.onSurface
                            : theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ),
                IconButton(
                  key: Key('right_panel_tab_close_${tab.id}'),
                  tooltip: l10n.rightPanelCloseTabTooltip,
                  onPressed: () => widget.controller.close(tab.id),
                  icon: const Icon(Symbols.close, size: 14),
                  color: theme.colorScheme.onSurfaceVariant,
                  padding: EdgeInsets.zero,
                  constraints: BoxConstraints(
                    minWidth: widget.minTargetSize,
                    minHeight: widget.minTargetSize,
                  ),
                  visualDensity: VisualDensity.compact,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
