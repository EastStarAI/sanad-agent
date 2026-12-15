import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/core/di/injection.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/domain/models/device_workspace.dart';
import 'package:sanad_client/features/conversations/domain/models/message_delivery_intent.dart';
import 'package:sanad_client/features/conversations/domain/models/session_execution_snapshot.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/conversation_input_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/conversation_input_state.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/conversation_visual_state.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_messages_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/screens/brain_activity_view.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/conversation_input/composer_dismiss_region.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/conversation_input/model_picker_dialog.dart';
import 'package:sanad_client/features/devices/data/device_connection_coordinator.dart';
import 'package:sanad_client/features/devices/domain/models/capability.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/devices/domain/stores/device_capabilities_store.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_capabilities_cubit.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_capabilities_state.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_cubit.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_state.dart';
import 'package:sanad_client/features/provider_setup/data/models/model_cache_snapshot_dto.dart';
import 'package:sanad_client/features/provider_setup/data/models/provider_usage_dto.dart';
import 'package:sanad_client/features/provider_setup/data/provider_setup_client.dart';
import 'package:sanad_client/features/provider_setup/presentation/bloc/provider_usage_cubit.dart';
import 'package:sanad_client/utils/app_platform.dart';

import '../helpers/fake_conversation_repository.dart';
import '../helpers/fake_device_preferences_repository.dart';
import '../helpers/fake_device_repository.dart';
import '../helpers/fake_socket.dart';
import '../helpers/pump_app.dart';

const _sessionId = 'session-1';
const _workspace = DeviceWorkspace(id: 'workspace-1', name: 'Project', path: '/project');
const _composerCapabilities = Capability(
  supportsModelChange: true,
  supportsThinkingModeChange: true,
  supportsToolPermissions: true,
  supportsAttachments: true,
  supportsStop: true,
  thinkingModesList: ['low', 'high'],
);
const _defaultInputState = ConversationInputState(
  activeSessionId: _sessionId,
  nextMessageProviderId: 'provider-1',
  nextMessageModel: 'model-1',
  availableWorkspaces: [_workspace],
  selectedWorkspace: _workspace,
);

/// #545: a deliberate tap outside the composer dismisses and stays dismissed;
/// drags, scrolls, and every composer control leave the keyboard alone.
/// #488 stays fixed: a tapped message recycled out of the viewport must never
/// hand focus back to a field the user left.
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
  late _TestConversationInputCubit inputCubit;
  late _FakeProviderClient providerClient;
  late ProviderUsageCubit usageCubit;
  late DeviceConfig agent;
  late StreamController<List<CanonicalEvent>> messagesController;

  setUp(() async {
    await getIt.reset();
    AppPlatform.overrideIsDesktop = null;
    AppPlatform.overrideIsMobile = null;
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
    inputCubit = _TestConversationInputCubit(messagesCubit: sessionMessagesCubit);
    providerClient = _FakeProviderClient();
    getIt.registerSingleton<ProviderSetupClient>(providerClient);
    usageCubit = ProviderUsageCubit(localDeviceId: 'hardware-1', client: providerClient);
    getIt.registerSingleton<ProviderUsageCubit>(usageCubit);
    messagesController = StreamController<List<CanonicalEvent>>.broadcast();
    _activeCapabilitiesStore = capabilities;
    _activeAgentCubit = agentCubit;
    _activeSessionCubit = sessionCubit;
    _activeSessionMessagesCubit = sessionMessagesCubit;
    _activeInputCubit = inputCubit;
    _activeMessagesController = messagesController;
  });

  tearDown(() async {
    AppPlatform.overrideIsDesktop = null;
    AppPlatform.overrideIsMobile = null;
    await inputCubit.close();
    await messagesController.close();
    await sessionMessagesCubit.close();
    await sessionCubit.close();
    await agentCubit.close();
    await usageCubit.close();
    await getIt.reset();
    capabilities.dispose();
    resolver.dispose();
    await conversationRepository.dispose();
    socket.dispose();
  });

  testWidgets('a deliberate outside tap dismisses and recycling that message never restores focus (#488)', (
    tester,
  ) async {
    final chatFocusNode = await _pumpConversation(tester);
    final chatField = find.byKey(const Key('chat_input'));

    // The composer must never animate the caret opacity: Flutter defaults that
    // to true on iOS, where EditableText then schedules a frame on every vsync
    // for as long as the field keeps focus (flutter/flutter#59327).
    expect(tester.widget<TextField>(chatField).cursorOpacityAnimates, isFalse);

    // 1. An explicit composer tap raises the keyboard.
    await tester.tap(chatField);
    await tester.pump();
    expect(chatFocusNode.hasFocus, isTrue);
    expect(tester.testTextInput.hasAnyClients, isTrue);

    // 2. A deliberate tap on a message must drop that focus, not merely move
    // it: the message body is a SelectionArea, which becomes the new target.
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

  testWidgets('dragging or scrolling the conversation never dismisses the composer keyboard', (tester) async {
    final chatFocusNode = await _pumpConversation(tester);
    final chatField = find.byKey(const Key('chat_input'));

    await tester.tap(chatField);
    await tester.pump();
    expect(chatFocusNode.hasFocus, isTrue);

    await tester.drag(find.byKey(const Key('chat_messages_list')), const Offset(0, -240));
    await tester.pump();
    expect(chatFocusNode.hasFocus, isTrue, reason: 'a scroll drag is not a deliberate tap');
    expect(tester.testTextInput.hasAnyClients, isTrue);
  });

  testWidgets('a drag that returns near its origin is still a drag, not a tap', (tester) async {
    final chatFocusNode = await _pumpConversation(tester);
    final chatField = find.byKey(const Key('chat_input'));

    await tester.tap(chatField);
    await tester.pump();
    expect(chatFocusNode.hasFocus, isTrue);

    final gesture = await tester.startGesture(tester.getCenter(find.byKey(const Key('chat_messages_list'))));
    await gesture.moveBy(const Offset(0, -80));
    await tester.pump();
    await gesture.moveBy(const Offset(0, 80));
    await tester.pump();
    await gesture.up();
    await tester.pump();

    expect(chatFocusNode.hasFocus, isTrue, reason: 'release displacement alone must not decide the gesture');
    expect(tester.testTextInput.hasAnyClients, isTrue);
  });

  testWidgets('Send never dismisses the composer keyboard and still dispatches', (tester) async {
    final sent = <(String, MessageDeliveryIntent)>[];
    final chatFocusNode = await _pumpConversation(tester, sent: sent);
    final chatField = find.byKey(const Key('chat_input'));

    await tester.tap(chatField);
    await tester.pump();
    await tester.enterText(chatField, 'hello from composer');
    await tester.pump();
    expect(chatFocusNode.hasFocus, isTrue);

    await tester.tap(find.byKey(const Key('send_message_btn')));
    await tester.pump();

    expect(sent, hasLength(1));
    expect(sent.single.$1, 'hello from composer');
    expect(sent.single.$2, MessageDeliveryIntent.auto);
    expect(chatFocusNode.hasFocus, isTrue, reason: 'Send is a composer control, not an outside tap');
    expect(tester.testTextInput.hasAnyClients, isTrue);
  });

  testWidgets('the model selector keeps the composer keyboard focused after its dialog closes', (tester) async {
    final chatFocusNode = await _pumpConversation(tester);
    final chatField = find.byKey(const Key('chat_input'));

    await tester.tap(chatField);
    await tester.pump();
    expect(chatFocusNode.hasFocus, isTrue);

    await tester.tap(find.byKey(const Key('model_selector_btn')));
    await tester.pumpAndSettle();
    expect(find.byType(ModelPickerDialog), findsOneWidget);

    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();
    expect(find.byType(ModelPickerDialog), findsNothing);
    expect(chatFocusNode.hasFocus, isTrue, reason: 'opening and closing the model chip is not an outside tap');
    expect(tester.testTextInput.hasAnyClients, isTrue);
  });

  testWidgets('the thinking mode selector keeps the composer keyboard focused after its menu closes', (tester) async {
    final chatFocusNode = await _pumpConversation(tester);
    final chatField = find.byKey(const Key('chat_input'));

    await tester.tap(chatField);
    await tester.pump();
    expect(chatFocusNode.hasFocus, isTrue);

    await tester.tap(find.byKey(const Key('route_thinking_mode_selector_button')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('thinking_mode_option_high')), findsOneWidget);

    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();
    expect(chatFocusNode.hasFocus, isTrue, reason: 'opening and closing a composer menu is not an outside tap');
    expect(tester.testTextInput.hasAnyClients, isTrue);
  });

  testWidgets('the permission mode selector keeps the composer keyboard focused after its menu closes', (tester) async {
    final chatFocusNode = await _pumpConversation(tester);
    final chatField = find.byKey(const Key('chat_input'));

    await tester.tap(chatField);
    await tester.pump();
    expect(chatFocusNode.hasFocus, isTrue);

    await tester.tap(find.byKey(const Key('permission_mode_selector_button')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('composer_permission_mode_default')), findsOneWidget);

    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();
    expect(chatFocusNode.hasFocus, isTrue, reason: 'opening and closing a composer menu is not an outside tap');
    expect(tester.testTextInput.hasAnyClients, isTrue);
  });

  testWidgets('the attachment control keeps the composer keyboard focused after its mobile sheet closes', (
    tester,
  ) async {
    AppPlatform.overrideIsDesktop = false;
    AppPlatform.overrideIsMobile = true;
    final chatFocusNode = await _pumpConversation(tester);
    final chatField = find.byKey(const Key('chat_input'));

    await tester.tap(chatField);
    await tester.pump();
    expect(chatFocusNode.hasFocus, isTrue);

    await tester.tap(find.byKey(const Key('composer_add_attachment')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('attachment_source_files')), findsOneWidget);

    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('attachment_source_files')), findsNothing);
    expect(chatFocusNode.hasFocus, isTrue, reason: 'opening and closing the attachment surface is not an outside tap');
    expect(tester.testTextInput.hasAnyClients, isTrue);
  });

  testWidgets('the Stop control keeps the composer keyboard focused while stopping a turn', (tester) async {
    var stopCalls = 0;
    final chatFocusNode = await _pumpConversation(
      tester,
      inputState: _defaultInputState.copyWith(
        executionSnapshot: SessionExecutionSnapshot(
          sessionId: _sessionId,
          state: SessionExecutionState.running,
          workItemId: null,
          requestId: null,
          revision: 1,
          updatedAt: DateTime(2026, 1, 1),
        ),
      ),
      onStop: () => stopCalls += 1,
    );
    final chatField = find.byKey(const Key('chat_input'));

    await tester.tap(chatField);
    await tester.pump();
    expect(chatFocusNode.hasFocus, isTrue);

    final stopButton = find.byKey(const Key('stop_message_btn'));
    expect(stopButton, findsOneWidget);
    await tester.tap(stopButton);
    await tester.pump();

    expect(stopCalls, 1);
    expect(chatFocusNode.hasFocus, isTrue, reason: 'Stop is a composer control, not an outside tap');
    expect(tester.testTextInput.hasAnyClients, isTrue);
  });

  testWidgets('mobile fidelity: deliberate tap dismisses, drag and Send do not, and recycling never restores focus', (
    tester,
  ) async {
    AppPlatform.overrideIsDesktop = false;
    AppPlatform.overrideIsMobile = true;
    final sent = <(String, MessageDeliveryIntent)>[];
    final chatFocusNode = await _pumpConversation(tester, sent: sent);
    final chatField = find.byKey(const Key('chat_input'));

    await tester.tap(chatField);
    await tester.pump();
    expect(chatFocusNode.hasFocus, isTrue);

    // Scroll drag leaves the mobile keyboard alone.
    await tester.drag(find.byKey(const Key('chat_messages_list')), const Offset(0, -160));
    await tester.pump();
    expect(chatFocusNode.hasFocus, isTrue);
    expect(tester.testTextInput.hasAnyClients, isTrue);

    // Send leaves the mobile keyboard alone and dispatches.
    await tester.enterText(chatField, 'mobile draft');
    await tester.pump();
    await tester.tap(find.byKey(const Key('send_message_btn')));
    await tester.pump();
    expect(sent, hasLength(1));
    expect(sent.single.$1, 'mobile draft');
    expect(chatFocusNode.hasFocus, isTrue);
    expect(tester.testTextInput.hasAnyClients, isTrue);

    // A deliberate tap outside drops the keyboard and it stays dropped after
    // the tapped message is recycled (#488).
    final message = find.text('agent answer 3');
    expect(message, findsOneWidget);
    await tester.tap(message);
    await tester.pump();
    expect(chatFocusNode.hasFocus, isFalse);
    expect(tester.testTextInput.hasAnyClients, isFalse);

    await tester.drag(find.byKey(const Key('chat_messages_list')), const Offset(0, -4000));
    await tester.pump();
    await tester.pump();
    expect(message, findsNothing);
    expect(chatFocusNode.hasFocus, isFalse);
    expect(tester.testTextInput.hasAnyClients, isFalse);

    await tester.tap(chatField);
    await tester.pump();
    expect(chatFocusNode.hasFocus, isTrue);
    expect(tester.testTextInput.hasAnyClients, isTrue);
  });

  testWidgets('a mouse tap follows the same outside-tap rule', (tester) async {
    final chatFocusNode = await _pumpConversation(tester);
    final chatField = find.byKey(const Key('chat_input'));

    await tester.tap(chatField);
    await tester.pump();
    expect(chatFocusNode.hasFocus, isTrue);

    final messageCenter = tester.getCenter(find.text('agent answer 3'));
    final mouseTap = await tester.startGesture(messageCenter, kind: PointerDeviceKind.mouse);
    await mouseTap.up();
    await tester.pump();

    expect(chatFocusNode.hasFocus, isFalse);
    expect(tester.testTextInput.hasAnyClients, isFalse);
  });

  testWidgets('a Read more toggle still works through the region and its tap still dismisses', (tester) async {
    final longText = List.generate(10, (index) => 'Line ${index + 1}').join('\n');
    final chatFocusNode = await _pumpConversation(
      tester,
      messages: [
        _event('user-1', EventKind.userMessage, longText),
        _event('answer-0', EventKind.finalAnswer, 'agent answer 0'),
      ],
    );
    final chatField = find.byKey(const Key('chat_input'));

    await tester.tap(chatField);
    await tester.pump();
    expect(chatFocusNode.hasFocus, isTrue);
    expect(find.text('Read more'), findsOneWidget);
    expect(find.text('See less'), findsNothing);

    await tester.tap(find.text('Read more'));
    await tester.pumpAndSettle();
    expect(find.text('Read more'), findsNothing);
    expect(find.text('See less'), findsOneWidget);
    expect(chatFocusNode.hasFocus, isFalse, reason: 'a deliberate tap on a timeline control dismisses');
    expect(tester.testTextInput.hasAnyClients, isFalse);

    await tester.tap(find.text('See less'));
    await tester.pumpAndSettle();
    expect(find.text('Read more'), findsOneWidget);
    expect(find.text('See less'), findsNothing);
  });

  group('ComposerDismissRegion gesture classification', () {
    Future<int Function()> pumpRegion(WidgetTester tester) async {
      var dismissals = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: ComposerDismissRegion(
            onDismiss: () => dismissals += 1,
            child: const SizedBox.expand(),
          ),
        ),
      );
      await tester.pump();
      return () => dismissals;
    }

    testWidgets('touch and mouse taps dismiss, while a mouse drag that returns does not', (tester) async {
      final dismissals = await pumpRegion(tester);

      await tester.tapAt(const Offset(200, 200));
      await tester.pump();
      expect(dismissals(), 1);

      final mouseTap = await tester.startGesture(const Offset(220, 200), kind: PointerDeviceKind.mouse);
      await mouseTap.up();
      await tester.pump();
      expect(dismissals(), 2);

      final mouseDrag = await tester.startGesture(const Offset(240, 200), kind: PointerDeviceKind.mouse);
      await mouseDrag.moveBy(const Offset(0, -80));
      await tester.pump();
      await mouseDrag.moveBy(const Offset(0, 80));
      await tester.pump();
      await mouseDrag.up();
      await tester.pump();
      expect(dismissals(), 2);
    });

    testWidgets('a held press past the long-press timeout is not a deliberate tap', (tester) async {
      final dismissals = await pumpRegion(tester);

      final gesture = await tester.startGesture(const Offset(200, 200));
      await tester.pump(kLongPressTimeout + const Duration(milliseconds: 10));
      await gesture.up();
      await tester.pump();

      expect(dismissals(), 0);
    });

    testWidgets('a second pointer cancels the candidate', (tester) async {
      final dismissals = await pumpRegion(tester);

      final first = await tester.startGesture(const Offset(200, 200), pointer: 1);
      final second = await tester.startGesture(const Offset(260, 200), pointer: 2);
      await tester.pump();
      await first.up();
      await second.up();
      await tester.pump();

      expect(dismissals(), 0);
    });

    testWidgets('body controls still receive their tap through the pass-through region', (tester) async {
      var dismissals = 0;
      var childTaps = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: ComposerDismissRegion(
            onDismiss: () => dismissals += 1,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => childTaps += 1,
              child: const SizedBox.expand(),
            ),
          ),
        ),
      );

      await tester.tapAt(const Offset(200, 200));
      await tester.pump();

      expect(childTaps, 1);
      expect(dismissals, 1);
    });
  });
}

Future<FocusNode> _pumpConversation(
  WidgetTester tester, {
  ConversationInputState inputState = _defaultInputState,
  List<(String, MessageDeliveryIntent)>? sent,
  VoidCallback? onStop,
  List<CanonicalEvent>? messages,
}) async {
  final conversationMessages =
      messages ??
      [
        _event('user-1', EventKind.userMessage, 'opening prompt'),
        for (var index = 0; index < 40; index += 1)
          _event('answer-$index', EventKind.finalAnswer, 'agent answer $index'),
      ];
  final capabilitiesCubit = _StaticDeviceCapabilitiesCubit(
    capabilities: _activeCapabilitiesStore,
    agentCubit: _activeAgentCubit,
    capabilitiesByAgentId: const {'agent-1': _composerCapabilities},
  );
  addTearDown(capabilitiesCubit.close);

  await pumpTestApp(
    tester,
    agentCubit: _activeAgentCubit,
    sessionCubit: _activeSessionCubit,
    sessionMessagesCubit: _activeSessionMessagesCubit,
    conversationInputCubit: _activeInputCubit,
    deviceCapabilitiesCubit: capabilitiesCubit,
    child: SizedBox(
      width: 800,
      height: 600,
      child: BrainActivityView(
        messagesStream: _activeMessagesController.stream,
        initialMessages: conversationMessages,
        onSendMessage: (message, {intent = MessageDeliveryIntent.auto}) {
          sent?.add((message, intent));
        },
        onStop: onStop,
        sessionId: _sessionId,
        composerSessionId: _sessionId,
        initialViewportAnchorEventId: 'user-1',
        visualState: ConversationVisualState.activeSession,
        executionSnapshot: inputState.executionSnapshot,
      ),
    ),
  );
  await tester.pump();
  await tester.pump();

  _activeInputCubit.emitTestState(inputState);
  await tester.pump();
  await tester.pump();

  final chatField = find.byKey(const Key('chat_input'));
  expect(chatField, findsOneWidget);
  return tester.widget<TextField>(chatField).focusNode!;
}

// Test-local bootstrap shared by _pumpConversation; assigned in setUp.
late DeviceCapabilitiesStore _activeCapabilitiesStore;
late DeviceCubit _activeAgentCubit;
late SessionCubit _activeSessionCubit;
late SessionMessagesCubit _activeSessionMessagesCubit;
late _TestConversationInputCubit _activeInputCubit;
late StreamController<List<CanonicalEvent>> _activeMessagesController;

CanonicalEvent _event(String id, EventKind kind, String text) {
  return CanonicalEvent(
    id: id,
    kind: kind,
    text: text,
    timestamp: DateTime(2026, 1, 1),
  );
}

class _TestConversationInputCubit extends ConversationInputCubit {
  _TestConversationInputCubit({required super.messagesCubit});

  void emitTestState(ConversationInputState state) {
    emit(state);
  }
}

class _StaticDeviceCapabilitiesCubit extends Cubit<DeviceCapabilitiesState> implements DeviceCapabilitiesCubit {
  @override
  final DeviceCapabilitiesStore capabilities;

  @override
  final DeviceCubit agentCubit;

  _StaticDeviceCapabilitiesCubit({
    required this.capabilities,
    required this.agentCubit,
    required Map<String, Capability> capabilitiesByAgentId,
  }) : super(DeviceCapabilitiesState(capabilitiesByAgentId: capabilitiesByAgentId));

  @override
  Future<void> ensureFreshForAgent(DeviceConfig agent, {bool force = false}) async {}
}

class _FakeProviderClient extends Fake implements ProviderSetupClient {
  @override
  Future<ModelCacheSnapshotDto> modelSnapshot({DeviceConfig? agent}) async {
    return const ModelCacheSnapshotDto(
      instances: [
        ModelCacheInstanceDto(
          id: 'provider-1',
          displayName: 'Provider One',
          status: 'ready',
          isDefault: true,
          cacheStatus: 'fetched',
          models: [ModelCacheModelDto(id: 'model-1')],
        ),
      ],
      recent: [],
    );
  }

  @override
  Future<void> modelRefresh({
    required String providerInstanceId,
    bool manual = false,
    DeviceConfig? agent,
  }) async {}

  @override
  Stream<ModelCacheUpdateEvent> get modelUpdates => const Stream<ModelCacheUpdateEvent>.empty();

  @override
  Stream<ModelSnapshotPublication> get modelSnapshots => const Stream<ModelSnapshotPublication>.empty();

  @override
  Future<List<RecentModelDto>> modelRecentList({DeviceConfig? agent}) async => const [];

  @override
  Future<void> modelRecentRecord({
    required String providerInstanceId,
    required String modelId,
    DeviceConfig? agent,
  }) async {}

  @override
  Future<ProviderUsageSupportDto> usageSupport({
    required List<String> providerInstanceIds,
    DeviceConfig? agent,
  }) async {
    return ProviderUsageSupportDto(support: {for (final id in providerInstanceIds) id: false});
  }

  @override
  Future<ProviderUsageResultDto> usageGet({
    required String providerInstanceId,
    DeviceConfig? agent,
  }) async {
    return ProviderUsageResultDto(
      status: 'unsupported',
      providerInstanceId: providerInstanceId,
    );
  }
}
