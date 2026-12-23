import 'package:flutter/material.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

import '../../domain/right_panel_tab.dart';
import '../right_panel_controller.dart';
import '../right_panel_registry.dart';

/// Compact single header row shared by the docked host and the phone sheet:
/// the registry-driven plus menu at the start edge, horizontally scrollable
/// tabs in the middle, and an optional fixed panel close button at the end.
///
/// Touch targets stay at least [minTargetSize] (32 in the dock, 48 in the
/// sheet) while the visual tab pill uses [chipHeight].
class RightPanelTabStrip extends StatefulWidget {
  final RightPanelController controller;
  final RightPanelTabRegistry registry;
  final double minTargetSize;
  final double height;
  final double chipHeight;
  final VoidCallback? onClosePanel;
  final Key? closeButtonKey;
  final String? closeTooltip;

  const RightPanelTabStrip({
    super.key,
    required this.controller,
    required this.registry,
    this.minTargetSize = 32,
    this.height = 36,
    this.chipHeight = 28,
    this.onClosePanel,
    this.closeButtonKey,
    this.closeTooltip,
  });

  @override
  State<RightPanelTabStrip> createState() => _RightPanelTabStripState();
}

class _RightPanelTabStripState extends State<RightPanelTabStrip> {
  final Map<RightPanelTab, GlobalKey> _tabKeys = <RightPanelTab, GlobalKey>{};
  RightPanelTab? _lastActiveTab;

  /// Brings the active tab into the strip's viewport after the frame that
  /// activated it, so a tab opened past the visible edge is never hidden.
  void _scheduleActiveVisibility(RightPanelTab? activeTab) {
    if (activeTab == null || activeTab == _lastActiveTab) return;
    _lastActiveTab = activeTab;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final tabContext = _tabKeys[activeTab]?.currentContext;
      if (!mounted || tabContext == null) return;
      Scrollable.ensureVisible(tabContext, alignment: 0.5);
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = AppLocalizations.of(context)!;
    final tabs = widget.controller.tabs;
    final menuItems = widget.registry.menuItems(context);
    final activeTab = widget.controller.activeTab;
    _scheduleActiveVisibility(activeTab);

    return SizedBox(
      height: widget.height,
      child: Row(
        children: [
          if (menuItems.isNotEmpty) _buildAddButton(context, menuItems, theme, l10n),
          Expanded(
            child: tabs.isEmpty
                ? const SizedBox.shrink()
                : SingleChildScrollView(
                    key: const Key('right_panel_tab_strip'),
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsetsDirectional.symmetric(horizontal: 2),
                    child: Row(
                      children: [
                        for (final tab in tabs)
                          _buildTab(
                            context,
                            tab,
                            isActive: tab == activeTab,
                            theme: theme,
                            l10n: l10n,
                          ),
                      ],
                    ),
                  ),
          ),
          if (widget.onClosePanel != null)
            IconButton(
              key: widget.closeButtonKey,
              tooltip: widget.closeTooltip ?? l10n.rightPanelCloseTooltip,
              onPressed: widget.onClosePanel,
              icon: Icon(Symbols.close, size: widget.minTargetSize >= 48 ? 20 : 16),
              color: theme.colorScheme.onSurfaceVariant,
              padding: EdgeInsets.zero,
              constraints: BoxConstraints(
                minWidth: widget.minTargetSize,
                minHeight: widget.minTargetSize,
              ),
              style: IconButton.styleFrom(tapTargetSize: MaterialTapTargetSize.shrinkWrap),
              visualDensity: widget.minTargetSize >= 48 ? VisualDensity.standard : VisualDensity.compact,
            ),
        ],
      ),
    );
  }

  Widget _buildAddButton(
    BuildContext context,
    List<({RightPanelTabKind kind, IconData icon, RightPanelTab tab})> menuItems,
    ThemeData theme,
    AppLocalizations l10n,
  ) {
    return PopupMenuButton<RightPanelTabKind>(
      key: const Key('right_panel_add_tab_btn'),
      tooltip: l10n.rightPanelAddTabTooltip,
      padding: EdgeInsets.zero,
      onSelected: (kind) {
        final match = menuItems.where((item) => item.kind == kind).firstOrNull;
        if (match != null) widget.controller.open(match.tab);
      },
      itemBuilder: (context) => [
        for (final item in menuItems)
          PopupMenuItem<RightPanelTabKind>(
            key: Key('right_panel_add_${item.kind.name}'),
            value: item.kind,
            child: Row(
              children: [
                Icon(item.icon, size: 18),
                const SizedBox(width: 8),
                Flexible(child: Text(widget.registry.labelFor(context, item.tab))),
              ],
            ),
          ),
      ],
      child: SizedBox(
        width: widget.minTargetSize,
        height: widget.minTargetSize,
        child: Icon(
          Symbols.add,
          size: widget.minTargetSize >= 48 ? 20 : 18,
          color: theme.colorScheme.onSurfaceVariant,
        ),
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
    final key = _tabKeys.putIfAbsent(tab, GlobalKey.new);
    final isTouch = widget.minTargetSize >= 48;
    // Label and close button are siblings so tapping the center of a short tab
    // always selects it while the close control keeps its own hit target.
    return Padding(
      key: key,
      padding: const EdgeInsetsDirectional.only(end: 2),
      child: Stack(
        alignment: Alignment.center,
        children: [
          Positioned.fill(
            child: Center(
              child: Container(
                height: widget.chipHeight,
                decoration: BoxDecoration(
                  color: isActive ? theme.colorScheme.surfaceContainerHighest : Colors.transparent,
                  borderRadius: BorderRadius.circular(6),
                ),
              ),
            ),
          ),
          Material(
            color: Colors.transparent,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                InkWell(
                  key: Key('right_panel_tab_${tab.id}'),
                  borderRadius: BorderRadius.circular(6),
                  onTap: () => widget.controller.activate(tab),
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      minWidth: widget.minTargetSize,
                      minHeight: widget.minTargetSize,
                      maxWidth: 180,
                    ),
                    child: Align(
                      alignment: AlignmentDirectional.centerStart,
                      widthFactor: 1,
                      child: Padding(
                        padding: const EdgeInsetsDirectional.only(start: 10, end: 2),
                        child: Text(
                          widget.registry.labelFor(context, tab),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.labelMedium?.copyWith(
                            color: isActive ? theme.colorScheme.onSurface : theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                IconButton(
                  key: Key('right_panel_tab_close_${tab.id}'),
                  tooltip: l10n.rightPanelCloseTabTooltip,
                  onPressed: () => widget.controller.close(tab),
                  icon: const Icon(Symbols.close, size: 14),
                  color: theme.colorScheme.onSurfaceVariant,
                  padding: EdgeInsets.zero,
                  constraints: BoxConstraints(
                    minWidth: widget.minTargetSize,
                    minHeight: widget.minTargetSize,
                  ),
                  style: IconButton.styleFrom(tapTargetSize: MaterialTapTargetSize.shrinkWrap),
                  visualDensity: isTouch ? VisualDensity.standard : VisualDensity.compact,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
