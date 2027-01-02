import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:sanad_client/core/navigation/app_routes.dart';
import 'package:sanad_client/features/settings/presentation/widgets/settings_pages/models_read_aloud_change_sheet.dart';
// ignore: depend_on_referenced_packages
import 'package:markdown/markdown.dart' as md;
import 'package:sanad_client/core/presentation/widgets/app_progress_indicator.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/conversation_input/model_brand_icon.dart';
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
import 'package:sanad_client/shared/widgets/picker/picker.dart';

import '../../helpers/pump_app.dart';
import '../../mocks/mock_socket_service.dart';
import 'support/models_page_fixtures.dart';

/// The Agent side of the voice commands: programmable answers over the
/// real client and socket plumbing, so the window, the cubit and the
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
  Completer<void>? optionsGate;
  Map<String, dynamic> optionsPayload = _optionsPayload(installed: true);
  final Map<String, List<Map<String, dynamic>>> voicesByModel = {
    'gemini-1|flash-lite': [
      {'id': 'Kore', 'name': 'Kore', 'gender': 'female'},
      {'id': 'Puck', 'name': 'Puck', 'gender': 'male'},
    ],
    'gemini-1|flash': [
      {'id': 'Zephyr', 'name': 'Zephyr', 'gender': 'female'},
    ],
    'eleven-1|eleven_v4': [
      {'id': 'A', 'name': 'Account voice A'},
      {'id': 'B', 'name': 'Account voice B'},
    ],
    'local|eghelper': [
      {'id': 'male', 'name': 'Egyptian Male', 'gender': 'male'},
      {'id': 'female', 'name': 'Egyptian Female', 'gender': 'female'},
    ],
  };
  StoredReadAloudChoice? choice;

  @override
  Future<StoredReadAloudChoice?> storedChoice(DeviceConfig device) async => choice;

  Object? voicesError;
  Completer<void>? voicesGate;
  final List<String> voicesCalls = [];
  final List<Map<String, dynamic>> selects = [];
  Completer<Map<String, dynamic>>? selectGate;
  Object? selectError;

  @override
  bool isLive(DeviceConfig device) => live && device.isOnline;

  @override
  Future<Map<String, dynamic>> options(DeviceConfig device) async {
    optionsCalls++;
    final gate = optionsGate;
    optionsGate = null;
    if (gate != null) await gate.future;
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
    final gate = voicesGate;
    voicesGate = null;
    if (gate != null) await gate.future;
    if (voicesError != null) throw voicesError!;
    return {
      'voices': voicesByModel['$providerId|$model'] ?? const [],
    };
  }

  final List<String> packageActions = [];
  Object? packageError;
  Completer<Map<String, dynamic>>? installGate;
  Map<String, dynamic> cancelStatus = {'installing': true, 'installed': false};
  Map<String, dynamic> deleteStatus = {'installing': false, 'installed': false};
  VoidCallback? onPackageAction;

  @override
  Future<Map<String, dynamic>> packageAction(DeviceConfig device, String action) async {
    packageActions.add(action);
    onPackageAction?.call();
    if (packageError != null) throw packageError!;
    if (action == 'install' && installGate != null) return installGate!.future;
    return switch (action) {
      'cancel' => cancelStatus,
      'delete' => deleteStatus,
      _ => {'installing': false, 'installed': true},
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

Map<String, dynamic> _optionsPayload({
  required bool installed,
  List<Map<String, dynamic>>? providers,
}) => {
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
  'providers':
      providers ??
      [
        {
          'provider_id': 'gemini-1',
          'name': 'Gemini',
          'default_model': 'flash-lite',
          'default_voice': 'Kore',
          'models': [
            {'id': 'flash-lite', 'name': 'Flash-Lite', 'voice_count': 30},
            {'id': 'flash', 'name': 'Flash', 'voice_count': 1},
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

const _localTask = {
  'ability': 'read_aloud',
  'state': 'chosen',
  'executable': true,
  'model': 'eghelper',
  'voice': 'male',
  'ready': true,
};

Future<void> _frames(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
  await tester.pump(const Duration(milliseconds: 300));
  await tester.pump();
  await tester.pump();
  await tester.pump();
  await tester.pump();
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
  if (task['state'] == 'chosen') {
    fakeClient.choice = (
      providerId: (task['provider_instance_id'] as String?) ?? 'local',
      model: task['model'] as String?,
      voice: task['voice'] as String?,
    );
  }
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

final _window = find.byKey(const Key('models_change_sheet_read_aloud'));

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

Future<void> _openReadAloud(WidgetTester tester) async {
  final action = find.byKey(ModelsPageKeys.taskAction('read_aloud'));
  await tester.ensureVisible(action);
  await tester.pump();
  await tester.tap(action);
  await _frames(tester);
  await tester.pump();
}

PickerRow _row(WidgetTester tester, Key key) => tester.widget<PickerRow>(find.byKey(key));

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

    testWidgets('marks follow a choice changed elsewhere, and disappear on no answer', (tester) async {
      final harness = await _pumpPage(tester);
      await _openReadAloud(tester);
      expect(_row(tester, ModelsChangeKeys.readAloudVoice('Kore')).selected, isTrue);
      await tester.tap(find.byTooltip(_l10n(tester).close));
      await _frames(tester);
      harness.client.choice = (providerId: 'gemini-1', model: 'flash-lite', voice: 'Puck');
      await _openReadAloud(tester);
      expect(_row(tester, ModelsChangeKeys.readAloudVoice('Kore')).selected, isFalse);
      expect(_row(tester, ModelsChangeKeys.readAloudVoice('Puck')).selected, isTrue);
      await tester.tap(find.byTooltip(_l10n(tester).close));
      await _frames(tester);
      harness.client.choice = null;
      await _openReadAloud(tester);
      expect(tester.widgetList<PickerRow>(find.byType(PickerRow)).any((row) => row.selected), isFalse);
      expect(
        tester.widgetList<SliverPickerGroup>(find.byType(SliverPickerGroup)).any((group) => group.headerSelected),
        isFalse,
      );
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

  group('voice window', () {
    testWidgets('phone Arabic: provider groups, model rows, add provider, note, no cloud chip', (
      tester,
    ) async {
      final h = await _pumpPage(tester, locale: const Locale('ar'));
      await _openReadAloud(tester);
      final l10n = _l10n(tester);
      expect(_window, findsOneWidget);
      expect(find.byKey(ModelsChangeKeys.readAloudProvider('local')), findsOneWidget);
      expect(find.byKey(ModelsChangeKeys.readAloudProvider('gemini-1')), findsOneWidget);
      expect(find.byKey(ModelsChangeKeys.readAloudProvider('eleven-1')), findsOneWidget);
      Finder inWindow(Finder finder) => find.descendant(of: _window, matching: finder);
      expect(inWindow(find.text(l10n.modelsProviderSanad)), findsOneWidget);
      expect(inWindow(find.text('Gemini')), findsOneWidget);
      // Local model row; chosen Gemini model carries the voice line; other
      // models show their count; account voices keep their line.
      expect(find.byKey(ModelsChangeKeys.readAloudModel('eghelper')), findsOneWidget);
      expect(
        inWindow(find.text(l10n.modelsReadAloudEgyptianVoice)),
        findsOneWidget,
      );
      expect(find.byKey(ModelsChangeKeys.readAloudModel('flash-lite')), findsOneWidget);
      expect(
        find.text(
          '${l10n.modelsReadAloudVoiceOf('\u2068Kore\u2069')} · ${l10n.modelsReadAloudVoiceCount(30)}',
        ),
        findsOneWidget,
      );
      // The single-voice Flash row carries its voice's line; the account
      // voices row keeps its account label.
      expect(_row(tester, ModelsChangeKeys.readAloudModel('flash')).subtitle, l10n.modelsReadAloudWoman);
      expect(find.text(l10n.modelsReadAloudAccountVoices), findsOneWidget);
      expect(find.byKey(ModelsChangeKeys.readAloudAddProvider), findsOneWidget);
      expect(find.text(l10n.modelsReadAloudCloudNote), findsOneWidget);
      // No cloud chip and no old section headings remain.
      expect(inWindow(find.text(l10n.deviceRouteCloud)), findsNothing);
      expect(inWindow(find.text('On this device')), findsNothing);
      expect(inWindow(find.text('Connected providers')), findsNothing);
      expect(h.client.optionsCalls, 1);
    });

    testWidgets('gear routes to device settings from chat, and only closes from settings', (tester) async {
      final client = _FakeReadAloudClient(FakeSanadSocketService(hardwareId: 'client')..setConnected(true));
      final device = DeviceConfig(id: 'device & id', name: 'Fixture', isOnline: true);
      const open = Key('open_voice_window');
      const gear = Key('picker_window_settings_btn');
      final visited = <Uri>[];
      Widget page(BuildContext context, {required bool fromSettings}) => Scaffold(
        body: Center(
          child: TextButton(
            key: open,
            child: const Text('Open'),
            onPressed: () async {
              await showReadAloudChangeSheet(
                context,
                device: device,
                client: client,
                isCurrent: () => true,
                fromSettings: fromSettings,
              );
            },
          ),
        ),
      );
      final router = GoRouter(
        routes: [
          GoRoute(path: '/', builder: (context, state) => page(context, fromSettings: false)),
          GoRoute(
            path: AppRoutes.settings,
            builder: (context, state) {
              visited.add(state.uri);
              return page(context, fromSettings: true);
            },
          ),
        ],
      );
      addTearDown(router.dispose);
      await pumpTestApp(tester, child: const SizedBox(), router: router);
      await tester.tap(find.byKey(open));
      await _frames(tester);
      await tester.tap(find.byKey(gear));
      await _frames(tester);
      expect(_window, findsNothing);
      expect(visited.last.queryParameters, {'section': 'providers', 'device_id': device.id});
      final visits = visited.length;
      await tester.tap(find.byKey(open));
      await _frames(tester);
      await tester.tap(find.byKey(gear));
      await _frames(tester);
      expect(_window, findsNothing);
      expect(visited, hasLength(visits));
      router.pop();
      await _frames(tester);
      expect(router.canPop(), isFalse);
    });

    testWidgets('not installed local voice: one row with its size and a download button, no play, no voice rows', (
      tester,
    ) async {
      final client = _FakeReadAloudClient(
        FakeSanadSocketService(hardwareId: 'client')..setConnected(true),
      )..optionsPayload = _optionsPayload(installed: false);
      await _pumpPage(tester, client: client);
      await _openReadAloud(tester);
      final l10n = _l10n(tester);
      final local = find.byKey(ModelsChangeKeys.readAloudLocalRow);
      expect(local, findsOneWidget);
      expect(
        _row(tester, ModelsChangeKeys.readAloudLocalRow).subtitle,
        '${l10n.dictationModelSizeMb('97')} · ${l10n.modelsReadAloudVoiceCount(2)}',
      );
      expect(
        find.descendant(of: local, matching: find.byKey(ModelsChangeKeys.readAloudLocalDownload)),
        findsOneWidget,
      );
      expect(
        tester.widget<IconButton>(find.byKey(ModelsChangeKeys.readAloudLocalDownload)).tooltip,
        l10n.dictationDownload,
      );
      // The icon keeps at least a 44-point touch area for its screen-reader
      // name (the tap target pads the 44 box to 48).
      final downloadSize = tester.getSize(find.byKey(ModelsChangeKeys.readAloudLocalDownload));
      expect(downloadSize.width, greaterThanOrEqualTo(44));
      expect(downloadSize.height, greaterThanOrEqualTo(44));
      expect(find.descendant(of: local, matching: find.byType(ModelsChangeActionButton)), findsNothing);
      // Scroll back to the top so the pinned local header does not cover it.
      await tester.drag(find.byType(CustomScrollView), const Offset(0, 500));
      await tester.pump();
      await tester.tap(local);
      await _frames(tester);
      expect(client.voicesCalls.where((c) => c.startsWith('local|')), isEmpty);
      expect(client.selects, isEmpty);
      expect(find.byKey(ModelsChangeKeys.readAloudVoice('male')), findsNothing);
      expect(_window, findsOneWidget);
    });

    testWidgets('failed list shows a localized retry and recovers', (tester) async {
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

    testWidgets('a model voice list failure shows an inline retry and recovers', (tester) async {
      final harness = await _pumpPage(tester);
      harness.client.voicesError = DeviceCommandException('provider failed', code: 'missing_key');
      await _openReadAloud(tester);
      final retry = find.byKey(ModelsChangeKeys.readAloudVoicesRetry('flash-lite'));
      expect(retry, findsOneWidget);
      expect(find.text(_l10n(tester).modelsReadAloudErrorMissingKey), findsOneWidget);
      harness.client.voicesError = null;
      await tester.tap(retry);
      await _frames(tester);
      expect(retry, findsNothing);
      expect(find.byKey(ModelsChangeKeys.readAloudVoice('Kore')), findsOneWidget);
    });

    testWidgets('offline Agent asks for a retry without asking options', (tester) async {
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

    testWidgets('the chosen provider and voice carry the one check each; the chosen group is open at the start', (
      tester,
    ) async {
      final client = _FakeReadAloudClient(
        FakeSanadSocketService(hardwareId: 'client')..setConnected(true),
      );
      client.voicesByModel['gemini-1|flash'] = [
        {'id': 'Zephyr', 'name': 'Zephyr', 'gender': 'female'},
        {'id': 'Puck', 'name': 'Puck', 'gender': 'male'},
      ];
      final h = await _pumpPage(tester, client: client);
      await _openReadAloud(tester);
      final l10n = _l10n(tester);
      expect(find.byKey(ModelsChangeKeys.sheet('read_aloud_voices')), findsNothing);
      expect(h.client.voicesCalls.first, 'gemini-1|flash-lite');
      PickerProviderHeader header(String id) => tester.widget<PickerProviderHeader>(
        find.descendant(
          of: find.byKey(ModelsChangeKeys.readAloudProvider(id)),
          matching: find.byType(PickerProviderHeader),
        ),
      );
      expect(header('gemini-1').selected, isTrue);
      expect(header('local').selected, isFalse);
      expect(header('eleven-1').selected, isFalse);
      expect(header('gemini-1').countLabel, '2');
      expect(header('local').countLabel, '1');
      // Exactly two checks: the chosen provider and the chosen voice.
      expect(find.byIcon(Icons.check_circle), findsNWidgets(2));
      expect(_row(tester, ModelsChangeKeys.readAloudVoice('Kore')).selected, isTrue);
      expect(_row(tester, ModelsChangeKeys.readAloudVoice('Puck')).selected, isFalse);
      expect(_row(tester, ModelsChangeKeys.readAloudModel('flash-lite')).selected, isFalse);
      // The chosen voice group is open with its voices; the other model is closed.
      expect(find.byKey(ModelsChangeKeys.readAloudVoice('Puck')), findsOneWidget);
      expect(find.text(l10n.modelsReadAloudMan), findsOneWidget);
      expect(find.byKey(ModelsChangeKeys.readAloudVoice('Zephyr')), findsNothing);
      expect(find.text(l10n.modelsReadAloudSampleCost), findsOneWidget);
      // Collapsing the chosen model moves the one check onto its row.
      await tester.tap(find.byKey(ModelsChangeKeys.readAloudModel('flash-lite')));
      await _frames(tester);
      expect(find.byKey(ModelsChangeKeys.readAloudVoice('Kore')), findsNothing);
      expect(_row(tester, ModelsChangeKeys.readAloudModel('flash-lite')).selected, isTrue);
      expect(find.byIcon(Icons.check_circle), findsNWidgets(2));
      // Expanding another model shows its voices.
      await tester.tap(find.byKey(ModelsChangeKeys.readAloudModel('flash')));
      await _frames(tester);
      expect(find.byKey(ModelsChangeKeys.readAloudVoice('Zephyr')), findsOneWidget);
      expect(h.client.voicesCalls.where((c) => c == 'gemini-1|flash'), hasLength(1));
    });

    testWidgets('a model with a single voice has its play button in its row and no arrow', (
      tester,
    ) async {
      await _pumpPage(
        tester,
        task: {
          ..._cloudTask,
          'model': 'flash',
          'model_name': 'Flash',
          'voice': 'Zephyr',
          'voice_name': 'Zephyr',
        },
      );
      await _openReadAloud(tester);
      final row = find.byKey(ModelsChangeKeys.readAloudModel('flash'));
      expect(row, findsOneWidget);
      expect(
        find.descendant(of: row, matching: find.byKey(ModelsChangeKeys.readAloudSample('Zephyr'))),
        findsOneWidget,
      );
      expect(find.descendant(of: row, matching: find.byIcon(Icons.expand_more)), findsNothing);
      expect(find.descendant(of: row, matching: find.byIcon(Icons.expand_less)), findsNothing);
      expect(find.byKey(ModelsChangeKeys.readAloudVoice('Zephyr')), findsNothing);
      expect(_row(tester, ModelsChangeKeys.readAloudModel('flash')).selected, isTrue);
      expect(find.byIcon(Icons.check_circle), findsNWidgets(2));
      expect(find.byType(LinearProgressIndicator), findsNothing);
    });

    testWidgets('tapping a single-voice model row chooses that voice', (tester) async {
      final h = await _pumpPage(tester);
      await _openReadAloud(tester);
      await tester.tap(find.byKey(ModelsChangeKeys.readAloudModel('flash')));
      await _frames(tester);
      expect(h.client.selects, [
        {'provider_id': 'gemini-1', 'model': 'flash', 'voice': 'Zephyr'},
      ]);
      expect(_window, findsNothing);
    });

    testWidgets('long model names wrap instead of being cut', (tester) async {
      final client = _FakeReadAloudClient(
        FakeSanadSocketService(hardwareId: 'client')..setConnected(true),
      );
      final payload = _optionsPayload(installed: true);
      final gemini = Map<String, dynamic>.from((payload['providers'] as List).first as Map);
      gemini['models'] = [
        {'id': 'alpha', 'name': 'Alpha'},
        {'id': 'mai', 'name': 'Microsoft Voice'},
        {'id': 'mai-long', 'name': 'Microsoft AI: MAI-Voice-2.1 - Extremely Long Edition'},
        {'id': 'beta', 'name': 'Beta'},
      ];
      gemini['default_model'] = 'alpha';
      payload['providers'] = [gemini];
      client.optionsPayload = payload;
      await _pumpPage(tester, client: client, size: const Size(320, 1400));
      await _openReadAloud(tester);
      const longName = 'Microsoft AI: MAI-Voice-2.1 - Extremely Long Edition';
      for (final name in const ['Microsoft Voice', longName]) {
        final text = tester.widget<Text>(find.text(name));
        expect(text.overflow, isNot(TextOverflow.ellipsis), reason: name);
        expect(text.maxLines, isNot(1), reason: name);
      }
      expect(tester.getSize(find.text(longName)).height, greaterThan(30));
      expect(tester.takeException(), isNull);
    });

    testWidgets('no brand icon before a model or a voice; the provider header has its icon', (
      tester,
    ) async {
      await _pumpPage(tester);
      await _openReadAloud(tester);
      expect(
        find.descendant(
          of: find.byKey(ModelsChangeKeys.readAloudProvider('gemini-1')),
          matching: find.byType(ModelBrandIcon),
        ),
        findsOneWidget,
      );
      for (final key in [
        ModelsChangeKeys.readAloudModel('flash-lite'),
        ModelsChangeKeys.readAloudModel('flash'),
        ModelsChangeKeys.readAloudVoice('Kore'),
        ModelsChangeKeys.readAloudModel('eghelper'),
      ]) {
        expect(
          find.descendant(of: find.byKey(key), matching: find.byType(ModelBrandIcon)),
          findsNothing,
          reason: '$key',
        );
        expect(
          find.descendant(of: find.byKey(key), matching: find.byType(Image)),
          findsNothing,
          reason: '$key',
        );
      }
    });

    testWidgets('30 voices stay searchable and Kore · 30 voices keeps its order in Arabic', (tester) async {
      final client = _FakeReadAloudClient(FakeSanadSocketService(hardwareId: 'client')..setConnected(true));
      client.voicesByModel['gemini-1|flash-lite']!.addAll([
        for (var i = 3; i <= 30; i++) {'id': 'voice-$i', 'name': 'Voice $i'},
      ]);
      await _pumpPage(tester, locale: const Locale('ar'), client: client);
      await _openReadAloud(tester);
      final l10n = _l10n(tester);
      final count = l10n.modelsReadAloudVoiceCount(30);
      final line = '${l10n.modelsReadAloudVoiceOf('\u2068Kore\u2069')} · $count';
      final text = tester.widget<Text>(find.text(line));
      expect(text.textDirection, TextDirection.rtl);
      expect(text.data!.indexOf('Kore'), lessThan(text.data!.indexOf(count)));
      await tester.enterText(find.byKey(ModelsChangeKeys.readAloudSearchField), 'Voice 30');
      await _frames(tester);
      expect(find.byKey(ModelsChangeKeys.readAloudVoice('voice-30')), findsOneWidget);
      expect(find.byKey(ModelsChangeKeys.readAloudVoice('Kore')), findsNothing);
    });

    testWidgets('each model row shows its own voice count, never the provider union', (
      tester,
    ) async {
      final client = _FakeReadAloudClient(
        FakeSanadSocketService(hardwareId: 'client')..setConnected(true),
      );
      client.voicesByModel['gemini-1|flash-lite'] = [
        {'id': 'Kore', 'name': 'Kore', 'gender': 'female'},
        {'id': 'Puck', 'name': 'Puck', 'gender': 'male'},
      ];
      client.voicesByModel['gemini-1|mai'] = [
        {'id': 'A', 'name': 'A'},
        {'id': 'B', 'name': 'B'},
      ];
      final payload = _optionsPayload(installed: true);
      final gemini = Map<String, dynamic>.from((payload['providers'] as List).first as Map);
      gemini['models'] = [
        {'id': 'flash-lite', 'name': 'Flash-Lite', 'voice_count': 30},
        {'id': 'mai', 'name': 'Microsoft Voice', 'voice_count': 97},
      ];
      gemini['voice_count'] = 224;
      payload['providers'] = [gemini];
      client.optionsPayload = payload;
      await _pumpPage(tester, client: client);
      await _openReadAloud(tester);
      final l10n = _l10n(tester);
      expect(
        _row(tester, ModelsChangeKeys.readAloudModel('mai')).subtitle,
        l10n.modelsReadAloudVoiceCount(97),
      );
      expect(find.text(l10n.modelsReadAloudVoiceCount(224)), findsNothing);
      // The window takes only the height its content needs, with the cost
      // note as the last line of the list rather than a fixed footer.
      final window = tester.widget<PickerWindow>(find.byType(PickerWindow));
      expect(window.fitContent, isTrue);
      expect(window.footer, isNull);
      final noteRect = tester.getRect(find.text(l10n.modelsReadAloudSampleCost));
      final addRect = tester.getRect(find.byKey(ModelsChangeKeys.readAloudAddProvider));
      expect(noteRect.top, greaterThanOrEqualTo(addRect.bottom));
      // Sanad's mark sits on its light tile in the provider header.
      final tile = find.descendant(
        of: find.byKey(ModelsChangeKeys.readAloudProvider('local')),
        matching: find.byType(SanadProviderIcon),
      );
      expect(tile, findsOneWidget);
      expect(
        tester.widget<Container>(find.descendant(of: tile, matching: find.byType(Container))).decoration,
        isA<BoxDecoration>(),
      );
    });

    testWidgets('an older Agent shows no number for a multi-model provider', (
      tester,
    ) async {
      final client = _FakeReadAloudClient(
        FakeSanadSocketService(hardwareId: 'client')..setConnected(true),
      );
      client.voicesByModel['gemini-1|mai'] = [
        {'id': 'A', 'name': 'A'},
        {'id': 'B', 'name': 'B'},
      ];
      final payload = _optionsPayload(installed: true);
      final gemini = Map<String, dynamic>.from((payload['providers'] as List).first as Map);
      gemini['models'] = [
        {'id': 'flash-lite', 'name': 'Flash-Lite'},
        {'id': 'mai', 'name': 'Microsoft Voice'},
      ];
      gemini['voice_count'] = 224;
      payload['providers'] = [gemini];
      client.optionsPayload = payload;
      await _pumpPage(tester, client: client);
      await _openReadAloud(tester);
      final l10n = _l10n(tester);
      expect(_row(tester, ModelsChangeKeys.readAloudModel('mai')).subtitle, isNull);
      expect(find.text(l10n.modelsReadAloudVoiceCount(224)), findsNothing);
    });

    testWidgets('add provider row opens the add-provider flow', (tester) async {
      await _pumpPage(tester);
      await _openReadAloud(tester);
      await tester.ensureVisible(find.byKey(ModelsChangeKeys.readAloudAddProvider));
      await tester.pump();
      await tester.tap(find.byKey(ModelsChangeKeys.readAloudAddProvider));
      await _frames(tester);
      expect(_window, findsNothing);
      expect(find.byKey(const Key('add_provider_sheet')), findsOneWidget);
    });

    testWidgets('the chosen group is scrolled into view', (tester) async {
      final client = _FakeReadAloudClient(
        FakeSanadSocketService(hardwareId: 'client')..setConnected(true),
      );
      final providers = [
        for (var i = 0; i < 6; i++)
          {
            'provider_id': 'other-$i',
            'name': 'Provider $i',
            'models': [
              {'id': 'm$i', 'name': 'Model $i'},
            ],
            'voice_count': 4,
          },
        {
          'provider_id': 'gemini-1',
          'name': 'Gemini',
          'default_model': 'flash-lite',
          'models': [
            {'id': 'flash-lite', 'name': 'Flash-Lite'},
          ],
          'voice_count': 30,
        },
      ];
      client.optionsPayload = _optionsPayload(installed: true, providers: providers);
      await _pumpPage(tester, client: client);
      await _openReadAloud(tester);
      for (var i = 0; i < 14; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      final voice = find.byKey(ModelsChangeKeys.readAloudVoice('Kore'));
      expect(voice, findsOneWidget);
      expect(voice.hitTestable(), findsOneWidget);
      final rect = tester.getRect(voice);
      expect(rect.top, greaterThanOrEqualTo(0));
      expect(rect.bottom, lessThanOrEqualTo(900));
    });

    testWidgets('the revealed model title clears the sticky provider header on a short phone', (
      tester,
    ) async {
      final client = _FakeReadAloudClient(
        FakeSanadSocketService(hardwareId: 'client')..setConnected(true),
      );
      final providers = [
        for (var i = 0; i < 6; i++)
          {
            'provider_id': 'other-$i',
            'name': 'Provider $i',
            'models': [
              {'id': 'm$i', 'name': 'Model $i'},
            ],
            'voice_count': 4,
          },
        {
          'provider_id': 'gemini-1',
          'name': 'Gemini',
          'default_model': 'flash-lite',
          'models': [
            {'id': 'flash-lite', 'name': 'Flash-Lite'},
          ],
          'voice_count': 30,
        },
      ];
      client.optionsPayload = _optionsPayload(installed: true, providers: providers);
      await _pumpPage(tester, client: client, size: const Size(402, 640));
      await _openReadAloud(tester);
      for (var i = 0; i < 14; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      final header = tester.getRect(
        find.descendant(
          of: find.byKey(ModelsChangeKeys.readAloudProvider('gemini-1')),
          matching: find.byType(PickerProviderHeader),
        ),
      );
      final model = tester.getRect(find.byKey(ModelsChangeKeys.readAloudModel('flash-lite')));
      final voice = tester.getRect(find.byKey(ModelsChangeKeys.readAloudVoice('Kore')));
      expect(model.top, greaterThanOrEqualTo(header.bottom - 1), reason: 'model title under the header');
      expect(voice.top, greaterThanOrEqualTo(header.bottom - 1));
      expect(find.byKey(ModelsChangeKeys.readAloudVoice('Kore')).hitTestable(), findsOneWidget);
    });

    testWidgets('a voice tap stores only after the Agent confirms', (tester) async {
      final h = await _pumpPage(tester);
      h.client.selectGate = Completer();
      await _openReadAloud(tester);
      await tester.tap(find.byKey(ModelsChangeKeys.readAloudVoice('Puck')));
      await _frames(tester);
      expect(h.client.selects, [
        {'provider_id': 'gemini-1', 'model': 'flash-lite', 'voice': 'Puck'},
      ]);
      expect(_window, findsOneWidget);
      expect(_row(tester, ModelsChangeKeys.readAloudVoice('Puck')).selected, isFalse);
      expect(_row(tester, ModelsChangeKeys.readAloudVoice('Kore')).selected, isTrue);
      h.client.selectGate!.complete(
        const {'provider_id': 'gemini-1', 'model': 'flash-lite', 'voice': 'Puck'},
      );
      await _frames(tester);
      expect(_window, findsNothing);
    });

    testWidgets('a confirmation for another model does not close the window', (tester) async {
      final h = await _pumpPage(tester);
      h.client.selectGate = Completer();
      await _openReadAloud(tester);
      await tester.tap(find.byKey(ModelsChangeKeys.readAloudVoice('Puck')));
      h.client.selectGate!.complete({'provider_id': 'gemini-1', 'model': 'flash', 'voice': 'Puck'});
      await _frames(tester);
      expect(_window, findsOneWidget);
      expect(find.text(_l10n(tester).modelsReadAloudErrorProviderChanged), findsOneWidget);
    });

    testWidgets('a select refusal shows localized text and keeps the mark', (tester) async {
      final h = await _pumpPage(tester);
      h.client.selectError = DeviceCommandException(
        'the provider has no key.',
        code: 'missing_key',
      );
      await _openReadAloud(tester);
      await tester.tap(find.byKey(ModelsChangeKeys.readAloudVoice('Puck')));
      await _frames(tester);
      expect(find.text(_l10n(tester).modelsReadAloudErrorMissingKey), findsOneWidget);
      expect(_row(tester, ModelsChangeKeys.readAloudVoice('Kore')).selected, isTrue);
      expect(_row(tester, ModelsChangeKeys.readAloudVoice('Puck')).selected, isFalse);
    });

    testWidgets('local voice: one provider group, one model row, two voices, no cost note', (
      tester,
    ) async {
      final client = _FakeReadAloudClient(
        FakeSanadSocketService(hardwareId: 'client')..setConnected(true),
      )..optionsPayload = _optionsPayload(installed: true, providers: const []);
      final h = await _pumpPage(tester, client: client, task: _localTask);
      await _openReadAloud(tester);
      final l10n = _l10n(tester);
      expect(h.client.voicesCalls, isEmpty);
      expect(find.byKey(ModelsChangeKeys.readAloudProvider('local')), findsOneWidget);
      expect(
        _row(tester, ModelsChangeKeys.readAloudModel('eghelper')).subtitle,
        contains(l10n.dictationModelSizeMb('97')),
      );
      expect(find.byKey(ModelsChangeKeys.readAloudVoice('male')), findsOneWidget);
      expect(find.byKey(ModelsChangeKeys.readAloudVoice('female')), findsOneWidget);
      expect(find.text(l10n.modelsReadAloudMan), findsWidgets);
      expect(find.text(l10n.modelsReadAloudEgyptian), findsNWidgets(2));
      expect(find.text(l10n.modelsReadAloudSampleCost), findsNothing);
      expect(_row(tester, ModelsChangeKeys.readAloudVoice('male')).selected, isTrue);
      expect(_row(tester, ModelsChangeKeys.readAloudVoice('female')).selected, isFalse);
      expect(find.byIcon(Icons.check_circle), findsNWidgets(2));
      await tester.tap(find.byKey(ModelsChangeKeys.readAloudVoice('female')));
      await _frames(tester);
      expect(h.client.selects, [
        {'provider_id': 'local', 'model': 'eghelper', 'voice': 'female'},
      ]);
      expect(_window, findsNothing);
    });
  });

  group('local package', () {
    // The chosen cloud group is revealed over the local row at the top, so
    // bring a local control into view before tapping it.
    Future<void> tapVisible(WidgetTester tester, Finder finder) async {
      await tester.ensureVisible(finder);
      await tester.pump();
      await tester.tap(finder);
      await _frames(tester);
    }

    void progress(_FakeReadAloudClient client, int received, {String? deviceId, String phase = 'downloading'}) {
      client.socket.debugEmitEvent({
        'event': 'read_aloud.package_progress',
        'device_id': deviceId ?? modelsPageDevice.id,
        'payload': {'received_bytes': received, 'total_bytes': 97 * 1024 * 1024, 'phase': phase},
      });
    }

    Future<_FakeReadAloudClient> notInstalled(WidgetTester tester) async {
      final client = _FakeReadAloudClient(
        FakeSanadSocketService(hardwareId: 'client')..setConnected(true),
      )..optionsPayload = _optionsPayload(installed: false);
      await _pumpPage(tester, client: client);
      await _openReadAloud(tester);
      return client;
    }

    testWidgets('download runs: percent, size, determinate bar and cancel; ticks ignore another device', (
      tester,
    ) async {
      final client = await notInstalled(tester);
      final l10n = _l10n(tester);
      client.installGate = Completer();
      await tapVisible(tester, find.byKey(ModelsChangeKeys.readAloudLocalDownload));
      await _frames(tester);
      expect(client.packageActions, ['install']);
      // No bar is invented before the Agent states its snapshot.
      expect(_row(tester, ModelsChangeKeys.readAloudLocalRow).progress, isNull);
      expect(find.byKey(ModelsChangeKeys.readAloudLocalCancel), findsNothing);
      // A tick for another device never moves this device's row.
      progress(client, 90 * 1024 * 1024, deviceId: 'another-device');
      await _frames(tester);
      expect(_row(tester, ModelsChangeKeys.readAloudLocalRow).progress, isNull);
      progress(client, 48 * 1024 * 1024);
      await _frames(tester);
      final row = _row(tester, ModelsChangeKeys.readAloudLocalRow);
      expect(row.progress, closeTo(48 / 97, 0.001));
      expect(row.subtitle, l10n.dictationDownloadProgressOf('48', '97'));
      final cancel = tester.widget<IconButton>(find.byKey(ModelsChangeKeys.readAloudLocalCancel));
      expect(cancel.tooltip, l10n.dictationCancelDownload);
      expect(tester.getSize(find.byKey(ModelsChangeKeys.readAloudLocalCancel)).width, greaterThanOrEqualTo(44));
      expect(find.byType(LinearProgressIndicator), findsOneWidget);
      expect(find.byKey(ModelsChangeKeys.readAloudLocalCancel), findsOneWidget);
    });

    testWidgets('a silent older Agent waiting for an answer keeps the ready row, no invented bar', (tester) async {
      final client = await notInstalled(tester);
      final l10n = _l10n(tester);
      client.installGate = Completer();
      await tapVisible(tester, find.byKey(ModelsChangeKeys.readAloudLocalDownload));
      await _frames(tester);
      expect(client.packageActions, ['install']);
      final row = _row(tester, ModelsChangeKeys.readAloudLocalRow);
      expect(row.subtitle, '${l10n.dictationModelSizeMb('97')} · ${l10n.modelsReadAloudVoiceCount(2)}');
      expect(row.progress, isNull);
      expect(find.byKey(ModelsChangeKeys.readAloudLocalCancel), findsNothing);
      expect(find.byType(LinearProgressIndicator), findsNothing);
      final button = tester.widget<IconButton>(
        find.byKey(ModelsChangeKeys.readAloudLocalDownload),
      );
      expect(button.onPressed, isNull);
      client.installGate!.completeError(DeviceCommandException('timed out', code: 'timeout'));
      await _frames(tester);
      expect(
        _row(tester, ModelsChangeKeys.readAloudLocalRow).subtitle,
        '${l10n.dictationModelSizeMb('97')} · ${l10n.modelsComingSoon}',
      );
      expect(find.byKey(ModelsChangeKeys.readAloudLocalDownload), findsNothing);
    });

    testWidgets('a cached install snapshot never outlives the options answer that clears it', (tester) async {
      final client = await notInstalled(tester);
      client.installGate = Completer();
      await tapVisible(tester, find.byKey(ModelsChangeKeys.readAloudLocalDownload));
      await _frames(tester);
      progress(client, 48 * 1024 * 1024);
      await _frames(tester);
      await tester.tap(find.byKey(const Key('picker_window_close_btn')));
      await _frames(tester);
      // Reopening mid-download caches the live snapshot from options.
      final payload = _optionsPayload(installed: false);
      (payload['local_models'] as List).first['install'] = {
        'received_bytes': 48 * 1024 * 1024,
        'total_bytes': 97 * 1024 * 1024,
        'phase': 'downloading',
      };
      client.optionsPayload = payload;
      await _openReadAloud(tester);
      expect(_row(tester, ModelsChangeKeys.readAloudLocalRow).progress, closeTo(48 / 97, 0.001));
      await tester.tap(find.byKey(const Key('picker_window_close_btn')));
      await _frames(tester);
      // The install ended while the window was closed: options states none.
      client.optionsPayload = _optionsPayload(installed: false);
      await _openReadAloud(tester);
      expect(_row(tester, ModelsChangeKeys.readAloudLocalRow).progress, isNull);
      expect(find.byKey(ModelsChangeKeys.readAloudLocalDownload), findsOneWidget);
      expect(find.byKey(ModelsChangeKeys.readAloudLocalCancel), findsNothing);
    });

    testWidgets('a window opened offline follows the install after its retry reconnects', (tester) async {
      final client =
          _FakeReadAloudClient(
              FakeSanadSocketService(hardwareId: 'client')..setConnected(true),
            )
            ..live = false
            ..optionsPayload = _optionsPayload(installed: false);
      await _pumpPage(tester, client: client);
      await _openReadAloud(tester);
      client.live = true;
      await tester.tap(find.byKey(ModelsChangeKeys.retry));
      await _frames(tester);
      client.installGate = Completer();
      await tapVisible(tester, find.byKey(ModelsChangeKeys.readAloudLocalDownload));
      await _frames(tester);
      progress(client, 48 * 1024 * 1024);
      await _frames(tester);
      expect(_row(tester, ModelsChangeKeys.readAloudLocalRow).progress, closeTo(48 / 97, 0.001));
    });

    testWidgets('reopening mid-download rebuilds the bar from options and keeps following', (tester) async {
      final client = await notInstalled(tester);
      client.installGate = Completer();
      await tapVisible(tester, find.byKey(ModelsChangeKeys.readAloudLocalDownload));
      await _frames(tester);
      progress(client, 48 * 1024 * 1024);
      await _frames(tester);
      expect(_row(tester, ModelsChangeKeys.readAloudLocalRow).progress, closeTo(48 / 97, 0.001));
      await tester.tap(find.byKey(const Key('picker_window_close_btn')));
      await _frames(tester);
      expect(_window, findsNothing);
      // The returning client reads the live snapshot in options.
      final payload = _optionsPayload(installed: false);
      (payload['local_models'] as List).first['install'] = {
        'received_bytes': 48 * 1024 * 1024,
        'total_bytes': 97 * 1024 * 1024,
        'phase': 'downloading',
      };
      client.optionsPayload = payload;
      await _openReadAloud(tester);
      expect(_row(tester, ModelsChangeKeys.readAloudLocalRow).progress, closeTo(48 / 97, 0.001));
      expect(find.byKey(ModelsChangeKeys.readAloudLocalCancel), findsOneWidget);
      progress(client, 72 * 1024 * 1024);
      await _frames(tester);
      expect(_row(tester, ModelsChangeKeys.readAloudLocalRow).progress, closeTo(72 / 97, 0.001));
    });

    testWidgets('cancel keeps the partial and the row offers download again (resume)', (tester) async {
      final client = await notInstalled(tester);
      client.installGate = Completer();
      await tapVisible(tester, find.byKey(ModelsChangeKeys.readAloudLocalDownload));
      await _frames(tester);
      progress(client, 48 * 1024 * 1024);
      await _frames(tester);
      await tapVisible(tester, find.byKey(ModelsChangeKeys.readAloudLocalCancel));
      await _frames(tester);
      expect(client.packageActions, ['install', 'cancel']);
      // The cancel answer says still installing; the bar stays until the
      // install's own ending settles it as not installed.
      expect(find.byKey(ModelsChangeKeys.readAloudLocalCancel), findsOneWidget);
      client.installGate!.complete({'installing': false, 'installed': false});
      client.installGate = null;
      await _frames(tester);
      expect(find.byKey(ModelsChangeKeys.readAloudLocalDownload), findsOneWidget);
      await tapVisible(tester, find.byKey(ModelsChangeKeys.readAloudLocalDownload));
      await _frames(tester);
      expect(client.packageActions, ['install', 'cancel', 'install']);
    });

    const failures = {
      'download_failed': 'modelsReadAloudPackageDownloadFailed',
      'storage_full': 'modelsReadAloudPackageStorageFull',
      'checksum_mismatch': 'modelsReadAloudPackageDamaged',
      'extract_failed': 'modelsReadAloudPackageDamaged',
      'busy': 'modelsReadAloudPackageBusy',
      'failed': 'modelsReadAloudPackageFailed',
    };
    for (final entry in failures.entries) {
      testWidgets('${entry.key}: one localized sentence with try again', (tester) async {
        final client = await notInstalled(tester);
        final l10n = _l10n(tester);
        client.packageError = DeviceCommandException('refused', code: entry.key);
        await tapVisible(tester, find.byKey(ModelsChangeKeys.readAloudLocalDownload));
        await _frames(tester);
        final expected = switch (entry.value) {
          'modelsReadAloudPackageDownloadFailed' => l10n.modelsReadAloudPackageDownloadFailed,
          'modelsReadAloudPackageStorageFull' => l10n.modelsReadAloudPackageStorageFull,
          'modelsReadAloudPackageDamaged' => l10n.modelsReadAloudPackageDamaged,
          'modelsReadAloudPackageBusy' => l10n.modelsReadAloudPackageBusy,
          _ => l10n.modelsReadAloudPackageFailed,
        };
        expect(find.text(expected), findsOneWidget);
        expect(find.text(entry.key), findsNothing);
        final retry = find.byKey(ModelsChangeKeys.readAloudLocalDownload);
        expect(retry, findsOneWidget);
        client.packageError = null;
        client.installGate = Completer();
        await tapVisible(tester, retry);
        await _frames(tester);
        expect(client.packageActions, ['install', 'install']);
        progress(client, 48 * 1024 * 1024);
        await _frames(tester);
        expect(find.byKey(ModelsChangeKeys.readAloudLocalCancel), findsOneWidget);
      });
    }

    testWidgets('unsupported platform refusal shows the reason and no button', (tester) async {
      final client = await notInstalled(tester);
      client.packageError = DeviceCommandException('refused', code: 'unsupported_platform');
      await tapVisible(tester, find.byKey(ModelsChangeKeys.readAloudLocalDownload));
      await _frames(tester);
      expect(find.text(_l10n(tester).modelsReadAloudPackageUnsupported), findsOneWidget);
      expect(find.byKey(ModelsChangeKeys.readAloudLocalDownload), findsNothing);
    });

    testWidgets('a device with no package row shows the reason and no button', (tester) async {
      final client = _FakeReadAloudClient(
        FakeSanadSocketService(hardwareId: 'client')..setConnected(true),
      );
      final payload = _optionsPayload(installed: false);
      (payload['local_models'] as List).first['download_bytes'] = 0;
      client.optionsPayload = payload;
      await _pumpPage(tester, client: client);
      await _openReadAloud(tester);
      expect(find.text(_l10n(tester).modelsReadAloudPackageUnsupported), findsOneWidget);
      expect(find.byKey(ModelsChangeKeys.readAloudLocalDownload), findsNothing);
      expect(client.packageActions, isEmpty);
    });

    testWidgets('an older Agent that never answers keeps coming soon', (tester) async {
      final client = await notInstalled(tester);
      final l10n = _l10n(tester);
      client.packageError = DeviceCommandException('timed out', code: 'timeout');
      await tapVisible(tester, find.byKey(ModelsChangeKeys.readAloudLocalDownload));
      await _frames(tester);
      expect(
        _row(tester, ModelsChangeKeys.readAloudLocalRow).subtitle,
        '${l10n.dictationModelSizeMb('97')} · ${l10n.modelsComingSoon}',
      );
      expect(find.byKey(ModelsChangeKeys.readAloudLocalDownload), findsNothing);
    });

    testWidgets('installed: delete asks once, names the size, then the row downloads again', (tester) async {
      final client = _FakeReadAloudClient(
        FakeSanadSocketService(hardwareId: 'client')..setConnected(true),
      );
      await _pumpPage(tester, client: client);
      await _openReadAloud(tester);
      final l10n = _l10n(tester);
      final del = find.byKey(ModelsChangeKeys.readAloudLocalDelete);
      expect(del, findsOneWidget);
      await tapVisible(tester, del);
      await _frames(tester);
      expect(find.text(l10n.modelsReadAloudDeleteTitle), findsOneWidget);
      expect(find.text(l10n.modelsReadAloudDeleteConfirm), findsOneWidget);
      expect(find.text(l10n.dictationModelSizeMb('97')), findsOneWidget);
      await tester.tap(find.text(l10n.cancel));
      await _frames(tester);
      expect(client.packageActions, isEmpty);
      client.onPackageAction = () => client.optionsPayload = _optionsPayload(installed: false);
      await tapVisible(tester, del);
      await _frames(tester);
      await tester.tap(find.byKey(ModelsChangeKeys.readAloudLocalDeleteConfirm));
      await _frames(tester);
      expect(client.packageActions, ['delete']);
      expect(find.byKey(ModelsChangeKeys.readAloudLocalRow), findsOneWidget);
      expect(find.byKey(ModelsChangeKeys.readAloudLocalDownload), findsOneWidget);
    });

    testWidgets('deleting the chosen voice says replies stop being read aloud', (tester) async {
      final client = _FakeReadAloudClient(
        FakeSanadSocketService(hardwareId: 'client')..setConnected(true),
      );
      await _pumpPage(tester, client: client, task: _localTask);
      await _openReadAloud(tester);
      await tapVisible(tester, find.byKey(ModelsChangeKeys.readAloudLocalDelete));
      await _frames(tester);
      expect(find.text(_l10n(tester).modelsReadAloudDeleteChosenConfirm), findsOneWidget);
      expect(find.text(_l10n(tester).modelsReadAloudDeleteConfirm), findsNothing);
    });

    testWidgets('a finished download opens the two voices with play and the check', (tester) async {
      final client = await notInstalled(tester);
      client.optionsPayload = _optionsPayload(installed: true);
      await tapVisible(tester, find.byKey(ModelsChangeKeys.readAloudLocalDownload));
      await _frames(tester);
      await tester.drag(find.byType(CustomScrollView), const Offset(0, 600));
      await tester.pump();
      expect(find.byKey(ModelsChangeKeys.readAloudModel('eghelper')), findsOneWidget);
      expect(find.byKey(ModelsChangeKeys.readAloudLocalDownload), findsNothing);
      await tapVisible(tester, find.byKey(ModelsChangeKeys.readAloudModel('eghelper')));
      expect(find.byKey(ModelsChangeKeys.readAloudVoice('male')), findsOneWidget);
      expect(find.byKey(ModelsChangeKeys.readAloudSample('male')), findsOneWidget);
    });
  });

  group('list first', () {
    testWidgets('second opening shows the last rows and voices in the first frame, with the thin line', (
      tester,
    ) async {
      final h = await _pumpPage(tester);
      await _openReadAloud(tester);
      expect(find.byKey(ModelsChangeKeys.readAloudModel('flash-lite')), findsOneWidget);
      expect(find.byKey(ModelsChangeKeys.readAloudVoice('Kore')), findsOneWidget);
      await tester.tap(find.byKey(const Key('picker_window_close_btn')));
      await _frames(tester);
      expect(_window, findsNothing);

      final gate = Completer<void>();
      h.client.optionsGate = gate;
      await tester.tap(find.byKey(ModelsPageKeys.taskAction('read_aloud')));
      await tester.pump();
      // First frame: the last answer is on screen, the line shows the re-read.
      expect(_window, findsOneWidget);
      expect(find.byKey(ModelsChangeKeys.readAloudModel('flash-lite')), findsOneWidget);
      expect(find.byKey(ModelsChangeKeys.readAloudVoice('Kore')), findsOneWidget);
      expect(find.byType(LinearProgressIndicator), findsOneWidget);
      expect(find.byType(AppProgressIndicator), findsNothing);
      expect(find.byKey(ModelsChangeKeys.retry), findsNothing);
      gate.complete();
      await _frames(tester);
      expect(find.byType(LinearProgressIndicator), findsNothing);
      expect(find.byKey(ModelsChangeKeys.readAloudModel('flash-lite')), findsOneWidget);
      expect(h.client.optionsCalls, 2);
    });

    testWidgets('the new answer replaces rows in place, keeping open groups and the typed search', (
      tester,
    ) async {
      final client = _FakeReadAloudClient(
        FakeSanadSocketService(hardwareId: 'client')..setConnected(true),
      );
      client.voicesByModel['gemini-1|flash'] = [
        {'id': 'Zephyr', 'name': 'Zephyr', 'gender': 'female'},
        {'id': 'Puck', 'name': 'Puck', 'gender': 'male'},
      ];
      await _pumpPage(tester, client: client);
      await _openReadAloud(tester);
      await tester.tap(find.byKey(ModelsChangeKeys.readAloudModel('flash')));
      await _frames(tester);
      expect(find.byKey(ModelsChangeKeys.readAloudVoice('Zephyr')), findsOneWidget);
      await tester.enterText(find.byKey(ModelsChangeKeys.readAloudSearchField), 'flash');
      await _frames(tester);
      expect(find.byKey(ModelsChangeKeys.readAloudProvider('local')), findsNothing);
      expect(find.byKey(ModelsChangeKeys.readAloudVoice('Zephyr')), findsOneWidget);

      final scrollable = tester.state<ScrollableState>(
        find.descendant(of: find.byType(CustomScrollView), matching: find.byType(Scrollable)).first,
      );
      final offset = scrollable.position.pixels;

      final gate = Completer<void>();
      client.optionsGate = gate;
      await tester.tap(find.byKey(const Key('picker_window_refresh_btn')));
      await tester.pump();
      expect(find.byType(LinearProgressIndicator), findsOneWidget);
      expect(find.byKey(ModelsChangeKeys.readAloudVoice('Zephyr')), findsOneWidget);
      expect(
        tester.widget<IconButton>(find.byKey(const Key('picker_window_refresh_btn'))).onPressed,
        isNull,
      );
      final payload = _optionsPayload(installed: true);
      final gemini = Map<String, dynamic>.from((payload['providers'] as List).first as Map);
      gemini['models'] = [
        {'id': 'flash-lite', 'name': 'Flash-Lite'},
        {'id': 'flash', 'name': 'Flash'},
        {'id': 'flash-max', 'name': 'Flash Max'},
      ];
      payload['providers'] = [gemini];
      client.optionsPayload = payload;
      gate.complete();
      await _frames(tester);
      expect(find.byType(LinearProgressIndicator), findsNothing);
      expect(
        tester.widget<TextField>(find.byKey(ModelsChangeKeys.readAloudSearchField)).controller!.text,
        'flash',
      );
      expect(find.byKey(ModelsChangeKeys.readAloudModel('flash-max')), findsOneWidget);
      expect(find.byKey(ModelsChangeKeys.readAloudVoice('Zephyr')), findsOneWidget);
      expect(find.byKey(ModelsChangeKeys.readAloudProvider('local')), findsNothing);
      final after = tester.state<ScrollableState>(
        find.descendant(of: find.byType(CustomScrollView), matching: find.byType(Scrollable)).first,
      );
      expect(after.position.pixels, offset);
    });

    testWidgets('a failed quiet read keeps the list on screen', (tester) async {
      final h = await _pumpPage(tester);
      await _openReadAloud(tester);
      await tester.tap(find.byKey(const Key('picker_window_close_btn')));
      await _frames(tester);
      final gate = Completer<void>();
      h.client.optionsGate = gate;
      h.client.optionsError = DeviceCommandException('timed out', code: 'timeout');
      await tester.tap(find.byKey(ModelsPageKeys.taskAction('read_aloud')));
      await tester.pump();
      expect(find.byKey(ModelsChangeKeys.readAloudModel('flash-lite')), findsOneWidget);
      expect(find.byType(LinearProgressIndicator), findsOneWidget);
      gate.complete();
      await _frames(tester);
      expect(find.byKey(ModelsChangeKeys.readAloudModel('flash-lite')), findsOneWidget);
      expect(find.byKey(ModelsChangeKeys.retry), findsNothing);
      expect(find.byType(LinearProgressIndicator), findsNothing);
    });

    testWidgets('a first opening with nothing read shows the spinner and no line', (tester) async {
      final client = _FakeReadAloudClient(
        FakeSanadSocketService(hardwareId: 'client')..setConnected(true),
      );
      final gate = Completer<void>();
      client.optionsGate = gate;
      await _pumpPage(tester, client: client);
      await tester.tap(find.byKey(ModelsPageKeys.taskAction('read_aloud')));
      await tester.pump();
      expect(_window, findsOneWidget);
      expect(find.byType(AppProgressIndicator), findsOneWidget);
      expect(find.byType(LinearProgressIndicator), findsNothing);
      expect(find.byKey(ModelsChangeKeys.readAloudModel('flash-lite')), findsNothing);
      gate.complete();
      await _frames(tester);
      expect(find.byKey(ModelsChangeKeys.readAloudModel('flash-lite')), findsOneWidget);
      expect(find.byType(AppProgressIndicator), findsNothing);
    });

    testWidgets('cached voices stay while their quiet re-read is slow', (tester) async {
      final h = await _pumpPage(tester);
      await _openReadAloud(tester);
      expect(find.byKey(ModelsChangeKeys.readAloudVoice('Kore')), findsOneWidget);
      await tester.tap(find.byKey(const Key('picker_window_close_btn')));
      await _frames(tester);
      final gate = Completer<void>();
      h.client.voicesGate = gate;
      await tester.tap(find.byKey(ModelsPageKeys.taskAction('read_aloud')));
      await _frames(tester);
      expect(find.byKey(ModelsChangeKeys.readAloudVoice('Kore')), findsOneWidget);
      expect(find.byKey(ModelsChangeKeys.readAloudVoice('Puck')), findsOneWidget);
      gate.complete();
      await _frames(tester);
      expect(find.byKey(ModelsChangeKeys.readAloudVoice('Kore')), findsOneWidget);
    });
  });

  group('search', () {
    testWidgets('finds a provider, a model and a voice', (tester) async {
      final client = _FakeReadAloudClient(
        FakeSanadSocketService(hardwareId: 'client')..setConnected(true),
      );
      client.voicesByModel['gemini-1|flash'] = [
        {'id': 'Zephyr', 'name': 'Zephyr', 'gender': 'female'},
        {'id': 'Aria', 'name': 'Aria', 'gender': 'female'},
      ];
      await _pumpPage(tester, client: client);
      await _openReadAloud(tester);
      final search = find.byKey(ModelsChangeKeys.readAloudSearchField);

      await tester.enterText(search, 'eleven');
      await _frames(tester);
      expect(find.byKey(ModelsChangeKeys.readAloudProvider('eleven-1')), findsOneWidget);
      expect(find.byKey(ModelsChangeKeys.readAloudProvider('gemini-1')), findsNothing);
      expect(find.byKey(ModelsChangeKeys.readAloudProvider('local')), findsNothing);

      await tester.enterText(search, 'Sanad');
      await _frames(tester);
      expect(find.byKey(ModelsChangeKeys.readAloudProvider('local')), findsOneWidget);
      expect(find.byKey(ModelsChangeKeys.readAloudModel('eghelper')), findsOneWidget);
      expect(find.byKey(ModelsChangeKeys.readAloudProvider('gemini-1')), findsNothing);

      await tester.enterText(search, 'Flash-Lite');
      await _frames(tester);
      expect(find.byKey(ModelsChangeKeys.readAloudModel('flash-lite')), findsOneWidget);
      expect(find.byKey(ModelsChangeKeys.readAloudModel('flash')), findsNothing);
      expect(find.byKey(ModelsChangeKeys.readAloudVoice('Kore')), findsOneWidget);

      await tester.enterText(search, 'Puck');
      await _frames(tester);
      expect(find.byKey(ModelsChangeKeys.readAloudModel('flash-lite')), findsOneWidget);
      expect(find.byKey(ModelsChangeKeys.readAloudModel('flash')), findsNothing);
      expect(find.byKey(ModelsChangeKeys.readAloudVoice('Puck')), findsOneWidget);
      expect(find.byKey(ModelsChangeKeys.readAloudVoice('Kore')), findsNothing);
      expect(find.byKey(ModelsChangeKeys.readAloudProvider('local')), findsNothing);

      await tester.enterText(search, 'nothing-matches-this');
      await _frames(tester);
      expect(find.text(_l10n(tester).noMatchesFound), findsOneWidget);
    });
  });

  group('sample', () {
    testWidgets('a busy microphone cannot start a paid sample', (tester) async {
      final h = await _pumpPage(tester, microphoneBusy: () => true);
      await _openReadAloud(tester);
      await tester.tap(find.byKey(ModelsChangeKeys.readAloudSample('Kore')));
      await _frames(tester);
      expect(h.client.socket.capturedCommands.where((c) => c['command'] == 'read_aloud.sample'), isEmpty);
      expect(find.text(_l10n(tester).modelsReadAloudMicrophoneBusy), findsOneWidget);
    });

    testWidgets('double tap before rebuilding sends only one sample', (tester) async {
      final h = await _pumpPage(tester);
      await _openReadAloud(tester);
      final play = find.byKey(ModelsChangeKeys.readAloudSample('Kore'));
      await tester.tap(play);
      await tester.tap(play);
      await _frames(tester);
      expect(h.client.socket.capturedCommands.where((c) => c['command'] == 'read_aloud.sample'), hasLength(1));
      expect(h.cubit.state.sampleVoice, isNull);
    });

    testWidgets('one press plays one sample in the interface language, tap stops', (tester) async {
      final h = await _pumpPage(tester, locale: const Locale('ar'));
      await _openReadAloud(tester);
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
      await tester.tap(find.byKey(ModelsChangeKeys.readAloudSample('Kore')));
      await _frames(tester);
      expect(h.player.silent, isTrue);
      expect(
        h.client.socket.capturedCommands.where((c) => c['command'] == 'read_aloud.cancel'),
        isNotEmpty,
      );
    });

    testWidgets('a sample is asked in a language the voice lists (task 1482)', (tester) async {
      final client = _FakeReadAloudClient(
        FakeSanadSocketService(hardwareId: 'client')..setConnected(true),
      );
      client.voicesByModel['gemini-1|flash-lite'] = [
        {
          'id': 'Autumn',
          'name': 'Autumn',
          'languages': ['en'],
        },
        {
          'id': 'Noura',
          'name': 'Noura',
          'languages': ['ar-SA', 'ar'],
        },
        {
          'id': 'Mona',
          'name': 'Mona',
          'languages': ['Egyptian'],
        },
        {'id': 'Puck', 'name': 'Puck', 'language': 'en'},
      ];
      await _pumpPage(tester, locale: const Locale('ar'), client: client);
      await _openReadAloud(tester);
      for (final (voice, language) in [('Autumn', 'en'), ('Noura', 'ar'), ('Mona', 'ar'), ('Puck', 'en')]) {
        await tester.tap(find.byKey(ModelsChangeKeys.readAloudSample(voice)));
        await _frames(tester);
        expect(_lastSample(client)['language'], language, reason: voice);
        await tester.tap(find.byKey(ModelsChangeKeys.readAloudSample(voice)));
        await _frames(tester);
      }
    });

    testWidgets('in an English app a multilingual voice is asked in English, an Arabic-only voice in Arabic', (
      tester,
    ) async {
      final client = _FakeReadAloudClient(
        FakeSanadSocketService(hardwareId: 'client')..setConnected(true),
      );
      client.voicesByModel['gemini-1|flash-lite'] = [
        {
          'id': 'Kore',
          'name': 'Kore',
          'languages': ['ar-EG', 'ar', 'en'],
        },
        {
          'id': 'Noura',
          'name': 'Noura',
          'languages': ['ar-SA'],
        },
      ];
      await _pumpPage(tester, locale: const Locale('en'), client: client);
      await _openReadAloud(tester);
      for (final (voice, language) in [('Kore', 'en'), ('Noura', 'ar')]) {
        await tester.tap(find.byKey(ModelsChangeKeys.readAloudSample(voice)));
        await _frames(tester);
        expect(_lastSample(client)['language'], language, reason: voice);
        await tester.tap(find.byKey(ModelsChangeKeys.readAloudSample(voice)));
        await _frames(tester);
      }
    });

    testWidgets('another sample stops the first; closing the window stops it too', (tester) async {
      final h = await _pumpPage(tester);
      await _openReadAloud(tester);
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
      await tester.tap(find.byKey(const Key('picker_window_close_btn')));
      await _frames(tester);
      expect(h.player.silent, isTrue);
      expect(_window, findsNothing);
    });

    testWidgets('changing the open model stops the current sample without starting another', (tester) async {
      final h = await _pumpPage(tester);
      await _openReadAloud(tester);
      await tester.tap(find.byKey(ModelsChangeKeys.readAloudSample('Kore')));
      await _frames(tester);
      _sampleAudio(h.client);
      await tester.pump();
      expect(h.player.silent, isFalse);
      await tester.tap(find.byKey(ModelsChangeKeys.readAloudModel('flash-lite')));
      await _frames(tester);
      expect(h.player.silent, isTrue);
      expect(h.client.socket.capturedCommands.where((c) => c['command'] == 'read_aloud.sample'), hasLength(1));
    });

    testWidgets('sample_not_cached shows localized text, never the raw code', (tester) async {
      final h = await _pumpPage(tester);
      await _openReadAloud(tester);
      await tester.tap(find.byKey(ModelsChangeKeys.readAloudSample('Kore')));
      await _frames(tester);
      _sampleDone(h.client, code: 'sample_not_cached');
      await _frames(tester);
      expect(find.text(_l10n(tester).modelsReadAloudErrorSampleNotCached), findsOneWidget);
      expect(find.textContaining('sample_not_cached'), findsNothing);
    });

    testWidgets('terms_required shows its own sentence, never the raw code', (tester) async {
      final h = await _pumpPage(tester);
      await _openReadAloud(tester);
      await tester.tap(find.byKey(ModelsChangeKeys.readAloudSample('Kore')));
      await _frames(tester);
      _sampleDone(h.client, code: 'terms_required');
      await _frames(tester);
      expect(find.text(_l10n(tester).readAloudTermsRequired), findsOneWidget);
      expect(find.textContaining('terms_required'), findsNothing);
    });

    testWidgets('a long list shows the blocked reason at once and the sample cost as its last lines', (
      tester,
    ) async {
      final h = await _pumpPage(tester);
      h.client.voicesByModel['gemini-1|flash-lite']!.addAll([
        for (var i = 0; i < 28; i++) {'id': 'voice-$i', 'name': 'Voice $i'},
      ]);
      h.cubit.setDevice(modelsPageDevice, known: true, ready: true);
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
      final l10n = _l10n(tester);
      expect(find.text(l10n.modelsReadAloudReadingActive).hitTestable(), findsOneWidget);
      final button = tester.widget<IconButton>(find.byKey(ModelsChangeKeys.readAloudSample('Kore')));
      expect(button.onPressed, isNull);
      // The standing cost note is the last line of the list, not a footer:
      // it is reached by scrolling, after the add-provider row.
      final cost = find.text(l10n.modelsReadAloudSampleCost);
      final scrollable = find
          .descendant(
            of: find.descendant(of: _window, matching: find.byType(CustomScrollView)),
            matching: find.byType(Scrollable),
          )
          .first;
      await tester.scrollUntilVisible(cost, 200, scrollable: scrollable);
      await tester.pump();
      expect(cost.hitTestable(), findsOneWidget);
      h.cubit.stop();
    });
  });
}
