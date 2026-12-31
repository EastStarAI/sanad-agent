import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:sanad_client/core/presentation/bloc/appearance/appearance_cubit.dart';
import 'package:sanad_client/core/presentation/bloc/appearance/appearance_state.dart';

class _AppBackgroundScope extends InheritedWidget {
  const _AppBackgroundScope({required super.child});

  @override
  bool updateShouldNotify(covariant InheritedWidget oldWidget) => false;
}

/// Wraps content with the selected appearance background, supporting
/// default theme background, solid accent colors, or nature wallpapers
/// with a theme-adaptive semi-transparent protective barrier (overlay scrim).
class AppBackgroundWrapper extends StatelessWidget {
  final Widget child;

  /// Repaints the background even when an ancestor already did, for a
  /// pushed page that must show the app background during its transition
  /// instead of the previous route showing through.
  final bool force;

  const AppBackgroundWrapper({super.key, required this.child, this.force = false});

  @override
  Widget build(BuildContext context) {
    if (!force && context.dependOnInheritedWidgetOfExactType<_AppBackgroundScope>() != null) {
      return child;
    }

    // Isolated hosts (widget tests, a pushed page under a bare harness)
    // may carry no appearance cubit; the default state paints the theme
    // background exactly as the app shell's wrapper does.
    final cubit = context.watch<AppearanceCubit?>();
    if (cubit == null) return _paint(context, const AppearanceState());
    return BlocBuilder<AppearanceCubit, AppearanceState>(
      bloc: cubit,
      builder: (context, appearance) => _paint(context, appearance),
    );
  }

  Widget _paint(BuildContext context, AppearanceState appearance) {
    final option = appearance.backgroundOption;
    final theme = Theme.of(context);
    final isDark = appearance.themeStyle == AppThemeStyle.dark || appearance.themeStyle == AppThemeStyle.midnight;

    Widget content;

    if (option == AppBackgroundOption.defaultTheme) {
      content = Material(
        color: theme.scaffoldBackgroundColor,
        child: child,
      );
    } else if (!option.isWallpaper) {
      final solidColor = switch (option) {
        AppBackgroundOption.solidSlate => isDark ? const Color(0xFF20262E) : const Color(0xFFE5E9EE),
        AppBackgroundOption.solidNavy => isDark ? const Color(0xFF0B132B) : const Color(0xFFE0E7F5),
        _ => theme.scaffoldBackgroundColor,
      };

      content = Material(
        color: solidColor,
        child: child,
      );
    } else {
      // Nature wallpaper with theme-adaptive semi-transparent protective barrier
      final scrimColor = switch (appearance.themeStyle) {
        AppThemeStyle.light => Colors.white.withValues(alpha: 0.75),
        AppThemeStyle.sepia => const Color(0xFFFBF0D9).withValues(alpha: 0.76),
        AppThemeStyle.dark => const Color(0xFF181818).withValues(alpha: 0.78),
        AppThemeStyle.midnight => const Color(0xFF000000).withValues(alpha: 0.82),
      };

      content = Stack(
        fit: StackFit.expand,
        children: [
          Image.asset(
            option.assetPath!,
            fit: BoxFit.cover,
            errorBuilder: (_, __, ___) => ColoredBox(
              color: theme.scaffoldBackgroundColor,
            ),
          ),
          ColoredBox(
            color: scrimColor,
          ),
          Material(
            color: Colors.transparent,
            child: child,
          ),
        ],
      );
    }

    return _AppBackgroundScope(child: content);
  }
}
