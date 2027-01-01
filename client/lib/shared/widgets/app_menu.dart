import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:sanad_client/core/theme/app_typography.dart';
import 'package:sanad_client/shared/widgets/glass_backdrop_filter.dart';

/// The measurements of the one shared small menu (approved composer design
/// `c2`, `c2.html`): corner 20, inner padding 6, rows at least 42 high with
/// corner 14, at least 8 px clear of the screen edge and of the composer.
class AppMenuMetrics {
  AppMenuMetrics._();

  static const double radius = 20;
  static const double panelPadding = 6;
  static const double rowRadius = 14;
  static const double rowMinHeight = 42;
  static const double rowPaddingH = 12;
  static const double rowPaddingV = 4;
  static const double rowGap = 10;
  static const double leadingSize = 20;
  static const double checkSize = 20;
  static const double dividerLine = 1;
  static const double dividerMargin = 4;

  static const double titleFontSize = 12.5;
  static const double titleLineHeight = 1.35;
  static const double titlePaddingH = 12;
  static const double titlePaddingTop = 7;
  static const double titlePaddingBottom = 5;
  static const double labelFontSize = 14.5;
  static const double labelLineHeight = 1.3;
  static const double detailFontSize = 11.5;
  static const double detailLineHeight = 1.5;
  static const int detailMaxLines = 2;

  /// Gap between a menu that opens above the composer and the composer's top.
  static const double aboveAnchorGap = 8;

  /// Margin every menu keeps from the screen edge.
  static const double screenMargin = 8;

  /// The menu route's own outline: the glass paints its rounded surface, so
  /// the framework material stays transparent and only follows the corner.
  static const ShapeBorder shape = RoundedRectangleBorder(
    borderRadius: BorderRadius.all(Radius.circular(radius)),
  );

  /// The exact panel height [menu] renders at [width] when it is not capped.
  ///
  /// A menu that opens above an anchor must know its height before the route
  /// lays it out so its bottom edge lands one gap above the anchor. The panel
  /// builds its rows from the same constants and text styles measured here, so
  /// the predicted height is the laid-out height; `app_menu_test.dart` guards
  /// that equality in both locales.
  static double panelHeight<T>(BuildContext context, AppMenu<T> menu, double width) {
    final styles = AppMenuStyles.of(context);
    final hasCheck = menu.showsCheckSlot;
    var content = 0.0;
    if (menu.title != null) {
      content += titlePaddingTop;
      content += _textHeight(
        context,
        styles.title,
        menu.title!,
        width - 2 * panelPadding - 2 * titlePaddingH,
        1,
      );
      content += titlePaddingBottom;
    }
    for (final entry in menu.entries) {
      switch (entry) {
        case AppMenuDivider<T>():
          content += 2 * dividerMargin + dividerLine;
        case AppMenuItem<T>():
          content += _rowHeight(context, styles, entry, width, hasCheck);
      }
    }
    return 2 * panelPadding + content;
  }

  static double _rowHeight<T>(
    BuildContext context,
    AppMenuStyles styles,
    AppMenuItem<T> item,
    double width,
    bool hasCheck,
  ) {
    assert(
      item.trailing == null,
      'a measured menu row cannot predict the width of an arbitrary trailing widget',
    );
    var textWidth = width - 2 * panelPadding - 2 * rowPaddingH;
    if (item.leading != null) textWidth -= leadingSize + rowGap;
    if (hasCheck) textWidth -= rowGap + checkSize;
    var column = _textHeight(context, styles.label, item.label, textWidth, 1);
    for (final detail in item.details) {
      column += _textHeight(context, styles.detail, detail.text, textWidth, detailMaxLines);
    }
    final tallest = math.max(
      column,
      math.max(item.leading != null ? leadingSize : 0.0, hasCheck ? checkSize : 0.0),
    );
    return math.max(rowMinHeight, 2 * rowPaddingV + tallest);
  }

  static double _textHeight(
    BuildContext context,
    TextStyle style,
    String text,
    double maxWidth,
    int maxLines,
  ) {
    final painter = TextPainter(
      text: TextSpan(text: text, style: style),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      textHeightBehavior: DefaultTextHeightBehavior.maybeOf(context),
      maxLines: maxLines,
      ellipsis: '\u2026',
    )..layout(maxWidth: math.max(0, maxWidth));
    final height = painter.height;
    painter.dispose();
    return height;
  }
}

/// The one set of text styles of a small menu, built with the selected app
/// font and explicit metrics so measurement and rendering cannot drift.
class AppMenuStyles {
  const AppMenuStyles({required this.title, required this.label, required this.detail});

  final TextStyle title;
  final TextStyle label;
  final TextStyle detail;

  static AppMenuStyles of(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final muted = AppGlass.mutedInk(context);
    const base = TextStyle(
      letterSpacing: 0,
      fontStyle: FontStyle.normal,
      decoration: TextDecoration.none,
    );
    return AppMenuStyles(
      title: AppTypography.text(
        context,
        textStyle: base,
        fontSize: AppMenuMetrics.titleFontSize,
        fontWeight: FontWeight.w600,
        height: AppMenuMetrics.titleLineHeight,
        color: muted,
      ),
      label: AppTypography.text(
        context,
        textStyle: base,
        fontSize: AppMenuMetrics.labelFontSize,
        fontWeight: FontWeight.w400,
        height: AppMenuMetrics.labelLineHeight,
        color: scheme.onSurface,
      ),
      detail: AppTypography.text(
        context,
        textStyle: base,
        fontSize: AppMenuMetrics.detailFontSize,
        fontWeight: FontWeight.w400,
        height: AppMenuMetrics.detailLineHeight,
        color: muted,
      ),
    );
  }
}

/// One entry of a shared small menu.
sealed class AppMenuEntry<T> {
  const AppMenuEntry();
}

/// One row: an optional leading icon, a label, optional second lines, an
/// optional trailing status widget and the chosen-row check at the end.
class AppMenuItem<T> extends AppMenuEntry<T> {
  const AppMenuItem({
    this.key,
    this.value,
    required this.label,
    this.labelKey,
    this.details = const <AppMenuDetail>[],
    this.leading,
    this.trailing,
    this.selected = false,
    this.checkKey,
    this.checkPlaceholderKey,
    this.destructive = false,
    this.enabled = true,
  });

  /// Stable row key (what tests and the driver tap).
  final Key? key;
  final T? value;
  final String label;
  final Key? labelKey;

  /// Lines shown under the label, in order.
  final List<AppMenuDetail> details;

  /// Leading widget, shown inside the design's 20 px slot.
  final Widget? leading;

  /// Trailing status widget (a status dot or badge), placed before the check.
  final Widget? trailing;

  /// Whether this row is the chosen one: light primary tint and a check at the
  /// end of the row.
  final bool selected;
  final Key? checkKey;

  /// Key of the empty check slot an unchosen row keeps, when callers need to
  /// assert the absence of a check.
  final Key? checkPlaceholderKey;
  final bool destructive;
  final bool enabled;
}

/// A second line under a row label.
class AppMenuDetail {
  const AppMenuDetail(this.text, {this.key});
  final String text;
  final Key? key;
}

/// A hairline divider between row groups.
class AppMenuDivider<T> extends AppMenuEntry<T> {
  const AppMenuDivider();
}

/// The content of one shared small menu.
class AppMenu<T> {
  const AppMenu({
    this.title,
    this.titleKey,
    required this.entries,
    this.width,
    this.constraints,
    this.showCheckSlot = false,
  });

  /// Optional small title above the rows.
  final String? title;
  final Key? titleKey;
  final List<AppMenuEntry<T>> entries;

  /// Fixed width. Required for a menu that opens above the composer, because
  /// its height is measured at that width before the route lays it out.
  final double? width;

  /// Width limits of an intrinsic-width menu (the framework default when null).
  final BoxConstraints? constraints;

  /// Whether rows reserve the trailing check slot even while none is chosen.
  final bool showCheckSlot;

  bool get showsCheckSlot => showCheckSlot || entries.any((entry) => entry is AppMenuItem<T> && entry.selected);
}

/// One row of a shared menu, rendered on the menu glass.
class AppMenuRow<T> extends StatelessWidget {
  const AppMenuRow({super.key, required this.item, required this.hasCheckSlot});

  final AppMenuItem<T> item;
  final bool hasCheckSlot;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final styles = AppMenuStyles.of(context);
    final muted = AppGlass.mutedInk(context);
    final labelStyle = !item.enabled
        ? styles.label.copyWith(color: muted)
        : item.destructive
        ? styles.label.copyWith(color: scheme.error)
        : styles.label;
    final selectedTint = scheme.primary.withValues(alpha: AppGlass.menuSelectedAlpha);
    final radius = BorderRadius.circular(AppMenuMetrics.rowRadius);
    final content = Container(
      constraints: const BoxConstraints(minHeight: AppMenuMetrics.rowMinHeight),
      padding: const EdgeInsets.symmetric(
        horizontal: AppMenuMetrics.rowPaddingH,
        vertical: AppMenuMetrics.rowPaddingV,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          if (item.leading != null) ...[
            SizedBox.square(
              dimension: AppMenuMetrics.leadingSize,
              child: Center(child: item.leading),
            ),
            const SizedBox(width: AppMenuMetrics.rowGap),
          ],
          Expanded(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  item.label,
                  key: item.labelKey,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: labelStyle,
                ),
                for (final detail in item.details)
                  Text(
                    detail.text,
                    key: detail.key,
                    maxLines: AppMenuMetrics.detailMaxLines,
                    overflow: TextOverflow.ellipsis,
                    style: styles.detail,
                  ),
              ],
            ),
          ),
          if (item.trailing != null) ...[
            const SizedBox(width: AppMenuMetrics.rowGap),
            item.trailing!,
          ],
          if (hasCheckSlot) ...[
            const SizedBox(width: AppMenuMetrics.rowGap),
            SizedBox(
              width: AppMenuMetrics.checkSize,
              height: AppMenuMetrics.checkSize,
              child: item.selected
                  ? Icon(
                      Icons.check,
                      key: item.checkKey,
                      size: AppMenuMetrics.checkSize,
                      color: scheme.primary,
                    )
                  : item.checkPlaceholderKey != null
                  ? SizedBox(key: item.checkPlaceholderKey)
                  : null,
            ),
          ],
        ],
      ),
    );
    return MergeSemantics(
      child: Semantics(
        role: SemanticsRole.menuItem,
        enabled: item.enabled,
        button: true,
        child: Ink(
          decoration: BoxDecoration(
            color: item.selected ? selectedTint : null,
            borderRadius: radius,
          ),
          child: InkWell(
            borderRadius: radius,
            canRequestFocus: item.enabled,
            onTap: item.enabled ? () => Navigator.pop<T>(context, item.value) : null,
            child: content,
          ),
        ),
      ),
    );
  }
}

/// The panel of a shared menu: one blur layer, the menu glass, an optional
/// title and the rows. A long list scrolls inside the glass.
class AppMenuPanel<T> extends StatelessWidget {
  const AppMenuPanel({super.key, required this.menu, required this.maxHeight});

  final AppMenu<T> menu;
  final double maxHeight;

  @override
  Widget build(BuildContext context) {
    final styles = AppMenuStyles.of(context);
    final scheme = Theme.of(context).colorScheme;
    final hasCheck = menu.showsCheckSlot;
    final children = <Widget>[
      if (menu.title != null)
        Padding(
          padding: const EdgeInsets.fromLTRB(
            AppMenuMetrics.titlePaddingH,
            AppMenuMetrics.titlePaddingTop,
            AppMenuMetrics.titlePaddingH,
            AppMenuMetrics.titlePaddingBottom,
          ),
          child: Text(
            menu.title!,
            key: menu.titleKey,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: styles.title,
          ),
        ),
      for (final entry in menu.entries)
        switch (entry) {
          AppMenuDivider<T>() => Padding(
            padding: const EdgeInsets.symmetric(
              vertical: AppMenuMetrics.dividerMargin,
              horizontal: AppMenuMetrics.rowPaddingH,
            ),
            child: SizedBox(
              height: AppMenuMetrics.dividerLine,
              child: DecoratedBox(
                decoration: BoxDecoration(color: scheme.onSurface.withValues(alpha: 0.10)),
              ),
            ),
          ),
          AppMenuItem<T>() => AppMenuRow<T>(key: entry.key, item: entry, hasCheckSlot: hasCheck),
        },
    ];
    final radius = BorderRadius.circular(AppMenuMetrics.radius);
    return Container(
      decoration: BoxDecoration(
        borderRadius: radius,
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.53),
            offset: const Offset(0, 10),
            blurRadius: 30,
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: radius,
        child: GlassBackdropFilter(
          filter: AppGlass.menuFilter,
          grouped: false,
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: AppGlass.menuSurface(context),
              borderRadius: radius,
              border: Border.all(color: AppGlass.menuBorder(context)),
            ),
            child: ConstrainedBox(
              constraints: BoxConstraints(maxHeight: math.max(0, maxHeight)),
              child: Material(
                type: MaterialType.transparency,
                child: DefaultTextStyle(
                  style: styles.label,
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.all(AppMenuMetrics.panelPadding),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: children,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The single framework menu entry that carries an [AppMenu] panel.
///
/// The menu route still owns positioning, keyboard traversal, focus, Escape,
/// route semantics and closing outside; this entry only paints the shared
/// glass panel inside it.
class AppMenuPanelEntry<T> extends PopupMenuEntry<T> {
  const AppMenuPanelEntry({required this.menu, this.maxHeight, this.maxHeightBuilder});

  final AppMenu<T> menu;

  /// Height cap handed to the panel; `null` caps to the screen.
  final double? maxHeight;

  /// Current height cap, read on build; takes precedence over [maxHeight] so
  /// an anchored menu's cap follows the space above its anchor.
  final double? Function()? maxHeightBuilder;

  /// Never used: the shared menu never passes a route `initialValue`, because
  /// the chosen row is rendered from the row model.
  @override
  double get height => 0;

  @override
  bool represents(T? value) => false;

  @override
  State<AppMenuPanelEntry<T>> createState() => _AppMenuPanelEntryState<T>();
}

class _AppMenuPanelEntryState<T> extends State<AppMenuPanelEntry<T>> {
  @override
  Widget build(BuildContext context) {
    // Subscribe to every media change so a closing keyboard or a resized
    // window rebuilds the panel with its new cap.
    final media = MediaQuery.of(context);
    final cap =
        widget.maxHeightBuilder?.call() ??
        widget.maxHeight ??
        math.max(
          0.0,
          media.size.height - 2 * AppMenuMetrics.screenMargin - media.padding.top - media.padding.bottom,
        );
    return AppMenuPanel<T>(menu: widget.menu, maxHeight: cap);
  }
}

/// Exposes the box a composer overlay anchors to (its top edge) so the small
/// menus that open above the composer share one gap and never cover it.
class AppMenuAnchor extends StatefulWidget {
  const AppMenuAnchor({super.key, required this.child});

  final Widget child;

  @override
  State<AppMenuAnchor> createState() => _AppMenuAnchorState();
}

class _AppMenuAnchorState extends State<AppMenuAnchor> {
  final GlobalKey _anchorKey = GlobalKey();

  @override
  Widget build(BuildContext context) {
    return AppMenuAnchorScope(
      anchorKey: _anchorKey,
      child: KeyedSubtree(key: _anchorKey, child: widget.child),
    );
  }
}

/// The anchor box of an enclosing [AppMenuAnchor].
class AppMenuAnchorScope extends InheritedWidget {
  const AppMenuAnchorScope({super.key, required this.anchorKey, required super.child});

  final GlobalKey anchorKey;

  static AppMenuAnchorScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<AppMenuAnchorScope>();

  @override
  bool updateShouldNotify(AppMenuAnchorScope oldWidget) => anchorKey != oldWidget.anchorKey;
}

typedef AppMenuBuilder<T> = AppMenu<T> Function(BuildContext context);

class _AboveAnchorPlacement {
  const _AboveAnchorPlacement({required this.position, required this.maxHeight});

  final RelativeRect position;
  final double maxHeight;
}

/// The one small-menu button: a [PopupMenuButton] that shows the shared glass
/// menu on the framework's menu route.
///
/// With [openAboveAnchorKey], the menu opens above that anchor box (or above
/// the button itself with [openAboveSelf]) with [openAboveGap] between them,
/// fits the space above it and scrolls, so it never covers the anchor and
/// never leaves the screen.
class AppMenuButton<T> extends PopupMenuButton<T> {
  AppMenuButton({
    super.key,
    required AppMenuBuilder<T> menuBuilder,
    this.openAboveAnchorKey,
    this.openAboveSelf = false,
    this.openAboveGap = AppMenuMetrics.aboveAnchorGap,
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

  /// Box the menu opens above; `null` keeps the framework button placement.
  final GlobalKey? openAboveAnchorKey;

  /// Open above the button itself (for a menu that belongs over a bottom bar).
  final bool openAboveSelf;

  /// Gap kept between the menu and the box it opens above.
  final double openAboveGap;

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

  @override
  void dispose() {
    final route = _openRoute;
    if (route != null) {
      // Disposal can happen while the navigator is building another route.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (route.isActive) route.navigator?.removeRoute(route);
      });
    }
    super.dispose();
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

  _AboveAnchorPlacement? _aboveAnchorPlacement(AppMenu<T> menu) {
    final anchorKey = widget.openAboveAnchorKey;
    final width = menu.width;
    if ((!widget.openAboveSelf && anchorKey == null) || width == null) return null;
    final RenderBox? anchorBox = widget.openAboveSelf
        ? _cachedButtonRenderBox
        : anchorKey!.currentContext?.findRenderObject() as RenderBox?;
    final overlayBox = _cachedOverlayRenderBox;
    if (anchorBox == null || !anchorBox.attached || overlayBox == null || !overlayBox.attached) {
      return null;
    }
    final anchor = anchorBox.localToGlobal(Offset.zero, ancestor: overlayBox) & anchorBox.size;
    // Read the full screen padding from the button's context: the route's own
    // context has padding removed by `MediaQuery.removePadding`.
    final media = MediaQuery.of(context);
    final gap = widget.openAboveGap;
    final cap = math.max(0.0, anchor.top - gap - AppMenuMetrics.screenMargin - media.padding.top);
    final height = math.min(AppMenuMetrics.panelHeight(context, menu, width), cap);
    final top = anchor.top - gap - height;
    final minLeft = AppMenuMetrics.screenMargin + media.padding.left;
    final maxLeft = math.max(
      minLeft,
      overlayBox.size.width - AppMenuMetrics.screenMargin - media.padding.right - width,
    );
    final left = (anchor.center.dx - width / 2).clamp(minLeft, maxLeft).toDouble();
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
    // The anchored menus recompute on every route rebuild, so a keyboard
    // closing or a window resizing keeps the menu exactly one gap above the
    // anchor and inside the screen.
    double? anchoredCap;
    RelativeRect? lastAnchoredPosition;
    var routeSyncScheduled = false;
    final usesAnchor = widget.openAboveSelf || (widget.openAboveAnchorKey != null && menu.width != null);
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
            maxHeightBuilder: () => anchoredCap ?? (mounted ? _screenCap(context) : null),
          ),
        ],
        positionBuilder: (routeContext, constraints) {
          if (!mounted) return lastAnchoredPosition ?? _getDefaultPosition(constraints);
          _openRoute ??= ModalRoute.of<T>(routeContext);
          if (usesAnchor) {
            final placement = _aboveAnchorPlacement(menu);
            if (placement != null) {
              anchoredCap = placement.maxHeight;
              // The anchor lays out after this build runs, so when it moves
              // (a closing keyboard, a resized window) resync the route once
              // on the next frame until the menu sits at the new anchor top.
              if (lastAnchoredPosition != null && lastAnchoredPosition != placement.position && !routeSyncScheduled) {
                routeSyncScheduled = true;
                final route = ModalRoute.of(routeContext);
                WidgetsBinding.instance.addPostFrameCallback((_) {
                  routeSyncScheduled = false;
                  if (!mounted || route == null || !route.isActive) return;
                  // ignore: invalid_use_of_protected_member
                  route.changedExternalState();
                });
              }
              lastAnchoredPosition = placement.position;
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
        _openRoute = null;
        if (!mounted) return;
        setState(() {
          _isMenuExpanded = false;
        });
        if (newValue == null) {
          widget.onCanceled?.call();
          return;
        }
        widget.onSelected?.call(newValue);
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

/// Shows one shared small menu through the framework's menu route at
/// [position], on the same glass as [AppMenuButton].
Future<T?> showAppMenu<T>({
  required BuildContext context,
  required AppMenu<T> menu,
  RelativeRect? position,
  bool useRootNavigator = false,
  bool? requestFocus,
  String? semanticLabel,
  RouteSettings? routeSettings,
  AnimationStyle? popUpAnimationStyle,
}) {
  final media = MediaQuery.of(context);
  final cap = math.max(
    0.0,
    media.size.height - 2 * AppMenuMetrics.screenMargin - media.padding.top - media.padding.bottom,
  );
  return showMenu<T>(
    context: context,
    position: position,
    elevation: 0,
    shadowColor: Colors.transparent,
    surfaceTintColor: Colors.transparent,
    color: Colors.transparent,
    shape: AppMenuMetrics.shape,
    menuPadding: EdgeInsets.zero,
    items: <PopupMenuEntry<T>>[AppMenuPanelEntry<T>(menu: menu, maxHeight: cap)],
    constraints: menu.width != null ? BoxConstraints.tightFor(width: menu.width) : menu.constraints,
    clipBehavior: Clip.none,
    useRootNavigator: useRootNavigator,
    requestFocus: requestFocus,
    semanticLabel: semanticLabel,
    routeSettings: routeSettings,
    popUpAnimationStyle: popUpAnimationStyle,
  );
}
