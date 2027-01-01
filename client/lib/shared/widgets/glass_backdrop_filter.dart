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
    this.grouped = true,
  });

  final ImageFilter filter;
  final Widget child;

  /// Whether to join the enclosing [BackdropGroup]'s shared capture.
  /// Page cards group (they never overlap); windows pass false so a
  /// window over a card captures its own backdrop, card included,
  /// instead of the group's background-only capture.
  final bool grouped;

  @override
  Widget build(BuildContext context) {
    final hasGroup = context.dependOnInheritedWidgetOfExactType<BackdropGroup>() != null;
    if (!grouped || !hasGroup) {
      return BackdropFilter(filter: filter, child: child);
    }
    return BackdropFilter.grouped(filter: filter, child: child);
  }
}

/// The three glass surfaces of the app, owned once: page cards blur 12 at
/// card alpha .60 over a custom background, windows (dialogs, sheets)
/// blur 15 at surface alpha .70, and small popup menus (`AppMenu`) blur 22
/// with a slight saturation lift at menu alpha .62 (the approved composer
/// design `c2`). Boxes and fields inside a window carry no second blur, only
/// a faint translucent layer. No surface invents its own values; a new
/// surface reuses one of these three.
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

  /// Small-menu glass, as approved in the composer design `c2`: blur sigma,
  /// saturation lift, surface alpha (dark and light), outline alpha and the
  /// chosen-row primary tint.
  static const double menuBlurSigma = 22;
  static const double menuSaturation = 1.2;
  static const double menuSurfaceAlphaDark = 0.62;
  static const double menuSurfaceAlphaLight = 0.80;
  static const double menuBorderAlpha = 0.14;
  static const double menuSelectedAlpha = 0.15;

  // ImageFilter.blur is not a const constructor on this SDK.
  static final ImageFilter cardFilter = ImageFilter.blur(
    sigmaX: cardBlurSigma,
    sigmaY: cardBlurSigma,
  );
  static final ImageFilter dialogFilter = ImageFilter.blur(
    sigmaX: dialogBlurSigma,
    sigmaY: dialogBlurSigma,
  );

  /// The small-menu backdrop: blur then the design's saturation lift.
  static final ImageFilter menuFilter = ImageFilter.compose(
    outer: ColorFilter.matrix(_saturationMatrix(menuSaturation)),
    inner: ImageFilter.blur(sigmaX: menuBlurSigma, sigmaY: menuBlurSigma),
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

  /// A small menu's surface colour (never a solid colour: the menu is glass).
  static Color menuSurface(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final alpha = scheme.brightness == Brightness.light ? menuSurfaceAlphaLight : menuSurfaceAlphaDark;
    return scheme.surface.withValues(alpha: alpha);
  }

  /// A small menu's outline: the design's light edge drawn in the theme's
  /// on-surface ink so it stays visible over light wallpapers too.
  static Color menuBorder(BuildContext context) =>
      Theme.of(context).colorScheme.onSurface.withValues(alpha: menuBorderAlpha);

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

  /// Muted text ink on glass. In light themes the sheet composites
  /// over the dimmed page, so the plain `onSurfaceVariant` role falls
  /// to ~4.0:1 on the sheet and ~3.5:1 on a selected row; glass-owned
  /// muted text instead darkens halfway toward `onSurface`, keeping
  /// the sheet's transparency (measured >= 6:1 on the composited
  /// surfaces over the three wallpapers, see the contrast test).
  /// Dark themes keep the scheme role unchanged.
  static Color mutedInk(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    if (scheme.brightness != Brightness.light) return scheme.onSurfaceVariant;
    return Color.lerp(scheme.onSurfaceVariant, scheme.onSurface, 0.5)!;
  }

  /// Placeholder (hint) ink on glass fields: the same glass-owned
  /// muted ink at full strength, since a translucent role over the
  /// composited field surface cannot reach 4.5:1.
  static Color placeholderInk(BuildContext context) => mutedInk(context);
}

/// The Rec. 709 saturation matrix of a CSS `saturate(amount)` filter, used by
/// the small-menu glass filter.
List<double> _saturationMatrix(double amount) {
  const lr = 0.2126, lg = 0.7152, lb = 0.0722;
  final inv = 1 - amount;
  return <double>[
    lr * inv + amount, lg * inv, lb * inv, 0, 0, //
    lr * inv, lg * inv + amount, lb * inv, 0, 0, //
    lr * inv, lg * inv, lb * inv + amount, 0, 0, //
    0, 0, 0, 1, 0,
  ];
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
        grouped: false,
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

/// The one shared confirmation alert, on the window glass.
///
/// The glass sits inside a bounded [Dialog]: wrapping an [AlertDialog]
/// in the surface instead lets the alert's alignment wall expand the
/// glass to the whole viewport. Callers keep the usual `showDialog`
/// barrier (route-level [AppGlass.barrier]) and dismissal behaviour;
/// the [Dialog] applies the standard inset padding and keyboard
/// avoidance around this surface.
class GlassAlertDialog extends StatelessWidget {
  const GlassAlertDialog({
    super.key,
    this.title,
    this.content,
    this.actions = const <Widget>[],
  });

  final Widget? title;
  final Widget? content;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Dialog(
      elevation: 0,
      backgroundColor: Colors.transparent,
      insetPadding: const EdgeInsets.symmetric(horizontal: 40, vertical: 24),
      child: GlassDialogSurface(
        borderRadius: BorderRadius.circular(16),
        child: Material(
          type: MaterialType.transparency,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(24, 24, 24, 8),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (title != null || content != null)
                  Flexible(
                    child: SingleChildScrollView(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          if (title != null)
                            DefaultTextStyle(
                              style: (theme.textTheme.headlineSmall ?? const TextStyle()).copyWith(
                                color: scheme.onSurface,
                              ),
                              child: title!,
                            ),
                          if (title != null && content != null) const SizedBox(height: 16),
                          if (content != null)
                            DefaultTextStyle(
                              style: (theme.textTheme.bodyMedium ?? const TextStyle()).copyWith(
                                color: AppGlass.mutedInk(context),
                              ),
                              child: content!,
                            ),
                        ],
                      ),
                    ),
                  ),
                if (actions.isNotEmpty) const SizedBox(height: 16),
                if (actions.isNotEmpty)
                  OverflowBar(
                    alignment: MainAxisAlignment.end,
                    spacing: 8,
                    overflowSpacing: 8,
                    children: actions,
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
