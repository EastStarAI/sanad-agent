import 'package:flutter/material.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/sidebar/sidebar_composition.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

import '../../domain/right_panel_tab.dart';
import '../right_panel_controller.dart';

/// The one button that opens and closes the right panel.
///
/// The workspace fixes it at the logical end of the window, so it never moves
/// between the open and closed states, and it replaces both the conversation
/// app bar action and the docked panel's own close button. Its glyph, size and
/// edge insets follow the sidebar's toggle.
class RightPanelToggleButton extends StatelessWidget {
  const RightPanelToggleButton({super.key, required this.controller});

  static const Key buttonKey = Key('right_panel_toggle_btn');

  /// The sidebar toggle's target and icon size.
  static const double targetSize = SidebarBreakpoints.topRowButtonSize;
  static const double iconSize = SidebarBreakpoints.topRowIconSize;

  /// Breathing room between the toggle and the header content beside it.
  static const double edgeGap = 8;

  /// Physical inset from the window edge the toggle is anchored at. The macOS
  /// window buttons sit on the physical left, so that side reserves the same
  /// inset as the sidebar row while the other side keeps the plain edge inset.
  static double edgeInset({required bool isRtl, required bool isMacOS}) =>
      isRtl ? SidebarBreakpoints.topRowTrafficLightInset(isMacOS) : SidebarBreakpoints.topRowPlainInset;

  final RightPanelController controller;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = AppLocalizations.of(context)!;
    final isRtl = Directionality.of(context) == TextDirection.rtl;

    return AnimatedBuilder(
      animation: controller,
      builder: (context, _) {
        final isOpen = controller.isOpen;
        // Same dock glyph family as the sidebar's toggle: it points at the end
        // edge while the panel is docked there and at the window otherwise.
        final glyph = isRtl
            ? (isOpen ? Symbols.dock_to_left : Symbols.dock_to_right)
            : (isOpen ? Symbols.dock_to_right : Symbols.dock_to_left);
        return IconButton(
          key: buttonKey,
          tooltip: isOpen ? l10n.rightPanelCloseTooltip : l10n.rightPanelOpenTooltip,
          onPressed: () {
            if (isOpen) {
              controller.dismiss();
            } else if (controller.tabs.isEmpty) {
              controller.open(const RightPanelTab.conversationDetails());
              controller.open(const RightPanelTab.files());
              controller.activate(const RightPanelTab.conversationDetails());
            } else {
              controller.open(const RightPanelTab.conversationDetails());
            }
          },
          icon: Icon(
            glyph,
            size: iconSize,
            color: isOpen ? theme.colorScheme.primary : theme.colorScheme.onSurface.withValues(alpha: 0.6),
          ),
          padding: EdgeInsets.zero,
          constraints: const BoxConstraints(
            minWidth: targetSize,
            minHeight: targetSize,
            maxWidth: targetSize,
            maxHeight: targetSize,
          ),
          style: IconButton.styleFrom(tapTargetSize: MaterialTapTargetSize.shrinkWrap),
          visualDensity: VisualDensity.compact,
        );
      },
    );
  }
}
