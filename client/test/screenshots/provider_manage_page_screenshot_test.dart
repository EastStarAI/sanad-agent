import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/core/presentation/bloc/appearance/appearance_state.dart';
import 'package:sanad_client/core/theme/app_themes.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/provider_setup/data/models/credential_summary_dto.dart';
import 'package:sanad_client/features/provider_setup/data/models/provider_ability_set_result_dto.dart';
import 'package:sanad_client/features/provider_setup/data/models/provider_instance_dto.dart';
import 'package:sanad_client/features/provider_setup/data/models/provider_template_dto.dart';
import 'package:sanad_client/features/provider_setup/data/models/provider_usage_dto.dart';
import 'package:sanad_client/features/provider_setup/data/provider_setup_client.dart';
import 'package:sanad_client/features/provider_setup/presentation/bloc/provider_usage_cubit.dart';
import 'package:sanad_client/features/settings/presentation/widgets/settings_pages/provider_manage_page.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

/// Review captures for the provider manage page. One test per picture in the
/// task brief: Arabic 402 (three shapes, three windows, reset credit, failed
/// test, address editor key question), English 360 and Arabic desktop.
///
/// Runs only when `SANAD_SCREENSHOT_DIR` is set, loads the real Cairo family,
/// uses fixed pumps and never calls `pumpAndSettle`.
const _captureKey = Key('provider_manage_screenshot_capture');

class _ScreenshotClient extends Fake implements ProviderSetupClient {
  _ScreenshotClient({
    required List<Map<String, dynamic>> instances,
    this.templates = const [],
    this.usageSupported = true,
    this.usageSnapshot,
    this.testPayload,
  }) : instances = [
         for (final entry in instances) Map<String, dynamic>.from(entry),
       ];

  final List<Map<String, dynamic>> instances;
  final List<ProviderTemplateDto> templates;
  final bool usageSupported;
  final Map<String, dynamic>? usageSnapshot;
  final Map<String, dynamic>? testPayload;

  @override
  Future<List<ProviderTemplateDto>> listTemplates({DeviceConfig? agent}) async =>
      templates;

  @override
  Future<List<ProviderInstanceDto>> listInstances({
    DeviceConfig? agent,
  }) async => instances.map(ProviderInstanceDto.fromJson).toList();

  @override
  Future<ProviderUsageSupportDto> usageSupport({
    required List<String> providerInstanceIds,
    DeviceConfig? agent,
  }) async => ProviderUsageSupportDto(
    support: {for (final id in providerInstanceIds) id: usageSupported},
  );

  @override
  Future<ProviderUsageResultDto> usageGet({
    required String providerInstanceId,
    DeviceConfig? agent,
  }) async => ProviderUsageResultDto.fromJson({
    'status': usageSupported ? 'available' : 'unsupported',
    'provider_instance_id': providerInstanceId,
    if (usageSnapshot != null) 'snapshot': usageSnapshot,
  });

  @override
  Future<Map<String, dynamic>> testInstanceConnection({
    required String providerInstanceId,
    DeviceConfig? agent,
    bool probe = true,
  }) async =>
      testPayload ??
      {
        'success': true,
        'models_count': 14,
        'probe_state': 'passed',
        'model': 'deepseek-v4.1-flash',
        'latency_ms': 1200,
      };

  @override
  Future<CredentialSummaryDto> updateCredential({
    required String providerInstanceId,
    required String action,
    String? apiKey,
    DeviceConfig? agent,
  }) async => CredentialSummaryDto.fromJson({
    'auth_method': 'api_key',
    'configured': action != 'remove',
    'status': action == 'remove' ? 'missing' : 'authenticated',
  });

  @override
  Future<ProviderInstanceDto> updateInstance({
    required String providerInstanceId,
    String? displayName,
    String? defaultModel,
    String? baseUrl,
    String? protocol,
    int? requestsPerMinute,
    bool? allowAutoFailover,
    DeviceConfig? agent,
  }) async => ProviderInstanceDto.fromJson(
    instances.firstWhere((row) => row['id'] == providerInstanceId),
  );

  @override
  Future<ProviderInstanceDto> updateInstanceWithCredential({
    required String providerInstanceId,
    String? baseUrl,
    String? apiKey,
    String? credentialAction,
    DeviceConfig? agent,
  }) async => ProviderInstanceDto.fromJson(
    instances.firstWhere((row) => row['id'] == providerInstanceId),
  );

  @override
  Future<ProviderInstanceDto> renameInstance({
    required String providerInstanceId,
    required String displayName,
    DeviceConfig? agent,
  }) async => ProviderInstanceDto.fromJson(
    instances.firstWhere((row) => row['id'] == providerInstanceId),
  );

  @override
  Future<ProviderAbilitySetResultDto> setAbility({
    required String providerInstanceId,
    required String ability,
    required bool enabled,
    String? replacementInstanceId,
    DeviceConfig? agent,
  }) async => ProviderAbilitySetResultDto.fromJson({
    'ability': ability,
    'enabled': enabled,
    'chat_unassigned': false,
    'instance': instances.firstWhere((row) => row['id'] == providerInstanceId),
  });
}

Future<void> _loadCairo() async {
  final loader = FontLoader('Cairo');
  for (final name in [
    'Cairo-Regular.ttf',
    'Cairo-Medium.ttf',
    'Cairo-SemiBold.ttf',
    'Cairo-Bold.ttf',
  ]) {
    final bytes = await File('assets/fonts/$name').readAsBytes();
    loader.addFont(Future.value(ByteData.sublistView(bytes)));
  }
  await loader.load();
  final icons = FontLoader('MaterialIcons');
  icons.addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'));
  await icons.load();
}

Map<String, dynamic> _instance({
  required String id,
  required String name,
  required String templateId,
  required String authMethod,
  String protocol = 'openai_compatible',
  String? baseUrl,
  String? defaultModel,
  String status = 'ready',
  bool isDefault = false,
  bool allowAutoFailover = false,
  bool chatEnabled = false,
  bool hasSecret = true,
  String? accountLabel,
  String? discoveryKind,
}) => {
  'id': id,
  'template_id': templateId,
  'display_name': name,
  'protocol': protocol,
  'auth_method': authMethod,
  'base_url': baseUrl,
  'default_model': defaultModel,
  'status': status,
  'is_default': isDefault,
  'config_revision': 1,
  'credential_revision': 1,
  'allow_auto_failover': allowAutoFailover,
  'credential': {
    'auth_method': authMethod,
    'configured': hasSecret,
    if (hasSecret) 'masked_key_hint': 'sk-****',
    'status': hasSecret ? 'authenticated' : 'missing',
    if (accountLabel != null) 'account_label': accountLabel,
  },
  'abilities': [
    {'ability': 'chat', 'enabled': chatEnabled, 'executable': true},
  ],
  if (discoveryKind != null)
    'discovery_error': {
      'kind': discoveryKind,
      'message': '',
      'definitive': false,
    },
};

List<ProviderTemplateDto> _templates() => const [
  ProviderTemplateDto(
    name: 'opencode-go',
    displayName: 'OpenCode Go',
    description: 'Cloud',
    authType: 'api_key',
    authFlow: 'api_key',
    apiMode: 'chat_completions',
    supportsModelFetch: true,
    disconnectable: true,
    fallbackModels: ['m1'],
    aliases: [],
  ),
  ProviderTemplateDto(
    name: 'openai-codex',
    displayName: 'ChatGPT',
    description: 'Account',
    authType: 'oauth',
    authFlow: 'device_code',
    apiMode: 'chat_completions',
    supportsModelFetch: true,
    disconnectable: true,
    fallbackModels: ['gpt-6.2-sol'],
    aliases: [],
  ),
  ProviderTemplateDto(
    name: 'custom',
    displayName: 'Custom',
    description: 'Custom endpoint',
    authType: 'api_key',
    authFlow: 'custom_endpoint',
    apiMode: 'chat_completions',
    supportsModelFetch: true,
    disconnectable: true,
    fallbackModels: [],
    aliases: [],
    apiKeyRequirement: 'optional',
  ),
];

Map<String, dynamic> _snapshot({
  required String instanceId,
  String templateId = 'opencode-go',
  String? planName,
  required List<({String type, double left, Duration resetsIn})> windows,
  int resets = 0,
  bool withCredit = false,
}) {
  final now = DateTime.now().toUtc();
  return {
    'provider_instance_id': instanceId,
    'provider_template_id': templateId,
    'source': 'live',
    'fetched_at': now.subtract(const Duration(seconds: 65)).toIso8601String(),
    if (planName != null) 'plan_name': planName,
    'windows': [
      for (final window in windows)
        {
          'type': window.type,
          'label': window.type,
          'remaining_percent': window.left,
          'reset_at': now.add(window.resetsIn).toIso8601String(),
        },
    ],
    'available_resets': resets,
    'applicable_resets': resets,
    'reset_credits': [
      if (withCredit)
        {
          'credit_id': 'cred-1',
          'expires_at': now
              .add(const Duration(days: 6, hours: 1))
              .toIso8601String(),
        },
    ],
    'extra_details': const [],
  };
}

Future<void> _pumpFixed(WidgetTester tester, {int count = 5}) async {
  for (var i = 0; i < count; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

Future<void> _renderManage(
  WidgetTester tester, {
  required Locale locale,
  required Size size,
  required String fileName,
  required List<Map<String, dynamic>> instances,
  required String providerId,
  required String initialName,
  Map<String, dynamic>? usageSnapshot,
  bool usageSupported = true,
  Map<String, dynamic>? testPayload,
  Future<void> Function(WidgetTester tester)? interact,
}) async {
  final outputDir = Platform.environment['SANAD_SCREENSHOT_DIR'];
  if (outputDir == null || outputDir.trim().isEmpty) {
    markTestSkipped('Set SANAD_SCREENSHOT_DIR to write the review screenshots.');
    return;
  }
  await tester.runAsync(_loadCairo);
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);

  final device = DeviceConfig(
    id: 'dev-1',
    name: 'Mac Desk',
    hardwareId: 'hw-1',
    isOnline: true,
  );
  final client = _ScreenshotClient(
    instances: instances,
    templates: _templates(),
    usageSupported: usageSupported,
    usageSnapshot: usageSnapshot,
    testPayload: testPayload,
  );
  final usage = ProviderUsageCubit(client: client, localDeviceId: device.id);
  addTearDown(usage.close);
  final theme = AppThemes.themeForStyle(
    AppThemeStyle.dark,
    fontFamily: AppFontFamily.cairo,
  );
  await tester.pumpWidget(
    RepaintBoundary(
      key: _captureKey,
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: theme,
        locale: locale,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: const [Locale('en'), Locale('ar')],
        home: ProviderManagePage(
          device: device,
          providerId: providerId,
          initialName: initialName,
          setupClient: client,
          usageCubit: usage,
        ),
      ),
    ),
  );
  await _pumpFixed(tester);
  if (interact != null) await interact(tester);
  await _pumpFixed(tester);

  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(_captureKey),
  );
  await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 1.0);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    final file = File('$outputDir${Platform.pathSeparator}$fileName');
    await file.writeAsBytes(data!.buffer.asUint8List(), flush: true);
  });
}

const _keyMonths = [
  (type: 'session', left: 97.0, resetsIn: Duration(hours: 4, minutes: 10)),
  (type: 'weekly', left: 51.0, resetsIn: Duration(days: 3, hours: 1)),
  (type: 'monthly', left: 62.0, resetsIn: Duration(days: 18, hours: 1)),
];

void main() {
  final keyInstance = [
    _instance(
      id: 'go',
      name: 'OpenCode Go',
      templateId: 'opencode-go',
      authMethod: 'api_key',
      baseUrl: 'https://opencode.ai/zen/v1',
      defaultModel: 'deepseek-v4.1-flash',
      isDefault: true,
      allowAutoFailover: true,
      chatEnabled: true,
    ),
  ];
  final keySnapshot = _snapshot(
    instanceId: 'go',
    windows: _keyMonths,
  );

  testWidgets('Arabic 402 key shape with three windows', (tester) async {
    await _renderManage(
      tester,
      locale: const Locale('ar'),
      size: const Size(402, 880),
      fileName: 'ar-402-key.png',
      instances: keyInstance,
      providerId: 'go',
      initialName: 'OpenCode Go',
      usageSnapshot: keySnapshot,
      interact: (tester) async {
        await tester.tap(find.byKey(ProviderManageKeys.testButton));
        await _pumpFixed(tester);
      },
    );
  }, timeout: const Timeout(Duration(seconds: 60)));

  testWidgets('Arabic 402 account shape with plan and reset credit', (
    tester,
  ) async {
    const planName = 'Plus';
    final accountInstance = [
      _instance(
        id: 'chatgpt',
        name: 'ChatGPT \u0627\u0644\u0639\u0645\u0644',
        templateId: 'openai-codex',
        authMethod: 'device_code',
        defaultModel: 'gpt-6.2-sol',
        allowAutoFailover: true,
        accountLabel: 'work@example.com',
      ),
    ];
    await _renderManage(
      tester,
      locale: const Locale('ar'),
      size: const Size(402, 880),
      fileName: 'ar-402-account.png',
      instances: accountInstance,
      providerId: 'chatgpt',
      initialName: 'ChatGPT \u0627\u0644\u0639\u0645\u0644',
      usageSnapshot: _snapshot(
        instanceId: 'chatgpt',
        templateId: 'openai-codex',
        planName: planName,
        windows: const [
          (type: 'session', left: 25.0, resetsIn: Duration(hours: 1, minutes: 10)),
          (type: 'weekly', left: 88.0, resetsIn: Duration(days: 5, hours: 1)),
        ],
      ),
    );
  }, timeout: const Timeout(Duration(seconds: 60)));

  testWidgets('Arabic 402 address shape with failure note', (tester) async {
    final addressInstance = [
      _instance(
        id: 'company',
        name: '\u062e\u0627\u062f\u0645 \u0627\u0644\u0634\u0631\u0643\u0629',
        templateId: 'custom',
        authMethod: 'api_key',
        baseUrl: 'https://llm.example.com/v1',
        defaultModel: 'company-llm-70b',
        status: 'error',
        discoveryKind: 'network',
      ),
    ];
    await _renderManage(
      tester,
      locale: const Locale('ar'),
      size: const Size(402, 880),
      fileName: 'ar-402-address.png',
      instances: addressInstance,
      providerId: 'company',
      initialName: '\u062e\u0627\u062f\u0645 \u0627\u0644\u0634\u0631\u0643\u0629',
      usageSupported: false,
    );
  }, timeout: const Timeout(Duration(seconds: 60)));

  testWidgets('Arabic 402 three windows alignment', (tester) async {
    await _renderManage(
      tester,
      locale: const Locale('ar'),
      size: const Size(402, 880),
      fileName: 'ar-402-three-windows.png',
      instances: keyInstance,
      providerId: 'go',
      initialName: 'OpenCode Go',
      usageSnapshot: keySnapshot,
    );
  }, timeout: const Timeout(Duration(seconds: 60)));

  testWidgets('Arabic 402 reset credit', (tester) async {
    final accountInstance = [
      _instance(
        id: 'chatgpt',
        name: 'ChatGPT \u0627\u0644\u0639\u0645\u0644',
        templateId: 'openai-codex',
        authMethod: 'device_code',
        defaultModel: 'gpt-6.2-sol',
        allowAutoFailover: true,
        accountLabel: 'work@example.com',
      ),
    ];
    await _renderManage(
      tester,
      locale: const Locale('ar'),
      size: const Size(402, 880),
      fileName: 'ar-402-reset-credit.png',
      instances: accountInstance,
      providerId: 'chatgpt',
      initialName: 'ChatGPT \u0627\u0644\u0639\u0645\u0644',
      usageSnapshot: _snapshot(
        instanceId: 'chatgpt',
        templateId: 'openai-codex',
        planName: 'Plus',
        windows: const [
          (type: 'session', left: 25.0, resetsIn: Duration(hours: 1, minutes: 10)),
          (type: 'weekly', left: 88.0, resetsIn: Duration(days: 5, hours: 1)),
        ],
        resets: 1,
        withCredit: true,
      ),
    );
  }, timeout: const Timeout(Duration(seconds: 60)));

  testWidgets('Arabic 402 failed connection test', (tester) async {
    await _renderManage(
      tester,
      locale: const Locale('ar'),
      size: const Size(402, 880),
      fileName: 'ar-402-failed-test.png',
      instances: keyInstance,
      providerId: 'go',
      initialName: 'OpenCode Go',
      usageSnapshot: keySnapshot,
      testPayload: {
        'success': false,
        'models_count': 0,
        'probe_state': 'failed',
        'failure': {
          'kind': 'network',
          'message': 'dial failed',
          'endpoint': 'https://opencode.ai/zen/v1/models',
          'definitive': false,
        },
      },
      interact: (tester) async {
        await tester.tap(find.byKey(ProviderManageKeys.testButton));
        await _pumpFixed(tester);
      },
    );
  }, timeout: const Timeout(Duration(seconds: 60)));

  testWidgets('Arabic 402 address editor key question', (tester) async {
    final addressInstance = [
      _instance(
        id: 'company',
        name: '\u062e\u0627\u062f\u0645 \u0627\u0644\u0634\u0631\u0643\u0629',
        templateId: 'custom',
        authMethod: 'api_key',
        baseUrl: 'https://llm.example.com/v1',
        defaultModel: 'company-llm-70b',
        status: 'error',
        discoveryKind: 'network',
      ),
    ];
    await _renderManage(
      tester,
      locale: const Locale('ar'),
      size: const Size(402, 880),
      fileName: 'ar-402-address-key-question.png',
      instances: addressInstance,
      providerId: 'company',
      initialName: '\u062e\u0627\u062f\u0645 \u0627\u0644\u0634\u0631\u0643\u0629',
      usageSupported: false,
      interact: (tester) async {
        await tester.tap(find.byKey(ProviderManageKeys.addressEdit));
        await _pumpFixed(tester);
        await tester.enterText(
          find.byKey(const Key('provider_manage_address_field')),
          'https://new.example.invalid/v1',
        );
        await _pumpFixed(tester);
      },
    );
  }, timeout: const Timeout(Duration(seconds: 60)));

  testWidgets('English 360 key shape', (tester) async {
    await _renderManage(
      tester,
      locale: const Locale('en'),
      size: const Size(360, 880),
      fileName: 'en-360-key.png',
      instances: keyInstance,
      providerId: 'go',
      initialName: 'OpenCode Go',
      usageSnapshot: keySnapshot,
    );
  }, timeout: const Timeout(Duration(seconds: 60)));

  testWidgets('Arabic desktop key shape', (tester) async {
    await _renderManage(
      tester,
      locale: const Locale('ar'),
      size: const Size(1280, 900),
      fileName: 'ar-desktop-key.png',
      instances: keyInstance,
      providerId: 'go',
      initialName: 'OpenCode Go',
      usageSnapshot: keySnapshot,
    );
  }, timeout: const Timeout(Duration(seconds: 60)));
}
