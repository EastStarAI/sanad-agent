import 'package:flutter/material.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:sanad_client/shared/widgets/file_extension_icon.dart';

import '../../domain/right_panel_tab.dart';
import '../right_panel_controller.dart';
import '../right_panel_registry.dart';

/// Compact single header row shared by the docked host and the phone sheet:
/// horizontally scrollable tabs, then the registry-driven plus menu right
/// after the last tab, and an optional fixed panel close button at the end.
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
          // Keep the tabs and plus together at the start and leave the sheet
          // close button at the far end. Only the tabs shrink and scroll.
          Expanded(
            child: Row(
              children: [
                Flexible(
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
                if (menuItems.isNotEmpty) _buildAddButton(menuItems, theme, l10n),
              ],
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
    List<({RightPanelTabKind kind, IconData icon, RightPanelTab tab})> menuItems,
    ThemeData theme,
    AppLocalizations l10n,
  ) {
    return PopupMenuButton<RightPanelTab>(
      key: const Key('right_panel_add_tab_btn'),
      tooltip: l10n.rightPanelAddTabTooltip,
      padding: EdgeInsets.zero,
      onSelected: widget.controller.open,
      itemBuilder: (context) => [
        for (final item in menuItems)
          PopupMenuItem<RightPanelTab>(
            key: Key('right_panel_add_${item.kind.name}'),
            value: item.tab,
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
    return Padding(
      key: key,
      padding: const EdgeInsetsDirectional.only(end: 2),
      child: _RightPanelTabPill(
        tab: tab,
        isActive: isActive,
        minTargetSize: widget.minTargetSize,
        chipHeight: widget.chipHeight,
        label: widget.registry.labelFor(context, tab),
        closeTooltip: l10n.rightPanelCloseTabTooltip,
        onTap: () => widget.controller.activate(tab),
        onClose: () => widget.controller.close(tab),
      ),
    );
  }
}

/// One tab: its visible pill and the two controls over it.
///
/// The pill is the only surface that paints hover and press feedback; the
/// controls report their state and paint no ink of their own, so a tab's
/// feedback can never spill outside the shape the user sees.
class _RightPanelTabPill extends StatefulWidget {
  const _RightPanelTabPill({
    required this.tab,
    required this.isActive,
    required this.minTargetSize,
    required this.chipHeight,
    required this.label,
    required this.closeTooltip,
    required this.onTap,
    required this.onClose,
  });

  final RightPanelTab tab;
  final bool isActive;
  final double minTargetSize;
  final double chipHeight;
  final String label;
  final String closeTooltip;
  final VoidCallback onTap;
  final VoidCallback onClose;

  @override
  State<_RightPanelTabPill> createState() => _RightPanelTabPillState();
}

class _RightPanelTabPillState extends State<_RightPanelTabPill> {
  bool _hovered = false;
  bool _pressed = false;

  Color _fill(ColorScheme scheme) {
    if (widget.isActive) return scheme.surfaceContainerHighest;
    if (_pressed) return scheme.onSurface.withValues(alpha: 0.12);
    if (_hovered) return scheme.onSurface.withValues(alpha: 0.06);
    return Colors.transparent;
  }

  void _setHovered(bool hovered) {
    if (_hovered == hovered) return;
    setState(() {
      _hovered = hovered;
      if (!hovered) _pressed = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final isTouch = widget.minTargetSize >= 48;
    // Label and close button are siblings so tapping the center of a short tab
    // always selects it while the close control keeps its own hit target.
    return MouseRegion(
      onEnter: (_) => _setHovered(true),
      onExit: (_) => _setHovered(false),
      child: Stack(
        alignment: Alignment.center,
        children: [
          Positioned.fill(
            child: Center(
              child: AnimatedContainer(
                key: Key('right_panel_tab_pill_${widget.tab.id}'),
                duration: const Duration(milliseconds: 120),
                height: widget.chipHeight,
                decoration: BoxDecoration(
                  color: _fill(scheme),
                  borderRadius: BorderRadius.circular(6),
                ),
              ),
            ),
          ),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              InkWell(
                key: Key('right_panel_tab_${widget.tab.id}'),
                borderRadius: BorderRadius.circular(6),
                onTap: widget.onTap,
                onHighlightChanged: (pressed) => setState(() => _pressed = pressed),
                hoverColor: Colors.transparent,
                highlightColor: Colors.transparent,
                focusColor: Colors.transparent,
                splashFactory: NoSplash.splashFactory,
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
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (widget.tab.filePath != null) ...[
                            FileExtensionIcon(fileName: widget.label, size: 14),
                            const SizedBox(width: 4),
                          ],
                          Flexible(
                            child: Text(
                              widget.label,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.labelMedium?.copyWith(
                                color: widget.isActive ? scheme.onSurface : scheme.onSurfaceVariant,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              IconButton(
                key: Key('right_panel_tab_close_${widget.tab.id}'),
                tooltip: widget.closeTooltip,
                onPressed: widget.onClose,
                icon: const Icon(Symbols.close, size: 14),
                color: scheme.onSurfaceVariant,
                padding: EdgeInsets.zero,
                constraints: BoxConstraints(
                  minWidth: widget.minTargetSize,
                  minHeight: widget.minTargetSize,
                ),
                style: IconButton.styleFrom(
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  hoverColor: Colors.transparent,
                  highlightColor: Colors.transparent,
                  focusColor: Colors.transparent,
                  overlayColor: Colors.transparent,
                  splashFactory: NoSplash.splashFactory,
                ),
                visualDensity: isTouch ? VisualDensity.standard : VisualDensity.compact,
              ),
            ],
          ),
        ],
      ),
    );
  }
}
