// Composer mode change between typing and dictation (Task 1249, card 782).
//
// One fixed 48 pt row in every state and through every frame: the add button
// turns into x, the chips fade and sink while staying mounted, and the meter
// bars grow in the same place. The x calls `abort()` keeping the text; a press
// during the change reverses from where it is; reduced motion changes at once.
//
// Evidence pictures load the real Cairo and Material Symbols fonts, use fixed
// pumps and never `pumpAndSettle`. Screenshots are written only when
// SANAD_DICTATION_EVIDENCE_DIR is set.

import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/core/presentation/bloc/appearance/appearance_state.dart';
import 'package:sanad_client/core/presentation/bloc/locale/locale_cubit.dart' show kSupportedLocales;
import 'package:sanad_client/core/theme/app_themes.dart';
import 'package:sanad_client/features/conversations/domain/models/device_workspace.dart';
import 'package:sanad_client/features/conversations/domain/models/message_delivery_intent.dart';
import 'package:sanad_client/features/conversations/domain/models/session.dart';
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
import 'package:sanad_client/features/dictation/presentation/bloc/dictation_cubit.dart';
import 'package:sanad_client/features/dictation/presentation/bloc/dictation_state.dart';
import 'package:sanad_client/features/dictation/presentation/widgets/dictation_composer_backdrop.dart';
import 'package:sanad_client/features/voice/presentation/bloc/voice_stream_cubit.dart';
import 'package:sanad_client/infrastructure/local_tools/workspace_policy.dart';
import 'package:sanad_client/utils/app_platform.dart';

import '../../helpers/dictation_fakes.dart';
import '../../helpers/pump_app.dart';

class _StubSessionCubit extends Cubit<SessionState> implements SessionCubit {
  _StubSessionCubit(Session? session) : super(SessionState(selectedSession: session));

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _StubSessionMessagesCubit extends Cubit<SessionMessagesState> implements SessionMessagesCubit {
  _StubSessionMessagesCubit() : super(const SessionMessagesState());

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _StubConversationInputCubit extends Cubit<ConversationInputState> implements ConversationInputCubit {
  _StubConversationInputCubit(super.state);

  @override
  void setDraftScope({required String? deviceId, required String? sessionId}) {}

  @override
  void reportRouteThinkingAdmission({
    required String? providerId,
    required String? modelId,
    required bool admitsSelection,
  }) {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late SlashCommandTextController chatController;
  late FocusNode focusNode;
  late ComposerSlashCommandsCubit slashCubit;
  late FakeVoiceStreamCubit voiceCubit;
  late FakeDictationResolver resolver;
  late DictationCubit cubit;
  late _StubSessionCubit sessionCubit;
  late _StubSessionMessagesCubit messagesCubit;
  late GlobalKey boundaryKey;
  late List<MessageDeliveryIntent> sendAttempts;

  final agent = DeviceConfig(id: 'agent-1', name: 'SanadAgent', isOnline: true);
  final agentSlice = ConversationInputAgentSlice(activeAgent: agent, agents: [agent]);
  const workspace = DeviceWorkspace(id: 'w1', name: 'Project', path: '/project');

  Future<void> loadFonts() async {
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

  setUp(() {
    chatController = SlashCommandTextController();
    focusNode = FocusNode();
    slashCubit = ComposerSlashCommandsCubit(searcher: ({query, workspaceId}) async => const []);
    voiceCubit = FakeVoiceStreamCubit();
    resolver = FakeDictationResolver();
    cubit = DictationCubit(
      resolver: resolver,
      capture: SilentDictationCapture(),
      sessionIdFactory: () => 's1',
    );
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
    sendAttempts = <MessageDeliveryIntent>[];
  });

  tearDown(() async {
    chatController.dispose();
    focusNode.dispose();
    await slashCubit.close();
    await cubit.close().timeout(const Duration(seconds: 2), onTimeout: () {});
    await sessionCubit.close();
    await messagesCubit.close();
  });

  ConversationInputSlice slice({DeviceWorkspace? selectedWorkspace = workspace}) => ConversationInputSlice(
    isProcessing: false,
    nextMessageModel: 'deepseek-v4.1-flash',
    nextMessageProviderId: 'provider-1',
    nextMessageThinkingMode: null,
    availableWorkspaces: selectedWorkspace == null ? const [] : [selectedWorkspace],
    selectedWorkspace: selectedWorkspace,
    isLoadingWorkspaces: false,
    requiresWorkspace: false,
    permissionMode: WorkspacePermissionMode.fullAccess,
    isLoadingPermissionMode: false,
    pendingSuspendedRequest: null,
    runtimeNotice: null,
    executionSnapshot: null,
    isAwaitingMessageAcceptance: false,
    queuedMessages: const [],
  );

  Future<void> pumpComposer(
    WidgetTester tester, {
    double width = 402,
    Locale locale = const Locale('ar'),
    ConversationInputSlice? inputSlice,
    bool disableAnimations = false,
    ConversationInputCubit? inputCubit,
    Future<List<Never>> Function()? pickAttachmentFiles,
  }) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = Size(width, 260);
    addTearDown(tester.view.reset);
    final theme = AppThemes.themeForStyle(AppThemeStyle.dark, fontFamily: AppFontFamily.cairo);
    final scheme = theme.colorScheme;
    final composer = ConversationInputComposer(
      chatController: chatController,
      chatFocusNode: focusNode,
      agentSlice: agentSlice,
      inputSlice: inputSlice ?? slice(),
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
      onSendAttempt: ({MessageDeliveryIntent intent = MessageDeliveryIntent.auto, sendStamp}) =>
          sendAttempts.add(intent),
      onStop: () {},
      sessionId: 'session-1',
      onConfirmFullAccess: () async => true,
      agentSelectorKey: GlobalKey<PopupMenuButtonState<String>>(),
      onPickAndCreateWorkspace: (_) async {},
      pickAttachmentFiles: pickAttachmentFiles ?? () async => const [],
    );
    await tester.pumpWidget(
      MultiBlocProvider(
        providers: [
          BlocProvider<ComposerSlashCommandsCubit>.value(value: slashCubit),
          BlocProvider<VoiceStreamCubit>.value(value: voiceCubit),
          BlocProvider<DictationCubit>.value(value: cubit),
          BlocProvider<SessionCubit>.value(value: sessionCubit),
          BlocProvider<SessionMessagesCubit>.value(value: messagesCubit),
          if (inputCubit != null) BlocProvider<ConversationInputCubit>.value(value: inputCubit),
        ],
        child: MaterialApp(
          locale: locale,
          theme: theme,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: kSupportedLocales,
          home: Builder(
            builder: (context) {
              final data = MediaQuery.of(context).copyWith(disableAnimations: disableAnimations);
              return MediaQuery(
                data: data,
                child: Scaffold(
                  backgroundColor: const Color(0xFF15171A),
                  body: Align(
                    alignment: Alignment.topLeft,
                    child: RepaintBoundary(
                      key: boundaryKey,
                      child: Container(
                        width: width,
                        color: const Color(0xFF15171A),
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 12),
                        child: composer,
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
    await tester.pump();
  }

  Future<void> seedReadyModel(WidgetTester tester) async {
    final pending = cubit.refreshStatus(agent);
    await tester.pump();
    final transport = resolver.latest(agent.id);
    transport.emit({
      'event': 'stt_status',
      'supported': true,
      'ready': true,
      'selected': 'whisper-base-int8',
      'models': [
        {'id': 'whisper-base-int8', 'name': 'Whisper Base Int8', 'hosted': true, 'installed': true},
      ],
    });
    await tester.pump();
    await pending;
    await tester.pump();
  }

  Future<void> startSession(WidgetTester tester) async {
    await tester.tap(find.byKey(const Key('dictation_mic_btn')));
    await tester.pump();
    final transport = resolver.latest(agent.id);
    transport.emit({'event': 'dictation_ready', 'model_id': 'whisper-base-int8', 'load_ms': 12});
    await tester.pump();
    await tester.pump();
  }

  Future<void> emit(WidgetTester tester, Map<String, dynamic> event) async {
    resolver.latest(agent.id).emit(event);
    await tester.pump();
    await tester.pump();
  }

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 8; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
      await tester.pump();
    }
  }

  /// Finishes any pending mode-change animation with fixed pumps (no settle).
  Future<void> pumpModeChange(WidgetTester tester) async {
    await tester.pump();
    // Long enough for the 350 ms change and any tap ripple to finish.
    for (var i = 0; i < 45; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    await tester.pump();
    await tester.pump();
  }

  double? meterProgress(WidgetTester tester) {
    final finder = find.byKey(const Key('dictation_row_meter'));
    if (finder.evaluate().isEmpty) return null;
    return (tester.widget<CustomPaint>(finder).painter! as DictationMeterPainter).progress;
  }

  double rowHeight(WidgetTester tester) => tester.getSize(find.byKey(const Key('composer_bottom_row'))).height;

  Future<void> captureEvidence(WidgetTester tester, String fileName) async {
    final evidenceDir = Platform.environment['SANAD_DICTATION_EVIDENCE_DIR']?.trim();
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

  group('mode change', () {
    testWidgets('keeps the row 48 pt and the chips mounted through every frame', (tester) async {
      await pumpComposer(tester);
      await seedReadyModel(tester);
      final chip = find.byKey(const Key('model_selector_btn'));
      final chipElement = tester.element(chip);
      final permission = find.byKey(const Key('permission_mode_selector_button'));
      expect(permission, findsOneWidget);
      expect(rowHeight(tester), 48);

      // Enter dictation: every fixed frame stays 48 pt and keeps the chips.
      await startSession(tester);
      for (var frame = 0; frame < 30; frame++) {
        expect(tester.takeException(), isNull);
        expect(rowHeight(tester), 48, reason: 'entry frame $frame');
        expect(find.byKey(const Key('model_selector_btn')), findsOneWidget);
        expect(tester.element(find.byKey(const Key('model_selector_btn'))), same(chipElement));
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(cubit.state.status, DictationStatus.listening);
      expect(meterProgress(tester), closeTo(1, 0.01));

      // The hidden mode cannot be hit-tested, focused or read by a screen reader.
      expect(find.byKey(const Key('model_selector_btn')).hitTestable(), findsNothing);
      expect(permission.hitTestable(), findsNothing);
      expect(
        tester
            .widget<ExcludeFocus>(
              find.ancestor(of: chip, matching: find.byType(ExcludeFocus)).first,
            )
            .excluding,
        isTrue,
      );
      final semantics = tester.ensureSemantics();
      await tester.pump();
      final spoken = tester.semantics
          .simulatedAccessibilityTraversal()
          .map((node) => node.label)
          .where((label) => label.contains('deepseek'));
      expect(spoken, isEmpty);
      semantics.dispose();
      await tester.tap(permission, warnIfMissed: false);
      await tester.pump();
      expect(find.byKey(const Key('composer_permission_mode_full_access')), findsNothing);

      // Leave: the row stays 48 pt, the chips stay mounted and come back.
      unawaited(cubit.abort());
      await tester.pump();
      for (var frame = 0; frame < 30; frame++) {
        expect(tester.takeException(), isNull);
        expect(rowHeight(tester), 48, reason: 'exit frame $frame');
        expect(tester.element(find.byKey(const Key('model_selector_btn'))), same(chipElement));
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(cubit.state.status, DictationStatus.idle);
      expect(chip.hitTestable(), findsOneWidget);
      expect(tester.binding.hasScheduledFrame, isFalse, reason: 'no ticker runs when idle');
      await settle(tester);
    });

    testWidgets('x aborts at once and keeps the text while listening', (tester) async {
      await pumpComposer(tester);
      await seedReadyModel(tester);
      await startSession(tester);
      await pumpModeChange(tester);
      await emit(tester, {'event': 'dictation_partial', 'seq': 0, 'text': 'hello world'});
      expect(chatController.text, 'hello world');

      await tester.tap(find.byKey(const Key('composer_add_attachment')));
      await tester.pump();
      expect(cubit.state.status, DictationStatus.idle);
      expect(chatController.text, 'hello world');
      // The row returns to typing at once, but the chips are still faded out
      // on this frame, so they are not usable until the fade brings them back.
      expect(find.byKey(const Key('model_selector_btn')).hitTestable(), findsNothing);
      final l10n = AppLocalizations.of(tester.element(find.byKey(const Key('composer_add_attachment'))))!;
      expect(find.byTooltip(l10n.attachmentAdd), findsOneWidget);
      await pumpModeChange(tester);
      expect(find.byKey(const Key('dictation_row_meter')), findsNothing);
      expect(find.byKey(const Key('model_selector_btn')).hitTestable(), findsOneWidget);
      await settle(tester);
    });

    testWidgets('x aborts at once while preparing', (tester) async {
      await pumpComposer(tester);
      await seedReadyModel(tester);
      await tester.tap(find.byKey(const Key('dictation_mic_btn')));
      await tester.pump();
      expect(cubit.state.status, DictationStatus.preparing);
      await tester.tap(find.byKey(const Key('composer_add_attachment')));
      await tester.pump();
      expect(cubit.state.status, DictationStatus.idle);
      expect(chatController.text, isEmpty);
      await settle(tester);
    });

    testWidgets('x aborts at once while finalizing and watching the send wait', (tester) async {
      await pumpComposer(tester);
      await seedReadyModel(tester);
      await startSession(tester);
      await pumpModeChange(tester);
      await emit(tester, {'event': 'dictation_partial', 'seq': 0, 'text': 'kept words'});

      await tester.tap(find.byKey(const Key('dictation_mic_btn')));
      await tester.pump();
      expect(cubit.state.status, DictationStatus.finalizing);
      await tester.tap(find.byKey(const Key('composer_add_attachment')));
      await tester.pump();
      expect(cubit.state.status, DictationStatus.idle);
      expect(chatController.text, 'kept words');
      await settle(tester);

      // Waiting to send (finalizing with awaitingSend) also returns at once.
      await startSession(tester);
      await pumpModeChange(tester);
      await emit(tester, {'event': 'dictation_partial', 'seq': 0, 'text': 'send me'});
      await tester.tap(find.byKey(const Key('send_message_btn')));
      await tester.pump();
      expect(cubit.state.awaitingSend, isTrue);
      await tester.tap(find.byKey(const Key('composer_add_attachment')));
      await tester.pump();
      expect(cubit.state.status, DictationStatus.idle);
      expect(cubit.state.awaitingSend, isFalse);
      expect(chatController.text, contains('send me'));
      expect(sendAttempts, isEmpty);
      await settle(tester);
    });

    testWidgets('a press during the change reverses from where it is; the controller stops when finished', (
      tester,
    ) async {
      await pumpComposer(tester);
      await seedReadyModel(tester);
      await tester.tap(find.byKey(const Key('dictation_mic_btn')));
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      final midway = meterProgress(tester)!;
      expect(midway, greaterThan(0));
      expect(midway, lessThan(1));

      await tester.tap(find.byKey(const Key('composer_add_attachment')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));
      final reversed = meterProgress(tester);
      if (reversed != null) {
        expect(reversed, lessThan(midway), reason: 'reversal starts from where it was');
        expect(reversed, greaterThan(0), reason: 'not an instant jump to idle');
      }
      await pumpModeChange(tester);
      expect(cubit.state.status, DictationStatus.idle);
      expect(find.byKey(const Key('dictation_row_meter')), findsNothing);
      expect(tester.binding.hasScheduledFrame, isFalse, reason: 'no ticker runs when idle');
      await settle(tester);
    });

    testWidgets('microphone then cancel before the first change tick leaves an idle typing row', (
      tester,
    ) async {
      await pumpComposer(tester, width: 360);
      await seedReadyModel(tester);
      await tester.tap(find.byKey(const Key('dictation_mic_btn')));
      await tester.pump();
      await tester.pump();
      expect(cubit.state.status, DictationStatus.preparing);
      expect(meterProgress(tester), closeTo(0, 0.001));

      await tester.tap(find.byKey(const Key('composer_add_attachment')));
      await tester.pump();
      expect(cubit.state.status, DictationStatus.idle);

      await pumpModeChange(tester);
      expect(cubit.state.status, DictationStatus.idle);
      expect(find.byKey(const Key('dictation_row_meter')), findsNothing);
      expect(find.byKey(const Key('model_selector_btn')).hitTestable(), findsOneWidget);
      expect(find.byKey(const Key('composer_add_attachment')), findsOneWidget);
      expect(find.byKey(const Key('dictation_mic_btn')), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(const Key('dictation_mic_btn')),
          matching: find.byIcon(Icons.stop_circle_outlined),
        ),
        findsNothing,
      );
      await settle(tester);
    });

    testWidgets('microphone, x, microphone before the first reverse tick stays dictating', (tester) async {
      await pumpComposer(tester);
      await seedReadyModel(tester);
      await startSession(tester);
      await pumpModeChange(tester);
      expect(cubit.state.status, DictationStatus.listening);
      expect(meterProgress(tester), closeTo(1, 0.001));

      await tester.tap(find.byKey(const Key('composer_add_attachment')));
      await tester.pump();
      await tester.pump();
      expect(cubit.state.status, DictationStatus.idle);
      expect(meterProgress(tester), closeTo(1, 0.001));

      await tester.tap(find.byKey(const Key('dictation_mic_btn')));
      await tester.pump();
      expect(cubit.state.status, DictationStatus.preparing);
      await emit(tester, {'event': 'dictation_ready', 'model_id': 'whisper-base-int8', 'load_ms': 12});
      expect(cubit.state.status, DictationStatus.listening);

      await pumpModeChange(tester);
      expect(cubit.state.status, DictationStatus.listening);
      expect(meterProgress(tester), closeTo(1, 0.001));
      expect(find.byKey(const Key('dictation_row_meter')), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(const Key('dictation_mic_btn')),
          matching: find.byIcon(Icons.stop_circle_outlined),
        ),
        findsOneWidget,
      );
      expect(find.byKey(const Key('model_selector_btn')).hitTestable(), findsNothing);
      await settle(tester);
    });

    testWidgets('typing chips follow the on-screen fade on entry', (tester) async {
      await pumpComposer(tester);
      await seedReadyModel(tester);
      final chip = find.byKey(const Key('model_selector_btn'));
      final semantics = tester.ensureSemantics();

      bool spoken() =>
          tester.semantics.simulatedAccessibilityTraversal().any((node) => node.label.contains('deepseek'));
      bool focusExcluded() =>
          tester.widget<ExcludeFocus>(find.ancestor(of: chip, matching: find.byType(ExcludeFocus)).first).excluding;
      double chipOpacity() =>
          tester.widget<Opacity>(find.ancestor(of: chip, matching: find.byType(Opacity)).first).opacity;

      await tester.tap(find.byKey(const Key('dictation_mic_btn')));
      await tester.pump();
      await tester.pump();
      expect(cubit.state.status, DictationStatus.preparing);
      expect(chipOpacity(), greaterThan(0.5));
      expect(chip.hitTestable(), findsOneWidget);
      expect(focusExcluded(), isFalse);
      expect(spoken(), isTrue);

      // Still clearly on screen partway in: usable in every sense.
      await tester.pump(const Duration(milliseconds: 63));
      expect(chipOpacity(), greaterThan(0.5));
      expect(chip.hitTestable(), findsOneWidget);
      expect(focusExcluded(), isFalse);
      expect(spoken(), isTrue);

      // Past the fade: mounted, but invisible and unavailable.
      await tester.pump(const Duration(milliseconds: 112));
      expect(chipOpacity(), 0);
      expect(chip, findsOneWidget);
      expect(chip.hitTestable(), findsNothing);
      expect(focusExcluded(), isTrue);
      expect(spoken(), isFalse);
      semantics.dispose();
      await settle(tester);
    });

    testWidgets('typing chips follow the on-screen fade on exit', (tester) async {
      await pumpComposer(tester);
      await seedReadyModel(tester);
      await startSession(tester);
      await pumpModeChange(tester);
      expect(cubit.state.status, DictationStatus.listening);
      final chip = find.byKey(const Key('model_selector_btn'));
      final semantics = tester.ensureSemantics();

      bool spoken() =>
          tester.semantics.simulatedAccessibilityTraversal().any((node) => node.label.contains('deepseek'));
      bool focusExcluded() =>
          tester.widget<ExcludeFocus>(find.ancestor(of: chip, matching: find.byType(ExcludeFocus)).first).excluding;
      double chipOpacity() =>
          tester.widget<Opacity>(find.ancestor(of: chip, matching: find.byType(Opacity)).first).opacity;

      await tester.tap(find.byKey(const Key('composer_add_attachment')));
      await tester.pump();
      await tester.pump();
      expect(cubit.state.status, DictationStatus.idle);
      // The reverse has just begun: the chips are still invisible, so they
      // must already be unavailable even though typing is the target mode.
      expect(chipOpacity(), 0);
      expect(chip.hitTestable(), findsNothing);
      expect(focusExcluded(), isTrue);
      expect(spoken(), isFalse);

      await tester.pump(const Duration(milliseconds: 175));
      expect(chipOpacity(), 0);
      expect(chip.hitTestable(), findsNothing);
      expect(focusExcluded(), isTrue);
      expect(spoken(), isFalse);

      // Mostly faded back in: usable again in every sense.
      await tester.pump(const Duration(milliseconds: 112));
      expect(chipOpacity(), greaterThan(0.5));
      expect(chip.hitTestable(), findsOneWidget);
      expect(focusExcluded(), isFalse);
      expect(spoken(), isTrue);
      semantics.dispose();
      await settle(tester);
    });

    testWidgets('reduced motion changes modes at once', (tester) async {
      await pumpComposer(tester, disableAnimations: true);
      await seedReadyModel(tester);
      await startSession(tester);
      await tester.pump();
      expect(cubit.state.status, DictationStatus.listening);
      expect(meterProgress(tester), 1);
      expect(
        find.descendant(
          of: find.byKey(const Key('dictation_mic_btn')),
          matching: find.byIcon(Icons.stop_circle_outlined),
        ),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const Key('composer_add_attachment')));
      await tester.pump();
      expect(cubit.state.status, DictationStatus.idle);
      expect(find.byKey(const Key('model_selector_btn')).hitTestable(), findsOneWidget);
      expect(meterProgress(tester), isNull);
      // Let the tap ripple finish; no mode or meter ticker stays alive.
      for (var i = 0; i < 45; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      await tester.pump();
      expect(tester.binding.transientCallbackCount, 0);
      expect(tester.binding.hasScheduledFrame, isFalse);
      await settle(tester);
    });

    testWidgets('microphone and send are 36 pt circles in both modes with their keys and taps', (
      tester,
    ) async {
      await pumpComposer(tester, width: 402, locale: const Locale('en'));
      await seedReadyModel(tester);
      Size buttonSize(Key key) => tester.getSize(
        find.ancestor(of: find.byKey(key), matching: find.byType(SizedBox)).first,
      );
      IconButton button(Key key) => tester.widget<IconButton>(find.byKey(key));

      expect(buttonSize(const Key('dictation_mic_btn')), const Size(36, 36));
      expect(button(const Key('dictation_mic_btn')).style!.shape!.resolve({}), isA<CircleBorder>());
      expect(buttonSize(const Key('send_message_btn')), const Size(36, 36));
      expect(button(const Key('send_message_btn')).style!.shape!.resolve({}), isA<CircleBorder>());

      await startSession(tester);
      await pumpModeChange(tester);
      expect(cubit.state.status, DictationStatus.listening);
      expect(buttonSize(const Key('dictation_mic_btn')), const Size(36, 36));
      expect(button(const Key('dictation_mic_btn')).style!.shape!.resolve({}), isA<CircleBorder>());
      expect(buttonSize(const Key('send_message_btn')), const Size(36, 36));
      expect(button(const Key('send_message_btn')).style!.shape!.resolve({}), isA<CircleBorder>());

      // The mic keeps its stop tap and Send still dispatches the transcript.
      await tester.tap(find.byKey(const Key('dictation_mic_btn')));
      await tester.pump();
      expect(resolver.latest(agent.id).commandNames, contains('stop'));
      await emit(tester, {'event': 'dictation_final', 'seq': 0, 'text': 'sent once'});
      await emit(tester, {'event': 'dictation_done', 'segments': 1});
      await pumpModeChange(tester);
      await settle(tester);
      expect(chatController.text, 'sent once');
      await tester.tap(find.byKey(const Key('send_message_btn')));
      await tester.pump();
      expect(sendAttempts, hasLength(1));
    });

    testWidgets('a fast x, mic, x at 360 pt in Arabic stays 48 pt with no overflow and active controls', (
      tester,
    ) async {
      await pumpComposer(tester, width: 360);
      await seedReadyModel(tester);
      await tester.tap(find.byKey(const Key('dictation_mic_btn')));
      await tester.pump(const Duration(milliseconds: 30));
      expect(rowHeight(tester), 48);
      await tester.tap(find.byKey(const Key('composer_add_attachment')));
      await tester.pump(const Duration(milliseconds: 20));
      expect(rowHeight(tester), 48);
      await tester.tap(find.byKey(const Key('dictation_mic_btn')));
      await tester.pump(const Duration(milliseconds: 40));
      expect(rowHeight(tester), 48);
      await tester.tap(find.byKey(const Key('composer_add_attachment')));
      await tester.pump();
      for (var frame = 0; frame < 30; frame++) {
        expect(tester.takeException(), isNull);
        expect(rowHeight(tester), 48);
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(cubit.state.status, DictationStatus.idle);
      expect(find.byKey(const Key('dictation_mic_btn')).hitTestable(), findsOneWidget);
      expect(find.byKey(const Key('send_message_btn')).hitTestable(), findsOneWidget);
      expect(find.byKey(const Key('composer_add_attachment')).hitTestable(), findsOneWidget);
      await settle(tester);
    });
  });

  group('neighbouring paths', () {
    testWidgets('plus opens attachments while typing and becomes x while dictating', (tester) async {
      var picks = 0;
      final input = _StubConversationInputCubit(const ConversationInputState());
      addTearDown(input.close);
      await pumpComposer(
        tester,
        inputCubit: input,
        pickAttachmentFiles: () async {
          picks += 1;
          return const <Never>[];
        },
      );
      await seedReadyModel(tester);
      await tester.tap(find.byKey(const Key('composer_add_attachment')));
      await tester.pump();
      expect(picks, 1, reason: 'typing mode opens the attachment picker');

      await startSession(tester);
      await pumpModeChange(tester);
      await tester.tap(find.byKey(const Key('composer_add_attachment')));
      await tester.pump();
      expect(cubit.state.status, DictationStatus.idle);
      expect(picks, 1, reason: 'dictation mode uses x to abort, never the picker');
      await settle(tester);
    });

    testWidgets('a drafted attachment stays visible while dictating', (tester) async {
      final input = _StubConversationInputCubit(
        ConversationInputState(
          draftAttachments: [
            DraftAttachment(
              id: 'a1',
              name: 'shot.png',
              bytes: Uint8List.fromList([1, 2, 3]),
              source: DraftAttachmentSource.picker,
              status: DraftAttachmentStatus.ready,
            ),
          ],
        ),
      );
      addTearDown(input.close);
      await pumpComposer(tester, inputCubit: input);
      await seedReadyModel(tester);
      final attachment = find.byKey(const ValueKey('draft_attachment_a1'));
      expect(attachment, findsOneWidget);

      await startSession(tester);
      await pumpModeChange(tester);
      expect(cubit.state.status, DictationStatus.listening);
      expect(attachment, findsOneWidget, reason: 'dictation never drops drafted attachments');
      await settle(tester);
    });
  });

  group('evidence', () {
    setUpAll(loadFonts);

    testWidgets('Arabic 402 pt at 0, 25, 50, 75 and 100 percent of the change', (tester) async {
      chatController.text = 'نريد تحسين خانة الكتابة على الهاتف';
      await pumpComposer(tester, width: 402);
      await seedReadyModel(tester);
      await startSession(tester);
      cubit.levelNotifier.value = 0.8;
      expect(meterProgress(tester), closeTo(0, 0.001));
      await captureEvidence(tester, 'mode-402-ar-000.png');
      for (final step in [
        (87.5, 'mode-402-ar-025.png', 0.15625),
        (87.5, 'mode-402-ar-050.png', 0.5),
        (87.5, 'mode-402-ar-075.png', 0.84375),
        (87.5, 'mode-402-ar-100.png', 1.0),
      ]) {
        await tester.pump(Duration(microseconds: (step.$1 * 1000).round()));
        expect(meterProgress(tester), closeTo(step.$3, 0.02));
        expect(rowHeight(tester), 48);
        await captureEvidence(tester, step.$2);
      }
      await settle(tester);
    });

    testWidgets('dictation at 360 pt in Arabic', (tester) async {
      chatController.text = 'نريد تحسين خانة الكتابة على الهاتف';
      await pumpComposer(tester, width: 360);
      await seedReadyModel(tester);
      await startSession(tester);
      cubit.levelNotifier.value = 0.8;
      await pumpModeChange(tester);
      resolver.latest(agent.id).emit({'event': 'dictation_partial', 'seq': 0, 'text': 'نريد تحسين'});
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(tester.takeException(), isNull);
      expect(rowHeight(tester), 48);
      await captureEvidence(tester, 'mode-360-ar-dictation.png');
      await settle(tester);
    });

    testWidgets('desktop dictation keeps the words', (tester) async {
      AppPlatform.overrideIsDesktop = true;
      AppPlatform.overrideIsMobile = false;
      addTearDown(() {
        AppPlatform.overrideIsDesktop = null;
        AppPlatform.overrideIsMobile = null;
      });
      chatController.text = 'نريد تحسين خانة الكتابة على الهاتف';
      await pumpComposer(tester, width: 900);
      await seedReadyModel(tester);
      await startSession(tester);
      cubit.levelNotifier.value = 0.8;
      await pumpModeChange(tester);
      expect(tester.takeException(), isNull);
      expect(rowHeight(tester), 48);
      expect(chatController.text, 'نريد تحسين خانة الكتابة على الهاتف');
      await captureEvidence(tester, 'mode-desktop-ar-dictation.png');
      await settle(tester);
    });
  });
}
