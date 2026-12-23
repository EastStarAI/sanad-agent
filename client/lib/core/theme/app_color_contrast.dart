import 'dart:math' as math;

import 'package:flutter/material.dart';

/// Perceived contrast helpers for theme tokens.
///
/// A palette keeps its approved hexes; this class decides which existing token
/// may be used as a foreground on a given surface. A neutral primary can sit
/// almost on top of a dark surface, so a control that paints primary text must
/// ask first instead of assuming the palette role is readable everywhere.
abstract final class AppColorContrast {
  /// WCAG AA for normal text.
  static const double minimumText = 4.5;

  /// WCAG AA for non-text UI such as an indicator or a border.
  static const double minimumUi = 3.0;

  /// The WCAG 2 contrast ratio between two opaque colors, from 1 to 21.
  static double ratio(Color a, Color b) {
    final first = a.computeLuminance();
    final second = b.computeLuminance();
    final lighter = math.max(first, second);
    final darker = math.min(first, second);
    return (lighter + 0.05) / (darker + 0.05);
  }

  /// [preferred] when it reaches [minimum] against [background], else
  /// [fallback].
  static Color readable(
    Color background, {
    required Color preferred,
    required Color fallback,
    double minimum = minimumText,
  }) => ratio(background, preferred) >= minimum ? preferred : fallback;
}
