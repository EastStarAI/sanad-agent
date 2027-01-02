import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:sanad_client/core/navigation/app_routes.dart';
import 'package:sanad_client/features/devices/data/device_command_client.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/provider_setup/data/models/model_cache_snapshot_dto.dart';
import 'package:sanad_client/features/provider_setup/presentation/widgets/add_provider/add_provider_flow.dart';
import 'package:sanad_client/features/settings/data/provider_page_client.dart';
import 'package:sanad_client/features/settings/presentation/widgets/settings_pages/models_change_shell.dart';
import 'package:sanad_client/features/settings/presentation/widgets/settings_pages/models_page_widgets.dart';
import 'package:sanad_client/features/settings/presentation/widgets/settings_pages/provider_manage_page.dart';
import 'package:sanad_client/features/settings/presentation/widgets/settings_pages/providers_page.dart';
import 'package:sanad_client/features/settings/presentation/widgets/settings_widgets.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:sanad_client/shared/widgets/picker/picker.dart';

import '../../helpers/pump_app.dart';
import 'support/models_page_fixtures.dart';

class _TwoDeviceCommands extends Fake implements DeviceCommandClient {
  _TwoDeviceCommands({required this.gateA});

  final Completer<Map<String, dynamic>> gateA;

  @override
  Future<Map<String, dynamic>> request({
    required DeviceConfig device,
    required String command,
    required String expectedEvent,
    Set<String>? acceptedEvents,
    Map<String, dynamic> payload = const {},
    Duration timeout = const Duration(seconds: 10),
    bool Function(Map<String, dynamic> payload)? payloadMatches,
  }) {
    if (device.id == 'dev-a') return gateA.future;
    return Future.value(modelsPayload(page: pageJson()));
  }
}

Map<String, dynamic> _sttStatus() => {
  'event': 'stt_status',
  'selected': 'whisper-ar',
  'models': [
    {
      'id': 'whisper-ar',
      'name': 'Whisper Arabic',
      'hosted': true,
      'installed': true,
      'size_bytes': 874000000,
    },
  ],
};

void main() {
  AppLocalizations l10nOf(WidgetTester tester) => AppLocalizations.of(tester.element(find.byType(ProvidersPage)))!;
  double providerCardTop(WidgetTester tester) => tester.getTopLeft(find.byKey(ModelsPageKeys.providersCard)).dy;

  testWidgets('shows title, selected-device caption and both sections in order', (
    tester,
  ) async {
    final result = await pumpModelsPage(tester);
    final l10n = l10nOf(tester);

    expect(find.text(l10n.providersTitle), findsOneWidget);
    expect(find.text(l10n.modelsAndProvidersCaption('Mac Desk')), findsOneWidget);
    expect(find.text(l10n.modelsSectionTasks), findsOneWidget);
    expect(find.text(l10n.modelsSectionProviders), findsOneWidget);
    final taskY = tester.getTopLeft(find.text(l10n.modelsSectionTasks)).dy;
    final addY = tester.getTopLeft(find.byKey(ModelsPageKeys.addProvider)).dy;
    final providersY = tester.getTopLeft(find.text(l10n.modelsSectionProviders)).dy;
    expect(taskY, lessThan(providersY));
    expect(providersY, lessThan(providerCardTop(tester)));
    expect(addY, lessThan(providerCardTop(tester)));
    expect(
      tester.getTopLeft(find.byKey(ModelsPageKeys.addProvider)).dx,
      greaterThanOrEqualTo(
        tester.getTopRight(find.text(l10n.modelsSectionProviders)).dx,
      ),
    );
    final addButton = tester.widget<FilledButton>(
      find.byKey(ModelsPageKeys.addProvider),
    );
    expect(addButton.style?.foregroundColor?.resolve({}), Colors.white);
    expect(result.commands.payloads, [
      {ProviderPageClient.includePageField: true},
    ]);
  });

  testWidgets('place badges remain readable on the light models page', (tester) async {
    final theme = ThemeData.light();
    await pumpModelsPage(tester, theme: theme);
    final l10n = l10nOf(tester);
    for (final label in [l10n.modelsPlaceInsideSanad, l10n.modelsPlaceLocal]) {
      final badge = find.text(label).first;
      final ink = tester.widget<Text>(badge).style!.color!;
      final box = tester.widget<Container>(find.ancestor(of: badge, matching: find.byType(Container)).first);
      final fill = (box.decoration! as BoxDecoration).color!;
      final bg = Color.alphaBlend(fill, theme.colorScheme.surfaceContainerLow);
      final a = Color.alphaBlend(ink, bg).computeLuminance();
      final b = bg.computeLuminance();
      expect(a > b ? (a + .05) / (b + .05) : (b + .05) / (a + .05), greaterThanOrEqualTo(4.5));
    }
  });

  for (final brightness in Brightness.values) {
    testWidgets('cards share chrome and abilities are legible in $brightness', (
      tester,
    ) async {
      final theme = ThemeData(brightness: brightness);
      await pumpModelsPage(tester, theme: theme);
      final dark = brightness == Brightness.dark;
      // No models-page palette any more: every card is the plain
      // SettingsCard (opaque here, no custom background in this harness).
      final surface = theme.cardTheme.color ?? theme.colorScheme.surfaceContainerLow;
      for (final anchor in [
        find.byKey(ModelsPageKeys.taskRow('chat')),
        find.byKey(ModelsPageKeys.providerRow('go')),
        find.byKey(const Key('models_auto_failover_switch')),
      ]) {
        final card = find.ancestor(of: anchor, matching: find.byType(SettingsCard));
        final material = tester.widget<Material>(
          find
              .descendant(
                of: card,
                matching: find.byType(Material),
              )
              .first,
        );
        expect(material.color, surface);
        final frame = material.child! as Container;
        expect(
          ((frame.decoration! as BoxDecoration).border! as Border).top.color,
          theme.colorScheme.outline.withValues(alpha: 0.15),
        );
      }
      final chip = tester.widget<Container>(find.byKey(const Key('models_provider_ability_chat')).first);
      final fill = (chip.decoration! as BoxDecoration).color!;
      final ink = (chip.child! as Text).style!.color!;
      if (dark) {
        expect(fill, const Color(0xFF3A3A3A));
        expect(ink, const Color(0xFFCFCFCF));
      }
      final bg = Color.alphaBlend(fill, surface).computeLuminance();
      final fg = ink.computeLuminance();
      expect(fg > bg ? (fg + .05) / (bg + .05) : (bg + .05) / (fg + .05), greaterThanOrEqualTo(4.5));
    });
  }

  testWidgets('task rows follow Agent order and unexecutable rows say coming soon', (
    tester,
  ) async {
    await pumpModelsPage(tester);
    final l10n = l10nOf(tester);
    final order = [
      'chat',
      'transcription',
      'read_aloud',
      'search',
      'image_generation',
      'realtime',
    ];
    var previous = -1.0;
    for (final ability in order) {
      final y = tester.getTopLeft(find.byKey(ModelsPageKeys.taskRow(ability))).dy;
      expect(y, greaterThan(previous), reason: '$ability order');
      previous = y;
    }
    expect(find.text(l10n.modelsTaskRealtime), findsOneWidget);
    expect(
      find.byKey(ModelsPageKeys.taskRow('realtime')),
      findsOneWidget,
    );
    for (final ability in ['read_aloud', 'image_generation', 'realtime']) {
      expect(
        tester.widget<Text>(find.byKey(ModelsPageKeys.taskValue(ability))).data,
        l10n.modelsComingSoon,
      );
      expect(find.byKey(ModelsPageKeys.taskAction(ability)), findsNothing);
      expect(find.byKey(ModelsPageKeys.taskPlace(ability)), findsNothing);
    }
  });

  testWidgets('not-chosen tasks offer Choose and never claim a place', (
    tester,
  ) async {
    await pumpModelsPage(
      tester,
      payload: modelsPayload(
        page: pageJson(chatChosen: false, transcriptionChosen: false),
      ),
    );
    final l10n = l10nOf(tester);
    for (final ability in ['chat', 'transcription']) {
      expect(
        tester.widget<Text>(find.byKey(ModelsPageKeys.taskValue(ability))).data,
        l10n.modelsNotChosenYet,
      );
      expect(find.byKey(ModelsPageKeys.taskAction(ability)), findsOneWidget);
      expect(find.byKey(ModelsPageKeys.taskPlace(ability)), findsNothing);
    }
    expect(find.text(l10n.modelsActionChoose), findsNWidgets(2));
  });

  testWidgets('transcription not-ready carries the Agent reason and keeps Sanad Models', (
    tester,
  ) async {
    final dictation = modelsDictation();
    await pumpModelsPage(
      tester,
      dictation: dictation.cubit,
      payload: modelsPayload(
        page: pageJson(transcriptionNotReadyReason: 'dictation_disabled'),
      ),
    );
    final l10n = l10nOf(tester);
    expect(
      tester.widget<Text>(find.byKey(ModelsPageKeys.taskValue('transcription'))).data,
      l10n.dictationDisabled,
    );
    expect(find.byKey(ModelsPageKeys.taskAction('transcription')), findsNothing);
    expect(find.byKey(ModelsPageKeys.taskPlace('transcription')), findsNothing);

    await tester.tap(find.byKey(ModelsPageKeys.providerAction('sanad')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byKey(ModelsChangeKeys.transcriptionSheet), findsOneWidget);
    dictation.transport.controller.add(_sttStatus());
    await tester.pump();
    await tester.pump();
    await tester.tap(find.byKey(const Key('picker_window_close_btn')));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump();
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('decisions row appears only when used and never has an action', (
    tester,
  ) async {
    await pumpModelsPage(tester);
    expect(find.byKey(ModelsPageKeys.taskRow('decisions')), findsNothing);
    await pumpModelsPage(
      tester,
      payload: modelsPayload(page: pageJson(decisionsUsed: true)),
    );
    final l10n = l10nOf(tester);
    expect(find.byKey(ModelsPageKeys.taskRow('decisions')), findsOneWidget);
    expect(find.text(l10n.modelsTaskDecisions), findsOneWidget);
    expect(
      tester.widget<Text>(find.byKey(ModelsPageKeys.taskValue('decisions'))).data,
      l10n.modelsFromProvider('glm-5', 'OpenCode Go'),
    );
    expect(find.byKey(ModelsPageKeys.taskAction('decisions')), findsNothing);
  });

  testWidgets('place badges, states, chips and unknown claims render from the projection', (
    tester,
  ) async {
    await pumpModelsPage(
      tester,
      payload: modelsPayload(
        page: pageJson(unknownPlaceProvider: 'mystery'),
      ),
    );
    final l10n = l10nOf(tester);
    expect(find.byKey(ModelsPageKeys.taskPlace('chat')), findsNothing);
    expect(find.byKey(ModelsPageKeys.taskPlace('transcription')), findsOneWidget);
    expect(find.text(l10n.modelsPlaceInsideSanad), findsWidgets);
    expect(find.text('Cloud'), findsNothing);
    expect(
      tester.widget<Text>(find.byKey(ModelsPageKeys.providerState('sanad'))).data,
      l10n.modelsInstalledCount(2),
    );
    // No connection-state word on a row, and no guessed secondary line.
    expect(find.byKey(ModelsPageKeys.providerState('ollama')), findsNothing);
    expect(find.byKey(ModelsPageKeys.providerState('go')), findsNothing);
    expect(find.byKey(ModelsPageKeys.providerState('openai')), findsNothing);
    expect(find.text(l10n.modelsStateConnected), findsNothing);
    expect(find.text(l10n.modelsStateOnDevice), findsNothing);
    expect(find.text(l10n.modelsStateSignIn), findsNothing);
    expect(find.text(l10n.modelsPlaceLocal), findsOneWidget);
    expect(find.byKey(ModelsPageKeys.providerPlace('ollama')), findsOneWidget);
    expect(find.byKey(ModelsPageKeys.providerPlace('go')), findsNothing);
    expect(find.byKey(ModelsPageKeys.providerPlace('openai')), findsNothing);
    expect(find.text(l10n.modelsActionModels), findsOneWidget);
    expect(find.text(l10n.modelsActionRelink), findsOneWidget);
    expect(find.text(l10n.modelsActionManage), findsNWidgets(3));
    expect(find.byKey(ModelsPageKeys.providerPlace('mystery')), findsNothing);
    expect(find.text('mystery_place'), findsNothing);
    expect(find.text('mystery_ability'), findsNothing);
    expect(find.byKey(ModelsPageKeys.providerState('mystery')), findsNothing);
  });

  testWidgets('filter chips label and narrow without writes', (tester) async {
    final result = await pumpModelsPage(tester);
    final l10n = l10nOf(tester);
    for (final label in [
      'all',
      'chat',
      'transcription',
      'read_aloud',
      'search',
      'image_generation',
    ]) {
      expect(find.byKey(ModelsPageKeys.filter(label)), findsOneWidget);
    }
    expect(find.text(l10n.modelsFilterAll), findsOneWidget);
    await tester.tap(find.byKey(ModelsPageKeys.filter('transcription')));
    await tester.pump();
    expect(find.byKey(ModelsPageKeys.providerRow('sanad')), findsOneWidget);
    expect(find.byKey(ModelsPageKeys.providerRow('openai')), findsOneWidget);
    expect(find.byKey(ModelsPageKeys.providerRow('go')), findsNothing);
    expect(find.byKey(ModelsPageKeys.providerRow('ollama')), findsNothing);
    await tester.tap(find.byKey(ModelsPageKeys.filter('read_aloud')));
    await tester.pump();
    expect(find.byKey(ModelsPageKeys.providerRow('openai')), findsOneWidget);
    expect(find.byKey(ModelsPageKeys.providerRow('sanad')), findsOneWidget);
    await tester.tap(find.byKey(ModelsPageKeys.filter('all')));
    await tester.pump();
    expect(find.byKey(ModelsPageKeys.providerRow('sanad')), findsOneWidget);
    expect(result.commands.commands, ['provider.instances.list']);
    expect(result.commands.payloads.single, {
      ProviderPageClient.includePageField: true,
    });
    expect(result.settings.updates, isEmpty);
  });

  testWidgets('Sanad row read-aloud chip follows the Agent abilities list', (tester) async {
    Finder sanadChip(String ability) => find.descendant(
      of: find.byKey(ModelsPageKeys.providerRow('sanad')),
      matching: find.byKey(Key('models_provider_ability_$ability')),
    );

    // The Agent states read aloud on Sanad's row and a cloud voice is
    // chosen: the capability is Sanad's, so the chip stays beside
    // transcription (no search chip), and the filter finds Sanad.
    await pumpModelsPage(
      tester,
      payload: modelsPayload(
        page: pageJson(
          readAloudTask: const {
            'ability': 'read_aloud',
            'state': 'chosen',
            'executable': true,
            'provider_instance_id': 'openai',
            'provider_name': 'OpenAI',
            'model': 'tts-1',
            'voice': 'alloy',
            'ready': true,
          },
        ),
      ),
    );
    final l10n = l10nOf(tester);
    expect(sanadChip('read_aloud'), findsOneWidget);
    expect(
      tester.widget<Text>(find.descendant(of: sanadChip('read_aloud'), matching: find.byType(Text))).data,
      l10n.modelsAbilitySpeech,
    );
    expect(sanadChip('search'), findsNothing);
    await tester.tap(find.byKey(ModelsPageKeys.filter('read_aloud')));
    await tester.pump();
    expect(find.byKey(ModelsPageKeys.providerRow('sanad')), findsOneWidget);
    expect(find.byKey(ModelsPageKeys.providerRow('openai')), findsOneWidget);

    // An older Agent states no read aloud on Sanad's row: no chip, and
    // the filter does not find Sanad under read aloud.
    await pumpModelsPage(
      tester,
      payload: modelsPayload(page: pageJson(sanadReadAloudAbility: false)),
    );
    expect(sanadChip('read_aloud'), findsNothing);
    await tester.tap(find.byKey(ModelsPageKeys.filter('read_aloud')));
    await tester.pump();
    expect(find.byKey(ModelsPageKeys.providerRow('sanad')), findsNothing);
    expect(find.byKey(ModelsPageKeys.providerRow('openai')), findsOneWidget);
  });

  testWidgets('older Agent answer renders chat-only from old instances', (
    tester,
  ) async {
    final result = await pumpModelsPage(
      tester,
      payload: modelsPayload(page: null, instances: oldInstanceJsons()),
    );
    final l10n = l10nOf(tester);
    expect(find.byKey(ModelsPageKeys.taskRow('chat')), findsOneWidget);
    expect(
      find.text(l10n.modelsFromProvider('kimi-k2.7-code', 'OpenCode Go')),
      findsOneWidget,
    );
    expect(find.byKey(ModelsPageKeys.taskRow('transcription')), findsNothing);
    expect(find.byKey(ModelsPageKeys.taskRow('search')), findsNothing);
    expect(find.byKey(ModelsPageKeys.taskPlace('chat')), findsNothing);
    expect(find.byKey(ModelsPageKeys.providerRow('go')), findsOneWidget);
    expect(find.byKey(ModelsPageKeys.providerRow('sanad')), findsNothing);
    expect(find.byKey(ModelsPageKeys.providerPlace('go')), findsNothing);
    expect(find.byKey(ModelsPageKeys.filter('chat')), findsOneWidget);
    expect(find.byKey(ModelsPageKeys.filter('transcription')), findsNothing);
    expect(find.byKey(ModelsPageKeys.addProvider), findsOneWidget);
    expect(result.commands.commands, ['provider.instances.list']);

    await pumpModelsPage(
      tester,
      payload: modelsPayload(page: null, instances: const []),
    );
    final l10n2 = l10nOf(tester);
    expect(
      tester.widget<Text>(find.byKey(ModelsPageKeys.taskValue('chat'))).data,
      l10n2.modelsNotChosenYet,
    );
    expect(find.byKey(ModelsPageKeys.taskAction('chat')), findsOneWidget);
  });

  testWidgets('loading shows title/caption only; offline Retry reloads', (
    tester,
  ) async {
    final gate = Completer<Map<String, dynamic>>();
    addTearDown(() {
      if (!gate.isCompleted) gate.complete(modelsPayload(page: pageJson()));
    });
    await pumpModelsPage(tester, gate: gate, settle: false);
    await tester.pump();
    final l10n = l10nOf(tester);
    expect(find.text(l10n.providersTitle), findsOneWidget);
    expect(find.text(l10n.modelsAndProvidersCaption('Mac Desk')), findsOneWidget);
    expect(find.byKey(ModelsPageKeys.loading), findsOneWidget);
    expect(find.byKey(ModelsPageKeys.taskRow('chat')), findsNothing);
    expect(find.byKey(ModelsPageKeys.addProvider), findsNothing);

    final commands = FakeModelsCommands(error: StateError('offline'));
    final settings = FakeModelsSettings();
    tester.view.physicalSize = const Size(1400, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await pumpTestApp(
      tester,
      child: ProvidersPage(
        device: modelsPageDevice,
        pageClient: ProviderPageClient(commands),
        settingsClient: settings,
      ),
    );
    await tester.pump();
    await tester.pump();
    expect(find.byKey(ModelsPageKeys.offline), findsOneWidget);
    expect(find.byKey(ModelsPageKeys.retry), findsOneWidget);
    commands.error = null;
    commands.response = modelsPayload(page: pageJson());
    await tester.tap(find.byKey(ModelsPageKeys.retry));
    await tester.pump();
    await tester.pump();
    await tester.pump();
    expect(find.byKey(ModelsPageKeys.offline), findsNothing);
    expect(find.byKey(ModelsPageKeys.taskRow('chat')), findsOneWidget);
    expect(commands.commands, [
      'provider.instances.list',
      'provider.instances.list',
    ]);
  });

  testWidgets('the loaded page does not offer a dead Add provider action offline', (tester) async {
    final device = DeviceConfig(id: modelsPageDevice.id, name: modelsPageDevice.name, isOnline: true);
    final pageClient = ProviderPageClient(FakeModelsCommands(response: modelsPayload(page: pageJson())));
    final settingsClient = FakeModelsSettings();
    final setupClient = FakeProviderSetup(templates: providerTemplates(), instances: instanceJsons());
    tester.view.physicalSize = const Size(1400, 2200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    Future<void> showPage(DeviceConfig device) async {
      await pumpTestApp(
        tester,
        child: ProvidersPage(
          device: device,
          pageClient: pageClient,
          settingsClient: settingsClient,
          providerSetupClient: setupClient,
        ),
      );
      await tester.pumpAndSettle();
    }

    await showPage(device);
    expect(find.byKey(ModelsPageKeys.addProvider), findsOneWidget);
    await showPage(device.copyWith(isOnline: false));
    expect(find.byKey(ModelsPageKeys.providersCard), findsOneWidget);
    expect(find.byKey(ModelsPageKeys.addProvider), findsNothing);
    await showPage(device);
    expect(find.byKey(ModelsPageKeys.addProvider), findsOneWidget);
  });

  testWidgets('search row shows today provider and Change opens search sheet', (
    tester,
  ) async {
    await pumpModelsPage(tester);
    final l10n = l10nOf(tester);
    expect(
      tester.widget<Text>(find.byKey(ModelsPageKeys.taskValue('search'))).data,
      l10n.modelsSearchReadyNoKey('DuckDuckGo'),
    );
    await tester.tap(find.byKey(ModelsPageKeys.taskAction('search')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byKey(ModelsChangeKeys.searchSheet), findsOneWidget);
    expect(find.byKey(ModelsChangeKeys.searchOptionDdg), findsOneWidget);
    expect(find.byKey(ModelsChangeKeys.searchOptionSerper), findsOneWidget);
    await tester.tap(find.byKey(const Key('picker_window_close_btn')));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump();

    for (final hasKey in [true, false]) {
      await pumpModelsPage(
        tester,
        payload: modelsPayload(
          page: pageJson(searchProvider: 'serper', searchHasKey: hasKey),
        ),
      );
      final l10n2 = l10nOf(tester);
      expect(
        tester.widget<Text>(find.byKey(ModelsPageKeys.taskValue('search'))).data,
        hasKey ? l10n2.modelsSearchReadyWithKey('Serper') : l10n2.modelsSearchNeedsKey('Serper'),
      );
    }
    await pumpModelsPage(
      tester,
      payload: modelsPayload(page: pageJson(searchUnknown: true)),
    );
    final l10n3 = l10nOf(tester);
    expect(
      tester.widget<Text>(find.byKey(ModelsPageKeys.taskValue('search'))).data,
      l10n3.modelsNotReady,
    );
    expect(find.byKey(ModelsPageKeys.taskAction('search')), findsNothing);
  });

  testWidgets('transcription Change and Sanad Models open their new sheets', (
    tester,
  ) async {
    final dictation = modelsDictation();
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1400, 2200);
    addTearDown(tester.view.reset);
    final router = GoRouter(routes: [
      GoRoute(
        path: '/',
        builder: (context, state) => Scaffold(
          body: ProvidersPage(
            device: modelsPageDevice,
            pageClient: ProviderPageClient(FakeModelsCommands(response: modelsPayload(page: pageJson()))),
            settingsClient: FakeModelsSettings(),
          ),
        ),
      ),
      GoRoute(path: AppRoutes.settings, builder: (context, state) => const Text('Unexpected settings route')),
    ]);
    addTearDown(router.dispose);
    await tester.pumpWidget(BlocProvider.value(
      value: dictation.cubit,
      child: MaterialApp.router(
        routerConfig: router,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
      ),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(ModelsPageKeys.taskAction('transcription')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byKey(ModelsChangeKeys.transcriptionSheet), findsOneWidget);
    dictation.transport.controller.add(_sttStatus());
    await tester.pump();
    await tester.pump();
    await tester.tap(find.byKey(const Key('picker_window_settings_btn')));
    await tester.pumpAndSettle();
    expect(find.byKey(ModelsChangeKeys.transcriptionSheet), findsNothing);
    expect(find.byType(ProvidersPage), findsOneWidget);
    expect(find.text('Unexpected settings route'), findsNothing);

    await tester.tap(find.byKey(ModelsPageKeys.providerAction('sanad')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byKey(ModelsChangeKeys.transcriptionSheet), findsOneWidget);
    dictation.transport.controller.add(_sttStatus());
    await tester.pump();
    await tester.pump();
    await tester.tap(find.byKey(const Key('picker_window_close_btn')));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump();
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('chat Change opens the chat sheet; Add opens the add-provider picker; Manage opens the manage page', (
    tester,
  ) async {
    final setup = FakeProviderSetup(
      templates: providerTemplates(),
      instances: instanceJsons(),
      snapshot: ModelCacheSnapshotDto.fromJson(const {
        'instances': [
          {
            'id': 'go',
            'display_name': 'OpenCode Go',
            'status': 'ready',
            'is_default': true,
            'cache_status': 'fetched',
            'models': [
              {'id': 'kimi-k2.7-code'},
              {'id': 'glm-5'},
            ],
          },
          {
            'id': 'ollama',
            'display_name': 'Ollama',
            'status': 'ready',
            'cache_status': 'fetched',
            'models': [
              {'id': 'llama3'},
            ],
          },
        ],
        'recent': [],
      }),
    );
    // Task 1277: opening Add reads the DictationCubit for the transcription
    // source choice, so this pump provides one.
    await pumpModelsPage(tester, setup: setup, dictation: modelsDictation().cubit);
    await tester.tap(find.byKey(ModelsPageKeys.taskAction('chat')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byKey(ModelsChangeKeys.chatSheet), findsOneWidget);
    expect(find.byKey(ModelsChangeKeys.group('go')), findsOneWidget);
    await tester.tap(find.byKey(const Key('models_change_close')));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump();

    await tester.tap(find.byKey(ModelsPageKeys.addProvider));
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.byKey(const Key('add_provider_dialog')), findsOneWidget);
    expect(
      find.byKey(const Key('add_provider_pick_row_opencode-go')),
      findsOneWidget,
    );
  });

  testWidgets('a page picker opens one Add flow with the page tasks and reloads when it closes', (
    tester,
  ) async {
    final dictation = modelsDictation();
    final setup = FakeProviderSetup(
      templates: providerTemplates(),
      instances: instanceJsons(),
      snapshot: ModelCacheSnapshotDto.fromJson(const {
        'instances': [
          {
            'id': 'go',
            'display_name': 'OpenCode Go',
            'status': 'ready',
            'is_default': true,
            'cache_status': 'fetched',
            'models': [
              {'id': 'kimi-k2.7-code'},
            ],
          },
        ],
        'recent': [],
      }),
    );
    final result = await pumpModelsPage(
      tester,
      setup: setup,
      dictation: dictation.cubit,
    );
    final expectedTaskCount = (pageJson()['tasks'] as List).length;
    int pageReads() => result.commands.payloads
        .where((payload) => payload[ProviderPageClient.includePageField] == true)
        .length;

    Future<void> verifyWindow({
      required String ability,
      required Finder opener,
      required Key addProviderKey,
    }) async {
      await tester.tap(opener);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(milliseconds: 300));
      final add = tester.widget<PickerAddProviderRow>(find.byKey(addProviderKey));
      add.onTap!();
      add.onTap!();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(seconds: 1));
      expect(find.byKey(const Key('add_provider_dialog'), skipOffstage: false), findsOneWidget);
      final flow = tester.widget<AddProviderFlow>(find.byType(AddProviderFlow));
      expect(
        flow.tasks.length,
        expectedTaskCount,
        reason: '$ability Add provider gets the page tasks',
      );
      final before = pageReads();
      await tester.tap(find.byKey(const Key('add_provider_close')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump(const Duration(seconds: 1));
      await tester.pump();
      await tester.pump();
      expect(find.byKey(const Key('add_provider_dialog')), findsNothing);
      expect(
        pageReads(),
        greaterThan(before),
        reason: '$ability add flow ending re-reads the page',
      );
    }

    await verifyWindow(
      ability: 'transcription',
      opener: find.byKey(ModelsPageKeys.taskAction('transcription')),
      addProviderKey: ModelsChangeKeys.transcriptionAddProvider,
    );
    await verifyWindow(
      ability: 'chat',
      opener: find.byKey(ModelsPageKeys.taskAction('chat')),
      addProviderKey: const Key('model_picker_add_provider'),
    );
    await verifyWindow(
      ability: 'search',
      opener: find.byKey(ModelsPageKeys.taskAction('search')),
      addProviderKey: ModelsChangeKeys.searchAddProvider,
    );
  });

  testWidgets('Manage opens the provider manage page for that instance', (
    tester,
  ) async {
    final setup = FakeProviderSetup(
      templates: providerTemplates(),
      instances: instanceJsons(),
    );
    await pumpModelsPage(tester, setup: setup);
    await tester.tap(find.byKey(ModelsPageKeys.providerAction('go')));
    await tester.pump();
    await tester.pump();
    expect(find.byType(ProviderManagePage), findsOneWidget);
    expect(find.text('OpenCode Go'), findsWidgets);
  });

  testWidgets('Choose opens the chat sheet and names the empty state', (
    tester,
  ) async {
    final page = pageJson(chatChosen: false);
    page['providers'] = [];
    await pumpModelsPage(
      tester,
      payload: modelsPayload(page: page),
      setup: FakeProviderSetup(templates: providerTemplates(), instances: const []),
    );
    await tester.tap(find.byKey(ModelsPageKeys.taskAction('chat')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byKey(ModelsChangeKeys.chatSheet), findsOneWidget);
    expect(find.byKey(ModelsChangeKeys.noProviders), findsOneWidget);
    await tester.tap(find.byKey(const Key('models_change_close')));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump();
  });

  testWidgets('auto failover switch is preserved and writes only when toggled', (
    tester,
  ) async {
    final settings = FakeModelsSettings(failover: true);
    final result = await pumpModelsPage(tester, settings: settings);
    expect(result.settings.updates, isEmpty);
    final switchFinder = find.byKey(const Key('models_auto_failover_switch'));
    expect(switchFinder, findsOneWidget);
    expect(
      tester.getTopLeft(switchFinder).dy,
      greaterThan(providerCardTop(tester)),
    );
    expect(tester.widget<SwitchListTile>(switchFinder).value, isTrue);
    await tester.tap(switchFinder);
    await tester.pump();
    expect(result.settings.updates, [
      {'provider_auto_failover_enabled': false},
    ]);
  });

  testWidgets('chat off renders chat not chosen and a Complete action', (
    tester,
  ) async {
    await pumpModelsPage(
      tester,
      payload: modelsPayload(
        page: pageJson(chatOff: true, chatChosen: false),
      ),
    );
    final l10n = l10nOf(tester);
    expect(
      tester.widget<Text>(find.byKey(ModelsPageKeys.taskValue('chat'))).data,
      l10n.modelsNotChosenYet,
    );
    expect(find.byKey(ModelsPageKeys.providerState('go')), findsNothing);
    expect(find.text(l10n.modelsActionComplete), findsOneWidget);
  });

  testWidgets('a late answer for the previous device never publishes over the new device', (
    tester,
  ) async {
    final gateA = Completer<Map<String, dynamic>>();
    final commands = _TwoDeviceCommands(gateA: gateA);
    tester.view.physicalSize = const Size(1400, 2200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final deviceA = DeviceConfig(id: 'dev-a', name: 'Desk A');
    final deviceB = DeviceConfig(id: 'dev-b', name: 'Desk B');
    ProvidersPage pageFor(DeviceConfig device) => ProvidersPage(
      key: const ValueKey('providers-page-two-device'),
      device: device,
      pageClient: ProviderPageClient(commands),
      settingsClient: FakeModelsSettings(),
      providerSetupClient: FakeProviderSetup(instances: const []),
    );
    await pumpTestApp(tester, child: pageFor(deviceA));
    await tester.pump();
    await pumpTestApp(tester, child: pageFor(deviceB));
    await tester.pump();
    await tester.pump();
    await tester.pump();
    final bTask = find.text(
      l10nOf(tester).modelsFromProvider('kimi-k2.7-code', 'OpenCode Go'),
    );
    expect(bTask, findsOneWidget);
    gateA.complete(modelsPayload(page: pageJson(chatChosen: false)));
    await tester.pump();
    await tester.pump();
    await tester.pump();
    expect(bTask, findsOneWidget);
    expect(find.text(l10nOf(tester).modelsNotChosenYet), findsNothing);
  });

  // Task 1426: returning from Manage re-reads the page quietly. While
  // that read is in flight the on-screen content, the scroll offset and
  // the active filter stay; only a device with no content yet (or a
  // device change) shows the full loading view.
  testWidgets('return from Manage keeps content, filter and scroll while re-reading', (
    tester,
  ) async {
    final setup = FakeProviderSetup(templates: providerTemplates(), instances: instanceJsons());
    final result = await pumpModelsPage(tester, setup: setup, size: const Size(1400, 900));
    await tester.tap(find.byKey(ModelsPageKeys.filter('chat')));
    await tester.pump();
    expect(find.byKey(ModelsPageKeys.providerRow('sanad')), findsNothing);
    await tester.ensureVisible(find.byKey(ModelsPageKeys.providerAction('go')));
    await tester.pump();
    final scrollable = find.descendant(of: find.byType(PageFrame), matching: find.byType(Scrollable));
    double offset() => tester.state<ScrollableState>(scrollable.first).position.pixels;
    final before = offset();
    expect(before, greaterThan(0));

    final gate = Completer<Map<String, dynamic>>();
    addTearDown(() {
      if (!gate.isCompleted) gate.complete(modelsPayload(page: pageJson()));
    });
    result.commands.gate = gate;
    await tester.tap(find.byKey(ModelsPageKeys.providerAction('go')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump();
    await tester.pump();
    expect(find.byType(ProviderManagePage), findsOneWidget);

    await tester.tap(find.byKey(ProviderManageKeys.back));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump();
    await tester.pump();
    // The second read is still in flight: no loading view, same place.
    expect(find.byKey(ModelsPageKeys.loading), findsNothing);
    expect(find.byKey(ModelsPageKeys.providerRow('go')), findsOneWidget);
    expect(find.byKey(ModelsPageKeys.providerRow('sanad')), findsNothing, reason: 'the chat filter stays');
    expect(offset(), closeTo(before, 0.5));

    gate.complete(modelsPayload(page: pageJson()));
    await tester.pump();
    await tester.pump();
    await tester.pump();
    expect(find.byKey(ModelsPageKeys.loading), findsNothing);
    expect(find.byKey(ModelsPageKeys.providerRow('go')), findsOneWidget);
    expect(find.byKey(ModelsPageKeys.providerRow('sanad')), findsNothing);
    expect(offset(), closeTo(before, 0.5));
    expect(tester.takeException(), isNull);
  });

  testWidgets('a provider deleted in Manage disappears on return; a rename shows in place', (
    tester,
  ) async {
    final result = await pumpModelsPage(
      tester,
      setup: FakeProviderSetup(templates: providerTemplates(), instances: instanceJsons()),
    );
    expect(find.byKey(ModelsPageKeys.providerRow('go')), findsOneWidget);
    expect(find.text('Ollama'), findsOneWidget);

    final page = pageJson();
    final providers = (page['providers'] as List).cast<Map<String, dynamic>>();
    providers.removeWhere((provider) => provider['id'] == 'go');
    providers.firstWhere((provider) => provider['id'] == 'ollama')['name'] = 'Ollama Local';
    result.commands.response = modelsPayload(page: page);

    await tester.tap(find.byKey(ModelsPageKeys.providerAction('go')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump();
    await tester.pump();
    expect(find.byType(ProviderManagePage), findsOneWidget);
    await tester.tap(find.byKey(ProviderManageKeys.back));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump();
    await tester.pump();
    await tester.pump();
    expect(find.byKey(ModelsPageKeys.providerRow('go')), findsNothing);
    expect(find.text('Ollama Local'), findsOneWidget);
    expect(find.text('Ollama'), findsNothing);
    expect(find.byKey(ModelsPageKeys.providerRow('openai')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('switching device shows the loading view while the new device reads', (
    tester,
  ) async {
    final commands = FakeModelsCommands(response: modelsPayload(page: pageJson()));
    tester.view.physicalSize = const Size(1400, 2200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final deviceA = DeviceConfig(id: 'dev-a', name: 'Desk A');
    final deviceB = DeviceConfig(id: 'dev-b', name: 'Desk B');
    ProvidersPage pageFor(DeviceConfig device) => ProvidersPage(
      key: const ValueKey('providers-page-device-switch'),
      device: device,
      pageClient: ProviderPageClient(commands),
      settingsClient: FakeModelsSettings(),
      providerSetupClient: FakeProviderSetup(instances: const []),
    );
    await pumpTestApp(tester, child: pageFor(deviceA));
    await tester.pump();
    await tester.pump();
    await tester.pump();
    expect(find.byKey(ModelsPageKeys.taskRow('chat')), findsOneWidget);

    final gate = Completer<Map<String, dynamic>>();
    addTearDown(() {
      if (!gate.isCompleted) gate.complete(modelsPayload(page: pageJson()));
    });
    commands.gate = gate;
    await pumpTestApp(tester, child: pageFor(deviceB));
    await tester.pump();
    await tester.pump();
    expect(find.byKey(ModelsPageKeys.loading), findsOneWidget);
    expect(find.byKey(ModelsPageKeys.taskRow('chat')), findsNothing);
    expect(find.text(l10nOf(tester).modelsAndProvidersCaption('Desk B')), findsOneWidget);

    gate.complete(modelsPayload(page: pageJson()));
    await tester.pump();
    await tester.pump();
    await tester.pump();
    expect(find.byKey(ModelsPageKeys.loading), findsNothing);
    expect(find.byKey(ModelsPageKeys.taskRow('chat')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Arabic locale renders the page copy in RTL', (tester) async {
    await pumpModelsPage(tester, locale: const Locale('ar'));
    final context = tester.element(find.byType(ProvidersPage));
    final l10n = l10nOf(tester);
    expect(Directionality.of(context), TextDirection.rtl);
    expect(find.text(l10n.providersTitle), findsOneWidget);
    expect(find.text(l10n.modelsAndProvidersCaption('Mac Desk')), findsOneWidget);
    expect(find.text(l10n.modelsSectionTasks), findsOneWidget);
    expect(find.text(l10n.modelsSectionProviders), findsOneWidget);
    expect(find.text(l10n.modelsTaskTranscription), findsOneWidget);
    expect(find.text(l10n.modelsPlaceInsideSanad), findsWidgets);
    expect(
      tester.getTopLeft(find.byKey(ModelsPageKeys.addProvider)).dx,
      lessThan(tester.getTopLeft(find.text(l10n.modelsSectionProviders)).dx),
    );
  });

  for (final width in [360.0, 402.0]) {
    for (final locale in const [Locale('en'), Locale('ar')]) {
      testWidgets(
        'phone ${width.toInt()} $locale: heading and Add share a line, '
        'filters one scrolling line, action beside the name',
        (tester) async {
          await pumpModelsPage(
            tester,
            size: Size(width, 1800),
            locale: locale,
          );
          final l10n = l10nOf(tester);

          expect(
            tester.getCenter(find.text(l10n.modelsSectionProviders)).dy,
            closeTo(
              tester.getCenter(find.byKey(ModelsPageKeys.addProvider)).dy,
              2,
            ),
          );
          // The Add button carries its plus icon before the label.
          expect(
            find.descendant(
              of: find.byKey(ModelsPageKeys.addProvider),
              matching: find.byIcon(Icons.add),
            ),
            findsOneWidget,
          );

          // Phone task rows: Change stands at the row end beside the name
          // and text, and the place mark sits under the text.
          final taskRowRect = tester.getRect(
            find.byKey(ModelsPageKeys.taskRow('transcription')),
          );
          final taskActionRect = tester.getRect(
            find.byKey(ModelsPageKeys.taskAction('transcription')),
          );
          expect(taskActionRect.top - taskRowRect.top, lessThan(24));
          expect(
            tester.getTopLeft(find.byKey(ModelsPageKeys.taskPlace('transcription'))).dy,
            greaterThan(
              tester
                  .getTopLeft(
                    find.byKey(ModelsPageKeys.taskValue('transcription')),
                  )
                  .dy,
            ),
          );

          expect(
            tester.getTopLeft(find.byKey(ModelsPageKeys.filter('all'))).dy,
            closeTo(
              tester
                  .getTopLeft(
                    find.byKey(ModelsPageKeys.filter('image_generation')),
                  )
                  .dy,
              2,
            ),
          );

          await tester.ensureVisible(
            find.byKey(ModelsPageKeys.providerAction('go')),
          );
          await tester.pump();
          final rowRect = tester.getRect(
            find.byKey(ModelsPageKeys.providerRow('go')),
          );
          final actionRect = tester.getRect(
            find.byKey(ModelsPageKeys.providerAction('go')),
          );
          // The action sits beside the name line, whole, inside the row.
          expect(actionRect.top - rowRect.top, lessThan(24));
          expect(actionRect.left, greaterThanOrEqualTo(rowRect.left));
          expect(actionRect.right, lessThanOrEqualTo(rowRect.right));
          final nameRect = tester.getRect(find.text('OpenCode Go'));
          expect(
            actionRect.overlaps(nameRect),
            isFalse,
            reason: 'the button must not cover the name',
          );
          // Row actions are white text on a thin frame, never accent text.
          final actionButton = tester.widget<OutlinedButton>(
            find.descendant(
              of: find.byKey(ModelsPageKeys.providerAction('go')),
              matching: find.byType(OutlinedButton),
            ),
          );
          expect(
            actionButton.style?.foregroundColor?.resolve(const {}),
            Theme.of(
              tester.element(find.byKey(ModelsPageKeys.providerAction('go'))),
            ).colorScheme.onSurface,
          );
          expect(tester.takeException(), isNull);
        },
      );
    }
  }

  for (final locale in const [Locale('en'), Locale('ar')]) {
    testWidgets('desktop 1100 $locale: fixed usage and action columns align', (
      tester,
    ) async {
      await pumpModelsPage(
        tester,
        size: const Size(1100, 1800),
        locale: locale,
      );
      final usageRects = [
        for (final id in ['sanad', 'ollama', 'go', 'openai'])
          tester.getRect(find.byKey(ModelsPageKeys.providerUsage(id))),
      ];
      final actionRects = [
        for (final id in ['sanad', 'ollama', 'go', 'openai'])
          tester.getRect(find.byKey(ModelsPageKeys.providerAction(id))),
      ];
      // Columns align on their logical start edges; buttons differ in
      // width by label, so the action column aligns on its end edge.
      final rtl =
          Directionality.of(
            tester.element(find.byKey(ModelsPageKeys.providerUsage('sanad'))),
          ) ==
          TextDirection.rtl;
      double startEdge(Rect r) => rtl ? r.right : r.left;
      double endEdge(Rect r) => rtl ? r.left : r.right;
      for (final rect in usageRects.skip(1)) {
        expect(startEdge(rect), closeTo(startEdge(usageRects.first), 0.5));
        expect(rect.width, closeTo(usageRects.first.width, 0.5));
      }
      for (final rect in actionRects.skip(1)) {
        expect(endEdge(rect), closeTo(endEdge(actionRects.first), 0.5));
      }
      // The free middle column sits between the name column and the action.
      if (rtl) {
        expect(
          usageRects.first.left,
          greaterThanOrEqualTo(actionRects.first.right - 0.5),
        );
      } else {
        expect(
          usageRects.first.right,
          lessThanOrEqualTo(actionRects.first.left + 0.5),
        );
      }
      expect(tester.takeException(), isNull);
    });
  }

  for (final locale in [const Locale('en'), const Locale('ar')]) {
    testWidgets('long provider row fits at 360 in $locale', (tester) async {
      const longName = 'A very long provider name that keeps going and going';
      const longAccount = 'a.very.long.account.name@some-long-domain.example.com';
      final page = pageJson();
      final providers = (page['providers'] as List).cast<Map<String, dynamic>>();
      providers[2] = providerJson(
        id: 'go',
        name: longName,
        place: 'cloud',
        state: 'ready',
        accountLabel: longAccount,
        isDefault: true,
      );
      await pumpModelsPage(
        tester,
        payload: modelsPayload(page: page),
        size: const Size(360, 1800),
        locale: locale,
      );
      final l10n = l10nOf(tester);

      await tester.ensureVisible(
        find.byKey(ModelsPageKeys.providerAction('go')),
      );
      await tester.pump();
      final nameWidget = tester.widget<Text>(find.text(longName));
      expect(nameWidget.overflow, TextOverflow.ellipsis);
      expect(nameWidget.maxLines, 1);
      final secondary = tester.widget<Text>(
        find.byKey(ModelsPageKeys.providerState('go')),
      );
      expect(secondary.data, longAccount);
      expect(secondary.overflow, TextOverflow.ellipsis);
      expect(find.text(l10n.modelsProviderDefault), findsOneWidget);

      final rowRect = tester.getRect(
        find.byKey(ModelsPageKeys.providerRow('go')),
      );
      final actionRect = tester.getRect(
        find.byKey(ModelsPageKeys.providerAction('go')),
      );
      expect(actionRect.width, greaterThan(80));
      expect(actionRect.left, greaterThanOrEqualTo(rowRect.left));
      expect(actionRect.right, lessThanOrEqualTo(rowRect.right));
      expect(tester.takeException(), isNull);
    });
  }

  // Task 1277: a transcription-only row (Deepgram) shows no model line and
  // no Default mark, even if the payload still carries a default model.
  testWidgets('transcription-only provider row shows no model or Default', (tester) async {
    final page = pageJson();
    final providers = (page['providers'] as List).cast<Map<String, dynamic>>();
    providers.add(
      providerJson(
        id: 'dg',
        name: 'Deepgram',
        templateId: 'deepgram',
        place: 'cloud',
        state: 'ready',
        chatEnabled: false,
        defaultModel: 'nova-3',
        isDefault: true,
        abilities: [
          {'ability': 'transcription', 'enabled': true, 'executable': false, 'wire': 'streaming'},
        ],
      ),
    );
    await pumpModelsPage(
      tester,
      payload: modelsPayload(page: page),
      size: const Size(402, 1800),
    );
    final l10n = l10nOf(tester);

    await tester.ensureVisible(find.byKey(ModelsPageKeys.providerRow('dg')));
    await tester.pump();
    expect(find.byKey(ModelsPageKeys.providerState('dg')), findsNothing);
    expect(find.text('nova-3'), findsNothing);
    expect(find.text(l10n.modelsProviderDefault), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
