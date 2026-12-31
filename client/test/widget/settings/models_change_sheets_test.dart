import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/core/presentation/bloc/appearance/appearance_state.dart';
import 'package:sanad_client/core/theme/app_themes.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/provider_setup/data/models/model_cache_snapshot_dto.dart';
import 'package:sanad_client/features/provider_setup/data/models/provider_template_dto.dart';
import 'package:sanad_client/features/provider_setup/data/provider_setup_client.dart';
import 'package:sanad_client/features/settings/presentation/widgets/settings_pages/models_change_shell.dart';
import 'package:sanad_client/features/settings/presentation/widgets/settings_pages/models_page_widgets.dart';
import 'package:sanad_client/features/settings/data/provider_page_client.dart';
import 'package:sanad_client/features/settings/presentation/widgets/settings_pages/provider_manage_page.dart';
import 'package:sanad_client/features/settings/presentation/widgets/settings_pages/providers_page.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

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
        expect(find.byType(ModelsChangeLoading), findsOneWidget);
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
        await tester.tap(find.byKey(const Key('models_change_close')));
        await _frames(tester);

        await _openSearch(tester);
        expect(find.byKey(ModelsChangeKeys.searchSheet), findsOneWidget);
        expect(note, findsNothing);
        expect(tester.takeException(), isNull);
        await tester.tap(find.byKey(const Key('models_change_close')));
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

      expect(find.byType(ModelsChangeLoading), findsOneWidget);
      gate.complete(_chatSnapshot());
      await _frames(tester);
      expect(find.byType(ModelsChangeLoading), findsNothing);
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
      expect(find.byType(ModelsChangeBox), findsOneWidget);
      expect(find.byKey(const Key('dictation_download_whisper-en')), findsNothing);
      expect(find.byKey(const Key('dictation_download_whisper-small')), findsOneWidget);
      expect(find.text(_l10n(tester).modelsChangeAudioNeverLeaves), findsOneWidget);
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
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(ModelsChangeKeys.transcriptionSource('groq-1')),
          matching: find.text(l10n.modelsChangeTranscriptionBatch),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(ModelsChangeKeys.transcriptionSource('groq-1')),
          matching: find.text(l10n.modelsChangeTranscriptionConnected),
        ),
        findsOneWidget,
      );
      expect(find.text(l10n.modelsChangeTranscriptionCloudNote), findsOneWidget);
      // The local model is the one in use: exactly one check mark.
      expect(find.byType(ModelsChangeCheckMark), findsOneWidget);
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
      expect(find.byType(ModelsChangeCheckMark), findsOneWidget);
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

    testWidgets('Groq without a connection at 360 in Arabic: Add key opens the flow at Groq', (
      tester,
    ) async {
      final dictation = modelsDictation();
      final setup = FakeProviderSetup(
        instances: instanceJsons(),
        templates: [
          ...providerTemplates(),
          const ProviderTemplateDto(
            name: 'groq',
            displayName: 'Groq',
            description: 'Cloud models',
            authType: 'api_key',
            authFlow: 'api_key',
            apiMode: 'chat_completions',
            supportsModelFetch: true,
            disconnectable: true,
            fallbackModels: [],
            aliases: [],
          ),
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

      expect(find.byKey(ModelsChangeKeys.transcriptionGroqAddKey), findsOneWidget);
      await tester.tap(find.byKey(ModelsChangeKeys.transcriptionGroqAddKey));
      await _frames(tester);
      await tester.pump(const Duration(seconds: 1));
      expect(find.byKey(const Key('add_provider_sheet')), findsOneWidget);
      // The deep link preselects Groq: its key step is already open, not the
      // template picker.
      expect(find.byKey(const Key('add_provider_api_key_field')), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(const Key('add_provider_sheet')),
          matching: find.text('Groq'),
        ),
        findsWidgets,
      );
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

    testWidgets('Deepgram without a connection: Add key opens its key step', (tester) async {
      final dictation = modelsDictation();
      final setup = FakeProviderSetup(
        instances: instanceJsons(),
        templates: [
          ...providerTemplates(),
          const ProviderTemplateDto(
            name: 'deepgram',
            displayName: 'Deepgram',
            description: 'Cloud models',
            authType: 'api_key',
            authFlow: 'api_key',
            apiMode: 'chat_completions',
            supportsModelFetch: true,
            disconnectable: true,
            fallbackModels: [],
            aliases: [],
          ),
        ],
      );
      await pumpModelsPage(
        tester,
        size: const Size(402, 900),
        setup: setup,
        locale: const Locale('ar'),
        payload: modelsPayload(page: _pageWithGroq()),
        dictation: dictation.cubit,
      );
      await _openTranscription(tester, width: 402);
      dictation.transport.controller.add(_statusWithSource(_groqSource));
      await _frames(tester);

      final l10n = _l10n(tester);
      expect(
        find.descendant(
          of: find.byKey(ModelsChangeKeys.transcriptionDeepgramAddKey),
          matching: find.text(l10n.modelsChangeSearchAddKey),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(ModelsChangeKeys.transcriptionSource('deepgram-add-key')),
          matching: find.text('النص يصل أثناء الكلام'),
        ),
        findsOneWidget,
      );
      await tester.tap(find.byKey(ModelsChangeKeys.transcriptionDeepgramAddKey));
      await _frames(tester);
      await tester.pump(const Duration(seconds: 1));
      expect(find.byKey(const Key('add_provider_sheet')), findsOneWidget);
      expect(find.byKey(const Key('add_provider_api_key_field')), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(const Key('add_provider_sheet')),
          matching: find.text('Deepgram'),
        ),
        findsWidgets,
      );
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
        findsOneWidget,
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
      expect(find.byKey(ModelsChangeKeys.transcriptionSheet), findsOneWidget);

      // The inspected device switches to B while A's save is outstanding;
      // B answers its own status ask. A's sheet must already be closed and
      // must not take B's (or a late A) answer.
      final other = DeviceConfig(id: 'dev-2', name: 'Other', isOnline: true);
      final switched = dictation.cubit.refreshStatus(other);
      await tester.pump();
      dictation.transport.controller.add(_statusWithSource(_internalSource));
      await tester.pump();
      await switched;
      await _frames(tester);
      expect(find.byKey(ModelsChangeKeys.transcriptionSheet), findsNothing);

      dictation.transport.controller.add(_statusWithSource(_groqSource));
      dictation.transport.controller.add({
        'event': 'dictation_error',
        'code': 'quota_exceeded',
      });
      await _frames(tester);
      expect(find.byKey(ModelsChangeKeys.transcriptionSheet), findsNothing);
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

    testWidgets('a usable Serper connection is offered as the connection and saves Serper', (
      tester,
    ) async {
      final settings = FakeModelsSettings(serperConfigured: true);
      final page = pageJson(
        searchProvider: 'ddg',
        searchConnectionId: 'serper-1',
      );
      page['providers'] = [
        ...(page['providers'] as List),
        providerJson(
          id: 'serper-1',
          name: 'Serper',
          templateId: 'serper',
          place: 'cloud',
          state: 'ready',
          abilities: const [
            {
              'ability': 'search',
              'enabled': true,
              'executable': true,
              'wire': 'serper_search',
            },
          ],
        ),
      ];
      await pumpModelsPage(
        tester,
        size: const Size(390, 844),
        payload: modelsPayload(page: page),
        settings: settings,
      );
      await _openSearch(tester);

      final row = find.byKey(ModelsChangeKeys.searchSerperConnection('serper-1'));
      expect(row, findsOneWidget);
      expect(find.descendant(of: row, matching: find.text('Serper')), findsOneWidget);
      expect(find.byKey(ModelsChangeKeys.serperAddKey), findsNothing);

      await tester.tap(row);
      await _frames(tester);

      expect(settings.updates, [
        {'web_search_provider': 'serper'},
      ]);
      expect(find.byKey(ModelsChangeKeys.searchSheet), findsNothing);
    });

    testWidgets('a keyless Serper connection is not selectable and its add key row opens its editor', (
      tester,
    ) async {
      final settings = FakeModelsSettings();
      final page = pageJson(searchProvider: 'ddg');
      page['providers'] = [
        ...(page['providers'] as List),
        providerJson(
          id: 'serper-1',
          name: 'Serper',
          templateId: 'serper',
          place: 'cloud',
          state: 'needs_auth',
          abilities: const [
            {
              'ability': 'search',
              'enabled': true,
              'executable': true,
              'wire': 'serper_search',
            },
          ],
        ),
      ];
      final setup = FakeProviderSetup(
        instances: [
          {
            'id': 'serper-1',
            'template_id': 'serper',
            'display_name': 'Serper',
            'protocol': 'openai_compatible',
            'auth_method': 'api_key',
            'status': 'needs_auth',
            'abilities': [
              {'ability': 'search', 'enabled': true, 'executable': true, 'wire': 'serper_search'},
            ],
          },
        ],
      );
      await pumpModelsPage(
        tester,
        size: const Size(390, 844),
        payload: modelsPayload(page: page),
        settings: settings,
        setup: setup,
      );
      await _openSearch(tester);

      expect(find.byKey(ModelsChangeKeys.searchSerperConnection('serper-1')), findsNothing);
      final row = find.byKey(ModelsChangeKeys.searchOptionSerper);
      expect(row, findsOneWidget);
      expect(find.byKey(ModelsChangeKeys.serperAddKey), findsOneWidget);

      await tester.tap(row);
      await _frames(tester);
      expect(settings.updates, isEmpty);
      expect(find.byKey(ModelsChangeKeys.searchSheet), findsOneWidget);

      await tester.tap(find.byKey(ModelsChangeKeys.serperAddKey));
      await _frames(tester);
      await tester.pump();
      expect(find.byKey(ModelsChangeKeys.searchSheet), findsNothing);
      expect(find.byType(ProviderManagePage), findsOneWidget);
    });

    testWidgets(
      'an external or legacy key stays unnamed Serper beside a keyless connection',
      (tester) async {
        for (final managedExternally in [true, false]) {
          final settings = FakeModelsSettings(
            serperConfigured: true,
            serperKeyManagedExternally: managedExternally,
          );
          final page = pageJson(searchProvider: 'ddg');
          page['providers'] = [
            ...(page['providers'] as List),
            providerJson(
              id: 'serper-1',
              name: 'My Serper Search',
              templateId: 'serper',
              place: 'cloud',
              state: 'needs_auth',
              abilities: const [
                {
                  'ability': 'search',
                  'enabled': true,
                  'executable': true,
                  'wire': 'serper_search',
                },
              ],
            ),
          ];
          await pumpModelsPage(
            tester,
            size: const Size(390, 844),
            payload: modelsPayload(page: page),
            settings: settings,
          );
          await _openSearch(tester);

          expect(
            find.byKey(ModelsChangeKeys.searchSerperConnection('serper-1')),
            findsNothing,
          );
          final row = find.byKey(ModelsChangeKeys.searchOptionSerper);
          expect(row, findsOneWidget);
          expect(
            find.descendant(of: row, matching: find.text('Serper')),
            findsOneWidget,
          );
          expect(
            find.descendant(
              of: row,
              matching: find.text('My Serper Search'),
            ),
            findsNothing,
          );
          expect(find.byKey(ModelsChangeKeys.serperAddKey), findsNothing);

          await tester.tap(row);
          await _frames(tester);
          expect(settings.updates, [
            {'web_search_provider': 'serper'},
          ]);
          expect(find.byKey(ModelsChangeKeys.searchSheet), findsNothing);
        }
      },
    );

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
          matching: find.byType(ModelsChangeCheckMark),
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
  });

  group('theme roles', () {
    testWidgets('light theme paints the sheet from the local colour scheme', (tester) async {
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
      await _openChat(tester);

      final decoration = tester.widget<Container>(find.byKey(ModelsChangeKeys.chatSheet)).decoration as BoxDecoration;
      expect(decoration.color, theme.colorScheme.surface);
      expect(decoration.color, isNot(const Color(0xFF1F1F1F)));
      final title = tester.widget<Text>(
        find.text(_l10n(tester).modelsChangeChatTitle),
      );
      expect(title.style!.color, theme.colorScheme.onSurface);
    });

    testWidgets('dark theme keeps the approved sheet surface', (tester) async {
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
      await _openChat(tester);

      final decoration = tester.widget<Container>(find.byKey(ModelsChangeKeys.chatSheet)).decoration as BoxDecoration;
      expect(decoration.color, const Color(0xFF1F1F1F));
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
                  id: 'whisper-small',
                  name: 'Whisper Arabic Small',
                  sizeBytes: 574000000,
                ),
              ],
            ),
          );
          await _frames(tester);
          expect(tester.takeException(), isNull);
          await tester.tap(find.byKey(const Key('models_change_close')));
          await _frames(tester);

          await _openSearch(tester, width: width);
          expect(find.byKey(ModelsChangeKeys.searchSheet), findsOneWidget);
          expect(tester.takeException(), isNull);
          await tester.tap(find.byKey(const Key('models_change_close')));
          await _frames(tester);

          final sanad = find.byKey(ModelsPageKeys.providerAction('sanad'));
          await tester.ensureVisible(sanad);
          await tester.pump();
          await tester.tap(sanad);
          await _frames(tester);
          expect(find.byKey(ModelsChangeKeys.sanadModelsPage), findsOneWidget);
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
          await tester.tap(find.byKey(ModelsChangeKeys.sanadBack));
          await _frames(tester);
        });
      }
    }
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
