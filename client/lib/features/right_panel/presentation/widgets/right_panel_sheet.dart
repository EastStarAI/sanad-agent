import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:sanad_client/shared/widgets/workspace_glass_surface.dart';
import 'package:sanad_client/utils/app_platform.dart';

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
      // The default black scrim shows through the glass and greys it out in light
      // mode, where the muted tab labels then lose their contrast.
      modalBarrierColor: Theme.of(context).brightness == Brightness.light
          ? Theme.of(context).colorScheme.surface.withValues(alpha: 0.5)
          : null,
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
  static const double _chromeHeight = _handleHeight + minTargetSize;
  static const double _minBodyHeight = 120;
  static const List<double> _stops = <double>[0.0, lowerStop, 1.0];

  static bool isInSheet(BuildContext context) =>
      AppPlatform.isMobile || context.findAncestorWidgetOfExactType<RightPanelSheet>() != null;

  static void restoreScroll(BuildContext context, double savedOffset, ScrollController? controller) {
    if (savedOffset <= 0 || controller == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!context.mounted || controller.positions.length != 1) return;
      final pos = controller.position;
      if (pos.pixels == 0) pos.jumpTo(savedOffset.clamp(0.0, pos.maxScrollExtent));
    });
  }

  static Widget wrapNonScrollable(ScrollController? sheetController, Widget child) => sheetController == null
      ? child
      : CustomScrollView(controller: sheetController, slivers: [SliverFillRemaining(hasScrollBody: false, child: child)]);

  @override
  State<RightPanelSheet> createState() => _RightPanelSheetState();
}

class _RightPanelSheetState extends State<RightPanelSheet> {
  final DraggableScrollableController _sheetController = DraggableScrollableController();
  String? _checkedTabId;
  bool _needsFallbackScroll = false;

  @override
  void dispose() {
    _sheetController.dispose();
    super.dispose();
  }

  void _syncFallbackScroll(String? activeId, ScrollController scrollController) {
    if (_checkedTabId == activeId) return;
    _checkedTabId = activeId;
    _needsFallbackScroll = false;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _checkedTabId != activeId || scrollController.hasClients) return;
      setState(() => _needsFallbackScroll = true);
    });
  }

  void _dragSheet(double dy, double availableHeight) {
    if (availableHeight <= 0 || !_sheetController.isAttached) return;
    _sheetController.jumpTo((_sheetController.size - dy / availableHeight).clamp(0.0, 1.0));
  }

  void _snapSheet(double velocity) {
    if (!_sheetController.isAttached) return;
    final current = _sheetController.size;
    final target = velocity < -300
        ? RightPanelSheet._stops.firstWhere((s) => s > current + 0.001, orElse: () => 1.0)
        : velocity > 300
            ? RightPanelSheet._stops.lastWhere((s) => s < current - 0.001, orElse: () => 0.0)
            : RightPanelSheet._stops.reduce((a, b) => (a - current).abs() <= (b - current).abs() ? a : b);
    unawaited(_sheetController.animateTo(target, duration: const Duration(milliseconds: 180), curve: Curves.easeOut));
  }

  Widget _buildHeader(ThemeData theme, AppLocalizations l10n) => Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
            key: const Key('right_panel_drag_handle'),
            height: RightPanelSheet._handleHeight,
            child: Center(
              child: DecoratedBox(
                decoration: BoxDecoration(color: theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.4), borderRadius: BorderRadius.circular(2)),
                child: const SizedBox(width: 32, height: 4),
              ),
            ),
          ),
          RightPanelTabStrip(
            controller: widget.controller,
            registry: widget.registry,
            minTargetSize: RightPanelSheet.minTargetSize,
            height: RightPanelSheet.minTargetSize,
            chipHeight: RightPanelSheet.chipHeight,
            onClosePanel: widget.controller.dismiss,
            closeButtonKey: const Key('right_panel_sheet_close_btn'),
            closeTooltip: l10n.rightPanelCloseTooltip,
          ),
        ],
      );

  Widget _buildSheetContent(
    BuildContext context, {
    required bool bodyTooShort,
    required double availableHeight,
    required Widget header,
    required Widget body,
    required ScrollController scrollController,
  }) {
    if (bodyTooShort || _needsFallbackScroll || widget.controller.activeTab == null) {
      return CustomScrollView(
        controller: scrollController,
        slivers: [
          SliverToBoxAdapter(child: header),
          if (bodyTooShort)
            SliverToBoxAdapter(child: SizedBox(height: RightPanelSheet._minBodyHeight, child: PrimaryScrollController.none(child: body)))
          else
            SliverFillRemaining(hasScrollBody: false, child: PrimaryScrollController.none(child: body)),
        ],
      );
    }
    return LayoutBuilder(
      builder: (context, sheetConstraints) {
        // Below this height the sheet is closing: clip the body, never squeeze it.
        final h = math.max(sheetConstraints.maxHeight, RightPanelSheet._chromeHeight + RightPanelSheet._minBodyHeight);
        return OverflowBox(
          alignment: Alignment.topCenter,
          minHeight: h,
          maxHeight: h,
          child: GestureDetector(
            behavior: HitTestBehavior.translucent,
            onVerticalDragUpdate: (d) => _dragSheet(d.delta.dy, availableHeight),
            onVerticalDragEnd: (d) => _snapSheet(d.primaryVelocity ?? 0),
            child: Column(children: [header, Expanded(child: PrimaryScrollController(controller: scrollController, child: body))]),
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = AppLocalizations.of(context)!;
    final controller = widget.controller;
    return AnimatedBuilder(
      animation: controller,
      builder: (context, _) {
        final active = controller.activeTab;
        return PopScope(
          // Back closes the active file tab only while another file tab remains; otherwise dismisses the sheet.
          canPop: !(controller.canCloseActiveFileTab && controller.hasAnotherFileTab),
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop) controller.closeActiveFileTab();
          },
          child: CallbackShortcuts(
            bindings: {const SingleActivator(LogicalKeyboardKey.escape): controller.dismiss},
            child: Focus(
              autofocus: true,
              child: Padding(
                padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    final availableHeight = constraints.maxHeight;
                    final bodyTooShort = availableHeight < RightPanelSheet._chromeHeight + RightPanelSheet._minBodyHeight;
                    final body = active == null
                        ? const SizedBox.shrink()
                        : KeyedSubtree(
                            key: ValueKey('right_panel_sheet_body_${active.kind.name}'),
                            child: widget.registry.build(context, active),
                          );
                    return DraggableScrollableSheet(
                      controller: _sheetController,
                      expand: false,
                      initialChildSize: RightPanelSheet.lowerStop,
                      minChildSize: 0.0,
                      maxChildSize: 1.0,
                      snap: true,
                      snapSizes: const <double>[RightPanelSheet.lowerStop, 1.0],
                      shouldCloseOnMinExtent: true,
                      builder: (context, scrollController) {
                        if (!bodyTooShort && active != null) _syncFallbackScroll(active.id, scrollController);
                        return WorkspaceGlassSurface(
                          key: const Key('right_panel_sheet'),
                          borderRadius: const BorderRadius.vertical(top: Radius.circular(16)),
                          child: Material(
                            // The shared glass paints the sheet; the Material
                            // only carries ink and text defaults over it.
                            type: MaterialType.transparency,
                            child: SafeArea(
                              top: false,
                              child: _buildSheetContent(
                                context,
                                bodyTooShort: bodyTooShort,
                                availableHeight: availableHeight,
                                header: _buildHeader(theme, l10n),
                                body: body,
                                scrollController: scrollController,
                              ),
                            ),
                          ),
                        );
                      },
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
