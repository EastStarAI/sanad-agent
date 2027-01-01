import 'dart:math' as math;
import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';
import 'package:sanad_client/shared/widgets/app_menu.dart';
import 'package:sanad_client/shared/widgets/glass_backdrop_filter.dart';

/// The composer's glass surface, shared by every card that must read as the
/// same material.
///
/// It is the one owner of the values: the translucent fill, the outline, the
/// corner radius and the blur. [blur] stays opt-in because a backdrop filter
/// captures and allocates its backdrop on every frame it repaints, which the
/// scrolling conversation cards deliberately do not pay.
class ComposerSurface extends StatelessWidget {
  const ComposerSurface({
    super.key,
    required this.child,
    this.blur = true,
    this.translucent = true,
    this.color,
    this.borderColor,
    this.joinedTop = false,
    this.bottomGap = edgeGap,
  });

  /// Opacity of the surface over whatever is behind it.
  static const double fillAlpha = 0.35;

  /// Opacity of the card's outline.
  static const double outlineAlpha = 0.30;

  /// Tint a revealed card adds over the shared fill.
  static const double highlightAlpha = 0.06;

  /// Blur radius of the composer's backdrop.
  static const double blurSigma = 15;

  /// Corner radius of the composer's top edge, shared by the activity bar.
  static const double topRadius = 26;

  /// Gap between the composer card and the screen edge when the bottom inset
  /// carries nothing.
  static const double edgeGap = 8;

  /// Margin a gesture inset gives back: a 34 pt home-indicator inset keeps the
  /// card 28 pt from the edge while the indicator itself stays free.
  static const double _gestureInsetReclaim = 6;

  /// Reclaim space only from the approved 34 pt inset; otherwise keep the
  /// entire reported system area free, even on a shorter navigation bar.
  static double bottomGapFor(double bottomInset) =>
      bottomInset == 34 ? bottomInset - _gestureInsetReclaim : math.max(edgeGap, bottomInset);

  /// The gap above the body's bottom edge while the keyboard covers part of
  /// the safe area. [remainingPadding] is the bottom padding the body still
  /// reports (the safe area minus the covered part) and [bottomSafeArea] is
  /// the view's unconsumed bottom padding, both logical px. The covered part
  /// is taken off the rest gap [bottomGapFor] of the safe area, floored at
  /// [edgeGap], so closing the keyboard settles the card onto its rest place
  /// with no branch and no jump; a fully consumed padding leaves [edgeGap].
  static double bottomGapForKeyboard({required double remainingPadding, required double bottomSafeArea}) {
    final covered = math.max(0, bottomSafeArea - remainingPadding);
    return math.max(edgeGap, bottomGapFor(bottomSafeArea) - covered);
  }

  /// The card follows the display's own corner radius below the frame inset,
  /// so the corners stay concentric instead of cutting across the display curve.
  ///
  /// [joinedTop] squares the top corners when the status bar is attached as
  /// the same outline's upper half (design `b4`).
  static BorderRadius radiusFor(BuildContext context, {bool joinedTop = false, double bottomGap = edgeGap}) {
    final corners = MediaQuery.maybeDisplayCornerRadiiOf(context);
    Radius bottom(Radius? corner) {
      final displayRadius = corner?.x ?? 0;
      return Radius.circular(math.max(topRadius, displayRadius - bottomGap));
    }

    return BorderRadius.only(
      topLeft: joinedTop ? Radius.zero : const Radius.circular(topRadius),
      topRight: joinedTop ? Radius.zero : const Radius.circular(topRadius),
      bottomLeft: bottom(corners?.bottomLeft),
      bottomRight: bottom(corners?.bottomRight),
    );
  }

  final Widget child;
  final bool blur;
  final bool joinedTop;
  final double bottomGap;

  /// Whether the fill is translucent; without a backdrop filter the composer
  /// keeps its solid surface.
  final bool translucent;

  /// Overrides the fill (a drag state or a revealed card's highlight).
  final Color? color;

  /// Overrides the outline (a drag state or a revealed card).
  final Color? borderColor;

  /// The composer's fill, optionally tinted for a revealed card.
  ///
  /// [translucent] follows the composer's own surface: when its blur is off
  /// the surface is solid, and a card that shares the material stays solid too.
  static Color fill(
    ColorScheme scheme, {
    bool highlighted = false,
    bool translucent = true,
  }) {
    final base = translucent ? scheme.surface.withValues(alpha: fillAlpha) : scheme.surface;
    if (!highlighted) return base;
    return Color.alphaBlend(
      scheme.primary.withValues(alpha: highlightAlpha),
      base,
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final outline = BorderSide(
      color: borderColor ?? scheme.outline.withValues(alpha: outlineAlpha),
      width: 1.0,
    );
    final surface = Container(
      decoration: BoxDecoration(
        color: color ?? fill(scheme, translucent: translucent),
        borderRadius: radiusFor(context, joinedTop: joinedTop, bottomGap: bottomGap),
        // Joined to the status bar the outline is one continuous frame: the
        // bar owns the top edge, so no seam line crosses the join.
        border: Border(
          top: joinedTop ? BorderSide.none : outline,
          left: outline,
          right: outline,
          bottom: outline,
        ),
      ),
      child: child,
    );
    // The surface box is what the thinking and permission menus anchor above:
    // they open a fixed gap over it and never cover it.
    return AppMenuAnchor(
      child: blur
          ? GlassBackdropFilter(
              filter: ImageFilter.blur(sigmaX: blurSigma, sigmaY: blurSigma),
              child: surface,
            )
          : surface,
    );
  }
}
