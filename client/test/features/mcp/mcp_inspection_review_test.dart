import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/mcp/domain/models/mcp_runtime_models.dart';
import 'package:sanad_client/features/mcp/domain/models/mcp_server_config.dart';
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
      expect(find.textContaining('not_required'), findsNothing);
    }
  });

  testWidgets('every auth_state and unknown values render localized without raw codes', (
    tester,
  ) async {
    for (final locale in const [Locale('en'), Locale('ar')]) {
      final l10n = await AppLocalizations.delegate.load(locale);
      final expectedAuthStates = {
        'not_required': l10n.mcpAuthStateNotRequired,
        'approved': l10n.mcpAuthStateApproved,
        'authorization_required': l10n.mcpAuthStateAuthorizationRequired,
        'error': l10n.mcpAuthStateError,
        'unexpected_wire_state': l10n.mcpUnknown,
      };
      for (final entry in expectedAuthStates.entries) {
        final result = McpServerInspection(
          name: 'srv',
          success: false,
          tools: const [],
          authState: entry.key,
          transport: McpTransportType.auto,
          error: 'SocketException: raw failure details',
        );
        await pumpReview(tester, result, locale);
        expect(find.textContaining('not_required'), findsNothing);
        expect(find.textContaining('authorization_required'), findsNothing);
        expect(find.textContaining('unexpected_wire_state'), findsNothing);
        expect(find.textContaining('SocketException'), findsNothing);
        expect(
          find.text(l10n.mcpInspectionAuthentication(entry.value)),
          findsOneWidget,
        );
        if (locale.languageCode == 'ar') {
          expect(find.textContaining('Auto-detect'), findsNothing);
        }
        expect(
          find.text(l10n.mcpInspectionTransport(l10n.mcpAutoDetect)),
          findsOneWidget,
        );
      }
      final expectedTransports = {
        McpTransportType.auto: l10n.mcpAutoDetect,
        McpTransportType.streamableHttp: l10n.mcpTransportStreamableHttp,
        McpTransportType.sse: l10n.mcpTransportSse,
        McpTransportType.stdio: l10n.mcpTransportStdio,
        null: l10n.mcpUnknown,
      };
      for (final entry in expectedTransports.entries) {
        await pumpReview(
          tester,
          McpServerInspection(
            name: 'srv',
            success: false,
            tools: const [],
            transport: entry.key,
            error: 'raw non-sign-in failure',
            errorCode: 'unknown_wire_code',
          ),
          locale,
        );
        expect(find.text(l10n.mcpConnectionFailed), findsOneWidget);
        expect(find.textContaining('raw non-sign-in failure'), findsNothing);
        expect(find.textContaining('unknown_wire_code'), findsNothing);
        expect(
          find.text(l10n.mcpInspectionTransport(entry.value)),
          findsOneWidget,
        );
      }
      await pumpReview(
        tester,
        const McpServerInspection(
          name: 'srv',
          success: false,
          tools: [],
          errorCode: 'timeout',
        ),
        locale,
      );
      expect(find.text(l10n.mcpServerTimedOut), findsOneWidget);
    }
  });
}
