import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/mcp/domain/models/mcp_server_config.dart';
import 'package:sanad_client/features/mcp/presentation/widgets/connector_failure_copy.dart';
import 'package:sanad_client/features/mcp/presentation/widgets/mcp_server_card.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

void main() {
  Future<void> pumpCard(
    WidgetTester tester, {
    required Locale locale,
    McpServerConfig? server,
    bool isConnected = false,
    bool inspected = false,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        locale: locale,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: const [Locale('en'), Locale('ar')],
        home: Scaffold(
          body: McpServerCard(
            server: server ?? McpServerConfig(name: 'card-server'),
            isConnected: isConnected,
            isConnecting: false,
            error: null,
            inspected: inspected,
            tools: const [],
            isExpanded: false,
            originLabel: null,
            showEdit: false,
            canEditCurrentSource: true,
            canTestOrEdit: true,
            canMutate: true,
            onToggleExpanded: () {},
            onToggleEnabled: (_) {},
            onToggleTool: (_, _) {},
            onTest: () {},
            onEdit: () {},
            onExport: () {},
            onEditJson: () {},
            onDelete: () {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  test('a missing secret argument maps to its own localized copy', () async {
    // The dash-leading token variant carries its own --flag=value guidance.
    final en = await AppLocalizations.delegate.load(const Locale('en'));
    final ar = await AppLocalizations.delegate.load(const Locale('ar'));
    expect(
      en.inspectionFailureMessage('secret_argument_required'),
      en.mcpSecretArgumentRequired,
    );
    expect(
      ar.inspectionFailureMessage('secret_argument_required'),
      ar.mcpSecretArgumentRequired,
    );
    expect(
      en.inspectionFailureMessage('secret_argument_required'),
      isNot(en.mcpConnectionFailed),
    );
    expect(
      en.inspectionFailureMessage('secret_flag_value_required'),
      en.mcpSecretFlagValueRequired,
    );
    expect(
      ar.inspectionFailureMessage('secret_flag_value_required'),
      ar.mcpSecretFlagValueRequired,
    );
    expect(en.mcpSecretFlagValueRequired, contains('--flag=value'));
    expect(ar.mcpSecretFlagValueRequired, contains('--flag=value'));
    expect(
      en.inspectionFailureMessage('unknown_code'),
      en.mcpConnectionFailed,
    );
  });

  testWidgets('transport, tool count, and status chips localize in both languages', (tester) async {
    for (final locale in const [Locale('en'), Locale('ar')]) {
      final l10n = await AppLocalizations.delegate.load(locale);
      for (final transport in McpTransportType.values) {
        await pumpCard(
          tester,
          locale: locale,
          server: McpServerConfig(name: 'card-server', transport: transport),
        );
        expect(
          find.text(l10n.mcpTransportLabel(transport)),
          findsOneWidget,
          reason: 'the $transport chip must come from the ARB files for $locale',
        );
      }

      await pumpCard(tester, locale: locale, inspected: false);
      expect(find.text(l10n.mcpNoInspectionResults), findsOneWidget);

      await pumpCard(tester, locale: locale, inspected: true);
      expect(
        find.text(l10n.disconnected),
        findsOneWidget,
        reason: 'an inspected card with no connection reads Disconnected for $locale',
      );
      expect(find.textContaining('tools'), locale.languageCode == 'en' ? findsOneWidget : findsNothing);
      expect(find.text(l10n.mcpToolsCount(0)), findsOneWidget);
    }
  });
}
