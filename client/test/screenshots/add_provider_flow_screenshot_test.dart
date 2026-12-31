import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/core/presentation/bloc/appearance/appearance_state.dart';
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
import 'package:sanad_client/features/settings/data/models/provider_page_dto.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:toastification/toastification.dart';

/// Plan 746c evidence: renders the three-step Add provider surface with the
/// bundled Cairo family and Material icons, takes fixed pumps only, and writes
/// each PNG into `SANAD_ADD_PROVIDER_EVIDENCE_DIR` when supplied.
const _captureKey = Key('add_provider_screenshot_capture');

Future<void>? _fontsLoaded;

Future<void> _loadFonts() async {
  final cairo = FontLoader('Cairo');
  for (final name in [
    'Cairo-Regular.ttf',
    'Cairo-Medium.ttf',
    'Cairo-SemiBold.ttf',
    'Cairo-Bold.ttf',
  ]) {
    final bytes = await File('assets/fonts/$name').readAsBytes();
    cairo.addFont(Future.value(ByteData.sublistView(bytes)));
  }
  await cairo.load();
  final flutterRoot = Platform.environment['FLUTTER_ROOT'];
  if (flutterRoot != null) {
    final icons = File(
      '$flutterRoot/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf',
    );
    if (icons.existsSync()) {
      final loader = FontLoader('MaterialIcons');
      loader.addFont(
        Future.value(ByteData.sublistView(icons.readAsBytesSync())),
      );
      await loader.load();
    }
  }
}

/// Sample user input kept as escapes so the Dart source carries no Arabic
/// literal; the UI renders it inside the Arabic locale.
const _sampleCompanyName = '\u062e\u0627\u062f\u0645 \u0627\u0644\u0634\u0631\u0643\u0629';
const _sampleDeviceName = '\u0645\u0627\u0643 \u0627\u0644\u0645\u0643\u062a\u0628';
const _sampleChatWork = 'ChatGPT \u0627\u0644\u0639\u0645\u0644';

class _EvidenceClient extends ProviderSetupClient {
  _EvidenceClient({List<ProviderInstanceDto>? instances}) : instances = List.of(instances ?? const []);

  final List<ProviderInstanceDto> instances;
  bool modelListUnavailable = false;
  bool refuseKey = false;
  AuthPollStatus pollStatus = AuthPollStatus.pending;
  int _nextId = 1;

  @override
  Future<ProviderReadinessDto> setupStatus({DeviceConfig? agent}) async =>
      const ProviderReadinessDto(hasProvider: false, runtimeReady: false);

  @override
  Future<ProviderReadinessDto> runtimeCheck({DeviceConfig? agent}) async =>
      const ProviderReadinessDto(hasProvider: false, runtimeReady: false);

  @override
  Future<List<ProviderTemplateDto>> listTemplates({DeviceConfig? agent}) async => _evidenceTemplates();

  @override
  Future<List<ProviderInstanceDto>> listInstances({DeviceConfig? agent}) async => List.of(instances);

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
    final instance = ProviderInstanceDto(
      id: 'inst-${_nextId++}',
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
      abilities: [
        for (final entry in (abilities ?? const {'chat': true}).entries)
          ProviderAbilityStateDto(
            ability: entry.key,
            enabled: entry.value,
            executable: true,
            wire: 'chat_completions',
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
    final index = instances.indexWhere((i) => i.id == providerInstanceId);
    final current = instances[index];
    final updated = _copy(
      current,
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
    instances.removeWhere((i) => i.id == providerInstanceId);
  }

  @override
  Future<void> setInstanceDefault({
    required String providerInstanceId,
    DeviceConfig? agent,
  }) async {}

  @override
  Future<Map<String, dynamic>> testInstanceConnection({
    required String providerInstanceId,
    DeviceConfig? agent,
    bool probe = true,
  }) async {
    if (refuseKey) {
      return const {
        'success': false,
        'models_count': 0,
        'failure': {'kind': 'auth', 'status_code': 401, 'definitive': true},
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
  }) async => const CredentialSummaryDto(
    authMethod: 'api_key',
    hasSecret: true,
    status: 'ready',
  );

  @override
  Future<AuthSessionDto> authStart({
    required String providerId,
    String? providerInstanceId,
    String? templateId,
    String? authMethod,
    DeviceConfig? agent,
  }) async => AuthSessionDto(
    sessionId: 'sess-1',
    flow: authMethod == 'loopback' ? 'loopback' : 'deviceCode',
    userCode: 'KDTM-4821',
    verificationUri: 'https://example.com/device',
    interval: 30,
  );

  @override
  Future<AuthPollDto> authPoll({
    required String sessionId,
    DeviceConfig? agent,
  }) async => AuthPollDto(
    status: pollStatus,
    authenticated: pollStatus == AuthPollStatus.approved,
  );

  @override
  Future<AuthPollDto> authSubmit({
    required String sessionId,
    String? code,
    DeviceConfig? agent,
  }) async => AuthPollDto(status: pollStatus);

  @override
  Future<void> authCancel({
    required String sessionId,
    DeviceConfig? agent,
  }) async {}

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
              ModelCacheModelDto(id: 'llama-3.3-70b-versatile'),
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
  }) async {}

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
  }) => ProviderInstanceDto(
    id: i.id,
    templateId: i.templateId,
    displayName: displayName ?? i.displayName,
    protocol: i.protocol,
    authMethod: i.authMethod,
    baseUrl: i.baseUrl,
    defaultModel: defaultModel ?? i.defaultModel,
    status: i.status,
    isDefault: i.isDefault,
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

ProviderTemplateDto _t(
  String name,
  String displayName, {
  String authFlow = 'api_key',
  String? place = 'cloud',
  String? docsUrl,
  String? defaultBaseUrl,
  String apiKeyRequirement = 'required',
  List<ProviderAbilityDeclarationDto> abilities = const [
    ProviderAbilityDeclarationDto(
      ability: 'chat',
      wire: 'chat_completions',
      executable: true,
    ),
  ],
  List<String> fallbackModels = const ['llama-4-maverick'],
}) => ProviderTemplateDto(
  name: name,
  displayName: displayName,
  description: '',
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
  abilities: abilities,
  place: place,
);

List<ProviderTemplateDto> _evidenceTemplates() => [
  _t('custom', 'Custom Provider', authFlow: 'custom_endpoint', place: null),
  _t(
    'opencode-go',
    'OpenCode Go',
    docsUrl: 'https://opencode.ai/auth',
    abilities: const [
      ProviderAbilityDeclarationDto(
        ability: 'chat',
        wire: 'chat_completions',
        executable: true,
      ),
      ProviderAbilityDeclarationDto(ability: 'decisions'),
    ],
  ),
  _t(
    'openai-codex',
    'ChatGPT Plus Subscription',
    authFlow: 'device_code',
    defaultBaseUrl: 'https://chatgpt.com/backend-api/codex',
  ),
  _t(
    'openai',
    'OpenAI',
    docsUrl: 'https://platform.openai.com/api-keys',
    defaultBaseUrl: 'https://api.openai.com/v1',
  ),
  _t(
    'groq',
    'Groq',
    docsUrl: 'https://console.groq.com/docs/speech-to-text',
    defaultBaseUrl: 'https://api.groq.com/openai/v1',
    fallbackModels: const ['llama-4-maverick', 'llama-3.3-70b-versatile'],
    abilities: const [
      ProviderAbilityDeclarationDto(
        ability: 'chat',
        wire: 'chat_completions',
        executable: true,
      ),
      ProviderAbilityDeclarationDto(ability: 'transcription'),
    ],
  ),
  _t(
    'ollama',
    'Ollama (Local)',
    authFlow: 'custom_endpoint',
    place: 'local',
    defaultBaseUrl: 'http://localhost:11434',
    apiKeyRequirement: 'optional',
  ),
  _t(
    'lm-studio',
    'LM Studio (Local)',
    authFlow: 'custom_endpoint',
    place: 'local',
    defaultBaseUrl: 'http://localhost:1234/v1',
    apiKeyRequirement: 'optional',
  ),
  _t(
    'llama-cpp',
    'llama.cpp (Local)',
    authFlow: 'custom_endpoint',
    place: 'local',
    defaultBaseUrl: 'http://localhost:9931/v1',
    apiKeyRequirement: 'optional',
  ),
];

ProviderInstanceDto _evidenceInstance({
  required String id,
  required String templateId,
  required String displayName,
  bool isDefault = false,
}) => ProviderInstanceDto(
  id: id,
  templateId: templateId,
  displayName: displayName,
  protocol: 'openai_compatible',
  authMethod: 'api_key',
  status: 'ready',
  isDefault: isDefault,
  configRevision: 1,
  credentialRevision: 1,
);

List<ProviderInstanceDto> _initialInstances() => [
  _evidenceInstance(
    id: 'go',
    templateId: 'opencode-go',
    displayName: 'OpenCode Go',
    isDefault: true,
  ),
  _evidenceInstance(
    id: 'codex-work',
    templateId: 'openai-codex',
    displayName: 'ChatGPT Work',
  ),
  _evidenceInstance(
    id: 'codex-personal',
    templateId: 'openai-codex',
    displayName: 'ChatGPT Personal',
  ),
];

List<ProviderPageTaskDto> _tasks() => const [
  ProviderPageTaskDto(
    ability: 'chat',
    state: 'chosen',
    executable: true,
    providerInstanceId: 'go',
    providerName: 'OpenCode Go',
    model: 'deepseek-v4-flash',
  ),
  ProviderPageTaskDto(
    ability: 'transcription',
    state: 'chosen',
    executable: true,
    providerInstanceId: 'sanad',
    providerName: 'Sanad',
    model: 'Whisper Arabic',
  ),
];

Future<void> _wait(WidgetTester tester, {int steps = 10}) async {
  for (var i = 0; i < steps; i++) {
    await tester.pump(const Duration(milliseconds: 30));
  }
}

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pump();
  await tester.tap(finder);
  await _wait(tester);
}

Future<void> _capture(
  WidgetTester tester, {
  required String fileName,
  required Locale locale,
  required Size size,
  required Future<void> Function(WidgetTester, _EvidenceClient) drive,
}) async {
  final outputDir = Platform.environment['SANAD_ADD_PROVIDER_EVIDENCE_DIR'];
  if (outputDir == null || outputDir.trim().isEmpty) {
    markTestSkipped(
      'Set SANAD_ADD_PROVIDER_EVIDENCE_DIR to write the add-provider evidence.',
    );
    return;
  }
  await tester.runAsync(() => _fontsLoaded ??= _loadFonts());
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);

  final client = _EvidenceClient(instances: _initialInstances());
  final deviceName = locale.languageCode == 'ar' ? _sampleDeviceName : 'Mac Desk';
  final cubit = ProviderSetupCubit(
    client: client,
    agent: DeviceConfig(id: 'dev-1', name: deviceName),
    showReadyState: false,
    addFlow: true,
  );
  final theme = AppThemes.themeForStyle(
    AppThemeStyle.dark,
    fontFamily: AppFontFamily.cairo,
  );
  await tester.pumpWidget(
    RepaintBoundary(
      key: _captureKey,
      child: ToastificationWrapper(
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: theme,
          locale: locale,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: const [Locale('en'), Locale('ar')],
          home: Scaffold(
            backgroundColor: theme.scaffoldBackgroundColor,
            body: Builder(
              builder: (context) => Center(
                child: Opacity(
                  opacity: 0,
                  child: TextButton(
                    key: const Key('evidence_open'),
                    onPressed: () => showAddProviderSheet(
                      context: context,
                      cubit: cubit,
                      deviceName: deviceName,
                      makeDefault: false,
                      tasks: _tasks(),
                    ),
                    child: const Text('open'),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.byKey(const Key('evidence_open')));
  await _wait(tester, steps: 12);
  await drive(tester, client);
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(_captureKey),
  );
  await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 1.0);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    final dir = Directory(outputDir)..createSync(recursive: true);
    final file = File('${dir.path}${Platform.pathSeparator}$fileName');
    await file.writeAsBytes(data!.buffer.asUint8List(), flush: true);
  });
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump();
  await cubit.close();
}

Future<void> _pick(WidgetTester tester, String templateName) async {
  await _tap(tester, find.byKey(Key('add_provider_pick_row_$templateName')));
}

Future<void> _enterKey(
  WidgetTester tester,
  String name,
  String key,
) async {
  await tester.enterText(
    find.byKey(const Key('add_provider_name_field')),
    name,
  );
  await tester.enterText(
    find.byKey(const Key('add_provider_api_key_field')),
    key,
  );
  await tester.pump();
}

Future<void> _keyRefused(WidgetTester tester, _EvidenceClient client) async {
  await _pick(tester, 'groq');
  client.refuseKey = true;
  await _enterKey(tester, 'Groq', 'sample-key');
  await _tap(tester, find.byKey(const Key('add_provider_connect_button')));
}

Future<void> _keyForm(WidgetTester tester, _EvidenceClient client) async {
  await _pick(tester, 'groq');
  await tester.enterText(
    find.byKey(const Key('add_provider_api_key_field')),
    'sample-key',
  );
  await tester.pump();
}

Future<void> _codeSignIn(WidgetTester tester, _EvidenceClient client) async {
  await _pick(tester, 'openai-codex');
  await tester.enterText(
    find.byKey(const Key('add_provider_name_field')),
    _sampleChatWork,
  );
  await tester.pump();
}

Future<void> _codeExpired(WidgetTester tester, _EvidenceClient client) async {
  await _pick(tester, 'openai-codex');
  client.pollStatus = AuthPollStatus.expired;
  await tester.pump(const Duration(seconds: 31));
  await _wait(tester, steps: 5);
}

Future<void> _localForm(WidgetTester tester, _EvidenceClient client) async {
  await _pick(tester, 'ollama');
}

Future<void> _customForm(WidgetTester tester, _EvidenceClient client) async {
  await _pick(tester, 'custom');
  await tester.enterText(
    find.byKey(const Key('add_provider_name_field')),
    _sampleCompanyName,
  );
  await tester.enterText(
    find.byKey(const Key('add_provider_base_url_field')),
    'https://llm.example.com/v1',
  );
  await tester.pump();
}

Future<void> _modelMissing(WidgetTester tester, _EvidenceClient client) async {
  await _customForm(tester, client);
  client.modelListUnavailable = true;
  await _tap(tester, find.byKey(const Key('add_provider_connect_button')));
}

Future<void> _done(WidgetTester tester, _EvidenceClient client) async {
  await _pick(tester, 'groq');
  await _enterKey(tester, 'Groq', 'sample-key');
  await _tap(tester, find.byKey(const Key('add_provider_connect_button')));
}

void main() {
  const phoneAr = Locale('ar');
  const phoneEn = Locale('en');
  const phoneSize = Size(402, 874);

  testWidgets('ar 402 pick', (tester) async {
    await _capture(
      tester,
      fileName: 'add-provider-402-ar-01-pick.png',
      locale: phoneAr,
      size: phoneSize,
      drive: (tester, client) async {},
    );
  }, timeout: const Timeout(Duration(seconds: 60)));

  testWidgets('ar 402 key form', (tester) async {
    await _capture(
      tester,
      fileName: 'add-provider-402-ar-02-key.png',
      locale: phoneAr,
      size: phoneSize,
      drive: _keyForm,
    );
  }, timeout: const Timeout(Duration(seconds: 60)));

  testWidgets('ar 402 key refused', (tester) async {
    await _capture(
      tester,
      fileName: 'add-provider-402-ar-03-key-refused.png',
      locale: phoneAr,
      size: phoneSize,
      drive: _keyRefused,
    );
  }, timeout: const Timeout(Duration(seconds: 60)));

  testWidgets('ar 402 device code', (tester) async {
    await _capture(
      tester,
      fileName: 'add-provider-402-ar-04-code.png',
      locale: phoneAr,
      size: phoneSize,
      drive: _codeSignIn,
    );
  }, timeout: const Timeout(Duration(seconds: 60)));

  testWidgets('ar 402 code expired', (tester) async {
    await _capture(
      tester,
      fileName: 'add-provider-402-ar-05-code-expired.png',
      locale: phoneAr,
      size: phoneSize,
      drive: _codeExpired,
    );
  }, timeout: const Timeout(Duration(seconds: 60)));

  testWidgets('ar 402 local server', (tester) async {
    await _capture(
      tester,
      fileName: 'add-provider-402-ar-06-local.png',
      locale: phoneAr,
      size: phoneSize,
      drive: _localForm,
    );
  }, timeout: const Timeout(Duration(seconds: 60)));

  testWidgets('ar 402 custom address', (tester) async {
    await _capture(
      tester,
      fileName: 'add-provider-402-ar-07-custom.png',
      locale: phoneAr,
      size: phoneSize,
      drive: _customForm,
    );
  }, timeout: const Timeout(Duration(seconds: 60)));

  testWidgets('ar 402 model list failure', (tester) async {
    await _capture(
      tester,
      fileName: 'add-provider-402-ar-08-model-missing.png',
      locale: phoneAr,
      size: phoneSize,
      drive: _modelMissing,
    );
  }, timeout: const Timeout(Duration(seconds: 60)));

  testWidgets('ar 402 done', (tester) async {
    await _capture(
      tester,
      fileName: 'add-provider-402-ar-09-done.png',
      locale: phoneAr,
      size: phoneSize,
      drive: _done,
    );
  }, timeout: const Timeout(Duration(seconds: 60)));

  testWidgets('en 360 key form', (tester) async {
    await _capture(
      tester,
      fileName: 'add-provider-360-en-key.png',
      locale: phoneEn,
      size: const Size(360, 800),
      drive: _keyForm,
    );
  }, timeout: const Timeout(Duration(seconds: 60)));

  testWidgets('ar desktop pick', (tester) async {
    await _capture(
      tester,
      fileName: 'add-provider-desktop-ar-1-pick.png',
      locale: phoneAr,
      size: const Size(1180, 900),
      drive: (tester, client) async {},
    );
  }, timeout: const Timeout(Duration(seconds: 60)));

  testWidgets('ar desktop done', (tester) async {
    await _capture(
      tester,
      fileName: 'add-provider-desktop-ar-3-done.png',
      locale: phoneAr,
      size: const Size(1180, 900),
      drive: _done,
    );
  }, timeout: const Timeout(Duration(seconds: 60)));
}
