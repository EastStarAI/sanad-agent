import 'package:flutter/material.dart';

/// The one mapping from a declared thinking option to its level colour.
///
/// Returns `null` for anything that names no known level: a token budget, an
/// opaque or custom id, or no selection. The caller then keeps its neutral
/// colour, so the interface never claims a tier the route did not declare.
Color? thinkingLevelColor(
  Brightness brightness, {
  required String? optionId,
  bool isOff = false,
  bool isBudget = false,
}) {
  if (isBudget && !isOff) return null;
  final colors = switch (isOff ? 'off' : optionId?.trim().toLowerCase()) {
    'off' || 'none' => (dark: const Color(0xFF8A8A8A), light: const Color(0xFF4B5563)),
    'minimal' || 'low' => (dark: const Color(0xFF34D399), light: const Color(0xFF065F46)),
    // A binary `on` is an active but ungraded choice, so it takes the middle.
    'medium' || 'on' => (dark: const Color(0xFF60A5FA), light: const Color(0xFF1D4ED8)),
    'high' => (dark: const Color(0xFFA78BFA), light: const Color(0xFF6D28D9)),
    'xhigh' => (dark: const Color(0xFFFBBF24), light: const Color(0xFF92400E)),
    'max' => (dark: const Color(0xFFFB7185), light: const Color(0xFF9F1239)),
    _ => null,
  };
  return brightness == Brightness.dark ? colors?.dark : colors?.light;
}
