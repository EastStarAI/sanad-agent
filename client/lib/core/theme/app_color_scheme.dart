import 'package:flutter/material.dart';

/// The four shipped color schemes.
///
/// Each theme owns its whole palette. A role is never derived from another
/// theme's value, and the neutral default primary is resolved per theme by
/// `AppPrimaryColor.colorForStyle` instead of being copied into every scheme.
/// The surface ladder of one theme keeps a visible step between neighboring
/// roles: two surfaces a user cannot tell apart are a bug, not a nuance.
class AppColorScheme {
  AppColorScheme._();

  /// Neutral charcoal default in the light theme: dark fill, white label.
  static const Color neutralPrimary = Color(0xFF252525);

  static const ColorScheme light = ColorScheme(
    brightness: Brightness.light,
    primary: neutralPrimary,
    onPrimary: Colors.white,
    primaryContainer: Color(0xFFE6E6E6),
    onPrimaryContainer: Color(0xFF111111),
    secondary: Color(0xFF4B4B4B),
    onSecondary: Colors.white,
    secondaryContainer: Color(0xFFDDDDDD),
    onSecondaryContainer: Color(0xFF111111),
    error: Color(0xFFB3261E),
    onError: Colors.white,
    surface: Color(0xFFF7F7F7), // Sidebar
    onSurface: Color(0xFF141414),
    onSurfaceVariant: Color(0xFF6B6B6B),
    outline: Color(0xFFD6D6D6), // Border
    outlineVariant: Color(0xFFE4E4E4),
    surfaceContainerLowest: Color(0xFFFFFFFF),
    surfaceContainerLow: Color(0xFFF1F1F1),
    surfaceContainer: Color(0xFFE7E7E7), // Selected/Hover
    surfaceContainerHigh: Color(0xFFE2E2E2), // Cards
    surfaceContainerHighest: Color(0xFFDBDBDB),
  );

  static const ColorScheme dark = ColorScheme(
    brightness: Brightness.dark,
    primary: neutralPrimary,
    onPrimary: Colors.white,
    primaryContainer: Color(0xFF2E2E2E),
    onPrimaryContainer: Colors.white,
    secondary: Color(0xFFC9C9C9),
    onSecondary: Color(0xFF111111),
    secondaryContainer: Color(0xFF333333),
    onSecondaryContainer: Color(0xFFF5F5F5),
    error: Color(0xFFCF6679),
    onError: Colors.black,
    surface: Color(0xFF141414), // Sidebar
    onSurface: Color(0xFFF4F4F4),
    onSurfaceVariant: Color(0xFFA9A9A9),
    outline: Color(0xFF343434), // Border
    outlineVariant: Color(0xFF262626),
    surfaceContainerLowest: Color(0xFF0A0A0A),
    surfaceContainerLow: Color(0xFF181818),
    surfaceContainer: Color(0xFF232323), // Selected/Hover
    surfaceContainerHigh: Color(0xFF1E1E1E), // Matches main app background
    surfaceContainerHighest: Color(0xFF2B2B2B),
  );

  static const ColorScheme midnight = ColorScheme(
    brightness: Brightness.dark,
    primary: Color(0xFFE8E8E8), // Neutral default for this theme
    onPrimary: Color(0xFF111111),
    primaryContainer: Color(0xFF2A2A2A),
    onPrimaryContainer: Colors.white,
    secondary: Color(0xFFBDBDBD),
    onSecondary: Color(0xFF0A0A0A),
    secondaryContainer: Color(0xFF242424),
    onSecondaryContainer: Color(0xFFF5F5F5),
    error: Color(0xFFCF6679),
    onError: Colors.black,
    surface: Color(0xFF000000), // Pure OLED black
    onSurface: Colors.white,
    onSurfaceVariant: Color(0xFFA1A1AA),
    outline: Color(0xFF2A2A2A),
    outlineVariant: Color(0xFF1C1C1C),
    surfaceContainerLowest: Color(0xFF000000),
    surfaceContainerLow: Color(0xFF0A0A0A),
    surfaceContainer: Color(0xFF141414),
    surfaceContainerHigh: Color(0xFF101010),
    surfaceContainerHighest: Color(0xFF1E1E1E),
  );

  static const ColorScheme sepia = ColorScheme(
    brightness: Brightness.light,
    primary: Color(0xFF3B2A18), // Warm neutral default for this theme
    onPrimary: Colors.white,
    primaryContainer: Color(0xFFEADBC4),
    onPrimaryContainer: Color(0xFF2C2416),
    secondary: Color(0xFF6B4A2A),
    onSecondary: Colors.white,
    secondaryContainer: Color(0xFFE3D0B4),
    onSecondaryContainer: Color(0xFF2C2416),
    error: Color(0xFFB3261E),
    onError: Colors.white,
    surface: Color(0xFFF5E8D3),
    onSurface: Color(0xFF2D2319),
    onSurfaceVariant: Color(0xFF6E5843),
    outline: Color(0xFFCBB593),
    outlineVariant: Color(0xFFE0CDAE),
    surfaceContainerLowest: Color(0xFFFFFDF8),
    surfaceContainerLow: Color(0xFFFBF2E3),
    surfaceContainer: Color(0xFFEBD9BC),
    surfaceContainerHigh: Color(0xFFF7ECDA),
    surfaceContainerHighest: Color(0xFFDFC9A5),
  );
}

extension AppColorSchemeX on ColorScheme {
  Color get codeColor => brightness == Brightness.dark
      ? const Color(0xFFE5C07B) // Warm amber/gold for dark mode
      : const Color(0xFFB58900); // Warm amber/gold for light mode
}
