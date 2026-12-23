import 'package:flutter/material.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

import '../../domain/right_panel_tab.dart';
import '../right_panel_controller.dart';

/// The conversation app bar action that opens and closes the right panel.
class RightPanelAppBarAction extends StatelessWidget {
  final RightPanelController controller;

  const RightPanelAppBarAction({super.key, required this.controller});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = AppLocalizations.of(context)!;

    return AnimatedBuilder(
      animation: controller,
      builder: (context, _) {
        final isOpen = controller.isOpen;
        return IconButton(
          key: const Key('right_panel_open_btn'),
          tooltip: l10n.rightPanelOpenTooltip,
          onPressed: () {
            if (isOpen) {
              controller.dismiss();
            } else {
              if (controller.tabs.isEmpty) {
                controller.open(const RightPanelTab.conversationDetails());
                controller.open(const RightPanelTab.files());
                controller.activate(const RightPanelTab.conversationDetails());
              } else {
                controller.open(const RightPanelTab.conversationDetails());
              }
            }
          },
          icon: Transform.flip(
            // The panel lives at the logical end, so its glyph mirrors.
            flipX: Directionality.of(context) == TextDirection.rtl,
            child: Icon(isOpen ? Symbols.right_panel_close : Symbols.right_panel_open, size: 18),
          ),
          color: isOpen ? theme.colorScheme.primary : theme.colorScheme.onSurface.withValues(alpha: 0.6),
          padding: EdgeInsets.zero,
          constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
          visualDensity: VisualDensity.compact,
        );
      },
    );
  }
}
