import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:sanad_client/shared/widgets/app_menu_core.dart';
import 'package:sanad_client/shared/widgets/app_menu_panel.dart';

class _AboveAnchorPlacement {
  const _AboveAnchorPlacement({required this.position, required this.maxHeight});

  final RelativeRect position;
  final double maxHeight;
}

/// Where a menu that opens above its anchor sits horizontally.
enum AppMenuAlign {
  /// Centered on the anchor box.
  center,

  /// Leading edge aligned with the button's leading edge.
  buttonStart,

  /// Leading edge aligned with the button's leading edge, moved only as far
  /// as needed to stay [AppMenuMetrics.composerStartInset] inside the anchor
  /// box (the composer surface filling the chat column), so the menu never
  /// crosses into a sidebar or panel beside the column. When the anchor is
  /// narrower than the menu plus both insets, the screen margin bounds it.
  /// When the anchor fills the screen (a phone or a narrow window, where the
  /// button sits behind the row's leading controls), the menu keeps the
  /// approved placement [AppMenuMetrics.composerStartInset] from the screen
  /// start edge instead.
  buttonStartInAnchor,
}

/// The one small-menu button: a [PopupMenuButton] that shows the shared glass
/// menu on the framework's menu route.
///
/// With [openAboveAnchorKey], the menu opens above that anchor box (or above
/// the button itself with [openAboveSelf]) with [openAboveGap] between them,
/// fits the space above it and scrolls, so it never covers the anchor and
/// never leaves the screen. [scope] names what the menu was opened for: when
/// it changes the menu closes without a selection.
class AppMenuButton<T> extends PopupMenuButton<T> {
  AppMenuButton({
    super.key,
    required AppMenuBuilder<T> menuBuilder,
    this.scope,
    this.openAboveAnchorKey,
    this.openAboveSelf = false,
    this.openAboveGap = AppMenuMetrics.aboveAnchorGap,
    this.openAboveAlign = AppMenuAlign.center,
    super.tooltip,
    super.enabled,
    super.onSelected,
    super.onCanceled,
    super.onOpened,
    super.child,
    super.icon,
    super.iconColor,
    super.iconSize,
    super.padding,
    super.style,
    super.position,
    super.offset,
    super.constraints,
    super.enableFeedback,
    super.splashRadius,
    super.borderRadius,
    super.requestFocus,
    super.useRootNavigator,
    super.routeSettings,
    super.popUpAnimationStyle,
  }) : menuBuilder = menuBuilder,
       super(
         color: Colors.transparent,
         elevation: 0,
         shadowColor: Colors.transparent,
         surfaceTintColor: Colors.transparent,
         menuPadding: EdgeInsets.zero,
         clipBehavior: Clip.none,
         shape: AppMenuMetrics.shape,
         itemBuilder: (context) => <PopupMenuEntry<T>>[
           AppMenuPanelEntry<T>(menu: menuBuilder(context)),
         ],
       );

  final AppMenuBuilder<T> menuBuilder;

  /// What this menu belongs to (session, workspace, device): changing it
  /// closes the open menu.
  final Object? scope;

  /// Box the menu opens above; `null` keeps the framework button placement.
  final GlobalKey? openAboveAnchorKey;

  /// Open above the button itself (for a menu that belongs over a bottom bar).
  final bool openAboveSelf;

  /// Gap kept between the menu and the box it opens above.
  final double openAboveGap;

  /// Horizontal alignment of an anchored menu.
  final AppMenuAlign openAboveAlign;

  @override
  PopupMenuButtonState<T> createState() => _AppMenuButtonState<T>();
}

class _AppMenuButtonState<T> extends PopupMenuButtonState<T> {
  @override
  AppMenuButton<T> get widget => super.widget as AppMenuButton<T>;

  bool _isMenuExpanded = false;
  RelativeRect? _lastPosition;
  PopupMenuThemeData _popupMenuTheme = const PopupMenuThemeData();
  RenderBox? _cachedButtonRenderBox;
  RenderBox? _cachedOverlayRenderBox;
  ModalRoute<T>? _openRoute;
  PopupMenuItemSelected<T>? _openOnSelected;
  Rect? _placedAnchorRect;
  int _openGeneration = 0;
  int _watchGeneration = 0;
  bool _watching = false;

  @override
  void dispose() {
    _stopAnchorWatcher();
    final route = _openRoute;
    _openRoute = null;
    _openOnSelected = null;
    _openGeneration++;
    if (route != null) {
      // Disposal can happen while the navigator is building another route.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (route.isActive) route.navigator?.removeRoute(route);
      });
    }
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant AppMenuButton<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_isMenuExpanded && oldWidget.scope != widget.scope) {
      _dismissOpenMenu();
    }
  }

  /// Closes the menu without a selection: the target it belonged to changed.
  void _dismissOpenMenu() {
    final route = _openRoute;
    _stopAnchorWatcher();
    _openRoute = null;
    _openOnSelected = null;
    _placedAnchorRect = null;
    _openGeneration++;
    _isMenuExpanded = false;
    if (route != null && route.isActive) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (route.isActive) route.navigator?.removeRoute(route);
      });
    }
  }

  void _startAnchorWatcher() {
    if (_watching) return;
    _watching = true;
    final generation = _watchGeneration;
    void watch(Duration _) {
      if (!mounted || generation != _watchGeneration || !_watching) return;
      final route = _openRoute;
      if (route == null || !route.isActive) return;
      final rect = _anchorRect();
      if (rect != null && rect != _placedAnchorRect) {
        // The anchor laid out after the route last positioned itself: rebuild
        // the route on the next frame so the menu follows the real layout.
        // ignore: invalid_use_of_protected_member
        route.changedExternalState();
      }
      SchedulerBinding.instance.addPostFrameCallback(watch);
    }

    SchedulerBinding.instance.addPostFrameCallback(watch);
  }

  void _stopAnchorWatcher() {
    _watching = false;
    _watchGeneration++;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _updateCachedObjects();
  }

  void _updateCachedObjects() {
    if (!mounted) return;
    _popupMenuTheme = PopupMenuTheme.of(context);
    final buttonRenderObject = context.findRenderObject();
    if (buttonRenderObject is RenderBox) {
      _cachedButtonRenderBox = buttonRenderObject;
    }
    try {
      final navigator = Navigator.of(context, rootNavigator: widget.useRootNavigator);
      final overlayRenderObject = navigator.overlay?.context.findRenderObject();
      if (overlayRenderObject is RenderBox) {
        _cachedOverlayRenderBox = overlayRenderObject;
      }
    } catch (_) {
      _cachedButtonRenderBox = null;
      _cachedOverlayRenderBox = null;
    }
  }

  RelativeRect _getDefaultPosition(BoxConstraints constraints) =>
      _lastPosition ?? RelativeRect.fromSize(Rect.zero, constraints.biggest);

  /// The framework button placement: identical to [PopupMenuButton]'s own.
  RelativeRect _positionBuilder(BuildContext _, BoxConstraints constraints) {
    if (!mounted) return _getDefaultPosition(constraints);
    final button = _cachedButtonRenderBox;
    final overlay = _cachedOverlayRenderBox;
    if (button == null || overlay == null || !button.attached || !overlay.attached) {
      return _getDefaultPosition(constraints);
    }
    final popupMenuPosition = widget.position ?? _popupMenuTheme.position ?? PopupMenuPosition.over;
    late Offset offset;
    switch (popupMenuPosition) {
      case PopupMenuPosition.over:
        offset = widget.offset;
      case PopupMenuPosition.under:
        offset = Offset(0.0, button.size.height) + widget.offset;
        if (widget.child == null) {
          offset -= Offset(0.0, widget.padding.vertical / 2);
        }
    }
    final position = RelativeRect.fromRect(
      Rect.fromPoints(
        button.localToGlobal(offset, ancestor: overlay),
        button.localToGlobal(button.size.bottomRight(Offset.zero) + offset, ancestor: overlay),
      ),
      Offset.zero & overlay.size,
    );
    return _lastPosition = position;
  }

  double _screenCap(BuildContext context) {
    final media = MediaQuery.of(context);
    return math.max(
      0.0,
      media.size.height - 2 * AppMenuMetrics.screenMargin - media.padding.top - media.padding.bottom,
    );
  }

  Rect? _anchorRect() {
    final RenderBox? anchorBox = widget.openAboveSelf
        ? _cachedButtonRenderBox
        : widget.openAboveAnchorKey?.currentContext?.findRenderObject() as RenderBox?;
    final overlayBox = _cachedOverlayRenderBox;
    if (anchorBox == null || !anchorBox.attached || overlayBox == null || !overlayBox.attached) {
      return null;
    }
    return anchorBox.localToGlobal(Offset.zero, ancestor: overlayBox) & anchorBox.size;
  }

  _AboveAnchorPlacement? _aboveAnchorPlacement(AppMenu<T> menu) {
    final width = menu.width;
    if ((!widget.openAboveSelf && widget.openAboveAnchorKey == null) || width == null) return null;
    final overlayBox = _cachedOverlayRenderBox;
    final anchor = _anchorRect();
    if (anchor == null || overlayBox == null || !overlayBox.attached) return null;
    _placedAnchorRect = anchor;
    // Read the full screen padding from the button's context: the route's own
    // context has padding removed by `MediaQuery.removePadding`.
    final media = MediaQuery.of(context);
    final gap = widget.openAboveGap;
    final cap = math.max(0.0, anchor.top - gap - AppMenuMetrics.screenMargin - media.padding.top);
    final height = math.min(AppMenuMetrics.panelHeight(context, menu, width), cap);
    final top = anchor.top - gap - height;
    var minLeft = AppMenuMetrics.screenMargin + media.padding.left;
    var maxLeft = math.max(
      minLeft,
      overlayBox.size.width - AppMenuMetrics.screenMargin - media.padding.right - width,
    );
    final direction = Directionality.of(context);
    // The anchor stands beside the screen's start edge only when a sidebar
    // or panel sits next to the chat column. While the anchor fills the
    // screen (phone, narrow window) the screen-start placement below is
    // the approved picture and must not move.
    final anchorStartInset = direction == TextDirection.rtl
        ? overlayBox.size.width - media.padding.right - anchor.right
        : anchor.left - media.padding.left;
    final anchorBesideScreen = anchorStartInset > AppMenuMetrics.composerStartInset;
    if (widget.openAboveAlign == AppMenuAlign.buttonStartInAnchor &&
        anchorBesideScreen &&
        anchor.width >= width + 2 * AppMenuMetrics.composerStartInset) {
      // Stay inside the anchor (the chat column's composer surface) as well
      // as on screen: intersect both bounds, moved only as far as needed.
      minLeft = math.max(minLeft, anchor.left + AppMenuMetrics.composerStartInset);
      maxLeft = math.min(maxLeft, anchor.right - AppMenuMetrics.composerStartInset - width);
      if (maxLeft < minLeft) maxLeft = minLeft;
    }
    late double left;
    switch (widget.openAboveAlign) {
      case AppMenuAlign.center:
        left = anchor.center.dx - width / 2;
      case AppMenuAlign.buttonStart:
        final button = _cachedButtonRenderBox;
        final buttonRect = button != null && button.attached
            ? button.localToGlobal(Offset.zero, ancestor: overlayBox) & button.size
            : anchor;
        left = direction == TextDirection.rtl ? buttonRect.right - width : buttonRect.left;
      case AppMenuAlign.buttonStartInAnchor:
        final button = _cachedButtonRenderBox;
        final buttonRect = button != null && button.attached
            ? button.localToGlobal(Offset.zero, ancestor: overlayBox) & button.size
            : anchor;
        left = anchorBesideScreen
            ? (direction == TextDirection.rtl ? buttonRect.right - width : buttonRect.left)
            : (direction == TextDirection.rtl
                  ? overlayBox.size.width - media.padding.right - AppMenuMetrics.composerStartInset - width
                  : media.padding.left + AppMenuMetrics.composerStartInset);
    }
    left = left.clamp(minLeft, maxLeft).toDouble();
    final right = math.max(0.0, overlayBox.size.width - left - width);
    return _AboveAnchorPlacement(
      position: RelativeRect.fromLTRB(left, top, right, 0),
      maxHeight: height,
    );
  }

  @override
  void showButtonMenu() {
    _updateCachedObjects();
    if (_isMenuExpanded) return;
    final menu = widget.menuBuilder(context);
    if (menu.entries.isEmpty) return;
    widget.onOpened?.call();
    setState(() {
      _isMenuExpanded = true;
    });
    final generation = ++_openGeneration;
    _openOnSelected = widget.onSelected;
    _placedAnchorRect = null;
    final usesAnchor = widget.openAboveSelf || (widget.openAboveAnchorKey != null && menu.width != null);
    final anchoredCap = ValueNotifier<double?>(usesAnchor ? _aboveAnchorPlacement(menu)?.maxHeight : null);
    unawaited(
      showMenu<T>(
        context: context,
        elevation: 0,
        shadowColor: Colors.transparent,
        surfaceTintColor: Colors.transparent,
        color: Colors.transparent,
        shape: AppMenuMetrics.shape,
        menuPadding: EdgeInsets.zero,
        items: <PopupMenuEntry<T>>[
          AppMenuPanelEntry<T>(
            menu: menu,
            heightChanges: anchoredCap,
            maxHeightBuilder: () => mounted ? _screenCap(context) : null,
          ),
        ],
        positionBuilder: (routeContext, constraints) {
          if (!mounted) return _getDefaultPosition(constraints);
          if (_openRoute == null) {
            _openRoute = ModalRoute.of<T>(routeContext);
            if (usesAnchor) _startAnchorWatcher();
          }
          if (usesAnchor) {
            final placement = _aboveAnchorPlacement(menu);
            if (placement != null) {
              if (anchoredCap.value != placement.maxHeight) {
                // positionBuilder runs during layout; notify the route entry after it.
                SchedulerBinding.instance.addPostFrameCallback((_) {
                  if (mounted && generation == _openGeneration && _isMenuExpanded) {
                    anchoredCap.value = placement.maxHeight;
                  }
                });
              }
              return placement.position;
            }
          }
          return _positionBuilder(routeContext, constraints);
        },
        constraints: menu.width != null ? BoxConstraints.tightFor(width: menu.width) : menu.constraints,
        clipBehavior: Clip.none,
        useRootNavigator: widget.useRootNavigator,
        popUpAnimationStyle: widget.popUpAnimationStyle,
        routeSettings: widget.routeSettings,
        requestFocus: widget.requestFocus,
      ).then<void>((T? newValue) {
        if (generation != _openGeneration) return;
        final selected = _openOnSelected;
        _stopAnchorWatcher();
        _openRoute = null;
        _openOnSelected = null;
        _placedAnchorRect = null;
        if (!mounted) return;
        setState(() {
          _isMenuExpanded = false;
        });
        if (newValue == null) {
          widget.onCanceled?.call();
          return;
        }
        selected?.call(newValue);
      }),
    );
  }

  bool get _canRequestFocus {
    final mode = MediaQuery.maybeNavigationModeOf(context) ?? NavigationMode.traditional;
    return switch (mode) {
      NavigationMode.traditional => widget.enabled,
      NavigationMode.directional => true,
    };
  }

  @protected
  @override
  Widget build(BuildContext context) {
    final iconTheme = IconTheme.of(context);
    final popupMenuTheme = PopupMenuTheme.of(context);
    final enableFeedback = widget.enableFeedback ?? popupMenuTheme.enableFeedback ?? true;
    assert(debugCheckHasMaterialLocalizations(context));

    if (widget.child != null) {
      final child = Tooltip(
        message: widget.tooltip ?? MaterialLocalizations.of(context).showMenuTooltip,
        child: InkWell(
          borderRadius: widget.borderRadius,
          onTap: widget.enabled ? showButtonMenu : null,
          canRequestFocus: _canRequestFocus,
          radius: widget.splashRadius,
          enableFeedback: enableFeedback,
          child: widget.child,
        ),
      );
      final tapTargetSize = widget.style?.tapTargetSize ?? MaterialTapTargetSize.shrinkWrap;
      if (tapTargetSize == MaterialTapTargetSize.padded) {
        return ConstrainedBox(
          constraints: const BoxConstraints(
            minWidth: kMinInteractiveDimension,
            minHeight: kMinInteractiveDimension,
          ),
          child: child,
        );
      }
      return Semantics(expanded: _isMenuExpanded, child: child);
    }

    return Semantics(
      child: IconButton(
        key: StandardComponentType.moreButton.key,
        icon: Semantics(expanded: _isMenuExpanded, child: widget.icon ?? Icon(Icons.adaptive.more)),
        padding: widget.padding,
        splashRadius: widget.splashRadius,
        iconSize: widget.iconSize ?? popupMenuTheme.iconSize ?? iconTheme.size,
        color: widget.iconColor ?? popupMenuTheme.iconColor ?? iconTheme.color,
        tooltip: widget.tooltip ?? MaterialLocalizations.of(context).showMenuTooltip,
        onPressed: widget.enabled ? showButtonMenu : null,
        enableFeedback: enableFeedback,
        style: widget.style,
      ),
    );
  }
}
