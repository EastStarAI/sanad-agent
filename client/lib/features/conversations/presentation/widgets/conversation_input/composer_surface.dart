import 'dart:math' as math;
import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';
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

  /// A bottom inset at or above a control bar's height (Android's 48 pt
  /// three-button bar) keeps its full height so its buttons are never covered
  /// or touched.
  static const double _controlBarInset = 48;

  /// Gap below the composer card for a real bottom inset, without device
  /// names: no inset stays at 8 pt, a gesture inset reclaims 6 pt (34 -> 28),
  /// and a control bar keeps its whole height (48 -> 48).
  static double bottomGapFor(double bottomInset) {
    if (bottomInset <= 0) return edgeGap;
    final gap = bottomInset >= _controlBarInset ? bottomInset : bottomInset - _gestureInsetReclaim;
    return math.max(edgeGap, gap);
  }

  /// The card follows the display's own corner radius below the frame inset,
  /// so the corners stay concentric instead of cutting across the display curve.
  ///
  /// [joinedTop] squares the top corners when the status bar is attached as
  /// the same outline's upper half (design `b4`).
  static BorderRadius radiusFor(BuildContext context, {bool joinedTop = false}) {
    final corners = MediaQuery.maybeDisplayCornerRadiiOf(context);
    final gap = bottomGapFor(MediaQuery.paddingOf(context).bottom);
    Radius bottom(Radius? corner) {
      final displayRadius = corner?.x ?? 0;
      return Radius.circular(math.max(topRadius, displayRadius - gap));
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
        borderRadius: radiusFor(context, joinedTop: joinedTop),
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
    if (!blur) return surface;
    return GlassBackdropFilter(
      filter: ImageFilter.blur(sigmaX: blurSigma, sigmaY: blurSigma),
      child: surface,
    );
  }
}
