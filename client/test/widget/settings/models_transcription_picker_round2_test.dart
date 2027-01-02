import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/core/di/injection.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/dictation/domain/dictation_transport.dart';
import 'package:sanad_client/features/dictation/domain/dictation_transcription_source.dart';
import 'package:sanad_client/features/dictation/domain/dictation_transport_resolver.dart';
import 'package:sanad_client/features/dictation/presentation/bloc/dictation_cubit.dart';
import 'package:sanad_client/features/dictation/presentation/bloc/dictation_state.dart';
import 'package:sanad_client/features/provider_setup/data/models/provider_ability_state_dto.dart';
import 'package:sanad_client/features/provider_setup/data/models/provider_template_dto.dart';
import 'package:sanad_client/features/provider_setup/data/provider_setup_client.dart';
import 'package:sanad_client/features/settings/data/provider_page_client.dart';
import 'package:sanad_client/features/settings/presentation/widgets/settings_pages/models_change_shell.dart';
import 'package:sanad_client/features/settings/presentation/widgets/settings_pages/models_transcription_picker.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:sanad_client/shared/widgets/picker/picker_provider_header.dart';
import 'package:sanad_client/shared/widgets/picker/picker_row.dart';

import 'support/models_page_fixtures.dart';
import '../../helpers/dictation_fakes.dart';
import '../../helpers/pump_app.dart';

class _UnusedResolver implements DictationResolver {
  @override
  Future<DictationTransport> resolve({
    required DeviceConfig device,
    required String sessionId,
  }) => throw UnimplementedError('recording cubit never resolves');
}

class _RecordingCubit extends DictationCubit {
  _RecordingCubit({bool? Function(String deviceId)? sourceSelectionSupported})
    : super(
        resolver: _UnusedResolver(),
        capture: SilentDictationCapture(),
        sourceSelectionSupported: sourceSelectionSupported,
      );

  int refreshes = 0;

  void show(DictationModelStatus model) => emit(DictationState(model: model));

  @override
  Future<void> refreshStatus(
    DeviceConfig device, {
    Duration timeout = const Duration(seconds: 4),
    bool silent = false,
    bool Function()? stillCurrent,
  }) async {
    refreshes++;
  }
}

Map<String, dynamic> _model({
  required String id,
  required String name,
  bool installed = true,
}) => {
  'id': id,
  'name': name,
  'hosted': true,
  'installed': installed,
  'size_bytes': 100 * 1024 * 1024,
};

Map<String, dynamic> _status({
  String? selected,
  bool ready = true,
  List<Map<String, dynamic>> models = const [],
  Map<String, dynamic>? source,
}) => {
  'event': 'stt_status',
  'supported': true,
  'selected': selected,
  'ready': ready,
  'models': models,
  if (source != null) 'source': source,
};

const _internalSource = {
  'source': 'internal',
  'provider_id': null,
  'provider_name': 'Sanad',
  'place': 'inside_sanad',
  'mode': 'batch',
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

Map<String, dynamic> _cloudPage({
  String? groqModel,
  String? transcriptionTaskModel,
}) {
  final base = pageJson();
  final providers = <Map<String, dynamic>>[
    for (final raw in base['providers'] as List)
      if (raw is Map && raw['id'] == 'sanad')
        Map<String, dynamic>.from(raw),
    providerJson(
      id: 'groq-1',
      name: 'Groq',
      templateId: 'groq',
      place: 'cloud',
      state: 'ready',
      abilities: [
        {
          'ability': 'transcription',
          'enabled': true,
          'executable': true,
          if (groqModel != null) 'default_model': groqModel,
        },
      ],
    ),
  ];
  if (transcriptionTaskModel != null) {
    final tasks = <Map<String, dynamic>>[
      for (final raw in base['tasks'] as List)
        if (raw is Map && raw['ability'] == 'transcription')
          {
            'ability': 'transcription',
            'state': 'chosen',
            'executable': true,
            'provider_instance_id': 'groq-1',
            'provider_name': 'Groq',
            'place': 'cloud',
            'model_name': transcriptionTaskModel,
          }
        else if (raw is Map)
          Map<String, dynamic>.from(raw),
    ];
    base['tasks'] = tasks;
  }
  base['providers'] = providers;
  return base;
}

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

Future<void> _openPicker(
  WidgetTester tester, {
  required DictationCubit cubit,
  ProviderPageClient? pageClient,
  ProviderSetupClient? setupClient,
}) async {
  await pumpTestApp(
    tester,
    locale: const Locale('en'),
    child: Builder(
      builder: (context) => TextButton(
        key: const Key('open_picker'),
        onPressed: () => showTranscriptionPicker(
          context,
          device: modelsPageDevice,
          cubit: cubit,
          pageClient: pageClient,
          setupClient: setupClient,
        ),
        child: const Text('open'),
      ),
    ),
  );
  await tester.tap(find.byKey(const Key('open_picker')));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
}

Future<void> _closePicker(WidgetTester tester) async {
  final close = find.byKey(const Key('picker_window_close_btn'));
  if (close.evaluate().isEmpty) return;
  await tester.tap(close);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
  await tester.pump(const Duration(seconds: 5));
}

void main() {
  testWidgets('an unknown source marks nothing while a known internal source marks both rows', (
    tester,
  ) async {
    final dictation = modelsDictation();
    await _openPicker(tester, cubit: dictation.cubit);
    await tester.pump();

    dictation.transport.controller.add(
      _status(
        selected: 'whisper-ar',
        models: [_model(id: 'whisper-ar', name: 'Whisper Arabic')],
      ),
    );
    await tester.pump();
    await tester.pump();

    expect(find.byIcon(Icons.check_circle), findsNothing);
    final row = find.byKey(ModelsChangeKeys.transcriptionOption('whisper-ar'));
    expect(tester.widget<PickerRow>(row).selected, isFalse);
    expect(find.textContaining('Used now'), findsNothing);

    dictation.transport.controller.add(
      _status(
        models: [_model(id: 'whisper-ar', name: 'Whisper Arabic')],
        source: _internalSource,
      ),
    );
    await tester.pump();
    await tester.pump();
    expect(find.byIcon(Icons.check_circle), findsNothing);

    dictation.transport.controller.add(
      _status(
        selected: 'whisper-ar',
        models: [_model(id: 'whisper-ar', name: 'Whisper Arabic')],
        source: _internalSource,
      ),
    );
    await tester.pump();
    await tester.pump();

    expect(find.byIcon(Icons.check_circle), findsNWidgets(2));
    expect(tester.widget<PickerRow>(row).selected, isTrue);
    final header = tester.widget<PickerProviderHeader>(
      find.byType(PickerProviderHeader).first,
    );
    expect(header.selected, isTrue);
    await _closePicker(tester);
  });

  testWidgets('cloud groups open from the cached page first frame and refresh in place', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(402, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final dictation = modelsDictation();
    final commands = FakeModelsCommands(
      response: modelsPayload(page: _cloudPage(groqModel: 'whisper-large-v3-turbo')),
    );
    final pageClient = ProviderPageClient(commands);
    await pageClient.load(modelsPageDevice);
    final gate = Completer<Map<String, dynamic>>();
    commands.gate = gate;

    await _openPicker(tester, cubit: dictation.cubit, pageClient: pageClient);

    // Cached cloud group is present before any local status or provider read
    // answers, even though there are no local rows yet.
    expect(find.byKey(ModelsChangeKeys.transcriptionSource('groq-1')), findsOneWidget);
    expect(find.text('whisper-large-v3-turbo'), findsOneWidget);
    expect(find.text('Groq'), findsOneWidget, reason: 'header carries provider name');
    expect(find.text('With your key'), findsOneWidget);
    final refresh = tester.widget<IconButton>(
      find.byKey(const Key('picker_window_refresh_btn')),
    );
    expect(refresh.onPressed, isNull, reason: 'the refresh read is in flight');

    // The refreshed answer replaces the cloud group in place.
    final refreshed = modelsPayload(page: _cloudPage(groqModel: 'nova-3'));
    commands.response = refreshed;
    commands.gate = null;
    gate.complete(refreshed);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('nova-3'), findsOneWidget);
    expect(find.text('whisper-large-v3-turbo'), findsNothing);
    await _closePicker(tester);
  });

  testWidgets('a cloud group with no local rows still renders and a reported model names the row', (
    tester,
  ) async {
    final dictation = modelsDictation();
    final commands = FakeModelsCommands(
      response: modelsPayload(
        page: _cloudPage(transcriptionTaskModel: 'whisper-large-v3'),
      ),
    );
    final pageClient = ProviderPageClient(commands);
    await pageClient.load(modelsPageDevice);
    await _openPicker(tester, cubit: dictation.cubit, pageClient: pageClient);

    dictation.transport.controller.add(
      _status(selected: null, models: const [], source: _internalSource),
    );
    await tester.pump();
    await tester.pump();

    expect(find.byKey(ModelsChangeKeys.transcriptionSource('groq-1')), findsOneWidget);
    expect(find.text('whisper-large-v3'), findsOneWidget);
    expect(find.text('Groq'), findsOneWidget);
    await _closePicker(tester);
  });

  testWidgets('a cloud row falls back to the provider name when no model is reported', (
    tester,
  ) async {
    final dictation = modelsDictation();
    final commands = FakeModelsCommands(response: modelsPayload(page: _cloudPage()));
    final pageClient = ProviderPageClient(commands);
    await pageClient.load(modelsPageDevice);
    await _openPicker(tester, cubit: dictation.cubit, pageClient: pageClient);

    expect(find.text('Groq'), findsNWidgets(2));
    await _closePicker(tester);
  });

  testWidgets('phone sheet fits short content and caps long content', (tester) async {
    tester.view.physicalSize = const Size(402, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final dictation = modelsDictation();
    await _openPicker(tester, cubit: dictation.cubit);
    dictation.transport.controller.add(
      _status(
        selected: 'whisper-ar',
        source: _internalSource,
        models: [_model(id: 'whisper-ar', name: 'Whisper Arabic')],
      ),
    );
    await tester.pump();
    await tester.pump();

    final sheet = find.byKey(ModelsChangeKeys.transcriptionSheet);
    final shortHeight = tester.getSize(sheet).height;
    expect(shortHeight, lessThan(750), reason: 'the sheet fits its content, not 90% height');
    expect(tester.getTopLeft(sheet).dy, greaterThan(100));

    dictation.transport.controller.add(
      _status(
        selected: 'whisper-ar',
        source: _internalSource,
        models: [
          for (var i = 0; i < 30; i++)
            _model(id: 'm$i', name: 'Model $i', installed: i == 0),
        ],
      ),
    );
    await tester.pump();
    await tester.pump();
    final longHeight = tester.getSize(sheet).height;
    expect(longHeight, lessThanOrEqualTo(810.5));
    expect(longHeight, greaterThan(shortHeight));
    await _closePicker(tester);
  });

  testWidgets('device boundary closes the picker and an open delete confirmation without sending delete', (
    tester,
  ) async {
    final dictation = modelsDictation();
    await _openPicker(tester, cubit: dictation.cubit);
    dictation.transport.controller.add(
      _status(
        selected: 'whisper-ar',
        source: _internalSource,
        models: [
          _model(id: 'whisper-ar', name: 'Whisper Arabic'),
          _model(id: 'whisper-en', name: 'Whisper English'),
        ],
      ),
    );
    await tester.pump();
    await tester.pump();

    await tester.tap(find.byKey(ModelsChangeKeys.sanadDelete('whisper-en')));
    await tester.pumpAndSettle();
    final l10n = AppLocalizations.of(
      tester.element(find.byKey(ModelsChangeKeys.sanadConfirmDelete)),
    )!;
    expect(find.text(l10n.modelsSanadDeleteTitle), findsOneWidget);

    dictation.transport.commands.clear();
    dictation.cubit.modelCache.retainDevices(const {'dev-other'});
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.text(l10n.modelsSanadDeleteTitle), findsNothing);
    expect(find.byKey(ModelsChangeKeys.transcriptionSheet), findsNothing);
    expect(dictation.transport.commands, isNot(contains('deleteModel')));

    // Re-adding the device opens a fresh list: the boundary cleared the old rows.
    dictation.cubit.modelCache.retainDevices({modelsPageDevice.id});
    await _openPicker(tester, cubit: dictation.cubit);
    expect(find.byKey(ModelsChangeKeys.transcriptionOption('whisper-ar')), findsNothing);
    expect(find.byType(ModelsChangeLoading), findsWidgets);
    await _closePicker(tester);
  });

  testWidgets('account reset drops a pending select and its late answers', (tester) async {
    final dictation = modelsDictation();
    final commands = FakeModelsCommands(
      response: modelsPayload(page: _cloudPage(groqModel: 'whisper-large-v3-turbo')),
    );
    final pageClient = ProviderPageClient(commands);
    await pageClient.load(modelsPageDevice);
    await _openPicker(tester, cubit: dictation.cubit, pageClient: pageClient);

    dictation.transport.controller.add(
      _status(
        selected: 'whisper-ar',
        source: _internalSource,
        models: [_model(id: 'whisper-ar', name: 'Whisper Arabic')],
      ),
    );
    await tester.pump();
    await tester.pump();
    await tester.tap(find.byKey(ModelsChangeKeys.transcriptionSource('groq-1')));
    await tester.pump();
    expect(
      dictation.transport.commands,
      contains('selectTranscriptionSource'),
    );
    final sends = dictation.transport.commands.length;

    dictation.cubit.modelCache.retainDevices(const {}, reset: true);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byKey(ModelsChangeKeys.transcriptionSheet), findsNothing);

    dictation.transport.controller.add(
      _status(
        selected: 'whisper-ar',
        source: _groqSource,
        models: [_model(id: 'whisper-ar', name: 'Whisper Arabic')],
      ),
    );
    dictation.transport.controller.add({
      'event': 'dictation_error',
      'code': 'quota_exceeded',
    });
    await tester.pump();
    await tester.pump();
    expect(find.byKey(ModelsChangeKeys.transcriptionSheet), findsNothing);
    expect(dictation.transport.commands.length, sends);
  });

  testWidgets('preparation refresh stops at the cap for that attempt and resets on a new attempt', (
    tester,
  ) async {
    final cubit = _RecordingCubit();
    addTearDown(cubit.close);
    await pumpTestApp(
      tester,
      child: TranscriptionPicker(device: modelsPageDevice, cubit: cubit),
    );
    const preparing = DictationModelStatus(
      readinessReason: 'native_runtime_preparing',
      isPlatformSupported: true,
    );
    cubit.show(preparing);
    await tester.pump();
    final opening = cubit.refreshes;

    for (var i = 0; i < 151; i++) {
      await tester.pump(const Duration(seconds: 2));
    }
    final capped = cubit.refreshes;
    expect(capped - opening, 150);
    await tester.pump(const Duration(seconds: 10));
    expect(cubit.refreshes, capped, reason: 'the preparation cap is final for the attempt');

    cubit.show(
      const DictationModelStatus(
        readinessReason: 'native_runtime_prepare_failed',
        isPlatformSupported: true,
      ),
    );
    await tester.pump();
    cubit.show(preparing);
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
    expect(cubit.refreshes, capped + 1, reason: 'a new attempt arms a fresh cadence');
    cubit.show(
      const DictationModelStatus(
        readinessReason: 'native_runtime_prepare_failed',
        isPlatformSupported: true,
      ),
    );
    await tester.pump();
  });

  testWidgets('one Add provider button opens the add flow on the transcription filter for the bound device', (
    tester,
  ) async {
    final setup = FakeProviderSetup(
      instances: instanceJsons(),
      templates: [
        _abilityTemplate(name: 'groq', ability: 'transcription', wire: 'batch'),
        _abilityTemplate(name: 'transform', ability: 'chat'),
      ],
    );
    getIt.registerLazySingleton<ProviderSetupClient>(() => setup);
    addTearDown(() => getIt.unregister<ProviderSetupClient>());
    tester.view.physicalSize = const Size(402, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final dictation = modelsDictation();
    await _openPicker(tester, cubit: dictation.cubit);
    dictation.transport.controller.add(
      _status(
        selected: 'whisper-ar',
        source: _internalSource,
        models: [_model(id: 'whisper-ar', name: 'Whisper Arabic')],
      ),
    );
    await tester.pump();
    await tester.pump();

    final add = find.byKey(ModelsChangeKeys.transcriptionAddProvider);
    expect(add, findsOneWidget);
    await tester.ensureVisible(add);
    await tester.tap(add);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(seconds: 1));

    expect(find.byKey(ModelsChangeKeys.transcriptionSheet), findsNothing);
    expect(find.byKey(const Key('add_provider_sheet')), findsOneWidget);
    expect(find.byKey(const Key('add_provider_pick_row_groq')), findsOneWidget);
    expect(find.byKey(const Key('add_provider_pick_row_transform')), findsNothing);
    expect(setup.templateAgentIds.last, modelsPageDevice.id);
    expect(setup.instanceAgentIds.last, modelsPageDevice.id);
  });

  testWidgets('an older Agent that cannot choose the transcription source shows no Add provider button', (
    tester,
  ) async {
    final setup = FakeProviderSetup(
      instances: instanceJsons(),
      templates: [_abilityTemplate(name: 'groq', ability: 'transcription')],
    );
    getIt.registerLazySingleton<ProviderSetupClient>(() => setup);
    addTearDown(() => getIt.unregister<ProviderSetupClient>());
    final cubit = _RecordingCubit(sourceSelectionSupported: (_) => false);
    addTearDown(cubit.close);

    await _openPicker(tester, cubit: cubit);
    cubit.show(
      const DictationModelStatus(
        source: DictationTranscriptionSource(
          source: 'internal',
          providerName: 'Sanad',
          place: 'inside_sanad',
        ),
      ),
    );
    await tester.pump();

    expect(find.byKey(ModelsChangeKeys.transcriptionAddProvider), findsNothing);
  });

  testWidgets('no Add provider button when the app has no ProviderSetupClient', (
    tester,
  ) async {
    final dictation = modelsDictation();
    await _openPicker(tester, cubit: dictation.cubit);
    dictation.transport.controller.add(
      _status(
        selected: 'whisper-ar',
        source: _internalSource,
        models: [_model(id: 'whisper-ar', name: 'Whisper Arabic')],
      ),
    );
    await tester.pump();
    await tester.pump();

    final l10n = AppLocalizations.of(tester.element(find.byKey(ModelsChangeKeys.transcriptionSheet)))!;
    expect(find.byKey(ModelsChangeKeys.transcriptionAddProvider), findsNothing);
    expect(find.text(l10n.modelsChangeWithYourKey), findsNothing);
    expect(find.text(l10n.modelsChangeTranscriptionCloudNote), findsNothing);
  });
}
