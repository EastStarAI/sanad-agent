import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/data/repositories/conversation_cache_repository.dart';
import 'package:sanad_client/features/conversations/data/repositories/view_image_media_repository.dart';
import 'package:sanad_client/features/conversations/domain/models/message_delivery_intent.dart';
import 'package:sanad_client/features/conversations/domain/models/recovered_draft_attachments.dart';
import 'package:sanad_client/features/conversations/domain/models/stop_draft_recovery.dart';
import 'package:sanad_client/features/conversations/domain/stores/conversation_cache_store.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/conversation_input_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/conversation_input_state.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_messages_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/conversation_input_panel.dart';
import 'package:sanad_client/features/devices/data/device_connection_coordinator.dart';
import 'package:sanad_client/features/devices/domain/models/capability.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/devices/domain/stores/device_capabilities_store.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_state.dart';
import 'package:sanad_client/utils/toast_utils.dart';

import '../helpers/fake_conversation_repository.dart';
import '../helpers/fake_device_preferences_repository.dart';
import '../helpers/fake_device_repository.dart';
import '../helpers/fake_socket.dart';
import '../helpers/pump_app.dart';

const _capability = Capability(
  supportsAttachments: true,
  attachmentMaxFileBytes: 5 * 1024 * 1024,
  attachmentMaxFilesPerMessage: 4,
  attachmentMaxTotalBytesPerMessage: 20 * 1024 * 1024,
);

final Uint8List _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII=',
);

void main() {
  late FakeSanadSocketService socket;
  late FakeDeviceRepository agentRepository;
  late FakeDeviceClientRegistry agentClientRegistry;
  late TestDeviceCubit agentCubit;
  late DeviceCapabilitiesStore capabilities;
  late DeviceConnectionCoordinator resolver;
  late FakeConversationRepository conversationRepository;
  late ConversationCacheStore cacheStore;
  late ConversationCacheRepository cacheRepository;
  late SessionCubit sessionCubit;
  late SessionMessagesCubit sessionMessagesCubit;
  late ConversationInputCubit inputCubit;
  late DeviceConfig agent;
  late List<MessageDeliveryIntent> sentIntents;
  late _FakeAttachmentMediaLoader attachmentLoader;

  setUp(() async {
    sentIntents = [];
    attachmentLoader = _FakeAttachmentMediaLoader();
    socket = FakeSanadSocketService();
    socket.autoCapabilitiesPayload = const {
      'supports_workspaces': false,
      'supports_attachments': true,
      'workspace_required': false,
    };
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
    cacheStore = ConversationCacheStore();
    cacheRepository = ConversationCacheRepository(
      cache: cacheStore,
      transport: conversationRepository,
    );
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
      conversationCacheRepository: cacheRepository,
      preferencesRepository: FakeDevicePreferencesRepository(),
    );
  });

  tearDown(() async {
    unawaited(inputCubit.close());
    await sessionMessagesCubit.close();
    await sessionCubit.close();
    await agentCubit.close();
    capabilities.dispose();
    resolver.dispose();
    await conversationRepository.dispose();
    cacheStore.dispose();
    socket.dispose();
  });

  Future<void> pumpPanel(WidgetTester tester, {String? sessionId}) async {
    inputCubit = ConversationInputCubit(
      messagesCubit: sessionMessagesCubit,
      attachmentMediaLoaderFor: (_) => attachmentLoader,
    );
    sessionMessagesCubit.setNextMessagePreferences(
      providerId: 'provider-1',
      model: 'model-1',
    );
    await pumpTestApp(
      tester,
      agentCubit: agentCubit,
      sessionCubit: sessionCubit,
      sessionMessagesCubit: sessionMessagesCubit,
      conversationInputCubit: inputCubit,
      capabilities: capabilities,
      conversationCacheRepository: cacheRepository,
      child: ConversationInputPanel(
        sessionId: sessionId,
        onSendMessage: (text, {intent = MessageDeliveryIntent.auto, sendStamp}) {
          sentIntents.add(intent);
          unawaited(inputCubit.sendMessage(text, intent: intent, sendStamp: sendStamp));
        },
      ),
    );
    await tester.pump();
  }

  Future<DraftAttachment> addImage(WidgetTester tester, [String name = 'photo.png']) async {
    // The cubit awaits a zero delay before marking the item ready, which fake
    // time only advances through a pump.
    unawaited(
      inputCubit.addDraftAttachment(
        name: name,
        bytes: Uint8List.fromList([..._png, ...utf8.encode(name)]),
        source: DraftAttachmentSource.picker,
        capability: _capability,
      ),
    );
    await tester.pump(const Duration(milliseconds: 1));
    await tester.pump();
    return inputCubit.state.draftAttachments.last;
  }

  Future<DraftAttachment> addPdf(WidgetTester tester, [String name = 'report.pdf']) async {
    unawaited(
      inputCubit.addDraftAttachment(
        name: name,
        bytes: Uint8List.fromList(const [0x25, 0x50, 0x44, 0x46]),
        source: DraftAttachmentSource.picker,
        capability: _capability,
      ),
    );
    await tester.pump(const Duration(milliseconds: 1));
    await tester.pump();
    return inputCubit.state.draftAttachments.last;
  }

  testWidgets('Enter with an image keeps it visible with progress and enters sending state immediately', (
    tester,
  ) async {
    await pumpPanel(tester);
    final image = await addImage(tester);
    final pdf = await addPdf(tester);
    final gate = Completer<void>();
    conversationRepository.beforeAttachmentAdmission = () => gate.future;

    await tester.enterText(find.byKey(const Key('chat_input')), 'look at this');
    await tester.pump();
    await tester.tap(find.byKey(const Key('chat_input')));
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();

    expect(find.byKey(const Key('send_message_acceptance_indicator')), findsOneWidget);
    final tile = find.byKey(ValueKey('draft_attachment_${image.id}'));
    expect(tile, findsOneWidget);
    expect(tester.getSize(tile), const Size(72, 72));
    final ring = find.byKey(ValueKey('attachment_upload_progress_${image.id}'));
    expect(ring, findsOneWidget);
    expect(find.descendant(of: tile, matching: find.byType(CircularProgressIndicator)), findsOneWidget);
    expect(find.descendant(of: tile, matching: find.byType(LinearProgressIndicator)), findsNothing);
    expect(inputCubit.state.draftAttachments.first.status, DraftAttachmentStatus.uploading);
    expect(conversationRepository.sentAttachmentRequests, hasLength(1));

    // The ring is determinate and the tile names the percent for a screen reader.
    conversationRepository.lastAttachmentUploadProgress!(0, 0.4);
    await tester.pump();
    expect(tester.widget<CircularProgressIndicator>(ring).value, closeTo(0.4, 0.001));
    expect(_tileTooltip(tester, image.id), contains('Uploading 40%'));

    // A draft snapshot while uploading must not clear the sending state.
    cacheRepository.setNewConversationDraft(agent.id, text: 'look at this');
    await tester.pump();
    expect(find.byKey(const Key('send_message_acceptance_indicator')), findsOneWidget);

    // Duplicate Enter is blocked while the first send is in flight.
    await tester.tap(find.byKey(const Key('chat_input')));
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(conversationRepository.sentAttachmentRequests, hasLength(1));

    await tester.tap(find.byKey(ValueKey('remove_attachment_${image.id}')));
    await tester.pump();
    expect(tile, findsNothing);
    expect(inputCubit.state.draftAttachments.map((a) => a.id), [pdf.id]);
    conversationRepository.lastAttachmentUploadProgress!(0, 0.8);
    await tester.pump();
    expect(tile, findsNothing);
    expect(conversationRepository.sentAttachmentRequests, hasLength(1));

    gate.complete();
    await tester.pump();
    await tester.pump();
    expect(inputCubit.state.isSubmittingMessage, isFalse);
  });

  testWidgets('image-only message sends by Enter', (tester) async {
    await pumpPanel(tester);
    await addImage(tester);
    expect(find.byKey(const Key('send_message_btn')), findsOneWidget);

    await tester.tap(find.byKey(const Key('chat_input')));
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    await tester.pump();

    expect(conversationRepository.sentAttachmentRequests, hasLength(1));
    expect(inputCubit.state.draftAttachments, isEmpty);
  });

  testWidgets('image-only message sends by the Send button', (tester) async {
    await pumpPanel(tester);
    await addImage(tester);
    expect(inputCubit.state.nextMessageProviderId, 'provider-1');
    expect(inputCubit.state.nextMessageModel, 'model-1');
    expect(inputCubit.state.draftAttachments.single.status, DraftAttachmentStatus.ready);
    expect(find.byKey(const Key('send_message_btn')), findsOneWidget);

    await tester.tap(find.byKey(const Key('send_message_btn')));
    await tester.pump();
    await tester.pump();

    expect(conversationRepository.sentAttachmentRequests, hasLength(1));
    expect(inputCubit.state.draftAttachments, isEmpty);
  });

  testWidgets('failed upload keeps the image with Retry, blocks Enter, and Retry re-dispatches once', (
    tester,
  ) async {
    await pumpPanel(tester, sessionId: 'session-1');
    final image = await addImage(tester);
    conversationRepository.failAttachmentAdmission = true;

    await tester.enterText(find.byKey(const Key('chat_input')), 'look at this');
    await tester.pump();
    await tester.tap(find.byKey(const Key('send_message_btn')));
    await tester.pump();
    await tester.pump();

    expect(conversationRepository.sentAttachmentRequests, hasLength(1));
    expect(find.byKey(ValueKey('draft_attachment_${image.id}')), findsOneWidget);
    expect(inputCubit.state.draftAttachments.single.status, DraftAttachmentStatus.failed);
    expect(find.byKey(ValueKey('retry_attachment_${image.id}')), findsOneWidget);
    expect(_tileTooltip(tester, image.id), contains('Upload failed — tap to retry'));
    expect(find.byKey(const Key('send_message_acceptance_indicator')), findsNothing);
    expect(inputCubit.state.isSubmittingMessage, isFalse);

    // Enter while failed must not dispatch another attempt automatically.
    await tester.tap(find.byKey(const Key('chat_input')));
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(conversationRepository.sentAttachmentRequests, hasLength(1));

    conversationRepository.failAttachmentAdmission = false;
    await tester.tap(find.byKey(ValueKey('retry_attachment_${image.id}')));
    await tester.pump();
    await tester.pump();
    expect(conversationRepository.sentAttachmentRequests, hasLength(2));
    expect(inputCubit.state.draftAttachments, isEmpty);
  });

  testWidgets('Retry preserves the original queue delivery intent', (tester) async {
    await pumpPanel(tester, sessionId: 'session-1');
    final image = await addImage(tester);
    conversationRepository.failAttachmentAdmission = true;

    await tester.enterText(find.byKey(const Key('chat_input')), 'queue this');
    await tester.pump();
    await tester.tap(find.byKey(const Key('chat_input')));
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();
    for (
      var i = 0;
      i < 12 && inputCubit.state.draftAttachments.every((a) => a.status != DraftAttachmentStatus.failed);
      i++
    ) {
      await tester.pump(const Duration(milliseconds: 1));
    }
    await tester.pump();
    expect(sentIntents, [MessageDeliveryIntent.queue]);
    expect(inputCubit.state.draftAttachments.single.status, DraftAttachmentStatus.failed);

    conversationRepository.failAttachmentAdmission = false;
    await tester.tap(find.byKey(ValueKey('retry_attachment_${image.id}')));
    await tester.pump();
    for (var i = 0; i < 12 && conversationRepository.sentAttachmentRequests.length < 2; i++) {
      await tester.pump(const Duration(milliseconds: 1));
    }
    expect(sentIntents, [MessageDeliveryIntent.queue, MessageDeliveryIntent.queue]);
    expect(inputCubit.state.draftAttachments, isEmpty);
  });

  testWidgets('Retry re-arms failed images, keeps non-images ready, and re-dispatches the full mixed submission', (
    tester,
  ) async {
    await pumpPanel(tester, sessionId: 'session-1');
    final firstImage = await addImage(tester, 'photo.png');
    final secondImage = await addImage(tester, 'second.png');
    final pdf = await addPdf(tester, 'report.pdf');
    conversationRepository.failAttachmentAdmission = true;

    await tester.enterText(find.byKey(const Key('chat_input')), 'look at all of these');
    await tester.pump();
    await tester.tap(find.byKey(const Key('send_message_btn')));
    await tester.pump();
    for (
      var i = 0;
      i < 12 && inputCubit.state.draftAttachments.every((a) => a.status != DraftAttachmentStatus.failed);
      i++
    ) {
      await tester.pump(const Duration(milliseconds: 1));
    }
    await tester.pump();

    expect(find.byKey(ValueKey('draft_attachment_${firstImage.id}')), findsOneWidget);
    expect(find.byKey(ValueKey('draft_attachment_${secondImage.id}')), findsOneWidget);
    expect(find.byKey(ValueKey('draft_attachment_${pdf.id}')), findsOneWidget);
    expect(find.byKey(ValueKey('retry_attachment_${firstImage.id}')), findsOneWidget);
    expect(find.byKey(ValueKey('retry_attachment_${secondImage.id}')), findsOneWidget);
    expect(find.byKey(ValueKey('retry_attachment_${pdf.id}')), findsNothing);
    final statuses = {
      for (final attachment in inputCubit.state.draftAttachments) attachment.name: attachment.status,
    };
    expect(statuses['photo.png'], DraftAttachmentStatus.failed);
    expect(statuses['second.png'], DraftAttachmentStatus.failed);
    expect(statuses['report.pdf'], DraftAttachmentStatus.ready);

    unawaited(
      inputCubit.adoptRecoveredAttachments(
        RecoveredDraftAttachments(
          agentId: agent.id,
          sessionId: 'session-1',
          capability: _capability,
          attachments: const [
            RecoveredAttachment(
              id: 'gone-1',
              safeName: 'missing.png',
              mimeType: 'image/png',
              kind: 'image',
              byteSize: 68,
              mediaId: 'media-gone',
              sha256: 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
            ),
          ],
        ),
      ),
    );
    await tester.pump();
    await tester.pump();
    final unavailable = inputCubit.state.draftAttachments.singleWhere((a) => a.isUnavailable);
    await tester.tap(find.byKey(ValueKey('retry_attachment_${firstImage.id}')));
    await tester.pump();
    expect(conversationRepository.sentAttachmentRequests, hasLength(1));
    expect(find.byKey(ValueKey('retry_attachment_${firstImage.id}')), findsOneWidget);
    await tester.tap(find.byKey(ValueKey('remove_attachment_${unavailable.id}')));
    await tester.pump();

    conversationRepository.failAttachmentAdmission = false;
    await tester.tap(find.byKey(ValueKey('retry_attachment_${firstImage.id}')));
    // Two more taps against the old frame must not dispatch a second retry.
    await tester.tap(find.byKey(ValueKey('retry_attachment_${firstImage.id}')));
    await tester.tap(find.byKey(ValueKey('retry_attachment_${secondImage.id}')));
    await tester.pump();
    for (var i = 0; i < 12 && conversationRepository.sentAttachmentRequests.length < 2; i++) {
      await tester.pump(const Duration(milliseconds: 1));
    }
    await tester.pump();
    expect(conversationRepository.sentAttachmentRequests, hasLength(2));
    expect(
      conversationRepository.sentAttachmentRequests.last.map((item) => item['name']).toList(),
      ['photo.png', 'second.png', 'report.pdf'],
    );
    expect(inputCubit.state.draftAttachments, isEmpty);
    await tester.pump(ToastUtils.defaultDuration);
    await tester.pump(const Duration(milliseconds: 500));
  });

  testWidgets('a recovered file whose bytes are gone is named in the rail, has no Retry, and is removable', (
    tester,
  ) async {
    await pumpPanel(tester, sessionId: 'session-1');
    unawaited(
      inputCubit.adoptRecoveredAttachments(
        RecoveredDraftAttachments(
          agentId: agent.id,
          sessionId: 'session-1',
          capability: _capability,
          attachments: const [
            RecoveredAttachment(
              id: 'gone-1',
              safeName: 'photo.png',
              mimeType: 'image/png',
              kind: 'image',
              byteSize: 68,
              mediaId: 'media-gone',
              sha256: 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
            ),
          ],
        ),
      ),
    );
    await tester.pump();
    await tester.pump();
    final tile = inputCubit.state.draftAttachments.single;
    final tileFinder = find.byKey(ValueKey('draft_attachment_${tile.id}'));
    expect(tileFinder, findsOneWidget);
    expect(find.text('photo.png'), findsOneWidget);
    expect(find.textContaining('Attachment unavailable'), findsNothing);
    expect(_tileTooltip(tester, tile.id), contains('Attachment unavailable'));
    expect(find.byKey(ValueKey('retry_attachment_${tile.id}')), findsNothing);
    final semantics = tester.ensureSemantics();
    expect(find.bySemanticsLabel(RegExp('Attachment unavailable')), findsOneWidget);
    expect(find.bySemanticsLabel(RegExp('tap to retry')), findsNothing);
    semantics.dispose();

    // A file without bytes never retries: tapping the tile is inert.
    await tester.tap(tileFinder);
    await tester.pump();
    expect(conversationRepository.sentAttachmentRequests, isEmpty);
    expect(inputCubit.state.draftAttachments, hasLength(1));

    final hint = tester
        .widget<Tooltip>(
          find.ancestor(
            of: find.byKey(const Key('send_message_btn')),
            matching: find.byType(Tooltip),
          ),
        )
        .message!;
    expect(hint, endsWith('\nRemove unavailable files to send'));
    final errors = <String>[];
    ToastUtils.debugOnShowError = errors.add;
    addTearDown(() => ToastUtils.debugOnShowError = null);
    await tester.enterText(find.byKey(const Key('chat_input')), 'recovered text');
    await tester.pump();
    await tester.tap(find.byKey(const Key('chat_input')));
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(errors, ['Remove unavailable files to send']);
    expect(conversationRepository.sentMessages, isEmpty);
    await tester.pump(ToastUtils.defaultDuration);
    await tester.pump(const Duration(milliseconds: 500));

    await tester.tap(find.byKey(ValueKey('remove_attachment_${tile.id}')));
    await tester.pump();
    expect(inputCubit.state.draftAttachments, isEmpty);
  });

  testWidgets('a tap on a failed tile retries it and a tap on x removes it, never both', (tester) async {
    await pumpPanel(tester, sessionId: 'session-1');
    final first = await addImage(tester, 'first.png');
    conversationRepository.failAttachmentAdmission = true;

    await tester.tap(find.byKey(const Key('send_message_btn')));
    await tester.pump();
    await tester.pump();
    expect(conversationRepository.sentAttachmentRequests, hasLength(1));
    expect(inputCubit.state.draftAttachments.single.status, DraftAttachmentStatus.failed);
    expect(find.byKey(ValueKey('retry_attachment_${first.id}')), findsOneWidget);

    // x removes the failed tile and never re-dispatches it.
    await tester.tap(find.byKey(ValueKey('remove_attachment_${first.id}')));
    await tester.pump();
    expect(inputCubit.state.draftAttachments, isEmpty);
    expect(conversationRepository.sentAttachmentRequests, hasLength(1));

    final second = await addImage(tester, 'second.png');
    await tester.tap(find.byKey(const Key('send_message_btn')));
    await tester.pump();
    await tester.pump();
    expect(conversationRepository.sentAttachmentRequests, hasLength(2));
    expect(inputCubit.state.draftAttachments.single.status, DraftAttachmentStatus.failed);

    // A tap anywhere on the failed tile retries the submission and never removes it.
    conversationRepository.failAttachmentAdmission = false;
    await tester.tap(find.byKey(ValueKey('draft_attachment_${second.id}')));
    await tester.pump();
    await tester.pump();
    expect(conversationRepository.sentAttachmentRequests, hasLength(3));
    expect(inputCubit.state.draftAttachments, isEmpty);
  });

  testWidgets('a tile without retry stays inert while the file is ready', (tester) async {
    await pumpPanel(tester, sessionId: 'session-1');
    final ready = await addPdf(tester, 'report.pdf');
    expect(find.byKey(ValueKey('retry_attachment_${ready.id}')), findsNothing);
    expect(_tileTooltip(tester, ready.id), contains('report.pdf'));
    await tester.tap(find.byKey(ValueKey('draft_attachment_${ready.id}')));
    await tester.pump();
    expect(conversationRepository.sentAttachmentRequests, isEmpty);

    final remove = find.byKey(ValueKey('remove_attachment_${ready.id}'));
    final icon = find.descendant(of: remove, matching: find.byType(Icon));
    Focus.of(tester.element(icon)).requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pump(const Duration(seconds: 1));
    expect(inputCubit.state.draftAttachments, isEmpty);
    expect(conversationRepository.sentAttachmentRequests, isEmpty);
  });
}

String _tileTooltip(WidgetTester tester, String id) => tester
    .widget<Tooltip>(
      find.ancestor(
        of: find.byKey(ValueKey('draft_attachment_$id')),
        matching: find.byType(Tooltip),
      ),
    )
    .message!;

class _FakeAttachmentMediaLoader implements UserAttachmentMediaLoader {
  final Map<String, Uint8List> bytesByMediaId = {};

  @override
  ViewImageMediaLoad loadAttachment({
    required UserMessageAttachment attachment,
    required String sessionId,
  }) {
    final bytes = bytesByMediaId[attachment.mediaId];
    return ViewImageMediaLoad(
      bytes: bytes == null ? Future<Uint8List>.error(const FormatException('gone')) : Future.value(bytes),
      cancel: () {},
    );
  }
}
