import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/core/presentation/utils/locale_date_time.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

/// Plan 463 / D4 — the locale is resolved by the formatter, so a call site
/// cannot silently print an English month name inside an Arabic interface.
void main() {
  testWidgets('absolute dates follow the active app locale', (tester) async {
    final instant = DateTime(2026, 12, 31, 18, 5);

    Future<String> renderIn(Locale locale) async {
      late String formatted;
      await tester.pumpWidget(
        MaterialApp(
          locale: locale,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Builder(
            builder: (context) {
              formatted = formatLocaleDateTime(context, instant, 'EEEE, MMMM d');
              return const SizedBox.shrink();
            },
          ),
        ),
      );
      return formatted;
    }

    final english = await renderIn(const Locale('en'));
    final arabic = await renderIn(const Locale('ar'));

    expect(english, contains('December'));
    expect(arabic, isNot(contains('December')));
    expect(arabic, isNot(english));
    // Arabic renders its own month and weekday names, not a Latin fallback.
    expect(arabic.runes.any((rune) => rune > 0x0600), isTrue);
  });

  testWidgets('a contextless caller can pass the resolved locale', (
    tester,
  ) async {
    final instant = DateTime(2026, 1, 2, 9, 30);
    String? formatted;
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Builder(
          builder: (context) {
            formatted = formatLocaleDateTimeForLocale(
              Localizations.localeOf(context),
              instant,
              'MMM d',
            );
            return const SizedBox.shrink();
          },
        ),
      ),
    );

    expect(formatted, isNotNull);
    expect(formatted, isNot(contains('Jan')));
  });
}
