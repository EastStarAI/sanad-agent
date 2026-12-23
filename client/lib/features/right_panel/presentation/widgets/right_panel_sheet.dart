import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:material_symbols_icons/symbols.dart';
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

  /// Route changes are illegal while the frame builds, so lifecycle-driven
  /// syncs wait for the frame to end; user-driven ones run immediately.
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
      showDragHandle: true,
      useSafeArea: true,
      backgroundColor: Colors.transparent,
      barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
    );
    _route = route;
    unawaited(
      navigator.push(route).then((_) {
        if (!mounted) return;
        // The host already removed or replaced this route: only a route that
        // is still its own can read the completion as a user dismissal.
        if (!identical(_route, route)) return;
        _route = null;
        // A user dismissal (swipe, barrier, Back) closes the intent but keeps
        // the tabs, and a dismissed sheet is never reopened by itself.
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
    // Route changes are illegal while the frame builds, so the removal runs
    // right after it; a microtask needs no extra frame to be scheduled.
    scheduleMicrotask(() {
      if (navigator.mounted && route.isActive) navigator.removeRoute(route);
    });
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// The phone and narrow-width presentation: a modal sheet holding the same
/// tab strip and tab bodies as the docked host.
class RightPanelSheet extends StatelessWidget {
  final RightPanelController controller;
  final RightPanelTabRegistry registry;

  const RightPanelSheet({
    super.key,
    required this.controller,
    required this.registry,
  });

  /// Tap targets inside the sheet stay touch sized.
  static const double minTargetSize = 48;

  /// The smallest body the sheet keeps before the whole content becomes
  /// scrollable instead of shrinking the body to zero.
  static const double _minBodyHeight = 120;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = AppLocalizations.of(context)!;
    final keyboardInset = MediaQuery.viewInsetsOf(context).bottom;
    final screenHeight = MediaQuery.sizeOf(context).height;

    return AnimatedBuilder(
      animation: controller,
      builder: (context, _) {
        final active = controller.activeTab;
        final maxHeight = screenHeight * (controller.canCloseActiveFileTab ? 1.0 : 0.76);
        return PopScope(
          // Back closes the active file tab only while another file tab
          // remains; otherwise it dismisses the sheet, never the conversation.
          canPop: !(controller.canCloseActiveFileTab && controller.hasAnotherFileTab),
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop) controller.closeActiveFileTab();
          },
          child: CallbackShortcuts(
            bindings: <ShortcutActivator, VoidCallback>{
              // maybePop would be intercepted by Back's PopScope and close a
              // file tab; Escape always dismisses the sheet.
              const SingleActivator(LogicalKeyboardKey.escape): controller.dismiss,
            },
            child: Focus(
              autofocus: true,
              child: Padding(
                padding: EdgeInsets.only(bottom: keyboardInset),
                child: ConstrainedBox(
                  constraints: BoxConstraints(maxHeight: maxHeight),
                  child: Material(
                    key: const Key('right_panel_sheet'),
                    color: theme.colorScheme.surface,
                    borderRadius: const BorderRadius.vertical(
                      top: Radius.circular(16),
                    ),
                    clipBehavior: Clip.antiAlias,
                    child: SafeArea(
                      top: false,
                      child: LayoutBuilder(
                        builder: (context, constraints) {
                          // Less height than the fixed chrome plus a usable
                          // body: scroll the whole content instead of
                          // overflowing, so every control stays reachable and
                          // keeps its touch target.
                          final needsScroll = constraints.maxHeight < minTargetSize * 2 + _minBodyHeight;
                          final body = active == null
                              ? const SizedBox.shrink()
                              : KeyedSubtree(
                                  key: ValueKey('right_panel_sheet_body_${active.id}'),
                                  child: registry.build(context, active),
                                );
                          final column = Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Padding(
                                padding: const EdgeInsetsDirectional.only(
                                  start: 4,
                                  end: 4,
                                ),
                                child: Row(
                                  children: [
                                    if (controller.canCloseActiveFileTab)
                                      IconButton(
                                        key: const Key('right_panel_chevron_btn'),
                                        tooltip: l10n.rightPanelBackTooltip,
                                        onPressed: controller.closeActiveFileTab,
                                        icon: Transform.flip(
                                          flipX: Directionality.of(context) == TextDirection.rtl,
                                          child: const Icon(Symbols.chevron_left, size: 20),
                                        ),
                                        color: theme.colorScheme.onSurfaceVariant,
                                        constraints: const BoxConstraints(
                                          minWidth: minTargetSize,
                                          minHeight: minTargetSize,
                                        ),
                                      ),
                                    Expanded(
                                      child: Padding(
                                        padding: const EdgeInsetsDirectional.only(
                                          start: 8,
                                        ),
                                        child: Text(
                                          l10n.rightPanelTitle,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: theme.textTheme.labelSmall?.copyWith(
                                            color: theme.colorScheme.onSurfaceVariant,
                                          ),
                                        ),
                                      ),
                                    ),
                                    IconButton(
                                      key: const Key('right_panel_sheet_close_btn'),
                                      tooltip: l10n.rightPanelCloseTooltip,
                                      onPressed: controller.dismiss,
                                      icon: const Icon(Symbols.close, size: 20),
                                      color: theme.colorScheme.onSurfaceVariant,
                                      constraints: const BoxConstraints(
                                        minWidth: minTargetSize,
                                        minHeight: minTargetSize,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              RightPanelTabStrip(
                                controller: controller,
                                registry: registry,
                                minTargetSize: minTargetSize,
                              ),
                              if (needsScroll) SizedBox(height: _minBodyHeight, child: body) else Flexible(child: body),
                            ],
                          );
                          return needsScroll ? SingleChildScrollView(child: column) : column;
                        },
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
