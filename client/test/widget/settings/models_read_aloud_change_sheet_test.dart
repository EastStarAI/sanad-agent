import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
// ignore: depend_on_referenced_packages
import 'package:markdown/markdown.dart' as md;
import 'package:sanad_client/features/devices/data/device_command_client.dart';
import 'package:sanad_client/features/devices/data/device_connection_coordinator.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/read_aloud/data/read_aloud_client.dart';
import 'package:sanad_client/features/read_aloud/data/read_aloud_player.dart';
import 'package:sanad_client/features/read_aloud/presentation/read_aloud_cubit.dart';
import 'package:sanad_client/features/settings/data/provider_page_client.dart';
import 'package:sanad_client/features/settings/presentation/widgets/settings_pages/models_change_shell.dart';
import 'package:sanad_client/features/settings/presentation/widgets/settings_pages/models_page_widgets.dart';
import 'package:sanad_client/features/settings/presentation/widgets/settings_pages/providers_page.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

import '../../helpers/pump_app.dart';
import '../../mocks/mock_socket_service.dart';
import 'support/models_page_fixtures.dart';

/// The Agent side of the voice commands: programmable answers over the
/// real client and socket plumbing, so the sheet, the cubit and the
/// player all run for real.
class _FakeReadAloudClient extends ReadAloudClient {
  _FakeReadAloudClient(this.socket)
    : super(
        DeviceConnectionCoordinator(
          cloudSocketService: socket,
          localSocketService: socket,
          currentDeviceId: 'client',
        ),
      );

  final FakeSanadSocketService socket;
  bool live = true;
  int optionsCalls = 0;
  Object? optionsError;
  Map<String, dynamic> optionsPayload = _optionsPayload(installed: true);
  final Map<String, List<Map<String, dynamic>>> voicesByModel = {
    'gemini-1|flash-lite': [
      {'id': 'Kore', 'name': 'Kore'},
      {'id': 'Puck', 'name': 'Puck', 'gender': 'male'},
    ],
    'gemini-1|flash': [
      {'id': 'Zephyr', 'name': 'Zephyr', 'gender': 'female'},
    ],
    'local|eghelper': [
      {'id': 'male', 'name': 'Egyptian Male', 'gender': 'male'},
      {'id': 'female', 'name': 'Egyptian Female', 'gender': 'female'},
    ],
  };
  Object? voicesError;
  final List<String> voicesCalls = [];
  final List<Map<String, dynamic>> selects = [];
  Completer<Map<String, dynamic>>? selectGate;
  Object? selectError;

  @override
  bool isLive(DeviceConfig device) => live && device.isOnline;

  @override
  Future<Map<String, dynamic>> options(DeviceConfig device) async {
    optionsCalls++;
    if (optionsError != null) throw optionsError!;
    return Map<String, dynamic>.from(optionsPayload);
  }

  @override
  Future<Map<String, dynamic>> voices(
    DeviceConfig device,
    String providerId,
    String model,
  ) async {
    voicesCalls.add('$providerId|$model');
    if (voicesError != null) throw voicesError!;
    return {
      'voices': voicesByModel['$providerId|$model'] ?? const [],
    };
  }

  @override
  Future<Map<String, dynamic>> select(
    DeviceConfig device, {
    required String providerId,
    required String model,
    required String voice,
  }) async {
    selects.add({'provider_id': providerId, 'model': model, 'voice': voice});
    if (selectGate != null) return selectGate!.future;
    if (selectError != null) throw selectError!;
    return {
      'provider_id': providerId,
      'model': model,
      'voice': voice,
      'ready': true,
    };
  }
}

Map<String, dynamic> _optionsPayload({required bool installed}) => {
  'local_models': [
    {
      'id': 'eghelper',
      'name': 'Egyptian Arabic',
      'installed': installed,
      'download_bytes': 97 * 1024 * 1024,
      'voices': [
        {'id': 'male', 'name': 'Egyptian Male', 'gender': 'male'},
        {'id': 'female', 'name': 'Egyptian Female', 'gender': 'female'},
      ],
    },
  ],
  'providers': [
    {
      'provider_id': 'gemini-1',
      'name': 'Gemini',
      'default_model': 'flash',
      'default_voice': 'Zephyr',
      'models': [
        {'id': 'flash-lite', 'name': 'Flash-Lite'},
        {'id': 'flash', 'name': 'Flash'},
      ],
      'voice_count': 30,
    },
    {
      'provider_id': 'eleven-1',
      'name': 'ElevenLabs',
      'models': [
        {'id': 'eleven_v4', 'name': 'Eleven v4'},
      ],
      'voice_count': null,
    },
  ],
};

class _FakePlayer implements ReadAloudPlayer {
  final List<int> pushedBytes = [];
  bool silent = true;

  @override
  Future<bool> push(Uint8List pcm, int sampleRate) async {
    pushedBytes.add(pcm.length);
    silent = false;
    return true;
  }

  @override
  void stop() => silent = true;
}

Map<String, dynamic> _pageWithReadAloud(Map<String, dynamic> task) {
  final page = pageJson();
  final tasks = [
    for (final t in page['tasks'] as List) Map<String, dynamic>.from(t as Map),
  ];
  final at = tasks.indexWhere((t) => t['ability'] == 'read_aloud');
  tasks[at] = task;
  return {...page, 'tasks': tasks};
}

const _cloudTask = {
  'ability': 'read_aloud',
  'state': 'chosen',
  'executable': true,
  'provider_instance_id': 'gemini-1',
  'provider_name': 'Gemini',
  'model': 'flash-lite',
  'model_name': 'Flash-Lite',
  'voice': 'Kore',
  'voice_name': 'Kore',
  'ready': true,
};

Future<void> _frames(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
  await tester.pump();
}

Future<void> _openReadAloud(WidgetTester tester) async {
  final action = find.byKey(ModelsPageKeys.taskAction('read_aloud'));
  await tester.ensureVisible(action);
  await tester.pump();
  await tester.tap(action);
  await _frames(tester);
}

class _Harness {
  _Harness(this.client, this.cubit, this.player);
  final _FakeReadAloudClient client;
  final ReadAloudCubit cubit;
  final _FakePlayer player;
}

Future<_Harness> _pumpPage(
  WidgetTester tester, {
  Map<String, dynamic> task = _cloudTask,
  Locale locale = const Locale('en'),
  Size size = const Size(402, 900),
  _FakeReadAloudClient? client,
  DeviceConfig? device,
  bool Function()? microphoneBusy,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  final socket = client?.socket ?? (FakeSanadSocketService(hardwareId: 'client')..setConnected(true));
  final fakeClient = client ?? _FakeReadAloudClient(socket);
  final player = _FakePlayer();
  final cubit = ReadAloudCubit(
    client: fakeClient,
    player: player,
    now: () => tester.binding.clock.now(),
    microphoneBusy: microphoneBusy,
  );
  addTearDown(cubit.close);
  await pumpTestApp(
    tester,
    locale: locale,
    child: ProvidersPage(
      device: device ?? modelsPageDevice,
      pageClient: ProviderPageClient(
        FakeModelsCommands(
          response: modelsPayload(page: _pageWithReadAloud(task)),
        ),
      ),
      settingsClient: FakeModelsSettings(),
      providerSetupClient: FakeProviderSetup(
        instances: instanceJsons(),
        templates: providerTemplates(),
      ),
      readAloudClient: fakeClient,
      readAloudCubit: cubit,
    ),
  );
  await _frames(tester);
  return _Harness(fakeClient, cubit, player);
}

AppLocalizations _l10n(WidgetTester tester) => AppLocalizations.of(tester.element(find.byType(ProvidersPage)))!;

Map<String, dynamic> _lastSample(_FakeReadAloudClient client) =>
    client.socket.capturedCommands.lastWhere(
          (c) => c['command'] == 'read_aloud.sample',
        )['payload']
        as Map<String, dynamic>;

void _sampleAudio(_FakeReadAloudClient client, {int milliseconds = 100}) {
  final id = _lastSample(client)['request_id'];
  client.socket.debugEmitEvent({
    'event': 'read_aloud.audio',
    'device_id': modelsPageDevice.id,
    'payload': {
      'request_id': id,
      'seq': 0,
      'sample_rate': 24000,
      'pcm': base64Encode(Uint8List(milliseconds * 48)),
    },
  });
}

void _sampleDone(_FakeReadAloudClient client, {String? code}) {
  final id = _lastSample(client)['request_id'];
  client.socket.debugEmitEvent({
    'event': code == null ? 'read_aloud.done' : 'read_aloud.error',
    'device_id': modelsPageDevice.id,
    'payload': code == null ? {'request_id': id, 'cancelled': false} : {'request_id': id, 'code': code},
  });
}

Future<void> _openGemini(WidgetTester tester) async {
  await tester.tap(find.byKey(ModelsChangeKeys.readAloudProvider('gemini-1')));
  await _frames(tester);
}

void main() {
  group('read-aloud row', () {
    testWidgets('shows voice, model and provider with a Change action', (
      tester,
    ) async {
      await _pumpPage(tester);
      final row = find.byKey(ModelsPageKeys.taskRow('read_aloud'));
      expect(
        find.descendant(of: row, matching: find.text('Kore · Flash-Lite from Gemini')),
        findsOneWidget,
      );
      expect(find.byKey(ModelsPageKeys.taskAction('read_aloud')), findsOneWidget);
    });

    testWidgets('an older Agent keeps the row as today', (tester) async {
      await _pumpPage(
        tester,
        task: const {
          'ability': 'read_aloud',
          'state': 'not_ready',
          'executable': false,
        },
      );
      expect(
        find.descendant(
          of: find.byKey(ModelsPageKeys.taskRow('read_aloud')),
          matching: find.text(_l10n(tester).modelsComingSoon),
        ),
        findsOneWidget,
      );
      expect(find.byKey(ModelsPageKeys.taskAction('read_aloud')), findsNothing);
    });
  });

  group('first sheet', () {
    testWidgets('phone Arabic: sections, counts, add provider, note', (
      tester,
    ) async {
      final h = await _pumpPage(tester, locale: const Locale('ar'));
      await _openReadAloud(tester);
      final l10n = _l10n(tester);
      expect(find.byKey(ModelsChangeKeys.sheet('read_aloud')), findsOneWidget);
      expect(find.text(l10n.modelsReadAloudOnDevice), findsOneWidget);
      expect(find.text(l10n.modelsReadAloudEgyptianVoice), findsOneWidget);
      expect(
        find.textContaining(l10n.modelsReadAloudManAndWoman),
        findsOneWidget,
      );
      expect(find.text(l10n.modelsReadAloudConnectedProviders), findsOneWidget);
      expect(
        find.text(l10n.modelsReadAloudCounts(2, 30)),
        findsOneWidget,
      );
      expect(
        find.text(l10n.modelsReadAloudAccountVoices),
        findsOneWidget,
      );
      expect(find.byKey(ModelsChangeKeys.readAloudAddProvider), findsOneWidget);
      expect(find.text(l10n.modelsReadAloudCloudNote), findsOneWidget);
      expect(h.client.optionsCalls, 1);
    });

    testWidgets('not installed local voice shows only the coming-soon state', (
      tester,
    ) async {
      final client = _FakeReadAloudClient(
        FakeSanadSocketService(hardwareId: 'client')..setConnected(true),
      )..optionsPayload = _optionsPayload(installed: false);
      await _pumpPage(tester, client: client);
      await _openReadAloud(tester);
      expect(
        find.descendant(
          of: find.byKey(ModelsChangeKeys.readAloudLocalRow),
          matching: find.text(_l10n(tester).modelsComingSoon),
        ),
        findsOneWidget,
      );
      await tester.tap(find.byKey(ModelsChangeKeys.readAloudLocalRow));
      await _frames(tester);
      expect(client.voicesCalls, isEmpty);
      expect(find.byKey(ModelsChangeKeys.sheet('read_aloud_voices')), findsNothing);
    });

    testWidgets('failed list shows a localized retry and recovers', (
      tester,
    ) async {
      final client =
          _FakeReadAloudClient(
              FakeSanadSocketService(hardwareId: 'client')..setConnected(true),
            )
            ..optionsError = DeviceCommandException(
              'timed out',
              code: 'timeout',
            );
      await _pumpPage(tester, client: client);
      await _openReadAloud(tester);
      expect(find.byKey(ModelsChangeKeys.retry), findsOneWidget);
      expect(find.text('Could not load voices.'), findsOneWidget);
      expect(find.textContaining('timed out'), findsNothing);
      client.optionsError = null;
      await tester.tap(find.byKey(ModelsChangeKeys.retry));
      await _frames(tester);
      expect(client.optionsCalls, 2);
      expect(find.byKey(ModelsChangeKeys.readAloudProvider('gemini-1')), findsOneWidget);
    });

    testWidgets('offline Agent asks for a retry without asking options', (
      tester,
    ) async {
      final client = _FakeReadAloudClient(
        FakeSanadSocketService(hardwareId: 'client')..setConnected(true),
      )..live = false;
      await _pumpPage(tester, client: client);
      await _openReadAloud(tester);
      expect(find.text(_l10n(tester).modelsReadAloudOffline), findsOneWidget);
      expect(client.optionsCalls, 0);
      client.live = true;
      await tester.tap(find.byKey(ModelsChangeKeys.retry));
      await _frames(tester);
      expect(client.optionsCalls, 1);
    });
  });

  group('second sheet', () {
    testWidgets('preselects the Agent default for another provider', (tester) async {
      final h = await _pumpPage(
        tester,
        task: {
          ..._cloudTask,
          'provider_instance_id': 'different-provider',
        },
      );
      await _openReadAloud(tester);
      await _openGemini(tester);
      expect(h.client.voicesCalls, ['gemini-1|flash']);
      expect(
        find.descendant(
          of: find.byKey(ModelsChangeKeys.readAloudVoice('Zephyr')),
          matching: find.byType(ModelsChangeCheckMark),
        ),
        findsOneWidget,
      );
    });
    testWidgets('wide layout preselects stored model and voice, stated genders only', (
      tester,
    ) async {
      final h = await _pumpPage(tester, size: const Size(1400, 2200));
      await _openReadAloud(tester);
      await _openGemini(tester);
      final l10n = _l10n(tester);
      expect(find.byKey(ModelsChangeKeys.sheet('read_aloud_voices')), findsOneWidget);
      expect(h.client.voicesCalls, ['gemini-1|flash-lite']);
      // Stored voice is marked; a voice with no stated gender shows none.
      final kore = find.byKey(ModelsChangeKeys.readAloudVoice('Kore'));
      expect(
        find.descendant(of: kore, matching: find.byType(ModelsChangeCheckMark)),
        findsOneWidget,
      );
      expect(find.text(l10n.modelsReadAloudMan), findsOneWidget);
      expect(find.text(l10n.modelsReadAloudSampleCost), findsOneWidget);
      // The stored model button is the emphasized one.
      expect(find.byKey(ModelsChangeKeys.readAloudModel('flash-lite')), findsOneWidget);
    });

    testWidgets('changing the model loads that model\'s voices', (tester) async {
      final h = await _pumpPage(tester);
      await _openReadAloud(tester);
      await _openGemini(tester);
      await tester.tap(find.byKey(ModelsChangeKeys.readAloudModel('flash')));
      await _frames(tester);
      expect(h.client.voicesCalls, ['gemini-1|flash-lite', 'gemini-1|flash']);
      expect(find.byKey(ModelsChangeKeys.readAloudVoice('Zephyr')), findsOneWidget);
      expect(find.byKey(ModelsChangeKeys.readAloudVoice('Kore')), findsNothing);
    });

    testWidgets('long model names wrap to two lines or take a full row, never cut', (
      tester,
    ) async {
      final client = _FakeReadAloudClient(
        FakeSanadSocketService(hardwareId: 'client')..setConnected(true),
      );
      final payload = _optionsPayload(installed: true);
      final gemini = Map<String, dynamic>.from(
        (payload['providers'] as List).first as Map,
      );
      gemini['models'] = [
        {'id': 'alpha', 'name': 'Alpha'},
        {'id': 'mai', 'name': 'Microsoft Voice'},
        {
          'id': 'mai-long',
          'name': 'Microsoft AI: MAI-Voice-2.1 - Extremely Long Edition',
        },
        {'id': 'beta', 'name': 'Beta'},
      ];
      gemini['default_model'] = 'alpha';
      payload['providers'] = [gemini];
      client.optionsPayload = payload;
      await _pumpPage(tester, client: client);
      await _openReadAloud(tester);
      await _openGemini(tester);

      final key = ModelsChangeKeys.readAloudModel;
      final alpha = find.byKey(key('alpha'));
      final mai = find.byKey(key('mai'));
      final long = find.byKey(key('mai-long'));
      final beta = find.byKey(key('beta'));
      // Short names keep the half-width pair on one row.
      expect(tester.getSize(alpha).width, tester.getSize(mai).width);
      expect(tester.getTopLeft(mai).dy, tester.getTopLeft(alpha).dy);
      // A name too long for two half-width lines takes its own full row.
      expect(tester.getSize(long).width, greaterThan(tester.getSize(alpha).width * 1.8));
      expect(tester.getTopLeft(long).dy, greaterThan(tester.getTopLeft(mai).dy));
      expect(tester.getTopLeft(beta).dy, greaterThan(tester.getTopLeft(long).dy));
      // Nothing is ellipsized; both long names render on two lines.
      for (final name in const [
        'Microsoft Voice',
        'Microsoft AI: MAI-Voice-2.1 - Extremely Long Edition',
      ]) {
        final text = tester.widget<Text>(find.text(name));
        expect(text.overflow, isNot(TextOverflow.ellipsis), reason: name);
        expect(text.maxLines, isNot(1), reason: name);
        expect(tester.getSize(find.text(name)).height, greaterThan(30), reason: name);
      }
      expect(tester.takeException(), isNull);
    });

    testWidgets('a voice tap stores only after the Agent confirms', (
      tester,
    ) async {
      final h = await _pumpPage(tester);
      h.client.selectGate = Completer();
      await _openReadAloud(tester);
      await _openGemini(tester);
      await tester.tap(find.byKey(ModelsChangeKeys.readAloudVoice('Puck')));
      await _frames(tester);
      expect(h.client.selects, [
        {'provider_id': 'gemini-1', 'model': 'flash-lite', 'voice': 'Puck'},
      ]);
      // Still open, and Puck is not marked while the write is pending.
      expect(find.byKey(ModelsChangeKeys.sheet('read_aloud_voices')), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(ModelsChangeKeys.readAloudVoice('Puck')),
          matching: find.byType(ModelsChangeCheckMark),
        ),
        findsNothing,
      );
      h.client.selectGate!.complete(
        const {'provider_id': 'gemini-1', 'model': 'flash-lite', 'voice': 'Puck'},
      );
      await _frames(tester);
      expect(find.byKey(ModelsChangeKeys.sheet('read_aloud')), findsNothing);
      expect(find.byKey(ModelsChangeKeys.sheet('read_aloud_voices')), findsNothing);
    });

    testWidgets('a confirmation for another model does not close the sheet', (tester) async {
      final h = await _pumpPage(tester);
      h.client.selectGate = Completer();
      await _openReadAloud(tester);
      await _openGemini(tester);
      await tester.tap(find.byKey(ModelsChangeKeys.readAloudVoice('Puck')));
      h.client.selectGate!.complete({'provider_id': 'gemini-1', 'model': 'flash', 'voice': 'Puck'});
      await _frames(tester);
      expect(find.byKey(ModelsChangeKeys.sheet('read_aloud_voices')), findsOneWidget);
      expect(find.text(_l10n(tester).modelsReadAloudErrorProviderChanged), findsOneWidget);
    });

    testWidgets('a select refusal shows localized text and keeps the mark', (
      tester,
    ) async {
      final h = await _pumpPage(tester);
      h.client.selectError = DeviceCommandException(
        'the provider has no key.',
        code: 'missing_key',
      );
      await _openReadAloud(tester);
      await _openGemini(tester);
      await tester.tap(find.byKey(ModelsChangeKeys.readAloudVoice('Puck')));
      await _frames(tester);
      expect(
        find.text(_l10n(tester).modelsReadAloudErrorMissingKey),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(ModelsChangeKeys.readAloudVoice('Kore')),
          matching: find.byType(ModelsChangeCheckMark),
        ),
        findsOneWidget,
      );
    });

    testWidgets('local voice: one model, two voices, no cost sentence', (
      tester,
    ) async {
      final h = await _pumpPage(tester, locale: const Locale('ar'));
      await _openReadAloud(tester);
      await tester.tap(find.byKey(ModelsChangeKeys.readAloudLocalRow));
      await _frames(tester);
      expect(h.client.voicesCalls, ['local|eghelper']);
      expect(find.byKey(ModelsChangeKeys.readAloudModel('eghelper')), findsNothing);
      expect(find.byKey(ModelsChangeKeys.readAloudVoice('male')), findsOneWidget);
      expect(find.byKey(ModelsChangeKeys.readAloudVoice('female')), findsOneWidget);
      expect(find.text(_l10n(tester).modelsReadAloudSampleCost), findsNothing);
    });
  });

  group('sample', () {
    testWidgets('a busy microphone cannot start a paid sample', (tester) async {
      final h = await _pumpPage(tester, microphoneBusy: () => true);
      await _openReadAloud(tester);
      await _openGemini(tester);
      await tester.tap(find.byKey(ModelsChangeKeys.readAloudSample('Kore')));
      await _frames(tester);
      expect(h.client.socket.capturedCommands.where((c) => c['command'] == 'read_aloud.sample'), isEmpty);
      expect(find.text(_l10n(tester).modelsReadAloudMicrophoneBusy), findsOneWidget);
    });
    testWidgets('double tap before rebuilding sends only one sample', (tester) async {
      final h = await _pumpPage(tester);
      await _openReadAloud(tester);
      await _openGemini(tester);
      final play = find.byKey(ModelsChangeKeys.readAloudSample('Kore'));
      await tester.tap(play);
      await tester.tap(play);
      await _frames(tester);
      expect(h.client.socket.capturedCommands.where((c) => c['command'] == 'read_aloud.sample'), hasLength(1));
      expect(h.cubit.state.sampleVoice, isNull);
    });
    testWidgets('one press plays one sample in the interface language, tap stops', (
      tester,
    ) async {
      final h = await _pumpPage(tester, locale: const Locale('ar'));
      await _openReadAloud(tester);
      await _openGemini(tester);
      await tester.tap(find.byKey(ModelsChangeKeys.readAloudSample('Kore')));
      await _frames(tester);
      final sample = _lastSample(h.client);
      expect(sample['provider_id'], 'gemini-1');
      expect(sample['model'], 'flash-lite');
      expect(sample['voice'], 'Kore');
      expect(sample['language'], 'ar');
      _sampleAudio(h.client);
      await tester.pump();
      expect(h.player.pushedBytes, isNotEmpty);
      expect(h.player.silent, isFalse);
      // The same button is now the stop.
      await tester.tap(find.byKey(ModelsChangeKeys.readAloudSample('Kore')));
      await _frames(tester);
      expect(h.player.silent, isTrue);
      expect(
        h.client.socket.capturedCommands.where(
          (c) => c['command'] == 'read_aloud.cancel',
        ),
        isNotEmpty,
      );
    });

    testWidgets('another sample stops the first; leaving stops it too', (
      tester,
    ) async {
      final h = await _pumpPage(tester);
      await _openReadAloud(tester);
      await _openGemini(tester);
      await tester.tap(find.byKey(ModelsChangeKeys.readAloudSample('Kore')));
      await _frames(tester);
      _sampleAudio(h.client);
      await tester.pump();
      await tester.tap(find.byKey(ModelsChangeKeys.readAloudSample('Puck')));
      await _frames(tester);
      expect(_lastSample(h.client)['voice'], 'Puck');
      _sampleAudio(h.client);
      await tester.pump();
      expect(h.player.silent, isFalse);
      // Back leaves the sheet: the sample stops.
      await tester.tap(find.byTooltip(_l10n(tester).back));
      await _frames(tester);
      expect(h.player.silent, isTrue);
    });

    testWidgets('sample_not_cached shows localized text, never the raw code', (
      tester,
    ) async {
      final h = await _pumpPage(tester);
      await _openReadAloud(tester);
      await _openGemini(tester);
      await tester.tap(find.byKey(ModelsChangeKeys.readAloudSample('Kore')));
      await _frames(tester);
      _sampleDone(h.client, code: 'sample_not_cached');
      await _frames(tester);
      expect(
        find.text(_l10n(tester).modelsReadAloudErrorSampleNotCached),
        findsOneWidget,
      );
      expect(find.textContaining('sample_not_cached'), findsNothing);
    });

    testWidgets('a long list shows sample cost and the blocked reason without scrolling', (
      tester,
    ) async {
      final h = await _pumpPage(tester);
      h.client.voicesByModel['gemini-1|flash-lite']!.addAll([
        for (var i = 0; i < 28; i++) {'id': 'voice-$i', 'name': 'Voice $i'},
      ]);
      // A reply is being read on the one cubit that owns the one player.
      h.cubit.setDevice(modelsPageDevice, capable: true);
      h.cubit.start('a1', [
        md.Document().parseLines(['Hello world.']),
      ]);
      await _frames(tester);
      expect(h.cubit.state.status, ReadAloudStatus.loading);
      expect(
        h.cubit.startSample(
          device: modelsPageDevice,
          providerId: 'gemini-1',
          model: 'flash-lite',
          voice: 'Kore',
          language: 'en',
        ),
        'reading_active',
      );
      await _openReadAloud(tester);
      await _openGemini(tester);
      final l10n = _l10n(tester);
      expect(find.text(l10n.modelsReadAloudReadingActive).hitTestable(), findsOneWidget);
      expect(find.text(l10n.modelsReadAloudSampleCost).hitTestable(), findsOneWidget);
      final button = tester.widget<IconButton>(
        find.byKey(ModelsChangeKeys.readAloudSample('Kore')),
      );
      expect(button.onPressed, isNull);
      h.cubit.stop();
    });
  });
}
