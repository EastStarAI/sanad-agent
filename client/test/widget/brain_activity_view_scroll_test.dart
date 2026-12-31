import 'package:sanad_client/features/conversations/presentation/widgets/tools/tool_group_tile.dart';
import 'dart:async';
import 'dart:typed_data';

import 'package:sanad_client/features/devices/data/device_connection_coordinator.dart';
import 'package:sanad_client/features/devices/domain/models/capability.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/devices/domain/stores/device_capabilities_store.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_state.dart';
import 'package:logging/logging.dart';
import 'package:sanad_client/features/conversations/domain/diagnostics/conversation_latency_trace.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/domain/models/message_delivery_intent.dart';
import 'package:sanad_client/features/conversations/domain/models/session_execution_snapshot.dart';
import 'package:sanad_client/features/conversations/domain/stores/session_execution_registry.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/conversation_input_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/conversation_input_state.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/conversation_visual_state.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_messages_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/screens/brain_activity_view.dart';
import 'package:sanad_client/features/conversations/presentation/utils/conversation_tail_follow.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/user_message_tile.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/conversation_input_panel.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/conversation_input/composer_surface.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:sanad_client/features/notifications/application/notification_presence_store.dart';

import '../helpers/fake_device_repository.dart';
import '../helpers/fake_device_preferences_repository.dart';
import '../helpers/fake_conversation_repository.dart';
import '../helpers/fake_socket.dart';
import '../helpers/pump_app.dart';

class _RecordingPresenceStore extends NotificationPresenceStore {
  final List<bool> reportedTails = <bool>[];

  @override
  void reportConversationTail(bool atEnd) {
    reportedTails.add(atEnd);
    super.reportConversationTail(atEnd);
  }
}

void main() {
  late FakeSanadSocketService socket;
  late FakeDeviceRepository agentRepository;
  late FakeDeviceClientRegistry agentClientRegistry;
  late TestDeviceCubit agentCubit;
  late DeviceCapabilitiesStore capabilities;
  late DeviceConnectionCoordinator resolver;
  late FakeConversationRepository conversationRepository;
  late SessionCubit sessionCubit;
  late SessionMessagesCubit sessionMessagesCubit;
  late DeviceConfig agent;
  late StreamController<List<CanonicalEvent>> messagesController;

  setUp(() {
    socket = FakeSanadSocketService();
    agentRepository = FakeDeviceRepository();
    agentClientRegistry = FakeDeviceClientRegistry();
    agentCubit = TestDeviceCubit(
      socketService: socket,
      agentRepository: agentRepository,
      agentClientRegistry: agentClientRegistry,
    );
    resolver = createTestResolver(cloudSocket: socket, localSocket: socket);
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
    sessionMessagesCubit = SessionMessagesCubit(
      agentCubit: agentCubit,
      sessionCubit: sessionCubit,
      conversationRepository: conversationRepository,
      preferencesRepository: FakeDevicePreferencesRepository(),
    );
    messagesController = StreamController<List<CanonicalEvent>>.broadcast();
  });

  tearDown(() async {
    await messagesController.close();
    await sessionMessagesCubit.close();
    await sessionCubit.close();
    await agentCubit.close();
    capabilities.dispose();
    resolver.dispose();
    await conversationRepository.dispose();
    socket.dispose();
  });

  testWidgets('image-containing group starts closed and preserves manual expansion choices', (tester) async {
    CanonicalEvent tool(String id, String name) => CanonicalEvent(
      id: id,
      kind: EventKind.toolCall,
      status: EventStatus.done,
      timestamp: DateTime.utc(2026, 10, 12),
      sessionId: 'session-1',
      tool: {
        'name': name,
        'output': 'done',
        if (name == 'view_image')
          'media': {
            'media_id': 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
            'name': 'view-image.png',
            'mime_type': 'image/png',
            'width': 1,
            'height': 1,
            'availability': 'unavailable',
          },
      },
    );
    final first = tool('ordinary', 'shell_execute');
    final image = tool('image', 'view_image');
    await _pumpBrainActivityView(
      tester,
      agentCubit: agentCubit,
      sessionCubit: sessionCubit,
      sessionMessagesCubit: sessionMessagesCubit,
      capabilities: capabilities,
      messagesController: messagesController,
      initialMessages: [first, image],
      initialViewportAnchorEventId: 'ordinary',
    );
    await tester.pumpAndSettle();
    var group = tester.widget<ToolGroupTile>(find.byType(ToolGroupTile));
    expect(group.isExpanded, isFalse, reason: 'the viewed picture never opens its group');
    expect(group.expandedChildEventIds, contains('image'));
    expect(group.expandedChildEventIds, isNot(contains('ordinary')));
    group.onToggleExpanded(true);
    group.onChildToggleExpanded('image', false);
    await tester.pumpAndSettle();
    messagesController.add([first, image, tool('third', 'shell_execute')]);
    await tester.pumpAndSettle();
    group = tester.widget<ToolGroupTile>(find.byType(ToolGroupTile));
    expect(group.isExpanded, isTrue, reason: 'a group the user opened stays open');
    expect(group.expandedChildEventIds, isNot(contains('image')));
    group.onToggleExpanded(false);
    await tester.pumpAndSettle();
    messagesController.add([first, image, tool('third', 'shell_execute'), tool('fourth', 'shell_execute')]);
    await tester.pumpAndSettle();
    group = tester.widget<ToolGroupTile>(find.byType(ToolGroupTile));
    expect(group.isExpanded, isFalse);
  });

  testWidgets('missing saved anchor falls back to the last user message without building all history', (tester) async {
    final messages = [
      for (var i = 0; i < 1000; i += 1) _event('old-$i', EventKind.finalAnswer, 'old answer $i'),
      _event('last-user', EventKind.userMessage, 'last user prompt'),
      _event('answer-after-last-user', EventKind.finalAnswer, 'answer after last user'),
    ];

    await _pumpBrainActivityView(
      tester,
      agentCubit: agentCubit,
      sessionCubit: sessionCubit,
      sessionMessagesCubit: sessionMessagesCubit,
      capabilities: capabilities,
      messagesController: messagesController,
      initialMessages: messages,
      initialViewportAnchorEventId: 'missing-event',
    );
    await tester.pump();

    expect(find.text('last user prompt'), findsOneWidget);
    expect(find.text('old answer 0'), findsNothing);
  });

  testWidgets('prepending an older page preserves the visible anchor pixel', (tester) async {
    final tail = [
      _event('current-user', EventKind.userMessage, 'current prompt'),
      _event('current-answer', EventKind.finalAnswer, _lines(30)),
    ];
    await _pumpBrainActivityView(
      tester,
      agentCubit: agentCubit,
      sessionCubit: sessionCubit,
      sessionMessagesCubit: sessionMessagesCubit,
      capabilities: capabilities,
      messagesController: messagesController,
      initialMessages: tail,
      initialViewportAnchorEventId: 'current-user',
    );
    await tester.pump();
    final before = tester.getTopLeft(find.text('current prompt')).dy;

    messagesController.add([
      _event('older-user', EventKind.userMessage, 'older prompt'),
      _event('older-answer', EventKind.finalAnswer, _lines(20)),
      ...tail,
    ]);
    await tester.pump();
    await tester.pump();

    final after = tester.getTopLeft(find.text('current prompt')).dy;
    expect(after, moreOrLessEquals(before, epsilon: 1));
  });

  testWidgets('older page arriving during upward scroll preserves the visible event', (tester) async {
    final tail = [
      for (var i = 0; i < 30; i += 1) _event('tail-$i', EventKind.finalAnswer, _lines(4)),
    ];
    final older = [
      for (var i = 0; i < 30; i += 1) _event('older-$i', EventKind.finalAnswer, _lines(4)),
    ];
    final notifier = ValueNotifier<List<CanonicalEvent>>(tail);
    final releasePage = Completer<void>();
    var calls = 0;

    await _pumpBrainActivityView(
      tester,
      agentCubit: agentCubit,
      sessionCubit: sessionCubit,
      sessionMessagesCubit: sessionMessagesCubit,
      capabilities: capabilities,
      messagesController: messagesController,
      initialMessages: notifier.value,
      messagesNotifier: notifier,
      followLatestOnOpen: true,
      hasOlderHistory: true,
      onLoadOlderHistory: () async {
        calls += 1;
        await releasePage.future;
        notifier.value = [...older, ...tail];
      },
    );
    await tester.pump();
    await tester.pump();

    for (var attempt = 0; attempt < 10 && calls == 0; attempt += 1) {
      await tester.drag(
        find.byType(CustomScrollView),
        const Offset(0, 500),
      );
      await tester.pump();
    }
    expect(calls, 1);
    final visible = _topVisibleKnownEvent(tester, tail.map((event) => event.id));
    final before = tester.getTopLeft(find.byKey(ValueKey(visible))).dy;

    releasePage.complete();
    await tester.pump();
    await tester.pump();

    expect(find.byKey(ValueKey(visible)), findsOneWidget);
    expect(
      tester.getTopLeft(find.byKey(ValueKey(visible))).dy,
      moreOrLessEquals(before, epsilon: 1),
    );
    expect(
      _timelineController(tester).offset,
      isNot(
        moreOrLessEquals(
          _timelineController(tester).position.maxScrollExtent,
          epsilon: 1,
        ),
      ),
    );
    notifier.dispose();
  });

  testWidgets('an anchored response reopens the saved event at the visible top', (tester) async {
    const anchorId = 'history:session-1:42:user_message:0';
    final notifier = ValueNotifier<List<CanonicalEvent>>([
      _event('tail-user', EventKind.userMessage, 'tail prompt'),
    ]);

    await _pumpBrainActivityView(
      tester,
      agentCubit: agentCubit,
      sessionCubit: sessionCubit,
      sessionMessagesCubit: sessionMessagesCubit,
      capabilities: capabilities,
      messagesController: messagesController,
      initialMessages: notifier.value,
      messagesNotifier: notifier,
      initialViewportAnchorEventId: anchorId,
      onLoadAnchoredHistory: (_) async {
        notifier.value = [
          _event('history:session-1:41:final_answer:0', EventKind.finalAnswer, _lines(20)),
          _event(
            'restored-user-display-id',
            EventKind.userMessage,
            'restored prompt',
            eventId: anchorId,
          ),
          _event('history:session-1:43:final_answer:0', EventKind.finalAnswer, _lines(10)),
        ];
      },
    );
    await tester.pump();
    await tester.pump();
    await tester.pump();

    expect(find.text('restored prompt'), findsOneWidget);
    expect(tester.getTopLeft(find.text('restored prompt')).dy, lessThan(160));
  });

  testWidgets('requests a missing saved anchor once before falling back', (tester) async {
    final requestedAnchors = <String>[];

    await _pumpBrainActivityView(
      tester,
      agentCubit: agentCubit,
      sessionCubit: sessionCubit,
      sessionMessagesCubit: sessionMessagesCubit,
      capabilities: capabilities,
      messagesController: messagesController,
      initialMessages: [
        _event('tail-user', EventKind.userMessage, 'tail prompt'),
      ],
      initialViewportAnchorEventId: 'history:session-1:42:user_message:0',
      onLoadAnchoredHistory: (eventId) async {
        requestedAnchors.add(eventId);
      },
    );
    await tester.pump();
    await tester.pump();

    expect(requestedAnchors, ['history:session-1:42:user_message:0']);
  });

  testWidgets('transient steer anchors migrate to nearby durable history', (
    tester,
  ) async {
    final requestedAnchors = <String>[];
    final recordedAnchors = <String>[];
    const durableAnchor = 'history:session-1:41:final_answer:0';
    const transientAnchor = 'user_req_transient-steer';

    await _pumpBrainActivityView(
      tester,
      agentCubit: agentCubit,
      sessionCubit: sessionCubit,
      sessionMessagesCubit: sessionMessagesCubit,
      capabilities: capabilities,
      messagesController: messagesController,
      initialMessages: [
        _event(
          'answer_model_step_before-steer',
          EventKind.finalAnswer,
          'durable history before steer',
          eventId: durableAnchor,
        ),
        CanonicalEvent(
          id: transientAnchor,
          kind: EventKind.userMessage,
          text: 'steer sent during active work',
          timestamp: DateTime(2026, 1, 1),
          metadata: const {
            'request_id': 'req_transient-steer',
            'pending_steer_state': 'delivered',
          },
        ),
      ],
      initialViewportAnchorEventId: transientAnchor,
      followLatestOnOpen: true,
      onViewportAnchorChanged: recordedAnchors.add,
      onLoadAnchoredHistory: (eventId) async {
        requestedAnchors.add(eventId);
      },
    );
    await tester.pump();
    await tester.pump();

    expect(requestedAnchors, isEmpty);
    expect(recordedAnchors, [durableAnchor]);
    expect(find.text('durable history before steer'), findsOneWidget);
  });

  testWidgets('a short first page auto-fills once without a request loop', (tester) async {
    var calls = 0;
    await _pumpBrainActivityView(
      tester,
      agentCubit: agentCubit,
      sessionCubit: sessionCubit,
      sessionMessagesCubit: sessionMessagesCubit,
      capabilities: capabilities,
      messagesController: messagesController,
      initialMessages: [
        _event('short-user', EventKind.userMessage, 'short prompt'),
      ],
      hasOlderHistory: true,
      onLoadOlderHistory: () async {
        calls += 1;
      },
    );
    await tester.pump();
    await tester.pump();
    await tester.pump();

    expect(calls, 1);
  });

  testWidgets('upward overscroll prefetches older history without a visible control', (tester) async {
    var calls = 0;
    final messages = [
      _event('user-1', EventKind.userMessage, 'current prompt'),
      _event('answer-1', EventKind.finalAnswer, _lines(100)),
    ];

    await _pumpBrainActivityView(
      tester,
      agentCubit: agentCubit,
      sessionCubit: sessionCubit,
      sessionMessagesCubit: sessionMessagesCubit,
      capabilities: capabilities,
      messagesController: messagesController,
      initialMessages: messages,
      initialViewportAnchorEventId: 'user-1',
      hasOlderHistory: true,
      onLoadOlderHistory: () async {
        calls += 1;
      },
    );
    await tester.pump();

    expect(find.text('Show earlier'), findsNothing);
    expect(find.text('Retry earlier messages'), findsNothing);
    await tester.drag(find.byType(CustomScrollView), const Offset(0, 500));
    await tester.pump();
    expect(calls, 1);
  });

  testWidgets('offline overscroll retries stop after three consecutive failures', (tester) async {
    final status = ValueNotifier<(bool, String?)>((false, 'offline'));
    var calls = 0;

    await pumpTestApp(
      tester,
      agentCubit: agentCubit,
      sessionCubit: sessionCubit,
      sessionMessagesCubit: sessionMessagesCubit,
      capabilities: capabilities,
      child: SizedBox(
        width: 800,
        height: 600,
        child: ValueListenableBuilder<(bool, String?)>(
          valueListenable: status,
          builder: (_, pagination, _) => BrainActivityView(
            messagesStream: null,
            initialMessages: [
              _event('offline-anchor', EventKind.userMessage, 'offline prompt'),
              _event('offline-answer', EventKind.finalAnswer, _lines(100)),
            ],
            onSendMessage: (_, {intent = MessageDeliveryIntent.auto, sendStamp}) {},
            sessionId: 'offline-session',
            initialViewportAnchorEventId: 'offline-anchor',
            hasOlderHistory: true,
            isOlderHistoryLoading: pagination.$1,
            olderHistoryError: pagination.$2,
            onLoadOlderHistory: () async {
              calls += 1;
              status.value = (true, null);
            },
            visualState: ConversationVisualState.activeSession,
          ),
        ),
      ),
    );
    await tester.pump();

    for (var attempt = 0; attempt < 4; attempt += 1) {
      await tester.drag(
        find.byType(CustomScrollView),
        const Offset(0, 500),
      );
      await tester.pump();
      if (status.value.$1) {
        status.value = (false, 'offline');
        await tester.pump();
      }
    }

    expect(calls, 3);
    expect(find.text('Retry earlier messages'), findsNothing);

    status.value = (false, null);
    await tester.pump();
    await tester.drag(
      find.byType(CustomScrollView),
      const Offset(0, 500),
    );
    await tester.pump();
    expect(calls, 4, reason: 'authoritative recovery resets the retry budget');
    status.dispose();
  });

  testWidgets('short anchored page auto-fills newer history before any control is visible', (tester) async {
    var calls = 0;
    await _pumpBrainActivityView(
      tester,
      agentCubit: agentCubit,
      sessionCubit: sessionCubit,
      sessionMessagesCubit: sessionMessagesCubit,
      capabilities: capabilities,
      messagesController: messagesController,
      initialMessages: [
        _event('anchor', EventKind.userMessage, 'restored prompt'),
      ],
      initialViewportAnchorEventId: 'anchor',
      hasNewerHistory: true,
      onLoadNewerHistory: () async {
        calls += 1;
      },
    );
    await tester.pump();
    await tester.pump();
    await tester.pump();

    expect(find.text('Show later'), findsNothing);
    expect(find.text('Retry later messages'), findsNothing);
    expect(calls, 1);
  });

  testWidgets('forked session opens at the trailing fork marker', (tester) async {
    final messages = [
      for (var i = 0; i < 1000; i += 1) _event('fork-old-$i', EventKind.finalAnswer, 'fork old answer $i'),
      CanonicalEvent(
        id: 'fork_child-1',
        kind: EventKind.informational,
        text: 'Conversation forked',
        timestamp: DateTime.utc(2026, 8, 31),
        metadata: const {
          'informational_kind': 'session_fork',
          'fork_sequence': 1,
        },
      ),
    ];

    await _pumpBrainActivityView(
      tester,
      agentCubit: agentCubit,
      sessionCubit: sessionCubit,
      sessionMessagesCubit: sessionMessagesCubit,
      capabilities: capabilities,
      messagesController: messagesController,
      initialMessages: messages,
      initialViewportAnchorEventId: 'fork-old-0',
    );
    await tester.pump();
    await tester.pump();

    expect(find.text('Conversation forked'), findsOneWidget);
    expect(find.text('fork old answer 0'), findsNothing);
    expect(
      _eventBottom(tester, 'fork_child-1'),
      lessThanOrEqualTo(_visibleTimelineBottom(tester) + 0.5),
    );
  });

  List<CanonicalEvent> continuedForkTimeline() => [
    for (var i = 0; i < 1000; i += 1)
      _event(
        'fork-old-$i',
        EventKind.finalAnswer,
        'fork old answer $i',
        eventId: 'history:session-1:$i:final_answer:0',
      ),
    CanonicalEvent(
      id: 'fork_child-2',
      kind: EventKind.informational,
      text: 'Conversation forked',
      timestamp: DateTime.utc(2026, 8, 31),
      metadata: const {
        'informational_kind': 'session_fork',
        'fork_sequence': 1,
      },
    ),
    for (var i = 0; i < 30; i += 1) ...[
      _event('child-user-$i', EventKind.userMessage, 'child prompt $i'),
      _event('child-answer-$i', EventKind.finalAnswer, 'child answer $i'),
    ],
  ];

  testWidgets('continued fork child (marker no longer trailing) opens at its latest prompt', (tester) async {
    await _pumpBrainActivityView(
      tester,
      agentCubit: agentCubit,
      sessionCubit: sessionCubit,
      sessionMessagesCubit: sessionMessagesCubit,
      capabilities: capabilities,
      messagesController: messagesController,
      initialMessages: continuedForkTimeline(),
    );
    await tester.pump();
    await tester.pump();

    expect(find.text('child prompt 29'), findsOneWidget);
    expect(find.text('Conversation forked'), findsNothing);
  });

  testWidgets('continued fork child restores a saved position above the marker', (tester) async {
    await _pumpBrainActivityView(
      tester,
      agentCubit: agentCubit,
      sessionCubit: sessionCubit,
      sessionMessagesCubit: sessionMessagesCubit,
      capabilities: capabilities,
      messagesController: messagesController,
      initialMessages: continuedForkTimeline(),
      initialViewportAnchorEventId: 'history:session-1:500:final_answer:0',
    );
    await tester.pump();
    await tester.pump();

    expect(find.text('fork old answer 500'), findsOneWidget);
    expect(find.text('child answer 29'), findsNothing);
  });

  testWidgets('restores a saved event for an idle session', (tester) async {
    final messages = [
      for (var i = 0; i < 1000; i += 1) _event('old-$i', EventKind.finalAnswer, 'old answer $i'),
      _event('saved-anchor', EventKind.finalAnswer, 'resume reading here'),
      _event('last-user', EventKind.userMessage, 'latest user prompt'),
      _event('latest-answer', EventKind.finalAnswer, 'latest answer'),
    ];

    await _pumpBrainActivityView(
      tester,
      agentCubit: agentCubit,
      sessionCubit: sessionCubit,
      sessionMessagesCubit: sessionMessagesCubit,
      capabilities: capabilities,
      messagesController: messagesController,
      initialMessages: messages,
      initialViewportAnchorEventId: 'saved-anchor',
    );
    await tester.pump();

    expect(find.text('resume reading here'), findsOneWidget);
    expect(find.text('old answer 0'), findsNothing);
  });

  testWidgets('active work ignores a saved anchor and opens at the latest event', (
    tester,
  ) async {
    final messages = [
      _event('saved-anchor', EventKind.finalAnswer, 'stale reading position'),
      for (var i = 0; i < 1000; i += 1) _event('middle-$i', EventKind.finalAnswer, 'middle answer $i'),
      _event('latest-event', EventKind.thinking, 'latest active progress'),
    ];

    await _pumpBrainActivityView(
      tester,
      agentCubit: agentCubit,
      sessionCubit: sessionCubit,
      sessionMessagesCubit: sessionMessagesCubit,
      capabilities: capabilities,
      messagesController: messagesController,
      initialMessages: messages,
      initialViewportAnchorEventId: 'saved-anchor',
      followLatestOnOpen: true,
    );
    expect(
      find.byKey(const Key('chat_messages_list')),
      findsNothing,
      reason: 'the timeline must not paint against an estimated composer height',
    );
    await tester.pump();
    await tester.pump();

    expect(find.text('latest active progress'), findsOneWidget);
    expect(find.text('stale reading position'), findsNothing);

    final latestBottom = tester.getBottomLeft(find.byKey(const ValueKey('latest-event'))).dy;
    final composerTop = tester.getTopLeft(find.byType(ConversationInputPanel)).dy;
    expect(latestBottom, lessThanOrEqualTo(composerTop));
    expect(
      composerTop - latestBottom,
      lessThan(40),
      reason: 'active work should open at the visible tail above the composer',
    );
  });

  testWidgets('short active work opens at the top without a transient bottom frame', (tester) async {
    final messages = [
      _event('short-first', EventKind.finalAnswer, 'short active answer'),
      _event('short-latest', EventKind.thinking, 'brief active progress'),
    ];

    await _pumpBrainActivityView(
      tester,
      agentCubit: agentCubit,
      sessionCubit: sessionCubit,
      sessionMessagesCubit: sessionMessagesCubit,
      capabilities: capabilities,
      messagesController: messagesController,
      initialMessages: messages,
      followLatestOnOpen: true,
    );
    await tester.pump();

    final hiddenTimeline = find.ancestor(
      of: find.byKey(const Key('chat_messages_list')),
      matching: find.byType(Opacity),
    );
    expect(tester.widget<Opacity>(hiddenTimeline.first).opacity, 0);

    await tester.pump();

    expect(tester.widget<Opacity>(hiddenTimeline.first).opacity, 1);
    expect(tester.getTopLeft(find.byKey(const ValueKey('short-first'))).dy, lessThan(140));
    expect(_eventBottom(tester, 'short-latest'), lessThan(_visibleTimelineBottom(tester) - 100));
    expect(_timelineController(tester).position.isScrollingNotifier.value, isFalse);
  });

  testWidgets('eligible short active work follows only after growth reaches the composer', (tester) async {
    final initialMessages = [
      _event('active-first', EventKind.finalAnswer, 'short active answer'),
    ];
    await _pumpBrainActivityView(
      tester,
      agentCubit: agentCubit,
      sessionCubit: sessionCubit,
      sessionMessagesCubit: sessionMessagesCubit,
      capabilities: capabilities,
      messagesController: messagesController,
      initialMessages: initialMessages,
      followLatestOnOpen: true,
    );
    await tester.pump();
    await tester.pump();

    final controller = _timelineController(tester);
    final initialOffset = controller.offset;
    final shortUpdate = _event('short-update', EventKind.informational, 'still short');
    messagesController.add([...initialMessages, shortUpdate]);
    await tester.pump();
    await tester.pump();

    expect(controller.offset, moreOrLessEquals(initialOffset, epsilon: 1));

    messagesController.add([
      ...initialMessages,
      shortUpdate,
      _event('filling-update', EventKind.finalAnswer, _lines(50)),
    ]);
    await tester.pump();
    await tester.pump();
    await tester.pump();

    expect(controller.position.maxScrollExtent, greaterThan(0));
    expect(controller.offset, moreOrLessEquals(controller.position.maxScrollExtent, epsilon: 1));
    expect(controller.position.isScrollingNotifier.value, isFalse);
  });

  testWidgets('first message in an empty timeline remains top-anchored without follow', (tester) async {
    await _pumpBrainActivityView(
      tester,
      agentCubit: agentCubit,
      sessionCubit: sessionCubit,
      sessionMessagesCubit: sessionMessagesCubit,
      capabilities: capabilities,
      messagesController: messagesController,
      initialMessages: const [],
    );
    await tester.pump();

    final firstUser = _event('first-user', EventKind.userMessage, 'first prompt at top');
    messagesController.add([firstUser]);
    await tester.pump();
    await tester.pump();

    final initialTop = tester.getTopLeft(find.byKey(const ValueKey('first-user'))).dy;
    expect(initialTop, lessThan(140));

    messagesController.add([
      firstUser,
      _event('long-reasoning', EventKind.reasoning, _lines(50)),
    ]);
    await tester.pump();
    await tester.pump();

    final controller = _timelineController(tester);
    expect(tester.getTopLeft(find.byKey(const ValueKey('first-user'))).dy, moreOrLessEquals(initialTop, epsilon: 1));
    expect(controller.offset, moreOrLessEquals(0, epsilon: 1));
    expect(controller.position.isScrollingNotifier.value, isFalse);
  });

  testWidgets('a fully visible new user message does not move the timeline', (tester) async {
    final messages = [
      _event('user-1', EventKind.userMessage, 'existing prompt'),
      _event('answer-1', EventKind.finalAnswer, 'short existing answer'),
    ];
    await _pumpBrainActivityView(
      tester,
      agentCubit: agentCubit,
      sessionCubit: sessionCubit,
      sessionMessagesCubit: sessionMessagesCubit,
      capabilities: capabilities,
      messagesController: messagesController,
      initialMessages: messages,
    );
    await tester.pump();

    final controller = _timelineController(tester);
    final previousOffset = controller.offset;
    messagesController.add([
      ...messages,
      _event('visible-user', EventKind.userMessage, 'already visible prompt'),
    ]);
    await tester.pump();
    await tester.pump();

    expect(_eventBottom(tester, 'visible-user'), lessThanOrEqualTo(_visibleTimelineBottom(tester) + 0.5));
    expect(controller.offset, moreOrLessEquals(previousOffset, epsilon: 0.5));
    expect(controller.position.isScrollingNotifier.value, isFalse);
  });

  testWidgets('a partially obscured user message moves only enough to clear the composer', (tester) async {
    final messages = [
      _event('user-1', EventKind.userMessage, 'existing prompt'),
      for (var i = 0; i < 12; i += 1)
        _event('answer-$i', EventKind.finalAnswer, 'existing answer $i\nwith another line'),
    ];
    await _pumpBrainActivityView(
      tester,
      agentCubit: agentCubit,
      sessionCubit: sessionCubit,
      sessionMessagesCubit: sessionMessagesCubit,
      capabilities: capabilities,
      messagesController: messagesController,
      initialMessages: messages,
      followLatestOnOpen: true,
    );
    await tester.pump();

    final controller = _timelineController(tester);
    final previousOffset = controller.offset;
    messagesController.add([
      ...messages,
      _event('partial-user', EventKind.userMessage, 'reveal only this prompt'),
    ]);
    await _pumpFrames(tester, 180);

    expect(controller.offset, greaterThan(previousOffset));
    expect(_eventBottom(tester, 'partial-user'), moreOrLessEquals(_visibleTimelineBottom(tester), epsilon: 1));
    expect(controller.position.isScrollingNotifier.value, isFalse);
  });

  testWidgets('widget-state updates never re-anchor a new user message to the top', (tester) async {
    final messages = [
      _event('user-1', EventKind.userMessage, 'existing prompt'),
      for (var i = 0; i < 20; i += 1)
        _event('answer-$i', EventKind.finalAnswer, 'existing answer $i\nwith another line'),
    ];
    await _pumpBrainActivityView(
      tester,
      agentCubit: agentCubit,
      sessionCubit: sessionCubit,
      sessionMessagesCubit: sessionMessagesCubit,
      capabilities: capabilities,
      messagesController: messagesController,
      initialMessages: messages,
      followLatestOnOpen: true,
    );
    await tester.pump();
    await tester.pump();

    final newUser = _event('prop-update-user', EventKind.userMessage, 'must stay above the composer');
    await _pumpBrainActivityView(
      tester,
      agentCubit: agentCubit,
      sessionCubit: sessionCubit,
      sessionMessagesCubit: sessionMessagesCubit,
      capabilities: capabilities,
      messagesController: messagesController,
      initialMessages: [...messages, newUser],
      followLatestOnOpen: true,
    );
    await _pumpFrames(tester, 180);

    final userTop = tester.getTopLeft(find.byKey(const ValueKey('prop-update-user'))).dy;
    expect(userTop, greaterThan(140), reason: 'only the first message of an empty timeline may be top-anchored');
    expect(_eventBottom(tester, 'prop-update-user'), moreOrLessEquals(_visibleTimelineBottom(tester), epsilon: 1));
    expect(_timelineController(tester).position.isScrollingNotifier.value, isFalse);
  });

  testWidgets('a user message is minimally revealed then grants follow for streamed growth', (tester) async {
    final messages = [
      _event('anchor-user', EventKind.userMessage, 'reading starts here'),
      for (var i = 0; i < 18; i += 1)
        _event('answer-$i', EventKind.finalAnswer, 'existing answer $i\nwith another line'),
    ];
    await _pumpBrainActivityView(
      tester,
      agentCubit: agentCubit,
      sessionCubit: sessionCubit,
      sessionMessagesCubit: sessionMessagesCubit,
      capabilities: capabilities,
      messagesController: messagesController,
      initialMessages: messages,
    );
    await tester.pump();

    final newUser = _event('below-user', EventKind.userMessage, 'prompt initially below the viewport');
    final trailing = _event('trailing-info', EventKind.informational, _lines(12));
    messagesController.add([...messages, newUser, trailing]);
    for (var i = 0; i < 8; i += 1) {
      await tester.pump();
    }

    final controller = _timelineController(tester);
    expect(find.byKey(const ValueKey('below-user')), findsOneWidget);
    expect(_eventBottom(tester, 'below-user'), moreOrLessEquals(_visibleTimelineBottom(tester), epsilon: 1));
    expect(controller.offset, lessThan(controller.position.maxScrollExtent - 1));
    final revealOffset = controller.offset;

    messagesController.add([
      ...messages,
      newUser,
      trailing,
      _event('reasoning-after-reveal', EventKind.reasoning, _lines(20)),
    ]);
    await tester.pump();
    await tester.pump();

    expect(controller.offset, greaterThan(revealOffset));
    expect(
      controller.offset,
      moreOrLessEquals(controller.position.maxScrollExtent, epsilon: 1),
    );
    expect(controller.position.isScrollingNotifier.value, isFalse);
  });

  testWidgets('manual scrolling records a visible event anchor', (tester) async {
    final recordedAnchors = <String>[];
    final messages = [
      for (var i = 0; i < 30; i += 1)
        _event(
          'event-$i',
          EventKind.finalAnswer,
          'message ${List.filled(8, i).join(' ')}',
          eventId: 'history:session-1:${i + 1}:final_answer:0',
        ),
      _event(
        'last-user',
        EventKind.userMessage,
        'latest user prompt',
        eventId: 'history:session-1:31:user_message:0',
      ),
    ];

    await _pumpBrainActivityView(
      tester,
      agentCubit: agentCubit,
      sessionCubit: sessionCubit,
      sessionMessagesCubit: sessionMessagesCubit,
      capabilities: capabilities,
      messagesController: messagesController,
      initialMessages: messages,
      onViewportAnchorChanged: recordedAnchors.add,
    );
    await tester.pump();
    expect(recordedAnchors, isEmpty);

    await tester.drag(
      find.byKey(const Key('chat_messages_list')),
      const Offset(0, 300),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));

    expect(recordedAnchors, isNotEmpty);
    expect(recordedAnchors.last, startsWith('history:session-1:'));
    expect(
      messages.map((event) => event.eventId),
      contains(recordedAnchors.last),
    );
  });

  testWidgets('manual scroll persistence stays scoped to the presented session', (tester) async {
    final sessionOne = [
      for (var i = 0; i < 40; i += 1)
        _event(
          'session-one-$i',
          EventKind.finalAnswer,
          _lines(4),
          eventId: 'history:session-one:${i + 1}:final_answer:0',
        ),
    ];
    final sessionTwo = [
      for (var i = 0; i < 40; i += 1)
        _event(
          'session-two-$i',
          EventKind.finalAnswer,
          _lines(4),
          eventId: 'history:session-two:${i + 1}:final_answer:0',
        ),
    ];
    final anchors = <String, String>{
      'session-one': 'history:session-one:21:final_answer:0',
      'session-two': 'history:session-two:11:final_answer:0',
    };
    final persisted = <String>[];
    final selected = ValueNotifier<(String, List<CanonicalEvent>)>(
      ('session-one', sessionOne),
    );

    await pumpTestApp(
      tester,
      agentCubit: agentCubit,
      sessionCubit: sessionCubit,
      sessionMessagesCubit: sessionMessagesCubit,
      capabilities: capabilities,
      child: SizedBox(
        width: 800,
        height: 600,
        child: ValueListenableBuilder<(String, List<CanonicalEvent>)>(
          valueListenable: selected,
          builder: (_, fixture, _) => BrainActivityView(
            messagesStream: null,
            initialMessages: fixture.$2,
            onSendMessage: (_, {intent = MessageDeliveryIntent.auto, sendStamp}) {},
            sessionId: fixture.$1,
            initialViewportAnchorEventId: anchors[fixture.$1],
            onViewportAnchorChanged: (eventId) {
              persisted.add('${fixture.$1}:$eventId');
              anchors[fixture.$1] = eventId;
            },
            visualState: ConversationVisualState.activeSession,
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();

    final listFinder = find.byKey(const Key('chat_messages_list'));
    final gesture = await tester.startGesture(tester.getCenter(listFinder));
    await gesture.moveBy(const Offset(0, 80));
    await tester.pump();
    await gesture.moveBy(const Offset(0, 80));
    await tester.pump();
    await gesture.up();

    // A session swap lands before the queued post-frame persistence callback.
    selected.value = ('session-two', sessionTwo);
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));

    expect(persisted.where((entry) => entry.startsWith('session-two:')), isEmpty);
    expect(anchors['session-two'], 'history:session-two:11:final_answer:0');
    selected.dispose();
  });

  testWidgets('switching idle sessions restores each saved visible event independently', (tester) async {
    final sessionOne = [
      for (var i = 0; i < 40; i += 1)
        _event(
          'session-one-$i',
          EventKind.finalAnswer,
          _lines(4),
          eventId: 'history:session-one:${i + 1}:final_answer:0',
        ),
    ];
    final sessionTwo = [
      for (var i = 0; i < 40; i += 1)
        _event(
          'session-two-$i',
          EventKind.finalAnswer,
          _lines(4),
          eventId: 'history:session-two:${i + 1}:final_answer:0',
        ),
    ];
    final anchors = <String, String>{
      'session-one': 'history:session-one:21:final_answer:0',
      'session-two': 'history:session-two:11:final_answer:0',
    };
    final selected = ValueNotifier<(String, List<CanonicalEvent>)>(
      ('session-one', sessionOne),
    );

    await pumpTestApp(
      tester,
      agentCubit: agentCubit,
      sessionCubit: sessionCubit,
      sessionMessagesCubit: sessionMessagesCubit,
      capabilities: capabilities,
      child: SizedBox(
        width: 800,
        height: 600,
        child: ValueListenableBuilder<(String, List<CanonicalEvent>)>(
          valueListenable: selected,
          builder: (_, fixture, _) => BrainActivityView(
            messagesStream: null,
            initialMessages: fixture.$2,
            onSendMessage: (_, {intent = MessageDeliveryIntent.auto, sendStamp}) {},
            sessionId: fixture.$1,
            initialViewportAnchorEventId: anchors[fixture.$1],
            onViewportAnchorChanged: (eventId) {
              anchors[fixture.$1] = eventId;
            },
            visualState: ConversationVisualState.activeSession,
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.drag(
      find.byKey(const Key('chat_messages_list')),
      const Offset(0, 300),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    final savedSessionOne = anchors['session-one']!;

    selected.value = ('session-two', sessionTwo);
    await tester.pump();
    await tester.pump();
    await tester.pump();
    final sessionTwoDisplayId = sessionTwo.firstWhere((event) => event.eventId == anchors['session-two']).id;
    expect(find.byKey(ValueKey(sessionTwoDisplayId)), findsOneWidget);

    selected.value = ('session-one', sessionOne);
    await tester.pump();
    await tester.pump();

    final sessionOneDisplayId = sessionOne.firstWhere((event) => event.eventId == savedSessionOne).id;
    expect(find.byKey(ValueKey(sessionOneDisplayId)), findsOneWidget);
    expect(
      tester.getTopLeft(find.byKey(ValueKey(sessionOneDisplayId))).dy,
      lessThan(180),
    );
    selected.dispose();
  });

  testWidgets('manual opt-out survives reasoning tool final and informational events until manual return', (
    tester,
  ) async {
    final thinking = CanonicalEvent(
      id: 'manual-opt-out-thinking',
      kind: EventKind.thinking,
      status: EventStatus.running,
      text: _lines(20),
      timestamp: DateTime(2026, 1, 1),
    );
    final messages = [
      _event('user-1', EventKind.userMessage, 'current prompt'),
      for (var i = 0; i < 20; i += 1) _event('answer-$i', EventKind.finalAnswer, 'answer $i\nwith another line'),
      thinking,
    ];

    await _pumpBrainActivityView(
      tester,
      agentCubit: agentCubit,
      sessionCubit: sessionCubit,
      sessionMessagesCubit: sessionMessagesCubit,
      capabilities: capabilities,
      messagesController: messagesController,
      initialMessages: messages,
      followLatestOnOpen: true,
    );
    await tester.pump();

    final controller = _timelineController(tester);
    await tester.drag(find.byKey(const Key('chat_messages_list')), const Offset(0, 300));
    await tester.pumpAndSettle();
    final manualOffset = controller.offset;

    final updates = <CanonicalEvent>[
      _event('reasoning-event', EventKind.reasoning, _lines(16)),
      CanonicalEvent(
        id: 'tool-event',
        kind: EventKind.toolCall,
        text: 'tool result',
        tool: const {'name': 'shell', 'input': <String, dynamic>{}, 'output': 'ok'},
        timestamp: DateTime(2026, 1, 1),
      ),
      _event('final-event', EventKind.finalAnswer, _lines(12)),
      _event('runtime-event', EventKind.informational, 'runtime route updated'),
    ];
    final streamed = [...messages];
    for (final event in updates) {
      streamed.add(event);
      messagesController.add([...streamed]);
      await tester.pump();
      await tester.pump();
      expect(controller.offset, moreOrLessEquals(manualOffset, epsilon: 1));
    }
    expect(controller.offset, lessThan(controller.position.maxScrollExtent - 1));

    await tester.drag(find.byKey(const Key('chat_messages_list')), const Offset(0, -5000));
    await tester.pumpAndSettle();
    expect(controller.offset, moreOrLessEquals(controller.position.maxScrollExtent, epsilon: 1));

    streamed.add(_event('post-return-answer', EventKind.finalAnswer, _lines(20)));
    messagesController.add([...streamed]);
    await tester.pump();
    await tester.pump();
    await tester.pump();

    expect(controller.offset, moreOrLessEquals(controller.position.maxScrollExtent, epsilon: 1));
    expect(controller.position.isScrollingNotifier.value, isFalse);
  });

  testWidgets('session navigation cancels an inline message edit', (tester) async {
    final messages = [
      CanonicalEvent(
        id: 'editable-user',
        kind: EventKind.userMessage,
        text: 'editable prompt',
        timestamp: DateTime.utc(2026, 7, 18),
        metadata: const {
          'request_id': 'request-editable',
          'message_id': 'message-editable',
          'turn_id': 'turn-editable',
          'input_kind': 'root_turn',
          'replay_eligible': true,
          'attachments': [
            {
              'schemaVersion': 1,
              'id': 'existing-attachment',
              'safeName': 'notes.txt',
              'mimeType': 'text/plain',
              'sizeBytes': 12,
              'sha256': 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
              'kind': 'file',
              'mediaId': 'existing-media',
              'status': 'available',
            },
          ],
        },
      ),
    ];

    var editPickCalls = 0;
    await _pumpBrainActivityView(
      tester,
      agentCubit: agentCubit,
      sessionCubit: sessionCubit,
      sessionMessagesCubit: sessionMessagesCubit,
      capabilities: capabilities,
      messagesController: messagesController,
      initialMessages: messages,
      sessionId: 'session-1',
      pickEditAttachmentFiles: () async {
        editPickCalls += 1;
        return [
          InlineEditAttachmentSelection(
            name: 'new-note.txt',
            bytes: Uint8List.fromList(const [1, 2, 3]),
          ),
        ];
      },
    );
    await tester.pump();
    await tester.tap(find.byTooltip('Edit message'));
    await tester.pump();
    expect(find.byKey(const Key('inline_message_editor')), findsOneWidget);
    expect(
      find.byKey(
        const ValueKey('inline_edit_attachment_existing-attachment'),
      ),
      findsOneWidget,
    );
    await tester.tap(
      find.byKey(
        const ValueKey(
          'remove_inline_edit_attachment_existing-attachment',
        ),
      ),
    );
    await tester.pump();
    expect(
      find.byKey(
        const ValueKey('inline_edit_attachment_existing-attachment'),
      ),
      findsNothing,
    );
    await tester.tap(find.byKey(const Key('cancel_message_edit_button')));
    await tester.pump();
    expect(find.byKey(const ValueKey('user_file_attachment_existing-attachment')), findsOneWidget);

    await tester.tap(find.byTooltip('Edit message'));
    await tester.pump();
    expect(
      find.byKey(
        const ValueKey('inline_edit_attachment_existing-attachment'),
      ),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const Key('add_inline_edit_attachment')));
    await tester.pumpAndSettle();
    expect(editPickCalls, 1);
    expect(find.text('new-note.txt'), findsOneWidget);
    expect(find.text('Ready · new'), findsOneWidget);
    await _pumpBrainActivityView(
      tester,
      agentCubit: agentCubit,
      sessionCubit: sessionCubit,
      sessionMessagesCubit: sessionMessagesCubit,
      capabilities: capabilities,
      messagesController: messagesController,
      initialMessages: messages,
      sessionId: 'session-2',
    );
    await tester.pump();

    expect(find.byKey(const Key('inline_message_editor')), findsNothing);
    expect(find.text('editable prompt'), findsOneWidget);
  });

  testWidgets('live committed root shows replay actions without navigation', (
    tester,
  ) async {
    await _pumpBrainActivityView(
      tester,
      agentCubit: agentCubit,
      sessionCubit: sessionCubit,
      sessionMessagesCubit: sessionMessagesCubit,
      capabilities: capabilities,
      messagesController: messagesController,
      initialMessages: const [],
    );

    messagesController.add([
      CanonicalEvent(
        id: 'live-root',
        kind: EventKind.userMessage,
        text: 'live durable prompt',
        timestamp: DateTime.utc(2026, 9, 1),
        metadata: const {
          'request_id': 'request-live-root',
          'message_id': 'message-live-root',
          'turn_id': 'turn-live-root',
          'input_kind': 'root_turn',
          'replay_eligible': true,
        },
      ),
    ]);
    await tester.pump();

    expect(find.byKey(const Key('edit_message_button')), findsOneWidget);
    expect(find.byKey(const Key('retry_message_button')), findsOneWidget);
  });

  testWidgets('partial anchored history hides replay actions until tail', (
    tester,
  ) async {
    final root = CanonicalEvent(
      id: 'anchored-root',
      kind: EventKind.userMessage,
      text: 'not globally latest',
      timestamp: DateTime.utc(2026, 9, 1),
      metadata: const {
        'request_id': 'request-anchored-root',
        'message_id': 'message-anchored-root',
        'turn_id': 'turn-anchored-root',
        'input_kind': 'root_turn',
        'replay_eligible': true,
      },
    );
    await _pumpBrainActivityView(
      tester,
      agentCubit: agentCubit,
      sessionCubit: sessionCubit,
      sessionMessagesCubit: sessionMessagesCubit,
      capabilities: capabilities,
      messagesController: messagesController,
      initialMessages: [root],
      hasNewerHistory: true,
      onLoadNewerHistory: () async {},
    );
    await tester.pump();

    expect(find.byKey(const Key('edit_message_button')), findsNothing);
    expect(find.byKey(const Key('retry_message_button')), findsNothing);
  });

  testWidgets('completed compaction leaves replay actions on every eligible root', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1200, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    CanonicalEvent replayableUser(String id, DateTime timestamp) => CanonicalEvent(
      id: id,
      kind: EventKind.userMessage,
      text: id,
      timestamp: timestamp,
      metadata: {
        'request_id': 'request-$id',
        'message_id': 'message-$id',
        'turn_id': 'turn-$id',
        'input_kind': 'root_turn',
        'replay_eligible': true,
      },
    );
    final failedCompaction = CanonicalEvent(
      id: 'failed-compaction',
      kind: EventKind.informational,
      status: EventStatus.error,
      text: 'Context compaction failed',
      timestamp: DateTime.utc(2026, 7, 18, 0, 1),
      metadata: const {
        'compaction_event': true,
        'compaction_status': 'failed',
      },
    );
    final compaction = CanonicalEvent(
      id: 'compaction',
      kind: EventKind.informational,
      status: EventStatus.done,
      text: 'Context compacted',
      timestamp: DateTime.utc(2026, 7, 18, 0, 1),
      metadata: const {
        'compaction_event': true,
        'compaction_status': 'completed',
      },
    );

    await _pumpBrainActivityView(
      tester,
      agentCubit: agentCubit,
      sessionCubit: sessionCubit,
      sessionMessagesCubit: sessionMessagesCubit,
      capabilities: capabilities,
      messagesController: messagesController,
      initialMessages: [
        replayableUser('before-compaction', DateTime.utc(2026, 7, 18)),
        failedCompaction,
      ],
    );
    await tester.pump();

    expect(find.byTooltip('Edit message'), findsOneWidget);
    expect(find.byTooltip('Retry message'), findsOneWidget);

    messagesController.add([
      replayableUser('before-compaction', DateTime.utc(2026, 7, 18)),
      failedCompaction,
      compaction,
    ]);
    await tester.pump();
    await tester.pump();
    expect(find.byTooltip('Edit message'), findsOneWidget);
    expect(find.byTooltip('Retry message'), findsOneWidget);

    messagesController.add([
      replayableUser('before-compaction', DateTime.utc(2026, 7, 18)),
      failedCompaction,
      compaction,
      replayableUser('after-compaction', DateTime.utc(2026, 7, 18, 0, 2)),
    ]);
    await tester.pump();
    await tester.pump();

    expect(find.byTooltip('Edit message'), findsNWidgets(2));
    expect(find.byTooltip('Retry message'), findsNWidgets(2));
  });

  testWidgets('followed thinking and final answer growth minimally clears the composer', (tester) async {
    final thinking = CanonicalEvent(
      id: 'thinking-step-1',
      kind: EventKind.thinking,
      status: EventStatus.running,
      text: _lines(12),
      timestamp: DateTime(2026, 1, 1),
      sessionId: 'session-1',
      runId: 'run-1',
      modelStepId: 'step-1',
    );
    final initialMessages = [
      _event('user-1', EventKind.userMessage, 'current prompt'),
      for (var i = 0; i < 16; i += 1) _event('answer-$i', EventKind.finalAnswer, 'answer $i\nwith another line'),
      thinking,
    ];

    await _pumpBrainActivityView(
      tester,
      agentCubit: agentCubit,
      sessionCubit: sessionCubit,
      sessionMessagesCubit: sessionMessagesCubit,
      capabilities: capabilities,
      messagesController: messagesController,
      initialMessages: initialMessages,
      followLatestOnOpen: true,
    );
    await tester.pump();
    await tester.pump();

    final controller = _timelineController(tester);
    final initialOffset = controller.offset;
    final expandedThinking = thinking.copyWith(text: _lines(30));
    final messagesWithExpandedThinking = [
      ...initialMessages.sublist(0, initialMessages.length - 1),
      expandedThinking,
    ];

    messagesController.add(messagesWithExpandedThinking);
    await _pumpFrames(tester, 180);

    expect(find.textContaining('line 30'), findsOneWidget);
    expect(controller.offset, greaterThan(initialOffset));
    expect(_eventBottom(tester, 'thinking-step-1'), moreOrLessEquals(_visibleTimelineBottom(tester), epsilon: 1));

    final finalAnswer = _event('streaming-final', EventKind.finalAnswer, _lines(8));
    messagesController.add([...messagesWithExpandedThinking, finalAnswer]);
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 220));
    final finalInitialOffset = controller.offset;
    final finalInitialMaxExtent = controller.position.maxScrollExtent;

    messagesController.add([
      ...messagesWithExpandedThinking,
      finalAnswer.copyWith(text: _lines(30)),
    ]);
    await _pumpFrames(tester, 180);

    expect(controller.position.maxScrollExtent, greaterThan(finalInitialMaxExtent));
    expect(controller.offset, greaterThan(finalInitialOffset));
    expect(_eventBottom(tester, 'streaming-final'), moreOrLessEquals(_visibleTimelineBottom(tester), epsilon: 1));
    expect(controller.position.isScrollingNotifier.value, isFalse);
  });

  testWidgets('new agent events animate visually without moving the viewport', (tester) async {
    final initialMessages = [
      _event('user-1', EventKind.userMessage, 'current prompt'),
    ];
    await _pumpBrainActivityView(
      tester,
      agentCubit: agentCubit,
      sessionCubit: sessionCubit,
      sessionMessagesCubit: sessionMessagesCubit,
      capabilities: capabilities,
      messagesController: messagesController,
      initialMessages: initialMessages,
    );
    await tester.pump();

    final controller = _timelineController(tester);
    final initialOffset = controller.offset;
    final agentEvent = _event('animated-agent', EventKind.finalAnswer, 'new agent answer');
    messagesController.add([...initialMessages, agentEvent]);
    await tester.pump();

    final entrance = find.byKey(const ValueKey('agent-event-entrance:animated-agent'));
    final fade = find.descendant(
      of: entrance,
      matching: find.byWidgetPredicate(
        (widget) => widget is FadeTransition && widget.child is SlideTransition,
      ),
    );
    expect(tester.widget<FadeTransition>(fade).opacity.value, lessThan(1));
    expect(controller.offset, moreOrLessEquals(initialOffset, epsilon: 1));

    await tester.pump(const Duration(milliseconds: 110));
    final midpointOpacity = tester.widget<FadeTransition>(fade).opacity.value;
    expect(midpointOpacity, allOf(greaterThan(0), lessThan(1)));
    expect(controller.offset, moreOrLessEquals(initialOffset, epsilon: 1));

    await tester.pump(const Duration(milliseconds: 220));
    expect(fade, findsNothing, reason: 'completed events must leave opacity compositing');
    expect(find.descendant(of: entrance, matching: find.byType(SlideTransition)), findsNothing);

    final copyButton = find.descendant(of: entrance, matching: find.byTooltip('Copy'));
    final copyRect = tester.getRect(copyButton);
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: copyRect.center);
    await tester.pump();
    expect(tester.getRect(copyButton), copyRect);

    messagesController.add([
      ...initialMessages,
      agentEvent.copyWith(text: 'updated existing event'),
    ]);
    await tester.pump();
    expect(fade, findsNothing);
    expect(tester.getRect(copyButton), copyRect);
    expect(controller.offset, moreOrLessEquals(initialOffset, epsilon: 1));
    expect(controller.position.isScrollingNotifier.value, isFalse);
    await mouse.removePointer();
  });

  testWidgets('active follow moves a new agent event with bounded steps', (tester) async {
    final initialMessages = [
      _event('user-1', EventKind.userMessage, 'current prompt'),
      for (var i = 0; i < 16; i += 1) _event('answer-$i', EventKind.finalAnswer, 'answer $i\nwith another line'),
      _event('active-tail', EventKind.informational, 'active tail'),
    ];

    await _pumpBrainActivityView(
      tester,
      agentCubit: agentCubit,
      sessionCubit: sessionCubit,
      sessionMessagesCubit: sessionMessagesCubit,
      capabilities: capabilities,
      messagesController: messagesController,
      initialMessages: initialMessages,
      followLatestOnOpen: true,
    );
    await tester.pump();
    await tester.pump();

    final controller = _timelineController(tester);
    final initialOffset = controller.offset;
    messagesController.add([
      ...initialMessages,
      _event('animated-follow-answer', EventKind.finalAnswer, _lines(20)),
    ]);
    await tester.pump();

    final target = controller.position.maxScrollExtent;
    expect(target, greaterThan(initialOffset));
    var previous = controller.offset;
    var maxStep = 0.0;
    for (var frame = 0; frame < 180; frame += 1) {
      await tester.pump(const Duration(milliseconds: 16));
      final delta = (controller.offset - previous).abs();
      if (delta > maxStep) maxStep = delta;
      previous = controller.offset;
    }

    final moved = controller.offset - initialOffset;
    final catchUpBound = ConversationTailFollow.followCatchUpSharePerFrame * moved;
    expect(
      maxStep,
      lessThanOrEqualTo(
        (catchUpBound > ConversationTailFollow.maxFollowStepPx
                ? catchUpBound
                : ConversationTailFollow.maxFollowStepPx) +
            ConversationTailFollow.revealTolerance,
      ),
    );
    expect(controller.offset, moreOrLessEquals(controller.position.maxScrollExtent, epsilon: 1));
    expect(controller.position.isScrollingNotifier.value, isFalse);
  });

  testWidgets('renders fixed conversation activity bar above composer when activityEligible is true', (
    tester,
  ) async {
    final messages = [
      _event('user-1', EventKind.userMessage, 'run something'),
      CanonicalEvent(
        id: 'tool-shell',
        kind: EventKind.toolCall,
        status: EventStatus.running,
        tool: {
          'name': 'shell_execute',
          'input': {'command': 'ls', 'description': 'Listing directory content'},
        },
        timestamp: DateTime(2026, 1, 1),
      ),
    ];

    await _pumpBrainActivityView(
      tester,
      agentCubit: agentCubit,
      sessionCubit: sessionCubit,
      sessionMessagesCubit: sessionMessagesCubit,
      capabilities: capabilities,
      messagesController: messagesController,
      initialMessages: messages,
      activityEligible: true,
    );
    await tester.pump();

    expect(find.byKey(const Key('fixed_conversation_activity_bar')), findsOneWidget);
    expect(find.text('Listing directory content'), findsOneWidget);
  });

  testWidgets('the running status bar and composer frame are one continuous outline', (tester) async {
    await _pumpBrainActivityView(
      tester,
      agentCubit: agentCubit,
      sessionCubit: sessionCubit,
      sessionMessagesCubit: sessionMessagesCubit,
      capabilities: capabilities,
      messagesController: messagesController,
      initialMessages: [_event('user-1', EventKind.userMessage, 'run something')],
      activityEligible: true,
    );
    await tester.pump();

    final barRect = tester.getRect(find.byKey(const ValueKey('conversation_status_bar')));
    final composerRect = tester.getRect(find.byKey(const Key('composer_surface')));
    expect(barRect.left, closeTo(composerRect.left, 0.01));
    expect(barRect.right, closeTo(composerRect.right, 0.01));
    expect(barRect.bottom, closeTo(composerRect.top, 0.01));
    expect(tester.widget<ComposerSurface>(find.byKey(const Key('composer_surface'))).joinedTop, isTrue);
    expect(find.byKey(const Key('fixed_conversation_activity_bar')), findsOneWidget);
  });

  testWidgets('the waiting indicator keeps the bar visible while the Agent is idle', (
    tester,
  ) async {
    await _pumpBrainActivityView(
      tester,
      agentCubit: agentCubit,
      sessionCubit: sessionCubit,
      sessionMessagesCubit: sessionMessagesCubit,
      capabilities: capabilities,
      messagesController: messagesController,
      initialMessages: [_event('user-1', EventKind.userMessage, 'run something')],
      activityEligible: false,
      waitingIndicator: const SizedBox(key: Key('test_waiting_indicator')),
    );
    await tester.pump();

    expect(find.byKey(const Key('fixed_conversation_activity_bar')), findsOneWidget);
    expect(find.byKey(const Key('test_waiting_indicator')), findsOneWidget);
    expect(
      find.byKey(const Key('conversation_activity_progress')),
      findsNothing,
      reason: 'an idle Agent shows the indicator alone',
    );
  });

  testWidgets('two or more draft attachments show the count bar while the Agent is idle', (tester) async {
    final inputCubit = ConversationInputCubit(messagesCubit: sessionMessagesCubit);
    addTearDown(inputCubit.close);
    await _pumpBrainActivityView(
      tester,
      agentCubit: agentCubit,
      sessionCubit: sessionCubit,
      sessionMessagesCubit: sessionMessagesCubit,
      capabilities: capabilities,
      messagesController: messagesController,
      initialMessages: [_event('user-1', EventKind.userMessage, 'run something')],
      activityEligible: false,
      conversationInputCubit: inputCubit,
    );
    await tester.pump();
    expect(find.byKey(const Key('conversation_attachment_count')), findsNothing);

    Future<void> add(String name, int byte) async {
      unawaited(
        inputCubit.addDraftAttachment(
          name: name,
          bytes: Uint8List.fromList([byte]),
          source: DraftAttachmentSource.picker,
          capability: const Capability(supportsAttachments: true),
        ),
      );
      await tester.pump(const Duration(milliseconds: 1));
      await tester.pump();
    }

    await add('one.png', 1);
    expect(find.byKey(const Key('fixed_conversation_activity_bar')), findsNothing);
    await add('two.png', 2);
    expect(find.byKey(const Key('fixed_conversation_activity_bar')), findsOneWidget);
    expect(find.text('2 attachments'), findsOneWidget);
  });

  testWidgets('completion paint logs after the frame applying the matching idle revision (Stopping to Idle)', (
    tester,
  ) async {
    ConversationLatencyTrace.instance
      ..resetForTesting()
      ..enabled = true;
    final previousLevel = Logger.root.level;
    Logger.root.level = Level.ALL;
    final messages = <String>[];
    final subscription = Logger.root.onRecord.listen((record) {
      if (record.loggerName == ConversationLatencyTrace.loggerName) {
        messages.add(record.message);
      }
    });
    addTearDown(() async {
      Logger.root.level = previousLevel;
      await subscription.cancel();
      ConversationLatencyTrace.instance
        ..resetForTesting()
        ..enabled = ConversationLatencyTrace.defaultEnabled;
    });

    final trace = ConversationLatencyTrace.instance;
    final registry = SessionExecutionRegistry();
    final running = _executionSnapshot('session-1', SessionExecutionState.running, 1);
    trace.recordExecutionApply(registry.apply(running));

    final eligible = ValueNotifier<bool>(true);
    addTearDown(eligible.dispose);
    final snapshot = ValueNotifier<SessionExecutionSnapshot?>(running);
    addTearDown(snapshot.dispose);
    final timeline = [
      _event('user-1', EventKind.userMessage, 'run something'),
      CanonicalEvent(
        id: 'tool-shell',
        kind: EventKind.toolCall,
        status: EventStatus.running,
        tool: const {
          'name': 'shell_execute',
          'input': {'command': 'ls', 'description': 'Listing directory content'},
        },
        timestamp: DateTime(2026, 1, 1),
      ),
    ];

    await _pumpBrainActivityView(
      tester,
      agentCubit: agentCubit,
      sessionCubit: sessionCubit,
      sessionMessagesCubit: sessionMessagesCubit,
      capabilities: capabilities,
      messagesController: messagesController,
      initialMessages: timeline,
      activityEligible: true,
      activityEligibleNotifier: eligible,
      executionSnapshot: running,
      executionSnapshotNotifier: snapshot,
    );
    await tester.pump();
    expect(find.byKey(const Key('fixed_conversation_activity_bar')), findsOneWidget);
    expect(
      messages.where((message) => message.contains('marker=completion.paint')),
      isEmpty,
    );

    // Running → Stopping hides the bar before any idle arrives.
    final stopping = _executionSnapshot('session-1', SessionExecutionState.stopping, 2);
    trace.recordExecutionApply(registry.apply(stopping));
    snapshot.value = stopping;
    eligible.value = false;
    await tester.pump();
    await tester.pump();
    expect(find.byKey(const Key('fixed_conversation_activity_bar')), findsNothing);
    expect(
      messages.where((message) => message.contains('marker=completion.paint')),
      isEmpty,
    );

    // Stopping → Idle restores idle controls while eligibility stays false.
    final idle = _executionSnapshot('session-1', SessionExecutionState.idle, 3);
    trace.recordExecutionApply(registry.apply(idle));
    snapshot.value = idle;
    await tester.pump();
    await tester.pump();

    expect(find.byKey(const Key('fixed_conversation_activity_bar')), findsNothing);
    final paint = messages
        .where((message) => message.contains('marker=completion.paint'))
        .toList();
    expect(paint, hasLength(1));
    expect(paint.single, matches(RegExp(r'session_id=[0-9a-f]{8} ')));
    expect(paint.single, isNot(contains('session-1')));
    expect(paint.single, contains('revision=3'));
    expect(paint.single, contains('idle_to_paint_ms='));
    expect(paint.single, isNot(contains('payload')));

    await tester.pump();
    await tester.pump();
    expect(
      messages.where((message) => message.contains('marker=completion.paint')),
      hasLength(1),
    );
  });

  testWidgets('completion paint ignores an eligibility drop with no matching idle revision', (
    tester,
  ) async {
    ConversationLatencyTrace.instance
      ..resetForTesting()
      ..enabled = true;
    final previousLevel = Logger.root.level;
    Logger.root.level = Level.ALL;
    final messages = <String>[];
    final subscription = Logger.root.onRecord.listen((record) {
      if (record.loggerName == ConversationLatencyTrace.loggerName) {
        messages.add(record.message);
      }
    });
    addTearDown(() async {
      Logger.root.level = previousLevel;
      await subscription.cancel();
      ConversationLatencyTrace.instance
        ..resetForTesting()
        ..enabled = ConversationLatencyTrace.defaultEnabled;
    });

    final trace = ConversationLatencyTrace.instance;
    final registry = SessionExecutionRegistry();
    final running = _executionSnapshot('session-1', SessionExecutionState.running, 1);
    trace.recordExecutionApply(registry.apply(running));
    // A stale pending idle record exists, but the view never applied it.
    trace.recordExecutionApply(
      registry.apply(_executionSnapshot('session-1', SessionExecutionState.idle, 2)),
    );

    final eligible = ValueNotifier<bool>(true);
    addTearDown(eligible.dispose);
    await _pumpBrainActivityView(
      tester,
      agentCubit: agentCubit,
      sessionCubit: sessionCubit,
      sessionMessagesCubit: sessionMessagesCubit,
      capabilities: capabilities,
      messagesController: messagesController,
      initialMessages: [_event('user-1', EventKind.userMessage, 'run something')],
      activityEligible: true,
      activityEligibleNotifier: eligible,
      executionSnapshot: running,
      composerSessionId: 'session-other',
    );
    await tester.pump();
    expect(find.byKey(const Key('fixed_conversation_activity_bar')), findsNothing);

    eligible.value = false;
    await tester.pump();
    await tester.pump();
    await tester.pump();

    expect(
      messages.where((message) => message.contains('marker=completion.paint')),
      isEmpty,
    );
  });

  testWidgets('a short-circuited older-history request releases the prefetch latch', (tester) async {
    final notifier = ValueNotifier<List<CanonicalEvent>>([
      for (var i = 0; i < 30; i += 1) _event('row-$i', EventKind.finalAnswer, _lines(4)),
    ]);
    var calls = 0;

    await _pumpBrainActivityView(
      tester,
      agentCubit: agentCubit,
      sessionCubit: sessionCubit,
      sessionMessagesCubit: sessionMessagesCubit,
      capabilities: capabilities,
      messagesController: messagesController,
      initialMessages: notifier.value,
      messagesNotifier: notifier,
      followLatestOnOpen: true,
      hasOlderHistory: true,
      // The cubit short-circuits (navigation or a history load is pending) and
      // therefore never enters its older-history loading state.
      onLoadOlderHistory: () async {
        calls += 1;
      },
    );
    await tester.pump();
    await tester.pump();

    for (var attempt = 0; attempt < 10 && calls == 0; attempt += 1) {
      await tester.drag(find.byType(CustomScrollView), const Offset(0, 500));
      await tester.pump();
    }
    expect(calls, 1);

    await tester.drag(find.byType(CustomScrollView), const Offset(0, 500));
    await tester.pump();

    expect(
      calls,
      greaterThan(1),
      reason: 'a request that never reports loading must still release its latch',
    );
    notifier.dispose();
  });

  testWidgets('shorter refreshed timeline with a new user message keeps the anchor in range', (tester) async {
    final longerTimeline = [
      _event('old-user', EventKind.userMessage, 'old prompt'),
      for (var i = 0; i < 5; i += 1)
        _event('old-answer-$i', EventKind.finalAnswer, 'old answer $i'),
    ];
    await _pumpBrainActivityView(
      tester,
      agentCubit: agentCubit,
      sessionCubit: sessionCubit,
      sessionMessagesCubit: sessionMessagesCubit,
      capabilities: capabilities,
      messagesController: messagesController,
      initialMessages: longerTimeline,
      followLatestOnOpen: true,
    );
    await tester.pump();

    // A history refresh can replace the timeline with a shorter one whose user
    // row carries an id absent from the live list (misclassified as a new send).
    messagesController.add([
      _event('refreshed-user', EventKind.userMessage, 'refreshed prompt'),
      _event('refreshed-answer', EventKind.finalAnswer, 'refreshed answer'),
    ]);
    await tester.pump();
    await tester.pump();

    expect(tester.takeException(), isNull);
    final sliverCounts = tester
        .widgetList<SliverList>(
          find.descendant(
            of: find.byKey(const Key('conversation_timeline_scroll')),
            matching: find.byType(SliverList),
          ),
        )
        .map((sliver) => (sliver.delegate as SliverChildBuilderDelegate).childCount)
        .toList();
    expect(sliverCounts, hasLength(2));
    expect(sliverCounts.first, inInclusiveRange(0, 1));
    expect(sliverCounts.last, 2 - sliverCounts.first!);
    expect(find.byKey(const ValueKey('refreshed-user')), findsOneWidget);
  });

  testWidgets('empty refreshed timeline resets the anchor without a range error', (tester) async {
    final longerTimeline = [
      _event('old-user', EventKind.userMessage, 'old prompt'),
      for (var i = 0; i < 5; i += 1)
        _event('old-answer-$i', EventKind.finalAnswer, 'old answer $i'),
    ];
    await _pumpBrainActivityView(
      tester,
      agentCubit: agentCubit,
      sessionCubit: sessionCubit,
      sessionMessagesCubit: sessionMessagesCubit,
      capabilities: capabilities,
      messagesController: messagesController,
      initialMessages: longerTimeline,
      followLatestOnOpen: true,
    );
    await tester.pump();

    messagesController.add(const <CanonicalEvent>[]);
    await tester.pump();
    await tester.pump();

    expect(tester.takeException(), isNull);
    expect(find.byKey(const Key('chat_messages_list')), findsNothing);

    messagesController.add([
      _event('after-empty-user', EventKind.userMessage, 'after empty prompt'),
      _event('after-empty-answer', EventKind.finalAnswer, 'after empty answer'),
    ]);
    await tester.pump();
    await tester.pump();

    expect(tester.takeException(), isNull);
    expect(find.byKey(const ValueKey('after-empty-user')), findsOneWidget);
  });

  test('an unmeasured tail has a follow default but no seen tail state', () {
    final controller = ScrollController();
    addTearDown(controller.dispose);
    final follow = ConversationTailFollow(controller);
    final metrics = FixedScrollMetrics(
      minScrollExtent: null,
      maxScrollExtent: null,
      pixels: null,
      viewportDimension: null,
      axisDirection: AxisDirection.down,
      devicePixelRatio: 1,
    );
    expect(follow.isAtBottom, isTrue);
    expect(follow.measuredAtBottom(metrics), isNull);
  });

  testWidgets('a short conversation reports the timeline end once measured', (
    tester,
  ) async {
    final presence = _RecordingPresenceStore()
      ..setWindowVisible(true)
      ..reportConversationSurface(deviceId: 'd1', sessionId: 'session-1');
    addTearDown(presence.dispose);
    await _pumpBrainActivityView(
      tester,
      agentCubit: agentCubit,
      sessionCubit: sessionCubit,
      sessionMessagesCubit: sessionMessagesCubit,
      capabilities: capabilities,
      messagesController: messagesController,
      initialMessages: [_event('short-answer', EventKind.finalAnswer, 'short')],
      presence: presence,
    );
    await tester.pump();
    await tester.pump();

    expect(presence.presence.atEnd, isTrue);
    expect(presence.reportedTails, contains(true));
  });

  testWidgets('a scroll notification before measurement never reports the end', (
    tester,
  ) async {
    final presence = _RecordingPresenceStore()
      ..setWindowVisible(true)
      ..reportConversationSurface(deviceId: 'd1', sessionId: 'session-1');
    addTearDown(presence.dispose);
    await _pumpBrainActivityView(
      tester,
      agentCubit: agentCubit,
      sessionCubit: sessionCubit,
      sessionMessagesCubit: sessionMessagesCubit,
      capabilities: capabilities,
      messagesController: messagesController,
      initialMessages: [_event('short-answer', EventKind.finalAnswer, 'short')],
      presence: presence,
    );
    await tester.pump();
    await tester.pump();
    expect(presence.presence.atEnd, isTrue);
    presence.reportedTails.clear();

    final scrollContext = tester.element(
      find.byKey(const Key('conversation_timeline_scroll')),
    );
    ScrollMetricsNotification(
      metrics: FixedScrollMetrics(
        minScrollExtent: null,
        maxScrollExtent: null,
        pixels: null,
        viewportDimension: null,
        axisDirection: AxisDirection.down,
        devicePixelRatio: 1,
      ),
      context: scrollContext,
    ).dispatch(scrollContext);
    await tester.pump();

    expect(presence.reportedTails, isEmpty);
  });

  testWidgets('a nested content scrollable never reports the timeline tail', (
    tester,
  ) async {
    final presence = _RecordingPresenceStore()
      ..setWindowVisible(true)
      ..reportConversationSurface(deviceId: 'd1', sessionId: 'session-1');
    addTearDown(presence.dispose);
    final longLine = List.filled(300, 'identifier').join(' + ');
    await _pumpBrainActivityView(
      tester,
      agentCubit: agentCubit,
      sessionCubit: sessionCubit,
      sessionMessagesCubit: sessionMessagesCubit,
      capabilities: capabilities,
      messagesController: messagesController,
      initialMessages: [
        _event(
          'code-answer',
          EventKind.finalAnswer,
          '```dart\nfinal value = $longLine;\n```',
        ),
      ],
      presence: presence,
    );
    await tester.pump();
    await tester.pump();
    expect(presence.presence.atEnd, isTrue);
    final nested = find.descendant(
      of: find.byKey(const Key('conversation_timeline_scroll')),
      matching: find.byType(SingleChildScrollView),
    );
    expect(nested, findsWidgets);
    final nestedScrollable = find.descendant(
      of: nested.first,
      matching: find.byType(Scrollable),
    );
    expect(nestedScrollable, findsOneWidget);
    final nestedPosition = tester.state<ScrollableState>(nestedScrollable).position;
    expect(nestedPosition.pixels, 0);
    presence.reportedTails.clear();

    await tester.drag(nested.first, const Offset(-200, 0));
    await tester.pumpAndSettle();

    expect(nestedPosition.pixels, greaterThan(0));
    expect(presence.reportedTails, isEmpty);
  });

  testWidgets('switching conversations keeps the new tail unknown until measured', (
    tester,
  ) async {
    final presence = _RecordingPresenceStore()
      ..setWindowVisible(true)
      ..reportConversationSurface(deviceId: 'd1', sessionId: 'session-1');
    addTearDown(presence.dispose);
    await _pumpBrainActivityView(
      tester,
      agentCubit: agentCubit,
      sessionCubit: sessionCubit,
      sessionMessagesCubit: sessionMessagesCubit,
      capabilities: capabilities,
      messagesController: messagesController,
      initialMessages: [_event('first-answer', EventKind.finalAnswer, 'first')],
      presence: presence,
    );
    await tester.pump();
    await tester.pump();
    expect(presence.presence.atEnd, isTrue);

    presence.reportConversationSurface(deviceId: 'd1', sessionId: 'session-2');
    expect(presence.presence.atEnd, isNull);
    presence.reportedTails.clear();

    await _pumpBrainActivityView(
      tester,
      agentCubit: agentCubit,
      sessionCubit: sessionCubit,
      sessionMessagesCubit: sessionMessagesCubit,
      capabilities: capabilities,
      messagesController: messagesController,
      initialMessages: const [],
      sessionId: 'session-2',
      presence: presence,
    );
    await tester.pump();
    await tester.pump();
    expect(presence.presence.atEnd, isNull);
    expect(presence.reportedTails, isEmpty);

    messagesController.add([
      _event('second-answer', EventKind.finalAnswer, 'short second'),
    ]);
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(presence.presence.atEnd, isTrue);
    expect(presence.reportedTails, contains(true));
  });
}

Future<void> _pumpFrames(WidgetTester tester, [int frames = 60]) async {
  for (var frame = 0; frame < frames; frame += 1) {
    await tester.pump(const Duration(milliseconds: 16));
  }
}

Future<void> _pumpBrainActivityView(
  WidgetTester tester, {
  required TestDeviceCubit agentCubit,
  required SessionCubit sessionCubit,
  required SessionMessagesCubit sessionMessagesCubit,
  required DeviceCapabilitiesStore capabilities,
  required StreamController<List<CanonicalEvent>> messagesController,
  required List<CanonicalEvent> initialMessages,
  String sessionId = 'session-1',
  String? composerSessionId,
  bool activityEligible = false,
  ValueNotifier<bool>? activityEligibleNotifier,
  SessionExecutionSnapshot? executionSnapshot,
  ValueNotifier<SessionExecutionSnapshot?>? executionSnapshotNotifier,
  String? initialViewportAnchorEventId,
  bool followLatestOnOpen = false,
  ValueChanged<String>? onViewportAnchorChanged,
  bool hasOlderHistory = false,
  Future<void> Function()? onLoadOlderHistory,
  bool hasNewerHistory = false,
  Future<void> Function()? onLoadNewerHistory,
  Future<void> Function(String eventId)? onLoadAnchoredHistory,
  ValueNotifier<List<CanonicalEvent>>? messagesNotifier,
  Future<List<InlineEditAttachmentSelection>> Function()? pickEditAttachmentFiles,
  Widget? waitingIndicator,
  ConversationInputCubit? conversationInputCubit,
  NotificationPresenceStore? presence,
}) {
  Widget buildView(
    List<CanonicalEvent> messages,
    bool activity,
    SessionExecutionSnapshot? snapshot,
  ) => BrainActivityView(
    messagesStream: messagesController.stream,
    initialMessages: messages,
    onSendMessage: (_, {intent = MessageDeliveryIntent.auto, sendStamp}) {},
    sessionId: sessionId,
    composerSessionId: composerSessionId ?? sessionId,
    activityEligible: activity,
    executionSnapshot: snapshot,
    initialViewportAnchorEventId: initialViewportAnchorEventId,
    followLatestOnOpen: followLatestOnOpen,
    onViewportAnchorChanged: onViewportAnchorChanged,
    hasOlderHistory: hasOlderHistory,
    onLoadOlderHistory: onLoadOlderHistory,
    hasNewerHistory: hasNewerHistory,
    onLoadNewerHistory: onLoadNewerHistory,
    onLoadAnchoredHistory: onLoadAnchoredHistory,
    pickEditAttachmentFiles: pickEditAttachmentFiles,
    waitingIndicator: waitingIndicator,
    visualState: ConversationVisualState.activeSession,
  );

  Widget buildWithMessages(
    SessionExecutionSnapshot? snapshot,
    bool activity,
  ) => messagesNotifier == null
      ? buildView(initialMessages, activity, snapshot)
      : ValueListenableBuilder<List<CanonicalEvent>>(
          valueListenable: messagesNotifier,
          builder: (_, messages, _) => buildView(messages, activity, snapshot),
        );

  Widget buildFor(SessionExecutionSnapshot? snapshot) =>
      activityEligibleNotifier == null
      ? buildWithMessages(snapshot, activityEligible)
      : ValueListenableBuilder<bool>(
          valueListenable: activityEligibleNotifier,
          builder: (_, activity, _) => buildWithMessages(snapshot, activity),
        );

  final Widget activityTree = executionSnapshotNotifier == null
      ? buildFor(executionSnapshot)
      : ValueListenableBuilder<SessionExecutionSnapshot?>(
          valueListenable: executionSnapshotNotifier,
          builder: (_, snapshot, _) => buildFor(snapshot),
        );

  final Widget trackedTree = presence == null
      ? activityTree
      : Provider<NotificationPresenceStore>.value(
          value: presence,
          child: activityTree,
        );

  return pumpTestApp(
    tester,
    agentCubit: agentCubit,
    sessionCubit: sessionCubit,
    sessionMessagesCubit: sessionMessagesCubit,
    conversationInputCubit: conversationInputCubit,
    capabilities: capabilities,
    child: SizedBox(
      width: 800,
      height: 600,
      child: trackedTree,
    ),
  );
}

SessionExecutionSnapshot _executionSnapshot(
  String sessionId,
  SessionExecutionState state,
  int revision,
) => SessionExecutionSnapshot(
  sessionId: sessionId,
  state: state,
  workItemId: state == SessionExecutionState.idle ? null : 'work-1',
  requestId: state == SessionExecutionState.idle ? null : 'request-1',
  revision: revision,
  updatedAt: DateTime.utc(2026, 7, 15, 10),
);

CanonicalEvent _event(
  String id,
  EventKind kind,
  String text, {
  String? eventId,
}) {
  return CanonicalEvent(
    id: id,
    kind: kind,
    text: text,
    timestamp: DateTime(2026, 1, 1),
    eventId: eventId,
  );
}

ScrollController _timelineController(WidgetTester tester) {
  return tester.widget<CustomScrollView>(find.byType(CustomScrollView)).controller!;
}

String _topVisibleKnownEvent(
  WidgetTester tester,
  Iterable<String> eventIds,
) {
  final visibleTop = tester.getTopLeft(find.byKey(const Key('chat_messages_list'))).dy + 48;
  final visibleBottom = _visibleTimelineBottom(tester);
  final candidates = <(String, double)>[];
  for (final eventId in eventIds) {
    final finder = find.byKey(ValueKey(eventId));
    if (finder.evaluate().isEmpty) continue;
    final rect = tester.getRect(finder);
    if (rect.bottom <= visibleTop || rect.top >= visibleBottom) continue;
    candidates.add((eventId, rect.top));
  }
  candidates.sort((left, right) => left.$2.compareTo(right.$2));
  return candidates.first.$1;
}

double _eventBottom(WidgetTester tester, String eventId) {
  return tester.getBottomLeft(find.byKey(ValueKey(eventId))).dy;
}

double _visibleTimelineBottom(WidgetTester tester) {
  return tester.getTopLeft(find.byType(ConversationInputPanel)).dy - 12;
}

String _lines(int count) => List.generate(
  count,
  (index) => 'line ${index + 1}',
).join('  \n');
