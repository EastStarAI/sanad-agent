import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/provider_setup/data/models/auth_session_dto.dart';
import 'package:sanad_client/features/provider_setup/data/models/credential_summary_dto.dart';
import 'package:sanad_client/features/provider_setup/data/models/model_cache_snapshot_dto.dart';
import 'package:sanad_client/features/provider_setup/data/models/provider_ability_set_result_dto.dart';
import 'package:sanad_client/features/provider_setup/data/models/provider_instance_dto.dart';
import 'package:sanad_client/features/provider_setup/data/models/provider_readiness_dto.dart';
import 'package:sanad_client/features/provider_setup/data/models/provider_template_dto.dart';
import 'package:sanad_client/features/provider_setup/data/models/provider_usage_dto.dart';
import 'package:sanad_client/features/provider_setup/data/provider_setup_client.dart';
import 'package:sanad_client/features/provider_setup/presentation/bloc/provider_usage_cubit.dart';
import 'package:sanad_client/core/presentation/bloc/appearance/appearance_state.dart';
import 'package:sanad_client/core/theme/app_themes.dart';
import 'package:sanad_client/core/presentation/widgets/app_background_wrapper.dart';
import 'package:sanad_client/features/settings/presentation/widgets/settings_pages/provider_manage_page.dart';
import 'package:sanad_client/features/settings/presentation/widgets/settings_pages/provider_manage_widgets.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:sanad_client/shared/widgets/glass_backdrop_filter.dart';

import '../../helpers/pump_app.dart';

final _device = DeviceConfig(
  id: 'dev-1',
  name: 'Mac Desk',
  hardwareId: 'hw-1',
  isOnline: true,
);

class _FakeManageClient extends ProviderSetupClient {
  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();

  _FakeManageClient({
    required List<Map<String, dynamic>> instances,
    this.templates = const [],
  }) : instances = [
         for (final entry in instances) Map<String, dynamic>.from(entry),
       ];

  final List<Map<String, dynamic>> instances;
  final List<ProviderTemplateDto> templates;
  final List<Map<String, dynamic>> credentialCalls = [];
  final List<Map<String, dynamic>> updateCalls = [];
  final List<Map<String, dynamic>> addressCalls = [];
  final List<Map<String, dynamic>> abilityCalls = [];
  final List<String> renameCalls = [];
  final List<String> removed = [];
  final List<String> testCalls = [];
  int listCalls = 0;
  final List<String> resetCalls = [];
  bool failLoad = false;
  bool failRename = false;
  Completer<void>? authCancelGate;
  final List<String> authCancelSessions = [];
  bool failUpdate = false;
  bool failAbility = false;
  bool failTest = false;
  bool failReset = false;
  Completer<void>? loadGate;
  Map<String, dynamic>? testPayload;
  bool usageSupported = true;
  Map<String, dynamic>? usageSnapshot;
  String usageStatus = 'available';
  bool usageFailed = false;
  List<Map<String, dynamic>> snapshotModels = const [
    {'id': 'm1'},
    {'id': 'm2'},
  ];

  Map<String, dynamic> _instance(String id) => instances.firstWhere((entry) => entry['id'] == id);

  @override
  Future<void> authCancel({required String sessionId, DeviceConfig? agent}) async {
    authCancelSessions.add(sessionId);
    final gate = authCancelGate;
    if (gate != null) await gate.future;
  }

  @override
  Future<AuthPollDto> authPoll({
    required String sessionId,
    DeviceConfig? agent,
  }) async => const AuthPollDto(status: AuthPollStatus.pending);

  @override
  Future<List<ProviderTemplateDto>> listTemplates({DeviceConfig? agent}) async => templates;

  @override
  Future<List<ProviderInstanceDto>> listInstances({DeviceConfig? agent}) async {
    listCalls++;
    if (loadGate != null) await loadGate!.future;
    if (failLoad) throw StateError('offline');
    return instances.map(ProviderInstanceDto.fromJson).toList();
  }

  @override
  Future<ProviderReadinessDto> runtimeCheck({DeviceConfig? agent}) async => const ProviderReadinessDto(
    hasProvider: true,
    runtimeReady: true,
    activeProvider: 'opencode-go',
    activeModel: 'deepseek-v4.1-flash',
  );

  @override
  Future<ProviderInstanceDto> renameInstance({
    required String providerInstanceId,
    required String displayName,
    DeviceConfig? agent,
  }) async {
    if (failRename) throw StateError('rename rejected');
    renameCalls.add(displayName);
    final row = _instance(providerInstanceId);
    row['display_name'] = displayName;
    return ProviderInstanceDto.fromJson(row);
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
      'id': providerInstanceId,
      'displayName': displayName,
      'defaultModel': defaultModel,
      'baseUrl': baseUrl,
      'protocol': protocol,
      'allowAutoFailover': allowAutoFailover,
    });
    if (failUpdate) throw StateError('server refused');
    final row = _instance(providerInstanceId);
    if (displayName != null) row['display_name'] = displayName;
    if (defaultModel != null) row['default_model'] = defaultModel;
    if (baseUrl != null) row['base_url'] = baseUrl;
    if (allowAutoFailover != null) {
      row['allow_auto_failover'] = allowAutoFailover;
    }
    return _withoutCredential(row);
  }

  @override
  Future<ProviderInstanceDto> updateInstanceWithCredential({
    required String providerInstanceId,
    String? baseUrl,
    String? apiKey,
    String? credentialAction,
    DeviceConfig? agent,
  }) async {
    addressCalls.add({
      'id': providerInstanceId,
      'baseUrl': baseUrl,
      'apiKey': apiKey,
      'credentialAction': credentialAction,
    });
    if (failUpdate) throw StateError('server refused');
    final row = _instance(providerInstanceId);
    if (baseUrl != null) row['base_url'] = baseUrl;
    if (credentialAction == 'remove') {
      row['credential'] = {
        'auth_method': 'api_key',
        'configured': false,
        'status': 'missing',
      };
    } else if (apiKey != null || credentialAction == 'replace') {
      row['credential'] = {
        'auth_method': 'api_key',
        'configured': true,
        'masked_key_hint': 'sk-****',
        'status': 'authenticated',
      };
    }
    return _withoutCredential(row);
  }

  ProviderInstanceDto _withoutCredential(Map<String, dynamic> row) {
    final copy = Map<String, dynamic>.from(row)..remove('credential');
    return ProviderInstanceDto.fromJson(copy);
  }

  @override
  Future<CredentialSummaryDto> updateCredential({
    required String providerInstanceId,
    required String action,
    String? apiKey,
    DeviceConfig? agent,
  }) async {
    credentialCalls.add({
      'id': providerInstanceId,
      'action': action,
      'apiKey': apiKey,
    });
    final row = _instance(providerInstanceId);
    if (action == 'remove') {
      row['credential'] = {
        'auth_method': 'api_key',
        'configured': false,
        'status': 'missing',
      };
    } else {
      row['credential'] = {
        'auth_method': 'api_key',
        'configured': true,
        'masked_key_hint': 'sk-****',
        'status': 'authenticated',
      };
    }
    return CredentialSummaryDto.fromJson(
      row['credential'] as Map<String, dynamic>,
    );
  }

  @override
  Future<Map<String, dynamic>> testInstanceConnection({
    required String providerInstanceId,
    DeviceConfig? agent,
    bool probe = true,
  }) async {
    testCalls.add(providerInstanceId);
    if (failTest) throw StateError('connection test broke');
    return testPayload ??
        {
          'success': true,
          'models_count': 14,
          'probe_state': 'passed',
          'model': 'deepseek-v4.1-flash',
          'latency_ms': 1200,
        };
  }

  @override
  Future<ProviderAbilitySetResultDto> setAbility({
    required String providerInstanceId,
    required String ability,
    required bool enabled,
    String? replacementInstanceId,
    DeviceConfig? agent,
  }) async {
    abilityCalls.add({
      'id': providerInstanceId,
      'ability': ability,
      'enabled': enabled,
      'replacementInstanceId': replacementInstanceId,
    });
    if (failAbility) throw StateError('ability refused');
    final row = _instance(providerInstanceId);
    final abilities = (row['abilities'] as List? ?? const [])
        .cast<Map>()
        .map((entry) => Map<String, dynamic>.from(entry))
        .toList();
    for (final entry in abilities) {
      if (entry['ability'] == ability) entry['enabled'] = enabled;
    }
    row['abilities'] = abilities;
    var chatUnassigned = false;
    if (ability == 'chat' && !enabled) {
      if (row['is_default'] == true) {
        if (replacementInstanceId != null) {
          for (final other in instances) {
            other['is_default'] = other['id'] == replacementInstanceId;
          }
        } else {
          row['is_default'] = false;
          chatUnassigned = true;
        }
      }
    }
    return ProviderAbilitySetResultDto.fromJson({
      'ability': ability,
      'enabled': enabled,
      'chat_unassigned': chatUnassigned,
      'instance': _withoutCredential(row).toJson(),
    });
  }

  @override
  Future<void> removeInstance({
    required String providerInstanceId,
    DeviceConfig? agent,
  }) async {
    removed.add(providerInstanceId);
    instances.removeWhere((entry) => entry['id'] == providerInstanceId);
  }

  @override
  Future<void> modelRefresh({
    required String providerInstanceId,
    bool manual = false,
    DeviceConfig? agent,
  }) async {}

  @override
  Future<ModelCacheSnapshotDto> modelSnapshot({DeviceConfig? agent}) async => ModelCacheSnapshotDto.fromJson({
    'instances': [
      for (final row in instances)
        {
          'id': row['id'],
          'display_name': row['display_name'],
          'default_model': row['default_model'],
          'status': row['status'],
          'is_default': row['is_default'] == true,
          'cache_status': 'fetched',
          'models': snapshotModels,
        },
    ],
    'recent': const [],
    'default_instance_id': null,
  });

  @override
  Future<void> modelRecentRecord({
    required String providerInstanceId,
    required String modelId,
    DeviceConfig? agent,
  }) async {}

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
  }) async {
    if (usageFailed) {
      return ProviderUsageResultDto.fromJson({
        'status': 'failed',
        'provider_instance_id': providerInstanceId,
        'message': '',
      });
    }
    return ProviderUsageResultDto.fromJson({
      'status': usageStatus,
      'provider_instance_id': providerInstanceId,
      if (usageSnapshot != null) 'snapshot': usageSnapshot,
    });
  }

  @override
  Future<ProviderUsageResetResultDto> usageReset({
    required String providerInstanceId,
    required String idempotencyKey,
    String? confirmationToken,
    String? creditId,
    DeviceConfig? agent,
  }) async {
    resetCalls.add(
      '$providerInstanceId|$idempotencyKey|${creditId ?? ''}|${confirmationToken ?? ''}',
    );
    if (failReset) {
      return ProviderUsageResetResultDto.fromJson({
        'status': 'failed',
        'provider_instance_id': providerInstanceId,
        'message': '',
      });
    }
    return ProviderUsageResetResultDto.fromJson({
      'status': 'reset',
      'provider_instance_id': providerInstanceId,
      'message': '',
      'available_resets': 0,
    });
  }

  @override
  Future<AuthSessionDto> authReconnect({
    required String providerInstanceId,
    DeviceConfig? agent,
  }) async => const AuthSessionDto(
    sessionId: 's-cell',
    flow: 'device_code',
    verificationUri: 'https://example.invalid',
    userCode: 'CODE-1',
  );
}

Map<String, dynamic> _instanceJson({
  String id = 'go',
  String name = 'OpenCode Go',
  String templateId = 'opencode-go',
  String authMethod = 'api_key',
  String protocol = 'openai_compatible',
  String? baseUrl = 'https://opencode.ai/zen/v1',
  String? defaultModel = 'deepseek-v4.1-flash',
  String status = 'ready',
  bool isDefault = true,
  bool allowAutoFailover = true,
  bool chatEnabled = true,
  bool runtimeReady = true,
  bool hasAbilities = true,
  bool hasSecret = true,
  String? accountLabel,
  String? discoveryKind,
  String? modelCacheSource,
  bool unverifiedFallback = false,
}) => {
  'id': id,
  'template_id': templateId,
  'display_name': name,
  'protocol': protocol,
  'auth_method': authMethod,
  'base_url': baseUrl,
  'default_model': defaultModel,
  'status': status,
  'runtime_ready': runtimeReady,
  'is_default': isDefault,
  'config_revision': 1,
  'credential_revision': 1,
  'allow_auto_failover': allowAutoFailover,
  'credential': {
    'auth_method': authMethod,
    'configured': hasSecret,
    if (hasSecret) 'masked_key_hint': 'sk-secret-hint',
    'status': hasSecret ? 'authenticated' : 'missing',
    if (accountLabel != null) 'account_label': accountLabel,
  },
  if (hasAbilities)
    'abilities': [
      {'ability': 'chat', 'enabled': chatEnabled, 'executable': true},
    ],
  if (discoveryKind != null)
    'discovery_error': {
      'kind': discoveryKind,
      'message': 'server said no',
      'definitive': false,
    },
  if (modelCacheSource != null || unverifiedFallback)
    'model_cache': {
      'source': unverifiedFallback ? 'fallback' : modelCacheSource,
      'verified': !unverifiedFallback,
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
    supportsCombinedAddressCredentialUpdate: true,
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
    supportsCombinedAddressCredentialUpdate: true,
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
    supportsCombinedAddressCredentialUpdate: true,
  ),
];

Map<String, dynamic> _snapshot({
  String? planName,
  int windows = 3,
  int resets = 0,
  bool exhausted = false,
  bool withCredit = false,
}) {
  final now = DateTime.now().toUtc();
  const widths = [97, 51, 62, 20];
  return {
    'provider_instance_id': 'go',
    'provider_template_id': 'opencode-go',
    'source': 'live',
    'fetched_at': now.subtract(const Duration(seconds: 65)).toIso8601String(),
    if (planName != null) 'plan_name': planName,
    'windows': [
      for (var i = 0; i < windows; i++)
        {
          'type': ['session', 'weekly', 'monthly', 'extra'][i],
          'label': 'w$i',
          'remaining_percent': exhausted && i == 0 ? 0 : widths[i],
          'reset_at': now.add(Duration(hours: 4 + i)).toIso8601String(),
        },
    ],
    'available_resets': resets,
    'applicable_resets': resets,
    'reset_credits': [
      if (withCredit)
        {
          'credit_id': 'cred-1',
          'expires_at': now.add(const Duration(days: 6)).toIso8601String(),
        },
    ],
    'extra_details': const [],
  };
}

Future<({_FakeManageClient client, ProviderUsageCubit usage})> pumpManagePage(
  WidgetTester tester, {
  String providerId = 'go',
  List<Map<String, dynamic>>? instances,
  List<ProviderTemplateDto>? templates,
  bool usageSupported = false,
  Map<String, dynamic>? usageSnapshot,
  String usageStatus = 'available',
  bool usageFailed = false,
  Locale locale = const Locale('en'),
  ThemeData? theme,
  Size size = const Size(420, 1600),
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  final client = _FakeManageClient(
    instances: instances ?? [_instanceJson()],
    templates: templates ?? _templates(),
  );
  client.usageSupported = usageSupported;
  client.usageSnapshot = usageSnapshot;
  client.usageStatus = usageStatus;
  client.usageFailed = usageFailed;
  final usage = ProviderUsageCubit(client: client, localDeviceId: _device.id);
  addTearDown(usage.close);
  await pumpTestApp(
    tester,
    locale: locale,
    theme: theme,
    child: ProviderManagePage(
      key: UniqueKey(),
      device: _device,
      providerId: providerId,
      initialName: instances?.first['display_name'] as String? ?? 'OpenCode Go',
      setupClient: client,
      usageCubit: usage,
    ),
  );
  await _pump(tester);
  return (client: client, usage: usage);
}

Future<void> _pump(WidgetTester tester, [int count = 4]) async {
  for (var i = 0; i < count; i++) {
    await tester.pump(const Duration(milliseconds: 60));
  }
}

void main() {
  AppLocalizations l10nOf(WidgetTester tester) => AppLocalizations.of(tester.element(find.byType(ProviderManagePage)))!;

  testWidgets('dark Test connection has a visible boundary over wallpaper', (tester) async {
    await pumpManagePage(tester, theme: AppThemes.dark);
    final button = tester.widget<OutlinedButton>(find.byKey(ProviderManageKeys.testButton));
    final side = button.style!.side!.resolve({})!.color;
    const brightWallpaperUnderDarkScrim = Color(0xFF4A4A4A);
    final edge = Color.alphaBlend(side, brightWallpaperUnderDarkScrim).computeLuminance();
    final bg = brightWallpaperUnderDarkScrim.computeLuminance();
    expect((edge + .05) / (bg + .05), greaterThanOrEqualTo(3));
  });

  testWidgets('Manage shows the app background behind one-blur glass cards', (tester) async {
    await pumpManagePage(tester);

    final scaffold = tester.widget<Scaffold>(find.byKey(ProviderManageKeys.page));
    expect(scaffold.backgroundColor, Colors.transparent);
    expect(find.byType(AppBackgroundWrapper), findsOneWidget);
    // One card blur per card, never a blur per row inside it.
    for (final card in tester.widgetList<ManageCard>(find.byType(ManageCard))) {
      final blurs = find.descendant(
        of: find.byWidget(card),
        matching: find.byWidgetPredicate(
          (w) => w is BackdropFilter && w.filter == AppGlass.cardFilter,
        ),
      );
      expect(blurs, findsOneWidget);
    }
  });

  testWidgets('delete confirmation glass is bounded to the alert, centered on screen', (tester) async {
    await pumpManagePage(tester, size: const Size(402, 900));
    final l10n = l10nOf(tester);

    await tester.tap(find.byKey(ProviderManageKeys.deleteButton));
    await _pump(tester, 6);

    expect(find.byType(GlassAlertDialog), findsOneWidget);
    expect(find.text(l10n.providerSetupDeleteProviderTitle), findsOneWidget);
    final surface = find.byType(GlassDialogSurface);
    final size = tester.getSize(surface);
    expect(size.width, lessThan(402));
    expect(size.height, lessThan(900));
    final center = tester.getCenter(surface);
    expect(center.dx, closeTo(201, 2));
    expect(center.dy, closeTo(450, 2));
  });

  testWidgets('tapping outside the delete confirmation dismisses it without deleting', (tester) async {
    final result = await pumpManagePage(tester, size: const Size(402, 900));
    await tester.tap(find.byKey(ProviderManageKeys.deleteButton));
    await _pump(tester, 6);
    expect(find.byType(GlassAlertDialog), findsOneWidget);

    await tester.tapAt(const Offset(16, 16));
    await _pump(tester, 6);

    expect(find.byType(GlassAlertDialog), findsNothing);
    expect(result.client.removed, isEmpty);
  });

  testWidgets('rename dialog stays on screen above the keyboard inset', (tester) async {
    await pumpManagePage(tester, size: const Size(402, 900));
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);

    await tester.tap(find.byKey(ProviderManageKeys.rename));
    await _pump(tester, 6);

    expect(find.byType(GlassAlertDialog), findsOneWidget);
    final rect = tester.getRect(find.byType(GlassDialogSurface));
    expect(rect.bottom, lessThanOrEqualTo(900 - 300 + 24));
    expect(rect.top, greaterThanOrEqualTo(0));
    expect(tester.takeException(), isNull);
  });

  testWidgets('Arabic Manage mirrors navigation and uses approved usage copy', (tester) async {
    await pumpManagePage(
      tester,
      locale: const Locale('ar'),
      usageSupported: true,
      usageSnapshot: _snapshot(),
    );
    final back = tester.widget<IconButton>(find.byKey(ProviderManageKeys.back));
    expect((back.icon as Icon).icon, Icons.arrow_back);
    expect(
      find.descendant(
        of: find.byKey(ProviderManageKeys.defaultModel),
        matching: find.byIcon(Icons.chevron_right),
      ),
      findsOneWidget,
    );
    expect(find.text('\u0627\u0644\u0623\u0633\u0628\u0648\u0639'), findsOneWidget);
    expect(find.text('\u0627\u0644\u0634\u0647\u0631'), findsOneWidget);
    expect(find.textContaining('\u0642\u0628\u0644 \u062f\u0642\u064a\u0642\u0629'), findsOneWidget);
    final toggle = find.byKey(ProviderManageKeys.chatSwitch);
    expect(tester.getSize(toggle), const Size(52, 32));
    expect(tester.widget<Switch>(toggle).activeThumbColor, Colors.white);
  });

  testWidgets('key shape shows connection, usage rows, settings and actions', (tester) async {
    final result = await pumpManagePage(
      tester,
      instances: [_instanceJson()],
      usageSupported: true,
      usageSnapshot: _snapshot(),
      size: const Size(402, 1400),
    );
    final l10n = l10nOf(tester);
    expect(find.text('OpenCode Go'), findsOneWidget);
    expect(find.text(l10n.modelsStateConnected), findsOneWidget);
    expect(find.text(l10n.providerManageKeyStored), findsOneWidget);
    expect(find.byKey(ProviderManageKeys.keyButton), findsOneWidget);
    expect(find.byKey(const Key('provider_usage_panel_go')), findsOneWidget);
    for (final type in ['session', 'weekly', 'monthly']) {
      expect(
        find.byKey(Key('provider_usage_panel_window_go_$type')),
        findsOneWidget,
      );
    }
    expect(find.text('97%'), findsOneWidget);
    expect(find.text('51%'), findsOneWidget);
    expect(find.text('62%'), findsOneWidget);
    expect(find.text(l10n.providerManageUsedNow), findsOneWidget);
    expect(find.text('deepseek-v4.1-flash'), findsOneWidget);
    expect(
      tester.widget<Switch>(find.byKey(ProviderManageKeys.chatSwitch)).value,
      isTrue,
    );
    expect(
      tester.widget<Switch>(find.byKey(ProviderManageKeys.failoverSwitch)).value,
      isTrue,
    );
    expect(find.byKey(ProviderManageKeys.testButton), findsOneWidget);
    expect(find.byKey(ProviderManageKeys.deleteButton), findsOneWidget);
    expect(find.text('Cloud'), findsNothing);
    expect(find.textContaining('sk-secret'), findsNothing);
    expect(result.client.updateCalls, isEmpty);
    expect(result.client.abilityCalls, isEmpty);
  });

  // Task 1277: a transcription-only connection (Deepgram) shows no Chat
  // switch, no default model and no failover switch; the key, the test and
  // delete stay.
  testWidgets('transcription-only Manage hides every chat control', (
    tester,
  ) async {
    final instance =
        _instanceJson(
            id: 'dg',
            name: 'Deepgram',
            templateId: 'deepgram',
            defaultModel: null,
            isDefault: false,
          )
          ..['abilities'] = [
            {
              'ability': 'transcription',
              'enabled': true,
              'executable': false,
              'wire': 'streaming',
            },
          ];
    await pumpManagePage(
      tester,
      providerId: 'dg',
      instances: [instance],
      size: const Size(402, 1400),
    );

    expect(find.byKey(ProviderManageKeys.chatSwitch), findsNothing);
    expect(find.byKey(ProviderManageKeys.defaultModel), findsNothing);
    expect(find.byKey(ProviderManageKeys.failoverSwitch), findsNothing);
    // The empty settings section leaves its heading out too.
    expect(find.text(l10nOf(tester).providerManageSettings), findsNothing);
    expect(find.byKey(ProviderManageKeys.keyButton), findsOneWidget);
    expect(find.byKey(ProviderManageKeys.testButton), findsOneWidget);
    expect(find.byKey(ProviderManageKeys.deleteButton), findsOneWidget);
  });

  testWidgets('usage bars start and end at the same place for one to four windows', (tester) async {
    for (final count in [1, 2, 3, 4]) {
      await pumpManagePage(
        tester,
        instances: [_instanceJson()],
        usageSupported: true,
        usageSnapshot: _snapshot(windows: count),
        size: const Size(402, 1400),
      );
      const types = ['session', 'weekly', 'monthly', 'extra'];
      final rects = <Rect>[];
      for (var i = 0; i < count; i++) {
        rects.add(
          tester.getRect(
            find.byKey(Key('provider_usage_panel_bar_go_${types[i]}')),
          ),
        );
      }
      for (final rect in rects) {
        expect(rect.left, closeTo(rects.first.left, 0.01), reason: 'n=$count');
        expect(rect.right, closeTo(rects.first.right, 0.01), reason: 'n=$count');
      }
    }
  });

  testWidgets('account shape shows plan, e-mail, reconnect and reset credit', (tester) async {
    final result = await pumpManagePage(
      tester,
      instances: [
        _instanceJson(
          id: 'chatgpt',
          name: 'ChatGPT Work',
          templateId: 'openai-codex',
          authMethod: 'device_code',
          baseUrl: null,
          defaultModel: 'gpt-6.2-sol',
          isDefault: false,
          accountLabel: 'work@example.com',
        ),
      ],
      providerId: 'chatgpt',
      usageSupported: true,
      usageSnapshot: _snapshot(
        planName: 'Plus',
        windows: 2,
        resets: 1,
        withCredit: true,
      ),
      size: const Size(402, 1400),
    );
    final l10n = l10nOf(tester);
    expect(find.text(l10n.providerManageConnectedPlan('Plus')), findsOneWidget);
    expect(find.text('work@example.com'), findsOneWidget);
    expect(find.byKey(ProviderManageKeys.reconnect), findsOneWidget);
    expect(find.byKey(ProviderManageKeys.keyButton), findsNothing);
    expect(find.text(l10n.providerManageNotUsedNow), findsOneWidget);
    final resetButton = find.byKey(const Key('provider_usage_panel_reset_chatgpt_0'));
    expect(resetButton, findsOneWidget);
    await tester.tap(resetButton);
    await _pump(tester);
    expect(result.client.resetCalls, hasLength(1));
    expect(result.client.resetCalls.single, contains('cred-1'));
    expect(result.client.resetCalls.single.split('|')[1], isNotEmpty);
  });

  testWidgets('exhausted usage reset asks first', (tester) async {
    final result = await pumpManagePage(
      tester,
      instances: [
        _instanceJson(
          id: 'chatgpt',
          name: 'ChatGPT Work',
          templateId: 'openai-codex',
          authMethod: 'device_code',
          baseUrl: null,
          isDefault: false,
          accountLabel: 'work@example.com',
        ),
      ],
      providerId: 'chatgpt',
      usageSupported: true,
      usageSnapshot: _snapshot(
        windows: 1,
        resets: 1,
        exhausted: true,
        withCredit: true,
      ),
      size: const Size(402, 1400),
    );
    final l10n = l10nOf(tester);
    await tester.tap(
      find.byKey(const Key('provider_usage_panel_reset_chatgpt_0')),
    );
    await _pump(tester);
    expect(find.text(l10n.providerUsageResetDialogTitle), findsOneWidget);
    expect(result.client.resetCalls, isEmpty);
    await tester.tap(find.text(l10n.providerUsageResetLimits).last);
    await _pump(tester);
    expect(result.client.resetCalls, hasLength(1));
  });

  testWidgets('address shape shows address, connection type and last failure', (tester) async {
    final result = await pumpManagePage(
      tester,
      instances: [
        _instanceJson(
          id: 'company',
          name: 'Company Server',
          templateId: 'custom',
          baseUrl: 'https://old.example.invalid/v1',
          defaultModel: 'company-llm-70b',
          status: 'error',
          isDefault: false,
          allowAutoFailover: false,
          chatEnabled: false,
          discoveryKind: 'network',
        ),
      ],
      providerId: 'company',
      size: const Size(402, 1400),
    );
    final l10n = l10nOf(tester);
    expect(find.text('https://old.example.invalid/v1'), findsOneWidget);
    expect(find.text(l10n.providerManageConnectionType), findsOneWidget);
    expect(find.text(l10n.providerSetupProtocolOpenAi), findsOneWidget);
    expect(find.text(l10n.providerManageLastCheckFailed), findsOneWidget);
    expect(find.byKey(ProviderManageKeys.keyButton), findsOneWidget);

    await tester.tap(find.byKey(ProviderManageKeys.addressEdit));
    await _pump(tester);
    await tester.enterText(
      find.byKey(const Key('provider_manage_address_field')),
      'https://new.example.invalid/v1',
    );
    await _pump(tester);
    expect(
      find.byKey(const Key('provider_manage_address_key_question')),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const Key('provider_manage_address_save')));
    await _pump(tester);
    expect(find.text(l10n.providerManageAddressKeyRequired), findsOneWidget);
    expect(result.client.addressCalls, isEmpty);

    await tester.enterText(
      find.byKey(const Key('provider_manage_address_key_field')),
      'sk-fresh-key',
    );
    await tester.tap(find.byKey(const Key('provider_manage_address_save')));
    await _pump(tester);
    expect(result.client.addressCalls, hasLength(1));
    expect(
      result.client.addressCalls.single['baseUrl'],
      'https://new.example.invalid/v1',
    );
    expect(result.client.addressCalls.single['apiKey'], 'sk-fresh-key');
    expect(result.client.addressCalls.single['credentialAction'], 'replace');

    await tester.tap(find.byKey(ProviderManageKeys.addressEdit));
    await _pump(tester);
    await tester.enterText(
      find.byKey(const Key('provider_manage_address_field')),
      'https://third.example.invalid/v1',
    );
    await _pump(tester);
    await tester.tap(
      find.byKey(const Key('provider_manage_address_save_without_key')),
    );
    await _pump(tester);
    expect(result.client.addressCalls, hasLength(2));
    expect(result.client.addressCalls.last['apiKey'], isNull);
    expect(result.client.addressCalls.last['credentialAction'], 'remove');

    await tester.tap(find.byKey(ProviderManageKeys.addressEdit));
    await _pump(tester);
    await tester.enterText(
      find.byKey(const Key('provider_manage_address_field')),
      'https://third.example.invalid/v2',
    );
    await _pump(tester);
    expect(
      find.byKey(const Key('provider_manage_address_key_question')),
      findsNothing,
    );
    await tester.tap(find.byKey(const Key('provider_manage_address_save')));
    await _pump(tester);
    expect(result.client.addressCalls, hasLength(3));
    expect(result.client.addressCalls.last['apiKey'], isNull);
    expect(result.client.addressCalls.last['credentialAction'], isNull);
  });

  testWidgets('key dialog replaces key and removes only after confirmation', (tester) async {
    final result = await pumpManagePage(
      tester,
      instances: [_instanceJson()],
      size: const Size(402, 1400),
    );
    final l10n = l10nOf(tester);
    await tester.tap(find.byKey(ProviderManageKeys.keyButton));
    await _pump(tester);
    expect(find.text(l10n.providerManageKeyNeverShown), findsOneWidget);
    expect(find.textContaining('sk-secret-hint'), findsNothing);
    await tester.enterText(
      find.byKey(const Key('provider_manage_key_field')),
      'sk-new-key',
    );
    await tester.tap(find.byKey(const Key('provider_manage_key_save')));
    await _pump(tester);
    expect(result.client.credentialCalls, hasLength(1));
    expect(result.client.credentialCalls.single['action'], 'replace');
    expect(result.client.credentialCalls.single['apiKey'], 'sk-new-key');
    expect(result.client.testCalls, isNotEmpty);

    await tester.tap(find.byKey(ProviderManageKeys.keyButton));
    await _pump(tester);
    await tester.tap(find.byKey(const Key('provider_manage_key_remove')));
    await _pump(tester);
    expect(find.text(l10n.providerSetupRemoveApiKeyTitle), findsOneWidget);
    await tester.tap(find.text(l10n.cancel).last);
    await _pump(tester);
    expect(result.client.credentialCalls, hasLength(1));

    await tester.tap(find.byKey(const Key('provider_manage_key_remove')));
    await _pump(tester);
    await tester.tap(
      find.byKey(const Key('provider_manage_key_remove_confirm')),
    );
    await _pump(tester);
    expect(result.client.credentialCalls, hasLength(2));
    expect(result.client.credentialCalls.last['action'], 'remove');
  });

  testWidgets('chat switch writes ability and chat off on default asks first', (tester) async {
    final result = await pumpManagePage(
      tester,
      instances: [
        _instanceJson(id: 'go', name: 'OpenCode Go', isDefault: true),
        _instanceJson(
          id: 'other',
          name: 'OpenAI',
          templateId: 'openai',
          isDefault: false,
        ),
      ],
      size: const Size(402, 1400),
    );
    final l10n = l10nOf(tester);
    await tester.tap(find.byKey(ProviderManageKeys.chatSwitch));
    await _pump(tester);
    expect(find.text(l10n.providerManageChatReplacementTitle), findsOneWidget);
    expect(result.client.abilityCalls, isEmpty);
    await tester.tap(find.byKey(ProviderManageKeys.chatReplacement('other')));
    await _pump(tester);
    await tester.tap(find.byKey(ProviderManageKeys.chatConfirm));
    await _pump(tester, 6);
    expect(result.client.abilityCalls, hasLength(1));
    expect(result.client.abilityCalls.single['enabled'], isFalse);
    expect(result.client.abilityCalls.single['replacementInstanceId'], 'other');
    expect(
      tester.widget<Switch>(find.byKey(ProviderManageKeys.chatSwitch)).value,
      isFalse,
    );
    expect(find.text(l10n.providerManageNotUsedNow), findsOneWidget);
  });

  testWidgets('chat off default can leave chat unassigned and non-default off toggles directly', (tester) async {
    final result = await pumpManagePage(
      tester,
      instances: [
        _instanceJson(id: 'go', name: 'OpenCode Go', isDefault: true),
      ],
      size: const Size(402, 1400),
    );
    await tester.tap(find.byKey(ProviderManageKeys.chatSwitch));
    await _pump(tester);
    await tester.tap(find.byKey(ProviderManageKeys.chatUnassigned));
    await _pump(tester, 6);
    expect(result.client.abilityCalls, hasLength(1));
    expect(result.client.abilityCalls.single['enabled'], isFalse);
    expect(result.client.abilityCalls.single['replacementInstanceId'], isNull);

    final second = await pumpManagePage(
      tester,
      instances: [
        _instanceJson(
          id: 'go',
          name: 'OpenCode Go',
          isDefault: false,
          chatEnabled: false,
        ),
      ],
      size: const Size(402, 1400),
    );
    await tester.tap(find.byKey(ProviderManageKeys.chatSwitch));
    await _pump(tester, 6);
    expect(second.client.abilityCalls, hasLength(1));
    expect(second.client.abilityCalls.single['enabled'], isTrue);
    expect(second.client.abilityCalls.single['replacementInstanceId'], isNull);
  });

  testWidgets('older Agent without abilities keeps chat disabled and page works', (tester) async {
    final result = await pumpManagePage(
      tester,
      instances: [_instanceJson(hasAbilities: false)],
      size: const Size(402, 1400),
    );
    final chatSwitch = tester.widget<Switch>(
      find.byKey(ProviderManageKeys.chatSwitch),
    );
    expect(chatSwitch.onChanged, isNull);
    expect(find.byKey(ProviderManageKeys.testButton), findsOneWidget);
    expect(result.client.abilityCalls, isEmpty);
  });

  testWidgets('default model row opens picker and saves chosen model', (tester) async {
    final result = await pumpManagePage(
      tester,
      instances: [_instanceJson()],
      size: const Size(500, 1600),
    );
    await tester.tap(find.byKey(ProviderManageKeys.defaultModel));
    await _pump(tester, 8);
    expect(
      find.byKey(const Key('provider_manage_setup_dialog')),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const Key('add_provider_done_model_row')));
    await _pump(tester, 4);
    await tester.tap(find.byKey(const Key('add_provider_model_option_m2')));
    await _pump(tester);
    await tester.tap(find.byKey(const Key('add_provider_done_button')));
    await _pump(tester, 10);
    expect(
      result.client.updateCalls.any((call) => call['defaultModel'] == 'm2'),
      isTrue,
    );
    expect(find.text('m2'), findsOneWidget);
  });

  testWidgets('failed setting save reverts to stored value and says why', (tester) async {
    final setup = await pumpManagePage(
      tester,
      instances: [_instanceJson()],
      size: const Size(402, 1400),
    );
    final client = setup.client..failUpdate = true;
    final before = tester.widget<Switch>(find.byKey(ProviderManageKeys.failoverSwitch)).value;
    await tester.tap(find.byKey(ProviderManageKeys.failoverSwitch));
    await _pump(tester, 6);
    expect(
      tester.widget<Switch>(find.byKey(ProviderManageKeys.failoverSwitch)).value,
      before,
    );
    expect(find.byKey(ProviderManageKeys.saveError), findsOneWidget);
    expect(
      tester.widget<Text>(find.byKey(ProviderManageKeys.saveError)).data,
      contains('server refused'),
    );
    expect(
      tester.widget<Switch>(find.byKey(ProviderManageKeys.chatSwitch)).value,
      isTrue,
    );

    client.failAbility = true;
    await tester.tap(find.byKey(ProviderManageKeys.chatSwitch));
    await _pump(tester, 6);
    expect(
      tester.widget<Switch>(find.byKey(ProviderManageKeys.chatSwitch)).value,
      isTrue,
    );
    expect(find.byKey(ProviderManageKeys.saveError), findsOneWidget);
  });

  testWidgets('Test keeps its verdict and refreshes the account from the list once', (tester) async {
    final account = _instanceJson(
      templateId: 'openai-codex',
      authMethod: 'device_code',
      accountLabel: 'before@example.com',
    );
    final setup = await pumpManagePage(
      tester,
      instances: [account],
      size: const Size(402, 1400),
    );
    final l10n = l10nOf(tester);
    final initialListCalls = setup.client.listCalls;
    expect(find.text('before@example.com'), findsOneWidget);
    (account['credential'] as Map)['account_label'] = 'listed@example.com';
    await tester.tap(find.byKey(ProviderManageKeys.testButton));
    await _pump(tester);
    expect(
      find.text(
        l10n.providerTestWorksWithProbe(14, 'deepseek-v4.1-flash', '1.2'),
      ),
      findsOneWidget,
    );

    expect(find.text('listed@example.com'), findsOneWidget);
    expect(setup.client.listCalls, initialListCalls + 1);

    setup.client.testPayload = {
      'success': false,
      'models_count': 0,
      'probe_state': 'failed',
      // Older Agents also include an instance; the list remains authoritative.
      'instance': _instanceJson(
        templateId: 'openai-codex',
        authMethod: 'device_code',
        accountLabel: 'stale@example.com',
      ),
      'failure': {
        'kind': 'network',
        'message': 'dial failed',
        'endpoint': 'https://opencode.ai/zen/v1/models',
        'definitive': false,
      },
    };
    await tester.tap(find.byKey(ProviderManageKeys.testButton));
    await _pump(tester);
    // A failed test is one unboxed amber line carrying the reason, where
    // the green success line sat — never the boxed discovery notice.
    expect(find.byKey(ProviderManageKeys.testFailure), findsOneWidget);
    expect(
      find.byKey(const Key('provider_test_failure_notice_go')),
      findsNothing,
    );
    expect(
      tester.widget<Text>(find.byKey(ProviderManageKeys.testFailure)).data,
      l10n.providerDiscoveryNetwork,
    );
    expect(
      tester.widget<Text>(find.byKey(ProviderManageKeys.testFailure)).style?.color,
      manageWarningColor(
        tester.element(find.byKey(ProviderManageKeys.testFailure)),
      ),
    );
    expect(find.text('listed@example.com'), findsOneWidget);
    expect(find.text('stale@example.com'), findsNothing);
    expect(setup.client.listCalls, initialListCalls + 2);

    setup.client
      ..testPayload = null
      ..failTest = true;
    await tester.tap(find.byKey(ProviderManageKeys.testButton));
    await _pump(tester);
    expect(find.text(l10n.providerManageTestFailed), findsOneWidget);
  });

  testWidgets('delete asks first, warns when default and removes on confirm', (tester) async {
    final setup = await pumpManagePage(
      tester,
      instances: [
        _instanceJson(isDefault: true),
        _instanceJson(id: 'other', name: 'OpenAI', isDefault: false),
      ],
      size: const Size(402, 1400),
    );
    final l10n = l10nOf(tester);
    await tester.tap(find.byKey(ProviderManageKeys.deleteButton));
    await _pump(tester);
    expect(find.text(l10n.providerSetupDeleteDefaultBody), findsOneWidget);
    await tester.tap(find.text(l10n.cancel));
    await _pump(tester);
    expect(setup.client.removed, isEmpty);

    await tester.tap(find.byKey(ProviderManageKeys.deleteButton));
    await _pump(tester);
    await tester.tap(find.byKey(ProviderManageKeys.deleteConfirm));
    await _pump(tester);
    expect(setup.client.removed, ['go']);
  });

  testWidgets('delete names a non-default provider', (tester) async {
    await pumpManagePage(
      tester,
      instances: [
        _instanceJson(name: 'Groq', isDefault: false),
        _instanceJson(id: 'other', name: 'OpenAI', isDefault: true),
      ],
      providerId: 'go',
      size: const Size(402, 1400),
    );
    final l10n = l10nOf(tester);
    await tester.tap(find.byKey(ProviderManageKeys.deleteButton));
    await _pump(tester);
    expect(find.text(l10n.providerSetupDeleteNamedBody('Groq')), findsOneWidget);
  });

  testWidgets('rename updates the title', (tester) async {
    final setup = await pumpManagePage(
      tester,
      instances: [_instanceJson()],
      size: const Size(402, 1400),
    );
    await tester.tap(find.byKey(ProviderManageKeys.rename));
    await _pump(tester);
    await tester.enterText(
      find.byKey(const Key('provider_manage_rename_field')),
      'Renamed Go',
    );
    await tester.tap(find.byKey(const Key('provider_manage_rename_save')));
    await _pump(tester);
    expect(setup.client.renameCalls, ['Renamed Go']);
    expect(setup.client.addressCalls, isEmpty);
    expect(setup.client.updateCalls, isEmpty);
    expect(find.text('Renamed Go'), findsOneWidget);
  });

  // 1283 block 3: dismissing a running relink with a slow Agent cancels
  // exactly that session once and waits; the two accounts keep their
  // order and default, and nothing is deleted.
  testWidgets('review1283 relink X waits for a slow cancel and keeps both accounts', (tester) async {
    final setup = await pumpManagePage(
      tester,
      instances: [
        _instanceJson(
          id: 'a1',
          name: 'ChatGPT A',
          templateId: 'openai-codex',
          authMethod: 'device_code',
          baseUrl: null,
          defaultModel: 'gpt-6.2-sol',
          isDefault: true,
          chatEnabled: false,
          accountLabel: 'a@example.com',
        ),
        _instanceJson(
          id: 'a2',
          name: 'ChatGPT B',
          templateId: 'openai-codex',
          authMethod: 'device_code',
          baseUrl: null,
          defaultModel: 'gpt-6.2-sol',
          isDefault: false,
          chatEnabled: false,
          accountLabel: 'b@example.com',
        ),
      ],
      providerId: 'a1',
      size: const Size(402, 1400),
    );
    await tester.ensureVisible(find.byKey(ProviderManageKeys.reconnect));
    await tester.tap(find.byKey(ProviderManageKeys.reconnect));
    await _pump(tester, 10);
    expect(find.byKey(const Key('provider_manage_setup_dialog')), findsOneWidget);
    // An outside tap must not dismiss a running relink.
    await tester.tapAt(const Offset(10, 10));
    await _pump(tester, 4);
    expect(find.byKey(const Key('provider_manage_setup_dialog')), findsOneWidget);
    expect(setup.client.authCancelSessions, isEmpty);

    final cancelGate = Completer<void>();
    setup.client.authCancelGate = cancelGate;
    await tester.tap(find.byKey(const Key('provider_manage_setup_close')));
    await _pump(tester, 6);
    // The route stays until the cancellation answers; the cubit is
    // closed by the page only after the route returns.
    expect(find.byKey(const Key('provider_manage_setup_dialog')), findsOneWidget);
    expect(setup.client.authCancelSessions, ['s-cell']);
    cancelGate.complete();
    await _pump(tester, 10);
    expect(find.byKey(const Key('provider_manage_setup_dialog')), findsNothing);
    await _pump(tester, 6);
    expect(setup.client.authCancelSessions, ['s-cell']);
    expect(setup.client.removed, isEmpty);
    expect(
      setup.client.instances.map((entry) => entry['id']).toList(),
      ['a1', 'a2'],
    );
    expect(setup.client.instances.first['is_default'], isTrue);
    expect(tester.takeException(), isNull);
  });

  // 1283 replacements 9+10 joined: a failed rename leaves the composer's
  // names untouched, and deleting the last connection clears them.
  testWidgets('review1283 failed rename keeps names; deleting last clears them', (tester) async {
    final setup = await pumpManagePage(
      tester,
      instances: [_instanceJson(isDefault: true)],
      size: const Size(402, 1400),
    );
    await setup.usage.ensureProviderDisplayNames(agent: _device);
    final key = _device.canonicalDeviceKey;
    expect(setup.usage.state.displayNamesFor(key), {'go': 'OpenCode Go'});

    setup.client.failRename = true;
    await tester.tap(find.byKey(ProviderManageKeys.rename));
    await _pump(tester);
    await tester.enterText(
      find.byKey(const Key('provider_manage_rename_field')),
      'Renamed Go',
    );
    await tester.tap(find.byKey(const Key('provider_manage_rename_save')));
    await _pump(tester, 8);
    expect(setup.usage.state.displayNamesFor(key), {'go': 'OpenCode Go'});

    await tester.tap(find.byKey(ProviderManageKeys.deleteButton));
    await _pump(tester);
    await tester.tap(find.byKey(ProviderManageKeys.deleteConfirm));
    await _pump(tester, 8);
    expect(setup.client.removed, ['go']);
    expect(setup.usage.state.displayNamesFor(key), isEmpty);
  });

  testWidgets('loading and load failure offer retry and keep the header', (tester) async {
    tester.view.physicalSize = const Size(402, 1400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final client = _FakeManageClient(instances: [_instanceJson()])..failLoad = true;
    final usage = ProviderUsageCubit(client: client, localDeviceId: _device.id);
    addTearDown(usage.close);
    await pumpTestApp(
      tester,
      child: ProviderManagePage(
        device: _device,
        providerId: 'go',
        initialName: 'OpenCode Go',
        setupClient: client,
        usageCubit: usage,
      ),
    );
    await tester.pump();
    expect(find.text('OpenCode Go'), findsOneWidget);
    await _pump(tester);
    expect(find.byKey(ProviderManageKeys.loadError), findsOneWidget);
    expect(find.byKey(ProviderManageKeys.retry), findsOneWidget);
    client.failLoad = false;
    await tester.tap(find.byKey(ProviderManageKeys.retry));
    await _pump(tester);
    expect(find.byKey(ProviderManageKeys.connectionCard), findsOneWidget);
  });

  testWidgets('every shape fits at 360, 390, 402 and desktop in en and ar', (tester) async {
    for (final locale in const [Locale('en'), Locale('ar')]) {
      for (final size in const [
        Size(360, 1500),
        Size(390, 1500),
        Size(402, 1500),
        Size(1280, 1200),
      ]) {
        await pumpManagePage(
          tester,
          locale: locale,
          size: size,
          instances: [
            _instanceJson(id: 'go', name: 'OpenCode Go', isDefault: true),
            _instanceJson(
              id: 'company',
              name: 'Company Server',
              templateId: 'custom',
              baseUrl: 'https://old.example.invalid/v1',
              status: 'error',
              isDefault: false,
              discoveryKind: 'network',
            ),
          ],
          usageSupported: true,
          usageSnapshot: _snapshot(windows: 3),
        );
        expect(tester.takeException(), isNull, reason: 'key shape $locale $size');
      }
      await pumpManagePage(
        tester,
        locale: locale,
        size: const Size(402, 1500),
        instances: [
          _instanceJson(
            id: 'chatgpt',
            name: 'ChatGPT Work',
            templateId: 'openai-codex',
            authMethod: 'device_code',
            baseUrl: null,
            isDefault: false,
            accountLabel: 'work@example.com',
          ),
        ],
        providerId: 'chatgpt',
        usageSupported: true,
        usageSnapshot: _snapshot(
          planName: 'Plus',
          windows: 2,
          resets: 1,
          withCredit: true,
        ),
      );
      expect(tester.takeException(), isNull, reason: 'account shape $locale');
      if (locale.languageCode == 'ar') {
        expect(
          Directionality.of(tester.element(find.byType(ProviderManagePage))),
          TextDirection.rtl,
        );
      }
    }
  });

  testWidgets('address editor, key, rename, delete and replacement dialogs fit at phone and desktop sizes', (
    tester,
  ) async {
    for (final locale in const [Locale('en'), Locale('ar')]) {
      for (final size in const [
        Size(360, 900),
        Size(390, 900),
        Size(402, 900),
        Size(1280, 900),
      ]) {
        final reason = '$locale $size';
        await pumpManagePage(
          tester,
          locale: locale,
          size: size,
          instances: [
            _instanceJson(
              id: 'company',
              name: 'Company Server',
              templateId: 'custom',
              baseUrl: 'https://old.example.invalid/v1',
              defaultModel: 'company-llm-70b',
              status: 'error',
              isDefault: false,
              allowAutoFailover: false,
              chatEnabled: false,
              discoveryKind: 'network',
            ),
            _instanceJson(id: 'other', name: 'OpenCode Go', isDefault: true),
          ],
          providerId: 'company',
        );
        final l10n = l10nOf(tester);
        await tester.tap(find.byKey(ProviderManageKeys.addressEdit));
        await _pump(tester);
        await tester.enterText(
          find.byKey(const Key('provider_manage_address_field')),
          'https://new.example.invalid/v1',
        );
        await _pump(tester);
        expect(
          find.byKey(const Key('provider_manage_address_key_question')),
          findsOneWidget,
          reason: 'address dialog $reason',
        );
        expect(tester.takeException(), isNull, reason: 'address dialog $reason');
        await tester.tap(find.text(l10n.cancel).last);
        await _pump(tester);

        await tester.tap(find.byKey(ProviderManageKeys.keyButton));
        await _pump(tester);
        expect(find.byKey(ProviderManageKeys.keyField), findsOneWidget);
        expect(tester.takeException(), isNull, reason: 'key dialog $reason');
        await tester.tap(find.text(l10n.cancel).last);
        await _pump(tester);

        await tester.tap(find.byKey(ProviderManageKeys.rename));
        await _pump(tester);
        expect(find.byKey(ProviderManageKeys.renameField), findsOneWidget);
        expect(tester.takeException(), isNull, reason: 'rename dialog $reason');
        await tester.tap(find.text(l10n.cancel).last);
        await _pump(tester);

        await tester.tap(find.byKey(ProviderManageKeys.deleteButton));
        await _pump(tester);
        expect(find.byKey(ProviderManageKeys.deleteConfirm), findsOneWidget);
        expect(tester.takeException(), isNull, reason: 'delete dialog $reason');
        await tester.tap(find.text(l10n.cancel).last);
        await _pump(tester);
      }

      await pumpManagePage(
        tester,
        locale: locale,
        size: const Size(360, 900),
        instances: [
          _instanceJson(id: 'go', name: 'OpenCode Go', isDefault: true),
        ],
        usageSupported: true,
        usageSnapshot: _snapshot(resets: 1, withCredit: true),
      );
      final l10n = l10nOf(tester);
      await tester.tap(find.byKey(ProviderManageKeys.chatSwitch));
      await _pump(tester);
      expect(
        find.text(l10n.providerManageChatReplacementTitle),
        findsOneWidget,
        reason: 'chat replacement dialog $locale',
      );
      expect(
        tester.takeException(),
        isNull,
        reason: 'chat replacement dialog $locale',
      );
      await tester.tap(find.text(l10n.cancel).last);
      await _pump(tester);
    }
  });

  testWidgets('an older Agent without the announcement offers no address edit', (tester) async {
    // Legacy handler shape: a templates payload with no capability flag.
    final legacyTemplates = [
      ProviderTemplateDto.fromJson({
        'name': 'custom',
        'display_name': 'Custom',
        'description': 'Custom endpoint',
        'auth_type': 'api_key',
        'auth_flow': 'custom_endpoint',
        'api_mode': 'chat_completions',
        'supports_model_fetch': true,
        'disconnectable': true,
        'fallback_models': <String>[],
        'aliases': <String>[],
        'protocol': 'openai_compatible',
        'api_key_requirement': 'optional',
      }),
    ];
    expect(
      legacyTemplates.single.supportsCombinedAddressCredentialUpdate,
      isFalse,
    );
    final result = await pumpManagePage(
      tester,
      instances: [
        _instanceJson(
          id: 'company',
          name: 'Company Server',
          templateId: 'custom',
          baseUrl: 'https://old.example.invalid/v1',
          defaultModel: 'company-llm-70b',
          isDefault: false,
        ),
      ],
      templates: legacyTemplates,
      providerId: 'company',
      size: const Size(402, 1400),
    );
    final l10n = l10nOf(tester);
    expect(find.text('https://old.example.invalid/v1'), findsOneWidget);
    expect(find.byKey(ProviderManageKeys.addressEdit), findsNothing);
    expect(
      find.text(l10n.providerManageAddressEditUnavailable),
      findsOneWidget,
    );
    await tester.tap(find.byKey(ProviderManageKeys.rename));
    await _pump(tester);
    await tester.enterText(find.byKey(ProviderManageKeys.renameField), 'Office');
    await tester.tap(find.byKey(const Key('provider_manage_rename_save')));
    await _pump(tester);
    expect(find.text('Office'), findsOneWidget);
    expect(result.client.renameCalls, ['Office']);
    expect(result.client.addressCalls, isEmpty);
    expect(result.client.updateCalls, isEmpty);
  });

  testWidgets('chat replacement offers only ready providers and a refusal keeps the old default', (tester) async {
    final setup = await pumpManagePage(
      tester,
      instances: [
        _instanceJson(id: 'go', name: 'OpenCode Go', isDefault: true),
        _instanceJson(
          id: 'drafty',
          name: 'Drafty',
          templateId: 'openai',
          status: 'draft',
          runtimeReady: false,
          isDefault: false,
        ),
        _instanceJson(
          id: 'ready2',
          name: 'Ready Two',
          templateId: 'openai',
          status: 'ready',
          isDefault: false,
        ),
      ],
      size: const Size(402, 1400),
    );
    final l10n = l10nOf(tester);
    await tester.tap(find.byKey(ProviderManageKeys.chatSwitch));
    await _pump(tester);
    expect(
      find.byKey(ProviderManageKeys.chatReplacement('ready2')),
      findsOneWidget,
    );
    expect(
      find.byKey(ProviderManageKeys.chatReplacement('drafty')),
      findsNothing,
    );

    setup.client.failAbility = true;
    await tester.tap(find.byKey(ProviderManageKeys.chatReplacement('ready2')));
    await _pump(tester);
    await tester.tap(find.byKey(ProviderManageKeys.chatConfirm));
    await _pump(tester, 6);
    expect(setup.client.abilityCalls, hasLength(1));
    expect(
      tester.widget<Switch>(find.byKey(ProviderManageKeys.chatSwitch)).value,
      isTrue,
    );
    expect(find.text(l10n.providerManageUsedNow), findsOneWidget);
    expect(find.byKey(ProviderManageKeys.saveError), findsOneWidget);
  });

  testWidgets('chat replacement with none ready warns and leaves chat unassigned', (tester) async {
    final setup = await pumpManagePage(
      tester,
      instances: [
        _instanceJson(id: 'go', name: 'OpenCode Go', isDefault: true),
        _instanceJson(
          id: 'drafty',
          name: 'Drafty',
          templateId: 'openai',
          status: 'draft',
          runtimeReady: false,
          isDefault: false,
        ),
      ],
      size: const Size(402, 1400),
    );
    final l10n = l10nOf(tester);
    await tester.tap(find.byKey(ProviderManageKeys.chatSwitch));
    await _pump(tester);
    expect(find.text(l10n.providerManageChatReplacementTitle), findsOneWidget);
    expect(
      find.byKey(ProviderManageKeys.chatReplacement('drafty')),
      findsNothing,
    );
    expect(find.byKey(ProviderManageKeys.chatUnassigned), findsOneWidget);
    await tester.tap(find.byKey(ProviderManageKeys.chatUnassigned));
    await _pump(tester, 6);
    expect(setup.client.abilityCalls, hasLength(1));
    expect(setup.client.abilityCalls.single['enabled'], isFalse);
    expect(setup.client.abilityCalls.single['replacementInstanceId'], isNull);
    expect(find.text(l10n.providerManageChatUnassigned), findsOneWidget);
  });

  testWidgets('chat replacement is not offered for a ready row the runtime cannot run', (tester) async {
    await pumpManagePage(
      tester,
      instances: [
        _instanceJson(id: 'go', name: 'OpenCode Go', isDefault: true),
        _instanceJson(
          id: 'stale',
          name: 'Stale Key',
          templateId: 'openai',
          status: 'ready',
          runtimeReady: false,
          isDefault: false,
        ),
      ],
      size: const Size(402, 1400),
    );
    final l10n = l10nOf(tester);
    await tester.tap(find.byKey(ProviderManageKeys.chatSwitch));
    await _pump(tester);
    expect(find.text(l10n.providerManageChatReplacementTitle), findsOneWidget);
    expect(
      find.byKey(ProviderManageKeys.chatReplacement('stale')),
      findsNothing,
    );
    expect(find.byKey(ProviderManageKeys.chatUnassigned), findsOneWidget);
  });

  testWidgets('legacy readiness still permits warned chat opt-out', (tester) async {
    final setup = await pumpManagePage(
      tester,
      instances: [
        _instanceJson(isDefault: true)..remove('runtime_ready'),
        _instanceJson(id: 'legacy', isDefault: false)..remove('runtime_ready'),
      ],
    );
    final l10n = l10nOf(tester);
    await tester.tap(find.byKey(ProviderManageKeys.chatSwitch));
    await _pump(tester);
    expect(find.text(l10n.providerManageChatReplacementBody), findsOneWidget);
    expect(find.byKey(ProviderManageKeys.chatReplacement('legacy')), findsNothing);
    await tester.tap(find.byKey(ProviderManageKeys.chatUnassigned));
    await _pump(tester);
    final command = setup.client.abilityCalls.single;
    expect(command['enabled'], isFalse);
    expect(command['replacementInstanceId'], isNull);
    expect(find.text(l10n.providerManageChatUnassigned), findsOneWidget);
  });

  testWidgets('deleting the only provider says no provider remains', (tester) async {
    await pumpManagePage(
      tester,
      instances: [_instanceJson(isDefault: false)],
      size: const Size(402, 1400),
    );
    final l10n = l10nOf(tester);
    await tester.tap(find.byKey(ProviderManageKeys.deleteButton));
    await _pump(tester);
    expect(
      find.text(l10n.providerManageDeleteLastOnlyBody('OpenCode Go')),
      findsOneWidget,
    );
  });

  for (final style in [AppThemeStyle.light, AppThemeStyle.dark]) {
    testWidgets('Manage status and delete colors in ${style.name}', (tester) async {
      tester.view.physicalSize = const Size(402, 1400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final client = _FakeManageClient(
        instances: [_instanceJson(status: 'error')],
        templates: _templates(),
      );
      final usage = ProviderUsageCubit(client: client, localDeviceId: _device.id);
      addTearDown(usage.close);
      final theme = AppThemes.themeForStyle(
        style,
        fontFamily: AppFontFamily.cairo,
      );
      await tester.pumpWidget(
        MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: theme,
          locale: const Locale('en'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: const [Locale('en'), Locale('ar')],
          home: ProviderManagePage(
            device: _device,
            providerId: 'go',
            initialName: 'OpenCode Go',
            setupClient: client,
            usageCubit: usage,
          ),
        ),
      );
      await _pump(tester);
      expect(find.byKey(ProviderManageKeys.connectionCard), findsOneWidget);
      final statusIcon = tester.widget<Icon>(
        find.descendant(
          of: find.byKey(ProviderManageKeys.connectionCard),
          matching: find.byIcon(Icons.error_outline),
        ),
      );
      final expected = style == AppThemeStyle.dark ? const Color(0xFFFB7185) : theme.colorScheme.error;
      expect(statusIcon.color, expected);
      final delete = tester.widget<OutlinedButton>(
        find.byKey(ProviderManageKeys.deleteButton),
      );
      expect(delete.style!.foregroundColor!.resolve({}), expected);
      expect(delete.style!.side!.resolve({})!.color, expected.withValues(alpha: 0.4));
      expect(tester.takeException(), isNull);
    });
  }

  // Review captures for the manage page, folded into this widget test so no
  // file exists only to skip. Each capture runs only when
  // `SANAD_SCREENSHOT_DIR` is set, loads the real Cairo family, uses fixed
  // pumps and never calls `pumpAndSettle`.
  group('review screenshots', () {
    final keyInstance = [_instanceJson()];
    final keySnapshot = _captureSnapshot(
      instanceId: 'go',
      windows: _captureKeyMonths,
    );
    final accountInstance = [
      _instanceJson(
        id: 'chatgpt',
        name: 'ChatGPT \u0627\u0644\u0639\u0645\u0644',
        templateId: 'openai-codex',
        authMethod: 'device_code',
        baseUrl: null,
        defaultModel: 'gpt-6.2-sol',
        isDefault: false,
        chatEnabled: false,
        accountLabel: 'work@example.com',
      ),
    ];
    final addressInstance = [
      _instanceJson(
        id: 'company',
        name: '\u062e\u0627\u062f\u0645 \u0627\u0644\u0634\u0631\u0643\u0629',
        templateId: 'custom',
        baseUrl: 'https://llm.example.com/v1',
        defaultModel: 'company-llm-70b',
        status: 'error',
        isDefault: false,
        chatEnabled: false,
        allowAutoFailover: false,
        discoveryKind: 'network',
      ),
    ];
    const accountWindows = [
      (type: 'session', left: 25.0, resetsIn: Duration(hours: 1, minutes: 10)),
      (type: 'weekly', left: 88.0, resetsIn: Duration(days: 5, hours: 1)),
    ];

    testWidgets('Arabic 402 key shape with three windows', (tester) async {
      await _renderManageCapture(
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
          await _pump(tester, 5);
        },
      );
    }, timeout: const Timeout(Duration(seconds: 60)));

    testWidgets('Arabic 402 account shape with plan and reset credit', (
      tester,
    ) async {
      await _renderManageCapture(
        tester,
        locale: const Locale('ar'),
        size: const Size(402, 880),
        fileName: 'ar-402-account.png',
        instances: accountInstance,
        providerId: 'chatgpt',
        initialName: 'ChatGPT \u0627\u0644\u0639\u0645\u0644',
        usageSnapshot: _captureSnapshot(
          instanceId: 'chatgpt',
          templateId: 'openai-codex',
          planName: 'Plus',
          windows: accountWindows,
        ),
      );
    }, timeout: const Timeout(Duration(seconds: 60)));

    testWidgets('Arabic 402 address shape with failure note', (tester) async {
      await _renderManageCapture(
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
      await _renderManageCapture(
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
      await _renderManageCapture(
        tester,
        locale: const Locale('ar'),
        size: const Size(402, 880),
        fileName: 'ar-402-reset-credit.png',
        instances: accountInstance,
        providerId: 'chatgpt',
        initialName: 'ChatGPT \u0627\u0644\u0639\u0645\u0644',
        usageSnapshot: _captureSnapshot(
          instanceId: 'chatgpt',
          templateId: 'openai-codex',
          planName: 'Plus',
          windows: accountWindows,
          resets: 1,
          withCredit: true,
        ),
      );
    }, timeout: const Timeout(Duration(seconds: 60)));

    testWidgets('Arabic 402 failed connection test', (tester) async {
      await _renderManageCapture(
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
          await _pump(tester, 5);
        },
      );
    }, timeout: const Timeout(Duration(seconds: 60)));

    testWidgets('Arabic 402 address editor key question', (tester) async {
      await _renderManageCapture(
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
          await _pump(tester, 5);
          await tester.enterText(
            find.byKey(const Key('provider_manage_address_field')),
            'https://new.example.invalid/v1',
          );
          await _pump(tester, 5);
        },
      );
    }, timeout: const Timeout(Duration(seconds: 60)));

    testWidgets('English 360 key shape', (tester) async {
      await _renderManageCapture(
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
      await _renderManageCapture(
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
  });
}

const _captureKeyMonths = [
  (type: 'session', left: 97.0, resetsIn: Duration(hours: 4, minutes: 10)),
  (type: 'weekly', left: 51.0, resetsIn: Duration(days: 3, hours: 1)),
  (type: 'monthly', left: 62.0, resetsIn: Duration(days: 18, hours: 1)),
];

Map<String, dynamic> _captureSnapshot({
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
          'expires_at': now.add(const Duration(days: 6, hours: 1)).toIso8601String(),
        },
    ],
    'extra_details': const [],
  };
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

Future<void> _renderManageCapture(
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

  final client = _FakeManageClient(
    instances: instances,
    templates: _templates(),
  );
  client.usageSupported = usageSupported;
  client.usageSnapshot = usageSnapshot;
  client.testPayload = testPayload;
  final usage = ProviderUsageCubit(client: client, localDeviceId: _device.id);
  addTearDown(usage.close);
  final theme = AppThemes.themeForStyle(
    AppThemeStyle.dark,
    fontFamily: AppFontFamily.cairo,
  );
  const captureKey = Key('provider_manage_screenshot_capture');
  await tester.pumpWidget(
    RepaintBoundary(
      key: captureKey,
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: theme,
        locale: locale,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: const [Locale('en'), Locale('ar')],
        home: ProviderManagePage(
          device: _device,
          providerId: providerId,
          initialName: initialName,
          setupClient: client,
          usageCubit: usage,
        ),
      ),
    ),
  );
  await _pump(tester, 5);
  if (interact != null) await interact(tester);
  await _pump(tester, 5);

  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(captureKey),
  );
  await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 1.0);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    final file = File('$outputDir${Platform.pathSeparator}$fileName');
    await file.writeAsBytes(data!.buffer.asUint8List(), flush: true);
  });
}
