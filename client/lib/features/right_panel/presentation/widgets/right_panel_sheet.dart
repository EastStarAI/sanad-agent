import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

import '../right_panel_controller.dart';
import '../right_panel_registry.dart';
import 'right_panel_tab_strip.dart';

/// Wraps the sheet route content with the scopes of the surface that opened
/// it: a route is not a descendant of the pushing widget, so providers of the
/// conversation would otherwise be lost.
typedef RightPanelSheetScope = Widget Function(BuildContext context, Widget child);

/// Owns the modal sheet route of one right panel controller.
///
/// The sheet is a presentation only: a route is pushed while [enabled] and the
/// panel is open, and removed - without clearing tabs - when the panel closes,
/// is dismissed, or the docked presentation takes over. [child] is the
/// workspace the sheet opens over; it is never replaced.
class RightPanelSheetHost extends StatefulWidget {
  final RightPanelController controller;
  final RightPanelTabRegistry registry;
  final bool enabled;
  final RightPanelSheetScope? sheetScope;
  final Widget child;

  const RightPanelSheetHost({
    super.key,
    required this.controller,
    required this.registry,
    required this.enabled,
    this.sheetScope,
    required this.child,
  });

  @override
  State<RightPanelSheetHost> createState() => _RightPanelSheetHostState();
}

class _RightPanelSheetHostState extends State<RightPanelSheetHost> {
  ModalBottomSheetRoute<void>? _route;
  NavigatorState? _navigator;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_sync);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _navigator = Navigator.of(context);
    _scheduleSync();
  }

  @override
  void didUpdateWidget(covariant RightPanelSheetHost oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_sync);
      widget.controller.addListener(_sync);
    }
    _scheduleSync();
  }

  @override
  void dispose() {
    widget.controller.removeListener(_sync);
    _removeSheet();
    super.dispose();
  }

  void _scheduleSync() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _sync();
    });
  }

  void _sync() {
    if (!mounted) return;
    if (!widget.enabled || !widget.controller.isOpen) {
      _removeSheet();
      return;
    }
    _showSheet();
  }

  void _showSheet() {
    final navigator = _navigator;
    if (_route != null || navigator == null) return;
    final sheet = RightPanelSheet(
      controller: widget.controller,
      registry: widget.registry,
    );
    final content = widget.sheetScope?.call(context, sheet) ?? sheet;
    final route = ModalBottomSheetRoute<void>(
      builder: (context) => content,
      capturedThemes: InheritedTheme.capture(from: context, to: navigator.context),
      isScrollControlled: true,
      enableDrag: false,
      showDragHandle: false,
      useSafeArea: true,
      backgroundColor: Colors.transparent,
      barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
    );
    _route = route;
    unawaited(
      navigator.push(route).then((_) {
        if (!mounted) return;
        if (!identical(_route, route)) return;
        _route = null;
        if (widget.controller.isOpen) widget.controller.dismiss();
      }),
    );
  }

  void _removeSheet() {
    final route = _route;
    if (route == null) return;
    _route = null;
    final navigator = route.navigator;
    if (navigator == null || !route.isActive) return;
    scheduleMicrotask(() {
      if (navigator.mounted && route.isActive) navigator.removeRoute(route);
    });
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// The phone and narrow-width presentation: a two-stop modal sheet
/// (`2/3` and full height below the status bar) holding the same compact tab
/// row and tab bodies as the docked host.
class RightPanelSheet extends StatefulWidget {
  final RightPanelController controller;
  final RightPanelTabRegistry registry;

  const RightPanelSheet({
    super.key,
    required this.controller,
    required this.registry,
  });

  /// Tap targets inside the sheet stay touch sized.
  static const double minTargetSize = 48;

  /// Visual height of the tab chip inside the 48 px touch row.
  static const double chipHeight = 34;

  /// Lower fixed stop as a fraction of the available height.
  static const double lowerStop = 2 / 3;

  static const double _handleHeight = 16;
  static const double _minBodyHeight = 120;
  static const double _shortHeightThreshold = 360;

  @override
  State<RightPanelSheet> createState() => _RightPanelSheetState();
}

class _RightPanelSheetState extends State<RightPanelSheet> {
  final DraggableScrollableController _sheetController = DraggableScrollableController();

  @override
  void dispose() {
    _sheetController.dispose();
    super.dispose();
  }

  /// Forwards downward overscroll from a controller-backed inner list at its
  /// top edge to the sheet, because separate ScrollControllers do not chain
  /// inside SliverFillRemaining.
  bool _handleBodyScroll(ScrollNotification notification, double availableHeight, double lowerStop) {
    if (notification.depth == 0 ||
        notification.metrics.axis != Axis.vertical ||
        availableHeight <= 0 ||
        !_sheetController.isAttached) {
      return false;
    }
    if (notification is OverscrollNotification && notification.overscroll < 0) {
      final delta = notification.overscroll / availableHeight;
      final next = (_sheetController.size + delta).clamp(0.0, 1.0);
      _sheetController.jumpTo(next);
      return false;
    }
    if (notification is ScrollEndNotification) {
      final current = _sheetController.size;
      if (current == 0.0 || current == lowerStop || current == 1.0) return false;
      final stops = lowerStop == 1.0 ? const [0.0, 1.0] : [0.0, lowerStop, 1.0];
      var target = stops.first;
      for (final stop in stops) {
        if ((stop - current).abs() < (target - current).abs()) target = stop;
      }
      unawaited(
        _sheetController.animateTo(
          target,
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOut,
        ),
      );
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = AppLocalizations.of(context)!;
    final keyboardInset = MediaQuery.viewInsetsOf(context).bottom;
    final controller = widget.controller;
    final registry = widget.registry;

    return AnimatedBuilder(
      animation: controller,
      builder: (context, _) {
        final active = controller.activeTab;
        return PopScope(
          // Back closes the active file tab only while another file tab
          // remains; otherwise it dismisses the sheet, never the conversation.
          canPop: !(controller.canCloseActiveFileTab && controller.hasAnotherFileTab),
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop) controller.closeActiveFileTab();
          },
          child: CallbackShortcuts(
            bindings: <ShortcutActivator, VoidCallback>{
              const SingleActivator(LogicalKeyboardKey.escape): controller.dismiss,
            },
            child: Focus(
              autofocus: true,
              child: Padding(
                padding: EdgeInsets.only(bottom: keyboardInset),
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    final availableHeight = constraints.maxHeight;
                    final isShort = availableHeight <= RightPanelSheet._shortHeightThreshold;
                    final lowerStop = isShort ? 1.0 : RightPanelSheet.lowerStop;
                    final snapSizes = isShort
                        ? const <double>[1.0]
                        : const <double>[RightPanelSheet.lowerStop, 1.0];
                    const chromeHeight = RightPanelSheet._handleHeight + RightPanelSheet.minTargetSize;
                    final bodyTooShort = availableHeight < chromeHeight + RightPanelSheet._minBodyHeight;
                    final body = active == null
                        ? const SizedBox.shrink()
                        : KeyedSubtree(
                            key: ValueKey('right_panel_sheet_body_${active.id}'),
                            child: registry.build(context, active),
                          );
                    return DraggableScrollableSheet(
                      controller: _sheetController,
                      expand: false,
                      initialChildSize: lowerStop,
                      minChildSize: 0.0,
                      maxChildSize: 1.0,
                      snap: true,
                      snapSizes: snapSizes,
                      shouldCloseOnMinExtent: true,
                      builder: (context, scrollController) => Material(
                        key: const Key('right_panel_sheet'),
                        color: theme.colorScheme.surface,
                        borderRadius: const BorderRadius.vertical(top: Radius.circular(16)),
                        clipBehavior: Clip.antiAlias,
                        child: SafeArea(
                          top: false,
                          child: NotificationListener<ScrollNotification>(
                            onNotification: (n) => _handleBodyScroll(n, availableHeight, lowerStop),
                            child: CustomScrollView(
                              controller: scrollController,
                              physics: const ClampingScrollPhysics(),
                              slivers: [
                                SliverPersistentHeader(
                                  pinned: true,
                                  delegate: _SheetChromeDelegate(
                                    height: chromeHeight,
                                    color: theme.colorScheme.surface,
                                    child: Column(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        SizedBox(
                                          key: const Key('right_panel_drag_handle'),
                                          height: RightPanelSheet._handleHeight,
                                          child: Center(
                                            child: Container(
                                              width: 32,
                                              height: 4,
                                              decoration: BoxDecoration(
                                                color: theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.4),
                                                borderRadius: BorderRadius.circular(2),
                                              ),
                                            ),
                                          ),
                                        ),
                                        RightPanelTabStrip(
                                          controller: controller,
                                          registry: registry,
                                          minTargetSize: RightPanelSheet.minTargetSize,
                                          height: RightPanelSheet.minTargetSize,
                                          chipHeight: RightPanelSheet.chipHeight,
                                          onClosePanel: controller.dismiss,
                                          closeButtonKey: const Key('right_panel_sheet_close_btn'),
                                          closeTooltip: l10n.rightPanelCloseTooltip,
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                                if (bodyTooShort)
                                  SliverToBoxAdapter(
                                    child: SizedBox(
                                      height: RightPanelSheet._minBodyHeight,
                                      child: PrimaryScrollController.none(child: body),
                                    ),
                                  )
                                else
                                  SliverFillRemaining(
                                    hasScrollBody: true,
                                    child: PrimaryScrollController.none(child: body),
                                  ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

class _SheetChromeDelegate extends SliverPersistentHeaderDelegate {
  const _SheetChromeDelegate({
    required this.height,
    required this.color,
    required this.child,
  });

  final double height;
  final Color color;
  final Widget child;

  @override
  double get minExtent => height;

  @override
  double get maxExtent => height;

  @override
  Widget build(BuildContext context, double shrinkOffset, bool overlapsContent) =>
      ColoredBox(color: color, child: child);

  @override
  bool shouldRebuild(covariant _SheetChromeDelegate oldDelegate) =>
      oldDelegate.height != height || oldDelegate.color != color || oldDelegate.child != child;
}
