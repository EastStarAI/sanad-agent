import 'dart:ui' show SemanticsAction;

import 'package:sanad_client/features/conversations/data/media/mobile_attachment_picker.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_workspace_coordinator.dart';
import 'package:sanad_client/core/di/injection.dart';
import 'package:sanad_client/features/conversations/domain/models/session.dart';
import 'package:sanad_client/features/conversations/domain/models/thinking_control.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/conversation_input_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/conversation_input_state.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_messages_cubit.dart';
import 'package:sanad_client/features/provider_setup/data/models/model_cache_snapshot_dto.dart';
import 'package:sanad_client/features/provider_setup/data/models/provider_instance_dto.dart';
import 'package:sanad_client/features/provider_setup/data/provider_setup_client.dart';
import 'package:sanad_client/features/provider_setup/presentation/bloc/provider_usage_cubit.dart';
import 'package:sanad_client/features/conversations/domain/models/slash_command_entry.dart';
import 'package:sanad_client/features/conversations/domain/diagnostics/conversation_latency_trace.dart';
import 'package:sanad_client/features/conversations/domain/models/message_delivery_intent.dart';
import 'package:sanad_client/features/conversations/domain/models/runtime_notice.dart';
import 'package:sanad_client/features/conversations/domain/models/device_workspace.dart';
import 'package:sanad_client/features/conversations/domain/models/session_execution_snapshot.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/composer_slash_commands_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/controllers/slash_command_text_controller.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/conversation_input/conversation_input_composer.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/conversation_input/conversation_input_slices.dart';
import 'package:sanad_client/features/devices/domain/models/capability.dart';
import 'package:sanad_client/features/dictation/domain/dictation_audio_capture.dart';
import 'package:sanad_client/features/dictation/domain/dictation_transport.dart';
import 'package:sanad_client/features/dictation/domain/dictation_transport_resolver.dart';
import 'package:sanad_client/features/dictation/presentation/bloc/dictation_cubit.dart';
import 'package:sanad_client/features/dictation/presentation/bloc/dictation_state.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/voice/presentation/bloc/voice_stream_cubit.dart';
import 'package:sanad_client/infrastructure/local_tools/workspace_policy.dart';
import 'package:sanad_client/utils/app_platform.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:sanad_client/core/presentation/widgets/app_progress_indicator.dart';
import 'package:sanad_client/core/presentation/bloc/locale/locale_cubit.dart' show kSupportedLocales;
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/composer_conversation_scope.dart';
import '../helpers/dictation_fakes.dart';
import '../helpers/pump_app.dart';

void main() {
  late SlashCommandTextController chatController;
  late FocusNode focusNode;
  late ComposerSlashCommandsCubit slashCubit;
  late FakeVoiceStreamCubit voiceCubit;

  final agent = DeviceConfig(id: 'agent-1', name: 'SanadAgent', isOnline: true);
  final offlineAgent = DeviceConfig(id: 'agent-1', name: 'SanadAgent', isOnline: false);
  final onlineAgentSlice = ConversationInputAgentSlice(
    activeAgent: agent,
    agents: [agent],
  );
  final offlineAgentSlice = ConversationInputAgentSlice(
    activeAgent: offlineAgent,
    agents: [offlineAgent],
  );

  setUp(() {
    AppPlatform.overrideIsMobile = null;
    chatController = SlashCommandTextController();
    focusNode = FocusNode();
    slashCubit = ComposerSlashCommandsCubit(
      searcher: ({query, workspaceId}) async => const <SlashCommandEntry>[],
    );
    voiceCubit = FakeVoiceStreamCubit();
  });

  tearDown(() async {
    AppPlatform.overrideIsMobile = null;
    chatController.dispose();
    focusNode.dispose();
    await slashCubit.close();
  });

  ConversationInputSlice idleSlice({
    SessionExecutionSnapshot? executionSnapshot,
    bool isAwaitingMessageAcceptance = false,
    DeviceWorkspace? selectedWorkspace,
    WorkspacePermissionMode permissionMode = WorkspacePermissionMode.defaultMode,
  }) => ConversationInputSlice(
    isProcessing: false,
    nextMessageModel: null,
    nextMessageProviderId: null,
    nextMessageThinkingMode: null,
    availableWorkspaces: selectedWorkspace == null ? [] : [selectedWorkspace],
    selectedWorkspace: selectedWorkspace,
    isLoadingWorkspaces: false,
    requiresWorkspace: false,
    permissionMode: permissionMode,
    isLoadingPermissionMode: false,
    pendingSuspendedRequest: null,
    runtimeNotice: null,
    executionSnapshot: executionSnapshot,
    isAwaitingMessageAcceptance: isAwaitingMessageAcceptance,
    queuedMessages: [],
  );

  Future<void> pumpComposer(
    WidgetTester tester, {
    required Capability capabilities,
    required ConversationInputSlice inputSlice,
    required ConversationInputAgentSlice agentSlice,
    void Function({MessageDeliveryIntent intent, SendLatencyStamp? sendStamp})? onSendAttempt,
    Future<List<XFile>> Function()? pickAttachmentFiles,
    MobileAttachmentPicker? mobileAttachmentPicker,
    SessionCubit? sessionCubit,
    ConversationInputCubit? inputCubit,
    DictationCubit? dictationCubit,
  }) {
    // The composer's model/provider picker is always present, so the composer
    // always needs the conversation scope it binds to. A test that passes no
    // session gets the "no conversation context" stub rather than a missing
    // provider.
    final conversationScope = sessionCubit ?? StubSessionCubit();
    if (sessionCubit == null) addTearDown(conversationScope.close);
    final messagesScope = StubSessionMessagesCubit();
    addTearDown(messagesScope.close);
    return tester.pumpWidget(
      MultiBlocProvider(
        providers: [
          BlocProvider<ComposerSlashCommandsCubit>.value(value: slashCubit),
          BlocProvider<VoiceStreamCubit>.value(value: voiceCubit),
          BlocProvider<SessionCubit>.value(value: conversationScope),
          BlocProvider<SessionMessagesCubit>.value(value: messagesScope),
          if (inputCubit != null) BlocProvider<ConversationInputCubit>.value(value: inputCubit),
          if (dictationCubit != null) BlocProvider<DictationCubit>.value(value: dictationCubit),
        ],
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: kSupportedLocales,
          home: Scaffold(
            body: ConversationInputComposer(
              chatController: chatController,
              chatFocusNode: focusNode,
              agentSlice: agentSlice,
              inputSlice: inputSlice,
              capabilities: capabilities,
              inputBgColor: Colors.white,
              borderColor: Colors.grey,
              dimTextColor: Colors.black54,
              chipBgColor: Colors.grey.shade200,
              onSelectSlashSuggestion: (_) {},
              onSendAttempt: onSendAttempt ?? ({intent = MessageDeliveryIntent.auto, sendStamp}) {},
              onStop: () {},
              sessionId: 'session-1',
              onConfirmFullAccess: () async => true,
              agentSelectorKey: GlobalKey<PopupMenuButtonState<String>>(),
              onPickAndCreateWorkspace: (_) async {},
              pickAttachmentFiles: pickAttachmentFiles,
              mobileAttachmentPicker: mobileAttachmentPicker,
            ),
          ),
        ),
      ),
    );
  }

  testWidgets('permission mode picker exposes the execution root as its tooltip', (tester) async {
    await pumpComposer(
      tester,
      capabilities: const Capability(supportsToolPermissions: true),
      inputSlice: idleSlice(
        selectedWorkspace: const DeviceWorkspace(
          id: 'exec_root:/worktrees/lt-339',
          name: 'lt-339',
          path: '/worktrees/lt-339',
        ),
      ),
      agentSlice: onlineAgentSlice,
    );
    await tester.pump();

    final chip = tester.widget<PopupMenuButton<WorkspacePermissionMode>>(
      find.byKey(const Key('permission_mode_selector_button')),
    );
    expect(chip.tooltip, contains('/worktrees/lt-339'));
  });

  testWidgets('a restored run session shows Full access with its path', (
    tester,
  ) async {
    await pumpComposer(
      tester,
      capabilities: const Capability(supportsToolPermissions: true),
      inputSlice: idleSlice(
        selectedWorkspace: const DeviceWorkspace(
          id: 'exec_root:/private/tmp/sanad-351-root',
          name: 'sanad-351-root',
          path: '/private/tmp/sanad-351-root',
        ),
        permissionMode: WorkspacePermissionMode.fullAccess,
      ),
      agentSlice: onlineAgentSlice,
    );
    await tester.pump();

    expect(find.text('Full Access'), findsOneWidget);
    final chip = tester.widget<PopupMenuButton<WorkspacePermissionMode>>(
      find.byKey(const Key('permission_mode_selector_button')),
    );
    expect(chip.tooltip, contains('Full Access'));
    expect(chip.tooltip, contains('/private/tmp/sanad-351-root'));
  });

  testWidgets('permission mode picker stays hidden for a session with no path', (tester) async {
    await pumpComposer(
      tester,
      capabilities: const Capability(supportsToolPermissions: true),
      inputSlice: idleSlice(),
      agentSlice: onlineAgentSlice,
    );
    await tester.pump();

    expect(find.byKey(const Key('permission_mode_selector_button')), findsNothing);
  });

  testWidgets('permission mode menu items carry driver keys', (tester) async {
    await pumpComposer(
      tester,
      capabilities: const Capability(supportsToolPermissions: true),
      inputSlice: idleSlice(
        selectedWorkspace: const DeviceWorkspace(id: 'workspace-1', name: 'Project', path: '/project'),
      ),
      agentSlice: onlineAgentSlice,
    );
    await tester.pump();
    await tester.tap(find.byKey(const Key('permission_mode_selector_button')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('composer_permission_mode_default')), findsOneWidget);
    expect(find.byKey(const Key('composer_permission_mode_full_access')), findsOneWidget);
  });

  testWidgets('mic visibility follows the agent, never the dictation capability', (tester) async {
    final dictation = DictationCubit(
      resolver: _UnavailableResolver(),
      capture: _NoopCapture(),
      sessionIdFactory: () => 'session-1',
    );
    addTearDown(dictation.close);

    await pumpComposer(
      tester,
      // The daemon says dictation is disabled for this agent; the button must
      // still be rendered (inactive) so its explanation stays reachable.
      capabilities: const Capability(supportsDictation: false),
      inputSlice: idleSlice(),
      agentSlice: onlineAgentSlice,
      dictationCubit: dictation,
    );
    await tester.pump();

    expect(find.byKey(const Key('dictation_mic_btn')), findsOneWidget);
  });

  testWidgets('clicking blank composer surface focuses the text input', (
    tester,
  ) async {
    await pumpComposer(
      tester,
      capabilities: const Capability(),
      inputSlice: idleSlice(),
      agentSlice: onlineAgentSlice,
    );
    await tester.pump();
    focusNode.unfocus();
    await tester.pump();
    expect(focusNode.hasFocus, isFalse);

    final surface = find.byKey(const Key('composer_focus_surface'));
    final rect = tester.getRect(surface);
    await tester.tapAt(Offset(rect.right - 12, rect.top + 12));
    await tester.pump();

    expect(focusNode.hasFocus, isTrue);
  });

  testWidgets('attachment picker is accessible, invoked once, and preserves text focus', (tester) async {
    var pickerCalls = 0;
    const workspace = DeviceWorkspace(id: 'workspace-1', name: 'Project', path: '/project');
    await pumpComposer(
      tester,
      capabilities: const Capability(
        supportsAttachments: true,
        attachmentMaxFileBytes: 5 * 1024 * 1024,
        attachmentMaxFilesPerMessage: 4,
        attachmentMaxTotalBytesPerMessage: 20 * 1024 * 1024,
        supportsToolPermissions: true,
      ),
      inputSlice: idleSlice(selectedWorkspace: workspace),
      agentSlice: onlineAgentSlice,
      pickAttachmentFiles: () async {
        pickerCalls += 1;
        return const <XFile>[];
      },
    );
    await tester.enterText(find.byKey(const Key('chat_input')), 'keep this draft');
    final addButton = find.byKey(const Key('composer_add_attachment'));
    expect(addButton, findsOneWidget);
    final semantics = tester.getSemantics(addButton);
    expect(semantics.tooltip, 'Add attachments');
    expect(semantics.getSemanticsData().hasAction(SemanticsAction.tap), isTrue);
    expect(semantics.getSemanticsData().flagsCollection.isButton, isTrue);
    expect(tester.getCenter(addButton).dx, lessThan(tester.getCenter(find.text('Default')).dx));

    await tester.tap(addButton);
    await tester.pump();

    expect(pickerCalls, 1);
    expect(chatController.text, 'keep this draft');
    expect(focusNode.hasFocus, isTrue);
  });

  testWidgets('cancelling the mobile files picker leaves the keyboard hidden and a chosen file restores focus', (
    tester,
  ) async {
    AppPlatform.overrideIsMobile = true;
    addTearDown(() => AppPlatform.overrideIsMobile = null);
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    addTearDown(tester.view.resetViewInsets);

    var files = const <XFile>[];
    const workspace = DeviceWorkspace(id: 'workspace-1', name: 'Project', path: '/project');
    await pumpComposer(
      tester,
      capabilities: const Capability(supportsAttachments: true, supportsToolPermissions: true),
      inputSlice: idleSlice(selectedWorkspace: workspace),
      agentSlice: onlineAgentSlice,
      pickAttachmentFiles: () async => files,
    );

    await tester.tap(find.byKey(const Key('chat_input')));
    await tester.pump();
    expect(focusNode.hasFocus, isTrue);

    await tester.tap(find.byKey(const Key('composer_add_attachment')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('attachment_source_files')), findsOneWidget);
    expect(focusNode.hasFocus, isFalse, reason: 'the sheet dismisses the mobile keyboard');

    await tester.tap(find.byKey(const Key('attachment_source_files')));
    await tester.pumpAndSettle();
    expect(focusNode.hasFocus, isFalse, reason: 'cancelling the native picker attaches nothing');

    files = [
      XFile.fromData(Uint8List.fromList(const [1, 2, 3]), name: 'note.txt'),
    ];
    await tester.tap(find.byKey(const Key('composer_add_attachment')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('attachment_source_files')));
    await tester.pumpAndSettle();
    expect(focusNode.hasFocus, isTrue, reason: 'a picked file returns focus as before');
  });

  testWidgets('mobile attach button offers camera, photo library, and files', (tester) async {
    AppPlatform.overrideIsMobile = true;
    addTearDown(() => AppPlatform.overrideIsMobile = null);
    var filePickerCalls = 0;
    var cameraCalls = 0;
    var galleryCalls = 0;
    const workspace = DeviceWorkspace(id: 'workspace-1', name: 'Project', path: '/project');
    await pumpComposer(
      tester,
      capabilities: const Capability(supportsAttachments: true, supportsToolPermissions: true),
      inputSlice: idleSlice(selectedWorkspace: workspace),
      agentSlice: onlineAgentSlice,
      pickAttachmentFiles: () async {
        filePickerCalls += 1;
        return const <XFile>[];
      },
      mobileAttachmentPicker: MobileAttachmentPicker(
        pickCamera: () async {
          cameraCalls += 1;
          return XFile.fromData(Uint8List(0), name: 'camera.jpg');
        },
        pickGallery: () async {
          galleryCalls += 1;
          return const <XFile>[];
        },
        recoverCapture: () async => const <XFile>[],
      ),
    );

    await tester.tap(find.byKey(const Key('composer_add_attachment')));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('attachment_source_camera')), findsOneWidget);
    expect(find.byKey(const Key('attachment_source_gallery')), findsOneWidget);
    expect(find.byKey(const Key('attachment_source_files')), findsOneWidget);
    expect(filePickerCalls, 0);

    await tester.tap(find.byKey(const Key('attachment_source_camera')));
    await tester.pumpAndSettle();

    expect(cameraCalls, 1);
    expect(galleryCalls, 0);
    expect(filePickerCalls, 0);
  });

  testWidgets('mobile photo library choice picks from the gallery only', (tester) async {
    AppPlatform.overrideIsMobile = true;
    addTearDown(() => AppPlatform.overrideIsMobile = null);
    var cameraCalls = 0;
    var galleryCalls = 0;
    await pumpComposer(
      tester,
      capabilities: const Capability(supportsAttachments: true, supportsToolPermissions: true),
      inputSlice: idleSlice(),
      agentSlice: onlineAgentSlice,
      mobileAttachmentPicker: MobileAttachmentPicker(
        pickCamera: () async {
          cameraCalls += 1;
          return null;
        },
        pickGallery: () async {
          galleryCalls += 1;
          return const <XFile>[];
        },
        recoverCapture: () async => const <XFile>[],
      ),
    );

    await tester.tap(find.byKey(const Key('composer_add_attachment')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('attachment_source_gallery')));
    await tester.pumpAndSettle();

    expect(galleryCalls, 1);
    expect(cameraCalls, 0);
  });

  testWidgets('mobile files choice keeps the document picker unchanged', (tester) async {
    AppPlatform.overrideIsMobile = true;
    addTearDown(() => AppPlatform.overrideIsMobile = null);
    var filePickerCalls = 0;
    await pumpComposer(
      tester,
      capabilities: const Capability(supportsAttachments: true, supportsToolPermissions: true),
      inputSlice: idleSlice(),
      agentSlice: onlineAgentSlice,
      pickAttachmentFiles: () async {
        filePickerCalls += 1;
        return const <XFile>[];
      },
      mobileAttachmentPicker: MobileAttachmentPicker(
        pickCamera: () async => null,
        pickGallery: () async => const <XFile>[],
        recoverCapture: () async => const <XFile>[],
      ),
    );

    await tester.tap(find.byKey(const Key('composer_add_attachment')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('attachment_source_files')));
    await tester.pumpAndSettle();

    expect(filePickerCalls, 1);
  });

  testWidgets('desktop attach button opens the document picker with no sheet', (tester) async {
    AppPlatform.overrideIsMobile = false;
    addTearDown(() => AppPlatform.overrideIsMobile = null);
    var filePickerCalls = 0;
    var cameraCalls = 0;
    await pumpComposer(
      tester,
      capabilities: const Capability(supportsAttachments: true, supportsToolPermissions: true),
      inputSlice: idleSlice(),
      agentSlice: onlineAgentSlice,
      pickAttachmentFiles: () async {
        filePickerCalls += 1;
        return const <XFile>[];
      },
      mobileAttachmentPicker: MobileAttachmentPicker(
        pickCamera: () async {
          cameraCalls += 1;
          return null;
        },
        pickGallery: () async => const <XFile>[],
        recoverCapture: () async => const <XFile>[],
      ),
    );

    await tester.tap(find.byKey(const Key('composer_add_attachment')));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('attachment_source_camera')), findsNothing);
    expect(filePickerCalls, 1);
    expect(cameraCalls, 0);
  });

  testWidgets('shows voice button when input is empty and supportsVoiceCall is true', (tester) async {
    await pumpComposer(
      tester,
      capabilities: const Capability(supportsVoiceCall: true),
      inputSlice: idleSlice(),
      agentSlice: onlineAgentSlice,
    );
    await tester.pump();

    expect(find.byKey(const Key('voice_chat_btn')), findsOneWidget);
    expect(find.byKey(const Key('send_message_btn')), findsNothing);
  });

  testWidgets('hides voice button and shows send button when input has content', (tester) async {
    await pumpComposer(
      tester,
      capabilities: const Capability(supportsVoiceCall: true),
      inputSlice: idleSlice(),
      agentSlice: onlineAgentSlice,
    );
    await tester.pump();

    await tester.enterText(find.byType(TextField), 'hello sanad');
    await tester.pump();

    expect(find.byKey(const Key('voice_chat_btn')), findsNothing);
    expect(find.byKey(const Key('send_message_btn')), findsOneWidget);
  });

  testWidgets('shows acceptance spinner and disables duplicate send while awaiting canonical acceptance', (
    tester,
  ) async {
    await pumpComposer(
      tester,
      capabilities: const Capability(supportsVoiceCall: true),
      inputSlice: idleSlice(isAwaitingMessageAcceptance: true),
      agentSlice: onlineAgentSlice,
    );
    await tester.enterText(find.byKey(const Key('chat_input')), 'hello sanad');
    await tester.pump();

    expect(find.byKey(const Key('send_message_acceptance_indicator')), findsOneWidget);
    expect(find.byKey(const Key('send_message_btn')), findsNothing);
    expect(find.byType(AppProgressIndicator), findsOneWidget);
    expect(
      tester.widget<IconButton>(find.byKey(const Key('send_message_acceptance_indicator'))).onPressed,
      isNull,
    );
  });

  testWidgets('Enter sends auto while Ctrl and Command Enter request queue', (tester) async {
    final intents = <MessageDeliveryIntent>[];
    await pumpComposer(
      tester,
      capabilities: const Capability(),
      inputSlice: idleSlice(),
      agentSlice: onlineAgentSlice,
      onSendAttempt: ({intent = MessageDeliveryIntent.auto, sendStamp}) => intents.add(intent),
    );
    await tester.enterText(find.byKey(const Key('chat_input')), 'follow up');
    await tester.tap(find.byKey(const Key('chat_input')));

    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);

    expect(intents, [MessageDeliveryIntent.auto, MessageDeliveryIntent.queue, MessageDeliveryIntent.queue]);
  });

  testWidgets('Shift+Enter inserts a composer line break without sending', (tester) async {
    final intents = <MessageDeliveryIntent>[];
    await pumpComposer(
      tester,
      capabilities: const Capability(),
      inputSlice: idleSlice(),
      agentSlice: onlineAgentSlice,
      onSendAttempt: ({intent = MessageDeliveryIntent.auto, sendStamp}) => intents.add(intent),
    );
    final inputFinder = find.byKey(const Key('chat_input'));
    await tester.enterText(inputFinder, 'first line');
    await tester.tap(inputFinder);
    chatController.selection = TextSelection.collapsed(offset: chatController.text.length);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pump();

    expect(chatController.exportPlainText(), 'first line\n');
    expect(intents, isEmpty);
  });

  testWidgets('mobile Enter remains a multiline action and does not send', (tester) async {
    AppPlatform.overrideIsMobile = true;
    final intents = <MessageDeliveryIntent>[];
    await pumpComposer(
      tester,
      capabilities: const Capability(),
      inputSlice: idleSlice(),
      agentSlice: onlineAgentSlice,
      onSendAttempt: ({intent = MessageDeliveryIntent.auto, sendStamp}) => intents.add(intent),
    );

    final inputFinder = find.byKey(const Key('chat_input'));
    await tester.enterText(inputFinder, 'first line');
    await tester.tap(inputFinder);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.enterText(inputFinder, 'first line\nsecond line');
    await tester.pump();

    final input = tester.widget<TextField>(inputFinder);
    expect(input.keyboardType, TextInputType.multiline);
    expect(input.textInputAction, TextInputAction.newline);
    expect(chatController.exportPlainText(), 'first line\nsecond line');
    expect(intents, isEmpty);
  });

  testWidgets('running send button explains steer and explicit queue shortcuts', (tester) async {
    await pumpComposer(
      tester,
      capabilities: const Capability(),
      inputSlice: idleSlice(
        executionSnapshot: SessionExecutionSnapshot(
          sessionId: 'session-1',
          state: SessionExecutionState.running,
          workItemId: 'work-1',
          requestId: 'request-1',
          revision: 1,
          updatedAt: DateTime.utc(2026, 7, 15),
        ),
      ),
      agentSlice: onlineAgentSlice,
    );
    await tester.enterText(find.byKey(const Key('chat_input')), 'follow up');
    await tester.pump();

    expect(
      find.byTooltip(
        'Enter: steer the reply\n${AppPlatform.isMacOS ? 'Cmd' : 'Ctrl'}+Enter: add to queue\nShift+Enter: new line',
      ),
      findsOneWidget,
    );
    expect(
      find.bySemanticsLabel(
        'Enter: steer the reply, ${AppPlatform.isMacOS ? 'Cmd' : 'Ctrl'}+Enter: add to queue, Shift+Enter: new line',
      ),
      findsOneWidget,
    );
  });

  testWidgets('hides voice button when supportsVoiceCall is false', (
    tester,
  ) async {
    await pumpComposer(
      tester,
      capabilities: const Capability(supportsVoiceCall: false),
      inputSlice: idleSlice(),
      agentSlice: onlineAgentSlice,
    );
    await tester.pump();

    expect(find.byKey(const Key('voice_chat_btn')), findsNothing);
    expect(find.byKey(const Key('send_message_btn')), findsOneWidget);
  });

  testWidgets('hides voice button when agent is offline even with empty input', (tester) async {
    await pumpComposer(
      tester,
      capabilities: const Capability(supportsVoiceCall: true),
      inputSlice: idleSlice(),
      agentSlice: offlineAgentSlice,
    );
    await tester.pump();

    expect(find.byKey(const Key('voice_chat_btn')), findsNothing);
    // Send button is still shown as an affordance for offline agents.
    expect(find.byKey(const Key('send_message_btn')), findsOneWidget);
  });

  testWidgets('hides voice button and shows stop button when agent is processing', (tester) async {
    const processingSlice = ConversationInputSlice(
      isProcessing: true,
      nextMessageModel: null,
      nextMessageProviderId: null,
      nextMessageThinkingMode: null,
      availableWorkspaces: [],
      selectedWorkspace: null,
      isLoadingWorkspaces: false,
      requiresWorkspace: false,
      permissionMode: WorkspacePermissionMode.defaultMode,
      isLoadingPermissionMode: false,
      pendingSuspendedRequest: null,
      runtimeNotice: null,
      executionSnapshot: SessionExecutionSnapshot(
        sessionId: 'session-1',
        state: SessionExecutionState.running,
        workItemId: 'work-1',
        requestId: 'request-1',
        revision: 1,
        updatedAt: null,
      ),
      queuedMessages: [],
    );
    await pumpComposer(
      tester,
      capabilities: const Capability(supportsVoiceCall: true, supportsStop: true),
      inputSlice: processingSlice,
      agentSlice: onlineAgentSlice,
    );
    await tester.pump();

    expect(find.byKey(const Key('voice_chat_btn')), findsNothing);
    expect(find.byKey(const Key('send_message_btn')), findsNothing);
    // Stop button should be visible instead
    expect(find.byIcon(Icons.stop_circle_outlined), findsOneWidget);
  });

  testWidgets('renders runtime notice banner actions above the composer', (tester) async {
    const waitingSlice = ConversationInputSlice(
      isProcessing: false,
      nextMessageModel: null,
      nextMessageProviderId: 'provider-2',
      nextMessageThinkingMode: null,
      availableWorkspaces: [],
      selectedWorkspace: null,
      isLoadingWorkspaces: false,
      requiresWorkspace: false,
      permissionMode: WorkspacePermissionMode.defaultMode,
      isLoadingPermissionMode: false,
      pendingSuspendedRequest: null,
      runtimeNotice: RuntimeNotice(
        sessionId: 'session-1',
        requestId: 'req-1',
        status: 'waiting',
        reason: 'provider_rate_limit',
        title: 'NVIDIA NIM rate limit reached',
        providerMessage: 'Rate limited by the provider.',
        retryAfterMs: 24000,
        requestsPerMinuteLimit: 38,
        actions: ['stop', 'continue_with_provider'],
      ),
      executionSnapshot: SessionExecutionSnapshot(
        sessionId: 'session-1',
        state: SessionExecutionState.waiting,
        workItemId: 'work-1',
        requestId: 'req-stop-visible',
        revision: 2,
        updatedAt: null,
      ),
      queuedMessages: [],
    );

    await pumpComposer(
      tester,
      capabilities: const Capability(supportsVoiceCall: true, supportsStop: true),
      inputSlice: waitingSlice,
      agentSlice: onlineAgentSlice,
    );
    await tester.pump();

    expect(find.text('NVIDIA NIM rate limit reached'), findsOneWidget);
    expect(find.textContaining('Continuing automatically in'), findsOneWidget);
    expect(find.text('Stop'), findsOneWidget);
    expect(find.text('Change Provider'), findsOneWidget);
  });

  testWidgets('formats long runtime recovery countdowns in localized units', (tester) async {
    final longWaitSlice = ConversationInputSlice(
      isProcessing: false,
      nextMessageModel: null,
      nextMessageProviderId: 'provider-2',
      nextMessageThinkingMode: null,
      availableWorkspaces: const [],
      selectedWorkspace: null,
      isLoadingWorkspaces: false,
      requiresWorkspace: false,
      permissionMode: WorkspacePermissionMode.defaultMode,
      isLoadingPermissionMode: false,
      pendingSuspendedRequest: null,
      runtimeNotice: RuntimeNotice(
        sessionId: 'session-1',
        requestId: 'req-long-wait',
        status: 'waiting',
        reason: 'usage_limit',
        title: 'Usage limit reached',
        providerMessage: 'Usage limit reached.',
        retryAfterMs: const Duration(days: 1, hours: 5, minutes: 10).inMilliseconds,
        actions: const ['stop'],
      ),
      queuedMessages: const [],
    );

    await pumpComposer(
      tester,
      capabilities: const Capability(supportsVoiceCall: true, supportsStop: true),
      inputSlice: longWaitSlice,
      agentSlice: onlineAgentSlice,
    );
    await tester.pump();

    expect(
      find.textContaining('Continuing automatically in 29h 10m.'),
      findsOneWidget,
    );
  });

  testWidgets('shows the stop affordance while a runtime notice is waiting even when processing is false', (
    tester,
  ) async {
    const waitingSlice = ConversationInputSlice(
      isProcessing: false,
      nextMessageModel: null,
      nextMessageProviderId: 'provider-2',
      nextMessageThinkingMode: null,
      availableWorkspaces: [],
      selectedWorkspace: null,
      isLoadingWorkspaces: false,
      requiresWorkspace: false,
      permissionMode: WorkspacePermissionMode.defaultMode,
      isLoadingPermissionMode: false,
      pendingSuspendedRequest: null,
      runtimeNotice: RuntimeNotice(
        sessionId: 'session-1',
        requestId: 'req-stop-visible',
        status: 'waiting',
        reason: 'provider_rate_limit',
        title: 'Waiting for NVIDIA NIM',
        retryAfterMs: 24000,
        actions: ['stop'],
      ),
      executionSnapshot: SessionExecutionSnapshot(
        sessionId: 'session-1',
        state: SessionExecutionState.waiting,
        workItemId: 'work-1',
        requestId: 'req-stop-visible',
        revision: 2,
        updatedAt: null,
      ),
      queuedMessages: [],
    );

    await pumpComposer(
      tester,
      capabilities: const Capability(supportsVoiceCall: true, supportsStop: true),
      inputSlice: waitingSlice,
      agentSlice: onlineAgentSlice,
    );
    await tester.pump();

    expect(find.text('Stop'), findsOneWidget);
    expect(find.byIcon(Icons.stop_circle_outlined), findsOneWidget);
  });

  testWidgets('derives Stop visibility and enabled state from all seven authoritative states', (
    tester,
  ) async {
    for (final executionState in SessionExecutionState.values) {
      await pumpComposer(
        tester,
        capabilities: const Capability(supportsStop: true),
        inputSlice: ConversationInputSlice(
          isProcessing: false,
          nextMessageModel: null,
          nextMessageProviderId: null,
          nextMessageThinkingMode: null,
          availableWorkspaces: const [],
          selectedWorkspace: null,
          isLoadingWorkspaces: false,
          requiresWorkspace: false,
          permissionMode: WorkspacePermissionMode.defaultMode,
          isLoadingPermissionMode: false,
          pendingSuspendedRequest: null,
          runtimeNotice: null,
          executionSnapshot: SessionExecutionSnapshot(
            sessionId: 'session-1',
            state: executionState,
            workItemId: executionState == SessionExecutionState.idle ? null : 'work-1',
            requestId: executionState == SessionExecutionState.idle ? null : 'request-1',
            revision: 3,
            updatedAt: null,
          ),
          queuedMessages: const [],
        ),
        agentSlice: onlineAgentSlice,
      );
      await tester.pump();

      final stopButton = find.byKey(const Key('stop_message_btn'));
      if (executionState == SessionExecutionState.idle) {
        expect(stopButton, findsNothing, reason: executionState.name);
      } else {
        expect(stopButton, findsOneWidget, reason: executionState.name);
        final button = tester.widget<IconButton>(stopButton);
        expect(
          button.onPressed != null,
          executionState != SessionExecutionState.stopping,
          reason: executionState.name,
        );
      }
    }
  });

  testWidgets('stopping replaces the Stop icon with a disabled red progress indicator', (
    tester,
  ) async {
    const stoppingSlice = ConversationInputSlice(
      isProcessing: false,
      nextMessageModel: null,
      nextMessageProviderId: null,
      nextMessageThinkingMode: null,
      availableWorkspaces: [],
      selectedWorkspace: null,
      isLoadingWorkspaces: false,
      requiresWorkspace: false,
      permissionMode: WorkspacePermissionMode.defaultMode,
      isLoadingPermissionMode: false,
      pendingSuspendedRequest: null,
      runtimeNotice: null,
      executionSnapshot: SessionExecutionSnapshot(
        sessionId: 'session-1',
        state: SessionExecutionState.stopping,
        workItemId: 'work-1',
        requestId: 'request-1',
        revision: 4,
        updatedAt: null,
      ),
      queuedMessages: [],
    );

    await pumpComposer(
      tester,
      capabilities: const Capability(supportsStop: true),
      inputSlice: stoppingSlice,
      agentSlice: onlineAgentSlice,
    );
    await tester.pump();

    final stopButton = find.byKey(const Key('stop_message_btn'));
    final progress = find.byKey(
      const Key('stop_message_progress_indicator'),
    );
    expect(stopButton, findsOneWidget);
    expect(tester.widget<IconButton>(stopButton).onPressed, isNull);
    expect(find.byIcon(Icons.stop_circle_outlined), findsNothing);
    expect(progress, findsOneWidget);
    expect(
      tester
          .widget<AppProgressIndicator>(
            find.descendant(
              of: progress,
              matching: find.byType(AppProgressIndicator),
            ),
          )
          .color,
      Theme.of(tester.element(stopButton)).colorScheme.error,
    );
    expect(find.byTooltip('Stopping response'), findsOneWidget);
  });

  testWidgets('voice and send buttons expose 32x32 and 36x36 targets', (tester) async {
    // Voice button: empty input, agent online
    await pumpComposer(
      tester,
      capabilities: const Capability(supportsVoiceCall: true),
      inputSlice: idleSlice(),
      agentSlice: onlineAgentSlice,
    );
    await tester.pump();
    final voiceSize = tester.getSize(
      find
          .ancestor(
            of: find.byKey(const Key('voice_chat_btn')),
            matching: find.byType(SizedBox),
          )
          .first,
    );
    expect(voiceSize.width, 32);
    expect(voiceSize.height, 32);
    expect(find.byTooltip('Start voice session'), findsOneWidget);

    // Send button: input has content
    await tester.enterText(find.byType(TextField), 'some text');
    await tester.pump();
    final sendSize = tester.getSize(
      find
          .ancestor(
            of: find.byKey(const Key('send_message_btn')),
            matching: find.byType(SizedBox),
          )
          .first,
    );
    expect(sendSize.width, 36);
    expect(sendSize.height, 36);
    expect(find.byTooltip('Enter: send message\nShift+Enter: new line'), findsOneWidget);
  });

  testWidgets('send button keeps its 36x36 target when stop is supported', (tester) async {
    // Send button: input has content
    await pumpComposer(
      tester,
      capabilities: const Capability(supportsVoiceCall: true, supportsStop: true),
      inputSlice: idleSlice(),
      agentSlice: onlineAgentSlice,
    );
    await tester.pump();
    await tester.enterText(find.byType(TextField), 'some text');
    await tester.pump();
    final sendSize = tester.getSize(
      find
          .ancestor(
            of: find.byKey(const Key('send_message_btn')),
            matching: find.byType(SizedBox),
          )
          .first,
    );
    expect(sendSize.width, 36);
    expect(sendSize.height, 36);
  });

  testWidgets('bottom controls do not overflow on a narrow mobile width', (
    tester,
  ) async {
    // A narrow viewport must drive layout and MediaQuery together, exactly as a
    // real narrow device does; otherwise the composer keeps taking its wide
    // branch while being laid out at mobile width. `setSurfaceSize` alone only
    // changes the layout size.
    tester.view.physicalSize = const Size(280, 500);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    await pumpComposer(
      tester,
      capabilities: const Capability(
        supportsToolPermissions: true,
      ),
      inputSlice: const ConversationInputSlice(
        isProcessing: false,
        nextMessageModel: null,
        nextMessageProviderId: null,
        nextMessageThinkingMode: null,
        availableWorkspaces: [
          DeviceWorkspace(id: 'workspace-1', name: 'Project', path: '/project'),
        ],
        selectedWorkspace: DeviceWorkspace(
          id: 'workspace-1',
          name: 'Project',
          path: '/project',
        ),
        isLoadingWorkspaces: false,
        requiresWorkspace: false,
        permissionMode: WorkspacePermissionMode.defaultMode,
        isLoadingPermissionMode: false,
        pendingSuspendedRequest: null,
        runtimeNotice: null,
        queuedMessages: [],
      ),
      agentSlice: onlineAgentSlice,
    );
    await tester.enterText(find.byType(TextField), 'hello');
    await tester.pump();

    expect(tester.takeException(), isNull);
    expect(find.byKey(const Key('send_message_btn')), findsOneWidget);
  });

  testWidgets(
    'narrow composer keeps the model-scoped thinking control bounded and selectable',
    (tester) async {
      tester.view.physicalSize = const Size(280, 500);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final snapshot = ModelCacheSnapshotDto(
        instances: [
          ModelCacheInstanceDto(
            id: 'provider-1',
            displayName: 'P1',
            status: 'ready',
            isDefault: true,
            cacheStatus: 'fetched',
            models: const [
              ModelCacheModelDto(
                id: 'model-narrow',
                thinkingControl: ThinkingControlDescriptorDto(
                  status: ThinkingCapabilityStatus.supported,
                  kind: ThinkingControlKind.effort,
                  defaultOptionId: 'medium',
                  options: [
                    ThinkingControlOptionDto(id: 'low', label: 'Low'),
                    ThinkingControlOptionDto(id: 'medium', label: 'Medium'),
                    ThinkingControlOptionDto(id: 'high', label: 'High'),
                  ],
                ),
              ),
            ],
          ),
        ],
        recent: const [],
      );

      final providerClient = _StubProviderSetupClient(snapshot);
      getIt.registerSingleton<ProviderSetupClient>(providerClient);
      final usageCubit = ProviderUsageCubit(
        client: providerClient,
        localDeviceId: 'hardware-1',
      );
      getIt.registerSingleton<ProviderUsageCubit>(usageCubit);
      addTearDown(() async {
        if (getIt.isRegistered<ProviderUsageCubit>()) {
          await getIt.unregister<ProviderUsageCubit>();
        }
        await usageCubit.close();
        if (getIt.isRegistered<ProviderSetupClient>()) {
          await getIt.unregister<ProviderSetupClient>();
        }
      });

      final inputCubit = _StubConversationInputCubit();
      addTearDown(inputCubit.close);
      final sessionCubit = StubSessionCubit(
        Session(
          id: 'session-1',
          title: 'Session 1',
          createdAt: DateTime.now(),
          updatedAt: DateTime.now(),
          modelProvider: 'provider-1',
          model: 'model-narrow',
        ),
      );
      addTearDown(sessionCubit.close);

      await pumpComposer(
        tester,
        capabilities: const Capability(
          supportsThinkingModeChange: true,
          thinkingModeSource: ThinkingModeSource.model,
        ),
        inputSlice: ConversationInputSlice(
          isProcessing: false,
          nextMessageModel: 'model-narrow',
          nextMessageProviderId: 'provider-1',
          nextMessageThinkingMode: null,
          availableWorkspaces: const [],
          selectedWorkspace: null,
          isLoadingWorkspaces: false,
          requiresWorkspace: false,
          permissionMode: WorkspacePermissionMode.defaultMode,
          isLoadingPermissionMode: false,
          pendingSuspendedRequest: null,
          runtimeNotice: null,
          queuedMessages: const [],
        ),
        agentSlice: onlineAgentSlice,
        sessionCubit: sessionCubit,
        inputCubit: inputCubit,
      );
      await tester.pumpAndSettle();

      // The real narrow composer embeds the resolved control without overflow,
      // and the declared native default is admitted for the open conversation
      // without writing its preference (G2).
      expect(tester.takeException(), isNull);
      expect(
        find.byKey(const Key('route_thinking_mode_selector_button')),
        findsOneWidget,
      );
      expect(inputCubit.admittedThinkingMode, 'medium');
      expect(inputCubit.selectCount, 0);
    },
  );

  testWidgets(
    'real composer crosses compact/wide and dictation branches with one model.snapshot',
    (tester) async {
      tester.view.physicalSize = const Size(900, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final snapshot = ModelCacheSnapshotDto(
        instances: [
          ModelCacheInstanceDto(
            id: 'provider-1',
            displayName: 'P1',
            status: 'ready',
            isDefault: true,
            cacheStatus: 'fetched',
            models: const [
              ModelCacheModelDto(
                id: 'model-narrow',
                thinkingControl: ThinkingControlDescriptorDto(
                  status: ThinkingCapabilityStatus.supported,
                  kind: ThinkingControlKind.effort,
                  defaultOptionId: 'medium',
                  options: [
                    ThinkingControlOptionDto(id: 'low', label: 'Low'),
                    ThinkingControlOptionDto(id: 'medium', label: 'Medium'),
                    ThinkingControlOptionDto(id: 'high', label: 'High'),
                  ],
                ),
              ),
            ],
          ),
        ],
        recent: const [],
      );

      final providerClient = _CountingProviderSetupClient(snapshot);
      getIt.registerSingleton<ProviderSetupClient>(providerClient);
      final usageCubit = ProviderUsageCubit(
        client: providerClient,
        localDeviceId: 'hardware-1',
      );
      getIt.registerSingleton<ProviderUsageCubit>(usageCubit);
      addTearDown(() async {
        if (getIt.isRegistered<ProviderUsageCubit>()) {
          await getIt.unregister<ProviderUsageCubit>();
        }
        await usageCubit.close();
        if (getIt.isRegistered<ProviderSetupClient>()) {
          await getIt.unregister<ProviderSetupClient>();
        }
      });

      final inputCubit = _StubConversationInputCubit();
      addTearDown(inputCubit.close);
      final sessionCubit = StubSessionCubit(
        Session(
          id: 'session-1',
          title: 'Session 1',
          createdAt: DateTime.now(),
          updatedAt: DateTime.now(),
          modelProvider: 'provider-1',
          model: 'model-narrow',
        ),
      );
      addTearDown(sessionCubit.close);
      final dictation = _ToggleDictationCubit();
      addTearDown(dictation.close);

      await pumpComposer(
        tester,
        capabilities: const Capability(
          supportsThinkingModeChange: true,
          thinkingModeSource: ThinkingModeSource.model,
        ),
        inputSlice: ConversationInputSlice(
          isProcessing: false,
          nextMessageModel: 'model-narrow',
          nextMessageProviderId: 'provider-1',
          nextMessageThinkingMode: null,
          availableWorkspaces: const [],
          selectedWorkspace: null,
          isLoadingWorkspaces: false,
          requiresWorkspace: false,
          permissionMode: WorkspacePermissionMode.defaultMode,
          isLoadingPermissionMode: false,
          pendingSuspendedRequest: null,
          runtimeNotice: null,
          queuedMessages: const [],
        ),
        agentSlice: onlineAgentSlice,
        sessionCubit: sessionCubit,
        inputCubit: inputCubit,
        dictationCubit: dictation,
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('route_thinking_mode_selector_button')), findsOneWidget);
      expect(find.textContaining('model-narrow', findRichText: true), findsOneWidget);
      expect(find.textContaining('P1', findRichText: true), findsOneWidget);
      expect(providerClient.modelSnapshotCalls, 1);

      final selector = find.byKey(const Key('route_thinking_mode_selector_button'));
      for (var i = 0; i < 10; i++) {
        tester.view.physicalSize = const Size(520, 800);
        await tester.pumpAndSettle();
        expect(
          tester.getSize(selector),
          const Size(36, 36),
          reason: 'compact composer branch is icon-only (cycle $i)',
        );

        tester.view.physicalSize = const Size(900, 800);
        await tester.pumpAndSettle();
        expect(
          tester.getSize(selector).width,
          greaterThan(36),
          reason: 'wide composer branch keeps the label words (cycle $i)',
        );
      }

      for (var i = 0; i < 10; i++) {
        dictation.setListening(true);
        // The meter's ticker runs while listening, so fixed pumps replace
        // pumpAndSettle here (the ticker would keep scheduling frames).
        await tester.pump();
        await tester.pump();
        expect(selector, findsOneWidget);
        expect(
          selector.hitTestable(),
          findsOneWidget,
          reason: 'the chip is still fully visible at the fade start (cycle $i)',
        );
        await tester.pump(const Duration(milliseconds: 200));
        expect(
          selector.hitTestable(),
          findsNothing,
          reason: 'dictation owns the middle slot once the chip has faded out (cycle $i)',
        );
        dictation.setListening(false);
        await tester.pumpAndSettle();
        expect(selector.hitTestable(), findsOneWidget, reason: 'dictation end restores the control (cycle $i)');
      }

      expect(find.textContaining('model-narrow', findRichText: true), findsOneWidget);
      expect(
        providerClient.modelSnapshotCalls,
        1,
        reason: 'one model.snapshot covers all compact/wide and dictation remounts',
      );
    },
  );

  testWidgets(
    'catalog-only composer delivers Offline->Online once and retries the suppressed names list',
    (tester) async {
      if (getIt.isRegistered<ProviderUsageCubit>()) {
        await getIt.unregister<ProviderUsageCubit>();
      }
      if (getIt.isRegistered<ProviderSetupClient>()) {
        await getIt.unregister<ProviderSetupClient>();
      }
      final providerClient = _EmptyCatalogProviderSetupClient();
      getIt.registerSingleton<ProviderSetupClient>(providerClient);
      final usageCubit = ProviderUsageCubit(
        client: providerClient,
        localDeviceId: 'hardware-1',
      );
      getIt.registerSingleton<ProviderUsageCubit>(usageCubit);
      addTearDown(() async {
        if (getIt.isRegistered<ProviderUsageCubit>()) {
          await getIt.unregister<ProviderUsageCubit>();
        }
        await usageCubit.close();
        if (getIt.isRegistered<ProviderSetupClient>()) {
          await getIt.unregister<ProviderSetupClient>();
        }
      });

      ConversationInputSlice slice() => const ConversationInputSlice(
        isProcessing: false,
        nextMessageModel: 'model-1',
        nextMessageProviderId: 'provider-1',
        nextMessageThinkingMode: null,
        availableWorkspaces: [],
        selectedWorkspace: null,
        isLoadingWorkspaces: false,
        requiresWorkspace: false,
        permissionMode: WorkspacePermissionMode.defaultMode,
        isLoadingPermissionMode: false,
        pendingSuspendedRequest: null,
        runtimeNotice: null,
        queuedMessages: [],
      );

      // Catalog-only device: no model thinking controls at all.
      const catalogOnly = Capability();
      await pumpComposer(
        tester,
        capabilities: catalogOnly,
        inputSlice: slice(),
        agentSlice: offlineAgentSlice,
      );
      await tester.pumpAndSettle();

      expect(providerClient.modelSnapshotCalls, 1);
      expect(providerClient.listInstancesCalls, 1, reason: 'empty snapshot triggers one list fallback');
      expect(usageCubit.state.displayNamesFor('hardware-1'), isEmpty);

      // The device comes back Online: the composer owner delivers one edge.
      await pumpComposer(
        tester,
        capabilities: catalogOnly,
        inputSlice: slice(),
        agentSlice: onlineAgentSlice,
      );
      await tester.pumpAndSettle();

      expect(providerClient.modelSnapshotCalls, 1, reason: 'Online retries only the names list');
      expect(providerClient.listInstancesCalls, 2, reason: 'catalog-only composer forwards the edge and retries once');

      // Staying Online issues no further list request.
      await pumpComposer(
        tester,
        capabilities: catalogOnly,
        inputSlice: slice(),
        agentSlice: onlineAgentSlice,
      );
      await tester.pumpAndSettle();
      expect(providerClient.listInstancesCalls, 2);
    },
  );

  testWidgets(
    'model-thinking composer forwards one Online edge with no duplicate suppression work',
    (tester) async {
      if (getIt.isRegistered<ProviderUsageCubit>()) {
        await getIt.unregister<ProviderUsageCubit>();
      }
      if (getIt.isRegistered<ProviderSetupClient>()) {
        await getIt.unregister<ProviderSetupClient>();
      }
      final providerClient = _EmptyCatalogProviderSetupClient();
      getIt.registerSingleton<ProviderSetupClient>(providerClient);
      final usageCubit = ProviderUsageCubit(
        client: providerClient,
        localDeviceId: 'hardware-1',
      );
      getIt.registerSingleton<ProviderUsageCubit>(usageCubit);
      addTearDown(() async {
        if (getIt.isRegistered<ProviderUsageCubit>()) {
          await getIt.unregister<ProviderUsageCubit>();
        }
        await usageCubit.close();
        if (getIt.isRegistered<ProviderSetupClient>()) {
          await getIt.unregister<ProviderSetupClient>();
        }
      });

      const capabilities = Capability(
        supportsThinkingModeChange: true,
        thinkingModeSource: ThinkingModeSource.model,
      );
      ConversationInputSlice slice() => const ConversationInputSlice(
        isProcessing: false,
        nextMessageModel: 'model-1',
        nextMessageProviderId: 'provider-1',
        nextMessageThinkingMode: null,
        availableWorkspaces: [],
        selectedWorkspace: null,
        isLoadingWorkspaces: false,
        requiresWorkspace: false,
        permissionMode: WorkspacePermissionMode.defaultMode,
        isLoadingPermissionMode: false,
        pendingSuspendedRequest: null,
        runtimeNotice: null,
        queuedMessages: [],
      );

      await pumpComposer(
        tester,
        capabilities: capabilities,
        inputSlice: slice(),
        agentSlice: offlineAgentSlice,
      );
      await tester.pumpAndSettle();
      expect(providerClient.modelSnapshotCalls, 1);
      expect(providerClient.listInstancesCalls, 1);

      await pumpComposer(
        tester,
        capabilities: capabilities,
        inputSlice: slice(),
        agentSlice: onlineAgentSlice,
      );
      await tester.pumpAndSettle();

      expect(providerClient.modelSnapshotCalls, 1, reason: 'no duplicate snapshot refresh from the edge');
      expect(providerClient.listInstancesCalls, 2, reason: 'one edge produces exactly one names-list retry');
    },
  );
}

class _CountingProviderSetupClient extends ProviderSetupClient {
  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
  _CountingProviderSetupClient(this.snapshot);

  final ModelCacheSnapshotDto snapshot;
  int modelSnapshotCalls = 0;
  int _startSequence = 0;
  @override
  int get modelSnapshotStartSequence => _startSequence;

  @override
  Stream<ModelCacheUpdateEvent> get modelUpdates => const Stream<ModelCacheUpdateEvent>.empty();

  @override
  Stream<ModelSnapshotPublication> get modelSnapshots => const Stream<ModelSnapshotPublication>.empty();

  @override
  Future<String> modelSnapshotBindingKey({DeviceConfig? agent}) async => 'binding-1';

  @override
  Future<ModelCacheSnapshotDto> modelSnapshot({DeviceConfig? agent}) async {
    modelSnapshotCalls += 1;
    _startSequence += 1;
    return snapshot;
  }
}

class _EmptyCatalogProviderSetupClient extends ProviderSetupClient {
  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
  int modelSnapshotCalls = 0;
  int listInstancesCalls = 0;
  int _startSequence = 0;

  @override
  int get modelSnapshotStartSequence => _startSequence;

  @override
  int get modelSnapshotProvenanceSequence => _startSequence;

  @override
  Stream<ModelCacheUpdateEvent> get modelUpdates => const Stream<ModelCacheUpdateEvent>.empty();

  @override
  Stream<ModelSnapshotPublication> get modelSnapshots => const Stream<ModelSnapshotPublication>.empty();

  @override
  Future<String> modelSnapshotBindingKey({DeviceConfig? agent}) async => 'binding-1';

  @override
  Future<ModelCacheSnapshotDto> modelSnapshot({DeviceConfig? agent}) async {
    modelSnapshotCalls += 1;
    _startSequence += 1;
    return const ModelCacheSnapshotDto(instances: [], recent: []);
  }

  @override
  Future<List<ProviderInstanceDto>> listInstances({DeviceConfig? agent}) async {
    listInstancesCalls += 1;
    return const [];
  }
}

class _ToggleDictationCubit extends DictationCubit {
  _ToggleDictationCubit() : super(resolver: FakeDictationResolver(), capture: SilentDictationCapture());

  void setListening(bool active) {
    emit(DictationState(status: active ? DictationStatus.listening : DictationStatus.idle));
  }
}

/// Provides the trusted model snapshot the thinking control resolves its options
/// from, mirroring the real `ProviderSetupClient` surface that control consumes.
class _StubProviderSetupClient extends ProviderSetupClient {
  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
  _StubProviderSetupClient(this.snapshot);

  final ModelCacheSnapshotDto snapshot;

  @override
  Stream<ModelCacheUpdateEvent> get modelUpdates => const Stream<ModelCacheUpdateEvent>.empty();

  @override
  Future<ModelCacheSnapshotDto> modelSnapshot({DeviceConfig? agent}) async => snapshot;
}

class _StubConversationInputCubit extends Cubit<ConversationInputState> implements ConversationInputCubit {
  @override
  void reportRouteThinkingAdmission({
    required String? providerId,
    required String? modelId,
    required bool admitsSelection,
  }) {}

  _StubConversationInputCubit() : super(const ConversationInputState());

  CapabilityValueScope? selectedScope;
  String? selectedThinkingMode;
  int selectCount = 0;

  // The composer binds its draft scope on mount; this stub only needs the
  // selection path the thinking control drives.
  @override
  void setDraftScope({required String? deviceId, required String? sessionId}) {}

  @override
  Future<WorkspacePolicyChangeFailure?> setWorkspacePermissionMode(
    WorkspacePermissionMode mode,
  ) async => null;

  @override
  Future<void> selectThinkingMode({
    required CapabilityValueScope scope,
    String? thinkingMode,
  }) async {
    selectedScope = scope;
    selectedThinkingMode = thinkingMode;
    selectCount++;
  }

  String? admittedThinkingMode;

  @override
  void admitRouteThinkingMode(String? thinkingMode) {
    admittedThinkingMode = thinkingMode;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Gives the composer a real cubit without connecting: nothing happens until the
/// mic is actually pressed.
class _UnavailableResolver implements DictationResolver {
  @override
  Future<DictationTransport> resolve({
    required DeviceConfig device,
    required String sessionId,
  }) => Future<DictationTransport>.error(
    const DictationTransportUnavailable('not-configured'),
  );
}

class _NoopCapture implements DictationCapture {
  @override
  Future<bool> hasPermission() async => false;

  @override
  Future<Stream<List<int>>> start() async => const Stream<List<int>>.empty();

  @override
  Future<void> stop() async {}

  @override
  Future<void> dispose() async {}
}
