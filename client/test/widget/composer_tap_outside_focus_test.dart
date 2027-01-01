import 'dart:async';
import 'dart:ui' show SemanticsAction, SemanticsActionEvent;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/core/di/injection.dart';
import 'package:sanad_client/shared/widgets/app_menu.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/domain/models/device_workspace.dart';
import 'package:sanad_client/features/conversations/domain/models/message_delivery_intent.dart';
import 'package:sanad_client/features/conversations/domain/models/runtime_notice.dart';
import 'package:sanad_client/features/conversations/domain/models/session_execution_snapshot.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/conversation_input_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/conversation_input_state.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/conversation_visual_state.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_messages_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/screens/brain_activity_view.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/conversation_input/composer_helpers.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/conversation_input/composer_workspace_chip.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/conversation_input/model_picker_dialog.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/user_message_tile.dart';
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
import 'package:sanad_client/l10n/app_localizations.dart';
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
const _voiceComposerCapabilities = Capability(
  supportsModelChange: true,
  supportsThinkingModeChange: true,
  supportsToolPermissions: true,
  supportsAttachments: true,
  supportsStop: true,
  supportsVoiceCall: true,
  thinkingModesList: ['low', 'high'],
);
const _defaultInputState = ConversationInputState(
  activeSessionId: _sessionId,
  nextMessageProviderId: 'provider-1',
  nextMessageModel: 'model-1',
  availableWorkspaces: [_workspace],
  selectedWorkspace: _workspace,
);

/// #545: on mobile, ComposerTapDismissRegion classifies deliberate tap-up
/// gestures on the timeline and New Conversation header, while composer
/// controls stay inside the mobile TextFieldTapRegion group. Scrolling and
/// long holds never dismiss on mobile; iOS interactive pull is native and
/// covered by the physical checklist. Desktop and web keep main's Flutter
/// onTapOutside behavior unchanged.
/// #488 stays fixed: dismissal uses default scope disposition so a tapped
/// message recycled out of the viewport never restores focus to a field the
/// user left.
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

  testWidgets('mobile timeline drags never dismiss composer focus and scroll dismissal is manual', (tester) async {
    AppPlatform.overrideIsDesktop = false;
    AppPlatform.overrideIsMobile = true;
    final chatFocusNode = await _pumpConversation(tester);
    final chatField = find.byKey(const Key('chat_input'));
    final scrollView = tester.widget<CustomScrollView>(find.byKey(const Key('conversation_timeline_scroll')));
    expect(
      scrollView.keyboardDismissBehavior,
      isNull,
      reason: 'mobile scroll dismissal stays manual; only iOS interactive pull or a tap dismisses',
    );
    final controller = scrollView.controller!;

    await tester.tap(chatField);
    await tester.pump();
    expect(chatFocusNode.hasFocus, isTrue);
    expect(tester.testTextInput.hasAnyClients, isTrue);
    final before = controller.offset;

    await tester.drag(find.byKey(const Key('chat_messages_list')), const Offset(0, -240));
    await tester.pump();
    expect(controller.offset, isNot(moreOrLessEquals(before, epsilon: 1)));
    expect(chatFocusNode.hasFocus, isTrue, reason: 'dragging the timeline never dismisses on mobile');
    expect(tester.testTextInput.hasAnyClients, isTrue);

    await tester.drag(find.byKey(const Key('chat_messages_list')), const Offset(0, 160));
    await tester.pump();
    expect(chatFocusNode.hasFocus, isTrue);
    expect(tester.testTextInput.hasAnyClients, isTrue);
  });

  testWidgets('mobile drag that returns near its origin and a long hold never dismiss composer focus', (
    tester,
  ) async {
    AppPlatform.overrideIsDesktop = false;
    AppPlatform.overrideIsMobile = true;
    final chatFocusNode = await _pumpConversation(tester);
    final chatField = find.byKey(const Key('chat_input'));

    await tester.tap(chatField);
    await tester.pump();
    expect(chatFocusNode.hasFocus, isTrue);

    final message = find.text('agent answer 3');
    final center = tester.getCenter(message);
    final drag = await tester.startGesture(center);
    await drag.moveBy(const Offset(0, -40));
    await tester.pump();
    await drag.moveBy(const Offset(0, 38));
    await tester.pump();
    await drag.up();
    await tester.pump();
    expect(chatFocusNode.hasFocus, isTrue, reason: 'maximum displacement past kTouchSlop makes it a drag');
    expect(tester.testTextInput.hasAnyClients, isTrue);

    final timelineRect = tester.getRect(find.byKey(const Key('chat_messages_list')));
    final hold = await tester.startGesture(timelineRect.topLeft + const Offset(24, 12));
    await tester.pump(kLongPressTimeout + const Duration(milliseconds: 10));
    await hold.up();
    await tester.pump();
    expect(chatFocusNode.hasFocus, isTrue, reason: 'a hold past kLongPressTimeout is not a deliberate tap');
    expect(tester.testTextInput.hasAnyClients, isTrue);
  });

  testWidgets('programmatic timeline scrolls do not dismiss composer focus', (tester) async {
    final chatFocusNode = await _pumpConversation(tester);
    final chatField = find.byKey(const Key('chat_input'));
    final controller = tester
        .widget<CustomScrollView>(find.byKey(const Key('conversation_timeline_scroll')))
        .controller!;

    await tester.tap(chatField);
    await tester.pump();
    expect(chatFocusNode.hasFocus, isTrue);

    controller.jumpTo(controller.offset - 120);
    await tester.pump();
    expect(chatFocusNode.hasFocus, isTrue, reason: 'programmatic scrolls have no pointer tap');
    expect(tester.testTextInput.hasAnyClients, isTrue);
  });

  testWidgets('desktop outside pointer-down still dismisses through onTapOutside', (tester) async {
    final chatFocusNode = await _pumpConversation(tester);
    final chatField = find.byKey(const Key('chat_input'));

    await tester.tap(chatField);
    await tester.pump();
    expect(chatFocusNode.hasFocus, isTrue);

    final messageCenter = tester.getCenter(find.text('agent answer 3'));
    final desktopPress = await tester.startGesture(messageCenter);
    await tester.pump();
    expect(chatFocusNode.hasFocus, isFalse, reason: 'desktop onTapOutside still dismisses on pointer-down');
    expect(tester.testTextInput.hasAnyClients, isFalse);
    await desktopPress.up();
    await tester.pump();
  });

  testWidgets('desktop Send pointer-down unfocuses before dispatch exactly like main', (tester) async {
    final sent = <(String, MessageDeliveryIntent)>[];
    final chatFocusNode = await _pumpConversation(tester, sent: sent);
    final chatField = find.byKey(const Key('chat_input'));

    await tester.tap(chatField);
    await tester.pump();
    await tester.enterText(chatField, 'desktop send');
    await tester.pump();
    expect(chatFocusNode.hasFocus, isTrue);

    final sendPress = await tester.startGesture(tester.getCenter(find.byKey(const Key('send_message_btn'))));
    await tester.pump();
    expect(chatFocusNode.hasFocus, isFalse, reason: 'main has no outer TextFieldTapRegion on desktop');
    expect(tester.testTextInput.hasAnyClients, isFalse);
    await sendPress.up();
    await tester.pump();
    expect(sent, hasLength(1));
    expect(sent.single.$1, 'desktop send');
  });

  testWidgets('desktop model chip pointer-down unfocuses like main and still opens the dialog', (tester) async {
    final chatFocusNode = await _pumpConversation(tester);
    final chatField = find.byKey(const Key('chat_input'));

    await tester.tap(chatField);
    await tester.pump();
    expect(chatFocusNode.hasFocus, isTrue);

    final chipPress = await tester.startGesture(tester.getCenter(find.byKey(const Key('model_selector_btn'))));
    await tester.pump();
    expect(chatFocusNode.hasFocus, isFalse, reason: 'main unfocuses on outside pointer-down');
    expect(tester.testTextInput.hasAnyClients, isFalse);
    await chipPress.up();
    await tester.pumpAndSettle();
    expect(find.byType(ModelPickerDialog), findsOneWidget);
    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();
  });

  testWidgets('mobile pointer-down waits for deliberate tap-up before dismissing', (tester) async {
    AppPlatform.overrideIsDesktop = false;
    AppPlatform.overrideIsMobile = true;
    final mobileFocusNode = await _pumpConversation(tester);
    final mobileField = find.byKey(const Key('chat_input'));
    await tester.tap(mobileField);
    await tester.pump();
    expect(mobileFocusNode.hasFocus, isTrue);

    final mobileMessageCenter = tester.getCenter(find.text('agent answer 3'));
    final mobilePress = await tester.startGesture(mobileMessageCenter);
    await tester.pump();
    expect(mobileFocusNode.hasFocus, isTrue, reason: 'mobile classifier waits for deliberate tap-up');
    expect(tester.testTextInput.hasAnyClients, isTrue);
    await mobilePress.up();
    await tester.pump();
    expect(mobileFocusNode.hasFocus, isFalse);
    expect(tester.testTextInput.hasAnyClients, isFalse);
  });

  testWidgets('Send never dismisses the composer keyboard and still dispatches', (tester) async {
    AppPlatform.overrideIsDesktop = false;
    AppPlatform.overrideIsMobile = true;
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

  testWidgets('the model selector hides the composer keyboard while its dialog is open and after close', (
    tester,
  ) async {
    AppPlatform.overrideIsDesktop = false;
    AppPlatform.overrideIsMobile = true;
    final chatFocusNode = await _pumpConversation(tester);
    final chatField = find.byKey(const Key('chat_input'));

    await tester.tap(chatField);
    await tester.pump();
    expect(chatFocusNode.hasFocus, isTrue);

    await _showSoftwareKeyboard(tester);

    await tester.tap(find.byKey(const Key('model_selector_btn')));
    await tester.pumpAndSettle();
    expect(find.byType(ModelPickerDialog), findsOneWidget);
    expect(chatFocusNode.hasFocus, isFalse, reason: 'the mobile model picker dismisses the composer IME');
    expect(tester.testTextInput.hasAnyClients, isFalse, reason: 'the composer input connection closes while open');

    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();
    expect(find.byType(ModelPickerDialog), findsNothing);
    expect(chatFocusNode.hasFocus, isFalse, reason: 'closing the model picker never restores the keyboard');
    expect(tester.testTextInput.hasAnyClients, isFalse);
  });

  testWidgets('the thinking mode selector hides the composer keyboard while its menu is open and after close', (
    tester,
  ) async {
    AppPlatform.overrideIsDesktop = false;
    AppPlatform.overrideIsMobile = true;
    final chatFocusNode = await _pumpConversation(tester);
    final chatField = find.byKey(const Key('chat_input'));

    await tester.tap(chatField);
    await tester.pump();
    expect(chatFocusNode.hasFocus, isTrue);

    await _showSoftwareKeyboard(tester);

    await tester.tap(find.byKey(const Key('route_thinking_mode_selector_button')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('thinking_mode_option_high')), findsOneWidget);
    expect(chatFocusNode.hasFocus, isFalse, reason: 'the mobile thinking menu dismisses the composer IME');
    expect(tester.testTextInput.hasAnyClients, isFalse);

    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();
    expect(chatFocusNode.hasFocus, isFalse, reason: 'closing the thinking menu never restores the keyboard');
    expect(tester.testTextInput.hasAnyClients, isFalse);
  });

  testWidgets('after a picker closes, only an explicit composer tap raises the keyboard again', (tester) async {
    AppPlatform.overrideIsDesktop = false;
    AppPlatform.overrideIsMobile = true;
    final chatFocusNode = await _pumpConversation(tester);
    final chatField = find.byKey(const Key('chat_input'));

    await tester.tap(chatField);
    await tester.pump();
    expect(chatFocusNode.hasFocus, isTrue);

    await _showSoftwareKeyboard(tester);

    await tester.tap(find.byKey(const Key('route_thinking_mode_selector_button')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('thinking_mode_option_high')), findsOneWidget);
    expect(chatFocusNode.hasFocus, isFalse);
    expect(tester.testTextInput.hasAnyClients, isFalse);

    await tester.tap(find.byKey(const Key('thinking_mode_option_high')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('thinking_mode_option_high')), findsNothing);
    expect(chatFocusNode.hasFocus, isFalse, reason: 'a chosen option never restores focus');
    expect(tester.testTextInput.hasAnyClients, isFalse);

    await tester.tap(chatField);
    await tester.pump();
    expect(chatFocusNode.hasFocus, isTrue);
    expect(tester.testTextInput.hasAnyClients, isTrue);
  });

  testWidgets(
    'the permission mode selector hides the composer keyboard while its menu is open and after close',
    (
      tester,
    ) async {
      AppPlatform.overrideIsDesktop = false;
      AppPlatform.overrideIsMobile = true;
      final chatFocusNode = await _pumpConversation(tester);
      final chatField = find.byKey(const Key('chat_input'));

      await tester.tap(chatField);
      await tester.pump();
      expect(chatFocusNode.hasFocus, isTrue);

      await _showSoftwareKeyboard(tester);

      await tester.tap(find.byKey(const Key('permission_mode_selector_button')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('composer_permission_mode_default')), findsOneWidget);
      expect(chatFocusNode.hasFocus, isFalse, reason: 'the mobile permission menu dismisses the composer IME');
      expect(tester.testTextInput.hasAnyClients, isFalse);

      await tester.tapAt(const Offset(5, 5));
      await tester.pumpAndSettle();
      expect(chatFocusNode.hasFocus, isFalse, reason: 'closing the permission menu never restores the keyboard');
      expect(tester.testTextInput.hasAnyClients, isFalse);
    },
  );

  testWidgets('the full-access confirmation dialog hides the composer keyboard while open and after cancel', (
    tester,
  ) async {
    AppPlatform.overrideIsDesktop = false;
    AppPlatform.overrideIsMobile = true;
    final chatFocusNode = await _pumpConversation(tester);
    final chatField = find.byKey(const Key('chat_input'));

    await tester.tap(chatField);
    await tester.pump();
    expect(chatFocusNode.hasFocus, isTrue);

    await _showSoftwareKeyboard(tester);

    await tester.tap(find.byKey(const Key('permission_mode_selector_button')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('composer_permission_mode_full_access')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('full_access_confirmation_dialog')), findsOneWidget);
    expect(chatFocusNode.hasFocus, isFalse, reason: 'the mobile full-access dialog dismisses the composer IME');
    expect(tester.testTextInput.hasAnyClients, isFalse);

    await tester.tap(find.byKey(const Key('full_access_cancel_button')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('full_access_confirmation_dialog')), findsNothing);
    expect(chatFocusNode.hasFocus, isFalse, reason: 'cancelling never restores the keyboard');
    expect(tester.testTextInput.hasAnyClients, isFalse);
  });

  testWidgets('the shared workspace chip leaves the keyboard to its caller', (tester) async {
    AppPlatform.overrideIsDesktop = false;
    AppPlatform.overrideIsMobile = true;
    final focusNode = FocusNode();
    addTearDown(focusNode.dispose);
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('en'),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        home: Scaffold(
          body: Column(
            children: [
              TextField(key: const Key('probe_input'), focusNode: focusNode),
              ComposerWorkspaceChip(
                availableWorkspaces: const [_workspace],
                selectedWorkspace: _workspace,
                isLoadingWorkspaces: false,
                requiresWorkspace: false,
                hasActiveAgent: true,
                isLocked: false,
                chipBgColor: Colors.white,
                borderColor: Colors.grey,
                dimTextColor: Colors.black,
                onRefreshWorkspaces: () {},
                onWorkspaceSelected: (_) {},
                onWorkspaceCleared: () {},
                onAddNewWorkspace: () {},
              ),
            ],
          ),
        ),
      ),
    );
    await tester.tap(find.byKey(const Key('probe_input')));
    await tester.pump();
    expect(focusNode.hasFocus, isTrue);
    expect(tester.testTextInput.hasAnyClients, isTrue);

    await tester.tap(find.byKey(const Key('workspace_selector_btn')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('workspace_item_workspace-1')), findsOneWidget);
    expect(focusNode.hasFocus, isTrue, reason: 'without a caller dismissal the shared chip never touches focus');
    expect(tester.testTextInput.hasAnyClients, isTrue);

    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();
    expect(focusNode.hasFocus, isTrue);
    expect(tester.testTextInput.hasAnyClients, isTrue);
  });

  testWidgets('the agent selector hides the composer keyboard while its menu is open and after close', (
    tester,
  ) async {
    AppPlatform.overrideIsDesktop = false;
    AppPlatform.overrideIsMobile = true;
    final chatFocusNode = await _pumpNewConversation(tester);
    final chatField = find.byKey(const Key('chat_input'));

    await tester.tap(chatField);
    await tester.pump();
    expect(chatFocusNode.hasFocus, isTrue);

    await _showSoftwareKeyboard(tester);

    await tester.tap(find.byTooltip('Select Device'));
    await tester.pumpAndSettle();
    expect(chatFocusNode.hasFocus, isFalse, reason: 'the mobile agent menu dismisses the composer IME');
    expect(tester.testTextInput.hasAnyClients, isFalse);

    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();
    expect(chatFocusNode.hasFocus, isFalse, reason: 'closing the agent menu never restores the keyboard');
    expect(tester.testTextInput.hasAnyClients, isFalse);
  });

  testWidgets('the attachment control hides the composer keyboard while its sheet is open and after close', (
    tester,
  ) async {
    AppPlatform.overrideIsDesktop = false;
    AppPlatform.overrideIsMobile = true;
    final chatFocusNode = await _pumpConversation(tester);
    final chatField = find.byKey(const Key('chat_input'));

    await tester.tap(chatField);
    await tester.pump();
    expect(chatFocusNode.hasFocus, isTrue);

    await _showSoftwareKeyboard(tester);

    await tester.tap(find.byKey(const Key('composer_add_attachment')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('attachment_source_files')), findsOneWidget);
    expect(chatFocusNode.hasFocus, isFalse, reason: 'the mobile attachment sheet dismisses the composer IME');
    expect(tester.testTextInput.hasAnyClients, isFalse, reason: 'the composer input connection closes while open');

    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('attachment_source_files')), findsNothing);
    expect(chatFocusNode.hasFocus, isFalse, reason: 'closing the attachment sheet never restores the keyboard');
    expect(tester.testTextInput.hasAnyClients, isFalse);
  });

  testWidgets('the Stop control keeps the composer keyboard focused while stopping a turn', (tester) async {
    AppPlatform.overrideIsDesktop = false;
    AppPlatform.overrideIsMobile = true;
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

  testWidgets(
    'mobile parity: outside tap dismisses, drag never dismisses, Send stays inside, and recycling never restores focus',
    (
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

      // Send leaves the mobile keyboard alone and dispatches.
      await tester.enterText(chatField, 'mobile draft');
      await tester.pump();
      await tester.tap(find.byKey(const Key('send_message_btn')));
      await tester.pump();
      expect(sent, hasLength(1));
      expect(sent.single.$1, 'mobile draft');
      expect(chatFocusNode.hasFocus, isTrue);
      expect(tester.testTextInput.hasAnyClients, isTrue);

      // A tap outside drops the mobile keyboard and it stays dropped after the
      // tapped message is recycled (#488).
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

      // Dragging on mobile never dismisses; only the deliberate tap above did.
      await tester.drag(find.byKey(const Key('chat_messages_list')), const Offset(0, -160));
      await tester.pump();
      expect(chatFocusNode.hasFocus, isTrue, reason: 'dragging the timeline keeps the mobile keyboard');
      expect(tester.testTextInput.hasAnyClients, isTrue);
    },
  );

  testWidgets('mouse taps on mobile keep composer controls inside and dismiss outside', (tester) async {
    AppPlatform.overrideIsDesktop = false;
    AppPlatform.overrideIsMobile = true;
    final sent = <(String, MessageDeliveryIntent)>[];
    final chatFocusNode = await _pumpConversation(tester, sent: sent);
    final chatField = find.byKey(const Key('chat_input'));

    await tester.tap(chatField);
    await tester.pump();
    await tester.enterText(chatField, 'mouse draft');
    await tester.pump();
    expect(chatFocusNode.hasFocus, isTrue);

    final sendCenter = tester.getCenter(find.byKey(const Key('send_message_btn')));
    final mouseSend = await tester.startGesture(sendCenter, kind: PointerDeviceKind.mouse);
    await mouseSend.up();
    await tester.pump();
    expect(sent, hasLength(1));
    expect(chatFocusNode.hasFocus, isTrue, reason: 'a mouse click on Send is inside the composer group');
    expect(tester.testTextInput.hasAnyClients, isTrue);

    final messageCenter = tester.getCenter(find.text('agent answer 3'));
    final mouseTap = await tester.startGesture(messageCenter, kind: PointerDeviceKind.mouse);
    await mouseTap.up();
    await tester.pump();

    expect(chatFocusNode.hasFocus, isFalse);
    expect(tester.testTextInput.hasAnyClients, isFalse);
  });

  testWidgets('the card blank area keeps composer focus', (tester) async {
    AppPlatform.overrideIsDesktop = false;
    AppPlatform.overrideIsMobile = true;
    final chatFocusNode = await _pumpConversation(tester);
    final chatField = find.byKey(const Key('chat_input'));

    await tester.tap(chatField);
    await tester.pump();
    expect(chatFocusNode.hasFocus, isTrue);

    final surface = tester.getRect(find.byKey(const Key('composer_focus_surface')));
    await tester.tapAt(Offset(surface.right - 4, surface.top + 4));
    await tester.pump();
    expect(chatFocusNode.hasFocus, isTrue, reason: 'the TextFieldTapRegion covers the blank card area');
    expect(tester.testTextInput.hasAnyClients, isTrue);
  });

  testWidgets('the voice control keeps composer focus', (tester) async {
    AppPlatform.overrideIsDesktop = false;
    AppPlatform.overrideIsMobile = true;
    final chatFocusNode = await _pumpConversation(tester, composerCapabilities: _voiceComposerCapabilities);
    final chatField = find.byKey(const Key('chat_input'));

    await tester.tap(chatField);
    await tester.pump();
    expect(chatFocusNode.hasFocus, isTrue);

    final voiceButton = find.byKey(const Key('voice_chat_btn'));
    expect(voiceButton, findsOneWidget);
    await tester.tap(voiceButton);
    await tester.pump();
    expect(chatFocusNode.hasFocus, isTrue, reason: 'the audio control is inside the composer group');
    expect(tester.testTextInput.hasAnyClients, isTrue);
  });

  testWidgets('mobile semantics inside tap keeps focus while semantics outside tap dismisses', (tester) async {
    AppPlatform.overrideIsDesktop = false;
    AppPlatform.overrideIsMobile = true;
    final semanticsHandle = tester.ensureSemantics();
    final sent = <(String, MessageDeliveryIntent)>[];
    final chatFocusNode = await _pumpConversation(tester, sent: sent);
    final chatField = find.byKey(const Key('chat_input'));

    await tester.tap(chatField);
    await tester.pump();
    await tester.enterText(chatField, 'semantics draft');
    await tester.pump();
    expect(chatFocusNode.hasFocus, isTrue);

    final sendNode = tester.semantics.find(find.byKey(const Key('send_message_btn')));
    tester.binding.platformDispatcher.onSemanticsActionEvent!(
      SemanticsActionEvent(type: SemanticsAction.tap, nodeId: sendNode.id, viewId: tester.view.viewId),
    );
    await tester.pump();
    expect(sent, hasLength(1));
    expect(sent.single.$1, 'semantics draft');
    expect(chatFocusNode.hasFocus, isTrue, reason: 'semantics activation of Send stays inside the group');
    expect(tester.testTextInput.hasAnyClients, isTrue);

    final messageNode = tester.semantics.find(find.text('agent answer 3'));
    tester.binding.platformDispatcher.onSemanticsActionEvent!(
      SemanticsActionEvent(type: SemanticsAction.tap, nodeId: messageNode.id, viewId: tester.view.viewId),
    );
    await tester.pump();
    expect(
      chatFocusNode.hasFocus,
      isFalse,
      reason: 'the region semantics tap listener handles VoiceOver/TalkBack outside dismissal',
    );
    expect(tester.testTextInput.hasAnyClients, isFalse);
    semanticsHandle.dispose();
  });

  testWidgets('mobile New Conversation header drag keeps focus while a tap dismisses and controls stay inside', (
    tester,
  ) async {
    AppPlatform.overrideIsDesktop = false;
    AppPlatform.overrideIsMobile = true;
    final sent = <(String, MessageDeliveryIntent)>[];
    final chatFocusNode = await _pumpNewConversation(tester, sent: sent);
    final chatField = find.byKey(const Key('chat_input'));
    expect(chatFocusNode.hasFocus, isTrue, reason: 'New Conversation autofocuses its composer');
    expect(tester.testTextInput.hasAnyClients, isTrue);

    final title = find.textContaining('Start a new task');
    await tester.drag(title, const Offset(0, 24));
    await tester.pump();
    expect(chatFocusNode.hasFocus, isTrue, reason: 'dragging the New Conversation header never dismisses');
    expect(tester.testTextInput.hasAnyClients, isTrue);

    await tester.tap(title);
    await tester.pump();
    expect(chatFocusNode.hasFocus, isFalse, reason: 'the shared header region dismisses New Conversation taps');
    expect(tester.testTextInput.hasAnyClients, isFalse);

    await tester.tap(chatField);
    await tester.pump();
    expect(chatFocusNode.hasFocus, isTrue);

    final surface = tester.getRect(find.byKey(const Key('composer_focus_surface')));
    await tester.tapAt(Offset(surface.right - 4, surface.top + 4));
    await tester.pump();
    expect(chatFocusNode.hasFocus, isTrue);
    expect(tester.testTextInput.hasAnyClients, isTrue);

    await tester.enterText(chatField, 'new conversation draft');
    await tester.pump();
    await tester.tap(find.byKey(const Key('send_message_btn')));
    await tester.pump();
    expect(sent, hasLength(1));
    expect(sent.single.$1, 'new conversation draft');
    expect(chatFocusNode.hasFocus, isTrue, reason: 'New Conversation Send is inside the composer group');
    expect(tester.testTextInput.hasAnyClients, isTrue);
  });

  testWidgets('mobile inline editor controls stay inside its TextFieldTapRegion while an outside tap dismisses', (
    tester,
  ) async {
    AppPlatform.overrideIsDesktop = false;
    AppPlatform.overrideIsMobile = true;
    final editableUser = CanonicalEvent(
      id: 'user-1',
      kind: EventKind.userMessage,
      text: 'original caption',
      timestamp: DateTime(2026, 1, 1),
      metadata: const {
        'request_id': 'req-root-1',
        'message_id': 'msg-root-1',
        'turn_id': 'turn-root-1',
        'replay_eligible': true,
        'input_kind': 'root_turn',
        'history_status': 'active',
      },
    );
    final chatFocusNode = await _pumpConversation(
      tester,
      messages: [editableUser, _event('answer-1', EventKind.finalAnswer, 'agent answer outside editor')],
      pickEditAttachmentFiles: () async => const [],
    );
    final chatField = find.byKey(const Key('chat_input'));
    await tester.tap(chatField);
    await tester.pump();
    expect(chatFocusNode.hasFocus, isTrue);

    expect(find.byTooltip('Edit message'), findsOneWidget);
    await tester.tap(find.byTooltip('Edit message'));
    await tester.pumpAndSettle();

    final editorFinder = find.byKey(const Key('inline_message_editor'));
    expect(editorFinder, findsOneWidget);
    final editorFocus = tester
        .widget<EditableText>(find.descendant(of: editorFinder, matching: find.byType(EditableText)))
        .focusNode;
    expect(editorFocus.hasFocus, isTrue);

    await tester.tap(editorFinder);
    await tester.pump();
    expect(editorFocus.hasFocus, isTrue);
    expect(tester.testTextInput.hasAnyClients, isTrue);

    final addAttachment = find.byKey(const Key('add_inline_edit_attachment'));
    expect(addAttachment, findsOneWidget);
    await tester.tap(addAttachment);
    await tester.pump();
    expect(editorFocus.hasFocus, isTrue, reason: 'inline editor controls sit in the EditableText tap group');
    expect(tester.testTextInput.hasAnyClients, isTrue);

    await tester.tap(find.text('agent answer outside editor'));
    await tester.pump();
    expect(editorFocus.hasFocus, isFalse, reason: 'tapping elsewhere in the timeline dismisses the inline editor');
    expect(tester.testTextInput.hasAnyClients, isFalse);
  });

  testWidgets('a Read more toggle still works and tapping timeline dismisses', (tester) async {
    AppPlatform.overrideIsDesktop = false;
    AppPlatform.overrideIsMobile = true;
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

  testWidgets('the thinking menu opens beside its chip once the keyboard inset is gone', (tester) async {
    AppPlatform.overrideIsDesktop = false;
    AppPlatform.overrideIsMobile = true;
    final chatFocusNode = await _pumpConversation(tester);

    await tester.tap(find.byKey(const Key('chat_input')));
    await tester.pump();
    expect(chatFocusNode.hasFocus, isTrue);
    await _showSoftwareKeyboard(tester);

    await _expectMenuAboveComposer(
      tester,
      chip: find.byKey(const Key('route_thinking_mode_selector_button')),
      item: find.byKey(const Key('thinking_mode_option_high')),
    );
  });

  testWidgets('the permission menu opens beside its chip once the keyboard inset is gone', (tester) async {
    AppPlatform.overrideIsDesktop = false;
    AppPlatform.overrideIsMobile = true;
    final chatFocusNode = await _pumpConversation(tester);

    await tester.tap(find.byKey(const Key('chat_input')));
    await tester.pump();
    expect(chatFocusNode.hasFocus, isTrue);
    await _showSoftwareKeyboard(tester);

    await _expectMenuAboveComposer(
      tester,
      chip: find.byKey(const Key('permission_mode_selector_button')),
      item: find.byKey(const Key('composer_permission_mode_default')),
    );
  });

  testWidgets('the thinking and permission menus stay above the composer in a small window with the keyboard open', (
    tester,
  ) async {
    AppPlatform.overrideIsDesktop = false;
    AppPlatform.overrideIsMobile = true;
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 560);
    addTearDown(tester.view.reset);
    await _pumpConversation(tester);

    await tester.tap(find.byKey(const Key('chat_input')));
    await tester.pump();
    await _showSoftwareKeyboard(tester);

    for (final (chipKey, itemKey) in [
      ('route_thinking_mode_selector_button', 'thinking_mode_option_high'),
      ('permission_mode_selector_button', 'composer_permission_mode_default'),
    ]) {
      await tester.tap(find.byKey(Key(chipKey)));
      await tester.pumpAndSettle();
      expect(find.byKey(Key(itemKey)), findsOneWidget);
      final panelFinder = find.byWidgetPredicate((widget) => widget is AppMenuPanel);
      final panel = tester.getRect(panelFinder);
      final composerTop = tester.getRect(find.byKey(const Key('composer_focus_surface'))).top;
      expect(panel.bottom, lessThanOrEqualTo(composerTop), reason: '$chipKey never covers the composer');
      expect(panel.bottom, lessThanOrEqualTo(composerTop - 8 + 1.5), reason: '$chipKey gap');
      expect(panel.bottom, greaterThanOrEqualTo(composerTop - 8 - 1.5), reason: '$chipKey gap');
      expect(panel.top, greaterThanOrEqualTo(8), reason: '$chipKey stays on screen');
      expect(panel.right, lessThanOrEqualTo(360 - 8 + 0.1), reason: '$chipKey stays on screen');
      expect(
        find.descendant(of: panelFinder, matching: find.byType(SingleChildScrollView)),
        findsOneWidget,
        reason: '$chipKey list scrolls inside the glass',
      );
      await tester.tapAt(const Offset(5, 5));
      await tester.pumpAndSettle();
    }
  });

  testWidgets('the composer workspace menu opens beside its chip once the keyboard inset is gone', (
    tester,
  ) async {
    AppPlatform.overrideIsDesktop = false;
    AppPlatform.overrideIsMobile = true;
    final chatFocusNode = await _pumpNewConversation(
      tester,
      composerCapabilities: const Capability(supportsWorkspaces: true),
      inputState: _defaultInputState.copyWith(
        activeSessionId: null,
        clearActiveSessionId: true,
        availableWorkspaces: [_workspace],
      ),
    );

    await tester.tap(find.byKey(const Key('chat_input')));
    await tester.pump();
    expect(chatFocusNode.hasFocus, isTrue);
    await _showSoftwareKeyboard(tester);

    await _expectMenuBesideChip(
      tester,
      chip: find.byKey(const Key('workspace_selector_btn')),
      item: find.byKey(const Key('workspace_item_workspace-1')),
    );
    expect(chatFocusNode.hasFocus, isFalse, reason: 'the composer workspace menu dismisses the mobile IME');
  });

  testWidgets('the agent menu opens beside its chip once the keyboard inset is gone', (tester) async {
    AppPlatform.overrideIsDesktop = false;
    AppPlatform.overrideIsMobile = true;
    final chatFocusNode = await _pumpNewConversation(tester);

    await tester.tap(find.byKey(const Key('chat_input')));
    await tester.pump();
    expect(chatFocusNode.hasFocus, isTrue);
    await _showSoftwareKeyboard(tester);

    await _expectMenuBesideChip(
      tester,
      chip: find.byTooltip('Select Device'),
      item: find.descendant(of: find.byType(AppMenuRow<String>), matching: find.text('SanadAgent')),
    );
  });

  testWidgets('the runtime-notice model picker dismisses the mobile keyboard', (tester) async {
    AppPlatform.overrideIsDesktop = false;
    AppPlatform.overrideIsMobile = true;
    final chatFocusNode = await _pumpConversation(
      tester,
      inputState: _defaultInputState.copyWith(
        runtimeNotice: const RuntimeNotice(
          sessionId: _sessionId,
          status: 'blocked',
          reason: 'provider',
          title: 'Provider problem',
          actions: ['change_provider'],
        ),
      ),
    );
    final chatField = find.byKey(const Key('chat_input'));

    await tester.tap(chatField);
    await tester.pump();
    expect(chatFocusNode.hasFocus, isTrue);
    await _showSoftwareKeyboard(tester);

    final l10n = AppLocalizations.of(tester.element(chatField))!;
    await tester.tap(find.text(l10n.changeProvider));
    await tester.pumpAndSettle();
    expect(find.byType(ModelPickerDialog), findsOneWidget);
    expect(chatFocusNode.hasFocus, isFalse, reason: 'the runtime-notice picker dismisses the mobile IME');
    expect(tester.testTextInput.hasAnyClients, isFalse);
  });

  testWidgets('a mobile hardware keyboard keeps focus and typing when a menu opens', (tester) async {
    AppPlatform.overrideIsDesktop = false;
    AppPlatform.overrideIsMobile = true;
    final chatFocusNode = await _pumpConversation(tester);

    await tester.tap(find.byKey(const Key('chat_input')));
    await tester.pump();
    expect(chatFocusNode.hasFocus, isTrue);
    expect(tester.testTextInput.hasAnyClients, isTrue);

    // No software keyboard inset: a hardware keyboard is attached.
    await tester.tap(find.byKey(const Key('route_thinking_mode_selector_button')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('thinking_mode_option_high')), findsOneWidget, reason: 'opens immediately');
    expect(chatFocusNode.hasFocus, isTrue, reason: 'nothing visible was hidden');
    expect(tester.testTextInput.hasAnyClients, isTrue);

    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();
    expect(chatFocusNode.hasFocus, isTrue);
    expect(tester.testTextInput.hasAnyClients, isTrue);
  });

  testWidgets('the dismissal helper is a no-op on desktop even with an inset', (tester) async {
    AppPlatform.overrideIsDesktop = true;
    AppPlatform.overrideIsMobile = false;
    addTearDown(() {
      AppPlatform.overrideIsDesktop = null;
      AppPlatform.overrideIsMobile = null;
    });
    final focusNode = FocusNode();
    addTearDown(focusNode.dispose);

    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('en'),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        home: Scaffold(
          body: Column(
            children: [
              TextField(key: const Key('probe_input'), focusNode: focusNode),
              Builder(
                builder: (context) => TextButton(
                  key: const Key('dismiss_probe'),
                  onPressed: () => dismissComposerKeyboardForOverlay(context),
                  child: const Text('dismiss'),
                ),
              ),
            ],
          ),
        ),
      ),
    );
    await tester.tap(find.byKey(const Key('probe_input')));
    await tester.pump();
    expect(focusNode.hasFocus, isTrue);
    expect(tester.testTextInput.hasAnyClients, isTrue);

    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    addTearDown(tester.view.resetViewInsets);
    await tester.pump();

    await tester.tap(find.byKey(const Key('dismiss_probe')));
    await tester.pump();
    expect(focusNode.hasFocus, isTrue, reason: 'desktop keeps main focus behavior');
    expect(tester.testTextInput.hasAnyClients, isTrue);

    // The drawer hook shares the same mobile-only gate.
    dismissComposerKeyboardForDrawer();
    await tester.pump();
    expect(focusNode.hasFocus, isTrue, reason: 'desktop keeps main focus behavior');
    expect(tester.testTextInput.hasAnyClients, isTrue);
  });
}

/// Simulates a visible software keyboard: the product reads the view inset,
/// so a test that never sets it is a hardware-keyboard device.
Future<void> _showSoftwareKeyboard(WidgetTester tester) async {
  tester.view.viewInsets = const FakeViewPadding(bottom: 300);
  addTearDown(tester.view.resetViewInsets);
  await tester.pump();
}

/// Opens [chip] while the keyboard inset is up, lets the inset animate down
/// the way a real keyboard does, and asserts the menu ends beside the chip.
///
/// A one-frame inset jump (old Android) is a known framework limit: the popup
/// keeps the pre-jump anchor. The owner's device check covers it, and
/// `MenuAnchor` is the fallback if a device shows the problem.
Future<void> _expectMenuBesideChip(
  WidgetTester tester, {
  required Finder chip,
  required Finder item,
}) async {
  await tester.tap(chip);
  await tester.pump();
  expect(item, findsOneWidget);
  for (final bottom in [200.0, 100.0, 0.0]) {
    tester.view.viewInsets = FakeViewPadding(bottom: bottom);
    await tester.pump(const Duration(milliseconds: 80));
  }
  await tester.pumpAndSettle();
  final chipRect = tester.getRect(chip);
  final itemRect = tester.getRect(item);
  expect(
    chipRect.top - itemRect.top,
    lessThan(220),
    reason: 'the menu sits beside its chip, not a keyboard height above it',
  );
  await tester.tapAt(const Offset(5, 5));
  await tester.pumpAndSettle();
}

/// Opens a composer menu that anchors above the composer while the keyboard
/// inset is up, lets the inset animate down the way a real keyboard does, and
/// asserts the menu followed the composer and keeps its gap above it.
Future<void> _expectMenuAboveComposer(
  WidgetTester tester, {
  required Finder chip,
  required Finder item,
}) async {
  await tester.tap(chip);
  await tester.pump();
  expect(item, findsOneWidget);
  for (final bottom in [200.0, 100.0, 0.0]) {
    tester.view.viewInsets = FakeViewPadding(bottom: bottom);
    await tester.pump(const Duration(milliseconds: 80));
  }
  await tester.pumpAndSettle();
  final composerTop = tester.getRect(find.byKey(const Key('composer_focus_surface'))).top;
  final panel = tester.getRect(find.byWidgetPredicate((widget) => widget is AppMenuPanel));
  expect(panel.bottom, lessThanOrEqualTo(composerTop), reason: 'the menu never covers the composer');
  expect(panel.bottom, lessThanOrEqualTo(composerTop - 8 + 1.5));
  expect(
    panel.bottom,
    greaterThanOrEqualTo(composerTop - 8 - 1.5),
    reason: 'the menu stays one gap above the composer after the keyboard closes',
  );
  expect(panel.top, greaterThanOrEqualTo(0));
  await tester.tapAt(const Offset(5, 5));
  await tester.pumpAndSettle();
}

Future<FocusNode> _pumpConversation(
  WidgetTester tester, {
  ConversationInputState inputState = _defaultInputState,
  List<(String, MessageDeliveryIntent)>? sent,
  VoidCallback? onStop,
  List<CanonicalEvent>? messages,
  Capability composerCapabilities = _composerCapabilities,
  Future<List<InlineEditAttachmentSelection>> Function()? pickEditAttachmentFiles,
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
    capabilitiesByAgentId: {'agent-1': composerCapabilities},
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
        onSendMessage: (message, {intent = MessageDeliveryIntent.auto, sendStamp}) {
          sent?.add((message, intent));
        },
        onStop: onStop,
        sessionId: _sessionId,
        composerSessionId: _sessionId,
        initialViewportAnchorEventId: 'user-1',
        visualState: ConversationVisualState.activeSession,
        executionSnapshot: inputState.executionSnapshot,
        pickEditAttachmentFiles: pickEditAttachmentFiles,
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

Future<FocusNode> _pumpNewConversation(
  WidgetTester tester, {
  List<(String, MessageDeliveryIntent)>? sent,
  Capability composerCapabilities = _composerCapabilities,
  ConversationInputState? inputState,
}) async {
  final capabilitiesCubit = _StaticDeviceCapabilitiesCubit(
    capabilities: _activeCapabilitiesStore,
    agentCubit: _activeAgentCubit,
    capabilitiesByAgentId: {'agent-1': composerCapabilities},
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
        onSendMessage: (message, {intent = MessageDeliveryIntent.auto, sendStamp}) {
          sent?.add((message, intent));
        },
        visualState: ConversationVisualState.newConversation,
      ),
    ),
  );
  await tester.pump();
  await tester.pump();

  _activeInputCubit.emitTestState(
    inputState ?? _defaultInputState.copyWith(activeSessionId: null, clearActiveSessionId: true),
  );
  await tester.pump();
  await tester.pump();
  await tester.pump();

  final chatField = find.byKey(const Key('chat_input'));
  expect(chatField, findsOneWidget);
  return tester.widget<TextField>(chatField).focusNode!;
}

// Test-local bootstrap shared by the pump helpers; assigned in setUp.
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
  Stream<String> get refreshedDevices => const Stream.empty();

  @override
  Future<void> ensureFreshForAgent(DeviceConfig agent, {bool force = false}) async {}
}

class _FakeProviderClient extends ProviderSetupClient {
  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();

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
