import 'package:flutter/material.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

import '../right_panel_controller.dart';
import '../right_panel_registry.dart';
import 'right_panel_tab_strip.dart';

/// The docked presentation of the right panel: one header, the tab strip and
/// the active tab's body, [width] wide.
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
                    SizedBox(
                      height: 36,
                      child: Padding(
                        padding: const EdgeInsetsDirectional.only(start: 12, end: 4),
                        child: Row(
                          children: [
                            Expanded(
                              child: Text(
                                l10n.rightPanelTitle,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.labelSmall?.copyWith(
                                  color: theme.colorScheme.onSurfaceVariant,
                                ),
                              ),
                            ),
                            IconButton(
                              key: const Key('right_panel_close_btn'),
                              tooltip: l10n.rightPanelCloseTooltip,
                              onPressed: controller.dismiss,
                              icon: const Icon(Symbols.close, size: 16),
                              color: theme.colorScheme.onSurfaceVariant,
                              padding: EdgeInsets.zero,
                              constraints: const BoxConstraints(
                                minWidth: 32,
                                minHeight: 32,
                              ),
                              visualDensity: VisualDensity.compact,
                            ),
                          ],
                        ),
                      ),
                    ),
                    RightPanelTabStrip(controller: controller, registry: registry),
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
