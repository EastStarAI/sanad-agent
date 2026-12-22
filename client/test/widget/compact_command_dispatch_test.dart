import 'dart:async';

import 'package:sanad_client/core/di/injection.dart';
import 'package:sanad_client/features/conversations/domain/models/compaction_command_rejection.dart';
import 'package:sanad_client/features/conversations/domain/models/message_delivery_intent.dart';
import 'package:sanad_client/features/conversations/domain/models/session.dart';
import 'package:sanad_client/features/conversations/domain/models/slash_command_entry.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_messages_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_messages_state.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/conversation_input_panel.dart';
import 'package:sanad_client/features/devices/data/device_connection_coordinator.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/devices/domain/stores/device_capabilities_store.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_state.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/utils/toast_utils.dart';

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
  late _TestSessionMessagesCubit sessionMessagesCubit;
  late DeviceConfig agent;
  late List<String> infoNotices;
  late List<String> errorNotices;

  setUp(() async {
    await getIt.reset();
    ConversationInputPanel.debugOnValidationError = null;
    infoNotices = [];
    errorNotices = [];
    ToastUtils.debugOnShowInfo = infoNotices.add;
    ToastUtils.debugOnShowError = errorNotices.add;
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
    conversationRepository.slashCommandResults = const [
      SlashCommandEntry(
        sourceId: 'sanad-agent',
        command: 'compact',
        insertText: 'compact',
        description: 'Compact conversation context',
        type: SlashCommandType.runtimeAction,
      ),
    ];
    agent = DeviceConfig(id: 'agent-1', name: 'SanadAgent', isOnline: true);
    agentRepository.seedAgents([agent], activeAgentId: agent.id);
    agentCubit.emitState(DeviceActive(activeAgent: agent, agents: [agent]));
    sessionCubit = SessionCubit(
      agentCubit: agentCubit,
      socketService: socket,
      conversationRepository: conversationRepository,
    );
    conversationRepository.seedSessions(agent, [
      Session(
        id: 'session-compact',
        title: 'Compact test',
        deviceId: agent.id,
        createdAt: DateTime.now(),
        updatedAt: DateTime.now(),
      ),
    ]);
    sessionMessagesCubit = _TestSessionMessagesCubit(
      agentCubit: agentCubit,
      sessionCubit: sessionCubit,
      conversationRepository: conversationRepository,
      preferencesRepository: FakeDevicePreferencesRepository(),
    );
    sessionMessagesCubit.emitState(
      const SessionMessagesState(
        activeSessionId: 'session-compact',
      ),
    );
    sessionMessagesCubit.setNextMessagePreferences(
      providerId: 'provider-1',
      model: 'model-1',
    );
  });

  tearDown(() async {
    ConversationInputPanel.debugOnValidationError = null;
    ToastUtils.debugOnShowInfo = null;
    ToastUtils.debugOnShowError = null;
    await sessionMessagesCubit.close();
    await sessionCubit.close();
    await agentCubit.close();
    capabilities.dispose();
    resolver.dispose();
    await conversationRepository.dispose();
    socket.dispose();
    await getIt.reset();
  });

  testWidgets('exact /compact dispatches compact command without user message', (
    tester,
  ) async {
    var sendCalls = 0;
    await pumpTestApp(
      tester,
      agentCubit: agentCubit,
      sessionCubit: sessionCubit,
      sessionMessagesCubit: sessionMessagesCubit,
      capabilities: capabilities,
      child: ConversationInputPanel(
        sessionId: 'session-compact',
        onSendMessage: (_, {intent = MessageDeliveryIntent.auto, sendStamp}) {
          sendCalls += 1;
        },
      ),
    );

    await tester.enterText(find.byKey(const Key('chat_input')), '/compact');
    await tester.pump();
    await tester.tap(find.byKey(const Key('send_message_btn')));
    await tester.pumpAndSettle();

    expect(sendCalls, 0);
    expect(conversationRepository.compactSessionCalls, 1);
  });

  testWidgets('Enter on a partial runtime action executes it immediately', (
    tester,
  ) async {
    var sendCalls = 0;
    await pumpTestApp(
      tester,
      agentCubit: agentCubit,
      sessionCubit: sessionCubit,
      sessionMessagesCubit: sessionMessagesCubit,
      capabilities: capabilities,
      child: ConversationInputPanel(
        sessionId: 'session-compact',
        onSendMessage: (_, {intent = MessageDeliveryIntent.auto, sendStamp}) {
          sendCalls += 1;
        },
      ),
    );

    await tester.enterText(find.byKey(const Key('chat_input')), '/com');
    await tester.pump(const Duration(milliseconds: 100));
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();

    expect(sendCalls, 0);
    expect(conversationRepository.compactSessionCalls, 1);
    expect(find.text('/compact'), findsNothing);
    expect(
      find.byKey(const Key('slash_suggestion_runtime_action_compact')),
      findsNothing,
    );
  });

  testWidgets('clicking a partial runtime action executes it immediately', (
    tester,
  ) async {
    var sendCalls = 0;
    await pumpTestApp(
      tester,
      agentCubit: agentCubit,
      sessionCubit: sessionCubit,
      sessionMessagesCubit: sessionMessagesCubit,
      capabilities: capabilities,
      child: ConversationInputPanel(
        sessionId: 'session-compact',
        onSendMessage: (_, {intent = MessageDeliveryIntent.auto, sendStamp}) {
          sendCalls += 1;
        },
      ),
    );

    await tester.enterText(find.byKey(const Key('chat_input')), '/co');
    await tester.pump(const Duration(milliseconds: 100));
    await tester.tap(
      find.byKey(const Key('slash_suggestion_runtime_action_compact')),
    );
    await tester.pumpAndSettle();

    expect(sendCalls, 0);
    expect(conversationRepository.compactSessionCalls, 1);
    expect(find.text('/compact'), findsNothing);
    expect(
      find.byKey(const Key('slash_suggestion_runtime_action_compact')),
      findsNothing,
    );
  });

  testWidgets('double Enter coalesces one in-flight runtime action', (
    tester,
  ) async {
    final compactResult = Completer<void>();
    conversationRepository.compactSessionHandler = () => compactResult.future;
    await pumpTestApp(
      tester,
      agentCubit: agentCubit,
      sessionCubit: sessionCubit,
      sessionMessagesCubit: sessionMessagesCubit,
      capabilities: capabilities,
      child: ConversationInputPanel(
        sessionId: 'session-compact',
        onSendMessage: (_, {intent = MessageDeliveryIntent.auto, sendStamp}) {},
      ),
    );

    await tester.enterText(find.byKey(const Key('chat_input')), '/com');
    await tester.pump(const Duration(milliseconds: 100));
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();

    expect(conversationRepository.compactSessionCalls, 1);
    compactResult.complete();
    await tester.pumpAndSettle();
  });

  testWidgets('a slow compact dispatch shows no pending notice and awaits no late result', (
    tester,
  ) async {
    final pending = Completer<void>();
    conversationRepository.compactSessionHandler = () => pending.future;
    await pumpTestApp(
      tester,
      agentCubit: agentCubit,
      sessionCubit: sessionCubit,
      sessionMessagesCubit: sessionMessagesCubit,
      capabilities: capabilities,
      wrapWithToastification: true,
      child: ConversationInputPanel(
        sessionId: 'session-compact',
        onSendMessage: (_, {intent = MessageDeliveryIntent.auto, sendStamp}) {},
      ),
    );

    await tester.enterText(find.byKey(const Key('chat_input')), '/compact');
    await tester.pump();
    await tester.tap(find.byKey(const Key('send_message_btn')));
    // Toast animations never settle while a toast is visible, so advance a
    // bounded frame instead of pumpAndSettle.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));

    expect(conversationRepository.compactSessionCalls, 1);
    expect(infoNotices, isEmpty);
    expect(errorNotices, isEmpty);

    await tester.enterText(find.byKey(const Key('chat_input')), '/compact');
    await tester.pump();
    await tester.tap(find.byKey(const Key('send_message_btn')));
    await tester.pump();
    expect(conversationRepository.compactSessionCalls, 1, reason: 'one dispatch in flight');

    pending.complete();
    await tester.pumpAndSettle();
    expect(infoNotices, isEmpty);
    expect(errorNotices, isEmpty);
  });

  testWidgets('an old-Agent compact reply is one dispatch with no special toast and no synthetic Stop', (
    tester,
  ) async {
    // A legacy Agent answers the command with its own session.compact_result
    // payload. The Client no longer reads that reply, so nothing but the one
    // dispatch happens: no toast, no Stop, no resend.
    conversationRepository.compactSessionHandler = () async {};
    await pumpTestApp(
      tester,
      agentCubit: agentCubit,
      sessionCubit: sessionCubit,
      sessionMessagesCubit: sessionMessagesCubit,
      capabilities: capabilities,
      wrapWithToastification: true,
      child: ConversationInputPanel(
        sessionId: 'session-compact',
        onSendMessage: (_, {intent = MessageDeliveryIntent.auto, sendStamp}) {},
      ),
    );

    await tester.enterText(find.byKey(const Key('chat_input')), '/compact');
    await tester.pump();
    await tester.tap(find.byKey(const Key('send_message_btn')));
    await tester.pumpAndSettle();

    expect(conversationRepository.compactSessionCalls, 1);
    expect(infoNotices, isEmpty);
    expect(errorNotices, isEmpty);
    expect(conversationRepository.stopCalls, 0);
    expect(conversationRepository.stoppedSessionIds, isEmpty);
  });

  testWidgets('an admission rejection reaches the generic command feedback once', (tester) async {
    conversationRepository.compactSessionHandler = () async => throw
        CompactionCommandRejection(
          reason: 'session_busy',
          stage: 'preparation',
          cause: 'session_busy',
        );
    String? validationError;
    ConversationInputPanel.debugOnValidationError = (message) {
      validationError = message;
    };
    await pumpTestApp(
      tester,
      agentCubit: agentCubit,
      sessionCubit: sessionCubit,
      sessionMessagesCubit: sessionMessagesCubit,
      capabilities: capabilities,
      wrapWithToastification: true,
      child: ConversationInputPanel(
        sessionId: 'session-compact',
        onSendMessage: (_, {intent = MessageDeliveryIntent.auto, sendStamp}) {},
      ),
    );

    await tester.enterText(find.byKey(const Key('chat_input')), '/compact');
    await tester.pump();
    await tester.tap(find.byKey(const Key('send_message_btn')));
    await tester.pumpAndSettle();

    expect(conversationRepository.compactSessionCalls, 1);
    expect(validationError, 'Session is busy.');
    expect(conversationRepository.stopCalls, 0);
    await tester.pump(ToastUtils.defaultDuration);
    await tester.pump(const Duration(milliseconds: 500));
  });

  testWidgets('a selected skill inserts first and sends on the next Enter', (
    tester,
  ) async {
    conversationRepository.slashCommandResults = const [
      SlashCommandEntry(
        sourceId: 'skill',
        command: 'review',
        insertText: 'review',
        type: SlashCommandType.skill,
      ),
    ];
    final sentMessages = <String>[];
    await pumpTestApp(
      tester,
      agentCubit: agentCubit,
      sessionCubit: sessionCubit,
      sessionMessagesCubit: sessionMessagesCubit,
      capabilities: capabilities,
      child: ConversationInputPanel(
        sessionId: 'session-compact',
        onSendMessage: (message, {intent = MessageDeliveryIntent.auto, sendStamp}) {
          sentMessages.add(message);
        },
      ),
    );

    await tester.enterText(
      find.byKey(const Key('chat_input')),
      'please /rev',
    );
    await tester.pump(const Duration(milliseconds: 100));
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();

    expect(sentMessages, isEmpty);
    expect(conversationRepository.compactSessionCalls, 0);
    expect(find.text('review'), findsOneWidget);

    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();

    expect(sentMessages, ['please review']);
    expect(conversationRepository.compactSessionCalls, 0);
  });

  testWidgets('a mid-message runtime invocation remains ordinary text', (
    tester,
  ) async {
    final sentMessages = <String>[];
    await pumpTestApp(
      tester,
      agentCubit: agentCubit,
      sessionCubit: sessionCubit,
      sessionMessagesCubit: sessionMessagesCubit,
      capabilities: capabilities,
      child: ConversationInputPanel(
        sessionId: 'session-compact',
        onSendMessage: (message, {intent = MessageDeliveryIntent.auto, sendStamp}) {
          sentMessages.add(message);
        },
      ),
    );

    await tester.enterText(
      find.byKey(const Key('chat_input')),
      'please /compact',
    );
    await tester.pump(const Duration(milliseconds: 100));

    expect(
      find.byKey(const Key('slash_suggestion_runtime_action_compact')),
      findsNothing,
    );

    await tester.tap(find.byKey(const Key('send_message_btn')));
    await tester.pump();

    expect(sentMessages, ['please /compact']);
    expect(conversationRepository.compactSessionCalls, 0);
  });

  testWidgets('/compact with arguments shows validation and keeps draft', (
    tester,
  ) async {
    String? validationError;
    ConversationInputPanel.debugOnValidationError = (message) {
      validationError = message;
    };

    await pumpTestApp(
      tester,
      agentCubit: agentCubit,
      sessionCubit: sessionCubit,
      sessionMessagesCubit: sessionMessagesCubit,
      capabilities: capabilities,
      child: ConversationInputPanel(
        sessionId: 'session-compact',
        onSendMessage: (_, {intent = MessageDeliveryIntent.auto, sendStamp}) {},
      ),
    );

    await tester.enterText(
      find.byKey(const Key('chat_input')),
      '/compact force',
    );
    await tester.pump();
    await tester.tap(find.byKey(const Key('send_message_btn')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));

    expect(validationError, '/compact does not accept arguments.');
    expect(conversationRepository.compactSessionCalls, 0);
    expect(find.text('/compact force'), findsOneWidget);
    await tester.pump(ToastUtils.defaultDuration);
    await tester.pump(const Duration(milliseconds: 500));
  });
}

class _TestSessionMessagesCubit extends SessionMessagesCubit {
  _TestSessionMessagesCubit({
    required super.agentCubit,
    required super.sessionCubit,
    required super.conversationRepository,
    required super.preferencesRepository,
  });

  void emitState(SessionMessagesState state) {
    emit(state);
  }
}
