import 'dart:math' as math;

import 'package:flutter/material.dart';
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

  /// Inset the permission menu keeps inside its anchor (the composer surface
  /// filling the chat column): its button-aligned edge is moved only as far
  /// as needed to stay this far inside the anchor on every side (design `c2`:
  /// 16 px; on a phone the anchor is the full width, so 16 px from the screen
  /// start as before).
  static const double composerStartInset = 16;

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
