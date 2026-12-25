import 'package:flutter/material.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/sidebar/sidebar_composition.dart';
import 'package:sanad_client/shared/widgets/workspace_glass_surface.dart';
import 'package:sanad_client/utils/app_platform.dart';

import '../right_panel_controller.dart';
import '../right_panel_registry.dart';
import 'right_panel_tab_strip.dart';
import 'right_panel_toggle_button.dart';

/// The docked presentation of the right panel: one tab row centred on the
/// sidebar's top row and the active tab's body, [width] wide, on the sidebar's
/// glass surface.
class RightPanelHost extends StatelessWidget {
  final RightPanelController controller;
  final RightPanelTabRegistry registry;
  final double width;

  /// The leading divider affordance, absent when the dock is not resizable.
  final Widget? resizeHandle;

  /// Whether the active tab body is built. The dock clears this while closed
  /// or while the sheet owns the presentation, so a hidden tab never loads.
  final bool showBody;

  const RightPanelHost({
    super.key,
    required this.controller,
    required this.registry,
    required this.width,
    this.resizeHandle,
    this.showBody = true,
  });

  /// The tab row's height: twice the sidebar top row's centre, so the toggle,
  /// the tabs, and the plus share that row's vertical centre.
  static double headerHeight(bool isMacOS) => SidebarBreakpoints.topRowCenter(isMacOS) * 2;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isRtl = Directionality.of(context) == TextDirection.rtl;
    // The fixed toggle stands above this header at the window's end edge, and
    // on macOS in RTL the native window buttons share that same physical edge:
    // keep the tab row clear of both.
    final headerEndReserve =
        RightPanelToggleButton.edgeInset(isRtl: isRtl, isMacOS: AppPlatform.isMacOS) +
        RightPanelToggleButton.targetSize +
        RightPanelToggleButton.edgeGap;

    return AnimatedBuilder(
      animation: controller,
      builder: (context, _) {
        final active = controller.activeTab;
        return SizedBox(
          key: const Key('right_panel_dock'),
          width: width,
          child: WorkspaceGlassSurface(
            border: BorderDirectional(
              start: BorderSide(color: theme.colorScheme.outline.withValues(alpha: 0.25)),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (resizeHandle != null) resizeHandle!,
                Expanded(
                  child: Column(
                    children: [
                      Padding(
                        padding: EdgeInsets.only(
                          left: isRtl ? headerEndReserve : 0,
                          right: isRtl ? 0 : headerEndReserve,
                        ),
                        child: RightPanelTabStrip(
                          controller: controller,
                          registry: registry,
                          minTargetSize: 32,
                          height: headerHeight(AppPlatform.isMacOS),
                          chipHeight: 28,
                        ),
                      ),
                      Expanded(
                        child: active == null || !showBody
                            ? const SizedBox.shrink()
                            : KeyedSubtree(
                                key: ValueKey('right_panel_body_${active.kind.name}'),
                                child: registry.build(context, active),
                              ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
