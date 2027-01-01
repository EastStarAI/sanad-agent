import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:sanad_client/core/presentation/bloc/locale/locale_cubit.dart' show kSupportedLocales;
import 'package:sanad_client/features/conversations/domain/models/device_workspace.dart';
import 'package:sanad_client/features/conversations/domain/models/message_delivery_intent.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/composer_slash_commands_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_messages_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_messages_state.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_state.dart';
import 'package:sanad_client/features/conversations/domain/models/session.dart';
import 'package:sanad_client/features/conversations/presentation/controllers/slash_command_text_controller.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/conversation_input/conversation_input_composer.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/conversation_input/conversation_input_slices.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/conversation_input/route_thinking_mode_selector.dart';
import 'package:sanad_client/features/devices/domain/models/capability.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/dictation/domain/dictation_audio_capture.dart';
import 'package:sanad_client/features/dictation/domain/dictation_transport.dart';
import 'package:sanad_client/features/dictation/domain/dictation_transport_resolver.dart';
import 'package:sanad_client/features/dictation/presentation/bloc/dictation_cubit.dart';
import 'package:sanad_client/features/dictation/presentation/bloc/dictation_state.dart';
import 'package:sanad_client/features/dictation/presentation/widgets/dictation_mic_button.dart';
import 'package:sanad_client/features/voice/presentation/bloc/voice_stream_cubit.dart';
import 'package:sanad_client/infrastructure/local_tools/workspace_policy.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:sanad_client/utils/app_platform.dart';

import '../../helpers/pump_app.dart';

/// The composer row is the only place the dictation meter lives, and every
/// selector in that row yields to it while the user speaks. These tests pin the
/// swap in both directions, because the failure mode is silent: a control that
/// stays visible while the meter is drawn behind it, or a control that never
/// comes back after the session ends.
class _Transport implements DictationTransport {
  final StreamController<Map<String, dynamic>> eventsController = StreamController<Map<String, dynamic>>.broadcast();
  final List<String> commands = <String>[];

  @override
  Stream<Map<String, dynamic>> get events => eventsController.stream;

  @override
  bool get isOpen => true;

  @override
  void sendCommand(String event, [Map<String, dynamic> payload = const {}]) => commands.add(event);

  @override
  void sendAudio(List<int> pcm16) {}

  @override
  Future<void> close() async {}
}

class _Capture implements DictationCapture {
  final StreamController<List<int>> controller = StreamController<List<int>>.broadcast();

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
  _StubSessionCubit(Session? session) : super(SessionState(selectedSession: session));

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _StubSessionMessagesCubit extends Cubit<SessionMessagesState> implements SessionMessagesCubit {
  _StubSessionMessagesCubit() : super(const SessionMessagesState());

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FrameTimedTextController extends SlashCommandTextController {
  @override
  void noteDictationWordFade({
    required int start,
    required int end,
    required DateTime bornAt,
    bool reduceMotion = false,
  }) {
    // Keep the real transcript range and use only the editor's ticker age.
    super.noteDictationWordFade(
      start: start,
      end: end,
      bornAt: DateTime.utc(9999),
      reduceMotion: reduceMotion,
    );
  }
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

  final agent = DeviceConfig(id: 'agent-1', name: 'SanadAgent', isOnline: true);
  final agentSlice = ConversationInputAgentSlice(
    activeAgent: agent,
    agents: [agent],
  );

  setUp(() {
    chatController = SlashCommandTextController();
    focusNode = FocusNode();
    slashCubit = ComposerSlashCommandsCubit(searcher: ({query, workspaceId}) async => const []);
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

  ConversationInputSlice idleSlice({DeviceWorkspace? selectedWorkspace}) => ConversationInputSlice(
    isProcessing: false,
    nextMessageModel: null,
    nextMessageProviderId: null,
    nextMessageThinkingMode: null,
    availableWorkspaces: selectedWorkspace == null ? [] : [selectedWorkspace],
    selectedWorkspace: selectedWorkspace,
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

  Future<void> pumpComposer(
    WidgetTester tester, {
    required ConversationInputSlice inputSlice,
    Locale locale = const Locale('en'),
    bool showMic = true,
  }) async {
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
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: kSupportedLocales,
          home: Scaffold(
            body: ConversationInputComposer(
              chatController: chatController,
              chatFocusNode: focusNode,
              agentSlice: showMic ? agentSlice : ConversationInputAgentSlice(activeAgent: null, agents: [agent]),
              inputSlice: inputSlice,
              capabilities: const Capability(
                supportsDictation: true,
                supportsToolPermissions: true,
                supportsModelChange: true,
              ),
              inputBgColor: Colors.white,
              borderColor: Colors.grey,
              dimTextColor: Colors.black54,
              chipBgColor: Colors.grey,
              onSelectSlashSuggestion: (_) {},
              onSendAttempt: ({MessageDeliveryIntent intent = MessageDeliveryIntent.auto, sendStamp}) {},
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
    );
    await tester.pump();
  }

  /// Seeds the daemon state a real session would have: one installed model.
  Future<void> seedReadyModel(WidgetTester tester) async {
    final pending = cubit.refreshStatus(agent);
    await tester.pump();
    transport.eventsController.add({
      'event': 'stt_status',
      'supported': true,
      'selected': 'whisper-base-int8',
      'models': [
        {
          'id': 'whisper-base-int8',
          'name': 'Whisper Base Int8',
          'hosted': true,
          'installed': true,
        },
      ],
    });
    await tester.pump();
    await pending;
    await tester.pump();
  }

  Future<void> startSession(WidgetTester tester) async {
    await tester.tap(find.byKey(const Key('dictation_mic_btn')));
    await tester.pump();
    transport.eventsController.add({
      'event': 'dictation_ready',
      'model_id': 'whisper-base-int8',
      'load_ms': 12,
    });
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump();
  }

  /// Finishes the reverse change after a session becomes idle.
  Future<void> settleMode(WidgetTester tester) async {
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump();
  }

  Future<void> emit(WidgetTester tester, Map<String, dynamic> event) async {
    transport.eventsController.add(event);
    await tester.pump();
    await tester.pump();
  }

  /// Lets the cubit's real teardown (capture close, transport detach) finish.
  ///
  /// The composer row is driven by the real cubit, whose session futures need
  /// real event-loop turns, which only [WidgetTester.runAsync] supplies.
  Future<void> settleRow(WidgetTester tester) async {
    for (var i = 0; i < 4; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
    }
  }

  /// Presses Stop in the real row, which also swaps the meter out.
  Future<void> stopSession(WidgetTester tester) async {
    await tester.tap(find.byKey(const Key('dictation_mic_btn')));
    await tester.pump();
    await settleRow(tester);
  }

  testWidgets('final words finish fading when the real composer replaces the mic', (tester) async {
    chatController.dispose();
    chatController = _FrameTimedTextController();
    final input = idleSlice();
    await pumpComposer(tester, inputSlice: input);
    await seedReadyModel(tester);
    await startSession(tester);
    final mic = tester.state(find.byType(DictationMicButton));
    final editor = tester.state<EditableTextState>(find.byType(EditableText));
    const transcript = 'one two three four five six seven eight nine ten eleven twelve thirteen fourteen';

    await stopSession(tester);
    await emit(tester, {'event': 'dictation_final', 'seq': 0, 'text': transcript});
    await emit(tester, {'event': 'dictation_done', 'segments': 1});
    await settleRow(tester);
    expect(cubit.state.status, DictationStatus.idle);
    expect(tester.state(find.byType(DictationMicButton)), same(mic));

    double lastWordAlpha() {
      var alpha = 1.0;
      editor.renderEditable.text!.visitChildren((span) {
        if (span is TextSpan && (span.text?.contains('fourteen') ?? false)) {
          alpha = span.style?.color?.a ?? 1.0;
        }
        return true;
      });
      return alpha;
    }

    final value = chatController.value;
    expect(value.text, transcript);
    expect(lastWordAlpha(), lessThan(1));
    await pumpComposer(tester, inputSlice: input, showMic: false);
    expect(mic.mounted, isFalse);
    await pumpComposer(tester, inputSlice: input);
    expect(tester.state(find.byType(DictationMicButton)), isNot(same(mic)));
    expect(tester.state(find.byType(EditableText)), same(editor));
    expect(lastWordAlpha(), lessThan(1));

    await tester.pump(const Duration(milliseconds: 500));
    expect(lastWordAlpha(), allOf(greaterThan(0), lessThan(1)));
    await tester.pump(const Duration(milliseconds: 100));
    expect(lastWordAlpha(), 1);
    expect(chatController.value, value);
  });

  testWidgets('the idle row keeps every selector and draws no meter', (
    tester,
  ) async {
    await pumpComposer(
      tester,
      inputSlice: idleSlice(
        selectedWorkspace: const DeviceWorkspace(id: 'w1', name: 'Project', path: '/project'),
      ),
    );

    expect(find.byKey(const Key('model_selector_btn')), findsOneWidget);
    expect(find.byKey(const Key('permission_mode_selector_button')), findsOneWidget);
    expect(find.byType(RouteThinkingModeSelector), findsOneWidget);
    expect(find.byKey(const Key('dictation_row_meter')), findsNothing);
    expect(find.byKey(const Key('dictation_mic_btn')), findsOneWidget);
    expect(find.byIcon(Symbols.mic), findsOneWidget);
  });

  testWidgets('the meter and loading mark appear at the press before ready', (
    tester,
  ) async {
    await pumpComposer(
      tester,
      inputSlice: idleSlice(
        selectedWorkspace: const DeviceWorkspace(id: 'w1', name: 'Project', path: '/project'),
      ),
    );
    await seedReadyModel(tester);

    await tester.tap(find.byKey(const Key('dictation_mic_btn')));
    await tester.pump();

    expect(cubit.state.status, DictationStatus.preparing);
    expect(find.byKey(const Key('dictation_row_meter')), findsOneWidget);
    expect(find.byKey(const Key('dictation_loading_mark')), findsOneWidget);
    expect(find.byKey(const Key('model_selector_btn')), findsOneWidget);
    // The fade has not begun, so the still-visible chip is still usable;
    // availability follows the painted fade, not the target mode.
    expect(find.byKey(const Key('model_selector_btn')).hitTestable(), findsOneWidget);

    transport.eventsController.add({
      'event': 'dictation_ready',
      'model_id': 'whisper-base-int8',
      'load_ms': 12,
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump();

    expect(cubit.state.status, DictationStatus.listening);
    expect(find.byKey(const Key('dictation_row_meter')), findsOneWidget);
    expect(find.byKey(const Key('dictation_loading_mark')), findsNothing);
  });

  testWidgets('listening hides the row selectors and shows the meter', (
    tester,
  ) async {
    await pumpComposer(
      tester,
      inputSlice: idleSlice(
        selectedWorkspace: const DeviceWorkspace(id: 'w1', name: 'Project', path: '/project'),
      ),
    );
    await seedReadyModel(tester);
    await startSession(tester);
    expect(cubit.state.status, DictationStatus.listening);

    expect(find.byKey(const Key('dictation_row_meter')), findsOneWidget);
    // The typing controls stay mounted for the reverse change, but are hidden
    // and cannot be tapped while dictation owns the row.
    expect(find.byKey(const Key('model_selector_btn')), findsOneWidget);
    expect(find.byKey(const Key('model_selector_btn')).hitTestable(), findsNothing);
    expect(find.byKey(const Key('permission_mode_selector_button')), findsOneWidget);
    expect(find.byKey(const Key('permission_mode_selector_button')).hitTestable(), findsNothing);
    expect(find.byType(RouteThinkingModeSelector), findsOneWidget);
    expect(find.byType(RouteThinkingModeSelector).hitTestable(), findsNothing);
    // The controls that stay: the Stop button and the send button.
    expect(find.byKey(const Key('dictation_mic_btn')), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(const Key('dictation_mic_btn')),
        matching: find.byIcon(Icons.stop_circle_outlined),
      ),
      findsOneWidget,
    );
    expect(find.byKey(const Key('send_message_btn')), findsOneWidget);
    // The visualization is no longer painted behind the composer text.
    expect(find.byKey(const Key('dictation_composer_meter')), findsNothing);
  });

  testWidgets('dictation start and stop keep composer focus and the text input connection open', (
    tester,
  ) async {
    AppPlatform.overrideIsDesktop = false;
    AppPlatform.overrideIsMobile = true;
    addTearDown(() {
      AppPlatform.overrideIsDesktop = null;
      AppPlatform.overrideIsMobile = null;
    });
    await pumpComposer(tester, inputSlice: idleSlice());
    await seedReadyModel(tester);
    final chatField = find.byKey(const Key('chat_input'));
    await tester.tap(chatField);
    await tester.pump();
    expect(focusNode.hasFocus, isTrue);
    expect(tester.testTextInput.hasAnyClients, isTrue);

    await startSession(tester);
    expect(cubit.state.status, DictationStatus.listening);
    expect(focusNode.hasFocus, isTrue, reason: 'dictation start must leave the composer keyboard up');
    expect(tester.testTextInput.hasAnyClients, isTrue);

    await stopSession(tester);
    await emit(tester, {'event': 'dictation_done', 'segments': 1});
    await settleRow(tester);
    await settleMode(tester);
    expect(cubit.state.status, DictationStatus.idle);
    expect(focusNode.hasFocus, isTrue, reason: 'dictation stop must keep the same keyboard session');
    expect(tester.testTextInput.hasAnyClients, isTrue);
  });

  testWidgets('dictation end does not restore composer focus after the user dismissed it', (
    tester,
  ) async {
    AppPlatform.overrideIsDesktop = false;
    AppPlatform.overrideIsMobile = true;
    addTearDown(() {
      AppPlatform.overrideIsDesktop = null;
      AppPlatform.overrideIsMobile = null;
    });
    await pumpComposer(tester, inputSlice: idleSlice());
    await seedReadyModel(tester);
    await tester.tap(find.byKey(const Key('chat_input')));
    await tester.pump();
    await startSession(tester);
    expect(cubit.state.status, DictationStatus.listening);

    focusNode.unfocus();
    await tester.pump();
    expect(focusNode.hasFocus, isFalse);
    expect(tester.testTextInput.hasAnyClients, isFalse);

    await stopSession(tester);
    await emit(tester, {'event': 'dictation_done', 'segments': 1});
    await settleRow(tester);
    await settleMode(tester);
    expect(cubit.state.status, DictationStatus.idle);
    expect(focusNode.hasFocus, isFalse, reason: 'dictation end must not re-show the keyboard');
    expect(tester.testTextInput.hasAnyClients, isFalse);
  });

  testWidgets('phone dictation picker keeps composer focus and the text input connection open', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(402, 900);
    addTearDown(tester.view.reset);
    AppPlatform.overrideIsDesktop = false;
    AppPlatform.overrideIsMobile = true;
    addTearDown(() {
      AppPlatform.overrideIsDesktop = null;
      AppPlatform.overrideIsMobile = null;
    });
    await pumpComposer(tester, inputSlice: idleSlice());
    await seedReadyModel(tester);
    final chatField = find.byKey(const Key('chat_input'));
    await tester.tap(chatField);
    await tester.pump();
    expect(focusNode.hasFocus, isTrue);
    expect(tester.testTextInput.hasAnyClients, isTrue);

    await tester.longPress(find.byKey(const Key('dictation_mic_btn')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('dictation_model_sheet')), findsOneWidget);
    expect(focusNode.hasFocus, isTrue, reason: 'the mobile dictation model sheet does not take route focus');
    expect(tester.testTextInput.hasAnyClients, isTrue, reason: 'the composer input connection stays live while open');

    await tester.tap(find.byKey(const Key('picker_window_close_btn')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('dictation_model_sheet')), findsNothing);
    expect(focusNode.hasFocus, isTrue);
    expect(tester.testTextInput.hasAnyClients, isTrue);
    // Let the picker's bounded status refresh timeout finish before teardown.
    await tester.pump(const Duration(seconds: 5));
    await tester.pump();
  });

  testWidgets('desktop dictation keeps main focus handoff while starting and ending', (tester) async {
    await pumpComposer(tester, inputSlice: idleSlice());
    await seedReadyModel(tester);
    await tester.tap(find.byKey(const Key('chat_input')));
    await tester.pump();
    expect(focusNode.hasFocus, isTrue);
    expect(tester.testTextInput.hasAnyClients, isTrue);

    await startSession(tester);
    expect(cubit.state.status, DictationStatus.listening);
    expect(focusNode.hasFocus, isFalse, reason: 'desktop main unfocuses when dictation starts listening');

    await stopSession(tester);
    await emit(tester, {'event': 'dictation_done', 'segments': 1});
    await settleRow(tester);
    await settleMode(tester);
    expect(cubit.state.status, DictationStatus.idle);
    expect(focusNode.hasFocus, isTrue, reason: 'desktop main restores composer focus when dictation ends');
    expect(tester.testTextInput.hasAnyClients, isTrue);
  });

  testWidgets('ending the session restores the row exactly as it was', (
    tester,
  ) async {
    await pumpComposer(
      tester,
      inputSlice: idleSlice(
        selectedWorkspace: const DeviceWorkspace(id: 'w1', name: 'Project', path: '/project'),
      ),
    );
    await seedReadyModel(tester);
    await startSession(tester);
    expect(find.byKey(const Key('dictation_row_meter')), findsOneWidget);

    // Cancel is the local end of the session: a real stop waits for the
    // daemon's final event, which a fake transport never sends. The future is
    // not awaited inside the fake-async zone — closing the capture needs real
    // event-loop turns, which the runAsync loop below supplies.
    unawaited(cubit.cancel());
    for (var i = 0; i < 4; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
    }

    await settleMode(tester);
    expect(find.byKey(const Key('dictation_row_meter')), findsNothing);
    expect(find.byKey(const Key('model_selector_btn')), findsOneWidget);
    expect(find.byKey(const Key('permission_mode_selector_button')), findsOneWidget);
    expect(find.byType(RouteThinkingModeSelector), findsOneWidget);
    expect(find.byIcon(Symbols.mic), findsOneWidget);
  });

  testWidgets('the RTL row mirrors the meter and keeps the Stop control', (
    tester,
  ) async {
    await pumpComposer(
      tester,
      inputSlice: idleSlice(),
      locale: const Locale('ar'),
    );
    await seedReadyModel(tester);
    await startSession(tester);

    final meter = find.byKey(const Key('dictation_row_meter'));
    expect(meter, findsOneWidget);
    final flip = tester.widget<Transform>(
      find.ancestor(of: meter, matching: find.byType(Transform)).first,
    );
    // The newest bars are born beside the microphone on the left in Arabic and
    // travel right; the strip is not mirrored there (English mirrors it).
    expect(flip.transform.storage[0], 1);
    expect(find.byIcon(Icons.stop_circle_outlined), findsOneWidget);
  });

  // A streaming session keeps a partial in the composer until its segment is
  // finalized. The row itself is what made the final land twice: entering and
  // leaving the listening layout moves the mic button between two branches, so
  // the button that wrote the partial is not the button that receives the
  // final. The composer range therefore has to belong to the composer, not to
  // the widget that drew it — every ordering below is a live one (runs A–D of
  // the Test Home 3 leg), and each must end with the final text exactly once.
  const partial = 'The quick brown fox';
  const finalText = 'The quick brown fox jumps over the lazy do';

  testWidgets('a final that lands after Stop replaces the partial', (
    tester,
  ) async {
    await pumpComposer(tester, inputSlice: idleSlice());
    await seedReadyModel(tester);
    await startSession(tester);

    await emit(tester, {
      'event': 'dictation_partial',
      'seq': 0,
      'text': partial,
    });
    expect(chatController.text, partial);
    final wrotePartial = tester.element(find.byType(DictationMicButton));

    // Run A: the audio ended before the owner pressed Stop, so the daemon
    // delivers the final after the row already gave the meter back.
    await stopSession(tester);
    expect(cubit.state.status, DictationStatus.finalizing);
    expect(find.byKey(const Key('dictation_row_meter')), findsOneWidget);
    // The row keeps the mic in one slot, so the very element that wrote the
    // partial is still mounted when the final lands; the range still belongs to
    // the composer, because nothing about a widget's lifetime is a contract.
    expect(
      tester.element(find.byType(DictationMicButton)),
      same(wrotePartial),
    );

    await emit(tester, {
      'event': 'dictation_final',
      'seq': 0,
      'text': finalText,
    });

    expect(chatController.text, finalText);

    await emit(tester, {'event': 'dictation_done', 'segments': 1});
    await settleRow(tester);
    await settleMode(tester);
    expect(cubit.state.status, DictationStatus.idle);
    expect(chatController.text, finalText);
  });

  testWidgets('a final that lands while the meter is still up replaces the partial', (
    tester,
  ) async {
    await pumpComposer(tester, inputSlice: idleSlice());
    await seedReadyModel(tester);
    await startSession(tester);

    await emit(tester, {
      'event': 'dictation_partial',
      'seq': 0,
      'text': 'G. the quick',
    });

    // Run B: the daemon closes the segment while the user is still speaking.
    await emit(tester, {
      'event': 'dictation_final',
      'seq': 0,
      'text': 'G. the quick brown fox jumps over',
    });
    expect(chatController.text, 'G. the quick brown fox jumps over');

    await stopSession(tester);
    await emit(tester, {'event': 'dictation_done', 'segments': 1});
    await settleRow(tester);
    await settleMode(tester);
    expect(chatController.text, 'G. the quick brown fox jumps over');
  });

  testWidgets('a longer final never appends itself to the partial it revises', (
    tester,
  ) async {
    await pumpComposer(tester, inputSlice: idleSlice());
    await seedReadyModel(tester);
    await startSession(tester);

    const runC = 'The lazy dog. the quick brown fox';
    const runCFinal = 'The lazy dog. the quick brown fox jumps over the lazy dog';
    await emit(tester, {'event': 'dictation_partial', 'seq': 0, 'text': runC});
    await stopSession(tester);
    await emit(tester, {
      'event': 'dictation_final',
      'seq': 0,
      'text': runCFinal,
    });

    // Run C: 30-char partial + a 57-char final is one paragraph, not two.
    expect(chatController.text, runCFinal);
    expect(chatController.text.length, runCFinal.length);

    await emit(tester, {'event': 'dictation_done', 'segments': 1});
    await settleRow(tester);
    await settleMode(tester);
    expect(chatController.text, runCFinal);
  });

  testWidgets('a final equal to the partial still lands once', (tester) async {
    await pumpComposer(tester, inputSlice: idleSlice());
    await seedReadyModel(tester);
    await startSession(tester);

    const runD = 'The quick brown fox jumps over the';
    await emit(tester, {'event': 'dictation_partial', 'seq': 0, 'text': runD});
    await stopSession(tester);
    // Run D: identical text, the masking case that used to hide the defect.
    await emit(tester, {'event': 'dictation_final', 'seq': 0, 'text': runD});
    await emit(tester, {'event': 'dictation_done', 'segments': 1});
    await settleRow(tester);
    await settleMode(tester);

    expect(chatController.text, runD);
  });

  testWidgets('the next session never rewrites the text it found', (tester) async {
    await pumpComposer(tester, inputSlice: idleSlice());
    await seedReadyModel(tester);
    await startSession(tester);

    await emit(tester, {'event': 'dictation_partial', 'seq': 0, 'text': partial});
    await stopSession(tester);
    await emit(tester, {
      'event': 'dictation_final',
      'seq': 0,
      'text': finalText,
    });
    await emit(tester, {'event': 'dictation_done', 'segments': 1});
    await settleRow(tester);
    await settleMode(tester);
    expect(chatController.text, finalText);

    // The finished transcript is ordinary user text now: a second session
    // appends its own span and leaves the first one exactly as it was.
    await startSession(tester);
    await emit(tester, {
      'event': 'dictation_partial',
      'seq': 0,
      'text': 'Second run',
    });
    await emit(tester, {
      'event': 'dictation_final',
      'seq': 0,
      'text': 'Second run.',
    });
    await stopSession(tester);
    await emit(tester, {'event': 'dictation_done', 'segments': 1});
    await settleRow(tester);
    await settleMode(tester);

    expect(chatController.text, '$finalText Second run.');
  });
}
