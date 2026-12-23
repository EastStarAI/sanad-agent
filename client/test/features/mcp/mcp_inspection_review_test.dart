import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/mcp/domain/models/mcp_runtime_models.dart';
import 'package:sanad_client/features/mcp/presentation/widgets/mcp_inspection_review.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

void main() {
  Future<void> pumpReview(
    WidgetTester tester,
    McpServerInspection result,
    Locale locale,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        locale: locale,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: const [Locale('en'), Locale('ar')],
        home: Scaffold(
          body: McpInspectionReview(
            result: result,
            disabledTools: const {},
            onToolToggled: (_, _) {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('a sign-in failure shows one localized line, never the raw chain', (
    tester,
  ) async {
    const raw =
        'McpError : Failed to connect after 3 attempts to '
        'http://bad-host-74.invalid:59081/mcp - 401 - '
        '{"error":"unauthorized"}';
    final result = McpServerInspection(
      name: 'badmeta',
      success: false,
      tools: const [],
      error: raw,
    );
    for (final locale in const [Locale('en'), Locale('ar')]) {
      await pumpReview(tester, result, locale);
      final l10n = await AppLocalizations.delegate.load(locale);
      expect(find.text(l10n.mcpSignInUnusable), findsOneWidget);
      expect(find.textContaining('McpError'), findsNothing);
      expect(find.textContaining('401'), findsNothing);
      expect(find.textContaining('bad-host-74'), findsNothing);
    }
  });
}
