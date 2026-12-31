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
import 'package:sanad_client/features/dictation/presentation/bloc/dictation_cubit.dart';
import 'package:sanad_client/features/dictation/presentation/bloc/dictation_state.dart';
import 'package:sanad_client/features/dictation/presentation/widgets/dictation_composer_backdrop.dart';
import 'package:sanad_client/features/voice/presentation/bloc/voice_stream_cubit.dart';
import 'package:sanad_client/infrastructure/local_tools/workspace_policy.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

import '../../helpers/dictation_fakes.dart';
import '../../helpers/pump_app.dart';

/// Evidence pictures of the meter for quiet, normal and loud speech in Arabic.
/// Set SANAD_DICTATION_EVIDENCE_DIR to write the PNGs; without it the test
/// still renders the real composer with real fonts and fixed pumps.
class _MeterCubit extends DictationCubit {
  _MeterCubit()
      : super(
          resolver: FakeDictationResolver(),
          capture: SilentDictationCapture(),
        );

  void enterListening() {
    emit(const DictationState(status: DictationStatus.listening));
  }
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
  late _MeterCubit cubit;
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
    materialIcons.addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'));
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
    cubit = _MeterCubit();
    sessionCubit = _StubSessionCubit(
      Session(
        id: 'session-1',
        title: 'Session 1',
        createdAt: DateTime.now(),
        updatedAt: DateTime.now(),
        modelProvider: 'provider-1',
        model: 'deepseek-v4.1-flash',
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

  Future<void> pumpArabicComposer(WidgetTester tester) async {
    final theme = AppThemes.themeForStyle(
      AppThemeStyle.dark,
      fontFamily: AppFontFamily.cairo,
    );
    final scheme = theme.colorScheme;
    chatController.text = 'نريد تحسين خانة الكتابة على الهاتف';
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
          locale: const Locale('ar'),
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
                  padding: const EdgeInsets.all(16),
                  width: 420,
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
  }

  /// Four seconds of fixed 100 ms steps shaped like speech bursts and pauses,
  /// scaled to [base], so bars fill the strip in a stable, repeatable frame.
  Future<void> pumpSpeech(WidgetTester tester, double base) async {
    for (var step = 0; step < 40; step++) {
      final cycle = step % 12;
      final factor = cycle < 2
          ? 0.04
          : cycle < 5
          ? 0.55
          : cycle < 8
          ? 1.0
          : 0.75;
      final variation = 0.88 + 0.12 * ((step % 5) / 4);
      cubit.levelNotifier.value = (base * factor * variation).clamp(0.0, 1.0);
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> captureEvidence(WidgetTester tester, String fileName) async {
    final evidenceDir = Platform.environment['SANAD_DICTATION_EVIDENCE_DIR']
        ?.trim();
    if (evidenceDir == null || evidenceDir.isEmpty) return;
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

  final cases = <({String label, double base, String fileName})>[
    (label: 'quiet', base: 0.10, fileName: 'meter-quiet-ar.png'),
    (label: 'normal', base: 0.475, fileName: 'meter-normal-ar.png'),
    (label: 'loud', base: 0.85, fileName: 'meter-loud-ar.png'),
  ];

  for (final entry in cases) {
    testWidgets(
      'Arabic meter renders ${entry.label} speech',
      (tester) async {
        tester.view.physicalSize = const Size(460, 260);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        await pumpArabicComposer(tester);
        cubit.enterListening();
        await tester.pump();
        await tester.pump();
        expect(find.byKey(const Key('dictation_row_meter')), findsOneWidget);
        expect(find.byKey(const Key('dictation_loading_mark')), findsNothing);

        await pumpSpeech(tester, entry.base);
        await captureEvidence(tester, entry.fileName);

        // The middle of the strip drew bars above the resting tick.
        final painter = tester
            .widget<CustomPaint>(find.byKey(const Key('dictation_row_meter')))
            .painter! as DictationMeterPainter;
        final bars = computeMeterBars(
          width: 250,
          height: DictationComposerBackdrop.height,
          time: painter.model.time,
          progress: painter.progress,
          level: painter.model.level,
          history: painter.model.history,
        );
        expect(
          bars.map((b) => b.height).reduce((a, b) => a > b ? a : b),
          greaterThan(kMeterBaseHeight + 1),
        );
      },
      timeout: const Timeout(Duration(seconds: 60)),
    );
  }
}
