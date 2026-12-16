import 'dart:async';

import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/domain/models/message_delivery_intent.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/conversation_visual_state.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_messages_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/screens/brain_activity_view.dart';
import 'package:sanad_client/features/devices/data/device_connection_coordinator.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/devices/domain/stores/device_capabilities_store.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_state.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/fake_conversation_repository.dart';
import '../helpers/fake_device_preferences_repository.dart';
import '../helpers/fake_device_repository.dart';
import '../helpers/fake_socket.dart';
import '../helpers/pump_app.dart';

/// #488: the composer must *drop* focus when the conversation is tapped, so a
/// recycled message can never hand the keyboard back to a field the user left.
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

  testWidgets('a tap outside the composer drops focus and recycling that message never restores it', (
    tester,
  ) async {
    final messages = [
      _event('user-1', EventKind.userMessage, 'opening prompt'),
      for (var index = 0; index < 40; index += 1) _event('answer-$index', EventKind.finalAnswer, 'agent answer $index'),
    ];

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
          messagesStream: messagesController.stream,
          initialMessages: messages,
          onSendMessage: (_, {intent = MessageDeliveryIntent.auto, sendStamp}) {},
          sessionId: 'session-1',
          composerSessionId: 'session-1',
          initialViewportAnchorEventId: 'user-1',
          visualState: ConversationVisualState.activeSession,
        ),
      ),
    );
    await tester.pump();
    await tester.pump();

    final chatField = find.byKey(const Key('chat_input'));
    expect(chatField, findsOneWidget);
    // The composer must never animate the caret opacity: Flutter defaults that
    // to true on iOS, where EditableText then schedules a frame on every vsync
    // for as long as the field keeps focus (flutter/flutter#59327).
    expect(tester.widget<TextField>(chatField).cursorOpacityAnimates, isFalse);
    // The panel's node is private, so the field itself is the handle on it.
    final FocusNode chatFocusNode = tester.widget<TextField>(chatField).focusNode!;

    // 1. An explicit composer tap raises the keyboard.
    await tester.tap(chatField);
    await tester.pump();
    expect(chatFocusNode.hasFocus, isTrue);
    expect(tester.testTextInput.hasAnyClients, isTrue);

    // 2. Tapping a message must drop that focus, not merely move it: the
    // message body is a SelectionArea, which becomes the new focus target.
    final message = find.text('agent answer 3');
    expect(message, findsOneWidget);
    await tester.tap(message);
    await tester.pump();
    expect(chatFocusNode.hasFocus, isFalse, reason: 'the composer must relinquish focus on an outside tap');
    expect(tester.testTextInput.hasAnyClients, isFalse, reason: 'no text input stays attached, so no keyboard');

    // 3. Scroll the tapped message out of the viewport so its element is
    // disposed. A dropped focus has nothing remembered to restore.
    await tester.drag(find.byKey(const Key('chat_messages_list')), const Offset(0, -4000));
    await tester.pump();
    await tester.pump();
    expect(message, findsNothing, reason: 'the tapped message must really leave the tree for this to mean anything');
    expect(chatFocusNode.hasFocus, isFalse, reason: 'the recycled message must not hand focus back to the composer');
    expect(tester.testTextInput.hasAnyClients, isFalse, reason: 'the keyboard must stay hidden while scrolling');

    // 4. Only an explicit composer tap brings the field back.
    await tester.tap(chatField);
    await tester.pump();
    expect(chatFocusNode.hasFocus, isTrue);
    expect(tester.testTextInput.hasAnyClients, isTrue);
  });
}

CanonicalEvent _event(String id, EventKind kind, String text) {
  return CanonicalEvent(
    id: id,
    kind: kind,
    text: text,
    timestamp: DateTime(2026, 1, 1),
  );
}
