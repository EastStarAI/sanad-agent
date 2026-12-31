import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/presentation/utils/tool_presentation_helper.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

void main() {
  test('the image row names the tool and shows the request, not the quality', () {
    const prompt = 'A red circle on a white table, soft morning light, seen from above';
    final event = CanonicalEvent(
      id: 'i1',
      kind: EventKind.toolCall,
      status: EventStatus.done,
      timestamp: DateTime(2026),
      tool: {
        'name': 'generate_image',
        'input': {'quality': 'low', 'prompt': prompt},
      },
    );

    for (final (code, title) in [
      ('en', 'Generate image'),
      ('ar', lookupAppLocalizations(const Locale('ar')).toolTitleGenerateImage),
    ]) {
      final isArabic = code == 'ar';
      expect(
        ToolPresentationHelper.displayToolTitle(event, l10n: lookupAppLocalizations(Locale(code)), isArabic: isArabic),
        title,
      );
      expect(ToolPresentationHelper.getEventTitle(event, isArabic: isArabic), '$title  $prompt');
    }
    expect(lookupAppLocalizations(const Locale('ar')).toolTitleGenerateImage, isNot('Generate image'));
  });
}
