import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/core/presentation/bloc/appearance/appearance_state.dart';
import 'package:sanad_client/core/presentation/bloc/locale/locale_cubit.dart'
    show kSupportedLocales;
import 'package:sanad_client/core/theme/app_themes.dart';
import 'package:sanad_client/features/conversations/domain/models/device_workspace.dart';
import 'package:sanad_client/features/conversations/domain/models/message_delivery_intent.dart';
import 'package:sanad_client/features/conversations/domain/models/session.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/composer_slash_commands_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_messages_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_messages_state.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_state.dart';
import 'package:sanad_client/features/conversations/presentation/controllers/slash_command_text_controller.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/conversation_input/conversation_input_composer.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/conversation_input/conversation_input_slices.dart';
import 'package:sanad_client/features/devices/domain/models/capability.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/dictation/domain/dictation_audio_capture.dart';
import 'package:sanad_client/features/dictation/domain/dictation_transport.dart';
import 'package:sanad_client/features/dictation/domain/dictation_transport_resolver.dart';
import 'package:sanad_client/features/dictation/presentation/bloc/dictation_cubit.dart';
import 'package:sanad_client/features/dictation/presentation/bloc/dictation_state.dart';
import 'package:sanad_client/features/voice/presentation/bloc/voice_stream_cubit.dart';
import 'package:sanad_client/infrastructure/local_tools/workspace_policy.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

import '../../helpers/pump_app.dart';

class _Transport implements DictationTransport {
  final StreamController<Map<String, dynamic>> eventsController =
      StreamController<Map<String, dynamic>>.broadcast();
  final List<String> commands = <String>[];

  @override
  Stream<Map<String, dynamic>> get events => eventsController.stream;

  @override
  bool get isOpen => true;

  @override
  void sendCommand(String event, [Map<String, dynamic> payload = const {}]) =>
      commands.add(event);

  @override
  void sendAudio(List<int> pcm16) {}

  @override
  Future<void> close() async {}
}

class _Capture implements DictationCapture {
  final StreamController<List<int>> controller =
      StreamController<List<int>>.broadcast();

  @override
  Future<bool> hasPermission() async => true;

  @override
  Future<Stream<List<int>>> start() async => controller.stream;

  @override
  Future<void> stop() async {
    if (!controller.isClosed) await controller.close();
  }

  @override
  Future<void> dispose() async {
    if (!controller.isClosed) await controller.close();
  }
}

class _Resolver implements DictationResolver {
  _Resolver(this._transport);

  final _Transport _transport;

  @override
  Future<DictationTransport> resolve({
    required DeviceConfig device,
    required String sessionId,
  }) async => _transport;
}

class _StubSessionCubit extends Cubit<SessionState> implements SessionCubit {
  _StubSessionCubit(Session? session)
      : super(SessionState(selectedSession: session));

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _StubSessionMessagesCubit extends Cubit<SessionMessagesState>
    implements SessionMessagesCubit {
  _StubSessionMessagesCubit() : super(const SessionMessagesState());

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late SlashCommandTextController chatController;
  late FocusNode focusNode;
  late ComposerSlashCommandsCubit slashCubit;
  late FakeVoiceStreamCubit voiceCubit;
  late _Transport transport;
  late _Capture capture;
  late DictationCubit cubit;
  late _StubSessionCubit sessionCubit;
  late _StubSessionMessagesCubit messagesCubit;
  late GlobalKey boundaryKey;

  final agent = DeviceConfig(id: 'agent-1', name: 'SanadAgent', isOnline: true);
  final agentSlice = ConversationInputAgentSlice(
    activeAgent: agent,
    agents: [agent],
  );

  Future<void> loadFonts() async {
    final cairo = FontLoader('Cairo');
    for (final weight in ['Regular', 'Medium', 'SemiBold', 'Bold']) {
      cairo.addFont(rootBundle.load('assets/fonts/Cairo-$weight.ttf'));
    }
    await cairo.load();
    final materialIcons = FontLoader('MaterialIcons');
    materialIcons.addFont(
      rootBundle.load('fonts/MaterialIcons-Regular.otf'),
    );
    await materialIcons.load();
    for (final family in [
      'MaterialSymbolsOutlined',
      'MaterialSymbolsRounded',
      'MaterialSymbolsSharp',
    ]) {
      final font = rootBundle.load(
        'packages/material_symbols_icons/lib/fonts/$family.ttf',
      );
      for (final registered in [
        family,
        'packages/material_symbols_icons/$family',
      ]) {
        final loader = FontLoader(registered);
        loader.addFont(font);
        await loader.load();
      }
    }
  }

  setUp(() {
    chatController = SlashCommandTextController();
    focusNode = FocusNode();
    slashCubit = ComposerSlashCommandsCubit(
      searcher: ({query, workspaceId}) async => const [],
    );
    voiceCubit = FakeVoiceStreamCubit();
    transport = _Transport();
    capture = _Capture();
    cubit = DictationCubit(
      resolver: _Resolver(transport),
      capture: capture,
      sessionIdFactory: () => 's1',
    );
    sessionCubit = _StubSessionCubit(
      Session(
        id: 'session-1',
        title: 'Session 1',
        createdAt: DateTime.now(),
        updatedAt: DateTime.now(),
        modelProvider: 'provider-1',
        model: 'model-narrow',
      ),
    );
    messagesCubit = _StubSessionMessagesCubit();
    boundaryKey = GlobalKey();
  });

  tearDown(() async {
    chatController.dispose();
    focusNode.dispose();
    await slashCubit.close();
    await cubit.close().timeout(
      const Duration(seconds: 2),
      onTimeout: () {},
    );
    await sessionCubit.close();
    await messagesCubit.close();
    await transport.eventsController.close();
  });

  ConversationInputSlice idleSlice() => ConversationInputSlice(
    isProcessing: false,
    nextMessageModel: null,
    nextMessageProviderId: null,
    nextMessageThinkingMode: null,
    availableWorkspaces: const <DeviceWorkspace>[],
    selectedWorkspace: null,
    isLoadingWorkspaces: false,
    requiresWorkspace: false,
    permissionMode: WorkspacePermissionMode.defaultMode,
    isLoadingPermissionMode: false,
    pendingSuspendedRequest: null,
    runtimeNotice: null,
    executionSnapshot: null,
    isAwaitingMessageAcceptance: false,
    queuedMessages: [],
  );

  Future<void> pumpPreparingComposer(
    WidgetTester tester, {
    required Locale locale,
    required AppThemeStyle style,
  }) async {
    final theme = AppThemes.themeForStyle(
      style,
      fontFamily: AppFontFamily.cairo,
    );
    final scheme = theme.colorScheme;
    await tester.pumpWidget(
      MultiBlocProvider(
        providers: [
          BlocProvider<ComposerSlashCommandsCubit>.value(value: slashCubit),
          BlocProvider<VoiceStreamCubit>.value(value: voiceCubit),
          BlocProvider<DictationCubit>.value(value: cubit),
          BlocProvider<SessionCubit>.value(value: sessionCubit),
          BlocProvider<SessionMessagesCubit>.value(value: messagesCubit),
        ],
        child: MaterialApp(
          locale: locale,
          theme: theme,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: kSupportedLocales,
          home: Scaffold(
            backgroundColor: theme.scaffoldBackgroundColor,
            body: Center(
              child: RepaintBoundary(
                key: boundaryKey,
                child: Container(
                  color: theme.scaffoldBackgroundColor,
                  padding: const EdgeInsets.all(24),
                  width: 820,
                  child: ConversationInputComposer(
                    chatController: chatController,
                    chatFocusNode: focusNode,
                    agentSlice: agentSlice,
                    inputSlice: idleSlice(),
                    capabilities: const Capability(
                      supportsDictation: true,
                      supportsToolPermissions: true,
                      supportsModelChange: true,
                    ),
                    inputBgColor: scheme.surface,
                    borderColor: scheme.outline.withValues(alpha: 0.20),
                    dimTextColor: scheme.onSurfaceVariant,
                    chipBgColor: scheme.surfaceContainerHighest,
                    onSelectSlashSuggestion: (_) {},
                    onSendAttempt: (
                        {MessageDeliveryIntent intent =
                            MessageDeliveryIntent.auto,
                        sendStamp}) {},
                    onStop: () {},
                    sessionId: 'session-1',
                    onConfirmFullAccess: () async => true,
                    agentSelectorKey:
                        GlobalKey<PopupMenuButtonState<String>>(),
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

    final pending = cubit.refreshStatus(agent);
    await tester.pump();
    transport.eventsController.add({
      'event': 'stt_status',
      'supported': true,
      'selected': 'en-streaming-zipformer-kroko-2025-08-06',
      'models': [
        {
          'id': 'en-streaming-zipformer-kroko-2025-08-06',
          'name': 'Zipformer EN Kroko 2025-08-06',
          'hosted': true,
          'installed': true,
        },
      ],
    });
    await tester.pump();
    await pending;
    await tester.pump();

    await tester.tap(find.byKey(const Key('dictation_mic_btn')));
    await tester.pump();
    // Fixed elapsed time so the static test run shows the loading arc.
    await tester.pump(const Duration(milliseconds: 500));
    expect(cubit.state.status, DictationStatus.preparing);
    expect(find.byKey(const Key('dictation_loading_mark')), findsOneWidget);
    expect(find.byKey(const Key('dictation_row_meter')), findsOneWidget);
  }

  Future<void> captureEvidence(
    WidgetTester tester, {
    required String? fileName,
  }) async {
    final evidenceDir = Platform.environment['SANAD_DICTATION_EVIDENCE_DIR']
        ?.trim();
    if (fileName == null || evidenceDir == null || evidenceDir.isEmpty) return;
    final boundary =
        boundaryKey.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 2.0);
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      image.dispose();
      final dir = Directory(evidenceDir);
      if (!dir.existsSync()) dir.createSync(recursive: true);
      File('${dir.path}/$fileName').writeAsBytesSync(
        data!.buffer.asUint8List(),
      );
    });
  }

  setUpAll(loadFonts);

  final cases = <({
    String label,
    Locale locale,
    AppThemeStyle style,
    String? fileName,
  })>[
    (
      label: 'ar-dark',
      locale: const Locale('ar'),
      style: AppThemeStyle.dark,
      fileName: 'mark-ar.png',
    ),
    (
      label: 'en-dark',
      locale: const Locale('en'),
      style: AppThemeStyle.dark,
      fileName: 'mark-en.png',
    ),
    (
      label: 'en-light',
      locale: const Locale('en'),
      style: AppThemeStyle.light,
      fileName: 'mark-light.png',
    ),
    (
      label: 'ar-light',
      locale: const Locale('ar'),
      style: AppThemeStyle.light,
      fileName: null,
    ),
  ];

  for (final entry in cases) {
    testWidgets(
      'preparing composer renders the loading mark beside the meter (${entry.label})',
      (tester) async {
        tester.view.physicalSize = const Size(900, 380);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        await pumpPreparingComposer(
          tester,
          locale: entry.locale,
          style: entry.style,
        );

        final direction = Directionality.of(
          tester.element(find.byKey(const Key('dictation_row_meter'))),
        );
        expect(
          direction,
          entry.locale.languageCode == 'ar'
              ? TextDirection.rtl
              : TextDirection.ltr,
          reason: '${entry.label} direction',
        );

        final markRect =
            tester.getRect(find.byKey(const Key('dictation_loading_mark')));
        final meterRect =
            tester.getRect(find.byKey(const Key('dictation_row_meter')));
        if (direction == TextDirection.rtl) {
          expect(
            markRect.left,
            greaterThanOrEqualTo(meterRect.right),
            reason: '${entry.label}: RTL mark stands on the right of the meter',
          );
        } else {
          expect(
            markRect.right,
            lessThanOrEqualTo(meterRect.left),
            reason: '${entry.label}: LTR mark stands on the left of the meter',
          );
        }

        await captureEvidence(tester, fileName: entry.fileName);
      },
      timeout: const Timeout(Duration(seconds: 60)),
    );
  }
}
