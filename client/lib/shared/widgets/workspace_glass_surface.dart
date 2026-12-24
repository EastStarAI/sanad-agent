import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';

import 'glass_backdrop_filter.dart';

/// The translucent glass shared by the workspace's fixed surfaces: the pinned
/// sidebar and the docked right panel. Both blur the window behind them and
/// tint it with the same surface alpha, so they read as parts of one window
/// instead of flat colour.
class WorkspaceGlassSurface extends StatelessWidget {
  const WorkspaceGlassSurface({
    super.key,
    required this.child,
    this.borderRadius,
    this.border,
  });

  static const double blurSigma = 15;
  static const double surfaceAlpha = 0.25;

  final Widget child;
  final BorderRadius? borderRadius;
  final BoxBorder? border;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ClipRRect(
      borderRadius: borderRadius ?? BorderRadius.zero,
      child: GlassBackdropFilter(
        filter: ImageFilter.blur(sigmaX: blurSigma, sigmaY: blurSigma),
        child: Container(
          decoration: BoxDecoration(
            color: scheme.surface.withValues(alpha: surfaceAlpha),
            borderRadius: borderRadius,
            border: border,
          ),
          child: child,
        ),
      ),
    );
  }
}
