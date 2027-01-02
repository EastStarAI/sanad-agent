import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_cubit.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_state.dart';
import 'package:sanad_client/core/di/injection.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/provider_setup/data/models/auth_session_dto.dart';
import 'package:sanad_client/features/provider_setup/data/models/model_cache_snapshot_dto.dart';
import 'package:sanad_client/features/provider_setup/data/models/model_options_dto.dart';
import 'package:sanad_client/features/provider_setup/data/models/provider_ability_state_dto.dart';
import 'package:sanad_client/features/provider_setup/data/models/provider_instance_dto.dart';
import 'package:sanad_client/features/provider_setup/data/models/provider_readiness_dto.dart';
import 'package:sanad_client/features/provider_setup/data/models/provider_template_dto.dart';
import 'package:sanad_client/features/provider_setup/data/models/provider_usage_dto.dart';
import 'package:sanad_client/features/provider_setup/data/models/credential_summary_dto.dart';
import 'package:sanad_client/features/provider_setup/data/provider_setup_client.dart';
import 'package:sanad_client/features/provider_setup/presentation/bloc/provider_usage_cubit.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/conversation_input/model_picker_dialog.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/conversation_input/model_brand_icon.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:sanad_client/shared/widgets/glass_backdrop_filter.dart';
import 'package:sanad_client/shared/widgets/picker/picker.dart';

class _PickerRouteObserver extends NavigatorObserver {
  int pushes = 0;

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) => pushes++;
}

class _PickerDeviceCubit extends Cubit<DeviceState> implements DeviceCubit {
  _PickerDeviceCubit(super.initialState);
  void update(DeviceState state) => emit(state);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeProviderSetupClient extends ProviderSetupClient {
  ModelCacheSnapshotDto snapshotResult = const ModelCacheSnapshotDto(instances: [], recent: []);
  List<ProviderTemplateDto> templatesResult = [];
  final List<String?> templateAgentIds = [];
  final List<String?> instanceAgentIds = [];
  List<RecentModelDto> recentListResult = [];
  ProviderUsageSupportDto usageSupportResult = const ProviderUsageSupportDto(support: {});
  ProviderUsageResultDto usageGetResult = const ProviderUsageResultDto(status: 'unsupported');
  Completer<ModelCacheSnapshotDto>? snapshotGate;
  Completer<void>? refreshGate;
  Object? snapshotError;
  int snapshotCalls = 0;
  String? bindingKey;
  final List<Future<ModelCacheSnapshotDto> Function()> snapshotPlan = [];
  final List<({String providerInstanceId, bool manual, DeviceConfig? agent})> refreshCalls = [];
  final List<({String providerInstanceId, String modelId, DeviceConfig? agent})> recentRecords = [];

  @override
  String? modelSnapshotCurrentBindingKey({DeviceConfig? agent}) => bindingKey;

  @override
  Future<ModelCacheSnapshotDto> modelSnapshot({DeviceConfig? agent}) async {
    snapshotCalls++;
    if (snapshotPlan.isNotEmpty) return snapshotPlan.removeAt(0)();
    final gate = snapshotGate;
    if (gate != null) return gate.future;
    if (snapshotError != null) throw snapshotError!;
    return snapshotResult;
  }

  @override
  Future<List<RecentModelDto>> modelRecentList({DeviceConfig? agent}) async => recentListResult;

  @override
  Future<ProviderUsageSupportDto> usageSupport({
    required List<String> providerInstanceIds,
    DeviceConfig? agent,
  }) async => usageSupportResult;

  @override
  Future<ProviderUsageResultDto> usageGet({
    required String providerInstanceId,
    DeviceConfig? agent,
  }) async => usageGetResult;

  @override
  Future<void> modelRefresh({
    required String providerInstanceId,
    bool manual = false,
    DeviceConfig? agent,
  }) async {
    refreshCalls.add((providerInstanceId: providerInstanceId, manual: manual, agent: agent));
    final gate = refreshGate;
    if (gate != null) await gate.future;
  }

  @override
  Future<void> modelRecentRecord({
    required String providerInstanceId,
    required String modelId,
    DeviceConfig? agent,
  }) async {
    recentRecords.add((providerInstanceId: providerInstanceId, modelId: modelId, agent: agent));
  }

  @override
  Future<ProviderReadinessDto> setupStatus({DeviceConfig? agent}) async =>
      const ProviderReadinessDto(hasProvider: false, runtimeReady: false);
  @override
  Future<ProviderReadinessDto> runtimeCheck({DeviceConfig? agent}) async =>
      const ProviderReadinessDto(hasProvider: false, runtimeReady: false);
  @override
  Future<AuthSessionDto> authStart({
    required String providerId,
    String? providerInstanceId,
    String? templateId,
    String? authMethod,
    DeviceConfig? agent,
  }) async => const AuthSessionDto(sessionId: '1');
  @override
  Future<AuthPollDto> authPoll({required String sessionId, DeviceConfig? agent}) async =>
      const AuthPollDto(status: AuthPollStatus.pending);
  @override
  Future<AuthPollDto> authSubmit({required String sessionId, required String code, DeviceConfig? agent}) async =>
      const AuthPollDto(status: AuthPollStatus.pending);
  @override
  Future<void> authCancel({required String sessionId, DeviceConfig? agent}) async {}
  @override
  Future<String> authStatus({
    required String providerId,
    String? providerInstanceId,
    DeviceConfig? agent,
  }) async => '';
  @override
  Future<List<ModelOptionsDto>> modelOptions({
    String? providerId,
    bool fetchLive = false,
    DeviceConfig? agent,
  }) async => [];
  @override
  Future<List<ProviderTemplateDto>> listTemplates({DeviceConfig? agent}) async {
    templateAgentIds.add(agent?.id);
    return templatesResult;
  }
  @override
  Future<List<ProviderInstanceDto>> listInstances({DeviceConfig? agent}) async {
    instanceAgentIds.add(agent?.id);
    return [];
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
    Map<String, bool>? abilities,
    bool isDefault = false,
    DeviceConfig? agent,
  }) async => throw UnimplementedError();
  @override
  Future<void> setChatDefault({
    required String providerInstanceId,
    String? defaultModel,
    DeviceConfig? agent,
  }) async {}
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
  }) async => throw UnimplementedError();
  @override
  Future<ProviderInstanceDto> renameInstance({
    required String providerInstanceId,
    required String displayName,
    DeviceConfig? agent,
  }) async => throw UnimplementedError();
  @override
  Future<void> removeInstance({required String providerInstanceId, DeviceConfig? agent}) async {}
  @override
  Future<void> setInstanceDefault({required String providerInstanceId, DeviceConfig? agent}) async {}
  @override
  Future<Map<String, dynamic>> testInstanceConnection({
    required String providerInstanceId,
    DeviceConfig? agent,
    bool probe = true,
  }) async => {};
  @override
  Future<CredentialSummaryDto> updateCredential({
    required String providerInstanceId,
    required String action,
    String? apiKey,
    DeviceConfig? agent,
  }) async => throw UnimplementedError();
  @override
  Future<AuthSessionDto> authReconnect({required String providerInstanceId, DeviceConfig? agent}) async =>
      const AuthSessionDto(sessionId: '1');
  @override
  Future<void> authDisconnect({required String providerInstanceId, DeviceConfig? agent}) async {}
}

Future<void> _openPicker(
  WidgetTester tester, {
  required Future<bool> Function(String providerId, String modelId) onSelected,
  DeviceConfig? agent,
  ValueListenable<DeviceConfig?>? deviceScope,
  String? activeProviderId,
  String? activeModelId,
  ProviderSetupClient? client,
  List<String>? providerOrder,
  bool settle = true,
  DeviceCubit? devices,
  NavigatorObserver? observer,
  Locale locale = const Locale('en'),
}) async {
  final app = MaterialApp(
      navigatorObservers: [if (observer != null) observer],
      locale: locale,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(
        body: Builder(
          builder: (context) {
            return ElevatedButton(
              onPressed: () async {
                await showPickerWindow<void>(
                  context,
                  builder: (pickerContext, isSheet) => ModelPickerDialog(
                    isSheet: isSheet,
                    agent: agent,
                    deviceScope: deviceScope,
                    client: client,
                    activeProviderId: activeProviderId,
                    activeModelId: activeModelId,
                    providerOrder: providerOrder,
                    onSelected: onSelected,
                  ),
                );
              },
              child: const Text('Open'),
            );
          },
        ),
      ),
  );
  await tester.pumpWidget(devices == null ? app : BlocProvider<DeviceCubit>.value(value: devices, child: app));
  await tester.tap(find.text('Open'));
  if (settle) {
    await tester.pumpAndSettle();
  } else {
    await tester.pump();
  }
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

int _scrollOffsetOfPicker(WidgetTester tester) {
  final scrollable = find.descendant(
    of: find.byType(CustomScrollView),
    matching: find.byType(Scrollable),
  );
  return tester.state<ScrollableState>(scrollable.first).position.pixels.round();
}

void main() {
  late _FakeProviderSetupClient fakeClient;
  late ProviderUsageCubit usageCubit;

  setUp(() async {
    await getIt.reset();
    fakeClient = _FakeProviderSetupClient();
    getIt.registerSingleton<ProviderSetupClient>(fakeClient);
    usageCubit = ProviderUsageCubit(localDeviceId: 'hardware-1', client: fakeClient);
    getIt.registerSingleton<ProviderUsageCubit>(usageCubit);
  });

  tearDown(() async {
    await usageCubit.close();
    await getIt.reset();
  });

  testWidgets('shows at most 5 models by default, expands on Show All, and collapses on Show Less', (tester) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final models = List.generate(8, (i) => ModelCacheModelDto(id: 'model-${i + 1}'));
    fakeClient.snapshotResult = ModelCacheSnapshotDto(
      instances: [
        ModelCacheInstanceDto(
          id: 'provider-1',
          displayName: 'Provider One',
          status: 'ready',
          isDefault: true,
          cacheStatus: 'fetched',
          models: models,
        ),
      ],
      recent: const [],
    );

    await _openPicker(tester, onSelected: (_, __) async => true);

    // The window is the shared glass, blurred behind.
    expect(
      find.ancestor(of: find.byType(PickerWindow), matching: find.byType(GlassDialogSurface)),
      findsOneWidget,
    );
    final blur = find.byType(BackdropFilter);
    expect(blur, findsOneWidget);
    expect(tester.renderObject<RenderBackdropFilter>(blur).backdropKey, isNull);
    expect(find.byKey(const Key('model_title_model-1')), findsOneWidget);
    expect(find.text('model-5'), findsOneWidget);
    expect(find.text('model-6'), findsNothing);
    expect(find.text('5 of 8'), findsOneWidget);
    expect(find.text('Load more (3 more)'), findsOneWidget);

    await tester.ensureVisible(find.text('Load more (3 more)'));
    await tester.tap(find.text('Load more (3 more)'));
    await tester.pumpAndSettle();

    expect(find.text('model-6'), findsOneWidget);
    expect(find.text('model-8'), findsOneWidget);
    expect(find.text('8'), findsOneWidget);
    expect(find.text('Load more (3 more)'), findsNothing);
    expect(find.text('Show less'), findsOneWidget);

    await tester.drag(find.byType(CustomScrollView), const Offset(0, -200));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Show less'));
    await tester.pumpAndSettle();

    expect(find.text('model-6'), findsNothing);
    expect(find.text('5 of 8'), findsOneWidget);
    expect(find.text('Load more (3 more)'), findsOneWidget);
  });

  testWidgets('sorts providers (groups) and models by recency', (tester) async {
    tester.view.physicalSize = const Size(1200, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    final modelsA = [
      const ModelCacheModelDto(id: 'model-a1'),
      const ModelCacheModelDto(id: 'model-a2'),
    ];
    final modelsB = [
      const ModelCacheModelDto(id: 'model-b1'),
      const ModelCacheModelDto(id: 'model-b2'),
    ];

    final recentList = [
      const RecentModelDto(instanceId: 'provider-b', instanceDisplayName: 'Provider B', modelId: 'model-b2'),
      const RecentModelDto(instanceId: 'provider-a', instanceDisplayName: 'Provider A', modelId: 'model-a2'),
    ];

    fakeClient.snapshotResult = ModelCacheSnapshotDto(
      instances: [
        ModelCacheInstanceDto(
          id: 'provider-a',
          displayName: 'Provider A',
          status: 'ready',
          isDefault: false,
          cacheStatus: 'fetched',
          models: modelsA,
        ),
        ModelCacheInstanceDto(
          id: 'provider-b',
          displayName: 'Provider B',
          status: 'ready',
          isDefault: false,
          cacheStatus: 'fetched',
          models: modelsB,
        ),
      ],
      recent: recentList,
    );
    fakeClient.recentListResult = recentList;

    await _openPicker(tester, onSelected: (_, __) async => true);

    final rows = tester.widgetList<PickerRow>(find.byType(PickerRow));
    final titles = rows.map((r) => r.title).toList();
    final mainModelTexts = titles.where((text) => !text.contains('/')).toList();
    expect(mainModelTexts, ['model-b2', 'model-b1', 'model-a2', 'model-a1']);
  });

  // Task 1430 round 2: the approved picture sign shows only where the Agent
  // answered image=yes — in the model row and the recent row — with its
  // meaning on hover/long-press (Tooltip) and for a screen reader.
  testWidgets('picture badge shows only for image=yes models, in model and recent rows', (tester) async {
    tester.view.physicalSize = const Size(1200, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    fakeClient.snapshotResult = ModelCacheSnapshotDto(
      instances: [
        ModelCacheInstanceDto(
          id: 'provider-1',
          displayName: 'Provider One',
          status: 'ready',
          isDefault: true,
          cacheStatus: 'fetched',
          models: const [
            ModelCacheModelDto(id: 'vision-model', inputKinds: {'image': true}),
            ModelCacheModelDto(id: 'text-model', inputKinds: {'image': false}),
            ModelCacheModelDto(id: 'mystery-model'),
          ],
        ),
      ],
      recent: const [
        RecentModelDto(instanceId: 'provider-1', instanceDisplayName: 'Provider One', modelId: 'vision-model'),
      ],
    );
    fakeClient.recentListResult = fakeClient.snapshotResult.recent;

    await _openPicker(
      tester,
      onSelected: (_, __) async => true,
      activeProviderId: 'provider-1',
      activeModelId: 'vision-model',
    );

    // Recent row and provider-group row both carry the sign for yes.
    expect(find.byKey(const Key('model_picture_badge_vision-model')), findsNWidgets(2));
    // No and unknown answer nothing.
    expect(find.byKey(const Key('model_picture_badge_text-model')), findsNothing);
    expect(find.byKey(const Key('model_picture_badge_mystery-model')), findsNothing);
    // The meaning rides the Tooltip (hover / long press) ...
    expect(
      find.byWidgetPredicate((w) => w is Tooltip && w.message == 'Supports pictures'),
      findsNWidgets(2),
    );
    // ... and the semantics tree, so a screen reader reads it with the row.
    expect(find.bySemanticsLabel(RegExp('Supports pictures')), findsWidgets);
    // The chosen row keeps its one check beside the badge.
    final chosenRow = find.ancestor(
      of: find.byKey(const Key('model_title_vision-model')),
      matching: find.byType(PickerRow),
    );
    expect(find.descendant(of: chosenRow, matching: find.byIcon(Icons.check_circle)), findsOneWidget);
  });

  testWidgets('displays matching search results completely without limits or toggle buttons, and updates count', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1200, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    final models = List.generate(8, (i) => ModelCacheModelDto(id: 'gpt-${i + 1}'));
    fakeClient.snapshotResult = ModelCacheSnapshotDto(
      instances: [
        ModelCacheInstanceDto(
          id: 'provider-1',
          displayName: 'Provider One',
          status: 'ready',
          isDefault: true,
          cacheStatus: 'fetched',
          models: models,
        ),
      ],
      recent: const [],
    );

    await _openPicker(tester, onSelected: (_, __) async => true);

    expect(find.text('5 of 8'), findsOneWidget);
    expect(find.text('Load more (3 more)'), findsOneWidget);

    await tester.enterText(find.byType(TextField), 'gpt');
    await tester.pumpAndSettle();

    expect(find.text('gpt-1'), findsOneWidget);
    expect(find.text('gpt-8'), findsOneWidget);
    expect(find.text('8'), findsOneWidget);
    expect(find.textContaining('Load more'), findsNothing);
    expect(find.textContaining('Show less'), findsNothing);
  });

  for (final locale in const [Locale('en'), Locale('ar')]) {
    testWidgets('formats the ${locale.languageCode} usage tooltip from the typed window', (tester) async {
    final models = [const ModelCacheModelDto(id: 'model-1')];
    fakeClient.snapshotResult = ModelCacheSnapshotDto(
      instances: [
        ModelCacheInstanceDto(
          id: 'provider-1',
          displayName: 'Provider One',
          status: 'ready',
          isDefault: true,
          cacheStatus: 'fetched',
          models: models,
        ),
      ],
      recent: const [],
    );

    fakeClient.usageSupportResult = const ProviderUsageSupportDto(support: {'provider-1': true});
    final now = DateTime.now();
    final resetTime = now.add(const Duration(days: 3));
    fakeClient.usageGetResult = ProviderUsageResultDto(
      status: 'available',
      snapshot: ProviderUsageSnapshotDto(
        providerInstanceId: 'provider-1',
        providerTemplateId: 'template-1',
        source: 'api',
        fetchedAt: now,
        windows: [
          ProviderUsageWindowDto(
            type: 'weekly',
            label: 'Raw provider label',
            usedPercent: 30.0,
            resetAt: resetTime,
          ),
        ],
      ),
    );

    await _openPicker(tester, locale: locale, onSelected: (_, __) async => true);

    await usageCubit.onInstancesLoaded(instanceIds: ['provider-1'], agent: null);
    await tester.pumpAndSettle();

    final expected = locale.languageCode == 'ar' ? 'الأسبوع: 70% متبقٍ (إعادة الضبط بعد' : 'Weekly: 70% remaining (resets in ';
    expect(find.byWidgetPredicate((w) => w is Tooltip && w.message?.contains(expected) == true), findsOneWidget);
    });
  }

  test('getProviderIconData correctly identifies various providers and model names', () {
    expect(
      ModelPickerDialog.getProviderIconData('provider-1', displayName: 'OpenCode Go', modelName: 'deepseek-v4-flash'),
      equals(Symbols.terminal),
    );
    expect(
      ModelPickerDialog.getProviderIconData('custom-id', displayName: 'ChatGPT', modelName: 'gpt-5.5'),
      equals(Symbols.smart_toy),
    );
    expect(
      ModelPickerDialog.getProviderIconData('instance-ds', displayName: 'DeepSeek API', modelName: 'deepseek-chat'),
      equals(Symbols.explore),
    );
    expect(
      ModelPickerDialog.getProviderIconData('qwen-inst', displayName: 'Qwen Cloud', modelName: 'qwen3.8-max'),
      equals(Symbols.psychology_alt),
    );
    expect(
      ModelPickerDialog.getProviderIconData('kimi-inst', displayName: 'Moonshot AI', modelName: 'kimi-k3'),
      equals(Symbols.dark_mode),
    );
  });

  testWidgets('holding arrow down does not crash and handles navigation', (tester) async {
    final models = List.generate(4, (i) => ModelCacheModelDto(id: 'model-${i + 1}'));
    fakeClient.snapshotResult = ModelCacheSnapshotDto(
      instances: [
        ModelCacheInstanceDto(
          id: 'provider-1',
          displayName: 'Provider One',
          status: 'ready',
          isDefault: true,
          cacheStatus: 'fetched',
          models: models,
        ),
      ],
      recent: const [],
    );

    await _openPicker(tester, onSelected: (_, __) async => true);

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pumpAndSettle();
  });

  testWidgets('arrow keys and Enter pick the highlighted model', (tester) async {
    String? pickedProvider;
    String? pickedModel;
    final models = List.generate(3, (i) => ModelCacheModelDto(id: 'model-${i + 1}'));
    fakeClient.snapshotResult = ModelCacheSnapshotDto(
      instances: [
        ModelCacheInstanceDto(
          id: 'provider-1',
          displayName: 'Provider One',
          status: 'ready',
          isDefault: true,
          cacheStatus: 'fetched',
          models: models,
        ),
      ],
      recent: const [],
    );

    await _openPicker(
      tester,
      onSelected: (providerId, modelId) async {
        pickedProvider = providerId;
        pickedModel = modelId;
        return true;
      },
    );

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();

    expect(pickedProvider, 'provider-1');
    expect(pickedModel, 'model-2');
    expect(find.byType(ModelPickerDialog), findsNothing);
  });

  test('ModelBrandIcon.resolveBrandKey accurately identifies zai, openai, meta, and nvidia', () {
    expect(ModelBrandIcon.resolveBrandKey(providerId: 'z-ai', modelName: 'glm-5'), equals('zai'));
    expect(ModelBrandIcon.resolveBrandKey(providerId: 'z.ai', modelName: 'glm-4-flash'), equals('zai'));
    expect(ModelBrandIcon.resolveBrandKey(providerId: 'custom', modelName: 'zhipu-glm-4'), equals('zai'));

    expect(ModelBrandIcon.resolveBrandKey(providerId: 'openai', modelName: 'gpt-4o'), equals('openai'));
    expect(ModelBrandIcon.resolveBrandKey(providerId: 'open ai', modelName: 'chatgpt-4'), equals('openai'));
    expect(ModelBrandIcon.resolveBrandKey(providerId: 'custom', modelName: 'o3-mini'), equals('openai'));

    expect(ModelBrandIcon.resolveBrandKey(providerId: 'meta', modelName: 'llama-3.3-70b'), equals('meta'));
    expect(ModelBrandIcon.resolveBrandKey(providerId: 'custom', modelName: 'meta-llama-3'), equals('meta'));

    expect(ModelBrandIcon.resolveBrandKey(providerId: 'nvidia', modelName: 'nemotron-70b'), equals('nvidia'));
    expect(ModelBrandIcon.resolveBrandKey(providerId: 'nvidia nim', modelName: 'nvlm-1'), equals('nvidia'));
    expect(ModelBrandIcon.resolveBrandKey(providerId: 'custom', displayName: 'NVIDIA NIM'), equals('nvidia'));
  });

  testWidgets('OpenAI mark takes onSurface on a light theme and stays white on dark', (tester) async {
    // Card 1468: the bare white OpenAI shape vanished on light surfaces.
    const onSurface = Color(0xFF123456);

    // A fresh boundary key per phase: reusing one boundary across the theme
    // swap keeps showing the previous phase's painted layer.
    Future<int> paintedPixelsNear(ThemeData theme, Color target, String phase) async {
      final boundaryKey = Key('openai_brand_capture_$phase');
      // Clear the previous phase's tree so no element, boundary layer, or
      // SVG picture state carries over into this phase.
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      await tester.pumpWidget(
        MaterialApp(
          theme: theme,
          home: Scaffold(
            body: Center(
              child: RepaintBoundary(
                key: boundaryKey,
                child: ModelBrandIcon(key: Key('openai_brand_icon_$phase'), providerId: 'openai', size: 64),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      // SVG parsing finishes outside fake time and can take a while under
      // load. Let it finish and paint over several real-time cycles first,
      // then capture: a capture taken right after a pump in the same cycle
      // still reads the boundary layer from before the picture loaded.
      for (var attempt = 0; attempt < 16; attempt++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 250)));
        await tester.pump();
      }
      final boundary = tester.renderObject<RenderRepaintBoundary>(find.byKey(boundaryKey));
      var count = 0;
      for (var attempt = 0; attempt < 8 && count <= 50; attempt++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 250)));
        late List<int> rgba;
        await tester.runAsync(() async {
          final image = await boundary.toImage(pixelRatio: 1.0);
          final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
          rgba = data!.buffer.asUint8List();
          image.dispose();
        });
        count = 0;
        for (var i = 0; i + 3 < rgba.length; i += 4) {
          if (rgba[i + 3] > 200 &&
              (rgba[i] - (target.r * 255).round()).abs() < 24 &&
              (rgba[i + 1] - (target.g * 255).round()).abs() < 24 &&
              (rgba[i + 2] - (target.b * 255).round()).abs() < 24) {
            count++;
          }
        }
      }
      return count;
    }

    final lightTheme = ThemeData(
      colorScheme: const ColorScheme.light(onSurface: onSurface, surface: Color(0xFFFFFFFF)),
    );
    expect(await paintedPixelsNear(lightTheme, onSurface, 'light'), greaterThan(50));

    final darkTheme = ThemeData(colorScheme: const ColorScheme.dark(onSurface: Color(0xFFFFFFFF)));
    expect(await paintedPixelsNear(darkTheme, const Color(0xFFFFFFFF), 'dark'), greaterThan(50));
  });

  testWidgets('search providers take the neutral search glyph, unknown keeps the memory chip', (tester) async {
    // No official DuckDuckGo/Serper mark ships in the repo or its icon
    // packages, so nothing invented stands in for one: the search glyph.
    for (final providerId in ['ddg', 'serper']) {
      await tester.pumpWidget(
        MaterialApp(home: Scaffold(body: ModelBrandIcon(providerId: providerId, displayName: providerId))),
      );
      expect(find.byIcon(Symbols.search), findsOneWidget, reason: providerId);
      expect(find.byIcon(Symbols.memory), findsNothing, reason: providerId);
    }

    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(body: ModelBrandIcon(providerId: 'something-else')),
      ),
    );
    expect(find.byIcon(Symbols.memory), findsOneWidget);
  });

  testWidgets('Recently Used section renders history icon in header and only brand icon in tile', (tester) async {
    fakeClient.snapshotResult = const ModelCacheSnapshotDto(
      instances: [
        ModelCacheInstanceDto(
          id: 'provider-1',
          displayName: 'Provider One',
          status: 'ready',
          isDefault: true,
          cacheStatus: 'fetched',
          models: [ModelCacheModelDto(id: 'model-1')],
        ),
      ],
      recent: [
        RecentModelDto(
          instanceId: 'provider-1',
          instanceDisplayName: 'Provider One',
          modelId: 'model-1',
          selectedAt: '2026-09-24T00:00:00Z',
        ),
      ],
    );
    fakeClient.recentListResult = fakeClient.snapshotResult.recent;

    await _openPicker(tester, onSelected: (_, __) async => true);

    expect(find.text('Recently Used'), findsOneWidget);
    // There should only be one Icons.history icon (in the header), not in the tile
    expect(find.byIcon(Icons.history), findsOneWidget);
    // Brand icon is present before the provider and before every model row.
    expect(find.byType(ModelBrandIcon), findsWidgets);
    expect(find.byKey(const Key('recent_model_option_model-1')), findsOneWidget);
    expect(find.byKey(const Key('model_option_model-1')), findsOneWidget);
  });

  testWidgets('one check: chosen provider and its chosen model only; the chosen recent row is tinted only', (
    tester,
  ) async {
    fakeClient.snapshotResult = const ModelCacheSnapshotDto(
      instances: [
        ModelCacheInstanceDto(
          id: 'provider-1',
          displayName: 'Provider One',
          status: 'ready',
          isDefault: true,
          cacheStatus: 'fetched',
          models: [ModelCacheModelDto(id: 'model-1'), ModelCacheModelDto(id: 'model-2')],
        ),
        ModelCacheInstanceDto(
          id: 'provider-2',
          displayName: 'Provider Two',
          status: 'ready',
          isDefault: false,
          cacheStatus: 'fetched',
          models: [ModelCacheModelDto(id: 'other-1')],
        ),
      ],
      recent: [
        RecentModelDto(instanceId: 'provider-1', instanceDisplayName: 'Provider One', modelId: 'model-1'),
      ],
    );
    fakeClient.recentListResult = fakeClient.snapshotResult.recent;

    await _openPicker(
      tester,
      onSelected: (_, __) async => true,
      activeProviderId: 'provider-1',
      activeModelId: 'model-1',
    );

    final recentRow = tester.widget<PickerRow>(find.byKey(const Key('recent_model_option_model-1')));
    expect(recentRow.selected, isTrue);
    expect(recentRow.showCheck, isFalse);
    expect(find.descendant(of: find.byKey(const Key('recent_model_option_model-1')), matching: find.byIcon(Icons.check_circle)), findsNothing);

    final chosenModel = tester.widget<PickerRow>(find.byKey(const Key('model_option_model-1')));
    expect(chosenModel.selected, isTrue);
    expect(find.descendant(of: find.byKey(const Key('model_option_model-1')), matching: find.byIcon(Icons.check_circle)), findsOneWidget);
    final otherModel = tester.widget<PickerRow>(find.byKey(const Key('model_option_model-2')));
    expect(otherModel.selected, isFalse);

    // Only the chosen provider header carries the check.
    expect(find.byIcon(Icons.check_circle), findsNWidgets(2));
  });

  testWidgets('Settings recents cannot offer a provider excluded from chat Change', (tester) async {
    fakeClient.snapshotResult = const ModelCacheSnapshotDto(
      instances: [
        ModelCacheInstanceDto(
          id: 'ready',
          displayName: 'Ready',
          status: 'ready',
          isDefault: true,
          cacheStatus: 'fetched',
          models: [ModelCacheModelDto(id: 'ready-model')],
        ),
      ],
      recent: [],
    );
    fakeClient.recentListResult = const [
      RecentModelDto(instanceId: 'excluded', modelId: 'old-model'),
      RecentModelDto(instanceId: 'ready', modelId: 'ready-model'),
    ];
    (String, String)? picked;
    await _openPicker(tester, providerOrder: ['ready'], onSelected: (provider, model) async {
      picked = (provider, model);
      return true;
    });
    expect(find.byKey(const Key('recent_model_option_old-model')), findsNothing);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(picked, ('ready', 'ready-model'));
  });

  testWidgets('a catalog default is not marked while the active selection is unknown', (tester) async {
    fakeClient.snapshotResult = const ModelCacheSnapshotDto(
      instances: [
        ModelCacheInstanceDto(
          id: 'provider-1',
          displayName: 'Provider One',
          defaultModel: 'model-1',
          status: 'ready',
          isDefault: true,
          cacheStatus: 'fetched',
          models: [ModelCacheModelDto(id: 'model-1')],
        ),
      ],
      recent: [],
    );
    await _openPicker(tester, onSelected: (_, _) async => true);
    expect(find.byKey(const Key('model_option_model-1')), findsOneWidget);
    expect(find.byIcon(Icons.check_circle), findsNothing);
  });

  testWidgets('reopening a device with a remembered answer shows the rows in the first frame behind the 2 px line', (
    tester,
  ) async {
    fakeClient.snapshotResult = const ModelCacheSnapshotDto(
      instances: [
        ModelCacheInstanceDto(
          id: 'provider-1',
          displayName: 'Provider One',
          status: 'ready',
          isDefault: true,
          cacheStatus: 'fetched',
          models: [ModelCacheModelDto(id: 'old-model')],
        ),
      ],
      recent: [],
    );
    await _openPicker(tester, onSelected: (_, __) async => true);
    expect(find.text('old-model'), findsOneWidget);

    // Close the window; the answer stays with the catalog owner.
    await tester.tap(find.byKey(const Key('model_picker_close_btn')));
    await tester.pumpAndSettle();
    expect(find.byType(ModelPickerDialog), findsNothing);

    // Second opening: the read is slow.
    final gate = Completer<ModelCacheSnapshotDto>();
    fakeClient.snapshotGate = gate;
    fakeClient.snapshotResult = const ModelCacheSnapshotDto(
      instances: [
        ModelCacheInstanceDto(
          id: 'provider-1',
          displayName: 'Provider One',
          status: 'ready',
          isDefault: true,
          cacheStatus: 'fetched',
          models: [ModelCacheModelDto(id: 'new-model')],
        ),
      ],
      recent: [],
    );

    await tester.tap(find.text('Open'));
    await tester.pump();

    // First frame: the remembered rows are there behind the thin updating line.
    expect(find.text('old-model'), findsOneWidget);
    expect(find.byKey(const Key('model_picker_loading')), findsNothing);
    expect(find.byType(PickerWindow), findsOneWidget);
    expect(tester.widget<PickerWindow>(find.byType(PickerWindow)).isUpdating, isTrue);

    gate.complete(fakeClient.snapshotResult);
    await tester.pumpAndSettle();

    expect(find.text('new-model'), findsOneWidget);
    expect(find.text('old-model'), findsNothing);
    expect(tester.widget<PickerWindow>(find.byType(PickerWindow)).isUpdating, isFalse);
  });

  testWidgets('a quiet re-read replaces the answer in place keeping the open group, typed search and scroll offset', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    List<ModelCacheModelDto> modelsOf(String prefix, int count) =>
        List.generate(count, (i) => ModelCacheModelDto(id: '$prefix-${i + 1}'));

    fakeClient.snapshotResult = ModelCacheSnapshotDto(
      instances: [
        ModelCacheInstanceDto(
          id: 'provider-1',
          displayName: 'Provider One',
          status: 'ready',
          isDefault: true,
          cacheStatus: 'fetched',
          models: modelsOf('model', 12),
        ),
      ],
      recent: const [],
    );
    await _openPicker(tester, onSelected: (_, __) async => true);

    // Open the group and scroll down.
    await tester.ensureVisible(find.text('Load more (7 more)'));
    await tester.tap(find.text('Load more (7 more)'));
    await tester.pumpAndSettle();
    // The expanded group pushes its toggle below the fold; scroll to it.
    await tester.drag(find.byType(CustomScrollView), const Offset(0, -250));
    await tester.pumpAndSettle();
    expect(find.text('Show less'), findsOneWidget);
    final offsetBefore = _scrollOffsetOfPicker(tester);
    expect(offsetBefore, greaterThan(0));

    // Re-read: the new answer arrives slowly.
    final gate = Completer<ModelCacheSnapshotDto>();
    fakeClient.snapshotGate = gate;
    final refreshed = ModelCacheSnapshotDto(
      instances: [
        ModelCacheInstanceDto(
          id: 'provider-1',
          displayName: 'Provider One',
          status: 'ready',
          isDefault: true,
          cacheStatus: 'fetched',
          models: modelsOf('model', 13),
        ),
      ],
      recent: const [],
    );
    await tester.tap(find.byKey(const Key('model_picker_refresh_btn')));
    await tester.pump();
    expect(tester.widget<PickerWindow>(find.byType(PickerWindow)).isUpdating, isTrue);

    gate.complete(refreshed);
    await tester.pumpAndSettle();

    expect(find.text('model-13'), findsOneWidget);
    // The group stayed open (a collapsed group would list only the first 5
    // models) and the scroll offset did not move.
    expect(_scrollOffsetOfPicker(tester), offsetBefore);

    // Typed search survives the next quiet read.
    await tester.enterText(find.byType(TextField), 'model-12');
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('model_option_model-12')), findsOneWidget);
    expect(find.byKey(const Key('model_option_model-1')), findsNothing);

    final secondGate = Completer<ModelCacheSnapshotDto>();
    fakeClient.snapshotGate = secondGate;
    await tester.tap(find.byKey(const Key('model_picker_refresh_btn')));
    await tester.pump();
    secondGate.complete(refreshed);
    await tester.pumpAndSettle();

    expect(tester.widget<TextField>(find.byType(TextField)).controller!.text, 'model-12');
    expect(find.byKey(const Key('model_option_model-12')), findsOneWidget);
    expect(find.byKey(const Key('model_option_model-13')), findsNothing);
  });

  testWidgets('a failed quiet read keeps the remembered list', (tester) async {
    fakeClient.snapshotResult = const ModelCacheSnapshotDto(
      instances: [
        ModelCacheInstanceDto(
          id: 'provider-1',
          displayName: 'Provider One',
          status: 'ready',
          isDefault: true,
          cacheStatus: 'fetched',
          models: [ModelCacheModelDto(id: 'kept-model')],
        ),
      ],
      recent: [],
    );
    await _openPicker(tester, onSelected: (_, __) async => true);
    expect(find.text('kept-model'), findsOneWidget);
    await tester.tap(find.byKey(const Key('model_picker_close_btn')));
    await tester.pumpAndSettle();

    fakeClient.snapshotError = StateError('offline');
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();

    expect(find.text('kept-model'), findsOneWidget);
    expect(find.byKey(const Key('model_picker_loading')), findsNothing);
    expect(find.text('Could not load this section.'), findsNothing);
  });

  testWidgets('a first opening with nothing read yet shows the loading state, then the rows', (tester) async {
    final gate = Completer<ModelCacheSnapshotDto>();
    fakeClient.snapshotGate = gate;
    fakeClient.snapshotResult = const ModelCacheSnapshotDto(
      instances: [
        ModelCacheInstanceDto(
          id: 'provider-1',
          displayName: 'Provider One',
          status: 'ready',
          isDefault: true,
          cacheStatus: 'fetched',
          models: [ModelCacheModelDto(id: 'first-model')],
        ),
      ],
      recent: [],
    );

    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: Builder(
            builder: (context) => ElevatedButton(
              onPressed: () => showPickerWindow<void>(
                context,
                builder: (pickerContext, isSheet) =>
                    ModelPickerDialog(isSheet: isSheet, onSelected: (_, __) async => true),
              ),
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.byKey(const Key('model_picker_loading')), findsOneWidget);
    expect(find.text('first-model'), findsNothing);

    gate.complete(fakeClient.snapshotResult);
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('model_picker_loading')), findsNothing);
    expect(find.text('first-model'), findsOneWidget);
  });

  testWidgets('phone picker fits short content and caps long content', (tester) async {
    tester.view.physicalSize = const Size(402, 840);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await _openPicker(tester, onSelected: (_, _) async => true);
    expect(tester.getSize(find.byType(PickerWindow)).height, lessThan(400));
    await tester.tap(find.byKey(const Key('model_picker_close_btn')));
    await tester.pumpAndSettle();
    fakeClient.snapshotResult = ModelCacheSnapshotDto(
      instances: List.generate(8, (i) => ModelCacheInstanceDto(
        id: 'provider-$i', displayName: 'Provider $i', status: 'ready',
        isDefault: false, cacheStatus: 'fetched', models: [ModelCacheModelDto(id: 'model-$i')],
      )),
      recent: const [],
    );
    await _openPicker(tester, onSelected: (_, _) async => true);
    expect(tester.getSize(find.byType(PickerWindow)).height, closeTo(756, 1));
    await tester.drag(find.byType(CustomScrollView), const Offset(0, -500));
    await tester.pumpAndSettle();
    expect(_scrollOffsetOfPicker(tester), greaterThan(0));
  });

  testWidgets('inventory refresh and a brief disconnect keep the bound picker open', (tester) async {
    final device = DeviceConfig(id: 'dev-a', name: 'Device A', isOnline: true);
    final devices = _PickerDeviceCubit(DeviceActive(activeAgent: device, agents: [device]));
    addTearDown(devices.close);
    await _openPicker(tester, agent: device, devices: devices, onSelected: (_, _) async => true);
    for (final state in <DeviceState>[
      DeviceNoActive(agents: [device], isLoadingFromBackend: true),
      DeviceNoActive(agents: [device], errorMessage: 'offline'),
      DeviceActive(activeAgent: device.copyWith(isOnline: false), agents: [device]),
      DeviceActive(activeAgent: device, agents: [device]),
    ]) {
      devices.update(state);
      await tester.pumpAndSettle();
      expect(find.byType(ModelPickerDialog), findsOneWidget, reason: state.runtimeType.toString());
    }
    devices.update(const DeviceNoActive());
    await tester.pumpAndSettle();
    expect(find.byType(ModelPickerDialog), findsNothing);
  });

  testWidgets('changing the bound device closes the window; a late old answer and a tap do nothing', (
    tester,
  ) async {
    final deviceA = DeviceConfig(id: 'dev-a', name: 'Device A');
    final deviceB = DeviceConfig(id: 'dev-b', name: 'Device B');
    final scope = ValueNotifier<DeviceConfig?>(deviceA);
    addTearDown(scope.dispose);
    ModelCacheSnapshotDto snapshotOf(String model) => ModelCacheSnapshotDto(
      instances: [
        ModelCacheInstanceDto(
          id: 'provider-1',
          displayName: 'Provider One',
          status: 'ready',
          isDefault: true,
          cacheStatus: 'fetched',
          models: [ModelCacheModelDto(id: model)],
        ),
      ],
      recent: const [],
    );
    fakeClient.snapshotResult = snapshotOf('a-old');
    final picks = <String>[];
    await _openPicker(
      tester,
      agent: deviceA,
      deviceScope: scope,
      onSelected: (_, model) async {
        picks.add(model);
        return true;
      },
    );
    expect(find.text('a-old'), findsOneWidget);
    await tester.tap(find.byKey(const Key('model_picker_close_btn')));
    await tester.pumpAndSettle();

    final gate = Completer<ModelCacheSnapshotDto>();
    fakeClient.snapshotGate = gate;
    fakeClient.snapshotResult = snapshotOf('a-late');
    await tester.tap(find.text('Open'));
    await tester.pump();
    expect(find.text('a-old'), findsOneWidget);

    scope.value = deviceB;
    await tester.pump();
    final oldOption = find.byKey(const Key('model_option_a-old'));
    if (oldOption.evaluate().isNotEmpty) {
      await tester.tap(oldOption, warnIfMissed: false);
      await tester.pump();
    }
    expect(picks, isEmpty);

    gate.complete(snapshotOf('a-late'));
    await tester.pumpAndSettle();
    expect(find.byType(ModelPickerDialog), findsNothing);
    expect(find.text('a-late'), findsNothing);
  });

  testWidgets('two mounted windows keep their own device catalogs', (tester) async {
    ModelCacheSnapshotDto snapshotOf(String model) => ModelCacheSnapshotDto(
      instances: [
        ModelCacheInstanceDto(
          id: 'provider-$model',
          displayName: 'Provider $model',
          status: 'ready',
          isDefault: true,
          cacheStatus: 'fetched',
          models: [ModelCacheModelDto(id: model)],
        ),
      ],
      recent: const [],
    );
    final clientA = _FakeProviderSetupClient();
    final clientB = _FakeProviderSetupClient();
    final gateA = Completer<ModelCacheSnapshotDto>();
    clientA.snapshotGate = gateA;
    clientB.snapshotResult = snapshotOf('b-model');
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: Column(
            children: [
              Expanded(
                child: ModelPickerDialog(
                  agent: DeviceConfig(id: 'dev-a', name: 'Device A'),
                  client: clientA,
                  onSelected: (_, __) async => true,
                ),
              ),
              Expanded(
                child: ModelPickerDialog(
                  agent: DeviceConfig(id: 'dev-b', name: 'Device B'),
                  client: clientB,
                  onSelected: (_, __) async => true,
                ),
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.text('b-model'), findsOneWidget);
    expect(find.text('a-model'), findsNothing);

    gateA.complete(snapshotOf('a-late'));
    await tester.pumpAndSettle();
    expect(find.text('a-late'), findsOneWidget);
    expect(find.text('b-model'), findsOneWidget);
    expect(find.text('a-model'), findsNothing);
  });

  testWidgets('reopening during a slow refresh joins the same read', (tester) async {
    fakeClient.snapshotResult = const ModelCacheSnapshotDto(
      instances: [
        ModelCacheInstanceDto(
          id: 'provider-1',
          displayName: 'Provider One',
          status: 'ready',
          isDefault: true,
          cacheStatus: 'fetched',
          models: [ModelCacheModelDto(id: 'start-model')],
        ),
      ],
      recent: [],
    );
    await _openPicker(tester, onSelected: (_, __) async => true);
    expect(find.text('start-model'), findsOneWidget);
    await tester.tap(find.byKey(const Key('model_picker_close_btn')));
    await tester.pumpAndSettle();

    final gate = Completer<void>();
    fakeClient.refreshGate = gate;
    final snapshotsBefore = fakeClient.snapshotCalls;
    final refreshesBefore = fakeClient.refreshCalls.length;
    await tester.tap(find.text('Open'));
    await tester.pump();
    expect(find.text('start-model'), findsOneWidget);
    expect(tester.widget<PickerWindow>(find.byType(PickerWindow)).isUpdating, isTrue);
    expect(fakeClient.refreshCalls.length, refreshesBefore + 1);
    expect(fakeClient.snapshotCalls, snapshotsBefore, reason: 'no snapshot before the quiet refresh');

    await tester.tap(find.byKey(const Key('model_picker_close_btn')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Open'));
    await tester.pump();
    expect(find.text('start-model'), findsOneWidget);
    expect(fakeClient.refreshCalls.length, refreshesBefore + 1, reason: 'the pending refresh is joined');
    expect(fakeClient.snapshotCalls, snapshotsBefore);

    gate.complete();
    await tester.pumpAndSettle();
    expect(fakeClient.refreshCalls.length, refreshesBefore + 1);
    expect(fakeClient.snapshotCalls, snapshotsBefore + 1, reason: 'one fresh snapshot for the joined read');
    expect(find.text('start-model'), findsOneWidget);
  });

  test('a slow read on the same binding is joined, not restarted', () async {
    ModelCacheSnapshotDto snapshotOf(String model) => ModelCacheSnapshotDto(
      instances: [
        ModelCacheInstanceDto(
          id: 'provider-1',
          displayName: 'Provider One',
          status: 'ready',
          isDefault: true,
          cacheStatus: 'fetched',
          models: [ModelCacheModelDto(id: model)],
        ),
      ],
      recent: const [],
    );
    fakeClient.bindingKey = 'binding-1';
    fakeClient.snapshotResult = snapshotOf('fresh-model');
    final gate = Completer<ModelCacheSnapshotDto>();
    fakeClient.snapshotPlan.add(() => gate.future);
    final agent = DeviceConfig(id: 'dev-a', name: 'Device A');

    final first = fakeClient.readPickerCatalog(agent: agent);
    final second = fakeClient.readPickerCatalog(agent: agent);
    expect(identical(first, second), isTrue);
    expect(fakeClient.snapshotCalls, 1);

    gate.complete(snapshotOf('base-model'));
    final answers = await Future.wait([first, second]);
    expect(identical(answers[0], answers[1]), isTrue);
    expect(answers[0].snapshot.instances.single.models.single.id, 'fresh-model');
    expect(fakeClient.snapshotCalls, 2, reason: 'one base read plus its one fresh snapshot');
  });

  test('a reconnect during a slow read starts a new read and the late old answer changes nothing', () async {
    ModelCacheSnapshotDto snapshotOf(String model) => ModelCacheSnapshotDto(
      instances: [
        ModelCacheInstanceDto(
          id: 'provider-1',
          displayName: 'Provider One',
          status: 'ready',
          isDefault: true,
          cacheStatus: 'fetched',
          models: [ModelCacheModelDto(id: model)],
        ),
      ],
      recent: const [],
    );
    fakeClient.bindingKey = 'binding-1';
    final oldGate = Completer<ModelCacheSnapshotDto>();
    fakeClient.snapshotPlan.add(() => oldGate.future);
    fakeClient.snapshotPlan.add(() async => snapshotOf('new-base'));
    fakeClient.snapshotResult = snapshotOf('new-model');
    final agent = DeviceConfig(id: 'dev-a', name: 'Device A');
    final baseAnswers = <String>[];

    final oldRead = fakeClient.readPickerCatalog(
      agent: agent,
      onBaseAnswer: (answer) => baseAnswers.add(answer.snapshot.instances.single.models.single.id),
    );
    expect(fakeClient.snapshotCalls, 1);

    fakeClient.bindingKey = 'binding-2';
    final newRead = fakeClient.readPickerCatalog(
      agent: agent,
      onBaseAnswer: (answer) => baseAnswers.add(answer.snapshot.instances.single.models.single.id),
    );
    expect(identical(oldRead, newRead), isFalse);
    final newAnswer = await newRead;
    expect(newAnswer.snapshot.instances.single.models.single.id, 'new-model');
    expect(fakeClient.cachedPickerCatalog(agent: agent)?.snapshot.instances.single.models.single.id, 'new-model');

    oldGate.complete(snapshotOf('old-model'));
    await expectLater(oldRead, throwsA(isA<ModelPickerCatalogRetired>()));
    expect(baseAnswers, ['new-base'], reason: 'the overtaken read never publishes');
    expect(fakeClient.cachedPickerCatalog(agent: agent)?.snapshot.instances.single.models.single.id, 'new-model');
  });

  testWidgets('a known empty list stays empty when the quiet read fails offline', (tester) async {
    fakeClient.snapshotResult = const ModelCacheSnapshotDto(instances: [], recent: []);
    await _openPicker(tester, onSelected: (_, __) async => true);
    final l10n = AppLocalizations.of(tester.element(find.byType(ModelPickerDialog)))!;
    expect(find.text(l10n.noConfiguredProviders), findsOneWidget);
    await tester.tap(find.byKey(const Key('model_picker_close_btn')));
    await tester.pumpAndSettle();

    fakeClient.snapshotError = StateError('offline');
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('model_picker_loading')), findsNothing);
    expect(find.byKey(const Key('model_picker_retry_btn')), findsNothing);
    expect(find.text(l10n.modelsChangeLoadError), findsNothing);
    expect(find.text(l10n.noConfiguredProviders), findsOneWidget);
  });

  testWidgets('removing a device drops its remembered answer and a re-added device opens fresh', (
    tester,
  ) async {
    final deviceA = DeviceConfig(id: 'dev-a', name: 'Device A');
    ModelCacheSnapshotDto snapshotOf(String model) => ModelCacheSnapshotDto(
      instances: [
        ModelCacheInstanceDto(
          id: 'provider-1',
          displayName: 'Provider One',
          status: 'ready',
          isDefault: true,
          cacheStatus: 'fetched',
          models: [ModelCacheModelDto(id: model)],
        ),
      ],
      recent: const [],
    );
    fakeClient.snapshotResult = snapshotOf('old-a');
    await _openPicker(tester, agent: deviceA, onSelected: (_, __) async => true);
    expect(find.text('old-a'), findsOneWidget);
    await tester.tap(find.byKey(const Key('model_picker_close_btn')));
    await tester.pumpAndSettle();

    fakeClient.retainPickerDevices({});
    expect(fakeClient.cachedPickerCatalog(agent: deviceA), isNull);
    fakeClient.retainPickerDevices({'dev-a'});
    final gate = Completer<ModelCacheSnapshotDto>();
    fakeClient.snapshotGate = gate;
    fakeClient.snapshotResult = snapshotOf('new-a');
    await tester.tap(find.text('Open'));
    await tester.pump();

    expect(find.text('old-a'), findsNothing);
    expect(find.byKey(const Key('model_picker_loading')), findsOneWidget);
    gate.complete(snapshotOf('new-a'));
    await tester.pumpAndSettle();
    expect(find.text('new-a'), findsOneWidget);
  });

  testWidgets('sign-out drops retained answers and a late read never re-remembers them', (tester) async {
    final deviceA = DeviceConfig(id: 'dev-a', name: 'Device A');
    ModelCacheSnapshotDto snapshotOf(String model) => ModelCacheSnapshotDto(
      instances: [
        ModelCacheInstanceDto(
          id: 'provider-1',
          displayName: 'Provider One',
          status: 'ready',
          isDefault: true,
          cacheStatus: 'fetched',
          models: [ModelCacheModelDto(id: model)],
        ),
      ],
      recent: const [],
    );
    fakeClient.snapshotResult = snapshotOf('old-a');
    await _openPicker(tester, agent: deviceA, onSelected: (_, __) async => true);
    expect(find.text('old-a'), findsOneWidget);
    await tester.tap(find.byKey(const Key('model_picker_close_btn')));
    await tester.pumpAndSettle();

    final gate = Completer<void>();
    fakeClient.refreshGate = gate;
    await tester.tap(find.text('Open'));
    await tester.pump();
    expect(find.text('old-a'), findsOneWidget);
    await tester.tap(find.byKey(const Key('model_picker_close_btn')));
    await tester.pumpAndSettle();

    fakeClient.retainPickerDevices({'dev-a'}, reset: true);
    expect(fakeClient.cachedPickerCatalog(agent: deviceA), isNull);
    gate.complete();
    await tester.pumpAndSettle();
    expect(fakeClient.cachedPickerCatalog(agent: deviceA), isNull);

    fakeClient.refreshGate = null;
    final freshGate = Completer<ModelCacheSnapshotDto>();
    fakeClient.snapshotGate = freshGate;
    fakeClient.snapshotResult = snapshotOf('fresh-a');
    await tester.tap(find.text('Open'));
    await tester.pump();
    expect(find.text('old-a'), findsNothing);
    expect(find.byKey(const Key('model_picker_loading')), findsOneWidget);
    freshGate.complete(snapshotOf('fresh-a'));
    await tester.pumpAndSettle();
    expect(find.text('fresh-a'), findsOneWidget);
  });

  testWidgets('Add provider opens the chat filter for the bound device and stays on no match', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(402, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final agent = DeviceConfig(id: 'dev-a', name: 'Device A', isOnline: true);
    fakeClient.snapshotResult = ModelCacheSnapshotDto(
      instances: const [
        ModelCacheInstanceDto(
          id: 'provider-1',
          displayName: 'Provider One',
          status: 'ready',
          isDefault: true,
          cacheStatus: 'fetched',
          models: [ModelCacheModelDto(id: 'first-model')],
        ),
      ],
      recent: const [],
    );
    fakeClient.templatesResult = [
      _abilityTemplate(name: 'opencode-go', ability: 'chat'),
      _abilityTemplate(name: 'groq', ability: 'transcription'),
    ];
    final selected = <String>[];
    await _openPicker(
      tester,
      agent: agent,
      onSelected: (providerId, modelId) async {
        selected.add('$providerId/$modelId');
        return true;
      },
    );
    final l10n = AppLocalizations.of(tester.element(find.byType(ModelPickerDialog)))!;
    final add = find.byKey(const Key('model_picker_add_provider'));
    expect(add, findsOneWidget);
    expect(
      find.descendant(of: add, matching: find.text(l10n.modelsAddProvider)),
      findsOneWidget,
    );

    await tester.enterText(find.byKey(const Key('model_picker_search_input')), 'no-such-model');
    await tester.pumpAndSettle();
    expect(find.text(l10n.noModelsMatch('no-such-model')), findsOneWidget);
    expect(add, findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(selected, isEmpty, reason: 'the Add provider button is never a search result');

    await tester.ensureVisible(add);
    await tester.tap(add);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));

    expect(find.byType(ModelPickerDialog), findsNothing);
    expect(find.byKey(const Key('add_provider_sheet')), findsOneWidget);
    expect(find.byKey(const Key('add_provider_pick_row_opencode-go')), findsOneWidget);
    expect(find.byKey(const Key('add_provider_pick_row_groq')), findsNothing);
    expect(fakeClient.templateAgentIds.last, agent.id);
    expect(fakeClient.instanceAgentIds.last, agent.id);
  });

  testWidgets('Add provider handoff finishes at the tap and respects the device scope', (tester) async {
    tester.view.physicalSize = const Size(402, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final a = DeviceConfig(id: 'dev-a', name: 'Device A', isOnline: true);
    final b = DeviceConfig(id: 'dev-b', name: 'Device B', isOnline: true);
    final scope = ValueNotifier<DeviceConfig?>(a);
    addTearDown(scope.dispose);
    final observer = _PickerRouteObserver();
    fakeClient.templatesResult = [_abilityTemplate(name: 'opencode-go', ability: 'chat')];
    await _openPicker(tester, agent: a, deviceScope: scope, observer: observer, onSelected: (_, _) async => true);
    final add = find.byKey(const Key('model_picker_add_provider'));
    final sheet = find.byKey(const Key('add_provider_sheet'));

    scope.value = b;
    final beforeStaleTap = observer.pushes;
    await tester.tap(add);
    await tester.pumpAndSettle();
    expect(observer.pushes, beforeStaleTap);
    expect(sheet, findsNothing);

    scope.value = a;
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    final beforeCurrentTap = observer.pushes;
    await tester.tap(add);
    expect(observer.pushes, beforeCurrentTap + 1, reason: 'the Add route is pushed before the next frame');
    scope.value = b;
    await tester.pumpAndSettle();
    expect(sheet, findsOneWidget);
    expect(fakeClient.templateAgentIds.last, a.id);
  });

  testWidgets('Add provider is hidden when the bound device is offline', (tester) async {
    final offline = DeviceConfig(id: 'dev-a', name: 'Device A', isOnline: false);
    fakeClient.snapshotResult = ModelCacheSnapshotDto(
      instances: const [
        ModelCacheInstanceDto(
          id: 'provider-1',
          displayName: 'Provider One',
          status: 'ready',
          isDefault: true,
          cacheStatus: 'fetched',
          models: [ModelCacheModelDto(id: 'first-model')],
        ),
      ],
      recent: const [],
    );
    await _openPicker(tester, agent: offline, onSelected: (_, _) async => true);
    expect(find.text('first-model'), findsOneWidget);
    expect(find.byKey(const Key('model_picker_add_provider')), findsNothing);
  });
}
