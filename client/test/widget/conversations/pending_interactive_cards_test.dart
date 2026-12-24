import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/data/mappers/unified_device_mapper.dart';
import 'package:sanad_client/features/conversations/data/transport/conversation_command_gateway.dart';
import 'package:sanad_client/features/conversations/data/transport/conversation_event_handler.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/domain/models/device_suspended_request.dart';
import 'package:sanad_client/features/conversations/domain/models/message_delivery_intent.dart';
import 'package:sanad_client/features/conversations/domain/models/session.dart';
import 'package:sanad_client/features/conversations/domain/models/session_attention_state.dart';
import 'package:sanad_client/features/conversations/domain/models/session_execution_snapshot.dart';
import 'package:sanad_client/features/conversations/domain/models/stream_text_accumulator.dart';
import 'package:sanad_client/features/conversations/domain/models/suspended_answer_failure.dart';
import 'package:sanad_client/features/conversations/domain/models/suspended_request_response.dart';
import 'package:sanad_client/features/conversations/domain/stores/device_conversation_store.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/conversation_input_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/conversation_visual_state.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_messages_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_messages_state.dart';
import 'package:sanad_client/features/conversations/presentation/screens/brain_activity_view.dart';
import 'package:sanad_client/features/conversations/presentation/utils/pending_card_reveal_controller.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/conversation_input/composer_surface.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/conversation_input/secret_request_card.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/devices/domain/stores/device_capabilities_store.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_state.dart';
import 'package:sanad_client/utils/toast_utils.dart';

import '../../helpers/fake_conversation_repository.dart';
import '../../helpers/fake_device_preferences_repository.dart';
import '../../helpers/fake_device_repository.dart';
import '../../helpers/fake_socket.dart';
import '../../helpers/pump_app.dart';

class _TestSessionMessagesCubit extends SessionMessagesCubit {
  _TestSessionMessagesCubit({
    required super.agentCubit,
    required super.sessionCubit,
    required super.conversationRepository,
    required super.preferencesRepository,
  });

  void emitState(SessionMessagesState next) => emit(next);
}

void main() {
  late FakeSanadSocketService socket;
  late FakeDeviceRepository agentRepository;
  late FakeDeviceClientRegistry agentClientRegistry;
  late TestDeviceCubit agentCubit;
  late DeviceCapabilitiesStore capabilities;
  late FakeConversationRepository conversationRepository;
  late SessionCubit sessionCubit;
  late _TestSessionMessagesCubit sessionMessagesCubit;
  late ConversationInputCubit inputCubit;
  late DeviceConfig agent;
  late StreamController<List<CanonicalEvent>> messagesController;

  DeviceSuspendedRequest permissionRequest({
    String id = 'perm-1',
    String sessionId = 'session-1',
    String? toolCallId,
    DateTime? createdAt,
  }) => DeviceSuspendedRequest(
    requestId: id,
    sessionId: sessionId,
    toolCallId: toolCallId,
    toolName: 'shell_execute',
    permissionClass: 'shell_execution',
    scope: 'once',
    workspaceId: 'ws-1',
    workspaceName: 'repo',
    workspacePath: '/repo',
    toolInput: {'command': 'echo $id'},
    tool: const {'name': 'shell_execute'},
    createdAt: createdAt,
  );

  DeviceSuspendedRequest questionRequest({String id = 'ask-1', String? toolCallId, DateTime? createdAt}) => DeviceSuspendedRequest(
    requestId: id,
    sessionId: 'session-1',
    toolCallId: toolCallId,
    toolName: 'system_ask_user',
    permissionClass: 'clarification',
    scope: 'session',
    workspaceId: 'ws-1',
    workspaceName: 'repo',
    workspacePath: '/repo',
    toolInput: {
      'questions': [
        {
          'question': 'Which mode?',
          'options': ['Fast', 'Safe'],
        },
      ],
    },
    tool: const {'name': 'system_ask_user'},
    createdAt: createdAt,
  );

  DeviceSuspendedRequest secretRequest({
    String id = 'sec-1',
    String sessionId = 'session-1',
    DateTime? createdAt,
    int fieldCount = 1,
    String? toolCallId,
  }) => DeviceSuspendedRequest(
    requestId: id,
    sessionId: sessionId,
    toolCallId: toolCallId,
    toolName: DeviceSuspendedRequest.secretRequestToolName,
    permissionClass: 'secret_request',
    scope: 'once',
    workspaceId: 'ws-1',
    workspaceName: 'repo',
    workspacePath: '/repo',
    toolInput: {
      'reason': 'Need credentials for deploy',
      'fields': [
        for (var i = 0; i < fieldCount; i++)
          {'name': 'TOKEN_$i', 'label': 'API Token $i', 'masked': true, 'required': true},
      ],
    },
    tool: const {'name': DeviceSuspendedRequest.secretRequestToolName},
    createdAt: createdAt,
  );

  BoxDecoration surfaceDecoration(WidgetTester tester, Finder owner) {
    final surface = owner.evaluate().first.widget is ComposerSurface
        ? owner
        : find.descendant(of: owner, matching: find.byType(ComposerSurface));
    final container = find.descendant(of: surface, matching: find.byType(Container)).first;
    return tester.widget<Container>(container).decoration! as BoxDecoration;
  }

  setUp(() {
    socket = FakeSanadSocketService()..setConnected(true);
    agentRepository = FakeDeviceRepository();
    agentClientRegistry = FakeDeviceClientRegistry();
    agentCubit = TestDeviceCubit(
      socketService: socket,
      agentRepository: agentRepository,
      agentClientRegistry: agentClientRegistry,
    );
    final resolver = createTestResolver(cloudSocket: socket, localSocket: socket);
    capabilities = DeviceCapabilitiesStore(resolver);
    conversationRepository = FakeConversationRepository();
    agent = DeviceConfig(id: 'agent-1', name: 'SanadAgent', isOnline: true);
    agentRepository.seedAgents([agent], activeAgentId: agent.id);
    agentCubit.emitState(DeviceActive(activeAgent: agent, agents: [agent]));
    sessionCubit = SessionCubit(
      agentCubit: agentCubit,
      socketService: socket,
      conversationRepository: conversationRepository,
    );
    sessionMessagesCubit = _TestSessionMessagesCubit(
      agentCubit: agentCubit,
      sessionCubit: sessionCubit,
      conversationRepository: conversationRepository,
      preferencesRepository: FakeDevicePreferencesRepository(),
    );
    inputCubit = ConversationInputCubit(messagesCubit: sessionMessagesCubit);
    messagesController = StreamController<List<CanonicalEvent>>.broadcast();
    final session = Session(
      id: 'session-1',
      title: 'Session 1',
      deviceId: agent.id,
      model: 'm1',
      modelProvider: 'p1',
      createdAt: DateTime.utc(2026, 12, 22),
      updatedAt: DateTime.utc(2026, 12, 22),
    );
    conversationRepository.seedSessions(agent, [session]);
  });

  tearDown(() async {
    await messagesController.close();
    await inputCubit.close();
    await sessionMessagesCubit.close();
    await sessionCubit.close();
    await agentCubit.close();
    capabilities.dispose();
    await conversationRepository.dispose();
    socket.dispose();
  });

  Future<void> pumpView(
    WidgetTester tester, {
    required List<CanonicalEvent> initialMessages,
    List<DeviceSuspendedRequest> pending = const [],
    String sessionId = 'session-1',
    String? initialViewportAnchorEventId,
    ValueChanged<String>? onViewportAnchorChanged,
    Future<void> Function(String)? onLoadAnchoredHistory,
    Future<void> Function()? onLoadOlderHistory,
    Locale locale = const Locale('en'),
    Size size = const Size(1280, 800),
    bool followLatestOnOpen = false,
    bool activityEligible = false,
    ValueChanged<String>? onSendMessage,
    PendingCardRevealController? pendingCardReveal,
    bool showComposerBlur = true,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    sessionMessagesCubit.emitState(
      SessionMessagesState(
        activeSessionId: sessionId,
        messages: initialMessages,
        nextMessageProviderId: 'p1',
        nextMessageModel: 'm1',
        pendingSuspendedRequest: pending.firstOrNull,
        pendingSuspendedRequests: pending,
      ),
    );
    await pumpTestApp(
      tester,
      locale: locale,
      agentCubit: agentCubit,
      sessionCubit: sessionCubit,
      sessionMessagesCubit: sessionMessagesCubit,
      conversationInputCubit: inputCubit,
      capabilities: capabilities,
      child: BrainActivityView(
        sessionId: sessionId,
        composerSessionId: sessionId,
        visualState: ConversationVisualState.activeSession,
        followLatestOnOpen: followLatestOnOpen,
        activityEligible: activityEligible,
        pendingCardReveal: pendingCardReveal,
        showComposerBlur: showComposerBlur,
        initialViewportAnchorEventId: initialViewportAnchorEventId,
        onViewportAnchorChanged: onViewportAnchorChanged,
        onLoadAnchoredHistory: onLoadAnchoredHistory,
        hasOlderHistory: onLoadOlderHistory != null,
        onLoadOlderHistory: onLoadOlderHistory,
        messagesStream: messagesController.stream,
        initialMessages: initialMessages,
        onSendMessage: (text, {intent = MessageDeliveryIntent.auto, sendStamp}) => onSendMessage?.call(text),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
  }

  final sampleMessages = [
    CanonicalEvent(
      id: 'u1',
      kind: EventKind.userMessage,
      status: EventStatus.done,
      timestamp: DateTime.utc(2026, 12, 22, 10),
      sessionId: 'session-1',
      text: 'Run task',
    ),
    CanonicalEvent(
      id: 't1',
      kind: EventKind.toolCall,
      status: EventStatus.running,
      timestamp: DateTime.utc(2026, 12, 22, 10, 0, 1),
      sessionId: 'session-1',
      tool: const {
        'name': 'shell_execute',
        'input': {'command': 'echo perm-1'},
      },
    ),
  ];

  CanonicalEvent timelineEvent({
    required String id,
    required EventKind kind,
    required int second,
    int minute = 0,
    String? text,
    String? toolCallId,
    String toolName = 'shell_execute',
    EventStatus status = EventStatus.running,
    Map<String, dynamic>? toolInput,
  }) => CanonicalEvent(
    id: id,
    kind: kind,
    status: status,
    timestamp: DateTime.utc(2026, 12, 22, 10, minute, second),
    sessionId: 'session-1',
    text: text ?? '',
    toolCallId: toolCallId,
    tool: kind == EventKind.toolCall
        ? {'name': toolName, 'input': toolInput ?? const {}}
        : null,
  );

  for (final kind in const ['permission', 'question', 'secret']) {
    testWidgets('keeps composer visible and usable with $kind card', (tester) async {
      final request = switch (kind) {
        'permission' => permissionRequest(),
        'question' => questionRequest(),
        _ => secretRequest(),
      };
      final sent = <String>[];
      final messages = [
        sampleMessages.first,
        CanonicalEvent(
          id: 't-$kind',
          kind: EventKind.toolCall,
          status: EventStatus.running,
          timestamp: DateTime.utc(2026, 12, 22, 10, 0, 1),
          sessionId: 'session-1',
          tool: {'name': request.toolName},
        ),
      ];
      await pumpView(tester, initialMessages: messages, pending: [request], onSendMessage: sent.add);
      final card = find.byKey(ValueKey('pending_card:${request.requestId}'));
      expect(card, findsOneWidget);
      final scheme = Theme.of(tester.element(card)).colorScheme;
      final decoration = surfaceDecoration(tester, card);
      expect((decoration.border! as Border).top.color, scheme.outline.withValues(alpha: 0.30));
      expect(find.byKey(const Key('chat_input')), findsOneWidget);
      await tester.enterText(find.byKey(const Key('chat_input')), 'hello $kind');
      await tester.pump();
      await tester.tap(find.byKey(const Key('send_message_btn')));
      await tester.pump();
      expect(sent, ['hello $kind']);
    });
  }

  testWidgets('a folder refusal keeps the card and shows the localized message', (
    tester,
  ) async {
    final request = permissionRequest(id: 'perm-missing');
    final notices = <String>[];
    ToastUtils.debugOnShowError = notices.add;
    addTearDown(() => ToastUtils.debugOnShowError = null);
    conversationRepository.respondToSuspendedRequestError = SuspendedAnswerFailure(
      'Execution root directory does not exist.',
      code: SuspendedAnswerFailure.workspaceUnavailable,
    );
    await pumpView(tester, initialMessages: sampleMessages, pending: [request]);

    await sessionMessagesCubit.respondToSuspendedRequest(
      request,
      const SuspendedRequestResponse(allow: true),
    );
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.byKey(const ValueKey('pending_card:perm-missing')), findsOneWidget);
    expect(sessionMessagesCubit.state.pendingSuspendedRequest?.requestId, 'perm-missing');
    expect(sessionMessagesCubit.state.error, SuspendedAnswerFailure.workspaceUnavailable);
    expect(inputCubit.state.error, SuspendedAnswerFailure.workspaceUnavailable);
    expect(notices, [
      "The conversation's folder is missing. Reconnect it, then try again.",
    ]);
    await tester.pump(ToastUtils.defaultDuration);
    await tester.pump(const Duration(milliseconds: 500));
  });

  testWidgets('a card arriving while the composer is focused neither steals focus nor approves on a typed digit', (
    tester,
  ) async {
    await pumpView(tester, initialMessages: sampleMessages);
    final chatField = find.byKey(const Key('chat_input'));
    await tester.tap(chatField);
    await tester.pump();
    await tester.enterText(chatField, 'still typing');
    await tester.pump();
    final chatFocus = FocusManager.instance.primaryFocus;
    expect(chatFocus, isNotNull);

    final request = permissionRequest(id: 'perm-late');
    sessionMessagesCubit.emitState(
      SessionMessagesState(
        activeSessionId: 'session-1',
        messages: sampleMessages,
        nextMessageProviderId: 'p1',
        nextMessageModel: 'm1',
        pendingSuspendedRequest: request,
        pendingSuspendedRequests: [request],
      ),
    );
    await tester.pump();
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.byKey(const ValueKey('pending_card:perm-late')), findsOneWidget);
    expect(FocusManager.instance.primaryFocus, same(chatFocus), reason: 'a new card must not steal focus while typing');
    await tester.sendKeyEvent(LogicalKeyboardKey.digit1);
    await tester.pump();
    expect(conversationRepository.permissionResponses, isEmpty, reason: 'typing 1 in the composer must never approve');
  });

  testWidgets('announces pending cards through a live region', (tester) async {
    final semantics = tester.ensureSemantics();
    await pumpView(
      tester,
      initialMessages: sampleMessages,
      pending: [permissionRequest(id: 'perm-1')],
    );

    final data = tester.getSemantics(find.byKey(const Key('pending_interactive_cards_live_region'))).getSemanticsData();
    expect(data.flagsCollection.isLiveRegion, isTrue);
    expect(data.label, contains('Allow Sanad to run this command?'));
    semantics.dispose();
  });

  testWidgets('renders two cards in request order and closing one updates its row outcome', (tester) async {
    final oldReq = permissionRequest(id: 'perm-old', createdAt: DateTime.utc(2026, 12, 22, 10, 1));
    final newReq = questionRequest(id: 'ask-new', createdAt: DateTime.utc(2026, 12, 22, 10, 2));
    await pumpView(tester, initialMessages: sampleMessages, pending: [oldReq, newReq]);

    final oldTop = tester.getTopLeft(find.byKey(const ValueKey('pending_card:perm-old'))).dy;
    final newTop = tester.getTopLeft(find.byKey(const ValueKey('pending_card:ask-new'))).dy;
    expect(oldTop, lessThan(newTop));
    expect(find.byKey(const Key('tool_waiting_permission_icon')), findsOneWidget);

    // Resolve perm-old and finish its tool row.
    sessionMessagesCubit.emitState(
      SessionMessagesState(
        activeSessionId: 'session-1',
        nextMessageProviderId: 'p1',
        nextMessageModel: 'm1',
        pendingSuspendedRequest: newReq,
        pendingSuspendedRequests: [newReq],
        attentionState: SessionAttentionState(
          sessionId: 'session-1',
          executionSnapshot: SessionExecutionSnapshot.virtualIdle('session-1'),
          runtimeNotice: null,
          pendingSuspendedRequests: [newReq],
        ),
      ),
    );
    messagesController.add([
      sampleMessages.first,
      sampleMessages.last.copyWith(status: EventStatus.done, tool: const {'name': 'shell_execute', 'output': 'ok'}),
    ]);
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(inputCubit.state.effectivePendingSuspendedRequests.map((r) => r.requestId).toList(), ['ask-new']);
    expect(find.byKey(const ValueKey('pending_card:perm-old')), findsNothing);
    expect(find.byKey(const ValueKey('pending_card:ask-new')), findsOneWidget);
    expect(find.byKey(const Key('tool_waiting_permission_icon')), findsNothing);
  });

  testWidgets('a waiting card renders at its own tool call, not at the tail', (tester) async {
    final messages = [
      timelineEvent(id: 'u1', kind: EventKind.userMessage, second: 0, text: 'Start'),
      timelineEvent(id: 't1', kind: EventKind.toolCall, second: 1, toolCallId: 'call-1'),
      timelineEvent(id: 'a1', kind: EventKind.finalAnswer, second: 2, text: 'First answer', status: EventStatus.done),
      timelineEvent(id: 'u2', kind: EventKind.userMessage, second: 3, text: 'Next'),
      timelineEvent(id: 't2', kind: EventKind.toolCall, second: 4, toolCallId: 'call-2'),
      timelineEvent(id: 'a2', kind: EventKind.finalAnswer, second: 5, text: 'Second answer', status: EventStatus.done),
    ];
    await pumpView(
      tester,
      initialMessages: messages,
      pending: [
        permissionRequest(id: 'perm-1', toolCallId: 'call-1'),
        permissionRequest(id: 'perm-2', toolCallId: 'call-2'),
      ],
      size: const Size(1280, 2000),
    );
    await tester.pumpAndSettle();

    final first = find.byKey(const ValueKey('pending_card:perm-1'));
    final second = find.byKey(const ValueKey('pending_card:perm-2'));
    expect(first, findsOneWidget);
    expect(second, findsOneWidget);
    // Each card follows its own call and precedes the next timeline row.
    expect(tester.getTopLeft(first).dy, greaterThanOrEqualTo(tester.getBottomLeft(find.byKey(const ValueKey('t1'))).dy));
    expect(tester.getBottomLeft(first).dy, lessThanOrEqualTo(tester.getTopLeft(find.byKey(const ValueKey('a1'))).dy));
    expect(tester.getTopLeft(second).dy, greaterThanOrEqualTo(tester.getBottomLeft(find.byKey(const ValueKey('t2'))).dy));
    expect(tester.getBottomLeft(second).dy, lessThan(tester.getTopLeft(find.byKey(const ValueKey('a2'))).dy));
  });

  testWidgets('a question card holds the place of its hidden running ask_user row', (tester) async {
    final messages = [
      timelineEvent(id: 'u1', kind: EventKind.userMessage, second: 0, text: 'Start'),
      timelineEvent(
        id: 'ask-event',
        kind: EventKind.toolCall,
        second: 1,
        toolCallId: 'ask-call',
        toolName: 'system_ask_user',
        toolInput: const {
          'questions': [
            {'question': 'Which mode?', 'options': ['Fast', 'Safe']},
          ],
        },
      ),
      timelineEvent(id: 'a1', kind: EventKind.finalAnswer, second: 2, text: 'After', status: EventStatus.done),
    ];
    await pumpView(
      tester,
      initialMessages: messages,
      pending: [questionRequest(id: 'ask-1', toolCallId: 'ask-call')],
      size: const Size(1280, 1600),
    );
    await tester.pumpAndSettle();

    // The running ask row stays hidden; the card is its place in the timeline.
    expect(find.byKey(const ValueKey('ask-event')), findsNothing);
    final card = find.byKey(const ValueKey('pending_card:ask-1'));
    expect(card, findsOneWidget);
    expect(tester.getTopLeft(card).dy, greaterThanOrEqualTo(tester.getBottomLeft(find.byKey(const ValueKey('u1'))).dy));
    expect(tester.getBottomLeft(card).dy, lessThan(tester.getTopLeft(find.byKey(const ValueKey('a1'))).dy));
  });

  testWidgets('a request without its call in the timeline stays in the tail run', (tester) async {
    final messages = [
      timelineEvent(id: 'u1', kind: EventKind.userMessage, second: 0, text: 'Start'),
      timelineEvent(id: 't1', kind: EventKind.toolCall, second: 1, toolCallId: 'call-1'),
      timelineEvent(id: 'a1', kind: EventKind.finalAnswer, second: 2, text: 'End', status: EventStatus.done),
    ];
    await pumpView(
      tester,
      initialMessages: messages,
      pending: [permissionRequest(id: 'perm-orphan', toolCallId: 'call-not-in-window')],
      size: const Size(1280, 1600),
    );
    await tester.pumpAndSettle();

    final card = find.byKey(const ValueKey('pending_card:perm-orphan'));
    expect(card, findsOneWidget);
    expect(tester.getTopLeft(card).dy, greaterThanOrEqualTo(tester.getBottomLeft(find.byKey(const ValueKey('a1'))).dy));
  });

  testWidgets('a reload places the waiting card at the same call again', (tester) async {
    final messages = [
      timelineEvent(id: 'u1', kind: EventKind.userMessage, second: 0, text: 'Start'),
      timelineEvent(id: 't1', kind: EventKind.toolCall, second: 1, toolCallId: 'call-1'),
      timelineEvent(id: 'a1', kind: EventKind.finalAnswer, second: 2, text: 'End', status: EventStatus.done),
    ];
    final pending = [permissionRequest(id: 'perm-reload', toolCallId: 'call-1')];
    await pumpView(tester, initialMessages: messages, pending: pending, size: const Size(1280, 1600));
    await tester.pumpAndSettle();
    final card = find.byKey(const ValueKey('pending_card:perm-reload'));
    expect(card, findsOneWidget);
    expect(tester.getTopLeft(card).dy, greaterThanOrEqualTo(tester.getBottomLeft(find.byKey(const ValueKey('t1'))).dy));
    expect(tester.getBottomLeft(card).dy, lessThan(tester.getTopLeft(find.byKey(const ValueKey('a1'))).dy));

    await tester.pumpWidget(const SizedBox.shrink());
    await pumpView(tester, initialMessages: messages, pending: pending, size: const Size(1280, 1600));
    await tester.pumpAndSettle();
    expect(card, findsOneWidget);
    expect(tester.getTopLeft(card).dy, greaterThanOrEqualTo(tester.getBottomLeft(find.byKey(const ValueKey('t1'))).dy));
    expect(tester.getBottomLeft(card).dy, lessThan(tester.getTopLeft(find.byKey(const ValueKey('a1'))).dy));
  });

  List<CanonicalEvent> longMessages() => [
    for (var i = 0; i < 40; i++)
      CanonicalEvent(
        id: 'm-$i',
        kind: i.isEven ? EventKind.userMessage : EventKind.finalAnswer,
        status: EventStatus.done,
        timestamp: DateTime.utc(2026, 12, 22, 10, i),
        sessionId: 'session-1',
        text: 'Line $i ' * 8,
      ),
  ];

  List<CanonicalEvent> veryLongMessages() => [
    for (var i = 0; i < 240; i++)
      CanonicalEvent(
        id: 'lm-$i',
        kind: i.isEven ? EventKind.userMessage : EventKind.finalAnswer,
        status: EventStatus.done,
        timestamp: DateTime.utc(2026, 12, 22, 10, 0, i),
        sessionId: 'session-1',
        text: i < 20 ? 'Short $i' : 'Paragraph $i ' * 30,
      ),
  ];

  testWidgets('a reveal after a waiting card arrives at the unbuilt end of a long timeline mounts and shows it', (
    tester,
  ) async {
    final reveal = PendingCardRevealController();
    addTearDown(reveal.dispose);
    await pumpView(
      tester,
      initialMessages: veryLongMessages(),
      size: const Size(800, 600),
      pendingCardReveal: reveal,
    );
    await tester.pumpAndSettle();
    final scroll = tester.widget<CustomScrollView>(find.byKey(const Key('conversation_timeline_scroll'))).controller!;
    scroll.jumpTo(scroll.position.minScrollExtent);
    await tester.pumpAndSettle();
    final req = permissionRequest(id: 'perm-late');
    await tester.runAsync(() async {
      final shown = inputCubit.stream.firstWhere((s) => s.effectivePendingSuspendedRequests.isNotEmpty);
      sessionMessagesCubit.emitState(
        SessionMessagesState(
          activeSessionId: 'session-1',
          messages: veryLongMessages(),
          nextMessageProviderId: 'p1',
          nextMessageModel: 'm1',
          pendingSuspendedRequest: req,
          pendingSuspendedRequests: [req],
        ),
      );
      await shown;
    });
    await tester.pumpAndSettle();
    final card = find.byKey(const ValueKey('pending_card:perm-late'));
    expect(card, findsNothing, reason: 'the late waiting card is not built while reading far above');

    reveal.reveal('session-1', 'perm-late');
    await tester.pumpAndSettle();

    expect(card, findsOneWidget);
    final rect = tester.getRect(card);
    final composerTop = tester.getTopLeft(find.byKey(const Key('chat_input'))).dy;
    expect(rect.top, greaterThanOrEqualTo(0));
    expect(rect.bottom, lessThanOrEqualTo(composerTop));
    expect(scroll.offset, moreOrLessEquals(scroll.position.maxScrollExtent, epsilon: 1));
  });

  for (final (name, locale, size) in [
    ('wide LTR', const Locale('en'), const Size(1280, 800)),
    ('wide RTL', const Locale('ar'), const Size(1280, 800)),
    ('narrow LTR', const Locale('en'), const Size(390, 844)),
    ('narrow RTL', const Locale('ar'), const Size(390, 844)),
  ]) {
    testWidgets('a reveal in a long timeline ($name) brings the whole waiting card above the composer', (tester) async {
      final reveal = PendingCardRevealController();
      addTearDown(reveal.dispose);
      await pumpView(
        tester,
        locale: locale,
        initialMessages: veryLongMessages(),
        pending: [permissionRequest(id: 'perm-long')],
        size: size,
        pendingCardReveal: reveal,
      );
      await tester.pumpAndSettle();
      final card = find.byKey(const ValueKey('pending_card:perm-long'));
      final scroll = tester.widget<CustomScrollView>(find.byKey(const Key('conversation_timeline_scroll'))).controller!;
      scroll.jumpTo(scroll.position.minScrollExtent);
      await tester.pumpAndSettle();
      expect(card, findsNothing, reason: 'the tail is outside the built range before the reveal');

      reveal.reveal('session-1', 'perm-long');
      await tester.pumpAndSettle();

      expect(card, findsOneWidget);
      final rect = tester.getRect(card);
      final composerTop = tester.getTopLeft(find.byKey(const Key('chat_input'))).dy;
      expect(rect.top, greaterThanOrEqualTo(0));
      expect(rect.bottom, lessThanOrEqualTo(composerTop));
    });
  }

  List<CanonicalEvent> farUpCallMessages() => [
    CanonicalEvent(
      id: 'u-start',
      kind: EventKind.userMessage,
      status: EventStatus.done,
      timestamp: DateTime.utc(2026, 12, 22, 9),
      sessionId: 'session-1',
      text: 'Start',
    ),
    CanonicalEvent(
      id: 'tool-far',
      kind: EventKind.toolCall,
      status: EventStatus.done,
      timestamp: DateTime.utc(2026, 12, 22, 9, 0, 1),
      sessionId: 'session-1',
      toolCallId: 'call-far',
      tool: const {'name': 'shell_execute', 'output': 'ok'},
    ),
    for (var i = 0; i < 160; i++)
      CanonicalEvent(
        id: 'filler-$i',
        kind: i.isEven ? EventKind.userMessage : EventKind.finalAnswer,
        status: EventStatus.done,
        timestamp: DateTime.utc(2026, 12, 22, 9, 1).add(Duration(seconds: i)),
        sessionId: 'session-1',
        text: 'Filler $i ' * 6,
      ),
    CanonicalEvent(
      id: 'u-last',
      kind: EventKind.userMessage,
      status: EventStatus.done,
      timestamp: DateTime.utc(2026, 12, 22, 10),
      sessionId: 'session-1',
      text: 'Last',
    ),
  ];

  testWidgets('a waiting row far above the open anchor mounts its card on reveal', (tester) async {
    final reveal = PendingCardRevealController();
    addTearDown(reveal.dispose);
    await pumpView(
      tester,
      initialMessages: farUpCallMessages(),
      pending: [permissionRequest(id: 'perm-far', toolCallId: 'call-far')],
      size: const Size(800, 600),
      pendingCardReveal: reveal,
    );
    await tester.pumpAndSettle();

    final card = find.byKey(const ValueKey('pending_card:perm-far'));
    final scroll = tester
        .widget<CustomScrollView>(find.byKey(const Key('conversation_timeline_scroll')))
        .controller!;
    scroll.jumpTo(scroll.position.maxScrollExtent);
    await tester.pumpAndSettle();
    expect(card, findsNothing, reason: 'the far-up row is outside the built range');

    reveal.reveal('session-1', 'perm-far');
    await tester.pumpAndSettle();

    expect(card, findsOneWidget);
    final rect = tester.getRect(card);
    final composerTop = tester.getTopLeft(find.byKey(const Key('chat_input'))).dy;
    expect(rect.top, greaterThanOrEqualTo(0));
    expect(rect.bottom, lessThanOrEqualTo(composerTop));
  });

  testWidgets('scrolls away with messages and comes back at the end', (tester) async {
    final many = longMessages();
    await pumpView(
      tester,
      initialMessages: many,
      pending: [permissionRequest(id: 'perm-scroll')],
      size: const Size(800, 600),
    );
    await tester.pumpAndSettle();

    final cardFinder = find.byKey(const ValueKey('pending_card:perm-scroll'));
    final composerTop = tester.getTopLeft(find.byKey(const Key('chat_input'))).dy;
    expect(cardFinder, findsOneWidget);
    expect(tester.getBottomLeft(cardFinder).dy, lessThan(composerTop));

    final controller = tester
        .widget<CustomScrollView>(find.byKey(const Key('conversation_timeline_scroll')))
        .controller!;
    controller.jumpTo(controller.position.minScrollExtent);
    await tester.pumpAndSettle();
    expect(cardFinder, findsNothing);

    controller.jumpTo(controller.position.maxScrollExtent);
    await tester.pumpAndSettle();
    expect(cardFinder, findsOneWidget);
    expect(tester.getBottomLeft(cardFinder).dy, lessThan(composerTop));
  });

  testWidgets('a reveal request scrolls its waiting card into view and highlights it', (tester) async {
    final reveal = PendingCardRevealController();
    addTearDown(reveal.dispose);
    await pumpView(
      tester,
      initialMessages: longMessages(),
      pending: [permissionRequest(id: 'perm-reveal', toolCallId: 'call-reveal')],
      size: const Size(800, 600),
      pendingCardReveal: reveal,
    );
    await tester.pumpAndSettle();

    final cardFinder = find.byKey(const ValueKey('pending_card:perm-reveal'));
    final scroll = tester.widget<CustomScrollView>(find.byKey(const Key('conversation_timeline_scroll'))).controller!;
    scroll.jumpTo(scroll.position.minScrollExtent);
    await tester.pumpAndSettle();
    expect(cardFinder, findsNothing);

    reveal.reveal('session-1', 'perm-reveal');
    await tester.pumpAndSettle();

    expect(cardFinder, findsOneWidget);
    final composerTop = tester.getTopLeft(find.byKey(const Key('chat_input'))).dy;
    expect(tester.getBottomLeft(cardFinder).dy, lessThan(composerTop));
    final decoration = surfaceDecoration(tester, cardFinder);
    final scheme = Theme.of(tester.element(cardFinder)).colorScheme;
    expect((decoration.border! as Border).top.color, scheme.primary);
    // The revealed card keeps its highlight over the shared translucent fill.
    expect(decoration.color!.a, lessThan(1.0));
    expect(decoration.color, ComposerSurface.fill(scheme, highlighted: true));
    expect(decoration.color, isNot(ComposerSurface.fill(scheme)));
  });

  testWidgets('a pending card takes the composer translucent surface without a backdrop filter', (
    tester,
  ) async {
    await pumpView(
      tester,
      initialMessages: sampleMessages,
      pending: [permissionRequest()],
    );
    await tester.pump();

    final card = find.byKey(const ValueKey('pending_card:perm-1'));
    final cardSurface = find.descendant(
      of: card,
      matching: find.byType(ComposerSurface),
    );
    expect(cardSurface, findsOneWidget);
    // A card inside the scrolling timeline never captures a backdrop.
    expect(
      find.descendant(of: cardSurface, matching: find.byType(BackdropFilter)),
      findsNothing,
    );

    final cardFill = surfaceDecoration(tester, card).color!;
    final scheme = Theme.of(tester.element(card)).colorScheme;
    expect(cardFill.a, lessThan(1.0));
    expect(cardFill, ComposerSurface.fill(scheme));

    final composerSurface = find.byKey(const Key('composer_surface'));
    expect(composerSurface, findsOneWidget);
    expect(surfaceDecoration(tester, composerSurface).color, cardFill);
  });

  testWidgets('with the composer blur off the waiting card surface stays solid too', (
    tester,
  ) async {
    final reveal = PendingCardRevealController();
    addTearDown(reveal.dispose);
    await pumpView(
      tester,
      initialMessages: sampleMessages,
      pending: [permissionRequest(id: 'perm-solid')],
      pendingCardReveal: reveal,
      showComposerBlur: false,
    );
    await tester.pump();

    final card = find.byKey(const ValueKey('pending_card:perm-solid'));
    final composerSurface = find.byKey(const Key('composer_surface'));
    final scheme = Theme.of(tester.element(card)).colorScheme;
    expect(surfaceDecoration(tester, composerSurface).color, scheme.surface);
    expect(surfaceDecoration(tester, card).color, scheme.surface);
    expect(surfaceDecoration(tester, card).color!.a, 1.0);

    // A revealed card keeps its highlight and stays solid with the composer.
    reveal.reveal('session-1', 'perm-solid');
    await tester.pumpAndSettle();
    final highlighted = surfaceDecoration(tester, card);
    final composited = Color.alphaBlend(
      scheme.primary.withValues(alpha: ComposerSurface.highlightAlpha),
      scheme.surface,
    );
    expect(highlighted.color, composited);
    expect(highlighted.color!.a, 1.0);
    expect((highlighted.border! as Border).top.color, scheme.primary);
  });

  testWidgets('a reveal requested while the tail is unmounted reaches exactly its card', (tester) async {
    final reveal = PendingCardRevealController();
    addTearDown(reveal.dispose);
    await pumpView(
      tester,
      initialMessages: longMessages(),
      pending: [
        for (var i = 1; i <= 6; i++) permissionRequest(id: 'perm-$i', toolCallId: 'call-$i'),
      ],
      size: const Size(800, 600),
      pendingCardReveal: reveal,
    );
    await tester.pumpAndSettle();

    final scroll = tester.widget<CustomScrollView>(find.byKey(const Key('conversation_timeline_scroll'))).controller!;
    scroll.jumpTo(scroll.position.minScrollExtent);
    await tester.pumpAndSettle();

    // The tail is unmounted and the intent names an early card of a tail taller
    // than the viewport, so only that card's own reveal brings it back.
    final target = find.byKey(const ValueKey('pending_card:perm-2'));
    expect(target, findsNothing);

    reveal.reveal('session-1', 'perm-2');
    await tester.pumpAndSettle();

    expect(target, findsOneWidget);
    final composerTop = tester.getTopLeft(find.byKey(const Key('chat_input'))).dy;
    // The intent survived the unmounted tail and revealed this card, not the
    // list end: its head is on screen and above the composer.
    expect(tester.getTopLeft(target).dy, greaterThanOrEqualTo(0));
    expect(tester.getTopLeft(target).dy, lessThan(composerTop));
    final scheme = Theme.of(tester.element(target)).colorScheme;
    final targetDecoration = surfaceDecoration(tester, target);
    expect((targetDecoration.border! as Border).top.color, scheme.primary);
  });

  testWidgets('a reveal fits a shorter card completely above the composer and aligns a taller card to its top', (
    tester,
  ) async {
    final reveal = PendingCardRevealController();
    addTearDown(reveal.dispose);
    await pumpView(
      tester,
      initialMessages: longMessages(),
      pending: [
        secretRequest(id: 'sec-fit', fieldCount: 2),
        secretRequest(id: 'sec-tall', fieldCount: 8),
      ],
      size: const Size(800, 600),
      pendingCardReveal: reveal,
    );
    await tester.pumpAndSettle();

    final scroll = tester.widget<CustomScrollView>(find.byKey(const Key('conversation_timeline_scroll'))).controller!;
    scroll.jumpTo(scroll.position.minScrollExtent);
    await tester.pumpAndSettle();

    // Shorter card: entire card fits between top inset (48) and composer top.
    final fitCard = find.byKey(const ValueKey('pending_card:sec-fit'));
    reveal.reveal('session-1', 'sec-fit');
    await tester.pumpAndSettle();
    final composerTop = tester.getTopLeft(find.byKey(const Key('chat_input'))).dy;
    final fitRect = tester.getRect(fitCard);
    expect(fitRect.top, greaterThanOrEqualTo(47.5));
    expect(fitRect.bottom, lessThanOrEqualTo(composerTop + 0.5));

    // Taller card: height exceeds visible band, so its top aligns to visibleTop (48).
    final tallCard = find.byKey(const ValueKey('pending_card:sec-tall'));
    reveal.reveal('session-1', 'sec-tall');
    await tester.pumpAndSettle();
    final tallRect = tester.getRect(tallCard);
    expect(tallRect.height, greaterThan(composerTop - 48));
    expect(tallRect.top, closeTo(48, 2));
  });

  testWidgets('an explicit card reveal takes scroll ownership during active streaming', (tester) async {
    Future<void> settleFrames() async {
      for (var i = 0; i < 60; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
    }

    final reveal = PendingCardRevealController();
    addTearDown(reveal.dispose);
    final base = longMessages();
    final text = StreamTextAccumulator()..append('Streaming chunk 1');
    final running = CanonicalEvent(
      id: 'ans-run',
      kind: EventKind.finalAnswer,
      status: EventStatus.running,
      timestamp: DateTime.utc(2026, 12, 22, 11),
      sessionId: 'session-1',
    ).copyWith(textView: text.view);
    await pumpView(
      tester,
      initialMessages: [...base, running],
      pending: [
        for (var i = 1; i <= 6; i++) permissionRequest(id: 'perm-$i', toolCallId: 'call-$i'),
      ],
      followLatestOnOpen: true,
      activityEligible: true,
      size: const Size(800, 600),
      pendingCardReveal: reveal,
    );
    await settleFrames();
    final controller = tester
        .widget<CustomScrollView>(find.byKey(const Key('conversation_timeline_scroll')))
        .controller!;
    // Streaming is actively following the tail before the reveal.
    expect(controller.offset, moreOrLessEquals(controller.position.maxScrollExtent, epsilon: 2));

    reveal.reveal('session-1', 'perm-2');
    await tester.pumpAndSettle();
    final card = find.byKey(const ValueKey('pending_card:perm-2'));
    expect(card, findsOneWidget);
    final revealedOffset = controller.offset;
    expect(revealedOffset, lessThan(controller.position.maxScrollExtent - 10));

    // Growth above the revealed card must not pull it back to the tail.
    text.append('\nStreaming chunk 2\nStreaming chunk 3');
    messagesController.add([...base, running.copyWith(textView: text.view)]);
    await settleFrames();
    expect(controller.offset, closeTo(revealedOffset, 1.0));
    expect(tester.getTopLeft(card).dy, greaterThanOrEqualTo(47.5));

    // Follow returns exactly as after a user scroll: on returning to the tail.
    await tester.drag(find.byKey(const Key('chat_messages_list')), const Offset(0, -3000));
    await tester.pumpAndSettle();
    text.append('\nStreaming chunk 4');
    messagesController.add([...base, running.copyWith(textView: text.view)]);
    await settleFrames();
    expect(controller.offset, moreOrLessEquals(controller.position.maxScrollExtent, epsilon: 2));
  });

  testWidgets('keeps an unfocused secret draft while scrolling and discards it on resolution', (tester) async {
    final many = longMessages();
    await pumpView(tester, initialMessages: many, pending: [secretRequest()]);
    await tester.pumpAndSettle();

    final input = find.byKey(const Key('secret_input_TOKEN_0'));
    await tester.enterText(input, 'widget-test draft');
    await tester.tap(find.byKey(const Key('chat_input')));
    await tester.pumpAndSettle();

    final controller = tester
        .widget<CustomScrollView>(find.byKey(const Key('conversation_timeline_scroll')))
        .controller!;
    controller.jumpTo(controller.position.minScrollExtent);
    await tester.pumpAndSettle();
    expect(input, findsNothing);

    controller.jumpTo(controller.position.maxScrollExtent);
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(input).controller!.text, 'widget-test draft');

    messagesController.add([
      ...many,
      many.first.copyWith(id: 'appended', timestamp: DateTime.utc(2026, 12, 22, 11)),
    ]);
    await tester.pumpAndSettle();
    controller.jumpTo(controller.position.maxScrollExtent);
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(input).controller!.text, 'widget-test draft');

    final card = tester.state(find.byType(SecretRequestCard));
    controller.jumpTo(controller.position.minScrollExtent);
    await tester.pumpAndSettle();
    await tester.runAsync(() async {
      final resolved = inputCubit.stream.firstWhere((s) => s.effectivePendingSuspendedRequests.isEmpty);
      sessionMessagesCubit.emitState(sessionMessagesCubit.state.copyWith(clearPendingSuspendedRequest: true));
      await resolved;
    });
    await tester.pumpAndSettle();
    expect(card.mounted, isFalse);
  });

  testWidgets('opens a conversation with a waiting card showing it', (tester) async {
    await pumpView(
      tester,
      initialMessages: longMessages(),
      pending: [permissionRequest(id: 'perm-open')],
      followLatestOnOpen: false,
      size: const Size(800, 600),
    );
    await tester.pumpAndSettle();

    final cardFinder = find.byKey(const ValueKey('pending_card:perm-open'));
    expect(cardFinder, findsOneWidget);
    expect(tester.getBottomLeft(cardFinder).dy, lessThan(tester.getTopLeft(find.byKey(const Key('chat_input'))).dy));
  });

  testWidgets('opens an empty conversation with a waiting card', (tester) async {
    await pumpView(tester, initialMessages: [], pending: [permissionRequest()]);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('permission_option_once')).hitTestable(), findsOneWidget);
  });

  testWidgets('stays last after a newer message arrives', (tester) async {
    await pumpView(
      tester,
      initialMessages: sampleMessages,
      pending: [permissionRequest(id: 'perm-last')],
    );
    messagesController.add([
      ...sampleMessages,
      CanonicalEvent(
        id: 'u-newer',
        kind: EventKind.userMessage,
        status: EventStatus.done,
        timestamp: DateTime.utc(2026, 12, 22, 10, 5),
        sessionId: 'session-1',
        text: 'Message sent while waiting',
      ),
    ]);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    final newerBottom = tester.getBottomLeft(find.text('Message sent while waiting')).dy;
    final cardTop = tester.getTopLeft(find.byKey(const ValueKey('pending_card:perm-last'))).dy;
    expect(newerBottom, lessThan(cardTop));
  });

  testWidgets('follows a new card only when at the end and never jumps when scrolled up', (tester) async {
    final many = longMessages();
    await pumpView(
      tester,
      initialMessages: many,
      followLatestOnOpen: true,
      size: const Size(800, 600),
    );
    await tester.pumpAndSettle();

    final controller = tester
        .widget<CustomScrollView>(find.byKey(const Key('conversation_timeline_scroll')))
        .controller!;
    final req1 = permissionRequest(id: 'perm-follow');
    sessionMessagesCubit.emitState(
      SessionMessagesState(
        activeSessionId: 'session-1',
        messages: many,
        nextMessageProviderId: 'p1',
        nextMessageModel: 'm1',
        pendingSuspendedRequest: req1,
        pendingSuspendedRequests: [req1],
      ),
    );
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pumpAndSettle();

    final cardFinder = find.byKey(const ValueKey('pending_card:perm-follow'));
    expect(cardFinder, findsOneWidget);
    final composerTop = tester.getTopLeft(find.byKey(const Key('chat_input'))).dy;
    expect(tester.getBottomLeft(cardFinder).dy, lessThan(composerTop));

    // Real manual scroll up and emit a second card: offset must not jump.
    await tester.drag(find.byKey(const Key('chat_messages_list')), const Offset(0, 300));
    await tester.pumpAndSettle();
    final scrolledOffset = controller.offset;

    final req2 = questionRequest(id: 'ask-nojump');
    sessionMessagesCubit.emitState(
      SessionMessagesState(
        activeSessionId: 'session-1',
        messages: many,
        nextMessageProviderId: 'p1',
        nextMessageModel: 'm1',
        pendingSuspendedRequest: req1,
        pendingSuspendedRequests: [req1, req2],
      ),
    );
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pumpAndSettle();
    expect(controller.offset, closeTo(scrolledOffset, 0.5));
  });

  testWidgets('tall card scrolls inside the conversation on a phone without an inner scroll', (tester) async {
    final tallSecret = secretRequest(id: 'sec-tall', fieldCount: 6);
    await pumpView(
      tester,
      initialMessages: longMessages(),
      pending: [
        tallSecret,
        permissionRequest(id: 'perm-2'),
      ],
      size: const Size(390, 320),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.byKey(const Key('pending_interactive_cards_scroll')), findsNothing);
    expect(find.byKey(const Key('chat_input')), findsOneWidget);
    final composerRect = tester.getRect(find.byKey(const Key('chat_input')));
    expect(composerRect.bottom, lessThanOrEqualTo(320));
    final scroll = find.byKey(const Key('conversation_timeline_scroll'));
    final controller = tester.widget<CustomScrollView>(scroll).controller!;
    final reason = find.byKey(const Key('secret_request_reason'));
    final save = find.byKey(const Key('secret_request_save_btn'));
    controller.jumpTo(controller.position.maxScrollExtent);
    await tester.pumpAndSettle();
    await tester.ensureVisible(reason);
    await tester.pumpAndSettle();
    expect(reason.hitTestable(), findsOneWidget);
    await tester.ensureVisible(save);
    await tester.pumpAndSettle();
    expect(save.hitTestable(), findsOneWidget);
  });

  testWidgets('renders waiting cards and composer in Arabic RTL without overflow', (tester) async {
    await pumpView(
      tester,
      locale: const Locale('ar'),
      size: const Size(390, 844),
      initialMessages: sampleMessages,
      pending: [permissionRequest(), questionRequest(), secretRequest()],
    );
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(find.byKey(const Key('chat_input')), findsOneWidget);
    expect(find.byKey(const ValueKey('pending_card:perm-1')), findsOneWidget);
    expect(find.byKey(const ValueKey('pending_card:ask-1')), findsOneWidget);
    expect(find.byKey(const ValueKey('pending_card:sec-1')), findsOneWidget);
  });

  testWidgets('follows running answer, Deny expansion, and resolution at tail, never jumps while scrolled up', (
    tester,
  ) async {
    Future<void> settleFrames() async {
      for (var i = 0; i < 60; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
    }

    final base = longMessages();
    final text = StreamTextAccumulator()..append('Streaming chunk 1');
    final running = CanonicalEvent(
      id: 'ans-run',
      kind: EventKind.finalAnswer,
      status: EventStatus.running,
      timestamp: DateTime.utc(2026, 12, 22, 11),
      sessionId: 'session-1',
    ).copyWith(textView: text.view);
    final req = permissionRequest(id: 'perm-grow');
    await pumpView(
      tester,
      initialMessages: [...base, running],
      pending: [req],
      followLatestOnOpen: true,
      activityEligible: true,
      size: const Size(800, 600),
    );
    await settleFrames();
    final controller = tester
        .widget<CustomScrollView>(find.byKey(const Key('conversation_timeline_scroll')))
        .controller!;
    final composerTop = tester.getTopLeft(find.byKey(const Key('chat_input'))).dy;

    text.append('\nStreaming chunk 2\nStreaming chunk 3');
    messagesController.add([...base, running.copyWith(textView: text.view)]);
    await settleFrames();
    expect(tester.getBottomLeft(find.byKey(const ValueKey('pending_card:perm-grow'))).dy, lessThan(composerTop));

    await tester.tap(find.byKey(const ValueKey('permission_option_deny')));
    await settleFrames();
    expect(find.byKey(const ValueKey('permission_deny_comment_input')), findsOneWidget);
    expect(tester.getBottomLeft(find.byKey(const ValueKey('pending_card:perm-grow'))).dy, lessThan(composerTop));
    expect(controller.offset, moreOrLessEquals(controller.position.maxScrollExtent, epsilon: 2));

    await tester.runAsync(() async {
      final done = inputCubit.stream.firstWhere((s) => s.effectivePendingSuspendedRequests.isEmpty);
      sessionMessagesCubit.emitState(sessionMessagesCubit.state.copyWith(clearPendingSuspendedRequest: true));
      await done;
    });
    await settleFrames();
    expect(find.byKey(const ValueKey('pending_card:perm-grow')), findsNothing);
    expect(controller.offset, moreOrLessEquals(controller.position.maxScrollExtent, epsilon: 2));

    // Repeat while reading higher up: offset must not move.
    final req2 = permissionRequest(id: 'perm-above');
    await tester.runAsync(() async {
      final shown = inputCubit.stream.firstWhere((s) => s.effectivePendingSuspendedRequests.isNotEmpty);
      sessionMessagesCubit.emitState(
        sessionMessagesCubit.state.copyWith(pendingSuspendedRequest: req2, pendingSuspendedRequests: [req2]),
      );
      await shown;
    });
    await settleFrames();
    await tester.drag(find.byKey(const Key('chat_messages_list')), const Offset(0, 320));
    await settleFrames();
    final readOffset = controller.offset;

    text.append('\nStreaming chunk 4');
    messagesController.add([...base, running.copyWith(textView: text.view)]);
    await settleFrames();
    await tester.runAsync(() async {
      final cleared = inputCubit.stream.firstWhere((s) => s.effectivePendingSuspendedRequests.isEmpty);
      sessionMessagesCubit.emitState(sessionMessagesCubit.state.copyWith(clearPendingSuspendedRequest: true));
      await cleared;
    });
    await settleFrames();
    expect(controller.offset, closeTo(readOffset, 1.0));
  });

  testWidgets('waiting card wins over saved older anchor without overwriting it, including on a waiting fork', (
    tester,
  ) async {
    final reported = <String>[];
    await pumpView(
      tester,
      initialMessages: longMessages(),
      pending: [permissionRequest(id: 'perm-anchor')],
      initialViewportAnchorEventId: 'm-0',
      followLatestOnOpen: false,
      onViewportAnchorChanged: reported.add,
      size: const Size(800, 600),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('pending_card:perm-anchor')), findsOneWidget);
    expect(find.textContaining('Line 0 '), findsNothing);
    expect(reported, isEmpty);

    reported.clear();
    final forkMsgs = [
      ...longMessages(),
      CanonicalEvent(
        id: 'fork-1',
        kind: EventKind.informational,
        status: EventStatus.done,
        timestamp: DateTime.utc(2026, 12, 22, 11, 5),
        sessionId: 'session-fork',
        text: 'Forked here',
        metadata: const {'informational_kind': 'session_fork'},
      ),
    ];
    await pumpView(
      tester,
      sessionId: 'session-fork',
      initialMessages: forkMsgs,
      pending: [permissionRequest(id: 'perm-fork', sessionId: 'session-fork')],
      initialViewportAnchorEventId: 'm-0',
      followLatestOnOpen: false,
      onViewportAnchorChanged: reported.add,
      size: const Size(800, 600),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('pending_card:perm-fork')), findsOneWidget);
    expect(reported, isEmpty);
  });

  testWidgets('waiting cards skip anchor restore until reopen without blocking older history', (tester) async {
    const anchorId = 'history:session-1:1:user_message:0';
    final recent = longMessages();
    final requested = <String>[];
    var olderPages = 0;
    await pumpView(
      tester,
      initialMessages: recent,
      pending: [permissionRequest()],
      initialViewportAnchorEventId: anchorId,
      onLoadAnchoredHistory: (id) async => requested.add(id),
      onLoadOlderHistory: () async => olderPages++,
    );
    await tester.pumpAndSettle();
    expect(requested, isEmpty);
    expect(olderPages, 0);

    final scroll = find.byKey(const Key('conversation_timeline_scroll'));
    final controller = tester.widget<CustomScrollView>(scroll).controller!;
    controller.jumpTo(controller.position.minScrollExtent);
    await tester.pumpAndSettle();
    await tester.drag(scroll, const Offset(0, 300));
    await tester.pumpAndSettle();
    expect(olderPages, greaterThan(0));
    expect(requested, isEmpty);

    await tester.runAsync(() async {
      final resolved = inputCubit.stream.firstWhere((s) => s.effectivePendingSuspendedRequests.isEmpty);
      sessionMessagesCubit.emitState(sessionMessagesCubit.state.copyWith(clearPendingSuspendedRequest: true));
      await resolved;
    });
    await tester.pumpAndSettle();
    final updated = [
      ...recent,
      sampleMessages.last.copyWith(timestamp: DateTime.utc(2026, 12, 22, 11), status: EventStatus.done),
    ];
    messagesController.add(updated);
    await tester.pumpAndSettle();
    expect(requested, isEmpty, reason: 'answering does not replace the currently displayed history window');

    await tester.pumpWidget(const SizedBox.shrink());
    await pumpView(
      tester,
      initialMessages: updated,
      initialViewportAnchorEventId: anchorId,
      onLoadAnchoredHistory: (id) async => requested.add(id),
    );
    expect(requested, [anchorId]);
  });

  testWidgets('switching A to B with reused requestId never shows A card or draft in B', (tester) async {
    final reqA = secretRequest(id: 'shared-req', sessionId: 'session-a');
    final reqB = secretRequest(id: 'shared-req', sessionId: 'session-b');
    final msgsA = [
      CanonicalEvent(
        id: 'a1',
        kind: EventKind.userMessage,
        status: EventStatus.done,
        timestamp: DateTime.utc(2026, 12, 22, 10),
        sessionId: 'session-a',
        text: 'A',
      ),
    ];
    final msgsB = [
      CanonicalEvent(
        id: 'b1',
        kind: EventKind.userMessage,
        status: EventStatus.done,
        timestamp: DateTime.utc(2026, 12, 22, 10),
        sessionId: 'session-b',
        text: 'B',
      ),
    ];
    await pumpView(tester, sessionId: 'session-a', initialMessages: msgsA, pending: [reqA]);
    await tester.pumpAndSettle();
    final fieldA = find.byKey(const Key('secret_input_TOKEN_0'));
    await tester.enterText(fieldA, 'secret-from-a');
    await tester.pump();
    expect(tester.widget<TextField>(fieldA).controller!.text, 'secret-from-a');

    // Switch view to B BEFORE inputCubit drops A's request: zero frame of A card or draft.
    await pumpTestApp(
      tester,
      agentCubit: agentCubit,
      sessionCubit: sessionCubit,
      sessionMessagesCubit: sessionMessagesCubit,
      conversationInputCubit: inputCubit,
      capabilities: capabilities,
      child: BrainActivityView(
        sessionId: 'session-b',
        visualState: ConversationVisualState.activeSession,
        messagesStream: messagesController.stream,
        initialMessages: msgsB,
        onSendMessage: (_, {intent = MessageDeliveryIntent.auto, sendStamp}) {},
      ),
    );
    await tester.pump();
    expect(find.byKey(const ValueKey('pending_card:shared-req')), findsNothing);
    expect(find.text('secret-from-a'), findsNothing);

    // Emit B's request with the SAME requestId: fresh empty field.
    await tester.runAsync(() async {
      final ready = inputCubit.stream.firstWhere(
        (s) => s.effectivePendingSuspendedRequests.singleOrNull?.sessionId == 'session-b',
      );
      sessionMessagesCubit.emitState(
        SessionMessagesState(
          activeSessionId: 'session-b',
          messages: msgsB,
          nextMessageProviderId: 'p1',
          nextMessageModel: 'm1',
          pendingSuspendedRequest: reqB,
          pendingSuspendedRequests: [reqB],
        ),
      );
      await ready;
    });
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('pending_card:shared-req')), findsOneWidget);
    expect(tester.widget<TextField>(find.byKey(const Key('secret_input_TOKEN_0'))).controller!.text, isEmpty);
  });

  testWidgets('permission card survives sibling tool_result and foreign cloud event until resolved', (tester) async {
    final gateway = SocketConversationCommandGateway(config: agent, controller: socket);
    final store = DeviceConversationStore()..activateSession('session-1');
    final handler = ConversationEventHandler(
      device: agent,
      gateway: gateway,
      conversationStore: store,
      mapper: UnifiedDeviceMapper(),
    );
    final msgSub = store.messages.listen((msgs) {
      messagesController.add(msgs);
      final attention = store.attentionStateFor('session-1');
      sessionMessagesCubit.emitState(
        SessionMessagesState(
          activeSessionId: 'session-1',
          messages: msgs,
          nextMessageProviderId: 'p1',
          nextMessageModel: 'm1',
          pendingSuspendedRequest: attention.pendingSuspendedRequest,
          pendingSuspendedRequests: attention.pendingSuspendedRequests,
          attentionState: attention,
        ),
      );
    });
    final attSub = store.attentionStates.listen((states) {
      final attention = states['session-1'];
      if (attention == null) return;
      sessionMessagesCubit.emitState(
        SessionMessagesState(
          activeSessionId: 'session-1',
          messages: store.currentMessages,
          nextMessageProviderId: 'p1',
          nextMessageModel: 'm1',
          pendingSuspendedRequest: attention.pendingSuspendedRequest,
          pendingSuspendedRequests: attention.pendingSuspendedRequests,
          attentionState: attention,
        ),
      );
    });
    addTearDown(() async {
      await attSub.cancel();
      await msgSub.cancel();
      handler.dispose();
      gateway.dispose();
      store.dispose();
    });

    await pumpView(tester, initialMessages: const []);

    socket.eventRouter.routeEvent({
      'device_id': agent.id,
      'event': 'user_message',
      'payload': {'content': 'read workspace file and /etc/hosts', 'session_id': 'session-1', 'status': 'done'},
    });
    socket.eventRouter.routeEvent({
      'device_id': agent.id,
      'event': 'tool_use',
      'payload': {
        'tool': 'read_file',
        'input': '{"path":"rp-test/fixtures/text.txt"}',
        'status': 'running',
        'session_id': 'session-1',
        'run_id': 'run-hosts',
        'model_step_id': 'step-1',
        'tool_call_id': 'call-text',
      },
    });
    socket.eventRouter.routeEvent({
      'device_id': agent.id,
      'event': 'tool_use',
      'payload': {
        'tool': 'read_file',
        'input': '{"path":"/etc/hosts"}',
        'status': 'running',
        'session_id': 'session-1',
        'run_id': 'run-hosts',
        'model_step_id': 'step-1',
        'tool_call_id': 'call-hosts',
      },
    });
    // Local 10-field envelope.
    socket.eventRouter.routeEvent({
      'message_type': 'event',
      'type': 'device_event',
      'device_id': agent.id,
      'hardware_id': agent.id,
      'event': 'tool_permission_request',
      'session_id': 'session-1',
      'request_id': 'permission-hosts-1',
      'event_id': 'evt-perm-hosts-1',
      'delivery': {'scope': 'platform_family', 'target': 'sanad_client'},
      'payload': {
        'request_id': 'permission-hosts-1',
        'session_id': 'session-1',
        'tool_name': 'read_file',
        'permission_class': 'filesystem_read',
        'scope': 'once',
        'workspace_id': 'ws-1',
        'workspace_name': 'corpus-sandbox',
        'workspace_path': '/repo',
        'tool_input': {'path': '/etc/hosts'},
        'tool': {'name': 'read_file'},
      },
    });
    // Cloud copy (9 fields) of another Agent's event.
    socket.eventRouter.routeEvent({
      'message_type': 'event',
      'type': 'device_event',
      'device_id': 'other-agent',
      'event': 'tool_result',
      'session_id': 'other-session',
      'event_id': 'evt-cloud-other-1',
      'delivery': {'scope': 'platform_family', 'target': 'sanad_client'},
      'created_at': '2026-12-23T03:09:09Z',
      'payload': {
        'tool': 'read_file',
        'output': 'ok',
        'status': 'done',
        'session_id': 'other-session',
        'tool_call_id': 'call-other',
      },
    });
    // Sibling tool_result (no request_id, as AgentToCanonical.translate emits).
    socket.eventRouter.routeEvent({
      'device_id': agent.id,
      'event': 'tool_result',
      'payload': {
        'tool': 'read_file',
        'output': 'hello',
        'isError': false,
        'status': 'done',
        'session_id': 'session-1',
        'run_id': 'run-hosts',
        'model_step_id': 'step-1',
        'tool_call_id': 'call-text',
      },
    });
    await tester.runAsync(() async {
      await Future<void>.delayed(Duration.zero);
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(
      store.attentionStateFor('session-1').pendingSuspendedRequests.map((r) => r.requestId).toList(),
      ['permission-hosts-1'],
    );
    expect(
      inputCubit.state.effectivePendingSuspendedRequests.map((r) => r.requestId).toList(),
      ['permission-hosts-1'],
    );
    expect(find.byKey(const ValueKey('pending_card:permission-hosts-1')), findsOneWidget);

    socket.eventRouter.routeEvent({
      'device_id': agent.id,
      'event': 'tool_permission_resolved',
      'request_id': 'permission-hosts-1',
      'payload': {
        'session_id': 'session-1',
        'request_id': 'permission-hosts-1',
        'outcome': 'cancelled',
      },
    });
    await tester.runAsync(() async {
      await Future<void>.delayed(Duration.zero);
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.byKey(const ValueKey('pending_card:permission-hosts-1')), findsNothing);
  });
  testWidgets('review probe: late call preserves an unfocused secret draft', (tester) async {
    final user = timelineEvent(id: 'user', kind: EventKind.userMessage, second: 0, text: 'Do it');
    final call = timelineEvent(id: 'late', kind: EventKind.toolCall, second: 1, toolCallId: 'late-call', toolName: 'system_request_secret');
    final after = timelineEvent(id: 'after', kind: EventKind.finalAnswer, second: 2, text: 'Following', status: EventStatus.done);
    await pumpView(tester, initialMessages: [user, after], pending: [secretRequest(toolCallId: 'late-call')], size: const Size(1280, 1600));
    await tester.pumpAndSettle();
    final input = find.byKey(const Key('secret_input_TOKEN_0'));
    await tester.enterText(input, 'synthetic draft');
    await tester.tap(find.byKey(const Key('chat_input')));
    await tester.pumpAndSettle();
    messagesController.add([user, call, after]);
    await tester.pumpAndSettle();
    expect(input, findsOneWidget);
    expect(tester.widget<TextField>(input).controller!.text, 'synthetic draft');
  });

  testWidgets('review probe: resolving one card preserves its sibling draft', (tester) async {
    final user = timelineEvent(id: 'user', kind: EventKind.userMessage, second: 0, text: 'Do it');
    final call = timelineEvent(id: 'tool', kind: EventKind.toolCall, second: 1, toolCallId: 'call');
    final first = permissionRequest(toolCallId: 'call', createdAt: DateTime.utc(2026, 12, 22));
    final second = secretRequest(toolCallId: 'call', createdAt: DateTime.utc(2026, 12, 23));
    await pumpView(tester, initialMessages: [user, call], pending: [first, second], size: const Size(1280, 1600));
    await tester.pumpAndSettle();
    final input = find.byKey(const Key('secret_input_TOKEN_0'));
    await tester.enterText(input, 'synthetic draft');
    await tester.tap(find.byKey(const Key('chat_input')));
    await tester.pumpAndSettle();
    await tester.runAsync(() async {
      final done = inputCubit.stream.firstWhere((s) => s.effectivePendingSuspendedRequests.length == 1);
      sessionMessagesCubit.emitState(sessionMessagesCubit.state.copyWith(pendingSuspendedRequest: second, pendingSuspendedRequests: [second]));
      await done;
    });
    await tester.pumpAndSettle();
    expect(input, findsOneWidget);
    expect(tester.widget<TextField>(input).controller!.text, 'synthetic draft');
  });

  testWidgets('review probe: resolving an inline card keeps the visible message still', (tester) async {
    final many = longMessages();
    final call = timelineEvent(id: 'inline-tool', kind: EventKind.toolCall, second: 30, minute: 33, toolCallId: 'call');
    final messages = [...many.take(34), call, ...many.skip(34)];
    await pumpView(tester, initialMessages: messages, pending: [permissionRequest(toolCallId: 'call')], size: const Size(1000, 850));
    await tester.pumpAndSettle();
    final controller = tester.widget<CustomScrollView>(find.byKey(const Key('conversation_timeline_scroll'))).controller!;
    await tester.drag(find.byKey(const Key('chat_messages_list')), const Offset(0, 610));
    await tester.pumpAndSettle();
    final target = find.byKey(ValueKey(many[32].id));
    final before = tester.getTopLeft(target).dy;
    expect(find.byKey(const ValueKey('pending_card:perm-1')), findsOneWidget);
    await tester.runAsync(() async {
      final done = inputCubit.stream.firstWhere((s) => s.effectivePendingSuspendedRequests.isEmpty);
      sessionMessagesCubit.emitState(sessionMessagesCubit.state.copyWith(clearPendingSuspendedRequest: true));
      await done;
    });
    await tester.pumpAndSettle();
    expect(controller.hasClients, isTrue);
    expect(tester.getTopLeft(target).dy, closeTo(before, 1));
  });

  testWidgets('review extra: opening with two waiting runs does not hide the timeline', (tester) async {
    final user = timelineEvent(id: 'user', kind: EventKind.userMessage, second: 0, text: 'Do it');
    final a = timelineEvent(id: 'first-call', kind: EventKind.toolCall, second: 1, toolCallId: 'call-a', toolName: 'system_request_secret');
    final b = timelineEvent(id: 'second-call', kind: EventKind.toolCall, second: 2, toolCallId: 'call-b');
    await pumpView(tester, initialMessages: [user, a, b], pending: [secretRequest(toolCallId: 'call-a', fieldCount: 12), permissionRequest(toolCallId: 'call-b')], size: const Size(800, 600));
    await tester.pumpAndSettle();
    final opacity = find.ancestor(of: find.byKey(const Key('conversation_timeline_scroll')), matching: find.byType(Opacity));
    expect(tester.widget<Opacity>(opacity.first).opacity, 1.0);
  });

  testWidgets('review extra: previously queued reveal applies on mount', (tester) async {
    final reveal = PendingCardRevealController()..reveal('session-1', 'perm-1');
    addTearDown(reveal.dispose);
    await pumpView(tester, initialMessages: longMessages(), pending: [permissionRequest()], pendingCardReveal: reveal);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('pending_card:perm-1')), findsOneWidget);
    expect(reveal.intent, isNull);
  });

}
