import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/devices/data/device_command_client.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/dictation/domain/dictation_audio_capture.dart';
import 'package:sanad_client/features/dictation/domain/dictation_transport.dart';
import 'package:sanad_client/features/dictation/domain/dictation_transport_resolver.dart';
import 'package:sanad_client/features/dictation/presentation/bloc/dictation_cubit.dart';
import 'package:sanad_client/features/dictation/presentation/widgets/dictation_model_sheet.dart';
import 'package:sanad_client/features/provider_setup/data/models/provider_instance_dto.dart';
import 'package:sanad_client/features/provider_setup/data/models/provider_readiness_dto.dart';
import 'package:sanad_client/features/provider_setup/data/models/provider_template_dto.dart';
import 'package:sanad_client/features/provider_setup/data/models/provider_usage_dto.dart';
import 'package:sanad_client/features/provider_setup/data/provider_setup_client.dart';
import 'package:sanad_client/features/provider_setup/presentation/widgets/provider_instance_form_view.dart';
import 'package:sanad_client/features/provider_setup/presentation/widgets/provider_instances_list_view.dart';
import 'package:sanad_client/features/provider_setup/presentation/widgets/provider_picker_view.dart';
import 'package:sanad_client/features/settings/data/device_settings_client.dart';
import 'package:sanad_client/features/settings/data/provider_page_client.dart';
import 'package:sanad_client/features/settings/presentation/widgets/settings_pages/models_page_widgets.dart';
import 'package:sanad_client/features/settings/presentation/widgets/settings_pages/providers_page.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

import '../../helpers/pump_app.dart';

final _device = DeviceConfig(
  id: 'dev-1',
  name: 'Mac Desk',
  hardwareId: 'hw-1',
  isOnline: true,
);

class _FakeCommands extends Fake implements DeviceCommandClient {
  _FakeCommands({this.response, this.error, this.gate});

  Map<String, dynamic>? response;
  Object? error;
  Completer<Map<String, dynamic>>? gate;
  final List<String> commands = [];
  final List<Map<String, dynamic>> payloads = [];

  @override
  Future<Map<String, dynamic>> request({
    required DeviceConfig device,
    required String command,
    required String expectedEvent,
    Set<String>? acceptedEvents,
    Map<String, dynamic> payload = const {},
    Duration timeout = const Duration(seconds: 10),
    bool Function(Map<String, dynamic> payload)? payloadMatches,
  }) async {
    commands.add(command);
    payloads.add(Map<String, dynamic>.from(payload));
    if (gate != null) return gate!.future;
    if (error != null) throw error!;
    return Map<String, dynamic>.from(response ?? const {});
  }
}

class _FakeSettings extends Fake implements DeviceSettingsClient {
  _FakeSettings({
    bool failover = true,
    bool managedExternally = false,
  }) : snapshot = _snapshot(failover, managedExternally);

  DeviceSettingsSnapshot snapshot;
  bool failLoad = false;
  Completer<DeviceSettingsSnapshot>? gate;
  final List<Map<String, dynamic>> updates = [];

  static DeviceSettingsSnapshot _snapshot(bool failover, bool managed) =>
      DeviceSettingsSnapshot(
        cloudConnection: const ManagedToggleSetting(
          enabled: true,
          managedExternally: false,
        ),
        computerUse: const ManagedToggleSetting(
          enabled: false,
          managedExternally: false,
        ),
        computerUsePermissionsGranted: true,
        webSearchProvider: 'ddg',
        serperConfigured: false,
        webSearchProviderManagedExternally: false,
        serperKeyManagedExternally: false,
        providerAutoFailover: ManagedToggleSetting(
          enabled: failover,
          managedExternally: managed,
        ),
      );

  @override
  Future<DeviceSettingsSnapshot> load(DeviceConfig device) async {
    if (gate != null) return gate!.future;
    if (failLoad) throw StateError('offline');
    return snapshot;
  }

  @override
  Future<DeviceSettingsSnapshot> update(
    DeviceConfig device,
    Map<String, dynamic> changes,
  ) async {
    updates.add(Map<String, dynamic>.from(changes));
    final enabled = changes['provider_auto_failover_enabled'];
    if (enabled is bool) {
      snapshot = _snapshot(enabled, snapshot.providerAutoFailover.managedExternally);
    }
    return snapshot;
  }
}

class _FakeProviderSetupClient extends Fake implements ProviderSetupClient {
  _FakeProviderSetupClient({
    required this.instances,
    this.templates = const [],
  });

  final List<Map<String, dynamic>> instances;
  final List<ProviderTemplateDto> templates;

  @override
  Future<List<ProviderTemplateDto>> listTemplates({DeviceConfig? agent}) async =>
      templates;

  @override
  Future<List<ProviderInstanceDto>> listInstances({DeviceConfig? agent}) async =>
      instances.map(ProviderInstanceDto.fromJson).toList();

  @override
  Future<ProviderReadinessDto> runtimeCheck({DeviceConfig? agent}) async =>
      const ProviderReadinessDto(
        hasProvider: true,
        runtimeReady: true,
        activeProvider: 'opencode-go',
        activeModel: 'kimi-k2.7-code',
      );

  @override
  Future<ProviderUsageSupportDto> usageSupport({
    required List<String> providerInstanceIds,
    DeviceConfig? agent,
  }) async => ProviderUsageSupportDto(
    support: {for (final id in providerInstanceIds) id: false},
  );
}

class _Transport implements DictationTransport {
  final StreamController<Map<String, dynamic>> controller =
      StreamController<Map<String, dynamic>>.broadcast();

  @override
  Stream<Map<String, dynamic>> get events => controller.stream;

  @override
  bool get isOpen => true;

  @override
  void sendCommand(String event, [Map<String, dynamic> payload = const {}]) {}

  @override
  void sendAudio(List<int> pcm16) {}

  @override
  Future<void> close() async {}
}

class _Resolver implements DictationTransportResolver {
  _Resolver(this.transport);
  final _Transport transport;

  @override
  Future<DictationTransport> resolve({
    required DeviceConfig device,
    required String sessionId,
  }) async => transport;
}

class _Capture implements DictationCapture {
  @override
  Future<bool> hasPermission() async => true;

  @override
  Future<Stream<List<int>>> start() async => const Stream.empty();

  @override
  Future<void> stop() async {}

  @override
  Future<void> dispose() async {}
}

Map<String, dynamic> _providerJson({
  required String id,
  required String name,
  required String place,
  required String state,
  String templateId = 'opencode-go',
  int installedModels = 0,
  bool chatEnabled = true,
  List<Map<String, dynamic>>? abilities,
  String kind = 'instance',
}) => {
  'id': id,
  'kind': kind,
  'name': name,
  'template_id': templateId,
  'place': place,
  'state': state,
  'installed_models': installedModels,
  'chat_enabled': chatEnabled,
  'abilities': abilities ??
      [
        {'ability': 'chat', 'enabled': chatEnabled, 'executable': true},
      ],
};

Map<String, dynamic> _pageJson({
  bool chatOff = false,
  bool chatChosen = true,
  bool transcriptionChosen = true,
  bool decisionsUsed = false,
  bool decisionsNotReady = false,
  String searchProvider = 'ddg',
  bool searchHasKey = false,
  bool searchUnknown = false,
  String? unknownPlaceProvider,
}) => {
  'chat_off': chatOff,
  'tasks': [
    if (!chatChosen)
      {
        'ability': 'chat',
        'state': 'not_chosen',
        'executable': true,
      }
    else
      {
        'ability': 'chat',
        'state': 'chosen',
        'executable': true,
        'provider_instance_id': 'go',
        'provider_name': 'OpenCode Go',
        'place': 'cloud',
        'model': 'kimi-k2.7-code',
      },
    if (transcriptionChosen)
      {
        'ability': 'transcription',
        'state': 'chosen',
        'executable': true,
        'provider_kind': 'sanad',
        'place': 'inside_sanad',
        'model_id': 'whisper',
        'model_name': 'Whisper Arabic',
      }
    else
      {
        'ability': 'transcription',
        'state': 'not_chosen',
        'executable': true,
        'provider_kind': 'sanad',
        'place': 'inside_sanad',
      },
    const {
      'ability': 'read_aloud',
      'state': 'not_ready',
      'executable': false,
    },
    if (searchUnknown)
      const {
        'ability': 'search',
        'state': 'not_ready',
        'executable': false,
      }
    else
      {
        'ability': 'search',
        'state': 'chosen',
        'executable': true,
        'provider_kind': 'search',
        'provider_name': searchProvider == 'serper' ? 'Serper' : 'DuckDuckGo',
        'search_provider': searchProvider,
        'has_key': searchHasKey,
        'place': 'cloud',
      },
    const {
      'ability': 'image_generation',
      'state': 'not_ready',
      'executable': false,
    },
    const {
      'ability': 'realtime',
      'state': 'not_ready',
      'executable': false,
    },
    if (decisionsUsed)
      {
        'ability': 'decisions',
        'state': decisionsNotReady ? 'not_ready' : 'chosen',
        'executable': false,
        'provider_instance_id': 'go',
        'provider_name': 'OpenCode Go',
        'place': 'cloud',
        'model': 'glm-5',
      },
  ],
  'providers': [
    _providerJson(
      id: 'sanad',
      kind: 'built_in',
      name: 'Sanad',
      templateId: '',
      place: 'inside_sanad',
      state: 'ready',
      installedModels: transcriptionChosen ? 2 : 0,
      abilities: const [
        {'ability': 'transcription', 'enabled': true, 'executable': true},
      ],
    ),
    _providerJson(
      id: 'ollama',
      name: 'Ollama',
      templateId: 'ollama',
      place: 'local',
      state: 'ready',
    ),
    _providerJson(
      id: 'go',
      name: 'OpenCode Go',
      place: 'cloud',
      state: chatOff ? 'draft' : 'ready',
      chatEnabled: !chatOff,
      abilities: [
        {'ability': 'chat', 'enabled': !chatOff, 'executable': true},
        {'ability': 'decisions', 'enabled': true, 'executable': false},
      ],
    ),
    _providerJson(
      id: 'openai',
      name: 'OpenAI',
      place: 'cloud',
      state: 'needs_auth',
      abilities: const [
        {'ability': 'chat', 'enabled': true, 'executable': true},
        {'ability': 'transcription', 'enabled': true, 'executable': true},
        {'ability': 'read_aloud', 'enabled': true, 'executable': true},
        {'ability': 'image_generation', 'enabled': true, 'executable': true},
      ],
    ),
    if (unknownPlaceProvider != null)
      _providerJson(
        id: unknownPlaceProvider,
        name: 'Mystery',
        place: 'mystery_place',
        state: 'mystery_state',
        abilities: const [
          {'ability': 'mystery_ability', 'enabled': true, 'executable': true},
        ],
      ),
  ],
};

Map<String, dynamic> _payload({
  Map<String, dynamic>? page,
  List<Map<String, dynamic>>? instances,
}) => {
  'instances': instances ?? _instanceJsons(),
  if (page != null) 'page': page,
};

List<Map<String, dynamic>> _instanceJsons() => [
  {
    'id': 'go',
    'template_id': 'opencode-go',
    'display_name': 'OpenCode Go',
    'protocol': 'openai_compatible',
    'auth_method': 'api_key',
    'base_url': 'https://opencode.ai/zen/v1',
    'default_model': 'kimi-k2.7-code',
    'status': 'ready',
    'is_default': true,
    'config_revision': 1,
    'credential_revision': 1,
  },
];

List<Map<String, dynamic>> _oldInstanceJsons() => [
  {
    ..._instanceJsons().first,
    'abilities': [
      {'ability': 'chat', 'enabled': true, 'executable': true},
    ],
  },
];

Future<({_FakeCommands commands, _FakeSettings settings})> _pumpPage(
  WidgetTester tester, {
  Map<String, dynamic>? payload,
  Object? error,
  Completer<Map<String, dynamic>>? gate,
  _FakeSettings? settings,
  _FakeProviderSetupClient? setup,
  VoidCallback? onOpenWebSearch,
  DictationCubit? dictation,
  Locale locale = const Locale('en'),
}) async {
  tester.view.physicalSize = const Size(1400, 2200);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  final commands = _FakeCommands(
    response: payload ?? _payload(page: _pageJson()),
    error: error,
    gate: gate,
  );
  final settingsClient = settings ?? _FakeSettings();
  await pumpTestApp(
    tester,
    locale: locale,
    dictationCubit: dictation,
    child: ProvidersPage(
      key: ValueKey('providers-page-${_pumpCounter++}'),
      device: _device,
      pageClient: ProviderPageClient(commands),
      settingsClient: settingsClient,
      providerSetupClient: setup,
      onOpenWebSearch: onOpenWebSearch,
    ),
  );
  await tester.pump();
  await tester.pump();
  await tester.pump();
  return (commands: commands, settings: settingsClient);
}

int _pumpCounter = 0;

void main() {
  double providerCardTop(WidgetTester tester) =>
      tester.getTopLeft(find.byKey(ModelsPageKeys.providersCard)).dy;

  testWidgets('shows title, selected-device caption and both sections in order', (
    tester,
  ) async {
    await _pumpPage(tester);
    final l10n = AppLocalizations.of(
      tester.element(find.byType(ProvidersPage)),
    )!;

    expect(find.text(l10n.providersTitle), findsOneWidget);
    expect(find.text(l10n.modelsAndProvidersCaption('Mac Desk')), findsOneWidget);
    expect(find.text(l10n.modelsSectionTasks), findsOneWidget);
    expect(find.text(l10n.modelsSectionProviders), findsOneWidget);

    final taskY = tester.getTopLeft(find.text(l10n.modelsSectionTasks)).dy;
    final addY = tester.getTopLeft(find.byKey(ModelsPageKeys.addProvider)).dy;
    final providersY = tester
        .getTopLeft(find.text(l10n.modelsSectionProviders))
        .dy;
    expect(taskY, lessThan(providersY));
    expect(providersY, lessThan(providerCardTop(tester)));
    expect(addY, lessThan(providerCardTop(tester)));
    expect(
      tester.getTopLeft(find.byKey(ModelsPageKeys.addProvider)).dx,
      greaterThanOrEqualTo(tester.getTopRight(find.text(l10n.modelsSectionProviders)).dx),
    );
  });

  testWidgets('task rows are ordered and realtime is apart from chat', (
    tester,
  ) async {
    await _pumpPage(tester);
    final l10n = AppLocalizations.of(tester.element(find.byType(ProvidersPage)))!;
    expect(find.byKey(ModelsPageKeys.taskRow('chat')), findsOneWidget);
    expect(find.byKey(ModelsPageKeys.taskRow('realtime')), findsOneWidget);
    expect(
      find.text(l10n.modelsFromProvider('kimi-k2.7-code', 'OpenCode Go')),
      findsOneWidget,
    );
    expect(find.text(l10n.modelsTaskRealtime), findsOneWidget);
    expect(
      tester.widget<Text>(find.byKey(ModelsPageKeys.taskValue('realtime'))).data,
      l10n.modelsNotReady,
    );
    expect(find.text(l10n.modelsTaskReadAloud), findsOneWidget);
    expect(find.text(l10n.modelsTaskImageGeneration), findsOneWidget);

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
      final y = tester
          .getTopLeft(find.byKey(ModelsPageKeys.taskRow(ability)))
          .dy;
      expect(y, greaterThan(previous), reason: '$ability order');
      previous = y;
    }
  });

  testWidgets('not-ready rows show not ready and no action buttons', (
    tester,
  ) async {
    await _pumpPage(tester);
    final l10n = AppLocalizations.of(tester.element(find.byType(ProvidersPage)))!;
    for (final ability in [
      'read_aloud',
      'image_generation',
      'realtime',
    ]) {
      expect(
        tester.widget<Text>(find.byKey(ModelsPageKeys.taskValue(ability))).data,
        l10n.modelsNotReady,
      );
      expect(find.byKey(ModelsPageKeys.taskAction(ability)), findsNothing);
      expect(find.byKey(ModelsPageKeys.taskPlace(ability)), findsNothing);
    }
    expect(
      find.byKey(ModelsPageKeys.taskValue('image_generation')),
      findsOneWidget,
    );
  });

  testWidgets('not-chosen tasks show not chosen yet with choose actions', (
    tester,
  ) async {
    await _pumpPage(
      tester,
      payload: _payload(
        page: _pageJson(chatChosen: false, transcriptionChosen: false),
      ),
    );
    final l10n = AppLocalizations.of(tester.element(find.byType(ProvidersPage)))!;
    expect(
      tester.widget<Text>(find.byKey(ModelsPageKeys.taskValue('chat'))).data,
      l10n.modelsNotChosenYet,
    );
    expect(
      tester.widget<Text>(find.byKey(ModelsPageKeys.taskValue('chat'))).data,
      isNot(l10n.modelsNotReady),
    );
    expect(find.byKey(ModelsPageKeys.taskAction('chat')), findsOneWidget);
    expect(find.text(l10n.modelsActionChoose), findsNWidgets(2));
    expect(find.byKey(ModelsPageKeys.taskPlace('chat')), findsNothing);
    expect(
      tester
          .widget<Text>(
            find.byKey(ModelsPageKeys.taskValue('transcription')),
          )
          .data,
      l10n.modelsNotChosenYet,
    );
    expect(
      find.byKey(ModelsPageKeys.taskAction('transcription')),
      findsOneWidget,
    );
  });

  testWidgets('decisions row appears only when used and never has an action', (
    tester,
  ) async {
    await _pumpPage(tester);
    expect(find.byKey(ModelsPageKeys.taskRow('decisions')), findsNothing);

    await _pumpPage(
      tester,
      payload: _payload(page: _pageJson(decisionsUsed: true)),
    );
    final l10n = AppLocalizations.of(tester.element(find.byType(ProvidersPage)))!;
    expect(find.byKey(ModelsPageKeys.taskRow('decisions')), findsOneWidget);
    expect(find.text(l10n.modelsTaskDecisions), findsOneWidget);
    expect(
      tester.widget<Text>(find.byKey(ModelsPageKeys.taskValue('decisions'))).data,
      l10n.modelsFromProvider('glm-5', 'OpenCode Go'),
    );
    expect(find.byKey(ModelsPageKeys.taskAction('decisions')), findsNothing);
  });

  testWidgets('place badges, states and ability chips render from the projection', (
    tester,
  ) async {
    await _pumpPage(tester);
    final l10n = AppLocalizations.of(tester.element(find.byType(ProvidersPage)))!;

    expect(find.byKey(ModelsPageKeys.taskPlace('chat')), findsOneWidget);
    expect(find.text(l10n.modelsPlaceCloud), findsWidgets);
    expect(find.byKey(ModelsPageKeys.taskPlace('transcription')), findsOneWidget);
    expect(find.text(l10n.modelsPlaceInsideSanad), findsWidgets);

    expect(find.byKey(ModelsPageKeys.providerRow('sanad')), findsOneWidget);
    expect(
      tester.widget<Text>(find.byKey(ModelsPageKeys.providerState('sanad'))).data,
      l10n.modelsInstalledCount(2),
    );
    expect(
      tester.widget<Text>(find.byKey(ModelsPageKeys.providerState('ollama'))).data,
      l10n.modelsStateOnDevice,
    );
    expect(
      tester.widget<Text>(find.byKey(ModelsPageKeys.providerState('go'))).data,
      l10n.modelsStateConnected,
    );
    expect(
      tester.widget<Text>(find.byKey(ModelsPageKeys.providerState('openai'))).data,
      l10n.modelsStateSignIn,
    );
    expect(find.byKey(ModelsPageKeys.providerPlace('ollama')), findsOneWidget);
    expect(find.text(l10n.modelsPlaceLocal), findsOneWidget);
    expect(find.text(l10n.modelsAbilityTranscription), findsWidgets);
    expect(find.text(l10n.modelsAbilitySpeech), findsWidgets);
    expect(find.text(l10n.modelsAbilityImages), findsWidgets);
    expect(find.text(l10n.modelsActionModels), findsOneWidget);
    expect(find.text(l10n.modelsActionManage), findsNWidgets(3));
    expect(find.text(l10n.modelsTaskRealtime), findsOneWidget);
  });

  testWidgets('unknown place and unknown ability are not rendered as claims', (
    tester,
  ) async {
    await _pumpPage(
      tester,
      payload: _payload(
        page: _pageJson(unknownPlaceProvider: 'mystery'),
      ),
    );
    expect(
      find.byKey(ModelsPageKeys.providerRow('mystery')),
      findsOneWidget,
    );
    expect(find.byKey(ModelsPageKeys.providerPlace('mystery')), findsNothing);
    expect(find.text('mystery_place'), findsNothing);
    expect(find.text('mystery_ability'), findsNothing);
    expect(
      tester.widget<Text>(find.byKey(ModelsPageKeys.providerState('mystery'))).data,
      AppLocalizations.of(tester.element(find.byType(ProvidersPage)))!.modelsNotReady,
    );
  });

  testWidgets('filter chips label and narrow the provider list without writes', (
    tester,
  ) async {
    final result = await _pumpPage(tester);
    final l10n = AppLocalizations.of(tester.element(find.byType(ProvidersPage)))!;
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
    expect(find.byKey(ModelsPageKeys.filter('all')), findsOneWidget);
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
    expect(find.byKey(ModelsPageKeys.providerRow('sanad')), findsNothing);

    await tester.tap(find.byKey(ModelsPageKeys.filter('all')));
    await tester.pump();
    expect(find.byKey(ModelsPageKeys.providerRow('sanad')), findsOneWidget);
    expect(find.byKey(ModelsPageKeys.providerRow('ollama')), findsOneWidget);
    expect(find.byKey(ModelsPageKeys.providerRow('go')), findsOneWidget);
    expect(find.byKey(ModelsPageKeys.providerRow('openai')), findsOneWidget);

    expect(result.commands.commands, ['provider.instances.list']);
    expect(result.settings.updates, isEmpty);
  });

  testWidgets('older Agent answer renders chat-only from old instances', (
    tester,
  ) async {
    final payload = _payload(page: null, instances: _oldInstanceJsons());
    final result = await _pumpPage(tester, payload: payload);
    final l10n = AppLocalizations.of(tester.element(find.byType(ProvidersPage)))!;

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
    expect(find.text(l10n.modelsAbilityChat), findsWidgets);
    expect(find.byKey(ModelsPageKeys.filter('all')), findsOneWidget);
    expect(find.byKey(ModelsPageKeys.filter('chat')), findsOneWidget);
    expect(find.byKey(ModelsPageKeys.filter('transcription')), findsNothing);
    expect(find.byKey(ModelsPageKeys.filter('image_generation')), findsNothing);
    expect(find.byKey(ModelsPageKeys.addProvider), findsOneWidget);
    expect(result.commands.commands, ['provider.instances.list']);
  });

  testWidgets('older Agent without instances still shows chat Choose', (
    tester,
  ) async {
    await _pumpPage(
      tester,
      payload: _payload(page: null, instances: const []),
    );
    final l10n = AppLocalizations.of(tester.element(find.byType(ProvidersPage)))!;
    expect(find.byKey(ModelsPageKeys.taskRow('chat')), findsOneWidget);
    expect(
      tester.widget<Text>(find.byKey(ModelsPageKeys.taskValue('chat'))).data,
      l10n.modelsNotChosenYet,
    );
    expect(find.byKey(ModelsPageKeys.taskAction('chat')), findsOneWidget);
    expect(find.byKey(ModelsPageKeys.providerRow('sanad')), findsNothing);
  });

  testWidgets('loading shows title, caption and indicator only', (tester) async {
    final gate = Completer<Map<String, dynamic>>();
    addTearDown(() {
      if (!gate.isCompleted) gate.complete(_payload(page: _pageJson()));
    });
    await _pumpPage(tester, gate: gate);
    final l10n = AppLocalizations.of(tester.element(find.byType(ProvidersPage)))!;
    expect(find.text(l10n.providersTitle), findsOneWidget);
    expect(find.text(l10n.modelsAndProvidersCaption('Mac Desk')), findsOneWidget);
    expect(find.byKey(ModelsPageKeys.loading), findsOneWidget);
    expect(find.byKey(ModelsPageKeys.taskRow('chat')), findsNothing);
    expect(find.byKey(ModelsPageKeys.addProvider), findsNothing);
    expect(find.byKey(ModelsPageKeys.filter('all')), findsNothing);
  });

  testWidgets('offline shows notice and Retry, which reloads', (tester) async {
    final commands = _FakeCommands(error: StateError('offline'));
    final settings = _FakeSettings();
    tester.view.physicalSize = const Size(1400, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await pumpTestApp(
      tester,
      child: ProvidersPage(
        device: _device,
        pageClient: ProviderPageClient(commands),
        settingsClient: settings,
      ),
    );
    await tester.pump();
    await tester.pump();
    final l10n = AppLocalizations.of(tester.element(find.byType(ProvidersPage)))!;
    expect(find.text(l10n.modelsAndProvidersCaption('Mac Desk')), findsOneWidget);
    expect(find.byKey(ModelsPageKeys.offline), findsOneWidget);
    expect(find.byKey(ModelsPageKeys.retry), findsOneWidget);
    expect(find.byKey(ModelsPageKeys.taskRow('chat')), findsNothing);
    expect(find.byKey(ModelsPageKeys.addProvider), findsNothing);

    commands.error = null;
    commands.response = _payload(page: _pageJson());
    await tester.tap(find.byKey(ModelsPageKeys.retry));
    await tester.pump();
    await tester.pump();
    await tester.pump();
    expect(find.byKey(ModelsPageKeys.offline), findsNothing);
    expect(find.byKey(ModelsPageKeys.taskRow('chat')), findsOneWidget);
    expect(commands.commands, ['provider.instances.list', 'provider.instances.list']);
  });

  testWidgets('opening the page and its controls writes nothing', (tester) async {
    var searchOpened = 0;
    final result = await _pumpPage(
      tester,
      onOpenWebSearch: () => searchOpened++,
    );
    await tester.tap(find.byKey(ModelsPageKeys.filter('chat')));
    await tester.pump();
    await tester.tap(find.byKey(ModelsPageKeys.taskAction('search')));
    await tester.pump();
    expect(searchOpened, 1);
    expect(result.commands.commands, ['provider.instances.list']);
    expect(result.commands.payloads.every((p) => !p.containsKey('changes')), isTrue);
    expect(result.settings.updates, isEmpty);
  });

  testWidgets('search row shows today provider and Change opens Web Search', (
    tester,
  ) async {
    var opened = 0;
    await _pumpPage(
      tester,
      payload: _payload(page: _pageJson(searchProvider: 'ddg')),
      onOpenWebSearch: () => opened++,
    );
    final l10n = AppLocalizations.of(tester.element(find.byType(ProvidersPage)))!;
    expect(
      tester.widget<Text>(find.byKey(ModelsPageKeys.taskValue('search'))).data,
      l10n.modelsSearchReadyNoKey('DuckDuckGo'),
    );
    await tester.tap(find.byKey(ModelsPageKeys.taskAction('search')));
    await tester.pump();
    expect(opened, 1);

    await _pumpPage(
      tester,
      payload: _payload(
        page: _pageJson(searchProvider: 'serper', searchHasKey: true),
      ),
    );
    final l10n2 = AppLocalizations.of(
      tester.element(find.byType(ProvidersPage)),
    )!;
    expect(
      tester.widget<Text>(find.byKey(ModelsPageKeys.taskValue('search'))).data,
      l10n2.modelsSearchReadyWithKey('Serper'),
    );
    await _pumpPage(
      tester,
      payload: _payload(
        page: _pageJson(searchProvider: 'serper', searchHasKey: false),
      ),
    );
    expect(
      tester.widget<Text>(find.byKey(ModelsPageKeys.taskValue('search'))).data,
      l10n2.modelsSearchNeedsKey('Serper'),
    );
  });

  testWidgets('unknown search provider says not ready with no button', (
    tester,
  ) async {
    await _pumpPage(
      tester,
      payload: _payload(page: _pageJson(searchUnknown: true)),
    );
    final l10n = AppLocalizations.of(tester.element(find.byType(ProvidersPage)))!;
    expect(
      tester.widget<Text>(find.byKey(ModelsPageKeys.taskValue('search'))).data,
      l10n.modelsNotReady,
    );
    expect(find.byKey(ModelsPageKeys.taskAction('search')), findsNothing);
  });

  testWidgets('Sanad Models and transcription Change open the dictation sheet', (
    tester,
  ) async {
    final transport = _Transport();
    final dictation = DictationCubit(
      resolver: _Resolver(transport),
      capture: _Capture(),
      sessionIdFactory: () => 's1',
    );
    addTearDown(() async {
      await dictation.close();
      await transport.controller.close();
    });
    await _pumpPage(tester, dictation: dictation);
    await tester.tap(find.byKey(ModelsPageKeys.taskAction('transcription')));
    await tester.pump();
    await tester.pump();
    expect(find.byType(DictationModelSheet), findsOneWidget);
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('chat Change opens instances list and closes', (
    tester,
  ) async {
    final setup = _FakeProviderSetupClient(
      templates: _templates(),
      instances: _instanceJsons(),
    );
    await _pumpPage(tester, setup: setup);
    await tester.tap(find.byKey(ModelsPageKeys.taskAction('chat')));
    await tester.pump();
    await tester.pump();
    expect(find.byKey(const Key('models_provider_flow_dialog')), findsOneWidget);
    expect(find.byType(ProviderInstancesListView), findsOneWidget);
    await tester.tap(find.byKey(const Key('models_provider_flow_close')));
    await tester.pump();
    await tester.pump();
    expect(find.byKey(const Key('models_provider_flow_dialog')), findsNothing);
  });

  testWidgets('Add provider opens the picker even when instances exist', (
    tester,
  ) async {
    final setup = _FakeProviderSetupClient(
      templates: _templates(),
      instances: _instanceJsons(),
    );
    await _pumpPage(tester, setup: setup);
    await tester.tap(find.byKey(ModelsPageKeys.addProvider));
    await tester.pump();
    await tester.pump();
    expect(find.byType(ProviderPickerView), findsOneWidget);
    expect(find.byKey(const Key('provider_card_item_opencode-go')), findsOneWidget);
  });

  testWidgets('Manage opens the existing editor for that instance', (
    tester,
  ) async {
    final setup = _FakeProviderSetupClient(
      templates: _templates(),
      instances: _instanceJsons(),
    );
    await _pumpPage(tester, setup: setup);
    await tester.tap(find.byKey(ModelsPageKeys.providerAction('go')));
    await tester.pump();
    await tester.pump();
    expect(find.byType(ProviderInstanceFormView), findsOneWidget);
    expect(find.byKey(const Key('models_provider_flow_dialog')), findsOneWidget);
  });

  testWidgets('Sanad Models action opens the existing dictation sheet', (
    tester,
  ) async {
    final transport = _Transport();
    final dictation = DictationCubit(
      resolver: _Resolver(transport),
      capture: _Capture(),
      sessionIdFactory: () => 's1',
    );
    addTearDown(() async {
      await dictation.close();
      await transport.controller.close();
    });
    await _pumpPage(tester, dictation: dictation);
    await tester.tap(find.byKey(ModelsPageKeys.providerAction('sanad')));
    await tester.pump();
    await tester.pump();
    expect(find.byType(DictationModelSheet), findsOneWidget);
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('Choose opens the picker when no instances exist', (
    tester,
  ) async {
    final setup = _FakeProviderSetupClient(
      templates: _templates(),
      instances: const [],
    );
    await _pumpPage(
      tester,
      payload: _payload(page: _pageJson(chatChosen: false)),
      setup: setup,
    );
    await tester.tap(find.byKey(ModelsPageKeys.taskAction('chat')));
    await tester.pump();
    await tester.pump();
    expect(find.byType(ProviderPickerView), findsOneWidget);
  });

  testWidgets('auto failover switch is preserved and only writes when toggled', (
    tester,
  ) async {
    final settings = _FakeSettings(failover: true);
    final result = await _pumpPage(tester, settings: settings);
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

  testWidgets('chat off renders chat not chosen and provider not connected', (
    tester,
  ) async {
    await _pumpPage(
      tester,
      payload: _payload(page: _pageJson(chatOff: true, chatChosen: false)),
    );
    final l10n = AppLocalizations.of(tester.element(find.byType(ProvidersPage)))!;
    expect(
      tester.widget<Text>(find.byKey(ModelsPageKeys.taskValue('chat'))).data,
      l10n.modelsNotChosenYet,
    );
    expect(
      tester.widget<Text>(find.byKey(ModelsPageKeys.providerState('go'))).data,
      l10n.modelsStateNotConnected,
    );
  });

  testWidgets('Arabic locale renders the page copy in RTL', (tester) async {
    await _pumpPage(tester, locale: const Locale('ar'));
    final context = tester.element(find.byType(ProvidersPage));
    final l10n = AppLocalizations.of(context)!;
    expect(Directionality.of(context), TextDirection.rtl);
    expect(find.text(l10n.providersTitle), findsOneWidget);
    expect(find.text(l10n.modelsAndProvidersCaption('Mac Desk')), findsOneWidget);
    expect(find.text(l10n.modelsSectionTasks), findsOneWidget);
    expect(find.text(l10n.modelsSectionProviders), findsOneWidget);
    expect(find.text(l10n.modelsTaskTranscription), findsOneWidget);
    expect(find.text(l10n.modelsPlaceInsideSanad), findsWidgets);
    expect(find.byKey(ModelsPageKeys.addProvider), findsOneWidget);
    expect(
      tester.getTopLeft(find.byKey(ModelsPageKeys.addProvider)).dx,
      lessThan(tester.getTopLeft(find.text(l10n.modelsSectionProviders)).dx),
    );
  });
}

List<ProviderTemplateDto> _templates() => const [
  ProviderTemplateDto(
    name: 'opencode-go',
    displayName: 'OpenCode Go',
    description: 'Cloud models',
    defaultBaseUrl: 'https://opencode.ai/zen/v1',
    authType: 'api_key',
    authFlow: 'api_key',
    apiMode: 'chat_completions',
    supportsModelFetch: true,
    disconnectable: true,
    fallbackModels: ['kimi-k2.7-code'],
    aliases: ['opencode'],
  ),
  ProviderTemplateDto(
    name: 'ollama',
    displayName: 'Ollama',
    description: 'Local models',
    defaultBaseUrl: 'http://localhost:11434/v1',
    authType: 'none',
    authFlow: 'none',
    apiMode: 'chat_completions',
    supportsModelFetch: true,
    disconnectable: true,
    fallbackModels: ['llama3'],
    aliases: [],
    apiKeyRequirement: 'optional',
  ),
];
