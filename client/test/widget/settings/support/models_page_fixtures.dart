import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/devices/data/device_command_client.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/dictation/domain/dictation_audio_capture.dart';
import 'package:sanad_client/features/dictation/domain/dictation_transport.dart';
import 'package:sanad_client/features/dictation/domain/dictation_transport_resolver.dart';
import 'package:sanad_client/features/dictation/presentation/bloc/dictation_cubit.dart';
import 'package:sanad_client/features/provider_setup/data/models/model_cache_snapshot_dto.dart';
import 'package:sanad_client/features/provider_setup/data/models/provider_instance_dto.dart';
import 'package:sanad_client/features/provider_setup/data/models/provider_readiness_dto.dart';
import 'package:sanad_client/features/provider_setup/data/models/provider_template_dto.dart';
import 'package:sanad_client/features/provider_setup/data/models/provider_usage_dto.dart';
import 'package:sanad_client/features/provider_setup/data/provider_setup_client.dart';
import 'package:sanad_client/features/provider_setup/presentation/bloc/provider_usage_cubit.dart';
import 'package:sanad_client/features/settings/data/device_settings_client.dart';
import 'package:sanad_client/features/settings/data/provider_page_client.dart';
import 'package:sanad_client/features/settings/presentation/widgets/settings_pages/providers_page.dart';

import '../../../helpers/pump_app.dart';

final modelsPageDevice = DeviceConfig(
  id: 'dev-1',
  name: 'Mac Desk',
  hardwareId: 'hw-1',
  isOnline: true,
);

class FakeModelsCommands extends Fake implements DeviceCommandClient {
  FakeModelsCommands({this.response, this.error, this.gate});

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

class FakeModelsSettings extends Fake implements DeviceSettingsClient {
  FakeModelsSettings({
    bool failover = true,
    bool managedExternally = false,
    String webSearchProvider = 'ddg',
    bool serperConfigured = false,
    bool webSearchProviderManagedExternally = false,
    bool serperKeyManagedExternally = false,
  }) : snapshot = _snapshot(
         failover: failover,
         managed: managedExternally,
         webSearchProvider: webSearchProvider,
         serperConfigured: serperConfigured,
         webSearchProviderManagedExternally: webSearchProviderManagedExternally,
         serperKeyManagedExternally: serperKeyManagedExternally,
       );

  DeviceSettingsSnapshot snapshot;
  DeviceSettingsSnapshot? _cached;
  bool failLoad = false;
  Object? updateError;
  Completer<DeviceSettingsSnapshot>? gate;
  Completer<DeviceSettingsSnapshot>? updateGate;
  final List<Map<String, dynamic>> updates = [];

  static DeviceSettingsSnapshot _snapshot({
    required bool failover,
    required bool managed,
    required String webSearchProvider,
    required bool serperConfigured,
    required bool webSearchProviderManagedExternally,
    required bool serperKeyManagedExternally,
  }) => DeviceSettingsSnapshot(
    cloudConnection: const ManagedToggleSetting(
      enabled: true,
      managedExternally: false,
    ),
    computerUse: const ManagedToggleSetting(
      enabled: false,
      managedExternally: false,
    ),
    computerUsePermissionsGranted: true,
    webSearchProvider: webSearchProvider,
    serperConfigured: serperConfigured,
    webSearchProviderManagedExternally: webSearchProviderManagedExternally,
    serperKeyManagedExternally: serperKeyManagedExternally,
    providerAutoFailover: ManagedToggleSetting(
      enabled: failover,
      managedExternally: managed,
    ),
  );

  DeviceSettingsSnapshot _copy({
    bool? failover,
    String? webSearchProvider,
    bool? serperConfigured,
  }) => _snapshot(
    failover: failover ?? snapshot.providerAutoFailover.enabled,
    managed: snapshot.providerAutoFailover.managedExternally,
    webSearchProvider: webSearchProvider ?? snapshot.webSearchProvider,
    serperConfigured: serperConfigured ?? snapshot.serperConfigured,
    webSearchProviderManagedExternally: snapshot.webSearchProviderManagedExternally,
    serperKeyManagedExternally: snapshot.serperKeyManagedExternally,
  );

  @override
  DeviceSettingsSnapshot? cachedSnapshotFor(DeviceConfig device) => _cached;

  @override
  Future<DeviceSettingsSnapshot> load(DeviceConfig device) async {
    if (gate != null) {
      final result = await gate!.future;
      return _cached = result;
    }
    if (failLoad) throw StateError('offline');
    return _cached = snapshot;
  }

  @override
  Future<DeviceSettingsSnapshot> update(
    DeviceConfig device,
    Map<String, dynamic> changes,
  ) async {
    updates.add(Map<String, dynamic>.from(changes));
    if (updateGate != null) return updateGate!.future;
    if (updateError != null) throw updateError!;
    final enabled = changes['provider_auto_failover_enabled'];
    if (enabled is bool) {
      snapshot = _copy(failover: enabled);
    }
    final provider = changes['web_search_provider'];
    if (provider is String) {
      snapshot = _copy(webSearchProvider: provider);
    }
    final key = changes['serper_api_key'];
    if (key is String && key.trim().isNotEmpty) {
      snapshot = _copy(serperConfigured: true);
    }
    return _cached = snapshot;
  }
}

class FakeProviderSetup extends ProviderSetupClient {
  FakeProviderSetup({
    required this.instances,
    this.templates = const [],
    this.snapshot,
    this.snapshotGate,
    this.snapshotError,
    this.chatDefaultGate,
    this.chatDefaultError,
  });

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError('${invocation.memberName}');

  final List<Map<String, dynamic>> instances;
  final List<ProviderTemplateDto> templates;
  final List<String?> templateAgentIds = [];
  final List<String?> instanceAgentIds = [];
  ModelCacheSnapshotDto? snapshot;
  Completer<ModelCacheSnapshotDto>? snapshotGate;
  Object? snapshotError;
  Completer<void>? chatDefaultGate;
  Object? chatDefaultError;
  final List<({String providerInstanceId, String? defaultModel})> chatDefaults = [];
  final List<String> refreshed = [];

  @override
  Future<List<ProviderTemplateDto>> listTemplates({DeviceConfig? agent}) async {
    templateAgentIds.add(agent?.id);
    return templates;
  }

  @override
  Future<List<ProviderInstanceDto>> listInstances({DeviceConfig? agent}) async {
    instanceAgentIds.add(agent?.id);
    return instances.map(ProviderInstanceDto.fromJson).toList();
  }

  @override
  Future<ModelCacheSnapshotDto> modelSnapshot({DeviceConfig? agent}) async {
    if (snapshotGate != null) return snapshotGate!.future;
    if (snapshotError != null) throw snapshotError!;
    return snapshot ?? const ModelCacheSnapshotDto(instances: [], recent: []);
  }

  @override
  Future<void> modelRefresh({
    required String providerInstanceId,
    bool manual = false,
    DeviceConfig? agent,
  }) async {
    refreshed.add(providerInstanceId);
  }

  @override
  Future<List<RecentModelDto>> modelRecentList({DeviceConfig? agent}) async => const [];

  @override
  Future<void> setChatDefault({
    required String providerInstanceId,
    String? defaultModel,
    DeviceConfig? agent,
  }) async {
    chatDefaults.add((
      providerInstanceId: providerInstanceId,
      defaultModel: defaultModel,
    ));
    if (chatDefaultGate != null) await chatDefaultGate!.future;
    if (chatDefaultError != null) throw chatDefaultError!;
  }

  @override
  Future<ProviderReadinessDto> runtimeCheck({DeviceConfig? agent}) async => const ProviderReadinessDto(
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

class FakeDictationTransport implements DictationTransport {
  StreamController<Map<String, dynamic>> controller = StreamController<Map<String, dynamic>>.broadcast();

  /// The transport the resolver hands out on the next resolve (a later
  /// connection), instead of this one.
  FakeDictationTransport? nextOnResolve;
  final List<String> commands = [];
  final List<Map<String, dynamic>> commandPayloads = [];
  bool isOpenNow = true;

  @override
  Stream<Map<String, dynamic>> get events => controller.stream;

  @override
  bool get isOpen => isOpenNow;

  @override
  void sendCommand(String event, [Map<String, dynamic> payload = const {}]) {
    commands.add(event);
    commandPayloads.add(Map<String, dynamic>.from(payload));
  }

  @override
  void sendAudio(List<int> pcm16) {}

  @override
  Future<void> close() async {}
}

class _FakeResolver implements DictationTransportResolver {
  _FakeResolver(this.transport);
  final FakeDictationTransport transport;

  @override
  Future<DictationTransport> resolve({
    required DeviceConfig device,
    required String sessionId,
  }) async {
    final next = transport.nextOnResolve;
    if (next == null) return transport;
    transport.nextOnResolve = null;
    return next;
  }
}

class _FakeCapture implements DictationCapture {
  @override
  Future<bool> hasPermission() async => true;

  @override
  Future<Stream<List<int>>> start() async => const Stream.empty();

  @override
  Future<void> stop() async {}

  @override
  Future<void> dispose() async {}
}

({DictationCubit cubit, FakeDictationTransport transport}) modelsDictation() {
  final transport = FakeDictationTransport();
  final cubit = DictationCubit(
    resolver: _FakeResolver(transport),
    capture: _FakeCapture(),
    sessionIdFactory: () => 's1',
  );
  addTearDown(() async {
    await cubit.close();
    await transport.controller.close();
  });
  return (cubit: cubit, transport: transport);
}

Map<String, dynamic> providerJson({
  required String id,
  required String name,
  required String place,
  required String state,
  String templateId = 'opencode-go',
  int installedModels = 0,
  bool chatEnabled = true,
  String? accountLabel,
  String? defaultModel,
  bool isDefault = false,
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
  if (accountLabel != null) 'account_label': accountLabel,
  if (defaultModel != null) 'default_model': defaultModel,
  if (isDefault) 'is_default': true,
  'abilities':
      abilities ??
      [
        {'ability': 'chat', 'enabled': chatEnabled, 'executable': true},
      ],
};

Map<String, dynamic> pageJson({
  bool chatOff = false,
  bool chatChosen = true,
  String chatModel = 'kimi-k2.7-code',
  bool transcriptionChosen = true,
  String? transcriptionNotReadyReason,
  bool decisionsUsed = false,
  bool decisionsNotReady = false,
  String searchProvider = 'ddg',
  String searchProviderName = 'Serper',
  bool searchHasKey = false,
  bool searchUnknown = false,
  String? unknownPlaceProvider,
  Map<String, dynamic>? imageTask,
  Map<String, dynamic>? readAloudTask,
  bool sanadReadAloudAbility = true,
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
        'model': chatModel,
      },
    if (transcriptionNotReadyReason != null)
      {
        'ability': 'transcription',
        'state': 'not_ready',
        'executable': false,
        'reason': transcriptionNotReadyReason,
      }
    else if (transcriptionChosen)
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
    readAloudTask ??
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
        'provider_name': searchProvider == 'serper' ? searchProviderName : 'DuckDuckGo',
        'search_provider': searchProvider,
        'has_key': searchHasKey,
        'place': 'cloud',
      },
    imageTask ??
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
    providerJson(
      id: 'sanad',
      kind: 'built_in',
      name: 'Sanad',
      templateId: '',
      place: 'inside_sanad',
      state: 'ready',
      installedModels: transcriptionChosen ? 2 : 0,
      abilities: [
        const {'ability': 'transcription', 'enabled': true, 'executable': true},
        if (sanadReadAloudAbility) const {'ability': 'read_aloud', 'enabled': true, 'executable': true},
      ],
    ),
    providerJson(
      id: 'ollama',
      name: 'Ollama',
      templateId: 'ollama',
      place: 'local',
      state: 'ready',
    ),
    providerJson(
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
    providerJson(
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
      providerJson(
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

Map<String, dynamic> modelsPayload({
  Map<String, dynamic>? page,
  List<Map<String, dynamic>>? instances,
}) => {
  'instances': instances ?? instanceJsons(),
  if (page != null) 'page': page,
};

List<Map<String, dynamic>> instanceJsons() => [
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

List<Map<String, dynamic>> oldInstanceJsons() => [
  {
    ...instanceJsons().first,
    'abilities': [
      {'ability': 'chat', 'enabled': true, 'executable': true},
    ],
  },
];

List<ProviderTemplateDto> providerTemplates() => const [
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

int _pumpCounter = 0;

Future<({FakeModelsCommands commands, FakeModelsSettings settings})> pumpModelsPage(
  WidgetTester tester, {
  Map<String, dynamic>? payload,
  Object? error,
  Completer<Map<String, dynamic>>? gate,
  FakeModelsSettings? settings,
  FakeProviderSetup? setup,
  DictationCubit? dictation,
  Locale locale = const Locale('en'),
  Size size = const Size(1400, 2200),
  bool settle = true,
  ThemeData? theme,
  ProviderUsageCubit? usageCubit,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  final commands = FakeModelsCommands(
    response: payload ?? modelsPayload(page: pageJson()),
    error: error,
    gate: gate,
  );
  final settingsClient = settings ?? FakeModelsSettings();
  await pumpTestApp(
    tester,
    locale: locale,
    theme: theme,
    dictationCubit: dictation,
    child: ProvidersPage(
      key: ValueKey('providers-page-${_pumpCounter++}'),
      device: modelsPageDevice,
      pageClient: ProviderPageClient(commands),
      settingsClient: settingsClient,
      providerSetupClient: setup,
      usageCubit: usageCubit,
    ),
  );
  if (settle) {
    await tester.pump();
    await tester.pump();
    await tester.pump();
  }
  return (commands: commands, settings: settingsClient);
}
