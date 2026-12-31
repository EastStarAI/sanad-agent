import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:sanad_client/core/presentation/bloc/appearance/appearance_cubit.dart';
import 'package:sanad_client/core/presentation/bloc/appearance/appearance_state.dart';

/// A [BackdropFilter] that joins its enclosing [BackdropGroup] when one exists.
///
/// Every FilteredLayer captures the backdrop behind it and allocates a
/// `saveLayer`, so a screen with several glass surfaces pays for each capture on
/// every frame the layer is repainted. Inside a group, Flutter captures the
/// backdrop once for all of them.
///
/// The fallback keeps a surface correct when it is rendered outside the app
/// shell, such as an isolated widget test or a route hosted by another root.
class GlassBackdropFilter extends StatelessWidget {
  const GlassBackdropFilter({
    super.key,
    required this.filter,
    required this.child,
  });

  final ImageFilter filter;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final grouped = context.dependOnInheritedWidgetOfExactType<BackdropGroup>() != null;
    if (!grouped) {
      return BackdropFilter(filter: filter, child: child);
    }
    return BackdropFilter.grouped(filter: filter, child: child);
  }
}

/// The two glass surfaces of the app, owned once: page cards blur 12 at
/// card alpha .60 over a custom background, windows (dialogs, sheets)
/// blur 15 at surface alpha .70. Boxes and fields inside a window carry
/// no second blur, only a faint translucent layer. No surface invents
/// its own values; a new surface reuses one of these two.
class AppGlass {
  AppGlass._();

  /// Page-card glass: blur sigma, translucent alpha and outline alpha.
  static const double cardBlurSigma = 12;
  static const double cardBorderAlpha = 0.25;

  /// Window glass, as in the model picker: blur sigma, surface alpha,
  /// outline alpha and barrier.
  static const double dialogBlurSigma = 15;
  static const double dialogBorderAlpha = 0.25;
  static const Color barrier = Color(0x8A000000);

  // The alphas below are the approved dark values (.60 card, .70 window).
  // Measured over the darkest sampled pixel of the three wallpapers
  // (forest, lake, mountain) under each theme's scrim, muted text in the
  // light themes reached only 4.26:1 on a .60 card and 4.28:1 on a .70
  // window, so light themes raise the alpha there (.75 / .85, reaching
  // 4.64:1 and 4.62:1); dark and midnight pass at the approved values.
  static const double _cardAlphaDark = 0.60;
  static const double _cardAlphaLight = 0.75;
  static const double _dialogSurfaceAlphaDark = 0.70;
  static const double _dialogSurfaceAlphaLight = 0.85;

  /// The card alpha for [context]'s brightness (see the note above).
  static double cardAlphaFor(BuildContext context) =>
      Theme.of(context).brightness == Brightness.light ? _cardAlphaLight : _cardAlphaDark;

  /// The window surface alpha for [context]'s brightness.
  static double dialogSurfaceAlphaFor(BuildContext context) =>
      Theme.of(context).brightness == Brightness.light ? _dialogSurfaceAlphaLight : _dialogSurfaceAlphaDark;

  /// Inner layer inside a window: no blur, just a wash and a faint edge.
  static const double innerAlpha = 0.05;
  static const double innerBorderAlpha = 0.12;

  // ImageFilter.blur is not a const constructor on this SDK.
  static final ImageFilter cardFilter = ImageFilter.blur(
    sigmaX: cardBlurSigma,
    sigmaY: cardBlurSigma,
  );
  static final ImageFilter dialogFilter = ImageFilter.blur(
    sigmaX: dialogBlurSigma,
    sigmaY: dialogBlurSigma,
  );

  /// True when the user picked a non-default background (wallpaper or
  /// solid), so page cards go translucent as every settings card does.
  static bool usesCustomBackground(BuildContext context) {
    final appearance = context.watch<AppearanceCubit?>()?.state;
    return appearance != null && appearance.backgroundOption != AppBackgroundOption.defaultTheme;
  }

  /// A page card's colour: translucent theme card colour over a custom
  /// background, otherwise the caller's opaque colour unchanged.
  static Color cardColor(BuildContext context, {required Color opaqueColor}) {
    if (!usesCustomBackground(context)) return opaqueColor;
    final theme = Theme.of(context);
    return (theme.cardTheme.color ?? theme.colorScheme.surface).withValues(
      alpha: cardAlphaFor(context),
    );
  }

  /// A page card's outline: [cardBorderAlpha] over a custom background,
  /// otherwise [opaqueAlpha] on the opaque colour.
  static Color cardBorder(
    BuildContext context, {
    required double opaqueAlpha,
  }) {
    final scheme = Theme.of(context).colorScheme;
    return scheme.outline.withValues(
      alpha: usesCustomBackground(context) ? cardBorderAlpha : opaqueAlpha,
    );
  }

  /// A window's surface colour (the model picker's glass).
  static Color dialogSurface(BuildContext context) => Theme.of(
    context,
  ).colorScheme.surface.withValues(alpha: dialogSurfaceAlphaFor(context));

  /// A window's outline.
  static Color dialogBorder(BuildContext context) =>
      Theme.of(context).colorScheme.outline.withValues(alpha: dialogBorderAlpha);

  /// The wash behind a box, field or unselected chip inside a window.
  static Color innerSurface(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    // Keep muted labels legible without increasing the window opacity.
    final tint = scheme.brightness == Brightness.light ? scheme.surfaceContainerLowest : scheme.onSurface;
    return tint.withValues(alpha: innerAlpha);
  }

  /// The faint edge of an inner layer.
  static Color innerBorder(BuildContext context) =>
      Theme.of(context).colorScheme.onSurface.withValues(alpha: innerBorderAlpha);
}

/// A window surface with the dialog glass: one blur, the translucent
/// surface colour and the faint outline, clipped to [borderRadius].
class GlassDialogSurface extends StatelessWidget {
  const GlassDialogSurface({super.key, required this.borderRadius, required this.child});

  final BorderRadius borderRadius;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: borderRadius,
      child: GlassBackdropFilter(
        filter: AppGlass.dialogFilter,
        child: Container(
          decoration: BoxDecoration(
            color: AppGlass.dialogSurface(context),
            borderRadius: borderRadius,
          ),
          // A foreground border draws over the child without inflating
          // the surface past the host's own width and height.
          foregroundDecoration: BoxDecoration(
            borderRadius: borderRadius,
            border: Border.all(color: AppGlass.dialogBorder(context)),
          ),
          child: child,
        ),
      ),
    );
  }
}
