import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:sanad_client/shared/widgets/app_menu_core.dart';
import 'package:sanad_client/shared/widgets/glass_backdrop_filter.dart';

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

/// Paints the panel's elevation shadow only outside the rounded glass, so the
/// shadow never sits behind the translucent interior and darkens it.
class _AppMenuShadowPainter extends CustomPainter {
  const _AppMenuShadowPainter();

  static const BoxShadow _shadow = BoxShadow(
    color: Color(0x88000000),
    offset: Offset(0, 10),
    blurRadius: 30,
  );

  @override
  void paint(Canvas canvas, Size size) {
    final panel = Path()
      ..addRRect(
        RRect.fromRectAndRadius(Offset.zero & size, const Radius.circular(AppMenuMetrics.radius)),
      );
    final reach = _shadow.blurSigma * 3 + _shadow.offset.dy.abs();
    final outside = Path.combine(
      PathOperation.difference,
      Path()..addRect((Offset.zero & size).inflate(reach)),
      panel,
    );
    canvas.save();
    canvas.clipPath(outside);
    canvas.translate(_shadow.offset.dx, _shadow.offset.dy);
    canvas.drawPath(panel, _shadow.toPaint());
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _AppMenuShadowPainter oldDelegate) => false;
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
    return CustomPaint(
      painter: const _AppMenuShadowPainter(),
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
  const AppMenuPanelEntry({required this.menu, this.maxHeight, this.maxHeightBuilder, this.heightChanges});

  final ValueListenable<double?>? heightChanges;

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
    final changes = widget.heightChanges;
    return changes == null
        ? AppMenuPanel<T>(menu: widget.menu, maxHeight: cap)
        : ValueListenableBuilder<double?>(
            valueListenable: changes,
            builder: (context, height, _) => AppMenuPanel<T>(menu: widget.menu, maxHeight: height ?? cap),
          );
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

