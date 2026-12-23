import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:sanad_client/core/presentation/bloc/appearance/appearance_state.dart';
import 'app_color_contrast.dart';
import 'app_color_scheme.dart';
import 'app_typography.dart';

/// Explicit chrome tokens of one theme.
///
/// They are literals, not values derived from the primary color: selecting a
/// primary swatch must never move a surface, a card, or the scaffold.
class _ThemeChrome {
  const _ThemeChrome({
    required this.scaffold,
    required this.appBar,
    required this.divider,
    required this.card,
    required this.dialog,
    required this.tooltip,
    required this.tooltipText,
  });

  final Color scaffold;
  final Color appBar;
  final Color divider;
  final Color card;
  final Color dialog;
  final Color tooltip;
  final Color tooltipText;

  static const light = _ThemeChrome(
    scaffold: Color(0xFFEFEFEF),
    appBar: Color(0xFFEFEFEF),
    divider: Color(0xFFDDDDDD),
    card: Color(0xFFFFFFFF),
    dialog: Color(0xFFFFFFFF),
    tooltip: Color(0xFFFFFFFF),
    tooltipText: Color(0xFF1A1A1A),
  );

  static const dark = _ThemeChrome(
    scaffold: Color(0xFF1E1E1E),
    appBar: Color(0xFF1E1E1E),
    divider: Color(0xFF2C2C2C),
    card: Color(0xFF1A1A1A),
    dialog: Color(0xFF202020),
    tooltip: Color(0xFF252525),
    tooltipText: Colors.white,
  );

  static const midnight = _ThemeChrome(
    scaffold: Color(0xFF000000),
    appBar: Color(0xFF000000),
    divider: Color(0xFF222222),
    card: Color(0xFF101010),
    dialog: Color(0xFF121212),
    tooltip: Color(0xFF141414),
    tooltipText: Colors.white,
  );

  static const sepia = _ThemeChrome(
    scaffold: Color(0xFFFBF0D9),
    appBar: Color(0xFFFBF0D9),
    divider: Color(0xFFD8C5A8),
    card: Color(0xFFF5E8D3),
    dialog: Color(0xFFF5E8D3),
    tooltip: Color(0xFFFFFDF8),
    tooltipText: Color(0xFF2D2319),
  );
}

class AppThemes {
  static ThemeData get light => themeForStyle(AppThemeStyle.light);
  static ThemeData get dark => themeForStyle(AppThemeStyle.dark);
  static ThemeData get midnight => themeForStyle(AppThemeStyle.midnight);
  static ThemeData get sepia => themeForStyle(AppThemeStyle.sepia);

  static ThemeData themeForStyle(
    AppThemeStyle style, {
    AppFontFamily fontFamily = AppFontFamily.system,
    AppPrimaryColor primaryColor = AppPrimaryColor.neutral,
  }) {
    final base = switch (style) {
      AppThemeStyle.light => _buildLight(fontFamily),
      AppThemeStyle.dark => _buildDark(fontFamily),
      AppThemeStyle.midnight => _buildMidnight(fontFamily),
      AppThemeStyle.sepia => _buildSepia(fontFamily),
    };
    return _applyPrimaryColor(base, primaryColor, style);
  }

  static ThemeData _applyPrimaryColor(
    ThemeData theme,
    AppPrimaryColor primaryColor,
    AppThemeStyle style,
  ) {
    final primary = primaryColor.colorForStyle(style);
    final onPrimary = ThemeData.estimateBrightnessForColor(primary) ==
            Brightness.dark
        ? Colors.white
        : Colors.black;
    final isDark = theme.brightness == Brightness.dark;

    // An opaque container: a translucent primary would composite differently
    // on every surface and could land on top of the surface it sits on.
    final container = Color.alphaBlend(
      primary.withValues(alpha: isDark ? 0.30 : 0.16),
      theme.colorScheme.surfaceContainerHigh,
    );
    final onContainer =
        ThemeData.estimateBrightnessForColor(container) == Brightness.dark
        ? Colors.white
        : Colors.black;

    final updatedColorScheme = theme.colorScheme.copyWith(
      primary: primary,
      onPrimary: onPrimary,
      primaryContainer: container,
      onPrimaryContainer: onContainer,
    );

    // The tab strip paints its active label and indicator in primary by
    // default. A neutral primary nearly matches a dark surface, so each token
    // falls back to onSurface unless it really is readable there. The palette
    // hexes do not change; only the role a shared control reads from.
    final tabSurface = theme.scaffoldBackgroundColor;
    final tabLabel = AppColorContrast.readable(
      tabSurface,
      preferred: primary,
      fallback: updatedColorScheme.onSurface,
    );
    final tabIndicator = AppColorContrast.readable(
      tabSurface,
      preferred: primary,
      fallback: updatedColorScheme.onSurface,
      minimum: AppColorContrast.minimumUi,
    );

    return theme.copyWith(
      colorScheme: updatedColorScheme,
      tabBarTheme: TabBarThemeData(
        labelColor: tabLabel,
        unselectedLabelColor: updatedColorScheme.onSurfaceVariant,
        indicatorColor: tabIndicator,
        dividerColor: updatedColorScheme.outline,
      ),
      // A neutral fill can sit close to a surface, so a filled control keeps a
      // hairline edge instead of relying on color difference alone.
      filledButtonTheme: FilledButtonThemeData(
        style: ButtonStyle(
          backgroundColor: WidgetStateProperty.resolveWith((states) {
            if (states.contains(WidgetState.disabled)) return null;
            return primary;
          }),
          foregroundColor: WidgetStateProperty.resolveWith((states) {
            if (states.contains(WidgetState.disabled)) return null;
            return onPrimary;
          }),
        ),
      ),
      segmentedButtonTheme: SegmentedButtonThemeData(
        style: ButtonStyle(
          backgroundColor: WidgetStateProperty.resolveWith((states) {
            if (states.contains(WidgetState.selected)) {
              return primary;
            }
            return null;
          }),
          foregroundColor: WidgetStateProperty.resolveWith((states) {
            if (states.contains(WidgetState.selected)) {
              return onPrimary;
            }
            return null;
          }),
        ),
      ),
    );
  }

  static TextTheme _applyFontFamily(TextTheme base, AppFontFamily fontFamily) {
    return switch (fontFamily) {
      // Cairo is bundled as a Flutter asset family, so the default font renders
      // offline on every platform from the first frame.
      AppFontFamily.cairo => base.apply(
        fontFamily: AppTypography.bundledCairoFamily,
      ),
      AppFontFamily.inter => GoogleFonts.interTextTheme(base),
      AppFontFamily.roboto => GoogleFonts.robotoTextTheme(base),
      AppFontFamily.system => base,
    };
  }

  static ThemeData _buildLight(AppFontFamily fontFamily) =>
      _build(fontFamily, _ThemeChrome.light, AppColorScheme.light);

  static ThemeData _buildDark(AppFontFamily fontFamily) =>
      _build(fontFamily, _ThemeChrome.dark, AppColorScheme.dark);

  static ThemeData _buildMidnight(AppFontFamily fontFamily) =>
      _build(fontFamily, _ThemeChrome.midnight, AppColorScheme.midnight);

  static ThemeData _buildSepia(AppFontFamily fontFamily) =>
      _build(fontFamily, _ThemeChrome.sepia, AppColorScheme.sepia);

  static ThemeData _build(
    AppFontFamily fontFamily,
    _ThemeChrome chrome,
    ColorScheme scheme,
  ) {
    final brightness = scheme.brightness;
    final base = ThemeData(
      useMaterial3: true,
      brightness: brightness,
      colorScheme: scheme,
      scaffoldBackgroundColor: chrome.scaffold,
      appBarTheme: AppBarTheme(
        backgroundColor: chrome.appBar,
        elevation: 0,
        centerTitle: true,
        systemOverlayStyle: brightness == Brightness.dark
            ? SystemUiOverlayStyle.light
            : SystemUiOverlayStyle.dark,
      ),
      dividerTheme: DividerThemeData(
        color: chrome.divider,
        thickness: 1,
      ),
      cardTheme: CardThemeData(
        color: chrome.card,
        elevation: 0,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: chrome.dialog.withValues(alpha: 0.85),
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(
            color: scheme.outline.withValues(alpha: 0.6),
          ),
        ),
      ),
      tooltipTheme: TooltipThemeData(
        decoration: BoxDecoration(
          color: chrome.tooltip,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
            color: scheme.outline,
            width: 1,
          ),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(
                alpha: brightness == Brightness.dark ? 0.24 : 0.08,
              ),
              blurRadius: 8,
              offset: const Offset(0, 2),
            ),
          ],
        ),
        textStyle: TextStyle(
          color: chrome.tooltipText,
          fontSize: 12,
          fontWeight: FontWeight.w400,
        ),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      ),
    );
    return base.copyWith(textTheme: _applyFontFamily(base.textTheme, fontFamily));
  }
}
