import 'package:flutter/material.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

import '../right_panel_controller.dart';
import '../right_panel_registry.dart';
import 'right_panel_tab_strip.dart';

/// The docked presentation of the right panel: one 36 px tab row and the
/// active tab's body, [width] wide.
class RightPanelHost extends StatelessWidget {
  final RightPanelController controller;
  final RightPanelTabRegistry registry;
  final double width;

  /// The leading divider affordance, absent when the dock is not resizable.
  final Widget? resizeHandle;

  const RightPanelHost({
    super.key,
    required this.controller,
    required this.registry,
    required this.width,
    this.resizeHandle,
  });

  static const double headerHeight = 36;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = AppLocalizations.of(context)!;

    return AnimatedBuilder(
      animation: controller,
      builder: (context, _) {
        final active = controller.activeTab;
        return Container(
          key: const Key('right_panel_dock'),
          width: width,
          decoration: BoxDecoration(
            color: theme.colorScheme.surface,
            border: BorderDirectional(
              start: BorderSide(
                color: theme.colorScheme.outline.withValues(alpha: 0.24),
              ),
            ),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (resizeHandle != null) resizeHandle!,
              Expanded(
                child: Column(
                  children: [
                    RightPanelTabStrip(
                      controller: controller,
                      registry: registry,
                      minTargetSize: 32,
                      height: headerHeight,
                      chipHeight: 28,
                      onClosePanel: controller.dismiss,
                      closeButtonKey: const Key('right_panel_close_btn'),
                      closeTooltip: l10n.rightPanelCloseTooltip,
                    ),
                    Expanded(
                      child: active == null
                          ? const SizedBox.shrink()
                          : KeyedSubtree(
                              key: ValueKey('right_panel_body_${active.id}'),
                              child: registry.build(context, active),
                            ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}
