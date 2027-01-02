import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/core/theme/app_themes.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/provider_setup/data/models/auth_session_dto.dart';
import 'package:sanad_client/features/provider_setup/data/models/credential_summary_dto.dart';
import 'package:sanad_client/features/provider_setup/data/models/model_cache_snapshot_dto.dart';
import 'package:sanad_client/features/provider_setup/data/models/model_options_dto.dart';
import 'package:sanad_client/features/provider_setup/data/models/provider_ability_state_dto.dart';
import 'package:sanad_client/features/provider_setup/data/models/provider_instance_dto.dart';
import 'package:sanad_client/features/provider_setup/data/models/provider_readiness_dto.dart';
import 'package:sanad_client/features/provider_setup/data/models/provider_template_dto.dart';
import 'package:sanad_client/features/provider_setup/data/provider_setup_client.dart';
import 'package:sanad_client/features/provider_setup/presentation/bloc/provider_setup_cubit.dart';
import 'package:sanad_client/features/provider_setup/presentation/widgets/add_provider/add_provider_flow.dart';
import 'package:sanad_client/features/provider_setup/presentation/widgets/add_provider/add_provider_widgets.dart';
import 'package:sanad_client/shared/widgets/glass_backdrop_filter.dart';
import 'package:sanad_client/shared/widgets/picker/picker.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';
import 'package:sanad_client/core/di/injection.dart';
import 'package:sanad_client/features/auth/presentation/bloc/auth_cubit.dart';
import 'package:sanad_client/features/auth/presentation/bloc/auth_state.dart';
import 'package:sanad_client/features/devices/data/device_connection_coordinator.dart';
import 'package:sanad_client/features/devices/domain/models/gateway_connection_status.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_cubit.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_state.dart';
import 'package:sanad_client/features/devices/presentation/bloc/gateway_connection_cubit.dart';
import 'package:sanad_client/features/devices/presentation/screens/onboarding_setup_screen.dart';
import 'package:sanad_client/features/home/presentation/widgets/provider_setup_gate.dart';
import 'package:sanad_client/features/settings/data/models/provider_page_dto.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:toastification/toastification.dart';

class _AddFakeClient extends ProviderSetupClient {
  _AddFakeClient({
    List<ProviderTemplateDto>? templates,
    List<ProviderInstanceDto>? instances,
  }) : templates = templates ?? _templates(),
       instances = List.of(instances ?? const []);

  List<ProviderTemplateDto> templates;
  final List<ProviderInstanceDto> instances;
  final List<Map<String, Object?>> createCalls = [];
  final List<Map<String, Object?>> updateCalls = [];
  final List<String> credentialCalls = [];
  final Map<String, String> secrets = {};
  final List<String> removedIds = [];
  final List<String> setDefaultIds = [];
  final List<String> authStartTemplateIds = [];
  final List<String> authCancelSessions = [];

  /// Task 1282 first-start hosts: readiness follows the fake's default
  /// chat instance, so Done (or Use) is what turns it ready.
  bool runtimeReadyFromInstances = false;
  int runtimeCheckFailuresRemaining = 0;
  Object? templatesError;
  Completer<void>? templatesGate;
  Completer<void>? instancesGate;
  Object? instancesError;
  int templatesCalls = 0;
  int instancesCalls = 0;
  Completer<void>? createGate;
  Completer<void>? testGate;
  Completer<void>? authStartGate;
  Completer<void>? setDefaultGate;
  bool setDefaultFails = false;
  Completer<void>? credentialGate;
  bool credentialFails = false;
  final List<String> credentialWriteReturns = [];
  Object? removeError;
  Completer<void>? firstRemoveGate;
  final List<String> renameCalls = [];
  final List<String> modelRefreshCalls = [];
  bool refuseKey = false;
  bool modelListUnavailable = false;
  // Review 1281: scripted non-definitive key-check failure (real Agent wire
  // shape) and a call counter for retry assertions.
  Map<String, dynamic>? testFailure;
  int testCalls = 0;
  Completer<void>? modelRefreshGate;
  AuthPollStatus authPollStatus = AuthPollStatus.pending;
  int _nextId = 1;
  int _session = 0;

  @override
  Future<ProviderReadinessDto> setupStatus({DeviceConfig? agent}) async =>
      const ProviderReadinessDto(hasProvider: false, runtimeReady: false);

  @override
  Future<ProviderReadinessDto> runtimeCheck({DeviceConfig? agent}) async {
    if (runtimeCheckFailuresRemaining > 0) {
      runtimeCheckFailuresRemaining--;
      throw StateError('connection dropped');
    }
    if (!runtimeReadyFromInstances) {
      return const ProviderReadinessDto(hasProvider: false, runtimeReady: false);
    }
    final ready = instances.where((i) => i.isDefault && i.status == 'ready' && i.chatEnabled).firstOrNull;
    return ProviderReadinessDto(
      hasProvider: instances.isNotEmpty,
      runtimeReady: ready != null,
      activeProvider: ready?.id,
      activeModel: ready?.defaultModel,
    );
  }

  @override
  Future<List<ProviderTemplateDto>> listTemplates({DeviceConfig? agent}) async {
    templatesCalls++;
    final gate = templatesGate;
    if (gate != null) await gate.future;
    if (templatesError case final error?) throw error;
    return templates;
  }

  @override
  Future<List<ProviderInstanceDto>> listInstances({DeviceConfig? agent}) async {
    instancesCalls++;
    final gate = instancesGate;
    if (gate != null) await gate.future;
    if (instancesError case final error?) throw error;
    return List.of(instances);
  }

  @override
  Future<ProviderInstanceDto> createInstance({
    required String templateId,
    required String displayName,
    required String authMethod,
    String? protocol,
    String? baseUrl,
    String? defaultModel,
    int? requestsPerMinute,
    bool? allowAutoFailover,
    bool isDefault = false,
    Map<String, bool>? abilities,
    DeviceConfig? agent,
  }) async {
    final gate = createGate;
    if (gate != null) await gate.future;
    createCalls.add({
      'templateId': templateId,
      'displayName': displayName,
      'authMethod': authMethod,
      'protocol': protocol,
      'baseUrl': baseUrl,
      'defaultModel': defaultModel,
      'isDefault': isDefault,
      'abilities': abilities,
    });
    final id = 'inst-${_nextId++}';
    if (isDefault) {
      for (var i = 0; i < instances.length; i++) {
        if (instances[i].isDefault) {
          instances[i] = _copy(instances[i], isDefault: false);
        }
      }
    }
    final instance = ProviderInstanceDto(
      id: id,
      templateId: templateId,
      displayName: displayName,
      protocol: protocol ?? 'openai_compatible',
      authMethod: authMethod,
      baseUrl: baseUrl,
      defaultModel: defaultModel,
      status: 'ready',
      isDefault: isDefault,
      configRevision: 1,
      credentialRevision: 1,
      allowAutoFailover: allowAutoFailover ?? true,
      abilities: abilities != null
          ? [
              for (final entry in abilities.entries)
                ProviderAbilityStateDto(
                  ability: entry.key,
                  enabled: entry.value,
                  executable: true,
                  wire: 'chat_completions',
                ),
            ]
          : [
              for (final declared
                  in templates.where((t) => t.name == templateId).firstOrNull?.abilities ??
                      const <ProviderAbilityDeclarationDto>[])
                ProviderAbilityStateDto(
                  ability: declared.ability,
                  enabled: true,
                  executable: declared.executable,
                  wire: declared.wire,
                ),
            ],
    );
    instances.add(instance);
    return instance;
  }

  @override
  Future<ProviderInstanceDto> updateInstance({
    required String providerInstanceId,
    String? displayName,
    String? defaultModel,
    String? baseUrl,
    String? protocol,
    int? requestsPerMinute,
    bool? allowAutoFailover,
    Map<String, bool>? abilities,
    DeviceConfig? agent,
  }) async {
    updateCalls.add({
      'instance': providerInstanceId,
      'displayName': displayName,
      'defaultModel': defaultModel,
      'baseUrl': baseUrl,
      'protocol': protocol,
      'abilities': abilities,
    });
    final index = instances.indexWhere((i) => i.id == providerInstanceId);
    if (index == -1) throw StateError('missing instance $providerInstanceId');
    final updated = _copy(
      instances[index],
      displayName: displayName,
      defaultModel: defaultModel,
    );
    instances[index] = updated;
    return updated;
  }

  @override
  Future<ProviderInstanceDto> renameInstance({
    required String providerInstanceId,
    required String displayName,
    DeviceConfig? agent,
  }) async {
    renameCalls.add('$providerInstanceId:$displayName');
    final index = instances.indexWhere((i) => i.id == providerInstanceId);
    final updated = _copy(instances[index], displayName: displayName);
    instances[index] = updated;
    return updated;
  }

  @override
  Future<void> removeInstance({
    required String providerInstanceId,
    DeviceConfig? agent,
  }) async {
    removedIds.add(providerInstanceId);
    final gate = firstRemoveGate;
    if (removedIds.length == 1 && gate != null) await gate.future;
    if (removeError case final error?) throw error;
    secrets.remove(providerInstanceId);
    instances.removeWhere((i) => i.id == providerInstanceId);
  }

  @override
  Future<void> setInstanceDefault({
    required String providerInstanceId,
    DeviceConfig? agent,
  }) async {
    setDefaultIds.add(providerInstanceId);
    final gate = setDefaultGate;
    if (gate != null) await gate.future;
    if (setDefaultFails) throw StateError('set default failed');
    for (var i = 0; i < instances.length; i++) {
      instances[i] = _copy(
        instances[i],
        isDefault: instances[i].id == providerInstanceId,
      );
    }
  }

  @override
  Future<Map<String, dynamic>> testInstanceConnection({
    required String providerInstanceId,
    DeviceConfig? agent,
    bool probe = true,
  }) async {
    testCalls++;
    final gate = testGate;
    if (gate != null) await gate.future;
    final failure = testFailure;
    if (failure != null) {
      return {'success': false, 'models_count': 0, 'failure': failure};
    }
    if (refuseKey) {
      return const {
        'success': false,
        'models_count': 0,
        'failure': {
          'kind': 'auth',
          'status_code': 401,
          'definitive': true,
        },
      };
    }
    return const {'success': true, 'models_count': 2, 'probe_state': 'skipped'};
  }

  @override
  Future<CredentialSummaryDto> updateCredential({
    required String providerInstanceId,
    required String action,
    String? apiKey,
    DeviceConfig? agent,
  }) async {
    credentialCalls.add('$providerInstanceId:$action:${apiKey ?? ''}');
    final gate = credentialGate;
    if (gate != null) await gate.future;
    credentialWriteReturns.add(providerInstanceId);
    if (credentialFails) throw StateError('credential write failed');
    if (apiKey != null) secrets[providerInstanceId] = apiKey;
    return const CredentialSummaryDto(
      authMethod: 'api_key',
      hasSecret: true,
      status: 'ready',
    );
  }

  @override
  Future<AuthSessionDto> authStart({
    required String providerId,
    String? providerInstanceId,
    String? templateId,
    String? authMethod,
    DeviceConfig? agent,
  }) async {
    authStartTemplateIds.add('$templateId:${authMethod ?? ''}');
    final sessionId = 'sess-${++_session}';
    final gate = authStartGate;
    if (gate != null) await gate.future;
    return AuthSessionDto(
      sessionId: sessionId,
      flow: authMethod == 'loopback' ? 'loopback' : 'deviceCode',
      userCode: 'KDTM-4821',
      verificationUri: 'https://example.com/device',
      interval: 1,
    );
  }

  @override
  Future<AuthPollDto> authPoll({
    required String sessionId,
    DeviceConfig? agent,
  }) async => AuthPollDto(
    status: authPollStatus,
    authenticated: authPollStatus == AuthPollStatus.approved,
  );

  @override
  Future<AuthPollDto> authSubmit({
    required String sessionId,
    required String code,
    DeviceConfig? agent,
  }) async => AuthPollDto(status: authPollStatus);

  @override
  Future<void> authCancel({
    required String sessionId,
    DeviceConfig? agent,
  }) async {
    authCancelSessions.add(sessionId);
  }

  @override
  Future<String> authStatus({
    required String providerId,
    String? providerInstanceId,
    DeviceConfig? agent,
  }) async => 'missing';

  @override
  Future<AuthSessionDto> authReconnect({
    required String providerInstanceId,
    DeviceConfig? agent,
  }) async => const AuthSessionDto(error: 'unsupported');

  @override
  Future<void> authDisconnect({
    required String providerInstanceId,
    DeviceConfig? agent,
  }) async {}

  @override
  Future<List<ModelOptionsDto>> modelOptions({
    String? providerId,
    bool fetchLive = false,
    DeviceConfig? agent,
  }) async => const [];

  @override
  Future<ModelCacheSnapshotDto> modelSnapshot({DeviceConfig? agent}) async {
    if (modelListUnavailable) {
      return const ModelCacheSnapshotDto(instances: [], recent: []);
    }
    return ModelCacheSnapshotDto(
      instances: [
        for (final instance in instances)
          ModelCacheInstanceDto(
            id: instance.id,
            displayName: instance.displayName,
            defaultModel: instance.defaultModel,
            status: instance.status,
            isDefault: instance.isDefault,
            cacheStatus: 'ready',
            models: const [
              ModelCacheModelDto(id: 'llama-4-maverick'),
              ModelCacheModelDto(id: 'llama-4-scout'),
            ],
          ),
      ],
      recent: const [],
    );
  }

  @override
  Future<void> modelRefresh({
    required String providerInstanceId,
    bool manual = false,
    DeviceConfig? agent,
  }) async {
    modelRefreshCalls.add(providerInstanceId);
    final gate = modelRefreshGate;
    if (gate != null) await gate.future;
  }

  @override
  Future<List<RecentModelDto>> modelRecentList({DeviceConfig? agent}) async => const [];

  @override
  Future<void> modelRecentRecord({
    required String providerInstanceId,
    required String modelId,
    DeviceConfig? agent,
  }) async {}

  ProviderInstanceDto _copy(
    ProviderInstanceDto i, {
    String? displayName,
    String? defaultModel,
    bool? isDefault,
  }) => ProviderInstanceDto(
    id: i.id,
    templateId: i.templateId,
    displayName: displayName ?? i.displayName,
    protocol: i.protocol,
    authMethod: i.authMethod,
    baseUrl: i.baseUrl,
    defaultModel: defaultModel ?? i.defaultModel,
    status: i.status,
    isDefault: isDefault ?? i.isDefault,
    configRevision: i.configRevision,
    credentialRevision: i.credentialRevision,
    requestsPerMinute: i.requestsPerMinute,
    allowAutoFailover: i.allowAutoFailover,
    credential: i.credential,
    discoveryError: i.discoveryError,
    modelCache: i.modelCache,
    abilities: i.abilities,
  );
}

ProviderTemplateDto _template({
  required String name,
  required String displayName,
  String authFlow = 'api_key',
  String? place = 'cloud',
  bool older = false,
  String? docsUrl,
  String? defaultBaseUrl,
  String apiKeyRequirement = 'required',
  List<String> fallbackModels = const ['llama-4-maverick', 'llama-4-scout'],
  List<ProviderAbilityDeclarationDto>? abilities,
}) => ProviderTemplateDto(
  name: name,
  displayName: displayName,
  description: 'Test template',
  defaultBaseUrl: defaultBaseUrl,
  authType: 'api_key',
  authFlow: authFlow,
  apiMode: 'chat_completions',
  docsUrl: docsUrl,
  supportsModelFetch: true,
  disconnectable: true,
  fallbackModels: fallbackModels,
  aliases: const [],
  apiKeyRequirement: apiKeyRequirement,
  authMethods: [if (authFlow != 'api_key') authFlow, 'api_key'],
  abilities:
      abilities ??
      (older
          ? const []
          : [
              const ProviderAbilityDeclarationDto(
                ability: 'chat',
                wire: 'chat_completions',
                executable: true,
              ),
            ]),
  place: place,
);

List<ProviderTemplateDto> _templates({bool older = false}) => [
  _template(
    name: 'groq',
    displayName: 'Groq',
    docsUrl: 'https://console.groq.com/docs',
    place: older ? null : 'cloud',
    older: older,
    abilities: older
        ? const []
        : const [
            ProviderAbilityDeclarationDto(
              ability: 'chat',
              wire: 'chat_completions',
              executable: true,
            ),
            ProviderAbilityDeclarationDto(
              ability: 'transcription',
              wire: 'batch',
            ),
          ],
  ),
  _template(
    name: 'deepgram',
    displayName: 'Deepgram',
    docsUrl: 'https://console.deepgram.com/api-keys',
    place: older ? null : 'cloud',
    older: older,
    fallbackModels: const [],
    abilities: older
        ? const []
        : const [
            ProviderAbilityDeclarationDto(
              ability: 'transcription',
              wire: 'streaming',
            ),
          ],
  ),
  _template(
    name: 'openai-codex',
    displayName: 'ChatGPT',
    authFlow: 'device_code',
    place: older ? null : 'cloud',
    older: older,
  ),
  _template(
    name: 'openrouter',
    displayName: 'OpenRouter',
    place: older ? null : 'cloud',
    older: older,
  ),
  _template(
    name: 'ollama',
    displayName: 'Ollama (Local)',
    authFlow: 'custom_endpoint',
    place: older ? null : 'local',
    defaultBaseUrl: 'http://localhost:11434',
    apiKeyRequirement: 'optional',
    older: older,
  ),
  _template(
    name: 'custom',
    displayName: 'Custom Provider',
    authFlow: 'custom_endpoint',
    place: null,
    apiKeyRequirement: 'optional',
    older: older,
  ),
];

ProviderInstanceDto _instance({
  required String id,
  required String templateId,
  required String displayName,
  bool isDefault = false,
  String status = 'ready',
}) => ProviderInstanceDto(
  id: id,
  templateId: templateId,
  displayName: displayName,
  protocol: 'openai_compatible',
  authMethod: 'api_key',
  status: status,
  isDefault: isDefault,
  configRevision: 1,
  credentialRevision: 1,
);

ProviderPageTaskDto _task(
  String ability, {
  String? providerId,
  String? providerName,
  String? model,
  bool chosen = true,
}) => ProviderPageTaskDto(
  ability: ability,
  state: chosen ? 'chosen' : 'not_chosen',
  executable: true,
  providerInstanceId: chosen ? providerId : null,
  providerName: chosen ? providerName : null,
  model: chosen ? model : null,
);

Future<void> _wait(WidgetTester tester, {int steps = 6}) async {
  for (var i = 0; i < steps; i++) {
    await tester.pump(const Duration(milliseconds: 20));
  }
}

Future<void> _openSheet(
  WidgetTester tester, {
  required _AddFakeClient fake,
  List<ProviderPageTaskDto> tasks = const [],
  String locale = 'en',
  double width = 402,
  double height = 874,
  ThemeData? theme,
  bool closeCubitOnDismiss = false,
  bool supportsDictationSourceSelection = false,
  Future<bool> Function(String providerInstanceId, String mode)? onUseTranscriptionSource,
  String? initialAbility,
  String? initialTemplateId,
  DeviceConfig? device,
}) async {
  tester.view.physicalSize = Size(width, height);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final cubit = ProviderSetupCubit(
    client: fake,
    agent: device ?? _device(),
    addFlow: true,
  );
  addTearDown(() async {
    if (!cubit.isClosed) await cubit.close();
  });
  await tester.pumpWidget(
    ToastificationWrapper(
      child: MaterialApp(
        key: UniqueKey(),
        theme: theme ?? AppThemes.dark,
        locale: Locale(locale),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: const [Locale('en'), Locale('ar')],
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              key: const Key('open_add_provider'),
              onPressed: () async {
                try {
                  await showAddProviderSheet(
                    context: context,
                    cubit: cubit,
                    deviceName: 'Mac',
                    tasks: tasks,
                    initialTemplateId: initialTemplateId,
                    initialAbility: initialAbility,
                    supportsDictationSourceSelection: supportsDictationSourceSelection,
                    onUseTranscriptionSource: onUseTranscriptionSource,
                  );
                } finally {
                  if (closeCubitOnDismiss) await cubit.close();
                }
              },
              child: const Text('open'),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.byKey(const Key('open_add_provider')));
  await _wait(tester, steps: 10);
}

Future<void> _openSheetOverPage(
  WidgetTester tester, {
  required _AddFakeClient fake,
}) async {
  tester.view.physicalSize = const Size(402, 874);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final cubit = ProviderSetupCubit(
    client: fake,
    agent: _device(),
    addFlow: true,
  );
  addTearDown(() async {
    if (!cubit.isClosed) await cubit.close();
  });
  await tester.pumpWidget(
    ToastificationWrapper(
      child: MaterialApp(
        key: UniqueKey(),
        theme: AppThemes.dark,
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: const [Locale('en'), Locale('ar')],
        home: Builder(
          builder: (homeContext) => Scaffold(
            body: Center(
              child: TextButton(
                key: const Key('push_page_below'),
                onPressed: () => Navigator.of(homeContext).push<void>(
                  MaterialPageRoute<void>(
                    builder: (_) => Scaffold(
                      key: const Key('page_below'),
                      body: Builder(
                        builder: (pageContext) => TextButton(
                          key: const Key('open_add_provider'),
                          onPressed: () => showAddProviderSheet(
                            context: pageContext,
                            cubit: cubit,
                            deviceName: 'Mac',
                            tasks: const [],
                          ),
                          child: const Text('open'),
                        ),
                      ),
                    ),
                  ),
                ),
                child: const Text('push'),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.byKey(const Key('push_page_below')));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
  expect(find.byKey(const Key('page_below')), findsOneWidget);
  await tester.tap(find.byKey(const Key('open_add_provider')));
  await _wait(tester, steps: 10);
}

DeviceConfig _device() => DeviceConfig(id: 'device-add', name: 'Mac');

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pump();
  await tester.tap(finder);
  await _wait(tester);
}

Future<void> _openPick(WidgetTester tester, String templateName) async {
  final row = find.byKey(Key('add_provider_pick_row_$templateName'));
  await tester.ensureVisible(row);
  await tester.pump();
  await tester.tap(row);
  await _wait(tester);
}

// Task 1282 first-start hosts: minimal cubits for the real onboarding
// screen, mirroring delayed_readiness_startup_test.
class _FirstStartAuthCubit extends Fake implements AuthCubit {
  final _controller = StreamController<AuthState>.broadcast();
  final AuthState _state = AuthUnauthenticated();

  @override
  AuthState get state => _state;

  @override
  Stream<AuthState> get stream => _controller.stream;
}

class _FirstStartGatewayCubit extends Fake implements GatewayConnectionCubit {
  final _controller = StreamController<GatewayConnectionStatus>.broadcast();
  GatewayConnectionStatus _state = const GatewayConnectionStatus(
    localGateway: LocalGatewayStatus.connected,
    sanadGateway: SanadGatewayStatus.disconnected,
    isDesktop: true,
    actions: [],
    recommendedRoute: '/onboarding',
  );

  @override
  GatewayConnectionStatus get state => _state;

  @override
  Stream<GatewayConnectionStatus> get stream => _controller.stream;

  @override
  void emit(GatewayConnectionStatus status) {
    _state = status;
    _controller.add(status);
  }
}

class _FirstStartDeviceCubit extends Fake implements DeviceCubit {
  final _controller = StreamController<DeviceState>.broadcast();
  DeviceState _state = const DeviceNoActive();

  @override
  DeviceState get state => _state;

  @override
  Stream<DeviceState> get stream => _controller.stream;

  @override
  void emit(DeviceState state) {
    _state = state;
    _controller.add(state);
  }

  @override
  Future<List<DeviceConfig>> fetchAgents() async => const [];
}

class _FirstStartCoordinator extends Fake implements DeviceConnectionCoordinator {
  @override
  String get expectedVersion => '1.0.0';
}

void main() {
  testWidgets('phone opens a sheet; picker shows groups, search, filters and account counts', (tester) async {
    final fake = _AddFakeClient(
      instances: [
        _instance(id: 'g1', templateId: 'groq', displayName: 'Groq'),
        _instance(id: 'c1', templateId: 'openai-codex', displayName: 'ChatGPT'),
        _instance(id: 'c2', templateId: 'openai-codex', displayName: 'ChatGPT Work'),
        _instance(
          id: 'default',
          templateId: 'openrouter',
          displayName: 'OpenRouter',
          isDefault: true,
        ),
      ],
    );
    await _openSheet(tester, fake: fake);
    expect(find.byKey(const Key('add_provider_sheet')), findsOneWidget);
    expect(find.byType(PickerWindow), findsOneWidget);
    expect(find.text('Add provider'), findsOneWidget);
    expect(find.text('With an account or key'), findsOneWidget);
    expect(find.text('Local server'), findsOneWidget);
    expect(find.text('Not in the list'), findsOneWidget);
    expect(
      find.text('Chat · With your subscription · You have 2 accounts'),
      findsOneWidget,
    );
    expect(find.textContaining('Already added'), findsWidgets);

    await tester.tap(find.byKey(const Key('add_provider_filter_transcription')));
    await _wait(tester);
    expect(find.byKey(const Key('add_provider_pick_row_groq')), findsOneWidget);
    expect(
      find.byKey(const Key('add_provider_pick_row_openai-codex')),
      findsNothing,
    );
    expect(find.byKey(const Key('add_provider_pick_row_ollama')), findsNothing);
    await tester.tap(find.byKey(const Key('add_provider_filter_all')));
    await _wait(tester);

    await tester.enterText(
      find.byKey(const Key('add_provider_search_field')),
      'ollama',
    );
    await _wait(tester);
    expect(find.byKey(const Key('add_provider_pick_row_ollama')), findsOneWidget);
    expect(find.byKey(const Key('add_provider_pick_row_groq')), findsNothing);
    await tester.enterText(
      find.byKey(const Key('add_provider_search_field')),
      'zzz',
    );
    await _wait(tester);
    expect(find.byKey(const Key('add_provider_pick_empty')), findsOneWidget);
    await tester.enterText(
      find.byKey(const Key('add_provider_search_field')),
      '',
    );
    await _wait(tester);
    await _openPick(tester, 'openai-codex');
    final nameField = tester.widget<TextField>(
      find.byKey(const Key('add_provider_name_field')),
    );
    expect(nameField.controller?.text, 'ChatGPT 2');
    expect(fake.authStartTemplateIds, ['openai-codex:device_code']);
    await _tap(tester, find.byKey(const Key('add_provider_close')));
  });

  testWidgets('where-key link appears only for an official provider with docs', (tester) async {
    final fake = _AddFakeClient();
    await _openSheet(tester, fake: fake);
    await _openPick(tester, 'openrouter');
    expect(find.text('The name shown to you'), findsOneWidget);
    expect(find.text('API Key'), findsOneWidget);
    expect(find.byKey(const Key('add_provider_where_key')), findsNothing);
    await _tap(tester, find.byKey(const Key('add_provider_back')));
    expect(find.byKey(const Key('add_provider_pick_row_groq')), findsOneWidget);
    await _openPick(tester, 'groq');
    expect(find.byKey(const Key('add_provider_where_key')), findsOneWidget);
    expect(find.text('Where do I find the key?'), findsOneWidget);
    await _tap(tester, find.byKey(const Key('add_provider_close')));
  });

  testWidgets('local server form sends address, optional key and executable abilities', (tester) async {
    final fake = _AddFakeClient();
    await _openSheet(tester, fake: fake);
    await _openPick(tester, 'ollama');
    expect(find.text('Server address'), findsOneWidget);
    expect(find.text('API Key (optional)'), findsOneWidget);
    expect(find.text('Ollama must be running on Mac.'), findsOneWidget);
    expect(find.byKey(const Key('add_provider_where_key')), findsNothing);
    await _tap(tester, find.byKey(const Key('add_provider_connect_button')));
    expect(fake.createCalls.single['templateId'], 'ollama');
    expect(fake.createCalls.single['authMethod'], 'api_key');
    expect(fake.createCalls.single['baseUrl'], 'http://localhost:11434');
    expect(fake.createCalls.single['abilities'], {'chat': true});
    expect(fake.credentialCalls, isEmpty);
    expect(find.byKey(const Key('add_provider_connected_icon')), findsOneWidget);
    await _tap(tester, find.byKey(const Key('add_provider_done_button')));
    expect(fake.updateCalls.last['defaultModel'], 'llama-4-maverick');
    // The chat slot was empty, so Done (never create) assigns the default.
    expect(fake.setDefaultIds, ['inst-1']);
  });

  testWidgets('custom address form sends protocol, address and manual model recovery', (tester) async {
    final fake = _AddFakeClient()..modelListUnavailable = true;
    await _openSheet(tester, fake: fake);
    await _openPick(tester, 'custom');
    expect(find.text('Another address'), findsOneWidget);
    expect(find.text('Connection method'), findsOneWidget);
    await tester.enterText(
      find.byKey(const Key('add_provider_name_field')),
      'Company Server',
    );
    await tester.enterText(
      find.byKey(const Key('add_provider_base_url_field')),
      'https://llm.example.com/v1',
    );
    await tester.tap(find.byKey(const Key('add_provider_protocol_field')));
    await _wait(tester);
    await tester.tap(find.text('Compatible with Anthropic').last);
    await _wait(tester);
    await _tap(tester, find.byKey(const Key('add_provider_connect_button')));
    expect(fake.createCalls.single['baseUrl'], 'https://llm.example.com/v1');
    expect(fake.createCalls.single['protocol'], 'anthropic_compatible');
    expect(find.text('The server did not send its model list.'), findsOneWidget);
    await tester.enterText(
      find.byKey(const Key('add_provider_manual_model_field')),
      'company-llm-70b',
    );
    await _tap(tester, find.byKey(const Key('add_provider_use_manual_model')));
    expect(fake.updateCalls.last['defaultModel'], 'company-llm-70b');
    expect(find.byKey(const Key('add_provider_done_chat_row')), findsOneWidget);
    await _tap(tester, find.byKey(const Key('add_provider_done_button')));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byKey(const Key('add_provider_sheet')), findsNothing);
  });

  testWidgets('key form validates empty key, refused key keeps input and cleans up, then connects', (tester) async {
    final fake = _AddFakeClient(
      instances: [
        _instance(
          id: 'default',
          templateId: 'openrouter',
          displayName: 'OpenRouter',
          isDefault: true,
        ),
      ],
    );
    await _openSheet(
      tester,
      fake: fake,
      tasks: [
        _task('chat', providerId: 'default', providerName: 'OpenRouter', model: 'm-now'),
      ],
    );
    await _openPick(tester, 'groq');
    expect(find.text('API Key'), findsOneWidget);
    await _tap(tester, find.byKey(const Key('add_provider_connect_button')));
    expect(fake.createCalls, isEmpty);
    expect(find.text('Please enter an API key'), findsOneWidget);
    expect(fake.secrets, isEmpty);

    fake.refuseKey = true;
    await tester.enterText(
      find.byKey(const Key('add_provider_api_key_field')),
      'bad-key',
    );
    await _tap(tester, find.byKey(const Key('add_provider_connect_button')));
    final refusal = 'Groq rejected this key. Check it and try again.';
    expect(find.text(refusal), findsOneWidget);
    final keyField = tester.widget<TextField>(
      find.byKey(const Key('add_provider_api_key_field')),
    );
    expect(keyField.controller?.text, 'bad-key');
    expect(fake.instances.where((i) => i.id != 'default'), isEmpty);
    expect(fake.removedIds, hasLength(1));
    expect(fake.secrets, isEmpty);
    expect(fake.instances.single.id, 'default');
    expect(fake.instances.single.isDefault, isTrue);

    fake.refuseKey = false;
    await _tap(tester, find.byKey(const Key('add_provider_connect_button')));
    expect(find.byKey(const Key('add_provider_connected_icon')), findsOneWidget);
    expect(fake.credentialCalls.last.endsWith(':bad-key'), isTrue);
    expect(find.byKey(const Key('add_provider_done_chat_row')), findsOneWidget);
    expect(
      find.byKey(const Key('add_provider_done_transcription_row')),
      findsNothing,
    );
    expect(find.text('Chat'), findsOneWidget);
    expect(find.text('Whisper'), findsNothing);
    expect(find.text('Nothing changes unless you press.'), findsOneWidget);
    expect(find.textContaining('transcription'), findsNothing);
    await _tap(tester, find.byKey(const Key('add_provider_done_button')));
    expect(fake.updateCalls.last['defaultModel'], 'llama-4-maverick');
    expect(fake.setDefaultIds, isEmpty);
    expect(fake.instances.firstWhere((i) => i.id == 'default').isDefault, isTrue);
    expect(fake.instances.last.isDefault, isFalse);
  });

  testWidgets('Done leaves defaults untouched; Use changes only chat and shows in use', (tester) async {
    final fake = _AddFakeClient(
      instances: [
        _instance(
          id: 'default',
          templateId: 'openrouter',
          displayName: 'OpenRouter',
          isDefault: true,
        ),
      ],
    );
    final tasks = [
      _task(
        'chat',
        providerId: 'default',
        providerName: 'OpenRouter',
        model: 'deepseek-v4-flash',
      ),
      _task('transcription', providerId: 'voice', providerName: 'Voice'),
    ];
    await _openSheet(tester, fake: fake, tasks: tasks);
    await _openPick(tester, 'groq');
    await tester.enterText(
      find.byKey(const Key('add_provider_api_key_field')),
      'good-key',
    );
    await _tap(tester, find.byKey(const Key('add_provider_connect_button')));
    expect(find.text('Now: deepseek-v4-flash'), findsOneWidget);
    expect(find.byIcon(Icons.check_circle_outline), findsOneWidget);
    expect(tester.widget(find.byKey(const Key('add_provider_use_chat'))), isA<OutlinedButton>());
    await _tap(tester, find.byKey(const Key('add_provider_use_chat')));
    expect(fake.setDefaultIds, ['inst-1']);
    expect(find.text('In use'), findsOneWidget);
    expect(find.byKey(const Key('add_provider_use_chat')), findsNothing);
    await _tap(tester, find.byKey(const Key('add_provider_done_button')));
    expect(fake.setDefaultIds, ['inst-1']);
  });

  testWidgets('empty chat slot is taken only when Done is pressed', (tester) async {
    final fake = _AddFakeClient();
    await _openSheet(
      tester,
      fake: fake,
      tasks: [_task('chat', chosen: false)],
    );
    await _openPick(tester, 'groq');
    await tester.enterText(
      find.byKey(const Key('add_provider_api_key_field')),
      'good-key',
    );
    await _tap(tester, find.byKey(const Key('add_provider_connect_button')));
    expect(fake.createCalls.single['isDefault'], isFalse);
    expect(fake.setDefaultIds, isEmpty);
    expect(find.byKey(const Key('add_provider_use_chat')), findsOneWidget);
    await _tap(tester, find.byKey(const Key('add_provider_done_button')));
    expect(fake.setDefaultIds, ['inst-1']);
    expect(fake.instances.single.isDefault, isTrue);
    expect(fake.removedIds, isEmpty);
  });

  testWidgets('offline chat provider keeps the model recovery path', (tester) async {
    final fake = _AddFakeClient()
      ..testFailure = {'kind': 'network', 'definitive': false}
      ..modelListUnavailable = true;
    await _openSheet(tester, fake: fake);
    await _openPick(tester, 'openrouter');
    await tester.enterText(
      find.byKey(const Key('add_provider_api_key_field')),
      'plain words key',
    );
    await _tap(tester, find.byKey(const Key('add_provider_connect_button')));

    expect(find.text('The server did not send its model list.'), findsOneWidget);
    expect(find.byKey(const Key('add_provider_manual_model_field')), findsOneWidget);
    expect(find.byKey(const Key('add_provider_use_transcription')), findsNothing);

    fake.modelListUnavailable = false;
    await _tap(tester, find.byKey(const Key('add_provider_reload_models')));
    expect(find.byKey(const Key('add_provider_done_model_row')), findsOneWidget);
    expect(fake.testCalls, 1);
    expect(fake.removedIds, isEmpty);
  });

  testWidgets('model list failure keeps typed name, reload recovers', (tester) async {
    final fake = _AddFakeClient()..modelListUnavailable = true;
    await _openSheet(tester, fake: fake);
    await _openPick(tester, 'groq');
    await tester.enterText(
      find.byKey(const Key('add_provider_api_key_field')),
      'good-key',
    );
    await _tap(tester, find.byKey(const Key('add_provider_connect_button')));
    expect(find.text('The server did not send its model list.'), findsOneWidget);
    await tester.enterText(
      find.byKey(const Key('add_provider_manual_model_field')),
      'typed-model',
    );
    final gate = Completer<void>();
    fake.modelRefreshGate = gate;
    await _tap(tester, find.byKey(const Key('add_provider_reload_models')));
    expect(find.byKey(const Key('add_provider_model_reload_progress')), findsOneWidget);
    var field = tester.widget<TextField>(
      find.byKey(const Key('add_provider_manual_model_field')),
    );
    expect(field.controller?.text, 'typed-model');
    expect(find.byKey(const Key('add_provider_reload_models')), findsOneWidget);
    gate.complete();
    fake.modelRefreshGate = null;
    await _wait(tester);
    expect(find.text('The server did not send its model list.'), findsOneWidget);
    field = tester.widget<TextField>(
      find.byKey(const Key('add_provider_manual_model_field')),
    );
    expect(field.controller?.text, 'typed-model');
    fake.modelListUnavailable = false;
    await _tap(tester, find.byKey(const Key('add_provider_reload_models')));
    expect(find.byKey(const Key('add_provider_done_model_row')), findsOneWidget);
    expect(find.text('llama-4-maverick'), findsOneWidget);
  });

  testWidgets('sign-in code copies, expires with the code struck, and New code restarts', (tester) async {
    String? clipboard;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          clipboard = (call.arguments as Map)['text'] as String?;
        }
        return null;
      },
    );
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      );
    });
    final fake = _AddFakeClient(
      instances: [
        _instance(id: 'c1', templateId: 'openai-codex', displayName: 'ChatGPT'),
        _instance(id: 'c2', templateId: 'openai-codex', displayName: 'ChatGPT Work'),
      ],
    );
    await _openSheet(tester, fake: fake);
    await _openPick(tester, 'openai-codex');
    expect(find.text('KDTM-4821'), findsOneWidget);
    expect(find.text('Waiting for you to sign in…'), findsOneWidget);
    final openIcon = find.byIcon(Icons.open_in_new);
    expect(openIcon, findsOneWidget);
    expect(IconTheme.of(tester.element(openIcon)).color, Colors.white);
    await _tap(tester, find.byKey(const Key('add_provider_copy_code')));
    expect(clipboard, 'KDTM-4821');
    await tester.pump(const Duration(seconds: 6));
    await tester.pump(const Duration(milliseconds: 500));

    fake.authPollStatus = AuthPollStatus.expired;
    await tester.pump(const Duration(seconds: 1));
    await _wait(tester);
    expect(find.text('The code has expired.'), findsOneWidget);
    expect(find.byKey(const Key('add_provider_new_code_button')), findsOneWidget);
    final struck = tester.widget<Text>(
      find.byKey(const Key('add_provider_device_code')),
    );
    expect(struck.style?.decoration, TextDecoration.lineThrough);
    expect(fake.removedIds, contains('inst-1'));
    expect(fake.instances.where((i) => i.templateId == 'openai-codex'), hasLength(2));

    fake.authPollStatus = AuthPollStatus.pending;
    await _tap(tester, find.byKey(const Key('add_provider_new_code_button')));
    expect(fake.authStartTemplateIds, hasLength(2));
    expect(find.text('KDTM-4821'), findsOneWidget);
    expect(find.text('Waiting for you to sign in…'), findsOneWidget);
    final nameField = tester.widget<TextField>(
      find.byKey(const Key('add_provider_name_field')),
    );
    expect(nameField.controller?.text, 'ChatGPT 2');
    await _tap(tester, find.byKey(const Key('add_provider_close')));
    expect(fake.instances.where((i) => i.templateId == 'openai-codex'), hasLength(2));
    expect(fake.authCancelSessions, isNotEmpty);
  });

  testWidgets('closing with X during connect removes the provisional instance and secret', (tester) async {
    final fake = _AddFakeClient();
    await _openSheet(tester, fake: fake);
    await _openPick(tester, 'openai-codex');
    expect(fake.instances, hasLength(1));
    await _tap(tester, find.byKey(const Key('add_provider_close')));
    expect(fake.removedIds, ['inst-1']);
    expect(fake.instances, isEmpty);
    expect(fake.authCancelSessions, hasLength(1));
  });

  testWidgets('a second Done cannot start another commit while assigning chat', (tester) async {
    final gate = Completer<void>();
    final fake = _AddFakeClient()..setDefaultGate = gate;
    await _openSheet(tester, fake: fake);
    await _openPick(tester, 'groq');
    await tester.enterText(find.byKey(const Key('add_provider_api_key_field')), 'good-key');
    await _tap(tester, find.byKey(const Key('add_provider_connect_button')));
    final done = find.byKey(const Key('add_provider_done_button'));
    await _tap(tester, done);
    await _tap(tester, done);
    gate.complete();
    await _wait(tester);
    expect(fake.setDefaultIds, ['inst-1']);
  });

  testWidgets('late rejected-key cleanup does not clear the next connection', (tester) async {
    final gate = Completer<void>();
    final fake = _AddFakeClient()
      ..firstRemoveGate = gate
      ..refuseKey = true;
    await _openSheet(tester, fake: fake);
    await _openPick(tester, 'groq');
    await tester.enterText(find.byKey(const Key('add_provider_api_key_field')), 'bad-key');
    await _tap(tester, find.byKey(const Key('add_provider_connect_button')));
    await _tap(tester, find.byKey(const Key('add_provider_back')));
    await _openPick(tester, 'openai-codex');
    expect(find.byKey(const Key('add_provider_device_code')), findsOneWidget);
    gate.complete();
    fake.authPollStatus = AuthPollStatus.approved;
    await tester.pump(const Duration(seconds: 6));
    await _wait(tester);
    expect(find.byKey(const Key('add_provider_done_button')), findsOneWidget);
    await _tap(tester, find.byKey(const Key('add_provider_close')));
    expect(fake.instances, isEmpty);
    expect(fake.secrets, isEmpty);
  });

  testWidgets('Use followed by X keeps provider, key and chat default', (tester) async {
    final fake = _AddFakeClient(
      instances: [
        _instance(
          id: 'default',
          templateId: 'openrouter',
          displayName: 'OpenRouter',
          isDefault: true,
        ),
      ],
    );
    await _openSheet(
      tester,
      fake: fake,
      tasks: [
        _task('chat', providerId: 'default', providerName: 'OpenRouter', model: 'm-now'),
      ],
    );
    await _openPick(tester, 'groq');
    await tester.enterText(find.byKey(const Key('add_provider_api_key_field')), 'good-key');
    await _tap(tester, find.byKey(const Key('add_provider_connect_button')));
    await _tap(tester, find.byKey(const Key('add_provider_use_chat')));
    expect(find.text('In use'), findsOneWidget);
    await _tap(tester, find.byKey(const Key('add_provider_close')));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byKey(const Key('add_provider_sheet')), findsNothing);
    expect(fake.removedIds, isEmpty);
    expect(fake.secrets['inst-1'], 'good-key');
    expect(fake.instances.firstWhere((i) => i.id == 'inst-1').isDefault, isTrue);
    expect(fake.instances.firstWhere((i) => i.id == 'default').isDefault, isFalse);
  });

  testWidgets('closing waits for a running Use commit and then keeps it', (tester) async {
    final fake = _AddFakeClient(
      instances: [
        _instance(
          id: 'default',
          templateId: 'openrouter',
          displayName: 'OpenRouter',
          isDefault: true,
        ),
      ],
    );
    await _openSheet(
      tester,
      fake: fake,
      tasks: [
        _task('chat', providerId: 'default', providerName: 'OpenRouter', model: 'm-now'),
      ],
    );
    await _openPick(tester, 'groq');
    await tester.enterText(find.byKey(const Key('add_provider_api_key_field')), 'good-key');
    await _tap(tester, find.byKey(const Key('add_provider_connect_button')));
    final gate = Completer<void>();
    fake.setDefaultGate = gate;
    await _tap(tester, find.byKey(const Key('add_provider_use_chat')));
    await tester.tap(find.byKey(const Key('add_provider_close')));
    await _wait(tester);
    expect(find.byKey(const Key('add_provider_sheet')), findsOneWidget);
    gate.complete();
    await _wait(tester, steps: 12);
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byKey(const Key('add_provider_sheet')), findsNothing);
    expect(fake.removedIds, isEmpty);
    expect(fake.instances.firstWhere((i) => i.id == 'inst-1').isDefault, isTrue);
    expect(fake.secrets['inst-1'], 'good-key');
  });

  testWidgets('late create answer after Back deletes only that late instance', (tester) async {
    final fake = _AddFakeClient();
    await _openSheet(tester, fake: fake);
    await _openPick(tester, 'groq');
    await tester.enterText(find.byKey(const Key('add_provider_api_key_field')), 'late-key');
    final gate = Completer<void>();
    fake.createGate = gate;
    final connecting = tester.tap(find.byKey(const Key('add_provider_connect_button')));
    await connecting;
    await _wait(tester);
    await _tap(tester, find.byKey(const Key('add_provider_back')));
    expect(find.byKey(const Key('add_provider_pick_row_groq')), findsOneWidget);
    gate.complete();
    fake.createGate = null;
    await _wait(tester, steps: 12);
    expect(fake.removedIds, contains('inst-1'));
    expect(fake.credentialCalls, isEmpty);
    expect(fake.secrets, isEmpty);
    expect(fake.instances, isEmpty);
    expect(fake.modelRefreshCalls, isEmpty);
    expect(find.byKey(const Key('add_provider_pick_row_groq')), findsOneWidget);
    await _openPick(tester, 'groq');
    await tester.enterText(find.byKey(const Key('add_provider_api_key_field')), 'good-key');
    await _tap(tester, find.byKey(const Key('add_provider_connect_button')));
    expect(find.byKey(const Key('add_provider_connected_icon')), findsOneWidget);
    expect(fake.secrets['inst-2'], 'good-key');
    await _tap(tester, find.byKey(const Key('add_provider_done_button')));
  });

  testWidgets('late credential test after X never enters model selection', (tester) async {
    final fake = _AddFakeClient();
    await _openSheet(tester, fake: fake);
    await _openPick(tester, 'groq');
    await tester.enterText(find.byKey(const Key('add_provider_api_key_field')), 'good-key');
    final gate = Completer<void>();
    fake.testGate = gate;
    await tester.tap(find.byKey(const Key('add_provider_connect_button')));
    await _wait(tester, steps: 12);
    await _tap(tester, find.byKey(const Key('add_provider_close')));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byKey(const Key('add_provider_sheet')), findsNothing);
    expect(fake.instances, isEmpty);
    gate.complete();
    fake.testGate = null;
    await _wait(tester, steps: 12);
    expect(fake.modelRefreshCalls, isEmpty);
    expect(fake.instances, isEmpty);
    expect(fake.secrets, isEmpty);
  });

  testWidgets('late sign-in start after Back is cancelled and never touches the next choice', (tester) async {
    final fake = _AddFakeClient();
    await _openSheet(tester, fake: fake);
    final gate = Completer<void>();
    fake.authStartGate = gate;
    await _openPick(tester, 'openai-codex');
    await _wait(tester);
    await _tap(tester, find.byKey(const Key('add_provider_back')));
    expect(find.byKey(const Key('add_provider_pick_row_groq')), findsOneWidget);
    await _openPick(tester, 'groq');
    expect(find.byKey(const Key('add_provider_api_key_field')), findsOneWidget);
    gate.complete();
    fake.authStartGate = null;
    await _wait(tester, steps: 12);
    expect(fake.authCancelSessions, contains('sess-1'));
    expect(find.byKey(const Key('add_provider_api_key_field')), findsOneWidget);
    expect(find.byKey(const Key('add_provider_device_code')), findsNothing);
    expect(fake.instances, isEmpty);
    await _tap(tester, find.byKey(const Key('add_provider_close')));
  });

  testWidgets('failed delete on close shows a localized line and keeps the entry', (tester) async {
    final fake = _AddFakeClient();
    await _openSheet(tester, fake: fake);
    await _openPick(tester, 'groq');
    await tester.enterText(find.byKey(const Key('add_provider_api_key_field')), 'good-key');
    await _tap(tester, find.byKey(const Key('add_provider_connect_button')));
    expect(find.byKey(const Key('add_provider_done_button')), findsOneWidget);
    fake.removeError = StateError('offline');
    await _tap(tester, find.byKey(const Key('add_provider_close')));
    expect(find.text('Could not remove the incomplete provider. Try again.'), findsOneWidget);
    expect(find.byKey(const Key('add_provider_sheet')), findsOneWidget);
    expect(fake.instances.map((i) => i.id), contains('inst-1'));
    fake.removeError = null;
    await _tap(tester, find.byKey(const Key('add_provider_close')));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byKey(const Key('add_provider_sheet')), findsNothing);
    expect(fake.instances, isEmpty);
  });

  testWidgets('expired sign-in code with a failed delete keeps the entry and says why', (tester) async {
    final fake = _AddFakeClient();
    await _openSheet(tester, fake: fake);
    await _openPick(tester, 'openai-codex');
    fake.removeError = StateError('offline');
    fake.authPollStatus = AuthPollStatus.expired;
    await tester.pump(const Duration(seconds: 1));
    await _wait(tester, steps: 12);
    expect(find.text('Could not remove the incomplete provider. Try again.'), findsOneWidget);
    expect(fake.instances.map((i) => i.id), contains('inst-1'));
    expect(find.byKey(const Key('add_provider_new_code_button')), findsOneWidget);
    fake.removeError = null;
    await _tap(tester, find.byKey(const Key('add_provider_close')));
    expect(fake.instances, isEmpty);
  });

  testWidgets('typed sign-in name is carried by opening the page without a keyboard submit', (tester) async {
    final fake = _AddFakeClient(
      instances: [_instance(id: 'c1', templateId: 'openai-codex', displayName: 'ChatGPT')],
    );
    await _openSheet(tester, fake: fake);
    await _openPick(tester, 'openai-codex');
    await tester.enterText(find.byKey(const Key('add_provider_name_field')), 'ChatGPT Freelance');
    await _tap(tester, find.byKey(const Key('add_provider_open_sign_in_button')));
    await _wait(tester, steps: 12);
    expect(fake.renameCalls, contains('inst-1:ChatGPT Freelance'));
    expect(
      fake.instances.firstWhere((i) => i.id == 'inst-1').displayName,
      'ChatGPT Freelance',
    );
    await _tap(tester, find.byKey(const Key('add_provider_close')));
  });

  testWidgets('X during a gated credential write leaves at once; delete survives cubit close', (tester) async {
    final fake = _AddFakeClient();
    await _openSheet(tester, fake: fake, closeCubitOnDismiss: true);
    await _openPick(tester, 'groq');
    await tester.enterText(find.byKey(const Key('add_provider_api_key_field')), 'good-key');
    final gate = Completer<void>();
    fake.credentialGate = gate;
    await tester.tap(find.byKey(const Key('add_provider_connect_button')));
    await _wait(tester, steps: 12);
    expect(fake.credentialCalls, hasLength(1));
    await _tap(tester, find.byKey(const Key('add_provider_close')));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byKey(const Key('add_provider_sheet')), findsNothing);
    expect(fake.removedIds, isEmpty);
    expect(fake.credentialWriteReturns, isEmpty);
    expect(fake.instances.map((i) => i.id), contains('inst-1'));
    gate.complete();
    fake.credentialGate = null;
    await _wait(tester, steps: 12);
    expect(fake.credentialWriteReturns, ['inst-1']);
    expect(fake.removedIds, contains('inst-1'));
    expect(fake.instances, isEmpty);
    expect(fake.secrets, isEmpty);
  });

  testWidgets('Back during a failing gated credential write leaves at once; delete follows the failure', (
    tester,
  ) async {
    final fake = _AddFakeClient()..credentialFails = true;
    await _openSheet(tester, fake: fake);
    await _openPick(tester, 'groq');
    await tester.enterText(find.byKey(const Key('add_provider_api_key_field')), 'good-key');
    final gate = Completer<void>();
    fake.credentialGate = gate;
    await tester.tap(find.byKey(const Key('add_provider_connect_button')));
    await _wait(tester, steps: 12);
    expect(fake.credentialCalls, hasLength(1));
    await _tap(tester, find.byKey(const Key('add_provider_back')));
    expect(find.byKey(const Key('add_provider_pick_row_groq')), findsOneWidget);
    expect(fake.removedIds, isEmpty);
    gate.complete();
    fake.credentialGate = null;
    await _wait(tester, steps: 12);
    expect(fake.credentialWriteReturns, ['inst-1']);
    expect(fake.removedIds, contains('inst-1'));
    expect(fake.instances, isEmpty);
    expect(fake.secrets, isEmpty);
    expect(find.byKey(const Key('add_provider_pick_row_groq')), findsOneWidget);
  });

  testWidgets('typed sign-in name survives the Copy path through approval to Done', (tester) async {
    String? clipboard;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          clipboard = (call.arguments as Map)['text'] as String?;
        }
        return null;
      },
    );
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      );
    });
    final fake = _AddFakeClient(
      instances: [_instance(id: 'c1', templateId: 'openai-codex', displayName: 'ChatGPT')],
    );
    await _openSheet(tester, fake: fake);
    await _openPick(tester, 'openai-codex');
    await tester.enterText(find.byKey(const Key('add_provider_name_field')), 'ChatGPT Freelance');
    await _tap(tester, find.byKey(const Key('add_provider_copy_code')));
    expect(clipboard, 'KDTM-4821');
    expect(fake.renameCalls, contains('inst-1:ChatGPT Freelance'));
    await tester.enterText(find.byKey(const Key('add_provider_name_field')), 'ChatGPT Consulting');
    fake.authPollStatus = AuthPollStatus.approved;
    await tester.pump(const Duration(seconds: 1));
    await _wait(tester, steps: 12);
    expect(find.text('Connected ChatGPT Consulting'), findsOneWidget);
    await _tap(tester, find.byKey(const Key('add_provider_done_button')));
    await tester.pump(const Duration(milliseconds: 400));
    expect(
      fake.instances.firstWhere((i) => i.id == 'inst-1').displayName,
      'ChatGPT Consulting',
    );
    await tester.pump(const Duration(seconds: 6));
  });

  testWidgets('light theme search field uses the faint inner layer', (tester) async {
    final fake = _AddFakeClient();
    await _openSheet(tester, fake: fake, theme: AppThemes.light);
    final container = tester.widget<Container>(
      find
          .ancestor(
            of: find.byKey(const Key('add_provider_search_field')),
            matching: find.byType(Container),
          )
          .first,
    );
    final decoration = container.decoration! as BoxDecoration;
    // Inside the glass sheet the field carries only the inner wash.
    expect(
      decoration.color,
      AppThemes.light.colorScheme.surfaceContainerLowest.withValues(alpha: AppGlass.innerAlpha),
    );
    expect(
      (decoration.border! as Border).top.color,
      AppThemes.light.colorScheme.onSurface.withValues(alpha: AppGlass.innerBorderAlpha),
    );
    await _tap(tester, find.byKey(const Key('add_provider_close')));
  });

  testWidgets('older Agent templates without place or abilities still complete the flow', (tester) async {
    final fake = _AddFakeClient(templates: _templates(older: true));
    await _openSheet(tester, fake: fake);
    expect(find.text('Local server'), findsOneWidget);
    expect(find.text('Not in the list'), findsOneWidget);
    await _openPick(tester, 'groq');
    await tester.enterText(
      find.byKey(const Key('add_provider_api_key_field')),
      'good-key',
    );
    await _tap(tester, find.byKey(const Key('add_provider_connect_button')));
    expect(fake.createCalls.single['abilities'], isNull);
    expect(find.byKey(const Key('add_provider_done_chat_row')), findsOneWidget);
    expect(find.byKey(const Key('add_provider_use_chat')), findsOneWidget);
    await _tap(tester, find.byKey(const Key('add_provider_done_button')));
    expect(fake.updateCalls.last['defaultModel'], 'llama-4-maverick');
  });

  testWidgets('initial load failure keeps the surface with Retry, and loading offers progress', (tester) async {
    final fake = _AddFakeClient()..templatesError = StateError('offline');
    await _openSheet(tester, fake: fake);
    expect(find.byKey(const Key('add_provider_load_error')), findsOneWidget);
    fake.templatesError = null;
    final gate = Completer<void>();
    fake.templatesGate = gate;
    await _tap(tester, find.byKey(const Key('add_provider_retry')));
    expect(find.byKey(const Key('add_provider_loading')), findsOneWidget);
    gate.complete();
    await _wait(tester);
    expect(find.byKey(const Key('add_provider_pick_row_groq')), findsOneWidget);
  });

  testWidgets('desktop shows a small centered window', (tester) async {
    final fake = _AddFakeClient();
    await _openSheet(tester, fake: fake, width: 1180, height: 900);
    expect(find.byKey(const Key('add_provider_dialog')), findsOneWidget);
    expect(find.byKey(const Key('add_provider_sheet')), findsNothing);
    final size = tester.getSize(
      find.byKey(const Key('add_provider_dialog_panel')),
    );
    expect(size.width, closeTo(480, 1));
    expect(find.byType(PickerWindow), findsNothing);
  });

  testWidgets('Arabic flow at 360 and 402 lays out without overflow', (tester) async {
    for (final width in [360.0, 402.0]) {
      final fake = _AddFakeClient();
      await _openSheet(tester, fake: fake, locale: 'ar', width: width);
      expect(tester.takeException(), isNull);
      final chevron = tester.widget<Icon>(find.byKey(const Key('add_provider_chevron')).first).icon!;
      expect(chevron, Icons.chevron_right);
      expect(chevron.matchTextDirection, isTrue);
      await _openPick(tester, 'groq');
      expect(tester.takeException(), isNull);
      final back = tester.widget<IconButton>(find.byKey(const Key('add_provider_back'))).icon as Icon;
      expect(back.icon, Icons.arrow_back);
      expect(back.icon!.matchTextDirection, isTrue);
      final connect = tester.widget<FilledButton>(find.byKey(const Key('add_provider_connect_button')));
      expect(connect.style?.backgroundColor?.resolve({}), const Color(0xFF3B82F6));
      expect(connect.style?.foregroundColor?.resolve({}), Colors.white);
      await _tap(tester, find.byKey(const Key('add_provider_close')));
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    }
  });

  // Task 1277 (card 807): Deepgram joins the pick list as a
  // transcription-only row; its last step has no chat model, only the
  // transcription row. Groq gains the same row beside its chat row.
  group('Deepgram in the Add list (1277)', () {
    List<ProviderPageTaskDto> tasks() => [
      _task(
        'chat',
        providerId: 'default',
        providerName: 'OpenRouter',
        model: 'deepseek-v4-flash',
      ),
      _task(
        'transcription',
        providerId: 'sanad',
        providerName: 'Sanad',
        model: 'Whisper internal',
      ),
    ];

    testWidgets('pick list shows Deepgram with its text and filters it', (
      tester,
    ) async {
      final fake = _AddFakeClient();
      await _openSheet(tester, fake: fake);
      expect(find.byKey(const Key('add_provider_pick_row_deepgram')), findsOneWidget);
      expect(find.text('Transcription while you speak'), findsOneWidget);
      expect(find.text('Chat · Transcription'), findsOneWidget);

      await tester.tap(find.byKey(const Key('add_provider_filter_transcription')));
      await _wait(tester);
      expect(find.byKey(const Key('add_provider_pick_row_deepgram')), findsOneWidget);
      expect(find.byKey(const Key('add_provider_pick_row_groq')), findsOneWidget);
      expect(find.byKey(const Key('add_provider_pick_row_openrouter')), findsNothing);

      await tester.tap(find.byKey(const Key('add_provider_filter_chat')));
      await _wait(tester);
      expect(find.byKey(const Key('add_provider_pick_row_deepgram')), findsNothing);
      expect(find.byKey(const Key('add_provider_pick_row_groq')), findsOneWidget);
      await _tap(tester, find.byKey(const Key('add_provider_close')));
    });

    testWidgets('Arabic pick list shows the approved Deepgram text', (
      tester,
    ) async {
      final fake = _AddFakeClient();
      await _openSheet(tester, fake: fake, locale: 'ar');
      final l10n = AppLocalizations.of(
        tester.element(find.byKey(const Key('add_provider_sheet'))),
      )!;
      expect(find.text(l10n.addProviderStreamingTranscriptionSubtitle), findsOneWidget);
      await _tap(tester, find.byKey(const Key('add_provider_close')));
    });

    testWidgets(
      'Deepgram last step: no chat model, Use sends streaming, Done is inert',
      (tester) async {
        final fake = _AddFakeClient(
          instances: [
            _instance(
              id: 'default',
              templateId: 'openrouter',
              displayName: 'OpenRouter',
              isDefault: true,
            ),
          ],
        );
        final sent = <String>[];
        await _openSheet(
          tester,
          fake: fake,
          tasks: tasks(),
          supportsDictationSourceSelection: true,
          onUseTranscriptionSource: (id, mode) async {
            sent.add('$id:$mode');
            return true;
          },
        );
        await _openPick(tester, 'deepgram');
        expect(find.byKey(const Key('add_provider_where_key')), findsOneWidget);
        await tester.enterText(
          find.byKey(const Key('add_provider_api_key_field')),
          'plain words key',
        );
        await _tap(tester, find.byKey(const Key('add_provider_connect_button')));

        // No chat model step at all: no model row, no chat row.
        expect(find.byKey(const Key('add_provider_done_model_row')), findsNothing);
        expect(find.byKey(const Key('add_provider_done_chat_row')), findsNothing);
        expect(find.byKey(const Key('add_provider_use_chat')), findsNothing);
        expect(find.byKey(const Key('add_provider_manual_model_field')), findsNothing);
        // Only the transcription row, with the source in use.
        expect(find.byKey(const Key('add_provider_done_transcription_row')), findsOneWidget);
        expect(find.text('Transcription'), findsOneWidget);
        expect(find.text('Now: Whisper internal'), findsOneWidget);
        expect(fake.modelRefreshCalls, isEmpty);

        await _tap(tester, find.byKey(const Key('add_provider_use_transcription')));
        expect(sent, ['inst-1:streaming']);
        expect(find.byKey(const Key('add_provider_use_transcription')), findsNothing);

        await _tap(tester, find.byKey(const Key('add_provider_done_button')));
        await tester.pump(const Duration(milliseconds: 400));
        expect(find.byKey(const Key('add_provider_sheet')), findsNothing);
        // Done changed nothing about chat, and the connection survived.
        expect(fake.setDefaultIds, isEmpty);
        expect(fake.removedIds, isEmpty);
        expect(fake.instances.any((i) => i.templateId == 'deepgram'), isTrue);
      },
    );

    testWidgets('Groq last step gains the transcription row beside chat', (
      tester,
    ) async {
      final fake = _AddFakeClient(
        instances: [
          _instance(
            id: 'default',
            templateId: 'openrouter',
            displayName: 'OpenRouter',
            isDefault: true,
          ),
        ],
      );
      final sent = <String>[];
      await _openSheet(
        tester,
        fake: fake,
        tasks: tasks(),
        supportsDictationSourceSelection: true,
        onUseTranscriptionSource: (id, mode) async {
          sent.add('$id:$mode');
          return true;
        },
      );
      await _openPick(tester, 'groq');
      await tester.enterText(
        find.byKey(const Key('add_provider_api_key_field')),
        'plain words key',
      );
      await _tap(tester, find.byKey(const Key('add_provider_connect_button')));

      expect(find.byKey(const Key('add_provider_done_model_row')), findsOneWidget);
      expect(find.byKey(const Key('add_provider_done_chat_row')), findsOneWidget);
      expect(find.byKey(const Key('add_provider_done_transcription_row')), findsOneWidget);
      expect(find.text('Now: Whisper internal'), findsOneWidget);
      expect(
        find.textContaining('sends your voice to Groq'),
        findsOneWidget,
      );

      await _tap(tester, find.byKey(const Key('add_provider_use_transcription')));
      expect(sent, ['inst-1:batch']);
      await _tap(tester, find.byKey(const Key('add_provider_done_button')));
      await tester.pump(const Duration(milliseconds: 400));
      expect(fake.removedIds, isEmpty);
    });

    testWidgets('without the Agent capability there is no transcription row', (
      tester,
    ) async {
      final fake = _AddFakeClient();
      await _openSheet(
        tester,
        fake: fake,
        tasks: tasks(),
        supportsDictationSourceSelection: false,
        onUseTranscriptionSource: (id, mode) async => true,
      );
      await _openPick(tester, 'deepgram');
      await tester.enterText(
        find.byKey(const Key('add_provider_api_key_field')),
        'plain words key',
      );
      await _tap(tester, find.byKey(const Key('add_provider_connect_button')));
      expect(find.byKey(const Key('add_provider_done_transcription_row')), findsNothing);
      expect(find.byKey(const Key('add_provider_done_model_row')), findsNothing);
      await _tap(tester, find.byKey(const Key('add_provider_done_button')));
      await tester.pump(const Duration(milliseconds: 400));
      expect(fake.setDefaultIds, isEmpty);
      expect(fake.removedIds, isEmpty);
    });

    // Review 1281 point 2: a non-definitive key-check cause (Agent offline /
    // provider 503) is shown on the last step in its own existing words,
    // with retry — never as a refused key, never as a manufactured success.
    for (final (name, failure, words) in [
      (
        'no network',
        {
          'kind': 'network',
          'message': 'Could not reach the provider endpoint',
          'endpoint': 'https://api.deepgram.com/v1/projects',
          'definitive': false,
        },
        'could not be reached',
      ),
      (
        'provider 503',
        {
          'kind': 'server_error',
          'status_code': 503,
          'message': 'The provider reported a server error',
          'endpoint': 'https://api.deepgram.com/v1/projects',
          'definitive': false,
        },
        'server error',
      ),
    ]) {
      testWidgets('Deepgram last step shows the $name cause and retries', (tester) async {
        final fake = _AddFakeClient()..testFailure = failure;
        final sent = <String>[];
        await _openSheet(
          tester,
          fake: fake,
          tasks: tasks(),
          supportsDictationSourceSelection: true,
          onUseTranscriptionSource: (id, mode) async {
            sent.add('$id:$mode');
            return true;
          },
        );
        await _openPick(tester, 'deepgram');
        await tester.enterText(
          find.byKey(const Key('add_provider_api_key_field')),
          'plain words key',
        );
        await _tap(tester, find.byKey(const Key('add_provider_connect_button')));
        final callsBeforeRetry = fake.testCalls;

        expect(find.textContaining(words), findsOneWidget);
        expect(find.byKey(const Key('add_provider_api_key_field')), findsNothing);
        expect(find.byKey(const Key('add_provider_manual_model_field')), findsNothing);
        expect(find.byKey(const Key('add_provider_done_chat_row')), findsNothing);
        expect(find.byKey(const Key('add_provider_done_transcription_row')), findsOneWidget);
        expect(find.byKey(const Key('add_provider_reload_models')), findsOneWidget);
        final use = find.byKey(const Key('add_provider_use_transcription'));
        expect(tester.widget<OutlinedButton>(use).onPressed, isNull);
        expect(sent, isEmpty);

        fake.testFailure = null;
        await _tap(tester, find.byKey(const Key('add_provider_reload_models')));
        expect(fake.testCalls, greaterThan(callsBeforeRetry));
        expect(find.textContaining(words), findsNothing);
        expect(find.byKey(const Key('add_provider_use_transcription')), findsOneWidget);
        expect(find.byKey(const Key('add_provider_manual_model_field')), findsNothing);
      });
    }

    // Review 1281 point 6: Groq's model-list failure keeps the voice row
    // beside the chat retry/manual controls; each Use leaves the other
    // assignment untouched.
    testWidgets('Groq model failure keeps the voice row beside chat retry', (tester) async {
      final fake = _AddFakeClient()..modelListUnavailable = true;
      final sent = <String>[];
      await _openSheet(
        tester,
        fake: fake,
        tasks: tasks(),
        supportsDictationSourceSelection: true,
        onUseTranscriptionSource: (id, mode) async {
          sent.add('$id:$mode');
          return true;
        },
      );
      await _openPick(tester, 'groq');
      await tester.enterText(
        find.byKey(const Key('add_provider_api_key_field')),
        'plain words key',
      );
      await _tap(tester, find.byKey(const Key('add_provider_connect_button')));

      expect(find.byKey(const Key('add_provider_manual_model_field')), findsOneWidget);
      expect(find.byKey(const Key('add_provider_reload_models')), findsOneWidget);
      expect(find.byKey(const Key('add_provider_done_transcription_row')), findsOneWidget);

      await tester.enterText(
        find.byKey(const Key('add_provider_manual_model_field')),
        'llama-4-maverick',
      );
      await _tap(tester, find.byKey(const Key('add_provider_use_manual_model')));
      expect(sent, isEmpty);
      expect(fake.setDefaultIds, isEmpty);

      await _tap(tester, find.byKey(const Key('add_provider_use_chat')));
      expect(fake.setDefaultIds, ['inst-1']);
      expect(sent, isEmpty);

      await _tap(tester, find.byKey(const Key('add_provider_use_transcription')));
      expect(sent, ['inst-1:batch']);
      expect(fake.setDefaultIds, ['inst-1']);
    });

    // Review 1281 point 4: closing while the transcription acknowledgement
    // is still pending waits for the send (one send only); cleanup never
    // deletes the connection being selected.
    testWidgets('close during a pending transcription ack waits, sends once', (tester) async {
      final fake = _AddFakeClient();
      final gate = Completer<bool>();
      final sent = <String>[];
      await _openSheet(
        tester,
        fake: fake,
        tasks: tasks(),
        supportsDictationSourceSelection: true,
        onUseTranscriptionSource: (id, mode) {
          sent.add('$id:$mode');
          return gate.future;
        },
      );
      await _openPick(tester, 'deepgram');
      await tester.enterText(
        find.byKey(const Key('add_provider_api_key_field')),
        'plain words key',
      );
      await _tap(tester, find.byKey(const Key('add_provider_connect_button')));
      await _tap(tester, find.byKey(const Key('add_provider_use_transcription')));
      expect(sent, ['inst-1:streaming']);

      await _tap(tester, find.byKey(const Key('add_provider_close')));
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.byKey(const Key('add_provider_sheet')), findsOneWidget);
      expect(fake.removedIds, isEmpty);

      gate.complete(true);
      await tester.pump();
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(find.byKey(const Key('add_provider_sheet')), findsNothing);
      expect(sent, ['inst-1:streaming']);
      expect(fake.removedIds, isEmpty);
      expect(fake.instances.any((i) => i.templateId == 'deepgram'), isTrue);
    });
  });

  // Task 1282: first start reuses these steps inline. Desktop onboarding
  // reaches them only after the same runtime check as before, and leaves
  // only once a chat provider is ready; the phone remote-device gate is
  // the same host over Home.
  group('first start hosts (1282)', () {
    Future<_FirstStartGatewayCubit> pumpOnboarding(
      WidgetTester tester,
      _AddFakeClient fake,
    ) async {
      final gateway = _FirstStartGatewayCubit();
      await getIt.reset();
      getIt.registerSingleton<ProviderSetupClient>(fake);
      getIt.registerSingleton<DeviceConnectionCoordinator>(
        _FirstStartCoordinator(),
      );
      addTearDown(getIt.reset);
      tester.view.physicalSize = const Size(1200, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final router = GoRouter(
        initialLocation: '/onboarding',
        routes: [
          GoRoute(
            path: '/onboarding',
            builder: (_, _) => const OnboardingSetupScreen(),
          ),
          GoRoute(
            path: '/home',
            builder: (_, _) => const Scaffold(body: Text('HOME')),
          ),
        ],
      );
      await tester.pumpWidget(
        MultiBlocProvider(
          providers: [
            BlocProvider<AuthCubit>.value(value: _FirstStartAuthCubit()),
            BlocProvider<GatewayConnectionCubit>.value(value: gateway),
            BlocProvider<DeviceCubit>.value(value: _FirstStartDeviceCubit()),
          ],
          child: MaterialApp.router(
            theme: AppThemes.dark,
            routerConfig: router,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: const [Locale('en'), Locale('ar')],
          ),
        ),
      );
      await _wait(tester, steps: 20);
      return gateway;
    }

    Future<({_FirstStartDeviceCubit device, _FirstStartGatewayCubit gateway})> pumpGate(
      WidgetTester tester,
      _AddFakeClient fake, {
      required ValueChanged<ProviderReadinessDto> onReady,
      required VoidCallback onSkip,
    }) async {
      final deviceCubit = _FirstStartDeviceCubit();
      final gatewayCubit = _FirstStartGatewayCubit();
      await getIt.reset();
      getIt.registerSingleton<ProviderSetupClient>(fake);
      addTearDown(getIt.reset);
      tester.view.physicalSize = const Size(402, 874);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MultiBlocProvider(
          providers: [
            BlocProvider<DeviceCubit>.value(value: deviceCubit),
            BlocProvider<GatewayConnectionCubit>.value(value: gatewayCubit),
          ],
          child: MaterialApp(
            theme: AppThemes.dark,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: const [Locale('en'), Locale('ar')],
            home: Scaffold(
              body: Stack(
                children: [
                  ProviderSetupGate(
                    device: DeviceConfig(id: 'phone-device', name: 'Pixel'),
                    onReady: onReady,
                    onSkip: onSkip,
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await _wait(tester, steps: 20);
      return (device: deviceCubit, gateway: gatewayCubit);
    }

    Future<void> connectGroq(WidgetTester tester, String template) async {
      await _openPick(tester, template);
      await tester.enterText(
        find.byKey(const Key('add_provider_api_key_field')),
        'good-key',
      );
      await _tap(tester, find.byKey(const Key('add_provider_connect_button')));
    }

    testWidgets('desktop first start ends at home only when chat is ready', (
      tester,
    ) async {
      final fake = _AddFakeClient()..runtimeReadyFromInstances = true;
      await pumpOnboarding(tester, fake);
      expect(find.byType(AddProviderFlow), findsOneWidget);
      expect(find.text('HOME'), findsNothing);
      await connectGroq(tester, 'groq');
      await _tap(tester, find.byKey(const Key('add_provider_done_button')));
      await _wait(tester, steps: 30);
      expect(find.text('HOME'), findsOneWidget);
    });

    testWidgets('transcription-only Done does not end desktop first start', (
      tester,
    ) async {
      final fake = _AddFakeClient()..runtimeReadyFromInstances = true;
      await pumpOnboarding(tester, fake);
      await connectGroq(tester, 'deepgram');
      await _tap(tester, find.byKey(const Key('add_provider_done_button')));
      await _wait(tester, steps: 30);
      expect(find.text('HOME'), findsNothing);
      expect(find.byType(OnboardingSetupScreen), findsOneWidget);
      expect(find.byKey(const Key('add_provider_pick_row_groq')), findsOneWidget);
    });

    testWidgets('closing the steps at first start restarts them, never home', (
      tester,
    ) async {
      final fake = _AddFakeClient()..runtimeReadyFromInstances = true;
      await pumpOnboarding(tester, fake);
      // The pick step has no close on desktop (1282 review); closing from
      // the connect step restarts the steps at pick, never home.
      await _openPick(tester, 'groq');
      await _tap(tester, find.byKey(const Key('add_provider_close')));
      await _wait(tester, steps: 30);
      expect(find.text('HOME'), findsNothing);
      expect(find.byType(OnboardingSetupScreen), findsOneWidget);
      expect(find.byKey(const Key('add_provider_pick_row_groq')), findsOneWidget);
    });

    testWidgets('phone remote-device gate ends only when chat is ready', (
      tester,
    ) async {
      final fake = _AddFakeClient()..runtimeReadyFromInstances = true;
      ProviderReadinessDto? ready;
      await pumpGate(
        tester,
        fake,
        onReady: (value) => ready = value,
        onSkip: () {},
      );
      expect(find.byType(AddProviderFlow), findsOneWidget);
      await connectGroq(tester, 'groq');
      await _tap(tester, find.byKey(const Key('add_provider_done_button')));
      await _wait(tester, steps: 30);
      expect(ready?.runtimeReady, isTrue);
    });

    // Moved from provider_setup_flow_test (1282): the suggested unique
    // name and the duplicate block now live in the connect step.
    testWidgets('connect step suggests a unique name and blocks duplicates', (
      tester,
    ) async {
      final fake = _AddFakeClient(
        instances: [_instance(id: 'g1', templateId: 'groq', displayName: 'Groq')],
      );
      await _openSheet(tester, fake: fake);
      await _openPick(tester, 'groq');
      expect(
        tester.widget<TextField>(find.byKey(const Key('add_provider_name_field'))).controller?.text,
        'Groq 2',
      );
      await tester.enterText(
        find.byKey(const Key('add_provider_name_field')),
        'Groq',
      );
      await tester.enterText(
        find.byKey(const Key('add_provider_api_key_field')),
        'good-key',
      );
      await _tap(tester, find.byKey(const Key('add_provider_connect_button')));
      expect(find.text('This display name is already in use'), findsOneWidget);
      expect(fake.createCalls, isEmpty);
    });

    testWidgets('transcription-only Done does not end the phone gate', (
      tester,
    ) async {
      final fake = _AddFakeClient()..runtimeReadyFromInstances = true;
      ProviderReadinessDto? ready;
      await pumpGate(
        tester,
        fake,
        onReady: (value) => ready = value,
        onSkip: () {},
      );
      await connectGroq(tester, 'deepgram');
      await _tap(tester, find.byKey(const Key('add_provider_done_button')));
      await _wait(tester, steps: 30);
      expect(ready, isNull);
      expect(find.byKey(const Key('provider_setup_gate')), findsOneWidget);
      expect(find.byKey(const Key('add_provider_pick_row_groq')), findsOneWidget);
    });

    // 1282 review point 1: with no chat model chosen yet, Done takes the
    // shown model for chat through the Use call (one assign send).
    testWidgets('review1282 Done without Use takes chat when none is chosen', (
      tester,
    ) async {
      final fake = _AddFakeClient(
        instances: [
          _instance(
            id: 'old',
            templateId: 'openrouter',
            displayName: 'Old',
            isDefault: true,
            status: 'error',
          ),
        ],
      )..runtimeReadyFromInstances = true;
      await pumpOnboarding(tester, fake);
      await connectGroq(tester, 'groq');
      await _wait(tester, steps: 30);
      expect(find.text('Now: Not chosen yet'), findsOneWidget);
      expect(find.text('Nothing changes unless you press.'), findsNothing);
      await _tap(tester, find.byKey(const Key('add_provider_done_button')));
      await _wait(tester, steps: 30);
      expect(fake.setDefaultIds, ['inst-1']);
      expect(find.text('HOME'), findsOneWidget);
    });

    // 1282 review point 1: a failed assign on Done stays on the last step
    // with the error visible so Done can be pressed again.
    testWidgets('review1282 Done assign failure stays on the last step', (
      tester,
    ) async {
      final fake = _AddFakeClient()
        ..runtimeReadyFromInstances = true
        ..setDefaultFails = true;
      await pumpOnboarding(tester, fake);
      await connectGroq(tester, 'groq');
      await _wait(tester, steps: 30);
      await _tap(tester, find.byKey(const Key('add_provider_done_button')));
      await _wait(tester, steps: 30);
      expect(find.byKey(const Key('add_provider_done_button')), findsOneWidget);
      expect(find.text('Could not save the provider. Try again.'), findsOneWidget);
      expect(find.text('HOME'), findsNothing);
    });

    // 1282 review point 1: when a chat model is already chosen elsewhere,
    // Done keeps the approved behavior — note shown, no assign send.
    testWidgets('review1282 Done keeps approved behavior when chat chosen', (
      tester,
    ) async {
      final fake = _AddFakeClient(
        instances: [
          _instance(
            id: 'default',
            templateId: 'openrouter',
            displayName: 'OpenRouter',
            isDefault: true,
          ),
        ],
      );
      await _openSheet(
        tester,
        fake: fake,
        tasks: [
          _task('chat', providerId: 'default', providerName: 'OpenRouter', model: 'm-now'),
        ],
      );
      await _openPick(tester, 'groq');
      await tester.enterText(find.byKey(const Key('add_provider_api_key_field')), 'good-key');
      await _tap(tester, find.byKey(const Key('add_provider_connect_button')));
      await _wait(tester, steps: 20);
      expect(find.text('Nothing changes unless you press.'), findsOneWidget);
      await _tap(tester, find.byKey(const Key('add_provider_done_button')));
      await _wait(tester, steps: 20);
      await tester.pump(const Duration(milliseconds: 400));
      expect(fake.setDefaultIds, isEmpty);
      expect(find.byKey(const Key('add_provider_sheet')), findsNothing);
    });

    // 1282 review point 2: on the pick step the gate owns the only header
    // and the only close (its skip); the flow shows no second title.
    testWidgets('review1282 gate pick step has one title and one close', (
      tester,
    ) async {
      final fake = _AddFakeClient()..runtimeReadyFromInstances = true;
      await pumpGate(tester, fake, onReady: (_) {}, onSkip: () {});
      expect(find.byType(AddProviderFlow), findsOneWidget);
      final search = find.byKey(const Key('add_provider_search_field'));
      final hostTheme = Theme.of(tester.element(search));
      final container = tester.widget<Container>(find.ancestor(of: search, matching: find.byType(Container)).first);
      final decoration = container.decoration! as BoxDecoration;
      expect(decoration.color, hostTheme.colorScheme.surfaceContainer);
      expect((decoration.border! as Border).top.color, hostTheme.colorScheme.outline);
      expect(find.text('Provider setup required'), findsOneWidget);
      expect(find.text('Add provider'), findsNothing);
      expect(find.byKey(const Key('provider_setup_gate_close')), findsOneWidget);
      expect(find.byIcon(Icons.close), findsOneWidget);
    });

    // 1282 review point 2: on later steps only the step header shows (back
    // arrow + its close), and that close is the gate skip.
    testWidgets('review1282 gate later steps show only the step header', (
      tester,
    ) async {
      final fake = _AddFakeClient()..runtimeReadyFromInstances = true;
      var skips = 0;
      await pumpGate(tester, fake, onReady: (_) {}, onSkip: () => skips++);
      await _openPick(tester, 'groq');
      expect(find.text('Provider setup required'), findsNothing);
      expect(find.byKey(const Key('provider_setup_gate_close')), findsNothing);
      expect(find.byKey(const Key('add_provider_back')), findsOneWidget);
      expect(find.byKey(const Key('add_provider_close')), findsOneWidget);
      expect(find.byIcon(Icons.close), findsOneWidget);
      await _tap(tester, find.byKey(const Key('add_provider_close')));
      await _wait(tester, steps: 20);
      expect(skips, 1);
    });

    // 1282 review point 2: desktop first start shows no close on the list
    // step (it would lead nowhere), but later steps keep theirs.
    testWidgets('review1282 desktop list step has no close button', (
      tester,
    ) async {
      final fake = _AddFakeClient()..runtimeReadyFromInstances = true;
      await pumpOnboarding(tester, fake);
      expect(find.byKey(const Key('add_provider_pick_row_groq')), findsOneWidget);
      expect(find.byIcon(Icons.close), findsNothing);
      await _openPick(tester, 'groq');
      expect(find.byKey(const Key('add_provider_close')), findsOneWidget);
    });

    // 1283 block 1: one failed readiness answer after a successful save
    // keeps the finished step; the reconnect asks again and reaches Home
    // with exactly one create and one default assignment.
    testWidgets('review1283 desktop kept step retries readiness on reconnect', (
      tester,
    ) async {
      final fake = _AddFakeClient()..runtimeReadyFromInstances = true;
      final gateway = await pumpOnboarding(tester, fake);
      await connectGroq(tester, 'groq');
      await _wait(tester, steps: 30);
      fake.runtimeCheckFailuresRemaining = 1;
      await _tap(tester, find.byKey(const Key('add_provider_done_button')));
      await _wait(tester, steps: 30);
      expect(find.byKey(const Key('add_provider_done_button')), findsOneWidget);
      expect(find.text('HOME'), findsNothing);
      expect(fake.createCalls, hasLength(1));
      expect(fake.setDefaultIds, ['inst-1']);
      gateway.emit(
        const GatewayConnectionStatus(
          localGateway: LocalGatewayStatus.connected,
          sanadGateway: SanadGatewayStatus.disconnected,
          isDesktop: true,
          actions: [],
          recommendedRoute: '/onboarding',
        ),
      );
      await _wait(tester, steps: 40);
      expect(find.text('HOME'), findsOneWidget);
      expect(fake.createCalls, hasLength(1));
      expect(fake.setDefaultIds, ['inst-1']);
    });

    // 1283 block 1 (gate): no answer keeps the finished step; pressing its
    // Done again asks again and routes through onReady.
    testWidgets('review1283 gate kept step retries readiness by Done', (
      tester,
    ) async {
      final fake = _AddFakeClient()..runtimeReadyFromInstances = true;
      ProviderReadinessDto? ready;
      var skips = 0;
      await pumpGate(
        tester,
        fake,
        onReady: (value) => ready = value,
        onSkip: () => skips++,
      );
      await connectGroq(tester, 'groq');
      await _wait(tester, steps: 30);
      fake.runtimeCheckFailuresRemaining = 1;
      await _tap(tester, find.byKey(const Key('add_provider_done_button')));
      await _wait(tester, steps: 30);
      expect(ready, isNull);
      expect(skips, 0);
      expect(find.byKey(const Key('add_provider_done_button')), findsOneWidget);
      await _tap(tester, find.byKey(const Key('add_provider_done_button')));
      await _wait(tester, steps: 30);
      expect(ready?.runtimeReady, isTrue);
      expect(skips, 0);
      expect(fake.createCalls, hasLength(1));
      expect(fake.setDefaultIds, ['inst-1']);
    });

    // 1283 block 2: Use then X on the gate's last step settles through the
    // readiness check to onReady, never the skip.
    testWidgets('review1283 gate Use then X routes to onReady', (tester) async {
      final fake = _AddFakeClient()..runtimeReadyFromInstances = true;
      ProviderReadinessDto? ready;
      var skips = 0;
      await pumpGate(
        tester,
        fake,
        onReady: (value) => ready = value,
        onSkip: () => skips++,
      );
      await connectGroq(tester, 'groq');
      await _wait(tester, steps: 30);
      await _tap(tester, find.byKey(const Key('add_provider_use_chat')));
      await _wait(tester, steps: 30);
      await _tap(tester, find.byKey(const Key('add_provider_close')));
      await _wait(tester, steps: 40);
      expect(ready?.runtimeReady, isTrue);
      expect(skips, 0);
      expect(fake.removedIds, isEmpty);
      expect(fake.setDefaultIds, ['inst-1']);
    });

    testWidgets('gate Use then X keeps chat setup open if readiness is unanswered', (tester) async {
      final fake = _AddFakeClient()..runtimeReadyFromInstances = true;
      ProviderReadinessDto? ready;
      var skips = 0;
      await pumpGate(
        tester,
        fake,
        onReady: (value) => ready = value,
        onSkip: () => skips++,
      );
      await connectGroq(tester, 'groq');
      await _tap(tester, find.byKey(const Key('add_provider_use_chat')));
      fake.runtimeCheckFailuresRemaining = 1;
      await _tap(tester, find.byKey(const Key('add_provider_close')));
      expect(skips, 0);
      expect(ready, isNull);
      await _tap(tester, find.byKey(const Key('add_provider_done_button')));
      expect(ready?.runtimeReady, isTrue);
      expect(skips, 0);
      expect(fake.removedIds, isEmpty);
      expect(fake.createCalls, hasLength(1));
      expect(fake.setDefaultIds, ['inst-1']);
    });

    // 1283 block 2: X while the Use save is still pending waits for it
    // instead of cleaning up underneath the write.
    testWidgets('review1283 gate X waits for a pending Use save', (
      tester,
    ) async {
      final fake = _AddFakeClient()..runtimeReadyFromInstances = true;
      ProviderReadinessDto? ready;
      var skips = 0;
      await pumpGate(
        tester,
        fake,
        onReady: (value) => ready = value,
        onSkip: () => skips++,
      );
      await connectGroq(tester, 'groq');
      await _wait(tester, steps: 30);
      final gate = Completer<void>();
      fake.setDefaultGate = gate;
      await _tap(tester, find.byKey(const Key('add_provider_use_chat')));
      await tester.tap(find.byKey(const Key('add_provider_close')));
      await _wait(tester, steps: 20);
      expect(ready, isNull);
      expect(skips, 0);
      expect(fake.removedIds, isEmpty);
      expect(find.byKey(const Key('provider_setup_gate')), findsOneWidget);
      gate.complete();
      await _wait(tester, steps: 40);
      expect(ready?.runtimeReady, isTrue);
      expect(skips, 0);
      expect(fake.removedIds, isEmpty);
      expect(fake.setDefaultIds, ['inst-1']);
    });
  });

  group('shared close path and phone presentation (1477)', () {
    Future<void> dragDown(WidgetTester tester) async {
      await tester.fling(
        find.byKey(const Key('add_provider_header_title')),
        const Offset(0, 600),
        1200,
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      await _wait(tester, steps: 12);
    }

    testWidgets('pull-down close cleans up the provisional connection', (
      tester,
    ) async {
      final fake = _AddFakeClient();
      await _openSheet(tester, fake: fake);
      await _openPick(tester, 'openai-codex');
      expect(fake.instances, hasLength(1));
      await dragDown(tester);
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byKey(const Key('add_provider_sheet')), findsNothing);
      expect(fake.removedIds, ['inst-1']);
      expect(fake.instances, isEmpty);
      expect(fake.authCancelSessions, hasLength(1));
    });

    testWidgets('pull-down close waits for a running commit then keeps it', (
      tester,
    ) async {
      final fake = _AddFakeClient(
        instances: [
          _instance(
            id: 'default',
            templateId: 'openrouter',
            displayName: 'OpenRouter',
            isDefault: true,
          ),
        ],
      );
      await _openSheet(
        tester,
        fake: fake,
        tasks: [
          _task('chat', providerId: 'default', providerName: 'OpenRouter', model: 'm-now'),
        ],
      );
      await _openPick(tester, 'groq');
      await tester.enterText(find.byKey(const Key('add_provider_api_key_field')), 'good-key');
      await _tap(tester, find.byKey(const Key('add_provider_connect_button')));
      final gate = Completer<void>();
      fake.setDefaultGate = gate;
      await _tap(tester, find.byKey(const Key('add_provider_use_chat')));
      await dragDown(tester);
      expect(find.byKey(const Key('add_provider_sheet')), findsOneWidget);
      // A second pull while the commit still runs must not slip past the
      // close path either.
      await dragDown(tester);
      expect(find.byKey(const Key('add_provider_sheet')), findsOneWidget);
      await dragDown(tester);
      expect(
        find.byKey(const Key('add_provider_sheet')),
        findsOneWidget,
        reason: 'repeated pulls must keep waiting for the save',
      );
      gate.complete();
      await _wait(tester, steps: 12);
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byKey(const Key('add_provider_sheet')), findsNothing);
      expect(fake.removedIds, isEmpty);
      expect(fake.instances.firstWhere((i) => i.id == 'inst-1').isDefault, isTrue);
      expect(fake.secrets['inst-1'], 'good-key');
    });

    testWidgets('repeated barrier taps and system back wait for a running Use commit', (
      tester,
    ) async {
      final fake = _AddFakeClient(
        instances: [
          _instance(
            id: 'default',
            templateId: 'openrouter',
            displayName: 'OpenRouter',
            isDefault: true,
          ),
        ],
      );
      await _openSheet(
        tester,
        fake: fake,
        tasks: [
          _task('chat', providerId: 'default', providerName: 'OpenRouter', model: 'm-now'),
        ],
      );
      await _openPick(tester, 'groq');
      await tester.enterText(find.byKey(const Key('add_provider_api_key_field')), 'good-key');
      await _tap(tester, find.byKey(const Key('add_provider_connect_button')));
      final gate = Completer<void>();
      fake.setDefaultGate = gate;
      await _tap(tester, find.byKey(const Key('add_provider_use_chat')));
      final sheet = find.byKey(const Key('add_provider_sheet'));
      for (var i = 0; i < 3; i++) {
        await tester.tapAt(const Offset(8, 8));
        await _wait(tester, steps: 6);
        expect(sheet, findsOneWidget, reason: 'barrier tap $i must wait');
      }
      for (var i = 0; i < 3; i++) {
        await tester.binding.handlePopRoute();
        await _wait(tester, steps: 6);
        expect(sheet, findsOneWidget, reason: 'system back $i must wait');
      }
      gate.complete();
      await _wait(tester, steps: 12);
      await tester.pump(const Duration(milliseconds: 400));
      expect(sheet, findsNothing);
      expect(fake.removedIds, isEmpty);
      expect(fake.instances.firstWhere((i) => i.id == 'inst-1').isDefault, isTrue);
      expect(fake.secrets['inst-1'], 'good-key');
      expect(fake.setDefaultIds, hasLength(1));
    });

    testWidgets('repeated pulls wait for a running Done save', (tester) async {
      final fake = _AddFakeClient();
      await _openSheet(tester, fake: fake);
      await _openPick(tester, 'groq');
      await tester.enterText(find.byKey(const Key('add_provider_api_key_field')), 'good-key');
      await _tap(tester, find.byKey(const Key('add_provider_connect_button')));
      final gate = Completer<void>();
      fake.setDefaultGate = gate;
      await _tap(tester, find.byKey(const Key('add_provider_done_button')));
      final sheet = find.byKey(const Key('add_provider_sheet'));
      for (var i = 0; i < 3; i++) {
        await dragDown(tester);
        expect(sheet, findsOneWidget, reason: 'pull $i must wait for Done');
      }
      for (var i = 0; i < 2; i++) {
        await tester.tapAt(const Offset(8, 8));
        await _wait(tester, steps: 6);
        expect(sheet, findsOneWidget, reason: 'Done barrier tap $i must wait');
      }
      for (var i = 0; i < 2; i++) {
        await tester.binding.handlePopRoute();
        await _wait(tester, steps: 6);
        expect(sheet, findsOneWidget, reason: 'Done system back $i must wait');
      }
      gate.complete();
      await _wait(tester, steps: 12);
      await tester.pump(const Duration(milliseconds: 400));
      expect(sheet, findsNothing);
      expect(fake.removedIds, isEmpty);
      expect(fake.instances.firstWhere((i) => i.id == 'inst-1').isDefault, isTrue);
      expect(fake.setDefaultIds, hasLength(1));
    });

    testWidgets('after closing, the next back press reaches the page below', (tester) async {
      final fake = _AddFakeClient();
      await _openSheetOverPage(tester, fake: fake);
      expect(find.byKey(const Key('add_provider_sheet')), findsOneWidget);
      await _tap(tester, find.byKey(const Key('add_provider_close')));
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byKey(const Key('add_provider_sheet')), findsNothing);
      expect(find.byKey(const Key('page_below')), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 1000));
      expect(find.byKey(const Key('page_below')), findsNothing);
    });

    testWidgets('a sheet disposed while closing leaves the next back to the page below', (
      tester,
    ) async {
      final fake = _AddFakeClient();
      await _openSheetOverPage(tester, fake: fake);
      await _openPick(tester, 'openai-codex');
      final gate = Completer<void>();
      fake.firstRemoveGate = gate;
      await tester.tap(find.byKey(const Key('add_provider_close')));
      await _wait(tester, steps: 4);
      expect(fake.removedIds, ['inst-1']);
      final route = ModalRoute.of(
        tester.element(find.byKey(const Key('add_provider_sheet'))),
      )!;
      Navigator.of(tester.element(find.byKey(const Key('page_below'))))
          .removeRoute(route);
      await tester.pump();
      expect(find.byKey(const Key('add_provider_sheet')), findsNothing);
      gate.complete();
      await _wait(tester, steps: 12);
      expect(find.byKey(const Key('page_below')), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 1000));
      expect(find.byKey(const Key('page_below')), findsNothing);
    });

    testWidgets('pull-down close with a failed delete keeps the window and retries', (
      tester,
    ) async {
      final fake = _AddFakeClient();
      await _openSheet(tester, fake: fake);
      await _openPick(tester, 'groq');
      await tester.enterText(find.byKey(const Key('add_provider_api_key_field')), 'good-key');
      await _tap(tester, find.byKey(const Key('add_provider_connect_button')));
      fake.removeError = StateError('offline');
      await dragDown(tester);
      expect(find.text('Could not remove the incomplete provider. Try again.'), findsOneWidget);
      expect(find.byKey(const Key('add_provider_sheet')), findsOneWidget);
      expect(fake.instances.map((i) => i.id), contains('inst-1'));
      fake.removeError = null;
      await dragDown(tester);
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byKey(const Key('add_provider_sheet')), findsNothing);
      expect(fake.instances, isEmpty);
    });

    testWidgets('tapping outside and system back run the same close path', (
      tester,
    ) async {
      final barrierFake = _AddFakeClient();
      await _openSheet(tester, fake: barrierFake);
      await _openPick(tester, 'openai-codex');
      await tester.tapAt(const Offset(8, 8));
      await _wait(tester, steps: 12);
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byKey(const Key('add_provider_sheet')), findsNothing);
      expect(barrierFake.removedIds, ['inst-1']);
      expect(barrierFake.instances, isEmpty);

      final backFake = _AddFakeClient();
      await _openSheet(tester, fake: backFake);
      await _openPick(tester, 'openai-codex');
      await tester.binding.handlePopRoute();
      await _wait(tester, steps: 12);
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byKey(const Key('add_provider_sheet')), findsNothing);
      expect(backFake.removedIds, ['inst-1']);
      expect(backFake.instances, isEmpty);
    });

    Future<void> expectPullDoesNotRise(
      WidgetTester tester, {
      int frames = 20,
    }) async {
      final sheet = find.byKey(const Key('add_provider_sheet'));
      if (sheet.evaluate().isEmpty) return;
      var previous = tester.getTopLeft(sheet).dy;
      for (var i = 0; i < frames; i++) {
        await tester.pump(const Duration(milliseconds: 16));
        if (sheet.evaluate().isEmpty) return;
        final y = tester.getTopLeft(sheet).dy;
        expect(
          y,
          greaterThanOrEqualTo(previous - 0.01),
          reason: 'sheet rose from $previous to $y at frame $i',
        );
        previous = y;
      }
    }

    testWidgets('pull-down on a protected attempt never rises while cleanup closes it', (
      tester,
    ) async {
      final fake = _AddFakeClient();
      await _openSheet(tester, fake: fake);
      await _openPick(tester, 'openai-codex');
      expect(fake.instances, hasLength(1));
      final gate = Completer<void>();
      fake.firstRemoveGate = gate;
      final sheet = find.byKey(const Key('add_provider_sheet'));
      await tester.fling(
        find.byKey(const Key('add_provider_header_title')),
        const Offset(0, 600),
        1200,
      );
      expect(sheet, findsOneWidget);
      await expectPullDoesNotRise(tester, frames: 10);
      gate.complete();
      await expectPullDoesNotRise(tester, frames: 30);
      await _wait(tester, steps: 12);
      expect(sheet, findsNothing);
      expect(fake.removedIds, ['inst-1']);
      expect(fake.instances, isEmpty);
    });

    testWidgets('pull-down on the list step closes like the other picker windows', (
      tester,
    ) async {
      final fake = _AddFakeClient();
      await _openSheet(tester, fake: fake);
      final sheet = find.byKey(const Key('add_provider_sheet'));
      await tester.fling(
        find.byKey(const Key('add_provider_header_title')),
        const Offset(0, 600),
        1200,
      );
      await expectPullDoesNotRise(tester, frames: 30);
      await _wait(tester, steps: 12);
      expect(sheet, findsNothing);
      expect(fake.removedIds, isEmpty);
    });

    testWidgets('returning to the list removes the dismiss guard', (tester) async {
      final fake = _AddFakeClient();
      await _openSheet(tester, fake: fake);
      await _openPick(tester, 'groq');
      await _tap(tester, find.byKey(const Key('add_provider_back')));
      expect(find.byKey(const Key('add_provider_pick_row_groq')), findsOneWidget);
      final sheet = find.byKey(const Key('add_provider_sheet'));
      await tester.fling(
        find.byKey(const Key('add_provider_header_title')),
        const Offset(0, 600),
        1200,
      );
      await expectPullDoesNotRise(tester, frames: 30);
      await _wait(tester, steps: 12);
      expect(sheet, findsNothing);
      expect(fake.removedIds, isEmpty);
    });
  });

  group('first open caches templates and connections per device (1477)', () {
    testWidgets('second opening shows the last list at once and refreshes silently', (
      tester,
    ) async {
      final fake = _AddFakeClient(
        instances: [_instance(id: 'g1', templateId: 'groq', displayName: 'Groq')],
      );
      await _openSheet(tester, fake: fake);
      expect(find.byKey(const Key('add_provider_pick_row_groq')), findsOneWidget);
      expect(find.textContaining('Already added'), findsWidgets);
      await _tap(tester, find.byKey(const Key('add_provider_close')));
      await tester.pump(const Duration(milliseconds: 400));
      fake.instances.add(_instance(id: 'g2', templateId: 'groq', displayName: 'Groq 2'));
      final gate = Completer<void>();
      fake.instancesGate = gate;
      await _openSheet(tester, fake: fake);
      expect(find.byKey(const Key('add_provider_loading')), findsNothing);
      expect(find.byKey(const Key('add_provider_pick_row_groq')), findsOneWidget);
      // Still the remembered one-account list while the silent refresh runs.
      expect(find.textContaining('Already added'), findsWidgets);
      expect(find.textContaining('You have 2 accounts'), findsNothing);
      final callsBefore = fake.instancesCalls;
      expect(callsBefore, greaterThan(0));
      gate.complete();
      fake.instancesGate = null;
      await _wait(tester, steps: 12);
      expect(find.textContaining('You have 2 accounts'), findsOneWidget);
      await _tap(tester, find.byKey(const Key('add_provider_close')));
      await tester.pump(const Duration(milliseconds: 400));
      fake.instances.removeWhere((instance) => instance.templateId == 'groq');
      final secondGate = Completer<void>();
      fake.instancesGate = secondGate;
      await _openSheet(tester, fake: fake);
      expect(find.textContaining('You have 2 accounts'), findsOneWidget);
      secondGate.complete();
      fake.instancesGate = null;
      await _wait(tester, steps: 12);
      expect(find.textContaining('You have 2 accounts'), findsNothing);
      expect(find.textContaining('Already added'), findsNothing);
      await _tap(tester, find.byKey(const Key('add_provider_close')));
    });

    testWidgets('a second opening with an initial template opens it from the remembered list', (
      tester,
    ) async {
      final fake = _AddFakeClient(
        instances: [_instance(id: 'g1', templateId: 'groq', displayName: 'Groq')],
      );
      await _openSheet(tester, fake: fake);
      expect(find.byKey(const Key('add_provider_pick_row_groq')), findsOneWidget);
      await _tap(tester, find.byKey(const Key('add_provider_close')));
      await tester.pump(const Duration(milliseconds: 400));

      await _openSheet(tester, fake: fake, initialTemplateId: 'groq');
      expect(find.byKey(const Key('add_provider_api_key_field')), findsOneWidget);
      expect(find.byKey(const Key('add_provider_pick_row_groq')), findsNothing);
      await _tap(tester, find.byKey(const Key('add_provider_close')));
    });

    testWidgets('a second opening with an initial template opens it when the refresh fails', (
      tester,
    ) async {
      final fake = _AddFakeClient(
        instances: [_instance(id: 'g1', templateId: 'groq', displayName: 'Groq')],
      );
      await _openSheet(tester, fake: fake);
      expect(find.byKey(const Key('add_provider_pick_row_groq')), findsOneWidget);
      await _tap(tester, find.byKey(const Key('add_provider_close')));
      await tester.pump(const Duration(milliseconds: 400));

      fake.templatesError = StateError('offline');
      await _openSheet(tester, fake: fake, initialTemplateId: 'groq');
      expect(find.byKey(const Key('add_provider_api_key_field')), findsOneWidget);
      expect(find.byKey(const Key('add_provider_pick_row_groq')), findsNothing);
      await _tap(tester, find.byKey(const Key('add_provider_close')));
    });

    testWidgets('a read started before sign-out cannot warm the retained device cache', (
      tester,
    ) async {
      final device = DeviceConfig(id: 'device-a', name: 'A');
      final gate = Completer<void>();
      final fake = _AddFakeClient(
        instances: [_instance(id: 'old-groq', templateId: 'groq', displayName: 'Old Groq')],
      )..instancesGate = gate;
      fake.retainPickerDevices({device.canonicalDeviceKey});
      await _openSheet(tester, fake: fake, device: device);
      expect(find.byKey(const Key('add_provider_loading')), findsOneWidget);
      fake.retainPickerDevices({device.canonicalDeviceKey}, reset: true);
      gate.complete();
      await _wait(tester, steps: 12);
      await _tap(tester, find.byKey(const Key('add_provider_close')));
      await tester.pump(const Duration(milliseconds: 400));
      fake.instances.clear();
      final freshGate = Completer<void>();
      fake.instancesGate = freshGate;
      await _openSheet(tester, fake: fake, device: device);
      expect(
        find.byKey(const Key('add_provider_loading')),
        findsOneWidget,
        reason: 'the answer from the previous session must not be remembered',
      );
      freshGate.complete();
      await _wait(tester, steps: 12);
    });

    testWidgets('a read started before removal and re-add cannot warm the device cache', (
      tester,
    ) async {
      final device = DeviceConfig(id: 'device-a', name: 'A');
      final key = device.canonicalDeviceKey;
      final gate = Completer<void>();
      final fake = _AddFakeClient(
        instances: [_instance(id: 'old-groq', templateId: 'groq', displayName: 'Old Groq')],
      )..instancesGate = gate;
      fake.retainPickerDevices({key});
      await _openSheet(tester, fake: fake, device: device);
      expect(find.byKey(const Key('add_provider_loading')), findsOneWidget);
      fake.retainPickerDevices(const {});
      fake.retainPickerDevices({key});
      gate.complete();
      await _wait(tester, steps: 12);
      await _tap(tester, find.byKey(const Key('add_provider_close')));
      await tester.pump(const Duration(milliseconds: 400));
      fake.instances.clear();
      final freshGate = Completer<void>();
      fake.instancesGate = freshGate;
      await _openSheet(tester, fake: fake, device: device);
      expect(
        find.byKey(const Key('add_provider_loading')),
        findsOneWidget,
        reason: 'the answer from before removal and re-add must not be remembered',
      );
      freshGate.complete();
      await _wait(tester, steps: 12);
    });

    testWidgets('a failed silent refresh keeps the cached list', (tester) async {
      final fake = _AddFakeClient(
        instances: [_instance(id: 'g1', templateId: 'groq', displayName: 'Groq')],
      );
      await _openSheet(tester, fake: fake);
      expect(find.byKey(const Key('add_provider_pick_row_groq')), findsOneWidget);
      await _tap(tester, find.byKey(const Key('add_provider_close')));
      await tester.pump(const Duration(milliseconds: 400));
      final before = fake.templatesCalls;
      fake.templatesError = StateError('offline');
      await _openSheet(tester, fake: fake);
      expect(fake.templatesCalls, greaterThan(before));
      expect(find.byKey(const Key('add_provider_loading')), findsNothing);
      expect(find.byKey(const Key('add_provider_load_error')), findsNothing);
      expect(find.byKey(const Key('add_provider_pick_row_groq')), findsOneWidget);
      await _tap(tester, find.byKey(const Key('add_provider_close')));
    });

    testWidgets('the cached list of one device never shows for another', (
      tester,
    ) async {
      final fake = _AddFakeClient(
        instances: [_instance(id: 'g1', templateId: 'groq', displayName: 'Groq')],
      );
      await _openSheet(tester, fake: fake, device: DeviceConfig(id: 'device-a', name: 'A'));
      expect(find.byKey(const Key('add_provider_pick_row_groq')), findsOneWidget);
      await _tap(tester, find.byKey(const Key('add_provider_close')));
      await tester.pump(const Duration(milliseconds: 400));
      final gate = Completer<void>();
      fake.instancesGate = gate;
      await _openSheet(tester, fake: fake, device: DeviceConfig(id: 'device-b', name: 'B'));
      expect(find.byKey(const Key('add_provider_loading')), findsOneWidget);
      expect(find.byKey(const Key('add_provider_pick_row_groq')), findsNothing);
      gate.complete();
      fake.instancesGate = null;
      await _wait(tester, steps: 12);
      expect(find.byKey(const Key('add_provider_pick_row_groq')), findsOneWidget);
      await _tap(tester, find.byKey(const Key('add_provider_close')));
    });
  });

  group('initial ability on the pick list (1477)', () {
    List<ProviderTemplateDto> allAbilityTemplates() => [
      ..._templates(),
      _template(
        name: 'voice-cloud',
        displayName: 'Voice Cloud',
        abilities: const [
          ProviderAbilityDeclarationDto(ability: 'read_aloud', wire: 'http'),
        ],
      ),
      _template(
        name: 'image-cloud',
        displayName: 'Image Cloud',
        abilities: const [
          ProviderAbilityDeclarationDto(ability: 'image_generation', wire: 'http'),
        ],
      ),
    ];

    testWidgets('opens on the requested filter and lets the user switch away', (
      tester,
    ) async {
      final fake = _AddFakeClient(templates: allAbilityTemplates());
      await _openSheet(tester, fake: fake, initialAbility: 'read_aloud');
      expect(find.byKey(const Key('add_provider_pick_row_voice-cloud')), findsOneWidget);
      expect(find.byKey(const Key('add_provider_pick_row_groq')), findsNothing);
      AddProviderChip chipFor(String id) => tester.widget<AddProviderChip>(
        find.ancestor(
          of: find.byKey(Key('add_provider_filter_$id')),
          matching: find.byType(AddProviderChip),
        ),
      );
      expect(chipFor('read_aloud').selected, isTrue);
      await _tap(tester, find.byKey(const Key('add_provider_filter_all')));
      expect(find.byKey(const Key('add_provider_pick_row_groq')), findsOneWidget);
      expect(find.byKey(const Key('add_provider_pick_row_voice-cloud')), findsOneWidget);
      expect(chipFor('all').selected, isTrue);
      await _tap(tester, find.byKey(const Key('add_provider_close')));
    });

    testWidgets('the chosen chip is visible in the scrolled row in both directions', (
      tester,
    ) async {
      for (final locale in const ['en', 'ar']) {
        final fake = _AddFakeClient(templates: allAbilityTemplates());
        await _openSheet(
          tester,
          fake: fake,
          locale: locale,
          width: 360,
          initialAbility: 'image_generation',
        );
        final chip = find.byKey(const Key('add_provider_filter_image_generation'));
        expect(chip, findsOneWidget);
        expect(chip.hitTestable(), findsOneWidget, reason: 'locale $locale');
        final rect = tester.getRect(chip);
        expect(rect.left, greaterThanOrEqualTo(0), reason: 'locale $locale');
        expect(rect.right, lessThanOrEqualTo(360), reason: 'locale $locale');
        expect(find.byKey(const Key('add_provider_pick_row_image-cloud')), findsOneWidget);
        await _tap(tester, find.byKey(const Key('add_provider_close')));
        await tester.pump(const Duration(milliseconds: 400));
      }
    });
  });
}
