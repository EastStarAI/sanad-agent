import 'dart:async';
import 'dart:convert';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/core/presentation/bloc/locale/locale_cubit.dart' show kSupportedLocales;
import 'package:sanad_client/features/conversations/data/repositories/conversation_cache_repository.dart';
import 'package:sanad_client/features/conversations/domain/models/conversation_draft.dart';
import 'package:sanad_client/features/conversations/domain/models/message_delivery_intent.dart';
import 'package:sanad_client/features/conversations/domain/models/recovered_draft_attachment.dart';
import 'package:sanad_client/features/conversations/domain/models/slash_command_entry.dart';
import 'package:sanad_client/features/conversations/domain/stores/conversation_cache_store.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/composer_slash_commands_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/conversation_input_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/conversation_input_state.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_messages_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_messages_state.dart';
import 'package:sanad_client/features/conversations/presentation/controllers/slash_command_text_controller.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/conversation_input/conversation_input_composer.dart';
import 'package:sanad_client/features/conversations/presentation/utils/composer_restored_preview.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/conversation_input/conversation_input_slices.dart';
import 'package:sanad_client/features/devices/data/device_connection_coordinator.dart';
import 'package:sanad_client/features/devices/domain/models/capability.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/voice/presentation/bloc/voice_stream_cubit.dart';
import 'package:sanad_client/infrastructure/local_tools/workspace_policy.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:super_clipboard/super_clipboard.dart';

import '../helpers/fake_conversation_repository.dart';
import '../helpers/fake_device_repository.dart';
import '../helpers/fake_socket.dart';
import '../helpers/pump_app.dart' show FakeVoiceStreamCubit;

class _FakeReadProgress extends Fake implements ReadProgress {
  @override
  ValueListenable<double?> get fraction => ValueNotifier<double?>(1.0);

  @override
  ValueListenable<bool> get cancellable => ValueNotifier<bool>(false);

  @override
  void cancel() {}
}

class _FakeDataReaderFile extends Fake implements DataReaderFile {
  final Uint8List _bytes;
  _FakeDataReaderFile(this._bytes);

  @override
  int get fileSize => _bytes.length;

  @override
  Future<Uint8List> readAll() async => _bytes;

  @override
  void close() {}
}

class _FakeItemReader extends Fake implements ClipboardDataReader {
  final Map<DataFormat, Object?> values;
  final Map<FileFormat, Uint8List> files;

  _FakeItemReader({this.values = const {}, this.files = const {}});

  @override
  bool canProvide(DataFormat format) => values.containsKey(format) || files.containsKey(format);

  @override
  Future<T?> readValue<T extends Object>(ValueFormat<T> format) async => values[format] as T?;

  @override
  ReadProgress? getFile(
    FileFormat? format,
    AsyncValueChanged<DataReaderFile> onFile, {
    ValueChanged<Object>? onError,
    bool allowVirtualFiles = true,
    bool synthesizeFilesFromURIs = true,
  }) {
    if (format != null && files.containsKey(format)) {
      final bytes = files[format]!;
      unawaited(Future.microtask(() => onFile(_FakeDataReaderFile(bytes))));
      return _FakeReadProgress();
    }
    return null;
  }

  @override
  Future<String?> getSuggestedName() async => null;
}

class _FakeClipboardReader extends Fake implements ClipboardReader {
  @override
  final List<ClipboardDataReader> items;

  _FakeClipboardReader(this.items);

  @override
  bool canProvide(DataFormat format) => items.any((item) => item.canProvide(format));
}

class _FakeSessionMessagesCubit extends Cubit<SessionMessagesState> implements SessionMessagesCubit {
  _FakeSessionMessagesCubit() : super(const SessionMessagesState());

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// The composer refuses to add new bytes beside restored files on a hosted
/// connection: the chunk relay and the metadata-only recovery command cannot
/// share one request id. The refusal must happen before the picker dialog
/// opens and before a pasted file is consumed, and the send-time guard stays
/// the final authority.
void main() {
  late FakeSanadSocketService socket;
  late FakeConversationRepository conversationRepository;
  late ConversationCacheStore cacheStore;
  late ConversationCacheRepository cacheRepository;
  late DeviceConnectionCoordinator resolver;
  late SessionCubit sessionCubit;
  late _FakeSessionMessagesCubit messagesCubit;
  late ConversationInputCubit inputCubit;
  late SlashCommandTextController chatController;
  late FocusNode focusNode;
  late ComposerSlashCommandsCubit slashCubit;
  late FakeVoiceStreamCubit voiceCubit;

  final cloudAgent = DeviceConfig(id: 'agent-1', name: 'Computer', isOnline: true);
  final localAgent = DeviceConfig(
    id: 'agent-local',
    name: 'This computer',
    isOnline: true,
    hardwareId: 'test-device-id',
  );

  final png = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAIAAAACCAYAAABytg0kAAAAEUlEQVR4nGP4z8DwH4QZYAwAR8oH+WdZbrcAAAAASUVORK5CYII=',
  );

  setUp(() {
    ComposerRestoredPreviewCache.shared.clear();
    socket = FakeSanadSocketService();
    socket.setConnected(true);
    conversationRepository = FakeConversationRepository();
    cacheStore = ConversationCacheStore();
    cacheRepository = ConversationCacheRepository(
      cache: cacheStore,
      transport: conversationRepository,
    );
    resolver = createTestResolver(cloudSocket: socket, localSocket: socket);
    sessionCubit = SessionCubit(
      agentCubit: TestDeviceCubit(
        socketService: socket,
        agentRepository: FakeDeviceRepository(),
        agentClientRegistry: FakeDeviceClientRegistry(),
      ),
      socketService: socket,
      conversationRepository: conversationRepository,
      connectionCoordinator: resolver,
    );
    chatController = SlashCommandTextController();
    focusNode = FocusNode();
    slashCubit = ComposerSlashCommandsCubit(
      searcher: ({query, workspaceId}) async => const <SlashCommandEntry>[],
    );
    voiceCubit = FakeVoiceStreamCubit();
    messagesCubit = _FakeSessionMessagesCubit();
    inputCubit = ConversationInputCubit(
      messagesCubit: messagesCubit,
      conversationCacheRepository: cacheRepository,
    );
  });

  tearDown(() async {
    chatController.dispose();
    focusNode.dispose();
    await inputCubit.close();
    await slashCubit.close();
    await voiceCubit.close();
    await messagesCubit.close();
    await sessionCubit.close();
    await conversationRepository.dispose();
    cacheStore.dispose();
    resolver.dispose();
    socket.dispose();
  });

  /// A draft the daemon could not replay: one file is restored without a
  /// replayable grant, so it cannot be re-admitted automatically.
  void seedUnreplayableRecoveredDraft(DeviceConfig agent, {String sessionId = 'session-1'}) {
    cacheStore.setSessionDraft(
      agent.id,
      sessionId,
      ConversationDraft(
        text: 'explain this file',
        workspaceId: null,
        providerId: null,
        model: null,
        thinkingMode: null,
        permissionMode: null,
        stopRecoveryOwnerTokens: const {'stop-1': 'owner-1'},
        recoveredAttachments: const [
          RecoveredDraftAttachment(
            stopRequestId: 'stop-1',
            grantId: '',
            actorToken: 'owner-1',
            actorKind: null,
            attachmentId: 'att-1',
            safeName: 'att-1.pdf',
            mimeType: 'application/pdf',
            kind: 'file',
            byteSize: 100,
            order: 0,
          ),
        ],
        updatedAt: DateTime.utc(2026, 7, 15),
      ),
    );
    inputCubit.setDraftScope(deviceId: agent.id, sessionId: sessionId);
  }

  /// A recovered file the daemon can re-admit: it owns a grant, so the row is
  /// restorable and the composer may send it without any pixels.
  void seedRestoredDraft(DeviceConfig agent, {String sessionId = 'session-1'}) {
    cacheStore.setSessionDraft(
      agent.id,
      sessionId,
      ConversationDraft(
        text: 'explain this file',
        workspaceId: null,
        providerId: null,
        model: null,
        thinkingMode: null,
        permissionMode: null,
        stopRecoveryOwnerTokens: const {'stop-1': 'owner-1'},
        recoveredAttachments: const [
          RecoveredDraftAttachment(
            stopRequestId: 'stop-1',
            grantId: 'grant-1',
            actorToken: 'owner-1',
            actorKind: RecoveredAttachmentActor.owner,
            attachmentId: 'att-1',
            safeName: 'shot.png',
            mimeType: 'image/png',
            kind: 'image',
            byteSize: 68,
            order: 0,
          ),
        ],
        updatedAt: DateTime.utc(2026, 7, 15),
      ),
    );
    inputCubit.setDraftScope(deviceId: agent.id, sessionId: sessionId);
  }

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

  Future<void> pumpComposer(
    WidgetTester tester, {
    required DeviceConfig activeAgent,
    Future<List<XFile>> Function()? pickAttachmentFiles,
    Future<ClipboardReader?> Function()? readClipboard,
  }) async {
    await tester.pumpWidget(
      MultiBlocProvider(
        providers: [
          BlocProvider<ComposerSlashCommandsCubit>.value(value: slashCubit),
          BlocProvider<VoiceStreamCubit>.value(value: voiceCubit),
          BlocProvider<ConversationInputCubit>.value(value: inputCubit),
          BlocProvider<SessionCubit>.value(value: sessionCubit),
          BlocProvider<SessionMessagesCubit>.value(value: messagesCubit),
        ],
        child: MaterialApp(
          locale: const Locale('en'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: kSupportedLocales,
          home: Scaffold(
            body: ConversationInputComposer(
              chatController: chatController,
              chatFocusNode: focusNode,
              agentSlice: ConversationInputAgentSlice(activeAgent: activeAgent, agents: [activeAgent]),
              inputSlice: idleSlice(),
              capabilities: const Capability(supportsAttachments: true),
              inputBgColor: Colors.white,
              borderColor: Colors.grey,
              dimTextColor: Colors.black54,
              chipBgColor: Colors.grey.shade200,
              onSelectSlashSuggestion: (_) {},
              onSendAttempt: ({intent = MessageDeliveryIntent.auto}) {},
              onStop: () {},
              sessionId: 'session-1',
              onConfirmFullAccess: () async => true,
              agentSelectorKey: GlobalKey<PopupMenuButtonState<String>>(),
              onPickAndCreateWorkspace: (_) async {},
              pickAttachmentFiles: pickAttachmentFiles,
              readClipboard: readClipboard,
            ),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  Future<void> pressMetaV(WidgetTester tester) async {
    await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyV);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
    await tester.pump();
  }

  testWidgets('hosted draft with an unreplayable file never opens the picker', (tester) async {
    seedUnreplayableRecoveredDraft(cloudAgent);
    var pickerCalls = 0;

    await pumpComposer(
      tester,
      activeAgent: cloudAgent,
      pickAttachmentFiles: () async {
        pickerCalls++;
        return const [];
      },
    );

    await tester.tap(find.byKey(const Key('composer_add_attachment')));
    await tester.pump();

    expect(pickerCalls, 0, reason: 'the dialog must not open for a mix the send path cannot admit');
    expect(inputCubit.state.attachmentError?.kind, DraftAttachmentErrorKind.recoveryHostedBlocked);
    expect(
      cacheStore.sessionDraft(cloudAgent.id, 'session-1')?.text,
      'explain this file',
      reason: 'the draft text is untouched',
    );
    expect(inputCubit.state.draftAttachments, isEmpty);
  });

  testWidgets('hosted paste refuses the file but still inserts the clipboard text', (tester) async {
    seedUnreplayableRecoveredDraft(cloudAgent);
    final imageBytes = Uint8List.fromList(const [9, 8, 7]);
    final reader = _FakeClipboardReader([
      _FakeItemReader(
        values: {Formats.plainText: 'see this screenshot'},
        files: {Formats.png: imageBytes},
      ),
    ]);

    await pumpComposer(
      tester,
      activeAgent: cloudAgent,
      readClipboard: () async => reader,
    );

    // The paste shortcut is only enabled while the composer owns focus.
    focusNode.requestFocus();
    await tester.pump();
    await pressMetaV(tester);
    await tester.pump(const Duration(milliseconds: 50));

    expect(inputCubit.state.draftAttachments, isEmpty, reason: 'the image is not admitted beside restored files');
    expect(inputCubit.state.attachmentError?.kind, DraftAttachmentErrorKind.recoveryHostedBlocked);
    expect(chatController.text, contains('see this screenshot'), reason: 'the paste is never silently consumed');
  });

  testWidgets('a restored row with retained pixels renders a marked thumbnail', (tester) async {
    seedRestoredDraft(cloudAgent);
    ComposerRestoredPreviewCache.shared.put(
      ComposerRestoredPreviewCache.keyFor(
        deviceId: cloudAgent.id,
        sessionId: 'session-1',
        attachmentId: 'att-1',
      ),
      png,
    );

    await pumpComposer(tester, activeAgent: cloudAgent);
    await tester.pump();

    expect(
      find.byKey(const ValueKey('restored_attachment_preview_att-1')),
      findsOneWidget,
      reason: 'the same Client kept the chosen bytes as a bounded thumbnail',
    );
    expect(find.byType(Image), findsOneWidget);
    expect(find.textContaining('Restored'), findsOneWidget);
  });

  testWidgets('a cold client shows the labelled chip and no pixels', (tester) async {
    seedRestoredDraft(cloudAgent);

    await pumpComposer(tester, activeAgent: cloudAgent);
    await tester.pump();

    expect(
      find.byKey(const ValueKey('restored_attachment_preview_att-1')),
      findsNothing,
      reason: 'a process restart has no retained pixels',
    );
    expect(find.byType(Image), findsNothing);
    expect(find.byKey(const ValueKey('recovered_attachment_att-1')), findsOneWidget);
    expect(find.textContaining('Restored'), findsOneWidget);
  });

  testWidgets('local draft with the same recovered file still opens the picker', (tester) async {
    seedUnreplayableRecoveredDraft(localAgent);
    final pickedFiles = [
      XFile.fromData(Uint8List.fromList(const [1, 2, 3]), path: 'picked.png'),
    ];

    await pumpComposer(
      tester,
      activeAgent: localAgent,
      pickAttachmentFiles: () async => pickedFiles,
    );

    await tester.tap(find.byKey(const Key('composer_add_attachment')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(inputCubit.state.draftAttachments, hasLength(1));
    expect(inputCubit.state.draftAttachments.first.name, 'picked.png');
    expect(inputCubit.state.attachmentError, isNull);
  });
}
