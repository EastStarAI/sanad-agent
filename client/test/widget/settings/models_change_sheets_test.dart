import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/core/presentation/bloc/appearance/appearance_state.dart';
import 'package:sanad_client/core/theme/app_themes.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/provider_setup/data/models/model_cache_snapshot_dto.dart';
import 'package:sanad_client/features/provider_setup/data/models/provider_ability_state_dto.dart';
import 'package:sanad_client/features/provider_setup/data/models/provider_template_dto.dart';
import 'package:sanad_client/features/provider_setup/data/provider_setup_client.dart';
import 'package:sanad_client/features/settings/presentation/widgets/settings_pages/models_image_generation_change_sheet.dart';
import 'package:sanad_client/features/settings/presentation/widgets/settings_pages/models_change_shell.dart';
import 'package:sanad_client/features/settings/presentation/widgets/settings_pages/models_page_widgets.dart';
import 'package:sanad_client/features/settings/data/device_settings_client.dart';
import 'package:sanad_client/features/settings/data/provider_page_client.dart';
import 'package:sanad_client/features/settings/presentation/widgets/settings_pages/providers_page.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:sanad_client/shared/widgets/glass_backdrop_filter.dart';
import 'package:sanad_client/shared/widgets/picker/picker.dart';

import 'support/models_change_screenshot_capture.dart';
import '../../helpers/pump_app.dart';
import 'support/models_page_fixtures.dart';

ModelCacheSnapshotDto _chatSnapshot() => ModelCacheSnapshotDto.fromJson(const {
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
        {'id': 'llama3.1'},
      ],
    },
    {
      'id': 'openai',
      'display_name': 'OpenAI',
      'status': 'ready',
      'cache_status': 'fetched',
      'models': [
        {'id': 'gpt-6.2-sol'},
      ],
    },
  ],
  'recent': [],
});

Map<String, dynamic> _sttStatus({
  String? selected,
  List<Map<String, dynamic>> models = const [],
  Map<String, dynamic>? install,
}) => {
  'event': 'stt_status',
  'selected': selected,
  'models': models,
  if (install != null) 'install': install,
};

ProviderTemplateDto _abilityTemplate({
  required String name,
  required String ability,
  String? wire,
}) => ProviderTemplateDto(
  name: name,
  displayName: name,
  description: 'Cloud models',
  authType: 'api_key',
  authFlow: 'api_key',
  apiMode: 'chat_completions',
  supportsModelFetch: true,
  disconnectable: true,
  fallbackModels: const [],
  aliases: const [],
  abilities: [ProviderAbilityDeclarationDto(ability: ability, wire: wire)],
);

Map<String, dynamic> _pageWithGroq() {
  final page = pageJson();
  page['providers'] = [
    ...(page['providers'] as List),
    providerJson(
      id: 'groq-1',
      name: 'Groq',
      templateId: 'groq',
      place: 'cloud',
      state: 'ready',
      abilities: const [
        {'ability': 'transcription', 'enabled': true, 'executable': true},
      ],
    ),
  ];
  return page;
}

Map<String, dynamic> _statusWithSource(Map<String, dynamic> source) => {
  'event': 'stt_status',
  'selected': 'whisper-ar',
  'models': [
    _model(id: 'whisper-ar', name: 'Whisper Arabic', installed: true),
  ],
  'source': source,
};

const _internalSource = {
  'source': 'internal',
  'provider_id': null,
  'provider_name': 'Sanad',
  'place': 'inside_sanad',
  'mode': 'batch',
  'language': 'ar',
};

Map<String, dynamic> _pageWithDeepgram() {
  final page = _pageWithGroq();
  page['providers'] = [
    ...(page['providers'] as List),
    providerJson(
      id: 'deepgram-1',
      name: 'Deepgram',
      templateId: 'deepgram',
      place: 'cloud',
      state: 'ready',
      abilities: const [
        {'ability': 'transcription', 'enabled': true, 'executable': true},
      ],
    ),
  ];
  return page;
}

const _deepgramSource = {
  'source': 'cloud',
  'provider_id': 'deepgram-1',
  'provider_name': 'Deepgram',
  'place': 'cloud',
  'mode': 'streaming',
  'language': 'ar',
};

const _groqSource = {
  'source': 'cloud',
  'provider_id': 'groq-1',
  'provider_name': 'Groq',
  'place': 'cloud',
  'mode': 'batch',
  'language': 'ar',
};

Map<String, dynamic> _model({
  required String id,
  required String name,
  bool installed = false,
  bool hosted = true,
  int sizeBytes = 100 * 1024 * 1024,
  String? badge,
}) => {
  'id': id,
  'name': name,
  'installed': installed,
  'hosted': hosted,
  'size_bytes': sizeBytes,
  if (badge != null) 'badge': badge,
};

Future<void> _frames(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
  await tester.pump();
}

Future<void> _openChat(WidgetTester tester, {double width = 390}) async {
  final action = find.byKey(ModelsPageKeys.taskAction('chat'));
  await tester.ensureVisible(action);
  await tester.pump();
  await tester.tap(action);
  await _frames(tester);
}

Future<void> _openTranscription(WidgetTester tester, {double width = 390}) async {
  final action = find.byKey(ModelsPageKeys.taskAction('transcription'));
  await tester.ensureVisible(action);
  await tester.pump();
  await tester.tap(action);
  await _frames(tester);
}

Future<void> _openImageGeneration(WidgetTester tester) async {
  final action = find.byKey(ModelsPageKeys.taskAction('image_generation'));
  await tester.ensureVisible(action);
  await tester.pump();
  await tester.tap(action);
  await _frames(tester);
}

Future<void> _openSearch(WidgetTester tester, {double width = 390}) async {
  final action = find.byKey(ModelsPageKeys.taskAction('search'));
  await tester.ensureVisible(action);
  await tester.pump();
  await tester.tap(action);
  await _frames(tester);
}

AppLocalizations _l10n(WidgetTester tester) => AppLocalizations.of(tester.element(find.byType(ProvidersPage)))!;

void main() {
  group('chat Change sheet', () {
    testWidgets('gear closes back to the current Models and Providers page', (tester) async {
      await pumpModelsPage(
        tester,
        size: const Size(390, 844),
        setup: FakeProviderSetup(
          templates: providerTemplates(),
          instances: instanceJsons(),
          snapshot: _chatSnapshot(),
        ),
      );
      await _openChat(tester);
      expect(find.byKey(ModelsChangeKeys.chatSheet), findsOneWidget);
      await tester.tap(find.byKey(const Key('picker_window_settings_btn')));
      await _frames(tester);
      expect(find.byKey(ModelsChangeKeys.chatSheet), findsNothing);
      expect(find.byType(ProvidersPage), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('phone opens bottom sheet, lists ready providers only, saves provider and model together', (
      tester,
    ) async {
      final setup = FakeProviderSetup(
        templates: providerTemplates(),
        instances: instanceJsons(),
        snapshot: _chatSnapshot(),
      );
      await pumpModelsPage(
        tester,
        size: const Size(390, 844),
        setup: setup,
      );
      await _openChat(tester);

      expect(find.byKey(ModelsChangeKeys.chatSheet), findsOneWidget);
      expect(find.byType(BottomSheet), findsOneWidget);
      expect(find.byKey(ModelsChangeKeys.group('go')), findsOneWidget);
      expect(find.byKey(ModelsChangeKeys.group('ollama')), findsOneWidget);
      expect(find.byKey(ModelsChangeKeys.group('openai')), findsNothing);
      expect(
        find.descendant(
          of: find.byKey(ModelsChangeKeys.option('go', 'kimi-k2.7-code')),
          matching: find.text(_l10n(tester).modelsChangeUsedNow),
        ),
        findsOneWidget,
      );

      await tester.tap(find.byKey(ModelsChangeKeys.option('go', 'glm-5')));
      await _frames(tester);

      expect(setup.chatDefaults, [
        (providerInstanceId: 'go', defaultModel: 'glm-5'),
      ]);
      expect(find.byKey(ModelsChangeKeys.chatSheet), findsNothing);
    });

    testWidgets('new-conversation note shows only in the chat sheet at 320 in both languages', (
      tester,
    ) async {
      for (final locale in const [Locale('en'), Locale('ar')]) {
        final dictation = modelsDictation();
        final gate = Completer<ModelCacheSnapshotDto>();
        await pumpModelsPage(
          tester,
          size: const Size(320, 844),
          locale: locale,
          setup: FakeProviderSetup(
            templates: providerTemplates(),
            instances: instanceJsons(),
            snapshotGate: gate,
          ),
          dictation: dictation.cubit,
        );

        await _openChat(tester);
        expect(find.byKey(ModelsChangeKeys.chatSheet), findsOneWidget);
        final l10n = _l10n(tester);
        final note = find.text(
          locale.languageCode == 'ar'
              ? 'المحادثة الجديدة تبدأ بآخر نموذج استخدمته. هذا هو النموذج الافتراضي عندما لا يُحدَّد نموذج.'
              : 'A new conversation starts with the model you last used. This is the default when no model is specified.',
        );
        expect(find.byKey(const Key('model_picker_loading')), findsOneWidget);
        expect(note.hitTestable(), findsOneWidget);
        expect(tester.takeException(), isNull);

        gate.complete(_chatSnapshot());
        await _frames(tester);
        final row = find.byKey(ModelsChangeKeys.option('go', 'kimi-k2.7-code'));
        expect(row.hitTestable(), findsOneWidget);
        await tester.ensureVisible(note);
        expect(note.hitTestable(), findsOneWidget);
        expect(tester.takeException(), isNull);

        await tester.enterText(find.byKey(ModelsChangeKeys.searchField), 'kimi');
        await _frames(tester);
        expect(row.hitTestable(), findsOneWidget);
        expect(note.hitTestable(), findsOneWidget);
        await tester.enterText(find.byKey(ModelsChangeKeys.searchField), 'no-match');
        await _frames(tester);
        expect(find.text(l10n.noModelsMatch('no-match')), findsOneWidget);
        expect(note.hitTestable(), findsOneWidget);
        expect(tester.takeException(), isNull);
        await tester.tap(find.byKey(const Key('models_change_close')));
        await _frames(tester);

        await _openTranscription(tester);
        dictation.transport.controller.add(
          _sttStatus(
            selected: 'whisper-ar',
            models: [
              _model(id: 'whisper-ar', name: 'Whisper Arabic', installed: true),
            ],
          ),
        );
        await _frames(tester);
        expect(find.byKey(ModelsChangeKeys.transcriptionSheet), findsOneWidget);
        expect(note, findsNothing);
        expect(tester.takeException(), isNull);
        await tester.tap(find.byKey(const Key('picker_window_close_btn')));
        await _frames(tester);

        await _openSearch(tester);
        expect(find.byKey(ModelsChangeKeys.searchSheet), findsOneWidget);
        expect(note, findsNothing);
        expect(tester.takeException(), isNull);
        await tester.tap(find.byKey(const Key('picker_window_close_btn')));
        await _frames(tester);
      }
    });

    testWidgets('current provider comes first without reordering others', (tester) async {
      final page = pageJson();
      final providers = page['providers'] as List<Map<String, dynamic>>;
      final openai = providers.removeLast();
      providers.insert(1, {...openai, 'state': 'ready'});
      final setup = FakeProviderSetup(
        templates: providerTemplates(),
        instances: instanceJsons(),
        snapshot: _chatSnapshot(),
      );
      await pumpModelsPage(
        tester,
        payload: modelsPayload(page: page),
        setup: setup,
      );
      await _openChat(tester);

      double top(String provider) => tester.getTopLeft(find.byKey(ModelsChangeKeys.group(provider))).dy;
      expect(top('go'), lessThan(top('openai')));
      expect(top('openai'), lessThan(top('ollama')));
    });

    testWidgets('desktop opens a 480 wide centered window', (tester) async {
      final setup = FakeProviderSetup(
        templates: providerTemplates(),
        instances: instanceJsons(),
        snapshot: _chatSnapshot(),
      );
      await pumpModelsPage(tester, setup: setup);
      await _openChat(tester, width: 1400);

      expect(find.byType(BottomSheet), findsNothing);
      expect(find.byType(Dialog), findsOneWidget);
      expect(find.byKey(ModelsChangeKeys.chatSheet), findsOneWidget);
      expect(
        tester.getSize(find.byKey(ModelsChangeKeys.chatSheet)).width,
        480,
      );

      await tester.tap(find.byKey(ModelsChangeKeys.option('ollama', 'llama3.1')));
      await _frames(tester);
      expect(setup.chatDefaults.single, (
        providerInstanceId: 'ollama',
        defaultModel: 'llama3.1',
      ));
      expect(find.byKey(ModelsChangeKeys.chatSheet), findsNothing);
    });

    testWidgets('a second tap during a pending save starts nothing', (tester) async {
      final gate = Completer<void>();
      final setup = FakeProviderSetup(
        templates: providerTemplates(),
        instances: instanceJsons(),
        snapshot: _chatSnapshot(),
        chatDefaultGate: gate,
      );
      await pumpModelsPage(tester, size: const Size(390, 844), setup: setup);
      await _openChat(tester);

      await tester.tap(find.byKey(ModelsChangeKeys.option('go', 'glm-5')));
      await tester.pump();
      await tester.tap(find.byKey(ModelsChangeKeys.option('ollama', 'llama3.1')));
      await tester.pump();

      expect(setup.chatDefaults, hasLength(1));
      expect(setup.chatDefaults.single.defaultModel, 'glm-5');

      gate.complete();
      await _frames(tester);
      expect(setup.chatDefaults, hasLength(1));
      expect(find.byKey(ModelsChangeKeys.chatSheet), findsNothing);
    });

    testWidgets('unsupported atomic write keeps the sheet open with its localized reason', (tester) async {
      final setup = FakeProviderSetup(
        templates: providerTemplates(),
        instances: instanceJsons(),
        snapshot: _chatSnapshot(),
        chatDefaultError: const ProviderDefaultError(
          'atomic_chat_default_unsupported',
        ),
      );
      await pumpModelsPage(tester, size: const Size(390, 844), setup: setup);
      await _openChat(tester);

      await tester.tap(find.byKey(ModelsChangeKeys.option('go', 'glm-5')));
      await _frames(tester);

      expect(find.byKey(ModelsChangeKeys.chatSheet), findsOneWidget);
      expect(
        find.text(_l10n(tester).modelsChangeAtomicDefaultUnsupported),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(ModelsChangeKeys.option('go', 'kimi-k2.7-code')),
          matching: find.text(_l10n(tester).modelsChangeUsedNow),
        ),
        findsOneWidget,
      );
    });

    testWidgets('chat_disabled failure keeps the sheet open with the mapped reason', (tester) async {
      final setup = FakeProviderSetup(
        templates: providerTemplates(),
        instances: instanceJsons(),
        snapshot: _chatSnapshot(),
        chatDefaultError: const ProviderDefaultError('chat_disabled'),
      );
      await pumpModelsPage(tester, size: const Size(390, 844), setup: setup);
      await _openChat(tester);

      await tester.tap(find.byKey(ModelsChangeKeys.option('go', 'glm-5')));
      await _frames(tester);

      expect(find.byKey(ModelsChangeKeys.chatSheet), findsOneWidget);
      expect(find.text(_l10n(tester).modelsChangeChatDisabled), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(ModelsChangeKeys.option('go', 'kimi-k2.7-code')),
          matching: find.text(_l10n(tester).modelsChangeUsedNow),
        ),
        findsOneWidget,
      );
    });

    testWidgets('generic save failure keeps the sheet open with save failed copy', (tester) async {
      final setup = FakeProviderSetup(
        templates: providerTemplates(),
        instances: instanceJsons(),
        snapshot: _chatSnapshot(),
        chatDefaultError: StateError('offline'),
      );
      await pumpModelsPage(tester, size: const Size(390, 844), setup: setup);
      await _openChat(tester);

      await tester.tap(find.byKey(ModelsChangeKeys.option('go', 'glm-5')));
      await _frames(tester);

      expect(find.byKey(ModelsChangeKeys.chatSheet), findsOneWidget);
      expect(find.text(_l10n(tester).modelsChangeSaveFailed), findsOneWidget);
    });

    testWidgets('chat-off and signed-out providers are never offered', (tester) async {
      final setup = FakeProviderSetup(
        templates: providerTemplates(),
        instances: instanceJsons(),
        snapshot: _chatSnapshot(),
      );
      await pumpModelsPage(
        tester,
        size: const Size(390, 844),
        payload: modelsPayload(page: pageJson(chatOff: true, chatChosen: false)),
        setup: setup,
      );
      await _openChat(tester);

      expect(find.byKey(ModelsChangeKeys.group('ollama')), findsOneWidget);
      expect(find.byKey(ModelsChangeKeys.group('go')), findsNothing);
      expect(find.byKey(ModelsChangeKeys.group('openai')), findsNothing);
      expect(find.byKey(ModelsChangeKeys.option('go', 'kimi-k2.7-code')), findsNothing);
    });

    testWidgets('loading stays visible until the snapshot resolves', (tester) async {
      final gate = Completer<ModelCacheSnapshotDto>();
      final setup = FakeProviderSetup(
        templates: providerTemplates(),
        instances: instanceJsons(),
        snapshotGate: gate,
      );
      await pumpModelsPage(tester, size: const Size(390, 844), setup: setup);
      await _openChat(tester);

      expect(find.byKey(const Key('model_picker_loading')), findsOneWidget);
      gate.complete(_chatSnapshot());
      await _frames(tester);
      expect(find.byKey(const Key('model_picker_loading')), findsNothing);
      expect(find.byKey(ModelsChangeKeys.group('go')), findsOneWidget);
    });

    testWidgets('reopening the chat sheet shows the remembered rows in the first frame behind the updating line', (tester) async {
      final setup = FakeProviderSetup(
        templates: providerTemplates(),
        instances: instanceJsons(),
        snapshot: _chatSnapshot(),
      );
      await pumpModelsPage(tester, size: const Size(390, 844), setup: setup);
      await _openChat(tester);
      expect(find.byKey(ModelsChangeKeys.group('go')), findsOneWidget);
      await tester.tap(find.byKey(const Key('models_change_close')));
      await _frames(tester);
      expect(find.byKey(ModelsChangeKeys.chatSheet), findsNothing);

      final gate = Completer<ModelCacheSnapshotDto>();
      setup.snapshotGate = gate;
      final action = find.byKey(ModelsPageKeys.taskAction('chat'));
      await tester.ensureVisible(action);
      await tester.pump();
      await tester.tap(action);
      await tester.pump();

      expect(find.byKey(ModelsChangeKeys.group('go')), findsOneWidget);
      expect(find.byKey(ModelsChangeKeys.option('go', 'glm-5')), findsOneWidget);
      expect(find.byKey(const Key('model_picker_loading')), findsNothing);
      final window = tester.widget<PickerWindow>(find.byType(PickerWindow));
      expect(window.isUpdating, isTrue);
      expect(
        find.descendant(of: find.byType(PickerWindow), matching: find.byType(LinearProgressIndicator)),
        findsOneWidget,
      );

      gate.complete(_chatSnapshot());
      await _frames(tester);
      expect(tester.widget<PickerWindow>(find.byType(PickerWindow)).isUpdating, isFalse);
      expect(find.byKey(ModelsChangeKeys.group('go')), findsOneWidget);
    });

    testWidgets('load failure keeps the sheet visible and Retry reloads models', (tester) async {
      final setup = FakeProviderSetup(
        templates: providerTemplates(),
        instances: instanceJsons(),
        snapshot: _chatSnapshot(),
        snapshotError: StateError('offline'),
      );
      await pumpModelsPage(tester, size: const Size(390, 844), setup: setup);
      await _openChat(tester);

      expect(find.byKey(ModelsChangeKeys.chatSheet), findsOneWidget);
      expect(find.byKey(ModelsChangeKeys.retry), findsOneWidget);
      expect(find.text(_l10n(tester).modelsChangeLoadError), findsOneWidget);

      setup.snapshotError = null;
      await tester.tap(find.byKey(ModelsChangeKeys.retry));
      await _frames(tester);

      expect(find.byKey(ModelsChangeKeys.group('go')), findsOneWidget);
      expect(find.byKey(ModelsChangeKeys.retry), findsNothing);
    });

    testWidgets('old Agent chat-only surface opens the chat sheet', (tester) async {
      final setup = FakeProviderSetup(
        templates: providerTemplates(),
        instances: instanceJsons(),
        snapshot: _chatSnapshot(),
      );
      await pumpModelsPage(
        tester,
        size: const Size(390, 844),
        payload: modelsPayload(instances: oldInstanceJsons()),
        setup: setup,
      );
      await _openChat(tester);

      expect(find.byKey(ModelsChangeKeys.chatSheet), findsOneWidget);
      expect(find.byKey(ModelsChangeKeys.group('go')), findsOneWidget);
      expect(find.byKey(ModelsChangeKeys.group('ollama')), findsNothing);

      await tester.tap(find.byKey(ModelsChangeKeys.option('go', 'glm-5')));
      await _frames(tester);
      expect(setup.chatDefaults.single, (
        providerInstanceId: 'go',
        defaultModel: 'glm-5',
      ));
    });
  });

  group('transcription Change sheet', () {
    testWidgets('shows installed and downloadable models and no with-your-key section', (tester) async {
      final dictation = modelsDictation();
      await pumpModelsPage(
        tester,
        size: const Size(390, 844),
        dictation: dictation.cubit,
      );
      await _openTranscription(tester);

      expect(find.byKey(ModelsChangeKeys.transcriptionSheet), findsOneWidget);
      expect(find.byType(ModelsChangeLoading), findsOneWidget);

      dictation.transport.controller.add(
        _sttStatus(
          selected: 'whisper-ar',
          models: [
            _model(
              id: 'whisper-ar',
              name: 'Whisper Arabic',
              installed: true,
              sizeBytes: 874000000,
            ),
            _model(
              id: 'whisper-en',
              name: 'Whisper English',
              installed: true,
              sizeBytes: 264241152,
            ),
            _model(
              id: 'whisper-small',
              name: 'Whisper Arabic Small',
              installed: false,
              sizeBytes: 574000000,
            ),
          ],
        ),
      );
      await _frames(tester);

      expect(find.byKey(ModelsChangeKeys.transcriptionOption('whisper-ar')), findsOneWidget);
      expect(find.byKey(ModelsChangeKeys.transcriptionOption('whisper-en')), findsOneWidget);
      expect(find.byKey(ModelsChangeKeys.transcriptionOption('whisper-small')), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(ModelsChangeKeys.transcriptionSheet),
          matching: find.text(_l10n(tester).modelsProviderSanad),
        ),
        findsOneWidget,
      );
      expect(find.byKey(const Key('dictation_download_whisper-en')), findsNothing);
      expect(find.byKey(const Key('dictation_download_whisper-small')), findsOneWidget);
      final l10n = _l10n(tester);
      expect(find.text(l10n.modelsSanadNote), findsOneWidget);
      expect(find.text(l10n.modelsChangeAudioNeverLeaves), findsNothing);
      expect(find.text(l10n.dictationSheetIntro), findsNothing);
      expect(find.textContaining('with your key'), findsNothing);
    });

    testWidgets('select sends one command while pending and closes when the status confirms it', (tester) async {
      final dictation = modelsDictation();
      await pumpModelsPage(
        tester,
        size: const Size(390, 844),
        dictation: dictation.cubit,
      );
      await _openTranscription(tester);
      dictation.transport.controller.add(
        _sttStatus(
          selected: 'whisper-ar',
          models: [
            _model(id: 'whisper-ar', name: 'Whisper Arabic', installed: true),
            _model(id: 'whisper-en', name: 'Whisper English', installed: true),
          ],
        ),
      );
      await _frames(tester);

      final row = find.byKey(ModelsChangeKeys.transcriptionOption('whisper-en'));
      await tester.tap(row);
      await tester.pump();
      await tester.tap(row);
      await tester.pump();

      final selects = [
        for (var i = 0; i < dictation.transport.commands.length; i++)
          if (dictation.transport.commands[i] == 'select') dictation.transport.commandPayloads[i],
      ];
      expect(selects, [
        {'model_id': 'whisper-en'},
      ]);

      dictation.transport.controller.add(
        _sttStatus(
          selected: 'whisper-en',
          models: [
            _model(id: 'whisper-ar', name: 'Whisper Arabic', installed: true),
            _model(id: 'whisper-en', name: 'Whisper English', installed: true),
          ],
        ),
      );
      await _frames(tester);
      expect(find.byKey(ModelsChangeKeys.transcriptionSheet), findsNothing);
    });

    testWidgets('download starts install and Cancel sends cancelInstall', (tester) async {
      final dictation = modelsDictation();
      await pumpModelsPage(
        tester,
        size: const Size(390, 844),
        dictation: dictation.cubit,
      );
      await _openTranscription(tester);
      dictation.transport.controller.add(
        _sttStatus(
          selected: 'whisper-ar',
          models: [
            _model(id: 'whisper-ar', name: 'Whisper Arabic', installed: true),
            _model(id: 'whisper-small', name: 'Whisper Arabic Small'),
          ],
        ),
      );
      await _frames(tester);

      await tester.tap(find.byKey(const Key('dictation_download_whisper-small')));
      await tester.pump();
      expect(dictation.transport.commands, contains('install'));
      final installIndex = dictation.transport.commands.indexOf('install');
      expect(dictation.transport.commandPayloads[installIndex], {
        'model_id': 'whisper-small',
      });

      dictation.transport.controller.add(
        _sttStatus(
          selected: 'whisper-ar',
          models: [
            _model(id: 'whisper-ar', name: 'Whisper Arabic', installed: true),
            _model(id: 'whisper-small', name: 'Whisper Arabic Small'),
          ],
          install: {
            'model_id': 'whisper-small',
            'received_bytes': 50,
            'total_bytes': 100,
            'bytes_per_second': 10,
            'phase': 'downloading',
          },
        ),
      );
      await _frames(tester);

      expect(find.byKey(const Key('dictation_download_progress')), findsOneWidget);
      await tester.tap(find.byKey(const Key('dictation_cancel_download_whisper-small')));
      await tester.pump();
      expect(dictation.transport.commands, contains('cancelInstall'));
    });

    testWidgets('failure keeps the sheet visible and Retry re-asks the daemon', (tester) async {
      final dictation = modelsDictation();
      await pumpModelsPage(
        tester,
        size: const Size(390, 844),
        dictation: dictation.cubit,
      );
      await _openTranscription(tester);

      dictation.transport.controller.add(_sttStatus(selected: null, models: const []));
      await _frames(tester);
      dictation.transport.controller.add({
        'event': 'dictation_error',
        'code': 'relay_unavailable',
      });
      await _frames(tester);
      expect(find.byKey(ModelsChangeKeys.transcriptionSheet), findsOneWidget);
      expect(find.byKey(ModelsChangeKeys.retry), findsOneWidget);

      final beforeStatus = dictation.transport.commands.where((c) => c == 'status').length;
      await tester.tap(find.byKey(ModelsChangeKeys.retry));
      await _frames(tester);
      final afterStatus = dictation.transport.commands.where((c) => c == 'status').length;
      expect(afterStatus, beforeStatus + 1);

      dictation.transport.controller.add(
        _sttStatus(
          selected: 'whisper-ar',
          models: [
            _model(id: 'whisper-ar', name: 'Whisper Arabic', installed: true),
          ],
        ),
      );
      await _frames(tester);
      expect(find.byKey(ModelsChangeKeys.transcriptionOption('whisper-ar')), findsOneWidget);
      expect(find.byKey(ModelsChangeKeys.retry), findsNothing);

      // The retry reopened the transport, so the open page asked once on
      // its own; answer that convergence ask too.
      dictation.transport.controller.add(
        _sttStatus(
          selected: 'whisper-ar',
          models: [
            _model(id: 'whisper-ar', name: 'Whisper Arabic', installed: true),
          ],
        ),
      );
      await _frames(tester);
    });

    testWidgets('with-your-key section at 402 in Arabic: local in use, Groq connected', (
      tester,
    ) async {
      final dictation = modelsDictation();
      await pumpModelsPage(
        tester,
        size: const Size(402, 900),
        locale: const Locale('ar'),
        payload: modelsPayload(page: _pageWithGroq()),
        dictation: dictation.cubit,
      );
      await _openTranscription(tester, width: 402);
      dictation.transport.controller.add(_statusWithSource(_internalSource));
      await _frames(tester);

      final l10n = _l10n(tester);
      expect(find.byKey(const Key('models_change_transcription_with_your_key')), findsOneWidget);
      expect(find.text(l10n.modelsChangeWithYourKey), findsOneWidget);
      expect(find.byKey(ModelsChangeKeys.transcriptionSource('groq-1')), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(ModelsChangeKeys.transcriptionSheet),
          matching: find.text('Groq'),
        ),
        findsNWidgets(2),
      );
      expect(
        find.descendant(
          of: find.byKey(ModelsChangeKeys.transcriptionSource('groq-1')),
          matching: find.text(l10n.modelsChangeTranscriptionBatch),
        ),
        findsOneWidget,
      );
      expect(find.text(l10n.modelsChangeTranscriptionCloudNote), findsOneWidget);
      // Exactly the chosen provider heading and the chosen model row carry checks.
      expect(find.byIcon(Icons.check_circle), findsNWidgets(2));
      expect(
        tester.widget<PickerRow>(find.byKey(ModelsChangeKeys.transcriptionSource('groq-1'))).selected,
        isFalse,
      );
    });

    testWidgets('with-your-key section at 402 in Arabic: Groq in use', (tester) async {
      final dictation = modelsDictation();
      await pumpModelsPage(
        tester,
        size: const Size(402, 900),
        locale: const Locale('ar'),
        payload: modelsPayload(page: _pageWithGroq()),
        dictation: dictation.cubit,
      );
      await _openTranscription(tester, width: 402);
      dictation.transport.controller.add(_statusWithSource(_groqSource));
      await _frames(tester);

      final l10n = _l10n(tester);
      expect(find.byIcon(Icons.check_circle), findsNWidgets(2));
      expect(
        tester.widget<PickerRow>(find.byKey(ModelsChangeKeys.transcriptionSource('groq-1'))).selected,
        isTrue,
      );
      expect(find.textContaining(l10n.modelsChangeUsedNow), findsWidgets);
      expect(
        find.descendant(
          of: find.byKey(ModelsChangeKeys.transcriptionSource('groq-1')),
          matching: find.text(l10n.modelsChangeTranscriptionConnected),
        ),
        findsNothing,
      );
    });

    testWidgets('pressing the Groq row sends selectTranscriptionSource and closes on the answer', (
      tester,
    ) async {
      final dictation = modelsDictation();
      await pumpModelsPage(
        tester,
        size: const Size(402, 900),
        payload: modelsPayload(page: _pageWithGroq()),
        dictation: dictation.cubit,
      );
      await _openTranscription(tester, width: 402);
      dictation.transport.controller.add(_statusWithSource(_internalSource));
      await _frames(tester);

      await tester.tap(find.byKey(ModelsChangeKeys.transcriptionSource('groq-1')));
      await tester.pump();
      final index = dictation.transport.commands.indexOf('selectTranscriptionSource');
      expect(index, isNonNegative);
      expect(dictation.transport.commandPayloads[index], {
        'source': 'cloud',
        'provider_id': 'groq-1',
      });
      expect(find.byKey(ModelsChangeKeys.transcriptionSheet), findsOneWidget);

      dictation.transport.controller.add(_statusWithSource(_groqSource));
      await _frames(tester);
      expect(find.byKey(ModelsChangeKeys.transcriptionSheet), findsNothing);
    });

    testWidgets('at 360 in Arabic: one shared Add provider button opens the transcription filter', (
      tester,
    ) async {
      final dictation = modelsDictation();
      final setup = FakeProviderSetup(
        instances: instanceJsons(),
        templates: [
          _abilityTemplate(name: 'groq', ability: 'transcription', wire: 'batch'),
          _abilityTemplate(name: 'opencode-go', ability: 'chat'),
        ],
      );
      await pumpModelsPage(
        tester,
        size: const Size(360, 900),
        locale: const Locale('ar'),
        setup: setup,
        dictation: dictation.cubit,
      );
      await _openTranscription(tester, width: 360);
      dictation.transport.controller.add(_statusWithSource(_internalSource));
      await _frames(tester);

      final l10n = _l10n(tester);
      final add = find.byKey(ModelsChangeKeys.transcriptionAddProvider);
      expect(add, findsOneWidget);
      expect(
        find.descendant(of: add, matching: find.text(l10n.modelsAddProvider)),
        findsOneWidget,
      );
      expect(find.byKey(ModelsChangeKeys.transcriptionSource('groq-add-key')), findsNothing);
      await tester.ensureVisible(add);
      await tester.tap(add);
      await _frames(tester);
      await tester.pump(const Duration(seconds: 1));

      expect(find.byKey(ModelsChangeKeys.transcriptionSheet), findsNothing);
      expect(find.byKey(const Key('add_provider_sheet')), findsOneWidget);
      expect(find.byKey(const Key('add_provider_pick_row_groq')), findsOneWidget);
      expect(find.byKey(const Key('add_provider_pick_row_opencode-go')), findsNothing);
      expect(setup.templateAgentIds.last, modelsPageDevice.id);
      expect(setup.instanceAgentIds.last, modelsPageDevice.id);
    });

    testWidgets('Deepgram connected row streams and selects with streaming mode', (
      tester,
    ) async {
      final dictation = modelsDictation();
      await pumpModelsPage(
        tester,
        size: const Size(402, 900),
        payload: modelsPayload(page: _pageWithDeepgram()),
        dictation: dictation.cubit,
      );
      await _openTranscription(tester, width: 402);
      dictation.transport.controller.add(_statusWithSource(_internalSource));
      await _frames(tester);

      expect(
        find.descendant(
          of: find.byKey(ModelsChangeKeys.transcriptionSource('deepgram-1')),
          matching: find.text('The text arrives while you speak'),
        ),
        findsOneWidget,
      );
      await tester.tap(find.byKey(ModelsChangeKeys.transcriptionSource('deepgram-1')));
      await tester.pump();
      final index = dictation.transport.commands.indexOf('selectTranscriptionSource');
      expect(dictation.transport.commandPayloads[index], {
        'source': 'cloud',
        'provider_id': 'deepgram-1',
        'mode': 'streaming',
      });
      dictation.transport.controller.add(_statusWithSource(_deepgramSource));
      await _frames(tester);
      expect(find.byKey(ModelsChangeKeys.transcriptionSheet), findsNothing);
    });

    testWidgets('existing transcription providers keep the shared Add provider button', (
      tester,
    ) async {
      final dictation = modelsDictation();
      final setup = FakeProviderSetup(
        instances: instanceJsons(),
        templates: [
          _abilityTemplate(name: 'groq', ability: 'transcription', wire: 'batch'),
          _abilityTemplate(name: 'deepgram', ability: 'transcription', wire: 'streaming'),
          _abilityTemplate(name: 'opencode-go', ability: 'chat'),
        ],
      );
      await pumpModelsPage(
        tester,
        size: const Size(402, 900),
        setup: setup,
        payload: modelsPayload(page: _pageWithDeepgram()),
        dictation: dictation.cubit,
      );
      await _openTranscription(tester, width: 402);
      dictation.transport.controller.add(_statusWithSource(_internalSource));
      await _frames(tester);

      final add = find.byKey(ModelsChangeKeys.transcriptionAddProvider);
      expect(find.byKey(ModelsChangeKeys.transcriptionSource('groq-1')), findsOneWidget);
      expect(find.byKey(ModelsChangeKeys.transcriptionSource('deepgram-1')), findsOneWidget);
      expect(add, findsOneWidget);
      await tester.ensureVisible(add);
      await tester.tap(add);
      await _frames(tester);
      await tester.pump(const Duration(seconds: 1));

      expect(find.byKey(ModelsChangeKeys.transcriptionSheet), findsNothing);
      expect(find.byKey(const Key('add_provider_sheet')), findsOneWidget);
      expect(find.byKey(const Key('add_provider_pick_row_groq')), findsOneWidget);
      expect(find.byKey(const Key('add_provider_pick_row_deepgram')), findsOneWidget);
      expect(find.byKey(const Key('add_provider_pick_row_opencode-go')), findsNothing);
      expect(setup.templateAgentIds.last, modelsPageDevice.id);
      expect(setup.instanceAgentIds.last, modelsPageDevice.id);
    });

    testWidgets('with-your-key section at 360 in English', (tester) async {
      final dictation = modelsDictation();
      await pumpModelsPage(
        tester,
        size: const Size(360, 900),
        payload: modelsPayload(page: _pageWithGroq()),
        dictation: dictation.cubit,
      );
      await _openTranscription(tester, width: 360);
      dictation.transport.controller.add(_statusWithSource(_internalSource));
      await _frames(tester);

      final l10n = _l10n(tester);
      expect(find.text(l10n.modelsChangeWithYourKey), findsOneWidget);
      expect(find.text('With your key'), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(ModelsChangeKeys.transcriptionSheet),
          matching: find.text('Groq'),
        ),
        findsNWidgets(2),
      );
    });

    testWidgets('page row names the cloud provider, and an invalid source asks for a choice', (
      tester,
    ) async {
      // Before any cubit answer the Agent page projection owns the row:
      // a cloud transcription task names its provider.
      final cloudPage = pageJson();
      final tasks = [
        for (final t in cloudPage['tasks'] as List) Map<String, dynamic>.from(t as Map),
      ];
      final at = tasks.indexWhere((t) => t['ability'] == 'transcription');
      tasks[at] = {
        'ability': 'transcription',
        'state': 'chosen',
        'executable': true,
        'provider_instance_id': 'groq-1',
        'provider_name': 'Groq',
        'place': 'cloud',
      };
      cloudPage['tasks'] = tasks;
      await pumpModelsPage(
        tester,
        size: const Size(402, 900),
        locale: const Locale('ar'),
        payload: modelsPayload(page: cloudPage),
      );
      expect(
        find.byKey(ModelsPageKeys.taskValue('transcription')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: find.byKey(ModelsPageKeys.taskRow('transcription')), matching: find.text('Groq')),
        findsOneWidget,
      );

      // An answered invalid source outranks the projection's local model.
      final dictation = modelsDictation();
      await pumpModelsPage(
        tester,
        size: const Size(402, 900),
        locale: const Locale('ar'),
        dictation: dictation.cubit,
      );
      final pending = dictation.cubit.refreshStatus(modelsPageDevice);
      await tester.pump();
      dictation.transport.controller.add(
        _statusWithSource({
          'source': 'invalid',
          'language': 'ar',
          'error': {'code': 'source_invalid'},
        }),
      );
      await tester.pump();
      await pending;
      await _frames(tester);
      final l10n = _l10n(tester);
      expect(
        find.descendant(
          of: find.byKey(ModelsPageKeys.taskRow('transcription')),
          matching: find.text(l10n.modelsTranscriptionChooseSource),
        ),
        findsOneWidget,
      );
    });

    testWidgets('row ignores a mere command and another device answer', (tester) async {
      final dictation = modelsDictation();
      final cloudPage = pageJson();
      final tasks = [
        for (final t in cloudPage['tasks'] as List) Map<String, dynamic>.from(t as Map),
      ];
      final at = tasks.indexWhere((t) => t['ability'] == 'transcription');
      tasks[at] = {
        'ability': 'transcription',
        'state': 'chosen',
        'executable': true,
        'provider_instance_id': 'groq-1',
        'provider_name': 'Groq',
        'place': 'cloud',
      };
      cloudPage['tasks'] = tasks;
      await pumpModelsPage(
        tester,
        size: const Size(402, 900),
        payload: modelsPayload(page: cloudPage),
        dictation: dictation.cubit,
      );
      Finder rowText(String text) => find.descendant(
        of: find.byKey(ModelsPageKeys.taskRow('transcription')),
        matching: find.text(text),
      );
      expect(rowText('Groq'), findsOneWidget);

      // Another device answers internal: the page device's row must not move.
      final other = DeviceConfig(id: 'dev-2', name: 'Other', isOnline: true);
      final otherPending = dictation.cubit.refreshStatus(other);
      await tester.pump();
      dictation.transport.controller.add(_statusWithSource(_internalSource));
      await tester.pump();
      await otherPending;
      await _frames(tester);
      expect(rowText('Groq'), findsOneWidget);

      // A command for this device with no answer yet changes nothing: the
      // other device's internal answer must not leak into this row.
      final asked = dictation.cubit.refreshStatus(modelsPageDevice);
      await tester.pump();
      await _frames(tester);
      expect(rowText('Groq'), findsOneWidget);
      dictation.transport.controller.add(_statusWithSource(_groqSource));
      await tester.pump();
      await asked;
      await _frames(tester);
      expect(rowText('Groq'), findsOneWidget);
    });

    testWidgets('offline to online asks the transcription status exactly once', (
      tester,
    ) async {
      final dictation = modelsDictation();
      tester.view.physicalSize = const Size(402, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final commands = FakeModelsCommands(
        response: modelsPayload(page: _pageWithGroq()),
      );
      Future<void> pumpPage(DeviceConfig device) => pumpTestApp(
        tester,
        dictationCubit: dictation.cubit,
        child: ProvidersPage(
          key: const ValueKey('providers-page-reconnect'),
          device: device,
          pageClient: ProviderPageClient(commands),
          settingsClient: FakeModelsSettings(),
          providerSetupClient: FakeProviderSetup(
            instances: instanceJsons(),
            templates: providerTemplates(),
          ),
        ),
      );
      DeviceConfig deviceWith(bool online) => DeviceConfig(
        id: modelsPageDevice.id,
        name: modelsPageDevice.name,
        hardwareId: modelsPageDevice.hardwareId,
        isOnline: online,
      );
      await pumpPage(deviceWith(false));
      await _frames(tester);
      dictation.transport.commands.clear();

      await pumpPage(deviceWith(true));
      await _frames(tester);

      // The page asked on its own, exactly once; the test never asked.
      expect(
        dictation.transport.commands.where((c) => c == 'status').length,
        1,
      );
      expect(find.byKey(ModelsChangeKeys.transcriptionSheet), findsNothing);

      dictation.transport.controller.add(_statusWithSource(_groqSource));
      await _frames(tester);
      expect(
        find.descendant(
          of: find.byKey(ModelsPageKeys.taskRow('transcription')),
          matching: find.text('Groq'),
        ),
        findsOneWidget,
      );
    });

    testWidgets('an answered internal source takes the row from the cloud projection', (
      tester,
    ) async {
      final dictation = modelsDictation();
      final cloudPage = pageJson();
      final tasks = [
        for (final t in cloudPage['tasks'] as List) Map<String, dynamic>.from(t as Map),
      ];
      final at = tasks.indexWhere((t) => t['ability'] == 'transcription');
      tasks[at] = {
        'ability': 'transcription',
        'state': 'chosen',
        'executable': true,
        'provider_instance_id': 'groq-1',
        'provider_name': 'Groq',
        'place': 'cloud',
      };
      cloudPage['tasks'] = tasks;
      await pumpModelsPage(
        tester,
        size: const Size(402, 900),
        payload: modelsPayload(page: cloudPage),
        dictation: dictation.cubit,
      );
      Finder rowText(String text) => find.descendant(
        of: find.byKey(ModelsPageKeys.taskRow('transcription')),
        matching: find.text(text),
      );
      expect(rowText('Groq'), findsOneWidget);

      // Another client chose an installed Sanad model; the answer lands on
      // the open page and must own the row, inside Sanad mark included.
      final pending = dictation.cubit.refreshStatus(modelsPageDevice);
      await tester.pump();
      dictation.transport.controller.add(_statusWithSource(_groqSource));
      await tester.pump();
      await pending;
      await _frames(tester);
      expect(rowText('Groq'), findsOneWidget);

      dictation.transport.controller.add(_statusWithSource(_internalSource));
      await tester.pump();
      await _frames(tester);
      final l10n = _l10n(tester);
      expect(rowText('Groq'), findsNothing);
      expect(find.textContaining('Whisper Arabic'), findsWidgets);
      expect(rowText(l10n.modelsPlaceInsideSanad), findsOneWidget);
    });

    testWidgets('an internal answer without an installed model still lets the user choose a source', (tester) async {
      final dictation = modelsDictation();
      await pumpModelsPage(
        tester,
        size: const Size(402, 900),
        payload: modelsPayload(page: _pageWithGroq()),
        dictation: dictation.cubit,
      );
      final status = {
        'event': 'stt_status',
        'ready': false,
        'reason': 'model_not_installed',
        'models': [_model(id: 'whisper-ar', name: 'Whisper Arabic', installed: false)],
        'source': _internalSource,
      };
      final pending = dictation.cubit.refreshStatus(modelsPageDevice);
      await tester.pump();
      dictation.transport.controller.add(status);
      await tester.pump();
      await pending;
      await _frames(tester);

      await _openTranscription(tester, width: 402);
      dictation.transport.controller.add(status);
      await _frames(tester);
      expect(find.byKey(ModelsChangeKeys.transcriptionSource('groq-1')), findsOneWidget);
    });

    testWidgets('a local source broadcast reaches the open page row, the sheet and the next press', (
      tester,
    ) async {
      final dictation = modelsDictation();
      await pumpModelsPage(
        tester,
        size: const Size(402, 900),
        payload: modelsPayload(page: _pageWithGroq()),
        dictation: dictation.cubit,
      );
      final pending = dictation.cubit.refreshStatus(modelsPageDevice);
      await tester.pump();
      dictation.transport.controller.add(_statusWithSource(_internalSource));
      await tester.pump();
      await pending;
      await _frames(tester);
      expect(
        find.descendant(
          of: find.byKey(ModelsPageKeys.taskRow('transcription')),
          matching: find.text('Groq'),
        ),
        findsNothing,
      );

      // Another client chose Groq: the push lands while the page is open.
      dictation.transport.controller.add(_statusWithSource(_groqSource));
      await _frames(tester);
      expect(
        find.descendant(
          of: find.byKey(ModelsPageKeys.taskRow('transcription')),
          matching: find.text('Groq'),
        ),
        findsOneWidget,
      );

      await _openTranscription(tester, width: 402);
      dictation.transport.controller.add(_statusWithSource(_groqSource));
      await _frames(tester);
      expect(find.textContaining(_l10n(tester).modelsChangeUsedNow), findsWidgets);

      // Dismissing without saving keeps the row on the broadcast source.
      Navigator.of(
        tester.element(find.byKey(ModelsChangeKeys.transcriptionSheet)),
      ).pop(false);
      await _frames(tester);
      expect(find.byKey(ModelsChangeKeys.transcriptionSheet), findsNothing);
      expect(
        find.descendant(
          of: find.byKey(ModelsPageKeys.taskRow('transcription')),
          matching: find.text('Groq'),
        ),
        findsOneWidget,
      );

      dictation.transport.commands.clear();
      dictation.transport.commandPayloads.clear();
      await dictation.cubit.start(modelsPageDevice);
      final index = dictation.transport.commands.indexOf('start');
      expect(dictation.transport.commandPayloads[index], {
        'source': 'cloud',
        'provider_id': 'groq-1',
      });
    });

    testWidgets('a hosted refresh answer reaches the page row behind the sheet', (
      tester,
    ) async {
      final dictation = modelsDictation();
      await pumpModelsPage(
        tester,
        size: const Size(402, 900),
        payload: modelsPayload(page: _pageWithGroq()),
        dictation: dictation.cubit,
      );
      // No push crosses a hosted transport: the sheet's own ask is the first
      // answer this client sees since the other client chose Groq.
      await _openTranscription(tester, width: 402);
      dictation.transport.controller.add(_statusWithSource(_groqSource));
      await _frames(tester);
      expect(find.textContaining(_l10n(tester).modelsChangeUsedNow), findsWidgets);

      Navigator.of(
        tester.element(find.byKey(ModelsChangeKeys.transcriptionSheet)),
      ).pop(false);
      await _frames(tester);
      expect(
        find.descendant(
          of: find.byKey(ModelsPageKeys.taskRow('transcription')),
          matching: find.text('Groq'),
        ),
        findsOneWidget,
      );
    });

    testWidgets('switching the inspected device closes the pending sheet', (tester) async {
      final dictation = modelsDictation();
      tester.view.physicalSize = const Size(402, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final commands = FakeModelsCommands(
        response: modelsPayload(page: _pageWithGroq()),
      );
      final pageClient = ProviderPageClient(commands);
      final settingsClient = FakeModelsSettings();
      final other = DeviceConfig(id: 'dev-2', name: 'Other', isOnline: true);
      var inspected = modelsPageDevice;
      late StateSetter changeDevice;
      await pumpTestApp(
        tester,
        dictationCubit: dictation.cubit,
        child: StatefulBuilder(
          builder: (context, setState) {
            changeDevice = setState;
            return ProvidersPage(
              key: const ValueKey('providers-page-switch'),
              device: inspected,
              pageClient: pageClient,
              settingsClient: settingsClient,
              providerSetupClient: FakeProviderSetup(
                instances: instanceJsons(),
                templates: providerTemplates(),
              ),
            );
          },
        ),
      );
      await _frames(tester);
      await _openTranscription(tester, width: 402);
      dictation.transport.controller.add(_statusWithSource(_internalSource));
      await _frames(tester);
      await tester.tap(find.byKey(ModelsChangeKeys.transcriptionSource('groq-1')));
      await tester.pump();
      expect(find.byKey(ModelsChangeKeys.transcriptionSheet), findsOneWidget);
      final selectsBefore = dictation.transport.commands
          .where((c) => c == 'selectTranscriptionSource')
          .length;

      // The inspected device switches to B while A's save is outstanding.
      // The window and its pending save belong to A, so it closes at once.
      changeDevice(() => inspected = other);
      await _frames(tester);
      expect(find.byKey(ModelsChangeKeys.transcriptionSheet), findsNothing);

      dictation.transport.controller.add(_statusWithSource(_groqSource));
      dictation.transport.controller.add({
        'event': 'dictation_error',
        'code': 'quota_exceeded',
      });
      await _frames(tester);
      expect(find.byKey(ModelsChangeKeys.transcriptionSheet), findsNothing);
      expect(
        dictation.transport.commands
            .where((c) => c == 'selectTranscriptionSource')
            .length,
        selectsBefore,
        reason: 'no further command leaves the closed window',
      );
    });

    testWidgets('losing the transport while pending shows the usual error', (tester) async {
      final dictation = modelsDictation();
      await pumpModelsPage(
        tester,
        size: const Size(402, 900),
        payload: modelsPayload(page: _pageWithGroq()),
        dictation: dictation.cubit,
      );
      await _openTranscription(tester, width: 402);
      dictation.transport.controller.add(_statusWithSource(_internalSource));
      await _frames(tester);
      await tester.tap(find.byKey(ModelsChangeKeys.transcriptionSource('groq-1')));
      await tester.pump();
      final selects = dictation.transport.commands.where((c) => c == 'selectTranscriptionSource').length;

      // The transport drops: the next answer lands on a closed transport.
      dictation.transport.isOpenNow = false;
      dictation.transport.controller.add(_statusWithSource(_internalSource));
      await _frames(tester);

      expect(find.byKey(ModelsChangeKeys.transcriptionSheet), findsOneWidget);
      expect(
        find.text(_l10n(tester).dictationUnavailable),
        findsWidgets,
        reason: 'the lost transport ends the wait with the usual sheet error',
      );
      // The pending save is over: tapping the row sends the choice again.
      await tester.tap(find.byKey(ModelsChangeKeys.transcriptionSource('groq-1')));
      await _frames(tester);
      expect(
        dictation.transport.commands.where((c) => c == 'selectTranscriptionSource').length,
        selects + 1,
      );
      // Answer the retried choice so its bounded wait completes.
      dictation.transport.controller.add(_statusWithSource(_groqSource));
      await _frames(tester);
    });

    testWidgets('a pending save ends at the command timeout with taps free', (tester) async {
      final dictation = modelsDictation();
      await pumpModelsPage(
        tester,
        size: const Size(402, 900),
        payload: modelsPayload(page: _pageWithGroq()),
        dictation: dictation.cubit,
      );
      await _openTranscription(tester, width: 402);
      dictation.transport.controller.add(_statusWithSource(_internalSource));
      await _frames(tester);
      await tester.tap(find.byKey(ModelsChangeKeys.transcriptionSource('groq-1')));
      await tester.pump();
      final selects = dictation.transport.commands.where((c) => c == 'selectTranscriptionSource').length;
      expect(find.byKey(ModelsChangeKeys.transcriptionSheet), findsOneWidget);

      // No answer ever arrives: the usual command timeout ends the save.
      await tester.pump(const Duration(seconds: 5));
      await tester.pump();
      expect(find.byKey(ModelsChangeKeys.transcriptionSheet), findsOneWidget);
      expect(find.text(_l10n(tester).dictationSourceTimeout), findsOneWidget);

      await tester.tap(find.byKey(ModelsChangeKeys.transcriptionSource('groq-1')));
      await _frames(tester);
      expect(
        dictation.transport.commands.where((c) => c == 'selectTranscriptionSource').length,
        selects + 1,
      );
      dictation.transport.controller.add(_statusWithSource(_groqSource));
      await _frames(tester);
    });

    testWidgets('a pending save ends when the stream ends without a trailing status', (
      tester,
    ) async {
      final dictation = modelsDictation();
      await pumpModelsPage(
        tester,
        size: const Size(402, 900),
        payload: modelsPayload(page: _pageWithGroq()),
        dictation: dictation.cubit,
      );
      await _openTranscription(tester, width: 402);
      dictation.transport.controller.add(_statusWithSource(_internalSource));
      await _frames(tester);
      await tester.tap(find.byKey(ModelsChangeKeys.transcriptionSource('groq-1')));
      await tester.pump();

      // EOF with nothing after it: no trailing status can end the save, so
      // the bounded command wait must.
      await tester.runAsync(() async {
        await dictation.transport.controller.close();
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pump(const Duration(seconds: 5));
      await tester.pump();
      expect(find.byKey(ModelsChangeKeys.transcriptionSheet), findsOneWidget);
      expect(find.byType(ModelsChangeErrorText), findsOneWidget);

      // Let the cubit's own bounded select wait expire so no timer leaks.
      await tester.pump(const Duration(seconds: 11));
      await tester.pump();
    });
  });

  group('search Change sheet', () {
    // Plan 746d: a connection is named only while it supplies the key; the
    // saved or external key is plain Serper. Both stay selectable. An older
    // Agent sends only `serper_configured`.
    for (final (source, webSearch, name) in [
      (
        'a connection key only',
        {
          'serper_configured': false,
          'serper_key_available': true,
          'serper_connection_name': 'My Search',
        },
        'My Search',
      ),
      (
        'the saved key',
        {
          'serper_configured': true,
          'serper_key_available': true,
          'serper_connection_name': null,
        },
        'Serper',
      ),
      ('an older Agent with a key', {'serper_configured': true}, 'Serper'),
    ]) {
      testWidgets('the Serper row needs no key with $source', (tester) async {
        final settings = FakeModelsSettings()
          ..snapshot = DeviceSettingsSnapshot.fromJson({
            'web_search': {'provider': 'ddg', ...webSearch},
          });
        await pumpModelsPage(
          tester,
          size: const Size(390, 844),
          payload: modelsPayload(page: pageJson()),
          settings: settings,
        );
        await _openSearch(tester);

        final row = find.byKey(ModelsChangeKeys.searchOptionSerper);
        expect(
          find.descendant(of: row, matching: find.text(name)),
          findsOneWidget,
        );
        expect(find.byKey(ModelsChangeKeys.serperAddKey), findsNothing);

        await tester.tap(row);
        await _frames(tester);
        expect(settings.updates, [
          {'web_search_provider': 'serper'},
        ]);
      });
    }

    testWidgets('the page row names the connection that supplies the key', (tester) async {
      await pumpModelsPage(
        tester,
        size: const Size(390, 844),
        payload: modelsPayload(
          page: pageJson(
            searchProvider: 'serper',
            searchProviderName: 'My Search',
            searchHasKey: true,
          ),
        ),
      );

      expect(
        find.text(_l10n(tester).modelsSearchReadyWithKey('My Search')),
        findsOneWidget,
      );
    });

    testWidgets('phone window ends below its rows instead of filling the sheet cap', (tester) async {
      await pumpModelsPage(
        tester,
        size: const Size(390, 844),
        payload: modelsPayload(page: pageJson(searchProvider: 'ddg')),
        settings: FakeModelsSettings(),
      );
      await _openSearch(tester);

      final window = find.byType(PickerWindow);
      expect(window, findsOneWidget);
      expect(
        tester.getSize(window).height,
        lessThan(600),
        reason: 'two search rows fit the sheet; filling to the 90% cap leaves dead space below them',
      );
      expect(tester.getBottomLeft(window).dy, closeTo(844, 1));
    });

    testWidgets('choosing Serper saves the provider and closes', (tester) async {
      final settings = FakeModelsSettings();
      await pumpModelsPage(
        tester,
        size: const Size(390, 844),
        payload: modelsPayload(page: pageJson(searchProvider: 'ddg')),
        settings: settings,
      );
      await _openSearch(tester);

      expect(find.byKey(ModelsChangeKeys.searchSheet), findsOneWidget);
      expect(
        tester
            .widget<Text>(
              find.descendant(
                of: find.byKey(ModelsChangeKeys.searchOptionDdg),
                matching: find.text(_l10n(tester).modelsChangeSearchDdgUsedNoKey),
              ),
            )
            .data,
        _l10n(tester).modelsChangeSearchDdgUsedNoKey,
      );
      expect(find.byKey(ModelsChangeKeys.serperAddKey), findsOneWidget);

      await tester.tap(find.byKey(ModelsChangeKeys.searchOptionSerper));
      await _frames(tester);

      expect(settings.updates, [
        {'web_search_provider': 'serper'},
      ]);
      expect(find.byKey(ModelsChangeKeys.searchSheet), findsNothing);
    });

    testWidgets('Serper key entry is hidden, eye toggles it, saved key is not read back', (tester) async {
      final settings = FakeModelsSettings();
      await pumpModelsPage(
        tester,
        size: const Size(390, 844),
        payload: modelsPayload(page: pageJson(searchProvider: 'ddg')),
        settings: settings,
      );
      await _openSearch(tester);

      await tester.tap(find.byKey(ModelsChangeKeys.serperAddKey));
      await tester.pump();
      expect(find.byKey(ModelsChangeKeys.serperKeyField), findsOneWidget);
      expect(
        tester.widget<TextField>(find.byKey(ModelsChangeKeys.serperKeyField)).obscureText,
        isTrue,
      );

      await tester.tap(find.byKey(ModelsChangeKeys.serperKeyEye));
      await tester.pump();
      expect(
        tester.widget<TextField>(find.byKey(ModelsChangeKeys.serperKeyField)).obscureText,
        isFalse,
      );

      const secret = 'serper-secret-key-123';
      await tester.enterText(
        find.byKey(ModelsChangeKeys.serperKeyField),
        secret,
      );
      await tester.pump();
      await tester.tap(find.byKey(ModelsChangeKeys.serperKeySave));
      await _frames(tester);

      expect(settings.updates, [
        {'serper_api_key': secret},
      ]);
      expect(find.byKey(ModelsChangeKeys.serperKeyField), findsNothing);
      expect(find.byKey(ModelsChangeKeys.serperAddKey), findsNothing);
      expect(find.textContaining(secret), findsNothing);
      expect(
        find.text(_l10n(tester).modelsChangeSearchSerperHasKey),
        findsOneWidget,
      );
      expect(
        tester
            .widget<Text>(
              find.descendant(
                of: find.byKey(ModelsChangeKeys.searchOptionSerper),
                matching: find.text(_l10n(tester).modelsChangeSearchSerperHasKey),
              ),
            )
            .data,
        _l10n(tester).modelsChangeSearchSerperHasKey,
      );
    });

    testWidgets('Serper key never appears in diagnostics, eye open or closed', (tester) async {
      final settings = FakeModelsSettings();
      await pumpModelsPage(
        tester,
        size: const Size(390, 844),
        payload: modelsPayload(page: pageJson(searchProvider: 'ddg')),
        settings: settings,
      );
      await _openSearch(tester);
      await tester.tap(find.byKey(ModelsChangeKeys.serperAddKey));
      await tester.pump();

      const sentinel = 'SENTINEL-SERPER-KEY-42';
      await tester.enterText(find.byKey(ModelsChangeKeys.serperKeyField), sentinel);
      await tester.pump();

      String dumpAll() {
        final field = tester.widget<TextField>(
          find.byKey(ModelsChangeKeys.serperKeyField),
        );
        final editableElement = tester.element(find.byType(EditableText));
        final sheetElement = tester.element(
          find.byKey(ModelsChangeKeys.searchSheet),
        );
        final state = (editableElement as StatefulElement).state;
        return [
          field.controller.toString(),
          field.toDiagnosticsNode().toStringDeep(),
          editableElement.widget.toDiagnosticsNode().toStringDeep(),
          editableElement.toDiagnosticsNode().toStringDeep(),
          sheetElement.toDiagnosticsNode().toStringDeep(),
          state.toString(),
        ].join('\n');
      }

      final field = tester.widget<TextField>(
        find.byKey(ModelsChangeKeys.serperKeyField),
      );
      expect(field.enableSuggestions, isFalse);
      expect(field.autocorrect, isFalse);
      expect(dumpAll(), isNot(contains(sentinel)));

      await tester.tap(find.byKey(ModelsChangeKeys.serperKeyEye));
      await tester.pump();
      expect(
        tester.widget<TextField>(find.byKey(ModelsChangeKeys.serperKeyField)).obscureText,
        isFalse,
      );
      expect(dumpAll(), isNot(contains(sentinel)));
    });

    testWidgets('saving Serper already configured shows key saved without Add key', (tester) async {
      final settings = FakeModelsSettings(
        webSearchProvider: 'serper',
        serperConfigured: true,
      );
      await pumpModelsPage(
        tester,
        size: const Size(390, 844),
        payload: modelsPayload(
          page: pageJson(searchProvider: 'serper', searchHasKey: true),
        ),
        settings: settings,
      );
      await _openSearch(tester);

      expect(find.byKey(ModelsChangeKeys.serperAddKey), findsNothing);
      expect(
        find.text(_l10n(tester).modelsChangeSearchSerperHasKey),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(ModelsChangeKeys.searchOptionSerper),
          matching: find.byIcon(Icons.check_circle),
        ),
        findsOneWidget,
      );
    });

    testWidgets('load failure keeps the sheet visible and Retry reloads settings', (tester) async {
      final settings = FakeModelsSettings()..failLoad = true;
      await pumpModelsPage(
        tester,
        size: const Size(390, 844),
        settings: settings,
      );
      await _openSearch(tester);

      expect(find.byKey(ModelsChangeKeys.searchSheet), findsOneWidget);
      expect(find.byKey(ModelsChangeKeys.retry), findsOneWidget);
      expect(find.text(_l10n(tester).modelsChangeLoadError), findsOneWidget);

      settings.failLoad = false;
      await tester.tap(find.byKey(ModelsChangeKeys.retry));
      await _frames(tester);
      expect(find.byKey(ModelsChangeKeys.searchOptionDdg), findsOneWidget);
      expect(find.byKey(ModelsChangeKeys.retry), findsNothing);
    });

    testWidgets('save failure keeps the sheet open with an error', (tester) async {
      final settings = FakeModelsSettings()..updateError = StateError('offline');
      await pumpModelsPage(
        tester,
        size: const Size(390, 844),
        settings: settings,
      );
      await _openSearch(tester);

      await tester.tap(find.byKey(ModelsChangeKeys.searchOptionSerper));
      await _frames(tester);

      expect(settings.updates, [
        {'web_search_provider': 'serper'},
      ]);
      expect(find.byKey(ModelsChangeKeys.searchSheet), findsOneWidget);
      expect(find.text(_l10n(tester).modelsChangeSaveFailed), findsOneWidget);
    });

    testWidgets('second opening shows the rows at once with the line while the reload is slow', (
      tester,
    ) async {
      final settings = FakeModelsSettings();
      await pumpModelsPage(
        tester,
        size: const Size(390, 844),
        payload: modelsPayload(page: pageJson(searchProvider: 'ddg')),
        settings: settings,
      );
      await _openSearch(tester);
      expect(find.byKey(ModelsChangeKeys.searchOptionDdg), findsOneWidget);
      await tester.tap(find.byKey(const Key('picker_window_close_btn')));
      await _frames(tester);
      expect(find.byKey(ModelsChangeKeys.searchSheet), findsNothing);

      settings.gate = Completer<DeviceSettingsSnapshot>();
      await _openSearch(tester);
      final sheet = find.byKey(ModelsChangeKeys.searchSheet);
      expect(find.byKey(ModelsChangeKeys.searchOptionDdg), findsOneWidget);
      expect(find.byKey(ModelsChangeKeys.searchOptionSerper), findsOneWidget);
      expect(
        find.descendant(
          of: sheet,
          matching: find.byWidgetPredicate(
            (w) => w is LinearProgressIndicator && w.minHeight == 2,
          ),
        ),
        findsOneWidget,
      );

      settings.gate!.complete(settings.snapshot);
      await _frames(tester);
      expect(
        find.descendant(
          of: sheet,
          matching: find.byWidgetPredicate(
            (w) => w is LinearProgressIndicator && w.minHeight == 2,
          ),
        ),
        findsNothing,
      );

      // A failed quiet reload keeps the rows that were already shown.
      await tester.tap(find.byKey(const Key('picker_window_close_btn')));
      await _frames(tester);
      settings.gate = null;
      settings.failLoad = true;
      await _openSearch(tester);
      expect(find.byKey(ModelsChangeKeys.searchOptionDdg), findsOneWidget);
      expect(find.byKey(ModelsChangeKeys.retry), findsNothing);
    });

    testWidgets('the gear closes the window on the page it was opened from', (tester) async {
      await pumpModelsPage(
        tester,
        size: const Size(390, 844),
        payload: modelsPayload(page: pageJson(searchProvider: 'ddg')),
      );
      await _openSearch(tester);
      expect(find.byKey(const Key('picker_window_settings_btn')), findsOneWidget);
      await tester.tap(find.byKey(const Key('picker_window_settings_btn')));
      await _frames(tester);
      expect(find.byKey(ModelsChangeKeys.searchSheet), findsNothing);
      expect(find.byType(ProvidersPage), findsOneWidget);
    });

    testWidgets('shared Add provider button opens the search filter for the bound device', (
      tester,
    ) async {
      final setup = FakeProviderSetup(
        instances: instanceJsons(),
        templates: [
          _abilityTemplate(name: 'serper', ability: 'search'),
          _abilityTemplate(name: 'opencode-go', ability: 'chat'),
        ],
      );
      await pumpModelsPage(
        tester,
        size: const Size(390, 844),
        setup: setup,
        payload: modelsPayload(page: pageJson(searchProvider: 'ddg')),
        settings: FakeModelsSettings(),
      );
      await _openSearch(tester);

      expect(find.byKey(ModelsChangeKeys.serperAddKey), findsOneWidget);
      final add = find.byKey(ModelsChangeKeys.searchAddProvider);
      expect(add, findsOneWidget);
      await tester.ensureVisible(add);
      await tester.tap(add);
      await _frames(tester);
      await tester.pump(const Duration(seconds: 1));

      expect(find.byKey(ModelsChangeKeys.searchSheet), findsNothing);
      expect(find.byKey(const Key('add_provider_sheet')), findsOneWidget);
      expect(find.byKey(const Key('add_provider_pick_row_serper')), findsOneWidget);
      expect(find.byKey(const Key('add_provider_pick_row_opencode-go')), findsNothing);
      expect(setup.templateAgentIds.last, modelsPageDevice.id);
      expect(setup.instanceAgentIds.last, modelsPageDevice.id);
    });
  });

  group('theme roles', () {
    // The sheet is the shared window glass in both themes: surface alpha
    // .70 with one blur 15, outline .25; the boxes inside carry only the
    // faint inner layer, no second blur.
    Future<void> expectGlassSheet(WidgetTester tester, ThemeData theme) async {
      await _openChat(tester);
      final sheet = find.byKey(ModelsChangeKeys.chatSheet);
      expect(find.byType(GlassDialogSurface), findsOneWidget);
      final surface = find.ancestor(of: sheet, matching: find.byType(GlassDialogSurface));
      expect(surface, findsOneWidget);
      final glass = find
          .descendant(
            of: surface,
            matching: find.byWidgetPredicate(
              (w) => w is Container && w.decoration is BoxDecoration,
            ),
          )
          .first;
      final container = tester.widget<Container>(glass);
      final decoration = container.decoration! as BoxDecoration;
      expect(
        decoration.color,
        theme.colorScheme.surface.withValues(
          alpha: AppGlass.dialogSurfaceAlphaFor(tester.element(sheet)),
        ),
      );
      expect(
        decoration.color,
        isNot(const Color(0xFF1F1F1F)),
      );
      final border = (container.foregroundDecoration! as BoxDecoration).border! as Border;
      expect(
        border.top.color,
        theme.colorScheme.outline.withValues(alpha: AppGlass.dialogBorderAlpha),
      );
      final blur = tester.widgetList<BackdropFilter>(
        find.descendant(of: surface, matching: find.byType(BackdropFilter)),
      );
      expect(blur, hasLength(1));
      expect(blur.single.filter, AppGlass.dialogFilter);
      // The rows and headers are the shared picker parts: their boxes carry
      // no second blur over the window glass.
      expect(find.byType(PickerWindow), findsWidgets);
      final group = find.byType(SliverPickerGroup).first;
      expect(
        find.descendant(of: group, matching: find.byType(BackdropFilter)),
        findsNothing,
      );
    }

    testWidgets('light theme paints the sheet with the window glass', (tester) async {
      final theme = AppThemes.themeForStyle(
        AppThemeStyle.light,
        fontFamily: AppFontFamily.cairo,
      );
      final setup = FakeProviderSetup(
        templates: providerTemplates(),
        instances: instanceJsons(),
        snapshot: _chatSnapshot(),
      );
      await pumpModelsPage(
        tester,
        size: const Size(390, 844),
        setup: setup,
        theme: theme,
      );
      await expectGlassSheet(tester, theme);
      final title = tester.widget<Text>(
        find.text(_l10n(tester).modelsChangeChatTitle),
      );
      expect(title.style!.color, theme.colorScheme.onSurface);
    });

    testWidgets('dark theme paints the sheet with the window glass', (tester) async {
      final theme = AppThemes.themeForStyle(
        AppThemeStyle.dark,
        fontFamily: AppFontFamily.cairo,
      );
      final setup = FakeProviderSetup(
        templates: providerTemplates(),
        instances: instanceJsons(),
        snapshot: _chatSnapshot(),
      );
      await pumpModelsPage(
        tester,
        size: const Size(390, 844),
        setup: setup,
        theme: theme,
      );
      await expectGlassSheet(tester, theme);
    });

    testWidgets('muted and placeholder inks reach 4.5:1 on the composited glass in every theme and wallpaper', (
      tester,
    ) async {
      // Representative wallpaper colours recorded from the three nature
      // wallpapers: the mean and the darkest 5% by luminance.
      const wallpapers = {
        'forest': (mean: Color(0xFF64776A), dark5: Color(0xFF080F06)),
        'lake': (mean: Color(0xFF13443D), dark5: Color(0xFF010502)),
        'mountain': (mean: Color(0xFF706D6D), dark5: Color(0xFF050C07)),
      };
      const scrims = {
        AppThemeStyle.light: Color(0xBFFFFFFF),
        AppThemeStyle.sepia: Color(0xC2FBF0D9),
        AppThemeStyle.dark: Color(0xC7181818),
        AppThemeStyle.midnight: Color(0xD1000000),
      };

      Color blend(Color fg, Color bg) {
        final a = fg.a;
        int ch(double f, double b) => (f * a + b * (1 - a)).round();
        return Color.fromARGB(
          255,
          ch(fg.r * 255, bg.r * 255),
          ch(fg.g * 255, bg.g * 255),
          ch(fg.b * 255, bg.b * 255),
        );
      }

      double ratio(Color a, Color b) => (a.computeLuminance() + .05) / (b.computeLuminance() + .05) >= 1
          ? (a.computeLuminance() + .05) / (b.computeLuminance() + .05)
          : (b.computeLuminance() + .05) / (a.computeLuminance() + .05);

      final failures = <String>[];
      for (final style in AppThemeStyle.values) {
        final theme = AppThemes.themeForStyle(style, fontFamily: AppFontFamily.cairo);
        late ModelsChangeColors colors;
        late Color cardSurface;
        late Color sheetSurface;
        late Color inner;
        await tester.pumpWidget(
          MaterialApp(
            theme: theme,
            home: Builder(
              builder: (context) {
                // Resolve theme-owned values during this build; a
                // context captured across pumps keeps the old theme.
                final scheme = Theme.of(context).colorScheme;
                colors = ModelsChangeColors.of(context);
                cardSurface = scheme.surface.withValues(alpha: AppGlass.cardAlphaFor(context));
                sheetSurface = scheme.surface.withValues(alpha: AppGlass.dialogSurfaceAlphaFor(context));
                inner = AppGlass.innerSurface(context);
                return const SizedBox.shrink();
              },
            ),
          ),
        );
        for (final entry in wallpapers.entries) {
          for (final rep in [entry.value.mean, entry.value.dark5]) {
            final scrimmed = blend(scrims[style]!, rep);
            final card = blend(cardSurface, scrimmed);
            final behindSheet = blend(AppGlass.barrier, card);
            final sheet = blend(sheetSurface, behindSheet);
            final selected = blend(colors.rowSelected, sheet);
            final box = blend(inner, sheet);
            final surfaces = {'sheet': sheet, 'selected row': selected, 'box': box};
            for (final surface in surfaces.entries) {
              for (final (name, ink) in [
                ('muted', colors.muted),
                ('text', colors.text),
              ]) {
                final value = ratio(ink, surface.value);
                if (value < 4.5) {
                  failures.add('$style ${entry.key} $name on ${surface.key}: ${value.toStringAsFixed(2)}');
                }
              }
            }
            final fieldValue = ratio(colors.placeholder, surfaces['box']!);
            if (fieldValue < 4.5) {
              failures.add('$style ${entry.key} placeholder on box: ${fieldValue.toStringAsFixed(2)}');
            }
          }
        }
      }
      expect(failures, isEmpty, reason: failures.join('\n'));
    });
  });

  group('phone widths and locales', () {
    for (final width in [360.0, 390.0, 402.0]) {
      for (final locale in const [Locale('en'), Locale('ar')]) {
        testWidgets('${width.toInt()}px $locale renders every Change sheet without overflow', (tester) async {
          final setup = FakeProviderSetup(
            templates: providerTemplates(),
            instances: instanceJsons(),
            snapshot: _chatSnapshot(),
          );
          final dictation = modelsDictation();
          await pumpModelsPage(
            tester,
            size: Size(width, 844),
            locale: locale,
            setup: setup,
            dictation: dictation.cubit,
          );

          await _openChat(tester, width: width);
          expect(find.byKey(ModelsChangeKeys.chatSheet), findsOneWidget);
          final field = find.byKey(ModelsChangeKeys.searchField);
          final hint = find.descendant(
            of: field,
            matching: find.text(tester.widget<TextField>(field).decoration!.hintText!),
          );
          final magnifier = find.descendant(of: field, matching: find.byType(Icon));
          expect(tester.getCenter(hint).dy, closeTo(tester.getCenter(magnifier).dy, 1));
          expect(tester.takeException(), isNull);
          await tester.tap(find.byKey(const Key('models_change_close')));
          await _frames(tester);

          await _openTranscription(tester, width: width);
          dictation.transport.controller.add(
            _sttStatus(
              selected: 'whisper-ar',
              models: [
                _model(
                  id: 'whisper-ar',
                  name: 'Whisper Arabic',
                  installed: true,
                  sizeBytes: 874000000,
                ),
                _model(
                  id: 'whisper-small',
                  name: 'Whisper Arabic Small',
                  sizeBytes: 574000000,
                ),
              ],
            ),
          );
          await _frames(tester);
          expect(find.byKey(ModelsChangeKeys.transcriptionSheet), findsOneWidget);
          expect(tester.takeException(), isNull);
          await tester.tap(find.byKey(const Key('picker_window_close_btn')));
          await _frames(tester);

          await _openSearch(tester, width: width);
          expect(find.byKey(ModelsChangeKeys.searchSheet), findsOneWidget);
          expect(tester.takeException(), isNull);
          await tester.tap(find.byKey(const Key('picker_window_close_btn')));
          await _frames(tester);

          final sanad = find.byKey(ModelsPageKeys.providerAction('sanad'));
          await tester.ensureVisible(sanad);
          await tester.pump();
          await tester.tap(sanad);
          await _frames(tester);
          expect(find.byKey(ModelsChangeKeys.transcriptionSheet), findsOneWidget);
          dictation.transport.controller.add(
            _sttStatus(
              selected: 'whisper-ar',
              models: [
                _model(
                  id: 'whisper-ar',
                  name: 'Whisper Arabic',
                  installed: true,
                  sizeBytes: 874000000,
                ),
                _model(
                  id: 'whisper-en',
                  name: 'Whisper English',
                  installed: true,
                  sizeBytes: 264241152,
                ),
                _model(
                  id: 'whisper-small',
                  name: 'Whisper Arabic Small',
                  sizeBytes: 574000000,
                ),
              ],
            ),
          );
          await _frames(tester);
          expect(tester.takeException(), isNull);
          await tester.tap(find.byKey(const Key('picker_window_close_btn')));
          await _frames(tester);
        });
      }
    }
  });

  group('image generation Change sheet', () {
    Map<String, dynamic> candidate({
      required String id,
      required String name,
      required String templateId,
      bool ready = true,
      String? reason,
      bool selected = false,
    }) => {
      'provider_instance_id': id,
      'provider_name': name,
      'template_id': templateId,
      'place': 'cloud',
      'model': templateId == 'openai-codex' ? 'gpt-image-2' : 'gpt-image-2.6-flare',
      'ready': ready,
      if (reason != null) 'reason': reason,
      'selected': selected,
    };

    Map<String, dynamic> task({
      required String state,
      String? providerId,
      String? providerName,
      String? reason,
      List<Map<String, dynamic>>? candidates,
      bool executable = true,
    }) => {
      'ability': 'image_generation',
      'state': state,
      'executable': executable,
      if (providerId != null) 'provider_instance_id': providerId,
      if (providerName != null) 'provider_name': providerName,
      if (reason != null) 'reason': reason,
      if (candidates != null) 'candidates': candidates,
    };

    testWidgets('desktop dialog ends below its groups instead of filling the height cap', (tester) async {
      await pumpModelsPage(
        tester,
        size: const Size(1280, 900),
        settings: FakeModelsSettings(),
        payload: modelsPayload(
          page: pageJson(
            imageTask: task(
              state: 'not_chosen',
              candidates: [
                candidate(id: 'codex-1', name: 'ChatGPT', templateId: 'openai-codex'),
              ],
            ),
          ),
        ),
      );
      await _openImageGeneration(tester);

      final window = find.byType(PickerWindow);
      expect(window, findsOneWidget);
      expect(
        tester.getSize(window).height,
        lessThan(600),
        reason: 'one picture group fits the dialog; filling to the 85% cap leaves dead space below it',
      );
      expect(tester.getCenter(window).dy, closeTo(450, 1));
    });

    testWidgets('not chosen offers Choose, lists candidates with readiness, saves the chosen one', (
      tester,
    ) async {
      final settings = FakeModelsSettings();
      await pumpModelsPage(
        tester,
        size: const Size(390, 844),
        settings: settings,
        payload: modelsPayload(
          page: pageJson(
            imageTask: task(
              state: 'not_chosen',
              candidates: [
                candidate(
                  id: 'codex-1',
                  name: 'ChatGPT',
                  templateId: 'openai-codex',
                ),
                candidate(
                  id: 'openai-1',
                  name: 'OpenAI',
                  templateId: 'openai',
                ),
              ],
            ),
          ),
        ),
      );
      final l10n = _l10n(tester);
      expect(
        tester
            .widget<Text>(
              find.byKey(ModelsPageKeys.taskValue('image_generation')),
            )
            .data,
        l10n.modelsNotChosenYet,
      );
      final choose = find.byKey(
        ModelsPageKeys.taskAction('image_generation'),
      );
      expect(
        find.descendant(of: choose, matching: find.text(l10n.modelsActionChoose)),
        findsOneWidget,
      );

      await _openImageGeneration(tester);
      expect(
        find.byKey(ModelsChangeKeys.sheet('image_generation')),
        findsOneWidget,
      );
      expect(find.byKey(ModelsChangeKeys.imageOption('codex-1')), findsOneWidget);
      expect(find.byKey(ModelsChangeKeys.imageOption('openai-1')), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(ModelsChangeKeys.sheet('image_generation')),
          matching: find.byIcon(Icons.check_circle),
        ),
        findsNothing,
      );
      expect(find.byKey(ModelsChangeKeys.imageAddProvider), findsOneWidget);

      await tester.tap(find.byKey(ModelsChangeKeys.imageOption('openai-1')));
      await _frames(tester);

      expect(settings.updates, [
        {'image_generation_provider': 'openai-1'},
      ]);
      expect(find.byKey(ModelsChangeKeys.sheet('image_generation')), findsNothing);
    });

    testWidgets('chosen row offers Change and marks the chosen connection', (
      tester,
    ) async {
      final settings = FakeModelsSettings();
      await pumpModelsPage(
        tester,
        size: const Size(390, 844),
        settings: settings,
        payload: modelsPayload(
          page: pageJson(
            imageTask: task(
              state: 'chosen',
              providerId: 'codex-1',
              providerName: 'ChatGPT',
              candidates: [
                candidate(
                  id: 'codex-1',
                  name: 'ChatGPT',
                  templateId: 'openai-codex',
                  selected: true,
                ),
                candidate(
                  id: 'openai-1',
                  name: 'OpenAI',
                  templateId: 'openai',
                ),
              ],
            ),
          ),
        ),
      );
      final l10n = _l10n(tester);
      expect(
        tester
            .widget<Text>(
              find.byKey(ModelsPageKeys.taskValue('image_generation')),
            )
            .data,
        'ChatGPT',
      );
      await _openImageGeneration(tester);
      expect(
        find.descendant(
          of: find.byKey(ModelsChangeKeys.imageOption('codex-1')),
          matching: find.byIcon(Icons.check_circle),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(ModelsChangeKeys.imageOption('codex-1')),
          matching: find.text(l10n.modelsChangeImageChatGpt),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(ModelsChangeKeys.imageOption('openai-1')),
          matching: find.text(l10n.modelsChangeImageApiKey),
        ),
        findsOneWidget,
      );
      await tester.tap(find.byKey(ModelsChangeKeys.imageOption('openai-1')));
      await _frames(tester);
      expect(settings.updates, [
        {'image_generation_provider': 'openai-1'},
      ]);
    });

    testWidgets('a stored connection whose key was removed shows not ready and cannot be tapped', (
      tester,
    ) async {
      final settings = FakeModelsSettings();
      await pumpModelsPage(
        tester,
        size: const Size(390, 844),
        settings: settings,
        payload: modelsPayload(
          page: pageJson(
            imageTask: task(
              state: 'not_ready',
              providerId: 'openai-1',
              providerName: 'OpenAI',
              reason: 'key_missing',
              candidates: [
                candidate(
                  id: 'openai-1',
                  name: 'OpenAI',
                  templateId: 'openai',
                  ready: false,
                  reason: 'key_missing',
                  selected: true,
                ),
              ],
            ),
          ),
        ),
      );
      final l10n = _l10n(tester);
      expect(
        tester
            .widget<Text>(
              find.byKey(ModelsPageKeys.taskValue('image_generation')),
            )
            .data,
        l10n.modelsChangeImageNeedsAttention('OpenAI'),
      );
      await _openImageGeneration(tester);
      expect(
        find.descendant(
          of: find.byKey(ModelsChangeKeys.imageOption('openai-1')),
          matching: find.text(l10n.modelsImageKeyMissing),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(ModelsChangeKeys.imageOption('openai-1')),
          matching: find.byIcon(Icons.check_circle),
        ),
        findsOneWidget,
      );
      await tester.tap(find.byKey(ModelsChangeKeys.imageOption('openai-1')));
      await _frames(tester);
      expect(settings.updates, isEmpty);
      expect(
        find.byKey(ModelsChangeKeys.sheet('image_generation')),
        findsOneWidget,
      );
    });

    testWidgets('a removed connection stays not ready and offers Choose', (tester) async {
      await pumpModelsPage(
        tester,
        size: const Size(390, 844),
        payload: modelsPayload(
          page: pageJson(
            imageTask: task(state: 'not_ready', candidates: []),
          ),
        ),
      );
      final l10n = _l10n(tester);
      final value = find.byKey(ModelsPageKeys.taskValue('image_generation'));
      expect(tester.widget<Text>(value).data, l10n.modelsNotReady);
      final action = find.byKey(ModelsPageKeys.taskAction('image_generation'));
      expect(find.descendant(of: action, matching: find.text(l10n.modelsActionChoose)), findsOneWidget);
      await _openImageGeneration(tester);
      expect(find.byKey(ModelsChangeKeys.imageAddProvider), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(ModelsChangeKeys.sheet('image_generation')),
          matching: find.byIcon(Icons.check_circle),
        ),
        findsNothing,
      );
    });

    testWidgets('trial off keeps Coming soon with no action', (tester) async {
      await pumpModelsPage(
        tester,
        size: const Size(390, 844),
        payload: modelsPayload(page: pageJson()),
      );
      final l10n = _l10n(tester);
      expect(
        tester
            .widget<Text>(
              find.byKey(ModelsPageKeys.taskValue('image_generation')),
            )
            .data,
        l10n.modelsComingSoon,
      );
      expect(
        find.byKey(ModelsPageKeys.taskAction('image_generation')),
        findsNothing,
      );
    });

    testWidgets('second opening shows the rows at once with the line while the reload is slow', (
      tester,
    ) async {
      final payload = modelsPayload(
        page: pageJson(
          imageTask: task(
            state: 'chosen',
            providerId: 'codex-1',
            providerName: 'ChatGPT',
            candidates: [
              candidate(id: 'codex-1', name: 'ChatGPT', templateId: 'openai-codex', selected: true),
            ],
          ),
        ),
      );
      final result = await pumpModelsPage(
        tester,
        size: const Size(390, 844),
        payload: payload,
      );
      await _openImageGeneration(tester);
      expect(find.byKey(ModelsChangeKeys.imageOption('codex-1')), findsOneWidget);
      await tester.tap(find.byKey(const Key('picker_window_close_btn')));
      await _frames(tester);
      expect(find.byKey(ModelsChangeKeys.sheet('image_generation')), findsNothing);

      result.commands.gate = Completer<Map<String, dynamic>>();
      await _openImageGeneration(tester);
      final sheet = find.byKey(ModelsChangeKeys.sheet('image_generation'));
      expect(find.byKey(ModelsChangeKeys.imageOption('codex-1')), findsOneWidget);
      expect(
        find.descendant(
          of: sheet,
          matching: find.byWidgetPredicate(
            (w) => w is LinearProgressIndicator && w.minHeight == 2,
          ),
        ),
        findsOneWidget,
      );

      result.commands.gate!.complete(payload);
      await _frames(tester);
      expect(
        find.descendant(
          of: sheet,
          matching: find.byWidgetPredicate(
            (w) => w is LinearProgressIndicator && w.minHeight == 2,
          ),
        ),
        findsNothing,
      );
      expect(find.byKey(ModelsChangeKeys.imageOption('codex-1')), findsOneWidget);

      // A failed quiet reload keeps the rows that were already shown.
      await tester.tap(find.byKey(const Key('picker_window_close_btn')));
      await _frames(tester);
      result.commands.gate = null;
      result.commands.error = StateError('offline');
      await _openImageGeneration(tester);
      expect(find.byKey(ModelsChangeKeys.imageOption('codex-1')), findsOneWidget);
      expect(find.byKey(ModelsChangeKeys.retry), findsNothing);
    });

    testWidgets('the gear shows with nothing chosen and only closes the window', (tester) async {
      await pumpModelsPage(
        tester,
        size: const Size(390, 844),
        payload: modelsPayload(
          page: pageJson(
            imageTask: task(
              state: 'not_ready',
              candidates: [
                candidate(id: 'openai-1', name: 'OpenAI', templateId: 'openai'),
              ],
            ),
          ),
        ),
      );
      await _openImageGeneration(tester);
      expect(find.byKey(const Key('picker_window_settings_btn')), findsOneWidget);
      await tester.tap(find.byKey(const Key('picker_window_settings_btn')));
      await _frames(tester);
      expect(find.byKey(ModelsChangeKeys.sheet('image_generation')), findsNothing);
      expect(find.byType(ProvidersPage), findsOneWidget);
    });

    Future<void> pumpImageSheet(
      WidgetTester tester, {
      required ProviderPageClient pageClient,
      required FakeModelsSettings settings,
      List<dynamic> candidates = const [],
    }) async {
      await pumpTestApp(
        tester,
        locale: const Locale('en'),
        child: Builder(
          builder: (context) => TextButton(
            onPressed: () => unawaited(
              showImageGenerationChangeSheet(
                context,
                device: modelsPageDevice,
                client: settings,
                candidates: candidates.cast(),
                pageClient: pageClient,
              ),
            ),
            child: const Text('open'),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await _frames(tester);
    }

    testWidgets('opens on the per-device answer ProviderPageClient keeps, not on empty candidates', (tester) async {
      final payload = modelsPayload(
        page: pageJson(
          imageTask: task(
            state: 'chosen',
            providerId: 'codex-1',
            providerName: 'ChatGPT',
            candidates: [
              candidate(id: 'codex-1', name: 'ChatGPT', templateId: 'openai-codex', selected: true),
            ],
          ),
        ),
      );
      final commands = FakeModelsCommands(response: payload);
      final pageClient = ProviderPageClient(commands);
      await pageClient.load(modelsPageDevice);
      commands.gate = Completer<Map<String, dynamic>>();

      await pumpImageSheet(tester, pageClient: pageClient, settings: FakeModelsSettings());
      expect(find.byKey(ModelsChangeKeys.imageOption('codex-1')), findsOneWidget);
      expect(
        find.byWidgetPredicate((w) => w is LinearProgressIndicator && w.minHeight == 2),
        findsOneWidget,
      );
      commands.gate!.complete(payload);
      await _frames(tester);
    });

    testWidgets('a failed first read with nothing kept shows the retry card and retry loads the list', (
      tester,
    ) async {
      final payload = modelsPayload(
        page: pageJson(
          imageTask: task(
            state: 'chosen',
            providerId: 'codex-1',
            providerName: 'ChatGPT',
            candidates: [
              candidate(id: 'codex-1', name: 'ChatGPT', templateId: 'openai-codex', selected: true),
            ],
          ),
        ),
      );
      final commands = FakeModelsCommands(error: StateError('offline'));
      final pageClient = ProviderPageClient(commands);
      await pumpImageSheet(tester, pageClient: pageClient, settings: FakeModelsSettings());
      expect(find.byKey(ModelsChangeKeys.retry), findsOneWidget);

      commands.error = null;
      commands.response = payload;
      await tester.tap(find.byKey(ModelsChangeKeys.retry));
      await _frames(tester);
      expect(find.byKey(ModelsChangeKeys.imageOption('codex-1')), findsOneWidget);
      expect(find.byKey(ModelsChangeKeys.retry), findsNothing);
    });

    testWidgets('an older Agent without candidates shows no button', (tester) async {
      await pumpModelsPage(
        tester,
        size: const Size(390, 844),
        payload: modelsPayload(
          page: pageJson(
            imageTask: task(state: 'chosen', providerName: 'ChatGPT'),
          ),
        ),
      );
      expect(
        find.byKey(ModelsPageKeys.taskAction('image_generation')),
        findsNothing,
      );
      expect(
        tester
            .widget<Text>(
              find.byKey(ModelsPageKeys.taskValue('image_generation')),
            )
            .data,
        'ChatGPT',
      );
    });
  });

  // Evidence pictures ride on this suite behind the same environment
  // variable the old standalone screenshot file used; without it no
  // capture test is registered at all (nothing always-skipping).
  final screenshotDir = Platform.environment['SANAD_SCREENSHOT_DIR'];
  if (screenshotDir != null && screenshotDir.trim().isNotEmpty) {
    for (final surface in const [
      'chat',
      'transcription',
      'search',
      'serper-key',
      'sanad',
      'image',
      'image-row',
    ]) {
      for (final locale in const [Locale('en'), Locale('ar')]) {
        testWidgets(
          'evidence $surface ${locale.languageCode} 402px',
          (tester) => captureModelsChangeSurface(
            tester,
            surface: surface,
            outputDir: screenshotDir,
            fileName: '$surface-${locale.languageCode}-402.png',
            locale: locale,
            size: const Size(402, 900),
          ),
          timeout: const Timeout(Duration(seconds: 60)),
        );
      }
      testWidgets(
        'evidence $surface ar desktop',
        (tester) => captureModelsChangeSurface(
          tester,
          surface: surface,
          outputDir: screenshotDir,
          fileName: '$surface-ar-desktop.png',
          locale: const Locale('ar'),
          size: const Size(1180, 800),
        ),
        timeout: const Timeout(Duration(seconds: 60)),
      );
    }
  }
}
