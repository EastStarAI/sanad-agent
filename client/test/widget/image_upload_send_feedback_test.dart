import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/data/repositories/conversation_cache_repository.dart';
import 'package:sanad_client/features/conversations/domain/models/message_delivery_intent.dart';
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

  setUp(() async {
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
    inputCubit = ConversationInputCubit(messagesCubit: sessionMessagesCubit);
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
        bytes: _png,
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
    final gate = Completer<void>();
    conversationRepository.beforeAttachmentAdmission = () => gate.future;

    await tester.enterText(find.byKey(const Key('chat_input')), 'look at this');
    await tester.pump();
    await tester.tap(find.byKey(const Key('chat_input')));
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();

    expect(find.byKey(const Key('send_message_acceptance_indicator')), findsOneWidget);
    expect(find.byKey(ValueKey('draft_attachment_${image.id}')), findsOneWidget);
    expect(find.byKey(ValueKey('attachment_upload_progress_${image.id}')), findsOneWidget);
    expect(inputCubit.state.draftAttachments.single.status, DraftAttachmentStatus.uploading);
    expect(conversationRepository.sentAttachmentRequests, hasLength(1));

    // A draft snapshot while uploading must not clear the sending state.
    cacheRepository.setNewConversationDraft(agent.id, text: 'look at this');
    await tester.pump();
    expect(find.byKey(const Key('send_message_acceptance_indicator')), findsOneWidget);

    // Duplicate Enter is blocked while the first send is in flight.
    await tester.tap(find.byKey(const Key('chat_input')));
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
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
}
