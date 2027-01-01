import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/domain/models/message_delivery_intent.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/conversation_visual_state.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_messages_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/screens/brain_activity_view.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/conversation_input_panel.dart';
import 'package:sanad_client/features/devices/data/device_connection_coordinator.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/devices/domain/stores/device_capabilities_store.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_state.dart';
import 'package:sanad_client/utils/app_platform.dart';

import '../helpers/fake_conversation_repository.dart';
import '../helpers/fake_device_preferences_repository.dart';
import '../helpers/fake_device_repository.dart';
import '../helpers/fake_socket.dart';
import '../helpers/pump_app.dart';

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
    AppPlatform.overrideIsDesktop = false;
    AppPlatform.overrideIsMobile = true;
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
    AppPlatform.overrideIsDesktop = null;
    AppPlatform.overrideIsMobile = null;
    await messagesController.close();
    await sessionMessagesCubit.close();
    await sessionCubit.close();
    await agentCubit.close();
    capabilities.dispose();
    resolver.dispose();
    await conversationRepository.dispose();
    socket.dispose();
  });

  testWidgets('keyboard inset pins a tail-following timeline above the composer', (tester) async {
    _configureTestView(tester);
    final messages = _conversation(30);
    await _pumpTimeline(
      tester,
      agentCubit: agentCubit,
      sessionCubit: sessionCubit,
      sessionMessagesCubit: sessionMessagesCubit,
      capabilities: capabilities,
      messagesController: messagesController,
      initialMessages: messages,
    );
    await _pumpFrames(tester, 3);

    final controller = _timelineController(tester);
    expect(controller.position.maxScrollExtent - controller.offset, lessThanOrEqualTo(1));

    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    await _pumpFrames(tester, 8);

    expect(tester.takeException(), isNull);
    expect(_composerBottom(tester), lessThanOrEqualTo(300));
    expect(controller.position.maxScrollExtent, greaterThan(0));
    expect(controller.offset, moreOrLessEquals(controller.position.maxScrollExtent, epsilon: 1));
    expect(_eventBottom(tester, messages.last.id), lessThanOrEqualTo(_composerTop(tester) + 0.5));
  });

  testWidgets('keyboard inset does not jump a scrolled-up reader and closing it stays anchored', (tester) async {
    _configureTestView(tester);
    final messages = _conversation(30);
    await _pumpTimeline(
      tester,
      agentCubit: agentCubit,
      sessionCubit: sessionCubit,
      sessionMessagesCubit: sessionMessagesCubit,
      capabilities: capabilities,
      messagesController: messagesController,
      initialMessages: messages,
      followLatestOnOpen: false,
      initialViewportAnchorEventId: 'answer-5',
    );
    await _pumpFrames(tester, 3);

    final controller = _timelineController(tester);
    expect(controller.offset, lessThan(controller.position.maxScrollExtent - 10));

    final visible = _topVisibleMessage(tester, messages.map((event) => event.id));
    final beforeTop = tester.getTopLeft(find.byKey(ValueKey(visible))).dy;
    final beforeOffset = controller.offset;

    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    await _pumpFrames(tester, 8);

    expect(tester.takeException(), isNull);
    expect(_composerBottom(tester), lessThanOrEqualTo(300));
    expect(controller.offset, moreOrLessEquals(beforeOffset, epsilon: 1));
    expect(find.byKey(ValueKey(visible)), findsOneWidget);
    expect(tester.getTopLeft(find.byKey(ValueKey(visible))).dy, moreOrLessEquals(beforeTop, epsilon: 1));

    tester.view.resetViewInsets();
    await _pumpFrames(tester, 8);

    expect(tester.takeException(), isNull);
    expect(_composerBottom(tester), moreOrLessEquals(600, epsilon: 1));
    expect(controller.offset, moreOrLessEquals(beforeOffset, epsilon: 1));
    expect(tester.getTopLeft(find.byKey(ValueKey(visible))).dy, moreOrLessEquals(beforeTop, epsilon: 1));
  });

  testWidgets('closing the keyboard restores the composer and keeps the tail visible', (tester) async {
    _configureTestView(tester);
    final messages = _conversation(30);
    await _pumpTimeline(
      tester,
      agentCubit: agentCubit,
      sessionCubit: sessionCubit,
      sessionMessagesCubit: sessionMessagesCubit,
      capabilities: capabilities,
      messagesController: messagesController,
      initialMessages: messages,
    );
    await _pumpFrames(tester, 3);

    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    await _pumpFrames(tester, 8);
    expect(_composerBottom(tester), lessThanOrEqualTo(300));
    expect(_eventBottom(tester, messages.last.id), lessThanOrEqualTo(_composerTop(tester) + 0.5));

    tester.view.resetViewInsets();
    await _pumpFrames(tester, 8);

    expect(tester.takeException(), isNull);
    expect(_composerBottom(tester), moreOrLessEquals(600, epsilon: 1));
    final controller = _timelineController(tester);
    expect(controller.offset, lessThanOrEqualTo(controller.position.maxScrollExtent + 0.5));
    expect(_eventBottom(tester, messages.last.id), lessThanOrEqualTo(_composerTop(tester) + 0.5));
  });

  testWidgets('streamed content follows the tail while the keyboard is open', (tester) async {
    _configureTestView(tester);
    final messages = _conversation(30);
    await _pumpTimeline(
      tester,
      agentCubit: agentCubit,
      sessionCubit: sessionCubit,
      sessionMessagesCubit: sessionMessagesCubit,
      capabilities: capabilities,
      messagesController: messagesController,
      initialMessages: messages,
    );
    await _pumpFrames(tester, 3);

    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    await _pumpFrames(tester, 8);
    expect(_composerBottom(tester), lessThanOrEqualTo(300));

    final streamed = [...messages, _event('streamed-answer', EventKind.finalAnswer, _lines(6))];
    messagesController.add(streamed);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 320));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(_composerBottom(tester), lessThanOrEqualTo(300));
    final controller = _timelineController(tester);
    expect(controller.offset, moreOrLessEquals(controller.position.maxScrollExtent, epsilon: 1));
    expect(_eventBottom(tester, 'streamed-answer'), lessThanOrEqualTo(_composerTop(tester) + 0.5));
  });

  testWidgets('New Conversation keeps its focused input above the keyboard without timeline logic', (
    tester,
  ) async {
    _configureTestView(tester);
    await _pumpNewConversationTimeline(
      tester,
      agentCubit: agentCubit,
      sessionCubit: sessionCubit,
      sessionMessagesCubit: sessionMessagesCubit,
      capabilities: capabilities,
    );
    await _pumpFrames(tester, 2);
    final chatField = find.byKey(const Key('chat_input'));
    expect(tester.widget<TextField>(chatField).focusNode!.hasFocus, isTrue);

    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    await _pumpFrames(tester, 8);

    expect(tester.takeException(), isNull);
    expect(tester.getBottomLeft(chatField).dy, lessThanOrEqualTo(300));
    expect(tester.widget<TextField>(chatField).focusNode!.hasFocus, isTrue);
  });

  testWidgets('dragging while the keyboard is visible keeps focus and removing the inset keeps layout intact', (
    tester,
  ) async {
    AppPlatform.overrideIsDesktop = false;
    AppPlatform.overrideIsMobile = true;
    _configureTestView(tester);
    final messages = _conversation(30);
    await _pumpTimeline(
      tester,
      agentCubit: agentCubit,
      sessionCubit: sessionCubit,
      sessionMessagesCubit: sessionMessagesCubit,
      capabilities: capabilities,
      messagesController: messagesController,
      initialMessages: messages,
    );
    await _pumpFrames(tester, 3);

    final chatField = find.byKey(const Key('chat_input'));
    final chatFocusNode = tester.widget<TextField>(chatField).focusNode!;
    await tester.tap(chatField);
    await tester.pump();
    expect(chatFocusNode.hasFocus, isTrue);
    expect(tester.testTextInput.hasAnyClients, isTrue);

    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    await _pumpFrames(tester, 8);
    expect(_composerBottom(tester), lessThanOrEqualTo(300));
    expect(chatFocusNode.hasFocus, isTrue);

    await tester.drag(find.byKey(const Key('chat_messages_list')), const Offset(0, -80));
    await tester.pump();
    expect(chatFocusNode.hasFocus, isTrue, reason: 'scrolling with the keyboard open never dismisses it');
    expect(tester.testTextInput.hasAnyClients, isTrue);

    tester.view.resetViewInsets();
    await _pumpFrames(tester, 8);
    expect(tester.takeException(), isNull);
    expect(_composerBottom(tester), moreOrLessEquals(600, epsilon: 1));
  });

  testWidgets('desktop keyboard inset keeps main layout without the mobile tail pin', (tester) async {
    AppPlatform.overrideIsDesktop = true;
    AppPlatform.overrideIsMobile = false;
    _configureTestView(tester);
    final messages = _conversation(30);
    await _pumpTimeline(
      tester,
      agentCubit: agentCubit,
      sessionCubit: sessionCubit,
      sessionMessagesCubit: sessionMessagesCubit,
      capabilities: capabilities,
      messagesController: messagesController,
      initialMessages: messages,
    );
    await _pumpFrames(tester, 3);

    final controller = _timelineController(tester);
    final beforeOffset = controller.offset;
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    await _pumpFrames(tester, 8);

    expect(tester.takeException(), isNull);
    expect(_composerBottom(tester), lessThanOrEqualTo(300));
    expect(
      controller.offset,
      moreOrLessEquals(beforeOffset, epsilon: 1),
      reason: 'desktop keeps main behavior: keyboard-driven viewport shrink does not pin the tail',
    );
    expect(controller.position.maxScrollExtent, greaterThan(controller.offset + 1));
  });

  testWidgets('incremental keyboard inset changes keep a tail-following timeline pinned', (tester) async {
    _configureTestView(tester);
    final messages = _conversation(30);
    await _pumpTimeline(
      tester,
      agentCubit: agentCubit,
      sessionCubit: sessionCubit,
      sessionMessagesCubit: sessionMessagesCubit,
      capabilities: capabilities,
      messagesController: messagesController,
      initialMessages: messages,
    );
    await _pumpFrames(tester, 3);

    final controller = _timelineController(tester);
    for (final inset in [300.0, 150.0, 0.0, 300.0]) {
      tester.view.viewInsets = FakeViewPadding(bottom: inset);
      await _pumpFrames(tester, 8);
      expect(tester.takeException(), isNull);
      expect(_composerBottom(tester), lessThanOrEqualTo(600 - inset + 0.5));
      expect(controller.offset, moreOrLessEquals(controller.position.maxScrollExtent, epsilon: 1));
      expect(_eventBottom(tester, messages.last.id), lessThanOrEqualTo(_composerTop(tester) + 0.5));
    }
  });

  testWidgets('phone frame keeps 8 pt edges, a 28 pt bottom gap on a home indicator, and a constant 48 pt row', (tester) async {
    _configureTestView(tester);
    tester.view.physicalSize = const Size(390, 844);
    tester.view.padding = const FakeViewPadding(bottom: 34);
    tester.view.viewPadding = const FakeViewPadding(bottom: 34);
    addTearDown(tester.view.resetPadding);
    addTearDown(tester.view.resetViewPadding);
    final messages = _conversation(3);
    await _pumpTimeline(
      tester,
      agentCubit: agentCubit,
      sessionCubit: sessionCubit,
      sessionMessagesCubit: sessionMessagesCubit,
      capabilities: capabilities,
      messagesController: messagesController,
      initialMessages: messages,
      width: 390,
      height: 844,
    );
    await _pumpFrames(tester, 3);

    final surface = find.byKey(const Key('composer_surface'));
    final closed = tester.getRect(surface);
    expect(closed.left, 8);
    expect(390 - closed.right, 8);
    expect(844 - closed.bottom, closeTo(28, 0.01), reason: '28 pt gap leaves the home indicator free');
    final surfaceDecoration =
        tester.widget<Container>(
              find.descendant(of: surface, matching: find.byType(Container)).first,
            ).decoration!
            as BoxDecoration;
    expect(surfaceDecoration.borderRadius, const BorderRadius.all(Radius.circular(26)));
    // The old inner card border is gone: only the shared surface draws a frame.
    // Compact icon-only controls may still own a 36 pt bordered chip, so match
    // only a card-sized bordered container inside the surface.
    final surfaceWidth = tester.getSize(surface).width;
    final legacyInnerCards = find
        .descendant(of: surface, matching: find.byType(Container))
        .evaluate()
        .where((element) {
          final widget = element.widget as Container;
          final decoration = widget.decoration;
          if (decoration is! BoxDecoration) return false;
          if (decoration.border == null) return false;
          if (decoration.borderRadius != const BorderRadius.all(Radius.circular(12))) {
            return false;
          }
          final renderObject = element.renderObject;
          return renderObject is RenderBox && renderObject.size.width > surfaceWidth - 24;
        });
    expect(legacyInnerCards, isEmpty);
    final row = find.byKey(const Key('composer_bottom_row'));
    expect(tester.getSize(row).height, 48);
    final inputHeight = tester.getSize(find.byKey(const Key('chat_input'))).height;

    // At an intermediate IME frame Flutter still reports part of the inset.
    // The card already sits at its 28 pt rest distance from the screen
    // bottom, so only 18 pt of it remains above the keyboard's top edge.
    tester.view.padding = const FakeViewPadding(bottom: 24);
    tester.view.viewInsets = const FakeViewPadding(bottom: 10);
    await _pumpFrames(tester, 8);
    expect(844 - 10 - tester.getRect(surface).bottom, closeTo(18, 0.01));

    // Keyboard opens: the home-indicator area drops out, the body shrinks, and
    // the frame leaves the same 8 pt above the keyboard.
    tester.view.padding = const FakeViewPadding();
    tester.view.viewPadding = const FakeViewPadding();
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    await _pumpFrames(tester, 8);

    expect(tester.takeException(), isNull);
    final open = tester.getRect(surface);
    expect(844 - 300 - open.bottom, closeTo(8, 0.01));
    expect(tester.getSize(row).height, 48);
    expect(tester.getSize(find.byKey(const Key('chat_input'))).height, inputHeight);
  });

  testWidgets('composer bottom gap follows the real bottom inset', (tester) async {
    _configureTestView(tester);
    addTearDown(tester.view.resetPadding);
    addTearDown(tester.view.resetViewPadding);
    final messages = _conversation(3);
    for (final (inset, gap) in [(0.0, 8.0), (24.0, 24.0), (34.0, 28.0), (48.0, 48.0)]) {
      tester.view.padding = FakeViewPadding(bottom: inset);
      tester.view.viewPadding = FakeViewPadding(bottom: inset);
      await _pumpTimeline(
        tester,
        agentCubit: agentCubit,
        sessionCubit: sessionCubit,
        sessionMessagesCubit: sessionMessagesCubit,
        capabilities: capabilities,
        messagesController: messagesController,
        initialMessages: messages,
      );
      await _pumpFrames(tester, 3);
      final surface = find.byKey(const Key('composer_surface'));
      expect(
        tester.getRect(surface).bottom,
        closeTo(600 - gap, 0.01),
        reason: 'inset $inset leaves a $gap pt gap below the composer',
      );
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('closing the keyboard settles the composer in one motion at dpr 3', (tester) async {
    _configureTestView(tester);
    const dpr = 3.0;
    const logicalWidth = 390.0;
    const logicalHeight = 844.0;
    const safeArea = 34.0;
    tester.view.devicePixelRatio = dpr;
    tester.view.physicalSize = const Size(logicalWidth * dpr, logicalHeight * dpr);
    tester.view.viewPadding = const FakeViewPadding(bottom: safeArea * dpr);
    tester.view.padding = const FakeViewPadding(bottom: safeArea * dpr);
    addTearDown(tester.view.resetPadding);
    addTearDown(tester.view.resetViewPadding);
    final messages = _conversation(3);
    await _pumpTimeline(
      tester,
      agentCubit: agentCubit,
      sessionCubit: sessionCubit,
      sessionMessagesCubit: sessionMessagesCubit,
      capabilities: capabilities,
      messagesController: messagesController,
      initialMessages: messages,
      width: logicalWidth,
      height: logicalHeight,
    );
    await _pumpFrames(tester, 3);
    final surface = find.byKey(const Key('composer_surface'));

    final distances = <double>[];
    for (final inset in [336.0, 300, 250, 100, 60, 34, 28, 20, 12, 5, 1, 0]) {
      // iOS keeps viewPadding at the home-indicator inset while padding is
      // what the keyboard has not yet covered: max(0, safeArea - inset).
      tester.view.viewInsets = FakeViewPadding(bottom: inset * dpr);
      tester.view.padding = FakeViewPadding(bottom: (safeArea - inset > 0 ? safeArea - inset : 0) * dpr);
      await _pumpFrames(tester, 8);
      expect(tester.takeException(), isNull);
      final distance = logicalHeight - tester.getRect(surface).bottom;
      distances.add(distance);
      expect(
        distance,
        closeTo(inset > 20 ? inset + 8 : 28, 0.01),
        reason: 'at inset $inset the composer is ${inset > 20 ? '8 pt above the keyboard' : 'at its 28 pt rest place'}',
      );
    }
    for (var index = 1; index < distances.length; index += 1) {
      expect(distances[index], lessThanOrEqualTo(distances[index - 1] + 0.01), reason: 'composer rises while closing');
      expect(distances[index], greaterThanOrEqualTo(28 - 0.01), reason: 'composer overshoots its rest place');
    }
    expect(distances.last, closeTo(28, 0.01));
    expect(distances[distances.length - 2] - distances.last, lessThanOrEqualTo(1.01), reason: 'no jump at inset 0');
  });

  testWidgets('cached panel follows the inset steps without a rebuilding parent (dpr 3)', (tester) async {
    _configureTestView(tester);
    const dpr = 3.0;
    const logicalHeight = 844.0;
    const safeArea = 34.0;
    tester.view.devicePixelRatio = dpr;
    tester.view.physicalSize = const Size(390 * dpr, logicalHeight * dpr);
    tester.view.viewPadding = const FakeViewPadding(bottom: safeArea * dpr);
    tester.view.padding = const FakeViewPadding(bottom: safeArea * dpr);
    addTearDown(tester.view.resetPadding);
    addTearDown(tester.view.resetViewPadding);
    // One cached widget instance below the Scaffold, with no LayoutBuilder or
    // MediaQuery-reading ancestor: only the panel's own dependencies can
    // rebuild it while the inset steps through opening and closing.
    await pumpTestApp(
      tester,
      agentCubit: agentCubit,
      sessionCubit: sessionCubit,
      sessionMessagesCubit: sessionMessagesCubit,
      capabilities: capabilities,
      child: Stack(
        children: [
          Positioned(
            bottom: 0,
            left: 0,
            right: 0,
            child: ConversationInputPanel(onSendMessage: (_, {intent = MessageDeliveryIntent.auto, sendStamp}) {}),
          ),
        ],
      ),
    );
    await _pumpFrames(tester, 3);
    final surface = find.byKey(const Key('composer_surface'));
    expect(surface, findsOneWidget);

    for (final inset in [0.0, 60, 300, 336, 100, 34, 20, 10, 1, 0]) {
      tester.view.viewInsets = FakeViewPadding(bottom: inset * dpr);
      tester.view.padding = FakeViewPadding(bottom: (safeArea - inset > 0 ? safeArea - inset : 0) * dpr);
      await _pumpFrames(tester, 8);
      expect(tester.takeException(), isNull);
      expect(
        logicalHeight - tester.getRect(surface).bottom,
        closeTo(inset > 20 ? inset + 8 : 28, 0.01),
        reason: 'cached panel at inset $inset',
      );
    }
  });
}

void _configureTestView(WidgetTester tester) {
  tester.view.physicalSize = const Size(800, 600);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetViewInsets);
}

Future<void> _pumpTimeline(
  WidgetTester tester, {
  required TestDeviceCubit agentCubit,
  required SessionCubit sessionCubit,
  required SessionMessagesCubit sessionMessagesCubit,
  required DeviceCapabilitiesStore capabilities,
  required StreamController<List<CanonicalEvent>> messagesController,
  required List<CanonicalEvent> initialMessages,
  bool followLatestOnOpen = true,
  String? initialViewportAnchorEventId,
  double width = 800,
  double height = 600,
}) async {
  await pumpTestApp(
    tester,
    agentCubit: agentCubit,
    sessionCubit: sessionCubit,
    sessionMessagesCubit: sessionMessagesCubit,
    capabilities: capabilities,
    child: SizedBox(
      width: width,
      height: height,
      child: BrainActivityView(
        messagesStream: messagesController.stream,
        initialMessages: initialMessages,
        onSendMessage: (_, {intent = MessageDeliveryIntent.auto, sendStamp}) {},
        sessionId: 'session-1',
        composerSessionId: 'session-1',
        initialViewportAnchorEventId: initialViewportAnchorEventId,
        followLatestOnOpen: followLatestOnOpen,
        visualState: ConversationVisualState.activeSession,
      ),
    ),
  );
  await tester.pump();
  await tester.pump();
}

Future<void> _pumpNewConversationTimeline(
  WidgetTester tester, {
  required TestDeviceCubit agentCubit,
  required SessionCubit sessionCubit,
  required SessionMessagesCubit sessionMessagesCubit,
  required DeviceCapabilitiesStore capabilities,
}) async {
  await pumpTestApp(
    tester,
    agentCubit: agentCubit,
    sessionCubit: sessionCubit,
    sessionMessagesCubit: sessionMessagesCubit,
    capabilities: capabilities,
    child: SizedBox(
      width: 800,
      height: 600,
      child: BrainActivityView(
        onSendMessage: (_, {intent = MessageDeliveryIntent.auto, sendStamp}) {},
        visualState: ConversationVisualState.newConversation,
      ),
    ),
  );
  await tester.pump();
  await tester.pump();
}

Future<void> _pumpFrames(WidgetTester tester, int count) async {
  for (var index = 0; index < count; index += 1) {
    await tester.pump();
  }
}

List<CanonicalEvent> _conversation(int answers) {
  return [
    _event('user-1', EventKind.userMessage, 'opening prompt'),
    for (var index = 0; index < answers; index += 1) _event('answer-$index', EventKind.finalAnswer, _lines(4)),
  ];
}

CanonicalEvent _event(String id, EventKind kind, String text) {
  return CanonicalEvent(
    id: id,
    kind: kind,
    text: text,
    timestamp: DateTime(2026, 1, 1),
  );
}

String _lines(int count) => List.generate(count, (index) => 'line ${index + 1}').join('  \n');

ScrollController _timelineController(WidgetTester tester) {
  return tester.widget<CustomScrollView>(find.byKey(const Key('conversation_timeline_scroll'))).controller!;
}

double _composerTop(WidgetTester tester) {
  return tester.getTopLeft(find.byType(ConversationInputPanel)).dy;
}

double _composerBottom(WidgetTester tester) {
  return tester.getBottomLeft(find.byType(ConversationInputPanel)).dy;
}

double _eventBottom(WidgetTester tester, String eventId) {
  return tester.getBottomLeft(find.byKey(ValueKey(eventId))).dy;
}

String _topVisibleMessage(WidgetTester tester, Iterable<String> eventIds) {
  final timelineTop = tester.getTopLeft(find.byKey(const Key('chat_messages_list'))).dy;
  final candidates = <(String, double)>[];
  for (final eventId in eventIds) {
    final finder = find.byKey(ValueKey(eventId));
    if (finder.evaluate().isEmpty) continue;
    final top = tester.getTopLeft(finder).dy;
    if (top < timelineTop || top > timelineTop + 120) continue;
    candidates.add((eventId, top));
  }
  candidates.sort((left, right) => left.$2.compareTo(right.$2));
  return candidates.first.$1;
}
