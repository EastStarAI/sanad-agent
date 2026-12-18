import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/core/presentation/bloc/locale/locale_cubit.dart' show kSupportedLocales;
import 'package:sanad_client/driver/attachment_driver_extension.dart';
import 'package:sanad_client/features/conversations/domain/models/message_delivery_intent.dart';
import 'package:sanad_client/features/conversations/domain/models/slash_command_entry.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/composer_slash_commands_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/conversation_input_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/conversation_input_state.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_messages_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/controllers/slash_command_text_controller.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/conversation_input/conversation_input_composer.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/conversation_input/conversation_input_slices.dart';
import 'package:sanad_client/features/devices/domain/models/capability.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/voice/presentation/bloc/voice_stream_cubit.dart';
import 'package:sanad_client/infrastructure/local_tools/workspace_policy.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

import '../helpers/composer_conversation_scope.dart';
import '../helpers/pump_app.dart' show FakeVoiceStreamCubit;

void main() {
  late SlashCommandTextController chatController;
  late FocusNode focusNode;
  late ComposerSlashCommandsCubit slashCubit;
  late FakeVoiceStreamCubit voiceCubit;
  late StubSessionMessagesCubit messagesCubit;
  late ConversationInputCubit inputCubit;
  late StubSessionCubit sessionScope;
  late StubSessionMessagesCubit messagesScope;
  late Directory tempDir;

  final localAgent = DeviceConfig(
    id: 'local-agent-1',
    name: 'Local Agent',
    isOnline: true,
    metadata: const {'is_local_candidate': true},
  );

  ConversationInputSlice idleSlice() => const ConversationInputSlice(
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
    queuedMessages: [],
  );

  setUp(() {
    chatController = SlashCommandTextController();
    focusNode = FocusNode();
    slashCubit = ComposerSlashCommandsCubit(
      searcher: ({query, workspaceId}) async => const <SlashCommandEntry>[],
    );
    voiceCubit = FakeVoiceStreamCubit();
    messagesCubit = StubSessionMessagesCubit();
    inputCubit = ConversationInputCubit(messagesCubit: messagesCubit);
    sessionScope = StubSessionCubit();
    messagesScope = StubSessionMessagesCubit();
    tempDir = Directory.systemTemp.createTempSync('sanad-attach-test-');
  });

  tearDown(() async {
    chatController.dispose();
    focusNode.dispose();
    await slashCubit.close();
    await voiceCubit.close();
    await inputCubit.close();
    await messagesCubit.close();
    await sessionScope.close();
    await messagesScope.close();
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  String writeFile(String name, List<int> bytes) {
    final file = File('${tempDir.path}/$name')..writeAsBytesSync(bytes);
    return file.path;
  }

  Future<void> pumpComposer(
    WidgetTester tester, {
    Capability capabilities = const Capability(supportsAttachments: true),
    DeviceConfig? activeAgent,
  }) async {
    final agent = activeAgent ?? localAgent;
    final agentSlice = ConversationInputAgentSlice(
      activeAgent: agent,
      agents: [agent],
    );
    await tester.pumpWidget(
      MultiBlocProvider(
        providers: [
          BlocProvider<ComposerSlashCommandsCubit>.value(value: slashCubit),
          BlocProvider<VoiceStreamCubit>.value(value: voiceCubit),
          BlocProvider<ConversationInputCubit>.value(value: inputCubit),
          BlocProvider<SessionCubit>.value(value: sessionScope),
          BlocProvider<SessionMessagesCubit>.value(value: messagesScope),
        ],
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: kSupportedLocales,
          home: Scaffold(
            body: ConversationInputComposer(
              chatController: chatController,
              chatFocusNode: focusNode,
              agentSlice: agentSlice,
              inputSlice: idleSlice(),
              capabilities: capabilities,
              inputBgColor: Colors.white,
              borderColor: Colors.grey,
              dimTextColor: Colors.grey,
              chipBgColor: Colors.white,
              onSelectSlashSuggestion: (_) {},
              onSendAttempt: ({intent = MessageDeliveryIntent.auto, sendStamp}) {},
              onStop: null,
              onConfirmFullAccess: () async => true,
              agentSelectorKey: GlobalKey<PopupMenuButtonState<String>>(),
              onPickAndCreateWorkspace: (_) async {},
              sessionId: 'session-1',
            ),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  Future<DriverAttachOutcome> attach(
    WidgetTester tester,
    List<String> paths,
  ) async {
    final outcome = await tester.runAsync(
      () => attachLocalPathsToComposer(paths),
    );
    await tester.pump();
    return outcome!;
  }

  testWidgets('a valid image attaches through the picker entry point', (
    tester,
  ) async {
    final path = writeFile('photo.png', [1, 2, 3]);
    await pumpComposer(tester);

    final outcome = await attach(tester, [path]);

    expect(outcome.ok, isTrue, reason: outcome.error);
    expect(outcome.admitted, 1);
    expect(outcome.names, ['photo.png']);
    expect(inputCubit.state.draftAttachments, hasLength(1));
    final attachment = inputCubit.state.draftAttachments.single;
    expect(attachment.name, 'photo.png');
    expect(attachment.source, DraftAttachmentSource.picker);
    expect(attachment.status, DraftAttachmentStatus.ready);
  });

  testWidgets('a missing path fails closed without touching the draft', (
    tester,
  ) async {
    await pumpComposer(tester);

    final outcome = await attach(tester, ['${tempDir.path}/missing.png']);

    expect(outcome.ok, isFalse);
    expect(outcome.error, 'path_not_found');
    expect(inputCubit.state.draftAttachments, isEmpty);
  });

  testWidgets('directories and symlinked final components are rejected', (
    tester,
  ) async {
    final path = writeFile('photo.png', [1, 2, 3]);
    final linkPath = '${tempDir.path}/link.png';
    Link(linkPath).createSync(path);
    await pumpComposer(tester);

    final dirOutcome = await attach(tester, [tempDir.path]);
    expect(dirOutcome.ok, isFalse);
    expect(dirOutcome.error, 'not_regular_file');

    final linkOutcome = await attach(tester, [linkPath]);
    expect(linkOutcome.ok, isFalse);
    expect(linkOutcome.error, 'not_regular_file');
    expect(inputCubit.state.draftAttachments, isEmpty);

    // A regular file under the same (symlinked) $TMPDIR parent still passes.
    final okOutcome = await attach(tester, [path]);
    expect(okOutcome.ok, isTrue, reason: okOutcome.error);
    expect(okOutcome.admitted, 1);
  });

  testWidgets('a file over the capability limit is rejected as too_large', (
    tester,
  ) async {
    final path = writeFile('big.png', [1, 2, 3, 4, 5]);
    await pumpComposer(
      tester,
      capabilities: const Capability(
        supportsAttachments: true,
        attachmentMaxFileBytes: 4,
      ),
    );

    final outcome = await attach(tester, [path]);

    expect(outcome.ok, isFalse);
    expect(outcome.error, 'too_large');
    expect(outcome.limit, 4);
    expect(inputCubit.state.draftAttachments, isEmpty);
  });

  testWidgets('an attachments-unsupported capability fails closed', (
    tester,
  ) async {
    final path = writeFile('photo.png', [1]);
    await pumpComposer(tester, capabilities: const Capability());

    final outcome = await attach(tester, [path]);

    expect(outcome.ok, isFalse);
    expect(outcome.error, 'attachments_unsupported');
    expect(inputCubit.state.draftAttachments, isEmpty);
  });

  testWidgets('no mounted composer returns composer_not_mounted', (
    tester,
  ) async {
    await tester.pumpWidget(const MaterialApp(home: Scaffold(body: Text('empty'))));

    final outcome = await attach(tester, [writeFile('photo.png', [1])]);

    expect(outcome.ok, isFalse);
    expect(outcome.error, 'composer_not_mounted');
  });

  testWidgets('two mounted composers fail closed as composer_ambiguous', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: Row(
            children: [
              Padding(
                padding: EdgeInsets.all(1),
                child: SizedBox(key: Key('composer_add_attachment')),
              ),
              Padding(
                padding: EdgeInsets.all(1),
                child: SizedBox(key: Key('composer_add_attachment')),
              ),
            ],
          ),
        ),
      ),
    );

    final outcome = await attach(tester, [writeFile('photo.png', [1])]);

    expect(outcome.ok, isFalse);
    expect(outcome.error, 'composer_ambiguous');
    expect(inputCubit.state.draftAttachments, isEmpty);
  });

  testWidgets('a same-machine non-image follows the picker path-token route', (
    tester,
  ) async {
    final path = writeFile('notes.txt', [1, 2, 3]);
    await pumpComposer(tester);
    final beforeText = chatController.text;

    final outcome = await attach(tester, [path]);

    expect(outcome.ok, isTrue, reason: outcome.error);
    expect(outcome.admitted, 0);
    expect(outcome.pathTokens, 1);
    expect(chatController.text, isNot(beforeText));
    expect(inputCubit.state.draftAttachments, isEmpty);
  });

  testWidgets('duplicate content reports already_present and adds nothing', (
    tester,
  ) async {
    final path = writeFile('photo.png', [1, 2, 3]);
    await pumpComposer(tester);
    final first = await attach(tester, [path]);
    expect(first.admitted, 1);

    final duplicate = await attach(tester, [path]);

    expect(duplicate.ok, isTrue, reason: duplicate.error);
    expect(duplicate.admitted, 0);
    expect(duplicate.alreadyPresent, 1);
    expect(inputCubit.state.draftAttachments, hasLength(1));
  });

  testWidgets('the count limit rejects a second file with admitted 0', (
    tester,
  ) async {
    final firstPath = writeFile('one.png', [1, 2, 3]);
    final secondPath = writeFile('two.png', [4, 5, 6]);
    await pumpComposer(
      tester,
      capabilities: const Capability(
        supportsAttachments: true,
        attachmentMaxFilesPerMessage: 1,
      ),
    );
    final first = await attach(tester, [firstPath]);
    expect(first.admitted, 1);

    final second = await attach(tester, [secondPath]);

    expect(second.ok, isFalse);
    expect(second.error, 'too_many');
    expect(second.limit, 1);
    expect(second.admitted, 0);
    expect(inputCubit.state.draftAttachments, hasLength(1));
  });

  testWidgets('the total-bytes limit rejects with admitted 0 and its limit', (
    tester,
  ) async {
    final firstPath = writeFile('one.png', [1, 2, 3]);
    final secondPath = writeFile('two.png', [4, 5, 6]);
    await pumpComposer(
      tester,
      capabilities: const Capability(
        supportsAttachments: true,
        attachmentMaxTotalBytesPerMessage: 4,
      ),
    );
    final first = await attach(tester, [firstPath]);
    expect(first.admitted, 1);

    final second = await attach(tester, [secondPath]);

    expect(second.ok, isFalse);
    expect(second.error, 'total_too_large');
    expect(second.limit, 4);
    expect(second.admitted, 0);
    expect(inputCubit.state.draftAttachments, hasLength(1));
  });
}
