import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/provider_setup/presentation/widgets/add_provider/add_provider_widgets.dart';
import 'package:sanad_client/features/settings/presentation/widgets/settings_pages/provider_manage_page.dart';
import 'package:sanad_client/features/settings/presentation/widgets/settings_pages/models_change_shell.dart';
import 'package:sanad_client/features/settings/presentation/widgets/settings_pages/models_page_widgets.dart';
import 'package:sanad_client/shared/widgets/picker/picker.dart';

import 'support/models_page_fixtures.dart';

Map<String, dynamic> _phoneInstance({
  required String id,
  required String name,
  required String templateId,
  bool isDefault = false,
}) => {
  'id': id,
  'template_id': templateId,
  'display_name': name,
  'protocol': 'openai_compatible',
  'auth_method': 'api_key',
  'base_url': templateId == 'ollama' ? 'http://localhost:11434/v1' : 'https://opencode.ai/zen/v1',
  'default_model': templateId == 'ollama' ? 'llama3' : 'kimi-k2.7-code',
  'status': 'ready',
  'is_default': isDefault,
  'config_revision': 1,
  'credential_revision': 1,
  'abilities': [
    {'ability': 'chat', 'enabled': true, 'executable': true},
  ],
};

void main() {
  for (final width in [360.0, 390.0, 402.0]) {
    for (final locale in const [Locale('en'), Locale('ar')]) {
      testWidgets('phone ${width.toInt()}px $locale keeps all controls tappable', (
        tester,
      ) async {
        final instances = [
          _phoneInstance(
            id: 'go',
            name: 'OpenCode Go',
            templateId: 'opencode-go',
            isDefault: true,
          ),
          _phoneInstance(id: 'ollama', name: 'Ollama', templateId: 'ollama'),
        ];
        final setup = FakeProviderSetup(
          templates: providerTemplates(),
          instances: instances,
        );
        final settings = FakeModelsSettings(failover: true);
        await pumpModelsPage(
          tester,
          size: Size(width, 844),
          locale: locale,
          setup: setup,
          settings: settings,
        );

        Future<Finder> reveal(Key key) async {
          final finder = find.byKey(key);
          expect(finder, findsOneWidget, reason: '$key');
          await tester.ensureVisible(finder);
          await tester.pump();
          expect(finder.hitTestable(), findsOneWidget, reason: '$key');
          return finder;
        }

        await reveal(ModelsPageKeys.addProvider);
        await tester.tap(find.byKey(ModelsPageKeys.addProvider));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.byKey(const Key('add_provider_sheet')), findsOneWidget);
        expect(find.byType(PickerWindow), findsOneWidget);
        final allChip = find.byKey(const Key('add_provider_filter_all'));
        expect(allChip.hitTestable(), findsOneWidget);
        expect(
          tester
              .widget<AddProviderChip>(
                find.ancestor(of: allChip, matching: find.byType(AddProviderChip)),
              )
              .selected,
          isTrue,
        );
        expect(
          find.byKey(const Key('add_provider_pick_row_opencode-go')),
          findsOneWidget,
        );
        await reveal(const Key('add_provider_close'));
        await tester.tap(find.byKey(const Key('add_provider_close')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pump();

        await reveal(ModelsPageKeys.taskAction('chat'));
        await tester.tap(find.byKey(ModelsPageKeys.taskAction('chat')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.byKey(ModelsChangeKeys.chatSheet), findsOneWidget);
        await reveal(const Key('models_change_close'));
        await tester.tap(find.byKey(const Key('models_change_close')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));

        for (final providerId in ['sanad', 'ollama', 'go', 'openai']) {
          await reveal(ModelsPageKeys.providerAction(providerId));
        }
        await reveal(ModelsPageKeys.providerAction('go'));
        await tester.tap(find.byKey(ModelsPageKeys.providerAction('go')));
        await tester.pump();
        // The entering route can still put the RTL leading edge offscreen.
        await tester.pump(const Duration(milliseconds: 500));
        expect(find.byType(ProviderManagePage), findsOneWidget);
        final back = find.byKey(ProviderManageKeys.back);
        expect(back.hitTestable(), findsOneWidget);
        await tester.tap(back);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        await tester.pump();
        expect(find.byType(ProviderManagePage), findsNothing);

        for (final filter in [
          'all',
          'chat',
          'transcription',
          'read_aloud',
          'search',
          'image_generation',
        ]) {
          await reveal(ModelsPageKeys.filter(filter));
        }
        await tester.ensureVisible(
          find.byKey(ModelsPageKeys.filter('transcription')),
        );
        await tester.pump();
        await tester.tap(find.byKey(ModelsPageKeys.filter('transcription')));
        await tester.pump();
        expect(find.byKey(ModelsPageKeys.providerRow('sanad')), findsOneWidget);
        expect(find.byKey(ModelsPageKeys.providerRow('openai')), findsOneWidget);
        await reveal(ModelsPageKeys.filter('all'));
        await tester.tap(find.byKey(ModelsPageKeys.filter('all')));
        await tester.pump();
        expect(find.byKey(ModelsPageKeys.providerRow('go')), findsOneWidget);
        expect(find.byKey(ModelsPageKeys.providerRow('ollama')), findsOneWidget);

        await reveal(ModelsPageKeys.taskAction('search'));
        await tester.tap(find.byKey(ModelsPageKeys.taskAction('search')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.byKey(ModelsChangeKeys.searchSheet), findsOneWidget);
        await reveal(const Key('picker_window_close_btn'));
        await tester.tap(find.byKey(const Key('picker_window_close_btn')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        await reveal(ModelsPageKeys.taskAction('transcription'));

        const failoverKey = Key('models_auto_failover_switch');
        await reveal(failoverKey);
        await tester.tap(find.byKey(failoverKey));
        await tester.pump();
        expect(settings.updates, [
          {'provider_auto_failover_enabled': false},
        ]);
        expect(settings.updates.length, 1);
      });
    }
  }

  testWidgets('phone Add provider is the shared picker sheet and pulls down closed', (
    tester,
  ) async {
    final setup = FakeProviderSetup(
      templates: providerTemplates(),
      instances: instanceJsons(),
    );
    await pumpModelsPage(tester, size: const Size(390, 844), setup: setup);
    await tester.ensureVisible(find.byKey(ModelsPageKeys.addProvider));
    await tester.pump();
    await tester.tap(find.byKey(ModelsPageKeys.addProvider));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byType(PickerWindow), findsOneWidget);
    expect(find.byKey(const Key('add_provider_sheet')), findsOneWidget);

    await tester.fling(
      find.byKey(const Key('add_provider_header_title')),
      const Offset(0, 600),
      1200,
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump();
    expect(find.byKey(const Key('add_provider_sheet')), findsNothing);
    expect(find.byKey(ModelsPageKeys.addProvider), findsOneWidget);
  });
}
