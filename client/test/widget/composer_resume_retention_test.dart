// Card 775 task 4: composer resume keeps the last accepted snapshot visible
// (display only) while the new one loads and replaces it in one step; a fixed
// placeholder appears only when nothing was ever known.
//
// The evidence tests render the approved b1 board states in Arabic at 402 pt
// and 360 pt and on a wide desktop layout, and write PNGs only when
// SANAD_COMPOSER_EVIDENCE_DIR is set. Every test uses fixed pumps (never
// pumpAndSettle) and real fonts.

import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/core/di/injection.dart';
import 'package:sanad_client/core/presentation/bloc/appearance/appearance_state.dart';
import 'package:sanad_client/core/presentation/bloc/locale/locale_cubit.dart' show kSupportedLocales;
import 'package:sanad_client/core/theme/app_themes.dart';
import 'package:sanad_client/features/conversations/domain/diagnostics/conversation_latency_trace.dart';
import 'package:sanad_client/features/conversations/domain/models/device_workspace.dart';
import 'package:sanad_client/features/conversations/domain/models/message_delivery_intent.dart';
import 'package:sanad_client/features/conversations/domain/models/session.dart';
import 'package:sanad_client/features/conversations/domain/models/thinking_control.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/composer_slash_commands_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/conversation_input_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/conversation_input_state.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_messages_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_messages_state.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_state.dart';
import 'package:sanad_client/features/conversations/presentation/controllers/slash_command_text_controller.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/conversation_input/conversation_input_composer.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/conversation_input/conversation_input_slices.dart';
import 'package:sanad_client/features/devices/domain/models/capability.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/provider_setup/data/models/model_cache_snapshot_dto.dart';
import 'package:sanad_client/features/provider_setup/data/models/provider_instance_dto.dart';
import 'package:sanad_client/features/provider_setup/data/models/provider_usage_dto.dart';
import 'package:sanad_client/features/provider_setup/data/provider_setup_client.dart';
import 'package:sanad_client/features/provider_setup/presentation/bloc/provider_usage_cubit.dart';
import 'package:sanad_client/features/voice/presentation/bloc/voice_stream_cubit.dart';
import 'package:sanad_client/infrastructure/local_tools/workspace_policy.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:sanad_client/shared/widgets/app_menu.dart';
import 'package:sanad_client/utils/app_platform.dart';

import '../helpers/pump_app.dart' show FakeVoiceStreamCubit;

const _providerId = 'provider-1';
const _modelId = 'model-a';

/// Reads the option ids of the built thinking menu without opening it.
List<String> thinkingMenuOptionIds(WidgetTester tester) {
  final finder = find.byKey(const Key('route_thinking_mode_selector_button'));
  expect(finder, findsOneWidget);
  final button = tester.widget<AppMenuButton<String>>(finder);
  final menu = button.menuBuilder(tester.element(finder));
  return menu.entries
      .whereType<AppMenuItem<String>>()
      .map((item) => item.value!)
      .toList(growable: false);
}

ModelCacheSnapshotDto _snapshotFor({
  required String providerName,
  required String defaultOptionId,
  required List<ThinkingControlOptionDto> options,
}) => ModelCacheSnapshotDto(
  instances: [
    ModelCacheInstanceDto(
      id: _providerId,
      displayName: providerName,
      status: 'ready',
      isDefault: true,
      cacheStatus: 'fetched',
      models: [
        ModelCacheModelDto(
          id: _modelId,
          thinkingControl: ThinkingControlDescriptorDto(
            status: ThinkingCapabilityStatus.supported,
            defaultOptionId: defaultOptionId,
            options: options,
          ),
        ),
      ],
    ),
  ],
  recent: const [],
);

ModelCacheSnapshotDto _highSnapshot({String providerName = 'OpenCode Go'}) => _snapshotFor(
  providerName: providerName,
  defaultOptionId: 'high',
  options: const [
    ThinkingControlOptionDto(id: 'low', label: 'Low'),
    ThinkingControlOptionDto(id: 'high', label: 'High'),
  ],
);

ModelCacheSnapshotDto _maxSnapshot({String providerName = 'Provider Two'}) => _snapshotFor(
  providerName: providerName,
  defaultOptionId: 'max',
  options: const [
    ThinkingControlOptionDto(id: 'max', label: 'Max'),
  ],
);

class _ResumeClient implements ProviderSetupClient {
  String bindingKey = 'binding-1';
  String currentBindingKey = 'binding-1';
  Completer<ModelCacheSnapshotDto>? pendingSnapshot;
  ModelCacheSnapshotDto snapshotResult = _highSnapshot();
  ProviderUsageSupportDto support = const ProviderUsageSupportDto(support: {_providerId: true});
  ProviderUsageResultDto usage = ProviderUsageResultDto(
    status: 'available',
    providerInstanceId: _providerId,
    snapshot: ProviderUsageSnapshotDto(
      providerInstanceId: _providerId,
      providerTemplateId: 'opencode-go',
      source: 'test',
      fetchedAt: DateTime.utc(2026, 1, 1),
      windows: const [
        ProviderUsageWindowDto(type: 'five_hour', label: '5h', usedPercent: 50),
      ],
    ),
  );
  bool failBindingLookup = false;
  bool failSnapshotRead = false;
  int readCalls = 0;
  int bindingLookupCalls = 0;
  int _sequence = 0;
  final modelUpdatesController = StreamController<ModelCacheUpdateEvent>.broadcast();
  final modelSnapshotsController = StreamController<ModelSnapshotPublication>.broadcast();

  @override
  int get modelSnapshotStartSequence => _sequence;

  @override
  int get modelSnapshotProvenanceSequence => _sequence;

  @override
  Future<String> modelSnapshotBindingKey({DeviceConfig? agent}) async {
    bindingLookupCalls += 1;
    if (failBindingLookup) throw StateError('binding lookup failed');
    return bindingKey;
  }

  @override
  String? modelSnapshotCurrentBindingKey({DeviceConfig? agent}) => currentBindingKey;

  @override
  Future<ModelCacheSnapshotDto> modelSnapshot({DeviceConfig? agent}) async {
    return (await readModelSnapshot(agent: agent)).snapshot;
  }

  @override
  Future<ModelSnapshotReadResult> readModelSnapshot({DeviceConfig? agent}) async {
    readCalls += 1;
    _sequence += 1;
    final start = _sequence;
    if (failSnapshotRead) throw StateError('snapshot read failed');
    final pending = pendingSnapshot;
    final snapshot = pending != null ? await pending.future : snapshotResult;
    return ModelSnapshotReadResult(
      snapshot: snapshot,
      transportKey: bindingKey,
      startSequence: start,
    );
  }

  @override
  Stream<ModelCacheUpdateEvent> get modelUpdates => modelUpdatesController.stream;

  @override
  Stream<ModelSnapshotPublication> get modelSnapshots => modelSnapshotsController.stream;

  @override
  Future<ProviderUsageSupportDto> usageSupport({
    required List<String> providerInstanceIds,
    DeviceConfig? agent,
  }) async => support;

  @override
  Future<ProviderUsageResultDto> usageGet({
    required String providerInstanceId,
    DeviceConfig? agent,
  }) async => usage;

  @override
  Future<List<RecentModelDto>> modelRecentList({DeviceConfig? agent}) async => const [];

  @override
  Future<void> modelRecentRecord({
    required String providerInstanceId,
    required String modelId,
    DeviceConfig? agent,
  }) async {}

  @override
  Future<List<ProviderInstanceDto>> listInstances({DeviceConfig? agent}) async => const [];

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

class _ResumeSessionCubit extends Cubit<SessionState> implements SessionCubit {
  _ResumeSessionCubit(Session? session) : super(SessionState(selectedSession: session));

  void setSession(Session? session) => emit(SessionState(selectedSession: session));

  void setThinkingMode(String? thinkingMode) {
    final session = state.selectedSession;
    if (session == null) return;
    final trimmed = thinkingMode?.trim();
    emit(
      state.copyWith(
        selectedSession: trimmed == null || trimmed.isEmpty
            ? session.copyWith(clearThinkingMode: true)
            : session.copyWith(thinkingMode: trimmed),
      ),
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _ResumeSessionMessagesCubit extends Cubit<SessionMessagesState> implements SessionMessagesCubit {
  _ResumeSessionMessagesCubit() : super(const SessionMessagesState());

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _RecordingInputCubit extends Cubit<ConversationInputState> implements ConversationInputCubit {
  _RecordingInputCubit(this.sessionCubit) : super(const ConversationInputState());

  final _ResumeSessionCubit sessionCubit;
  final List<String?> selectedThinkingModes = [];
  final List<String?> admissions = [];

  @override
  void setDraftScope({required String? deviceId, required String? sessionId}) {}

  @override
  String? get explicitNextMessageThinkingMode => null;

  @override
  void admitRouteThinkingMode(String? thinkingMode) => admissions.add(thinkingMode);

  @override
  void reportRouteThinkingAdmission({
    required String? providerId,
    required String? modelId,
    required bool admitsSelection,
  }) {}

  @override
  Future<void> selectThinkingMode({
    required CapabilityValueScope scope,
    String? thinkingMode,
  }) async {
    selectedThinkingModes.add(thinkingMode);
    sessionCubit.setThinkingMode(thinkingMode);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late _ResumeClient client;
  late ProviderUsageCubit usageCubit;
  late SlashCommandTextController chatController;
  late FocusNode focusNode;
  late ComposerSlashCommandsCubit slashCubit;
  late FakeVoiceStreamCubit voiceCubit;
  late _ResumeSessionCubit sessionCubit;
  late _ResumeSessionMessagesCubit messagesCubit;
  late _RecordingInputCubit inputCubit;
  late GlobalKey boundaryKey;

  final agent = DeviceConfig(id: 'agent-1', name: 'SanadAgent', isOnline: true);
  final agentSlice = ConversationInputAgentSlice(activeAgent: agent, agents: [agent]);

  Session sessionFor(String id, {DateTime? updatedAt, String? thinkingMode}) => Session(
    id: id,
    title: id,
    createdAt: DateTime.utc(2026, 1, 1),
    updatedAt: updatedAt ?? DateTime.utc(2026, 1, 1),
    modelProvider: _providerId,
    model: _modelId,
    thinkingMode: thinkingMode,
  );
  const workspace = DeviceWorkspace(id: 'workspace-1', name: 'Project', path: '/project');
  const capabilities = Capability(
    supportsModelChange: true,
    supportsToolPermissions: true,
    supportsThinkingModeChange: true,
    thinkingModeSource: ThinkingModeSource.model,
  );

  Future<void> loadFonts() async {
    final cairo = FontLoader('Cairo');
    for (final weight in ['Regular', 'Medium', 'SemiBold', 'Bold']) {
      cairo.addFont(rootBundle.load('assets/fonts/Cairo-$weight.ttf'));
    }
    await cairo.load();
    final materialIcons = FontLoader('MaterialIcons');
    materialIcons.addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'));
    await materialIcons.load();
    for (final family in [
      'MaterialSymbolsOutlined',
      'MaterialSymbolsRounded',
      'MaterialSymbolsSharp',
    ]) {
      final font = rootBundle.load('packages/material_symbols_icons/lib/fonts/$family.ttf');
      for (final registered in [family, 'packages/material_symbols_icons/$family']) {
        final loader = FontLoader(registered);
        loader.addFont(font);
        await loader.load();
      }
    }
  }

  ConversationInputSlice sliceFor({
    String? nextMessageThinkingMode,
    WorkspacePermissionMode permissionMode = WorkspacePermissionMode.fullAccess,
    bool isLoadingPermissionMode = false,
  }) => ConversationInputSlice(
    isProcessing: false,
    nextMessageProviderId: _providerId,
    nextMessageModel: _modelId,
    nextMessageThinkingMode: nextMessageThinkingMode,
    availableWorkspaces: const [workspace],
    selectedWorkspace: workspace,
    isLoadingWorkspaces: false,
    requiresWorkspace: false,
    permissionMode: permissionMode,
    isLoadingPermissionMode: isLoadingPermissionMode,
    pendingSuspendedRequest: null,
    runtimeNotice: null,
    queuedMessages: const [],
  );

  Future<void> pumpComposer(
    WidgetTester tester, {
    required ConversationInputSlice slice,
    Locale locale = const Locale('en'),
    AppThemeStyle style = AppThemeStyle.dark,
    double width = 402,
    bool mobile = true,
  }) async {
    AppPlatform.overrideIsMobile = mobile;
    addTearDown(() => AppPlatform.overrideIsMobile = null);
    final theme = AppThemes.themeForStyle(style, fontFamily: AppFontFamily.cairo);
    final scheme = theme.colorScheme;
    await tester.pumpWidget(
      MultiBlocProvider(
        providers: [
          BlocProvider<ComposerSlashCommandsCubit>.value(value: slashCubit),
          BlocProvider<VoiceStreamCubit>.value(value: voiceCubit),
          BlocProvider<SessionCubit>.value(value: sessionCubit),
          BlocProvider<SessionMessagesCubit>.value(value: messagesCubit),
          BlocProvider<ConversationInputCubit>.value(value: inputCubit),
        ],
        child: MaterialApp(
          locale: locale,
          theme: theme,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: kSupportedLocales,
          home: Scaffold(
            backgroundColor: scheme.surface,
            body: Center(
              child: RepaintBoundary(
                key: boundaryKey,
                child: Container(
                  width: width,
                  padding: const EdgeInsets.all(8),
                  color: scheme.surface,
                  child: ConversationInputComposer(
                    chatController: chatController,
                    chatFocusNode: focusNode,
                    agentSlice: agentSlice,
                    inputSlice: slice,
                    capabilities: capabilities,
                    inputBgColor: scheme.surface,
                    borderColor: scheme.outline.withValues(alpha: 0.20),
                    dimTextColor: scheme.onSurfaceVariant,
                    chipBgColor: scheme.surfaceContainerHighest,
                    onSelectSlashSuggestion: (_) {},
                    onSendAttempt:
                        ({
                          MessageDeliveryIntent intent = MessageDeliveryIntent.auto,
                          SendLatencyStamp? sendStamp,
                        }) {},
                    onStop: () {},
                    sessionId: 'session-1',
                    onConfirmFullAccess: () async => true,
                    agentSelectorKey: GlobalKey<PopupMenuButtonState<String>>(),
                    onPickAndCreateWorkspace: (_) async {},
                    pickAttachmentFiles: () async => const [],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  Future<void> pumpFixed(WidgetTester tester, {int frames = 6}) async {
    for (var i = 0; i < frames; i += 1) {
      await tester.pump(const Duration(milliseconds: 20));
    }
  }

  Future<void> captureEvidence(WidgetTester tester, String fileName) async {
    final dirPath = Platform.environment['SANAD_COMPOSER_EVIDENCE_DIR']?.trim();
    if (dirPath == null || dirPath.isEmpty) return;
    final boundary = boundaryKey.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 2.0);
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      image.dispose();
      final dir = Directory(dirPath);
      if (!dir.existsSync()) dir.createSync(recursive: true);
      File('${dir.path}/$fileName').writeAsBytesSync(data!.buffer.asUint8List());
    });
  }

  setUpAll(loadFonts);

  setUp(() async {
    await getIt.reset();
    client = _ResumeClient();
    usageCubit = ProviderUsageCubit(localDeviceId: 'hardware-1', client: client);
    getIt.registerSingleton<ProviderUsageCubit>(usageCubit);
    chatController = SlashCommandTextController();
    focusNode = FocusNode();
    slashCubit = ComposerSlashCommandsCubit(searcher: ({query, workspaceId}) async => const []);
    voiceCubit = FakeVoiceStreamCubit();
    sessionCubit = _ResumeSessionCubit(sessionFor('session-1'));
    messagesCubit = _ResumeSessionMessagesCubit();
    inputCubit = _RecordingInputCubit(sessionCubit);
    boundaryKey = GlobalKey();
  });

  tearDown(() async {
    chatController.dispose();
    focusNode.dispose();
    await slashCubit.close();
    await voiceCubit.close();
    await inputCubit.close();
    await messagesCubit.close();
    await sessionCubit.close();
    await usageCubit.close();
    await client.modelUpdatesController.close();
    await client.modelSnapshotsController.close();
    await getIt.reset();
  });

  double heightOf(WidgetTester tester, String key) => tester.getRect(find.byKey(Key(key))).height;

  // The phone row is icon-only: the thinking level and the permission mode
  // are named by each chip's tooltip (or Semantics), not by visible words.
  String? chipName(WidgetTester tester, String key) {
    final chip = find.byKey(Key(key));
    if (chip.evaluate().isEmpty) return null;
    final names = <String>[];
    try {
      final value = (tester.widget(chip) as dynamic).tooltip;
      if (value is String && value.isNotEmpty) names.add(value);
    } catch (_) {
      // Not every chip key sits on a PopupMenuButton; the names below still do.
    }
    names.addAll(
      tester
          .widgetList<Semantics>(
            find.descendant(
              of: chip,
              matching: find.byWidgetPredicate((w) => w is Semantics && w.properties.label != null),
            ),
          )
          .map((s) => s.properties.label!),
    );
    names.addAll(
      tester.widgetList<Text>(find.descendant(of: chip, matching: find.byType(Text))).map((t) => t.data ?? ''),
    );
    return names.where((n) => n.isNotEmpty).join(' | ');
  }

  void expectChipNamed(WidgetTester tester, String key, String name) {
    expect(chipName(tester, key) ?? '', contains(name), reason: '$key names $name');
  }

  void expectChipNotNamed(WidgetTester tester, String key, String name) {
    expect(chipName(tester, key) ?? '', isNot(contains(name)), reason: '$key does not name $name');
  }

  testWidgets('resume keeps level, provider name, permission and usage fill; replacement is one step', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(402, 900);
    addTearDown(tester.view.reset);

    await pumpComposer(tester, slice: sliceFor());
    await pumpFixed(tester);

    expect(find.byKey(const Key('route_thinking_mode_selector_button')), findsOneWidget);
    expectChipNamed(tester, 'route_thinking_mode_selector_button', 'High');
    expect(find.textContaining('OpenCode Go', findRichText: true), findsOneWidget);
    expect(find.textContaining(_modelId, findRichText: true), findsOneWidget);
    expectChipNamed(tester, 'permission_mode_selector_button', 'Full Access');
    expect(find.byType(FractionallySizedBox), findsOneWidget);
    final fill = tester.widget<FractionallySizedBox>(find.byType(FractionallySizedBox));
    expect(fill.widthFactor, 0.5);

    final thinkingBefore = tester.getRect(find.byKey(const Key('route_thinking_mode_selector_button')));
    final modelBefore = tester.getRect(find.byKey(const Key('model_selector_btn')));
    final permissionBefore = tester.getRect(find.byKey(const Key('permission_mode_selector_button')));
    final cardBefore = heightOf(tester, 'composer_focus_surface');
    final admissionsBefore = inputCubit.admissions.length;

    // Resume: the transport binding moved; the same route target reloads.
    client.bindingKey = 'binding-2';
    client.currentBindingKey = 'binding-2';
    client.pendingSnapshot = Completer<ModelCacheSnapshotDto>();
    client.snapshotResult = _maxSnapshot();
    // A return refreshes the still-selected conversation on its new binding.
    sessionCubit.setSession(sessionFor('session-1', updatedAt: DateTime.utc(2026, 1, 2)));
    await pumpFixed(tester);

    expect(find.byKey(const Key('route_thinking_mode_loading')), findsNothing);
    expect(find.text('Loading...'), findsNothing);
    expect(find.text('Loading…'), findsNothing);
    expectChipNamed(tester, 'route_thinking_mode_selector_button', 'High'); // last accepted level stays
    expect(find.textContaining('OpenCode Go', findRichText: true), findsOneWidget, reason: 'provider name stays');
    expect(find.textContaining(_modelId, findRichText: true), findsOneWidget);
    expectChipNamed(tester, 'permission_mode_selector_button', 'Full Access'); // permission stays known
    expect(find.byType(FractionallySizedBox), findsOneWidget, reason: 'usage fill stays');
    expect(
      tester.widget<FractionallySizedBox>(find.byType(FractionallySizedBox)).widthFactor,
      0.5,
    );
    expect(
      tester.getRect(find.byKey(const Key('route_thinking_mode_selector_button'))),
      thinkingBefore,
      reason: 'thinking chip does not move',
    );
    expect(
      tester.getRect(find.byKey(const Key('model_selector_btn'))),
      modelBefore,
      reason: 'model chip does not move',
    );
    expect(
      tester.getRect(find.byKey(const Key('permission_mode_selector_button'))),
      permissionBefore,
    );
    expect(heightOf(tester, 'composer_focus_surface'), cardBefore, reason: 'height does not move');
    expect(inputCubit.admissions.length, admissionsBefore, reason: 'the old snapshot decides nothing');
    final retained = usageCubit.state.modelSnapshotStateFor(agent.id);
    expect(retained?.snapshot, isNull);
    expect(retained?.retainedDisplay, isNotNull);
    expect(retained?.isAuthoritative, isFalse);

    client.pendingSnapshot!.complete(_maxSnapshot());
    await pumpFixed(tester);

    expectChipNamed(tester, 'route_thinking_mode_selector_button', 'Max');
    expectChipNotNamed(tester, 'route_thinking_mode_selector_button', 'High');
    expect(find.textContaining('Provider Two', findRichText: true), findsOneWidget);
    expect(find.textContaining('OpenCode Go', findRichText: true), findsNothing);
    expectChipNamed(tester, 'permission_mode_selector_button', 'Full Access');
    expect(heightOf(tester, 'composer_focus_surface'), cardBefore);
    final replaced = usageCubit.state.modelSnapshotStateFor(agent.id);
    expect(replaced?.retainedDisplay, isNull);
    expect(replaced?.snapshot, isNotNull);
    expect(replaced?.isAuthoritative, isTrue);
  });

  testWidgets('a never-known snapshot shows a fixed placeholder, then swaps without moving height', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(402, 900);
    addTearDown(tester.view.reset);
    client.pendingSnapshot = Completer<ModelCacheSnapshotDto>();

    await pumpComposer(tester, slice: sliceFor());
    await pumpFixed(tester);

    expect(find.byKey(const Key('route_thinking_mode_loading')), findsOneWidget);
    expect(find.text('Loading...'), findsNothing);
    expect(
      tester
          .widget<Tooltip>(
            find.descendant(
              of: find.byKey(const Key('route_thinking_mode_loading')),
              matching: find.byType(Tooltip),
            ),
          )
          .message,
      'Loading...',
    );
    final placeholder = tester.getRect(find.byKey(const Key('route_thinking_mode_loading')));
    await pumpFixed(tester, frames: 2);
    expect(
      tester.getRect(find.byKey(const Key('route_thinking_mode_loading'))),
      placeholder,
      reason: 'the placeholder is fixed while loading',
    );
    final cardWhileLoading = heightOf(tester, 'composer_focus_surface');

    client.pendingSnapshot!.complete(_highSnapshot());
    await pumpFixed(tester);

    expect(find.byKey(const Key('route_thinking_mode_loading')), findsNothing);
    expectChipNamed(tester, 'route_thinking_mode_selector_button', 'High');
    expect(
      heightOf(tester, 'composer_focus_surface'),
      cardWhileLoading,
      reason: 'resolving the level does not move the composer row height',
    );
  });

  testWidgets('choosing another thinking level works while the retained snapshot is shown', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(402, 900);
    addTearDown(tester.view.reset);

    await pumpComposer(tester, slice: sliceFor());
    await pumpFixed(tester);
    expectChipNamed(tester, 'route_thinking_mode_selector_button', 'High');

    client.bindingKey = 'binding-2';
    client.currentBindingKey = 'binding-2';
    client.pendingSnapshot = Completer<ModelCacheSnapshotDto>();
    client.snapshotResult = _maxSnapshot();
    sessionCubit.setSession(sessionFor('session-1', updatedAt: DateTime.utc(2026, 1, 2)));
    await pumpFixed(tester);
    expectChipNamed(tester, 'route_thinking_mode_selector_button', 'High');

    await tester.tap(find.byKey(const Key('route_thinking_mode_selector_button')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byKey(const Key('thinking_mode_option_low')), findsOneWidget);
    await tester.tap(find.byKey(const Key('thinking_mode_option_low')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(inputCubit.selectedThinkingModes, ['low']);
    expectChipNamed(tester, 'route_thinking_mode_selector_button', 'Low');
    expect(find.byKey(const Key('route_thinking_mode_loading')), findsNothing);

    client.pendingSnapshot!.complete(_maxSnapshot());
    await pumpFixed(tester);
    expect(find.byKey(const Key('route_thinking_mode_selector_button')), findsOneWidget);
  });

  testWidgets('opening another conversation on the same route starts without the retained display', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(402, 900);
    addTearDown(tester.view.reset);

    await pumpComposer(tester, slice: sliceFor());
    await pumpFixed(tester);
    expectChipNamed(tester, 'route_thinking_mode_selector_button', 'High');
    expect(find.textContaining('OpenCode Go', findRichText: true), findsOneWidget);
    final baselineReads = client.readCalls;

    client.bindingKey = 'binding-2';
    client.currentBindingKey = 'binding-2';
    client.snapshotResult = _maxSnapshot();
    client.pendingSnapshot = Completer<ModelCacheSnapshotDto>();
    sessionCubit.setSession(sessionFor('session-1', updatedAt: DateTime.utc(2026, 1, 2)));
    await pumpFixed(tester);
    expectChipNamed(tester, 'route_thinking_mode_selector_button', 'High'); // A keeps its own retained level
    expect(find.textContaining('OpenCode Go', findRichText: true), findsOneWidget, reason: 'A keeps its own retained provider');
    expect(client.readCalls, baselineReads + 1, reason: 'A refresh issued one read');
    final readsAfterA = client.readCalls;

    // B opens on the same device/provider/model before A's refresh settles.
    sessionCubit.setSession(sessionFor('session-2', updatedAt: DateTime.utc(2026, 1, 2)));
    await pumpFixed(tester);

    expect(find.byKey(const Key('route_thinking_mode_loading')), findsOneWidget);
    expectChipNotNamed(tester, 'route_thinking_mode_selector_button', 'High'); // A retained level never shows in B
    expectChipNotNamed(tester, 'route_thinking_mode_selector_button', 'Max');
    expect(find.textContaining('OpenCode Go', findRichText: true), findsNothing, reason: 'A retained provider name never shows in B');
    expect(find.textContaining('Provider 1', findRichText: true), findsOneWidget);
    expect(client.readCalls, readsAfterA, reason: 'same-route B shares the pending read');
    expect(usageCubit.state.modelSnapshotStateFor(agent.id)?.snapshot, isNull);

    client.pendingSnapshot!.complete(_maxSnapshot());
    await pumpFixed(tester);

    expect(find.byKey(const Key('route_thinking_mode_loading')), findsNothing);
    expectChipNamed(tester, 'route_thinking_mode_selector_button', 'Max');
    expect(find.textContaining('Provider Two', findRichText: true), findsOneWidget);
    expect(usageCubit.state.modelSnapshotStateFor(agent.id)?.retainedDisplay, isNull);
  });

  testWidgets('B starting the reload after A was open shows its own state, not A kept display', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(402, 900);
    addTearDown(tester.view.reset);

    await pumpComposer(tester, slice: sliceFor());
    await pumpFixed(tester);
    expectChipNamed(tester, 'route_thinking_mode_selector_button', 'High');
    expect(find.textContaining('OpenCode Go', findRichText: true), findsOneWidget);
    final baselineReads = client.readCalls;

    // A returns on a moved binding, but A has not refreshed yet when B opens.
    client.bindingKey = 'binding-2';
    client.currentBindingKey = 'binding-2';
    client.snapshotResult = _maxSnapshot();
    client.pendingSnapshot = Completer<ModelCacheSnapshotDto>();
    sessionCubit.setSession(sessionFor('session-2', updatedAt: DateTime.utc(2026, 1, 2)));
    await pumpFixed(tester);

    expect(find.byKey(const Key('route_thinking_mode_loading')), findsOneWidget);
    expectChipNotNamed(
      tester,
      'route_thinking_mode_selector_button',
      'High',
    ); // B never shows the accepted level A displayed
    expectChipNotNamed(tester, 'route_thinking_mode_selector_button', 'Max');
    expect(find.textContaining('OpenCode Go', findRichText: true), findsNothing, reason: 'B never shows the provider name A displayed');
    expect(find.textContaining('Provider 1', findRichText: true), findsOneWidget);
    expect(client.readCalls, baselineReads + 1, reason: 'B opens one held replacement read');
    expect(usageCubit.state.modelSnapshotStateFor(agent.id)?.snapshot, isNull);

    client.pendingSnapshot!.complete(_maxSnapshot());
    await pumpFixed(tester);

    expect(find.byKey(const Key('route_thinking_mode_loading')), findsNothing);
    expectChipNamed(tester, 'route_thinking_mode_selector_button', 'Max');
    expect(find.textContaining('Provider Two', findRichText: true), findsOneWidget);
    expect(usageCubit.state.modelSnapshotStateFor(agent.id)?.retainedDisplay, isNull);
  });

  testWidgets('a failed snapshot reload clears the retained display and shows Retry that recovers', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(402, 900);
    addTearDown(tester.view.reset);
    final l10n = await AppLocalizations.delegate.load(const Locale('en'));

    await pumpComposer(tester, slice: sliceFor());
    await pumpFixed(tester);
    expectChipNamed(tester, 'route_thinking_mode_selector_button', 'High');
    expect(find.textContaining('OpenCode Go', findRichText: true), findsOneWidget);
    final loadedHeight = heightOf(tester, 'route_thinking_mode_selector_button');
    final cardHeight = heightOf(tester, 'composer_focus_surface');

    client.bindingKey = 'binding-2';
    client.currentBindingKey = 'binding-2';
    client.snapshotResult = _highSnapshot();
    client.failSnapshotRead = true;
    sessionCubit.setSession(sessionFor('session-1', updatedAt: DateTime.utc(2026, 1, 2)));
    await pumpFixed(tester);

    expect(find.byKey(const Key('route_thinking_mode_fetch_failure')), findsOneWidget);
    expectChipNamed(tester, 'route_thinking_mode_fetch_failure', l10n.thinkingModeRetryLabel);
    expectChipNotNamed(tester, 'route_thinking_mode_selector_button', 'High'); // the retained level goes on failure
    expect(find.textContaining('OpenCode Go', findRichText: true), findsNothing, reason: 'the retained provider name goes on failure');
    expect(find.textContaining('Provider 1', findRichText: true), findsOneWidget);
    expect(
      heightOf(tester, 'route_thinking_mode_fetch_failure'),
      loadedHeight,
      reason: 'failure keeps the chip height',
    );
    expect(heightOf(tester, 'composer_focus_surface'), cardHeight);
    final failed = usageCubit.state.modelSnapshotStateFor(agent.id);
    expect(failed?.retainedDisplay, isNull);
    expect(failed?.snapshot, isNull);
    expect(failed?.hasError, isTrue);
    expect(failed?.isLoading, isFalse);

    client.failSnapshotRead = false;
    await tester.tap(find.byKey(const Key('route_thinking_mode_fetch_failure')));
    await pumpFixed(tester);

    expect(find.byKey(const Key('route_thinking_mode_fetch_failure')), findsNothing);
    expectChipNamed(tester, 'route_thinking_mode_selector_button', 'High');
    expect(find.textContaining('OpenCode Go', findRichText: true), findsOneWidget);
    expect(usageCubit.state.modelSnapshotStateFor(agent.id)?.isAuthoritative, isTrue);
  });

  testWidgets('a failed binding-lookup reload clears the retained display and shows Retry that recovers', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(402, 900);
    addTearDown(tester.view.reset);
    final l10n = await AppLocalizations.delegate.load(const Locale('en'));

    await pumpComposer(tester, slice: sliceFor());
    await pumpFixed(tester);
    expectChipNamed(tester, 'route_thinking_mode_selector_button', 'High');
    expect(find.textContaining('OpenCode Go', findRichText: true), findsOneWidget);
    final loadedHeight = heightOf(tester, 'route_thinking_mode_selector_button');
    final cardHeight = heightOf(tester, 'composer_focus_surface');

    client.bindingKey = 'binding-2';
    client.currentBindingKey = 'binding-2';
    client.snapshotResult = _highSnapshot();
    client.failBindingLookup = true;
    sessionCubit.setSession(sessionFor('session-1', updatedAt: DateTime.utc(2026, 1, 2)));
    await pumpFixed(tester);

    expect(find.byKey(const Key('route_thinking_mode_fetch_failure')), findsOneWidget);
    expectChipNamed(tester, 'route_thinking_mode_fetch_failure', l10n.thinkingModeRetryLabel);
    expectChipNotNamed(
      tester,
      'route_thinking_mode_selector_button',
      'High',
    ); // the retained level goes on lookup failure
    expect(find.textContaining('OpenCode Go', findRichText: true), findsNothing);
    expect(heightOf(tester, 'route_thinking_mode_fetch_failure'), loadedHeight);
    expect(heightOf(tester, 'composer_focus_surface'), cardHeight);
    final failed = usageCubit.state.modelSnapshotStateFor(agent.id);
    expect(failed?.retainedDisplay, isNull);
    expect(failed?.snapshot, isNull);
    expect(failed?.hasError, isTrue);

    client.failBindingLookup = false;
    await tester.tap(find.byKey(const Key('route_thinking_mode_fetch_failure')));
    await pumpFixed(tester);

    expect(find.byKey(const Key('route_thinking_mode_fetch_failure')), findsNothing);
    expectChipNamed(tester, 'route_thinking_mode_selector_button', 'High');
    expect(find.textContaining('OpenCode Go', findRichText: true), findsOneWidget);
    expect(usageCubit.state.modelSnapshotStateFor(agent.id)?.isAuthoritative, isTrue);
  });

  for (final entry in <({String name, double width, bool mobile, String file, bool placeholder})>[
    (
      name: 'b1 resume 402',
      width: 402,
      mobile: true,
      file: 'b1_ar402_resume.png',
      placeholder: false,
    ),
    (
      name: 'b1 resume 360',
      width: 360,
      mobile: true,
      file: 'b1_ar360_resume.png',
      placeholder: false,
    ),
    (
      name: 'b1 resume wide desktop',
      width: 820,
      mobile: false,
      file: 'b1_ar_wide_desktop_resume.png',
      placeholder: false,
    ),
    (
      name: 'b1 placeholder 402',
      width: 402,
      mobile: true,
      file: 'b1_ar402_placeholder.png',
      placeholder: true,
    ),
    (
      name: 'b1 placeholder 360',
      width: 360,
      mobile: true,
      file: 'b1_ar360_placeholder.png',
      placeholder: true,
    ),
  ]) {
    testWidgets('evidence ${entry.name}', (tester) async {
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = Size(entry.width, 900);
      addTearDown(tester.view.reset);
      final arabic = const Locale('ar');
      final l10n = await AppLocalizations.delegate.load(arabic);

      if (entry.placeholder) {
        client.pendingSnapshot = Completer<ModelCacheSnapshotDto>();
      }
      await pumpComposer(
        tester,
        slice: sliceFor(),
        locale: arabic,
        width: entry.width,
        mobile: entry.mobile,
      );
      await pumpFixed(tester);

      if (entry.placeholder) {
        expect(find.byKey(const Key('route_thinking_mode_loading')), findsOneWidget);
        expect(find.text(l10n.thinkingModeLoadingLabel), findsNothing);
      } else {
        // Resume state: the accepted snapshot is retained while its reload is
        // still in flight, so the level, model, provider and permission stay.
        client.bindingKey = 'binding-2';
        client.currentBindingKey = 'binding-2';
        client.pendingSnapshot = Completer<ModelCacheSnapshotDto>();
        client.snapshotResult = _maxSnapshot();
        sessionCubit.setSession(sessionFor('session-1', updatedAt: DateTime.utc(2026, 1, 2)));
        await pumpFixed(tester);
        expect(find.byKey(const Key('route_thinking_mode_loading')), findsNothing);
        expect(find.text(l10n.thinkingModeLoadingLabel), findsNothing);
        expect(
          usageCubit.state.modelSnapshotStateFor(agent.id)?.retainedDisplay,
          isNotNull,
          reason: 'the accepted snapshot is retained for display while reloading',
        );
        expect(usageCubit.state.modelSnapshotStateFor(agent.id)?.snapshot, isNull);
        expect(find.textContaining('OpenCode Go'), findsOneWidget);
        expect(find.byKey(const Key('permission_mode_selector_button')), findsOneWidget);
        expect(thinkingMenuOptionIds(tester), containsAll(<String>['low', 'high']));
      }
      expect(tester.takeException(), isNull);
      await captureEvidence(tester, entry.file);
    });
  }
}
