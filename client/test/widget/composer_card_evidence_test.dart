// Composer frame and bottom-row evidence renders (Task 1233, card 775 tasks 1-2).
//
// Real fonts, fixed pumps, never `pumpAndSettle`. Screenshots are written only
// when SANAD_COMPOSER_EVIDENCE_DIR is set so ordinary test runs stay side-effect
// free.

import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:sanad_client/core/di/injection.dart';
import 'package:sanad_client/core/presentation/bloc/appearance/appearance_state.dart';
import 'package:sanad_client/core/theme/app_themes.dart';
import 'package:sanad_client/features/conversations/data/repositories/conversation_cache_repository.dart';
import 'package:sanad_client/features/conversations/domain/models/device_workspace.dart';
import 'package:sanad_client/features/conversations/domain/models/message_delivery_intent.dart';
import 'package:sanad_client/features/conversations/domain/models/session.dart';
import 'package:sanad_client/features/conversations/domain/models/thinking_control.dart';
import 'package:sanad_client/features/conversations/domain/stores/conversation_cache_store.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/conversation_input_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/conversation_visual_state.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_messages_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/screens/brain_activity_view.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/conversation_input/composer_surface.dart';
import 'package:sanad_client/features/devices/data/device_connection_coordinator.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/devices/domain/stores/device_capabilities_store.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_capabilities_cubit.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_cubit.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_state.dart';
import 'package:sanad_client/features/dictation/presentation/bloc/dictation_cubit.dart';
import 'package:sanad_client/features/provider_setup/data/models/model_cache_snapshot_dto.dart';
import 'package:sanad_client/features/provider_setup/data/models/provider_usage_dto.dart';
import 'package:sanad_client/features/provider_setup/data/provider_setup_client.dart';
import 'package:sanad_client/features/provider_setup/presentation/bloc/provider_usage_cubit.dart';
import 'package:sanad_client/features/voice/presentation/bloc/voice_stream_cubit.dart';
import 'package:sanad_client/infrastructure/local_tools/workspace_policy.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:sanad_client/utils/app_platform.dart';

import '../helpers/dictation_fakes.dart';
import '../helpers/fake_conversation_repository.dart';
import '../helpers/fake_device_preferences_repository.dart';
import '../helpers/fake_device_repository.dart';
import '../helpers/fake_socket.dart';
import '../helpers/pump_app.dart' show FakeVoiceStreamCubit;

const _providerId = 'provider-1';
const _modelId = 'deepseek-v4.1-flash';

class _FakeProviderClient extends ProviderSetupClient {
  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();

  @override
  Future<ModelCacheSnapshotDto> modelSnapshot({DeviceConfig? agent}) async {
    return ModelCacheSnapshotDto(
      instances: [
        ModelCacheInstanceDto(
          id: _providerId,
          displayName: 'OpenCode Go',
          status: 'ready',
          isDefault: true,
          cacheStatus: 'fetched',
          models: [
            ModelCacheModelDto(
              id: _modelId,
              thinkingControl: ThinkingControlDescriptorDto(
                status: ThinkingCapabilityStatus.supported,
                kind: ThinkingControlKind.effort,
                defaultOptionId: 'max',
                options: [
                  ThinkingControlOptionDto(id: 'off', label: 'Off', isOff: true),
                  ThinkingControlOptionDto(id: 'low', label: 'Low'),
                  ThinkingControlOptionDto(id: 'medium', label: 'Medium'),
                  ThinkingControlOptionDto(id: 'high', label: 'High'),
                  ThinkingControlOptionDto(id: 'xhigh', label: 'XHigh'),
                  ThinkingControlOptionDto(id: 'max', label: 'Max'),
                ],
              ),
            ),
          ],
        ),
      ],
      recent: const [],
    );
  }

  @override
  Stream<ModelCacheUpdateEvent> get modelUpdates => const Stream<ModelCacheUpdateEvent>.empty();

  @override
  Future<List<RecentModelDto>> modelRecentList({DeviceConfig? agent}) async => const [];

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
  }) async => const ProviderUsageSupportDto(support: {_providerId: true});

  @override
  Future<ProviderUsageResultDto> usageGet({
    required String providerInstanceId,
    DeviceConfig? agent,
  }) async {
    return ProviderUsageResultDto(
      status: 'available',
      providerInstanceId: providerInstanceId,
      snapshot: ProviderUsageSnapshotDto(
        providerInstanceId: providerInstanceId,
        providerTemplateId: 'openai',
        source: 'test',
        fetchedAt: DateTime.utc(2026, 1, 1),
        windows: const [
          ProviderUsageWindowDto(type: 'five_hour', label: '5h', usedPercent: 44),
        ],
      ),
    );
  }
}

Future<void> _loadFonts() async {
  final cairo = FontLoader('Cairo');
  for (final weight in ['Regular', 'Medium', 'SemiBold', 'Bold']) {
    cairo.addFont(rootBundle.load('assets/fonts/Cairo-$weight.ttf'));
  }
  await cairo.load();
  final materialIcons = FontLoader('MaterialIcons');
  materialIcons.addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'));
  await materialIcons.load();
  for (final family in ['MaterialSymbolsOutlined', 'MaterialSymbolsRounded', 'MaterialSymbolsSharp']) {
    final font = rootBundle.load('packages/material_symbols_icons/lib/fonts/$family.ttf');
    for (final registered in [family, 'packages/material_symbols_icons/$family']) {
      final loader = FontLoader(registered);
      loader.addFont(font);
      await loader.load();
    }
  }
}

class _Harness {
  late FakeSanadSocketService socket;
  late TestDeviceCubit agentCubit;
  late DeviceCapabilitiesStore capabilities;
  late DeviceConnectionCoordinator resolver;
  late FakeConversationRepository conversationRepository;
  late SessionCubit sessionCubit;
  late SessionMessagesCubit messagesCubit;
  late ProviderUsageCubit usageCubit;
  late DictationCubit dictationCubit;
  final agent = DeviceConfig(id: 'agent-1', name: 'SanadAgent', isOnline: true);

  Future<void> setUp() async {
    await getIt.reset(dispose: false);
    socket = FakeSanadSocketService();
    socket.setConnected(true);
    socket.autoCapabilitiesPayload = const {
      'supports_workspaces': true,
      'supports_workspace_selection': true,
      'workspace_required': false,
      'supports_tool_permissions': true,
      'supports_thinking_mode_change': true,
      'supports_dictation': true,
      'thinking_mode_source': 'model',
      'thinking_mode_scope': 'message',
    };
    final agentRepository = FakeDeviceRepository();
    final agentClientRegistry = FakeDeviceClientRegistry();
    agentCubit = TestDeviceCubit(
      socketService: socket,
      agentRepository: agentRepository,
      agentClientRegistry: agentClientRegistry,
    );
    resolver = createTestResolver(cloudSocket: socket, localSocket: socket);
    capabilities = DeviceCapabilitiesStore(resolver);
    conversationRepository = FakeConversationRepository();
    final cacheStore = ConversationCacheStore();
    final cacheRepository = ConversationCacheRepository(
      cache: cacheStore,
      transport: conversationRepository,
    );
    agentRepository.seedAgents([agent], activeAgentId: agent.id);
    agentCubit.emitState(DeviceActive(activeAgent: agent, agents: [agent]));
    sessionCubit = SessionCubit(
      agentCubit: agentCubit,
      socketService: socket,
      conversationRepository: conversationRepository,
      conversationCacheRepository: cacheRepository,
    );
    messagesCubit = SessionMessagesCubit(
      agentCubit: agentCubit,
      sessionCubit: sessionCubit,
      conversationRepository: conversationRepository,
      conversationCacheRepository: cacheRepository,
      preferencesRepository: FakeDevicePreferencesRepository(),
    );
    dictationCubit = DictationCubit(
      resolver: FakeDictationResolver(),
      capture: SilentDictationCapture(),
      sessionIdFactory: () => 'session-1',
    );
    final providerClient = _FakeProviderClient();
    getIt.registerSingleton<ProviderSetupClient>(providerClient);
    usageCubit = ProviderUsageCubit(client: providerClient, localDeviceId: 'hardware-1');
    getIt.registerSingleton<ProviderUsageCubit>(usageCubit);
    sessionCubit.markSessionSelectedSync(
      Session(
        id: 'session-1',
        title: 'Session 1',
        deviceId: agent.id,
        createdAt: DateTime(2026, 1, 1),
        updatedAt: DateTime(2026, 1, 1),
        modelProvider: _providerId,
        model: _modelId,
        workspaceId: 'exec_root:/work/root',
        workspacePath: '/work/root',
        workspaceName: 'root',
        metadata: const {
          'execution_root': '/work/root',
          'permission_mode': 'full_access',
        },
      ),
    );
  }

  Future<void> dispose() async {
    if (getIt.isRegistered<ProviderUsageCubit>()) {
      await getIt.unregister<ProviderUsageCubit>();
    }
    if (getIt.isRegistered<ProviderSetupClient>()) {
      await getIt.unregister<ProviderSetupClient>();
    }
    await dictationCubit.close().timeout(const Duration(seconds: 2), onTimeout: () {});
    await usageCubit.close().timeout(const Duration(seconds: 2), onTimeout: () {});
    await messagesCubit.close().timeout(const Duration(seconds: 2), onTimeout: () {});
    await sessionCubit.close().timeout(const Duration(seconds: 2), onTimeout: () {});
    await agentCubit.close().timeout(const Duration(seconds: 2), onTimeout: () {});
    capabilities.dispose();
    resolver.dispose();
    await conversationRepository.dispose().timeout(const Duration(seconds: 2), onTimeout: () {});
    socket.dispose();
    await getIt.reset(dispose: false);
  }

  Widget app({required GlobalKey boundaryKey, required Locale locale}) {
    return RepaintBoundary(
      key: boundaryKey,
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: AppThemes.themeForStyle(
          AppThemeStyle.dark,
          fontFamily: AppFontFamily.cairo,
        ),
        locale: locale,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          backgroundColor: const Color(0xFF15171A),
          body: MultiBlocProvider(
            providers: [
              BlocProvider<VoiceStreamCubit>.value(value: FakeVoiceStreamCubit()),
              BlocProvider<DictationCubit>.value(value: dictationCubit),
              BlocProvider<DeviceCubit>.value(value: agentCubit),
              BlocProvider<DeviceCapabilitiesCubit>(
                create: (_) => DeviceCapabilitiesCubit(capabilities: capabilities, agentCubit: agentCubit),
              ),
              BlocProvider<SessionCubit>.value(value: sessionCubit),
              BlocProvider<SessionMessagesCubit>.value(value: messagesCubit),
              BlocProvider<ConversationInputCubit>(
                create: (_) => ConversationInputCubit(messagesCubit: messagesCubit),
              ),
            ],
            child: BrainActivityView(
              messagesStream: null,
              initialMessages: const [],
              sessionId: 'session-1',
              composerSessionId: 'session-1',
              onSendMessage: (_, {MessageDeliveryIntent intent = MessageDeliveryIntent.auto, sendStamp}) {},
              visualState: ConversationVisualState.activeSession,
            ),
          ),
        ),
      ),
    );
  }

  Future<void> pumpFrames(WidgetTester tester, int count) async {
    for (var i = 0; i < count; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
  }
}

Future<void> _capture(WidgetTester tester, GlobalKey boundaryKey, String fileName) async {
  final evidenceDir = Platform.environment['SANAD_COMPOSER_EVIDENCE_DIR']?.trim();
  if (evidenceDir == null || evidenceDir.isEmpty) return;
  final boundary = boundaryKey.currentContext!.findRenderObject()! as RenderRepaintBoundary;
  await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 2.0);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    final dir = Directory(evidenceDir);
    if (!dir.existsSync()) dir.createSync(recursive: true);
    File('${dir.path}/$fileName').writeAsBytesSync(data!.buffer.asUint8List());
  });
}

void main() {
  final cases =
      <
        ({
          String name,
          Size size,
          bool mobile,
          double safeBottom,
          bool openThinkingMenu,
          bool fullAccess,
        })
      >[
        (
          name: 'composer-b1-402-ar.png',
          size: const Size(402, 874),
          mobile: true,
          safeBottom: 34,
          openThinkingMenu: false,
          fullAccess: false,
        ),
        (
          name: 'composer-b1-402-ar-full.png',
          size: const Size(402, 874),
          mobile: true,
          safeBottom: 34,
          openThinkingMenu: false,
          fullAccess: true,
        ),
        (
          name: 'composer-b1-360-ar.png',
          size: const Size(360, 800),
          mobile: true,
          safeBottom: 34,
          openThinkingMenu: false,
          fullAccess: false,
        ),
        (
          name: 'composer-b1-360-en.png',
          size: const Size(360, 800),
          mobile: true,
          safeBottom: 34,
          openThinkingMenu: false,
          fullAccess: false,
        ),
        (
          name: 'composer-b2-menu-ar.png',
          size: const Size(402, 874),
          mobile: true,
          safeBottom: 34,
          openThinkingMenu: true,
          fullAccess: false,
        ),
        (
          name: 'composer-b4-desktop-ar.png',
          size: const Size(960, 720),
          mobile: false,
          safeBottom: 0,
          openThinkingMenu: false,
          fullAccess: false,
        ),
      ];

  late _Harness harness;

  setUp(() async {
    harness = _Harness();
    await harness.setUp();
  });

  tearDown(() async {
    await harness.dispose();
  });

  for (final locale in [const Locale('ar'), const Locale('en')]) {
    for (final safeBottom in [0.0, 24.0, 34.0]) {
      testWidgets('360 pt ${locale.languageCode} at 200% with bottom inset $safeBottom', (tester) async {
        await tester.runAsync(_loadFonts);
        AppPlatform.overrideIsMobile = true;
        addTearDown(() => AppPlatform.overrideIsMobile = null);
        tester.binding.platformDispatcher.textScaleFactorTestValue = 2;
        addTearDown(tester.binding.platformDispatcher.clearTextScaleFactorTestValue);
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(360, 800);
        tester.view.viewPadding = FakeViewPadding(bottom: safeBottom);
        tester.view.padding = FakeViewPadding(bottom: safeBottom);
        addTearDown(tester.view.reset);
        final boundaryKey = GlobalKey();
        await tester.pumpWidget(harness.app(boundaryKey: boundaryKey, locale: locale));
        await harness.pumpFrames(tester, 12);

        void expectLayout(double expectedBottom) {
          expect(tester.takeException(), isNull);
          final frame = tester.getRect(find.byKey(const Key('composer_surface')));
          expect(frame.left, 8);
          expect(frame.right, 352);
          expect(frame.bottom, expectedBottom);
          expect(tester.getSize(find.byKey(const Key('composer_bottom_row'))).height, 48);
          expect(find.text(_modelId), findsOneWidget);
        }

        expectLayout(800 - ComposerSurface.bottomGapFor(safeBottom));
        await tester.tap(find.byKey(const Key('chat_input')));
        tester.view.viewInsets = const FakeViewPadding(bottom: 300);
        tester.view.padding = const FakeViewPadding();
        await harness.pumpFrames(tester, 12);
        expectLayout(492);
        if (safeBottom == 24) {
          await _capture(tester, boundaryKey, 'composer-360-${locale.languageCode}-large-keyboard.png');
        }
        tester.view.viewInsets = const FakeViewPadding();
        tester.view.padding = FakeViewPadding(bottom: safeBottom);
        await harness.pumpFrames(tester, 12);
        expectLayout(800 - ComposerSurface.bottomGapFor(safeBottom));
      });
    }
  }

  for (final testCase in cases) {
    testWidgets(
      'evidence ${testCase.name}',
      (tester) async {
        await tester.runAsync(() async {
          await _loadFonts();
        });
        AppPlatform.overrideIsMobile = testCase.mobile;
        AppPlatform.overrideIsDesktop = !testCase.mobile;
        addTearDown(() {
          AppPlatform.overrideIsMobile = null;
          AppPlatform.overrideIsDesktop = null;
        });
        tester.view.devicePixelRatio = 1.0;
        tester.view.physicalSize = testCase.size;
        tester.view.padding = FakeViewPadding(bottom: testCase.safeBottom);
        tester.view.viewPadding = FakeViewPadding(bottom: testCase.safeBottom);
        addTearDown(tester.view.reset);

        final boundaryKey = GlobalKey();
        final locale = testCase.name.endsWith('-en.png') ? const Locale('en') : const Locale('ar');
        await tester.pumpWidget(harness.app(boundaryKey: boundaryKey, locale: locale));
        await harness.pumpFrames(tester, 12);
        expect(tester.takeException(), isNull);

        if (testCase.fullAccess) {
          harness.conversationRepository.seededWorkspacePolicies['/work/root'] = const WorkspacePolicy(
            permissionMode: WorkspacePermissionMode.fullAccess,
          );
          harness.messagesCubit.selectWorkspace(DeviceWorkspace(
            id: 'exec_root:/work/root',
            path: '/work/root',
            name: 'root',
          ));
          await harness.pumpFrames(tester, 12);
          final shield = find.descendant(
            of: find.byKey(const Key('permission_mode_selector_button')),
            matching: find.byIcon(Icons.shield_outlined),
          );
          expect(tester.widget<Icon>(shield).color, const Color(0xFFFBBF24));
        }

        if (testCase.openThinkingMenu) {
          await tester.tap(find.byKey(const Key('route_thinking_mode_selector_button')));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 350));
          await tester.pump(const Duration(milliseconds: 50));
          expect(find.byKey(const Key('thinking_mode_option_max')), findsOneWidget);
        }

        final chipIcon = find.descendant(
          of: find.byKey(const Key('route_thinking_mode_selector_button')),
          matching: find.byIcon(Symbols.neurology),
        );
        expect(
          tester.widget<Icon>(chipIcon).color,
          const Color(0xFFA9A9A9),
          reason: 'neutral thinking icon in the dark theme',
        );

        final surface = find.byKey(const Key('composer_surface'));
        final surfaceRect = tester.getRect(surface);
        final modelChip = find.byKey(const Key('model_selector_btn'));
        final fill = find.descendant(of: modelChip, matching: find.byType(FractionallySizedBox));
        final fillBox = find.descendant(of: fill, matching: find.byType(DecoratedBox));
        if (!testCase.openThinkingMenu) {
          final chipRect = tester.getRect(modelChip);
          final fillRect = tester.getRect(fillBox);
          expect(fillRect.left - chipRect.left, closeTo(1, 0.01));
          expect(fillRect.top, closeTo(chipRect.top + 1, 0.01));
          expect(fillRect.bottom, closeTo(chipRect.bottom - 1, 0.01));
          final fillDecoration = tester.widget<DecoratedBox>(fillBox).decoration as BoxDecoration;
          expect(fillDecoration.borderRadius, const BorderRadius.horizontal(left: Radius.circular(11)));
        }
        if (testCase.size.width == 402 && !testCase.openThinkingMenu) {
          final model = tester.renderObject<RenderParagraph>(find.text(_modelId));
          expect(model.didExceedMaxLines, isFalse, reason: 'the example model name fits at iPhone 17 width');
        }
        expect(
          testCase.size.height - surfaceRect.bottom,
          closeTo(ComposerSurface.bottomGapFor(testCase.safeBottom), 0.01),
        );
        expect(tester.getSize(find.byKey(const Key('composer_bottom_row'))).height, 48);
        expect(tester.takeException(), isNull);

        await _capture(tester, boundaryKey, testCase.name);
      },
      timeout: const Timeout(Duration(seconds: 60)),
    );
  }
}
