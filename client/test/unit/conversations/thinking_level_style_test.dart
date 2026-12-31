import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/core/theme/app_themes.dart';
import 'package:sanad_client/features/conversations/presentation/utils/thinking_level_style.dart';

void main() {
  const levels = <String, (int dark, int light)>{
    'off': (0xFF8A8A8A, 0xFF4B5563),
    'none': (0xFF8A8A8A, 0xFF4B5563),
    'minimal': (0xFF34D399, 0xFF065F46),
    'low': (0xFF34D399, 0xFF065F46),
    'medium': (0xFF60A5FA, 0xFF1D4ED8),
    'on': (0xFF60A5FA, 0xFF1D4ED8),
    'high': (0xFFA78BFA, 0xFF6D28D9),
    'xhigh': (0xFFFBBF24, 0xFF92400E),
    ' MAX ': (0xFFFB7185, 0xFF9F1239),
  };

  test('each known level has its approved dark and light colour', () {
    for (final MapEntry(key: id, value: colors) in levels.entries) {
      expect(thinkingLevelColor(Brightness.dark, optionId: id), Color(colors.$1), reason: '$id dark');
      expect(thinkingLevelColor(Brightness.light, optionId: id), Color(colors.$2), reason: '$id light');
    }
  });

  test('an unknown or budget level stays neutral and never takes a tier', () {
    for (final id in [null, '', 'balanced', 'auto', 'ultra', 'highest', '8192']) {
      expect(thinkingLevelColor(Brightness.dark, optionId: id), isNull, reason: '$id');
    }
    expect(thinkingLevelColor(Brightness.dark, optionId: 'high', isBudget: true), isNull);
    expect(
      thinkingLevelColor(Brightness.dark, optionId: 'disabled', isOff: true, isBudget: true),
      const Color(0xFF8A8A8A),
    );
  });

  test('every level is readable as text on the chip of every theme', () {
    for (final theme in [AppThemes.light, AppThemes.dark, AppThemes.midnight, AppThemes.sepia]) {
      final chip = Color.alphaBlend(
        theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.5),
        theme.colorScheme.surface,
      );
      for (final id in levels.keys) {
        final a = thinkingLevelColor(theme.brightness, optionId: id)!.computeLuminance() + 0.05;
        final b = chip.computeLuminance() + 0.05;
        expect(a > b ? a / b : b / a, greaterThanOrEqualTo(4.5), reason: '$id on $chip');
      }
    }
  });
}
