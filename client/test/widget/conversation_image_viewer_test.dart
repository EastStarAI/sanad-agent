import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:sanad_client/features/conversations/data/repositories/view_image_media_repository.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/domain/models/message_delivery_intent.dart';
import 'package:sanad_client/features/conversations/domain/models/session.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/conversation_visual_state.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_messages_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/screens/brain_activity_view.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/media/image_lightbox.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/devices/domain/stores/device_capabilities_store.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_state.dart';

import '../helpers/fake_conversation_repository.dart';
import '../helpers/fake_device_preferences_repository.dart';
import '../helpers/fake_device_repository.dart';
import '../helpers/fake_socket.dart';
import '../helpers/pump_app.dart';

final Uint8List _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
);

/// Counts every load the cards and the viewer request, keyed by picture.
class _CountingLoader implements ViewImageMediaLoader, UserAttachmentMediaLoader {
  final Map<String, int> media = {};
  final Map<String, int> attachments = {};

  @override
  ViewImageMediaLoad load({required ViewImageMedia media, required String sessionId}) {
    final key = String.fromCharCode(media.mediaId.codeUnits.first);
    this.media[key] = (this.media[key] ?? 0) + 1;
    return ViewImageMediaLoad(bytes: Future.value(Uint8List.fromList(_png)), cancel: () {});
  }

  @override
  ViewImageMediaLoad loadAttachment({required UserMessageAttachment attachment, required String sessionId}) {
    attachments[attachment.id] = (attachments[attachment.id] ?? 0) + 1;
    return ViewImageMediaLoad(bytes: Future.value(Uint8List.fromList(_png)), cancel: () {});
  }
}

CanonicalEvent _viewImage(String id, String mediaChar, {String availability = 'available'}) => CanonicalEvent(
  id: id,
  kind: EventKind.toolCall,
  status: EventStatus.done,
  sessionId: 'session-1',
  tool: {
    'name': 'view_image',
    'output': 'Image Size: 1x1.',
    'media': {
      'media_id': List.filled(64, mediaChar).join(),
      'name': 'view-image.png',
      'mime_type': 'image/png',
      'width': 1,
      'height': 1,
      'availability': availability,
    },
  },
  timestamp: DateTime.utc(2026, 12, 1),
);

CanonicalEvent _attachmentMessage() => CanonicalEvent(
  id: 'user-1',
  kind: EventKind.userMessage,
  text: 'look at this',
  sessionId: 'session-1',
  timestamp: DateTime.utc(2026, 12, 1),
  metadata: {
    'attachments': [
      {
        'schemaVersion': 1,
        'id': 'photo-1',
        'safeName': 'first.png',
        'mimeType': 'image/png',
        'sizeBytes': 68,
        'sha256': 'a' * 64,
        'kind': 'image',
        'mediaId': 'media-photo-1',
        'status': 'available',
      },
      {
        'schemaVersion': 1,
        'id': 'file-1',
        'safeName': 'notes.txt',
        'mimeType': 'text/plain',
        'sizeBytes': 12,
        'sha256': 'b' * 64,
        'kind': 'file',
        'mediaId': 'media-file-1',
        'status': 'available',
      },
    ],
  },
);

/// Three pictures, another tool, two pictures, and one attached picture: the
/// conversation's pictures in conversation order.
List<CanonicalEvent> _conversation() => [
  _attachmentMessage(),
  _viewImage('v1', 'a'),
  _viewImage('v2', 'b'),
  _viewImage('v3', 'c', availability: 'unavailable'),
  CanonicalEvent(
    id: 'shell-1',
    kind: EventKind.toolCall,
    status: EventStatus.done,
    sessionId: 'session-1',
    tool: const {'name': 'shell_execute', 'output': 'done'},
    timestamp: DateTime.utc(2026, 12, 1),
  ),
  _viewImage('v4', 'd'),
  _viewImage('v5', 'e'),
];

void main() {
  late FakeSanadSocketService socket;
  late FakeDeviceRepository agentRepository;
  late FakeDeviceClientRegistry agentClientRegistry;
  late TestDeviceCubit agentCubit;
  late DeviceCapabilitiesStore capabilities;
  late FakeConversationRepository conversationRepository;
  late SessionCubit sessionCubit;
  late SessionMessagesCubit sessionMessagesCubit;
  late StreamController<List<CanonicalEvent>> messagesController;
  late _CountingLoader loader;

  setUp(() async {
    await GetIt.instance.reset();
    GetIt.instance.registerSingleton<String>('hardware-1', instanceName: 'hardwareId');
    socket = FakeSanadSocketService();
    agentRepository = FakeDeviceRepository();
    agentClientRegistry = FakeDeviceClientRegistry();
    agentCubit = TestDeviceCubit(
      socketService: socket,
      agentRepository: agentRepository,
      agentClientRegistry: agentClientRegistry,
    );
    final resolver = createTestResolver(cloudSocket: socket, localSocket: socket);
    capabilities = DeviceCapabilitiesStore(resolver);
    conversationRepository = FakeConversationRepository();
    final agent = DeviceConfig(id: 'agent-1', name: 'SanadAgent', isOnline: true);
    agentRepository.seedAgents([agent], activeAgentId: agent.id);
    agentCubit.emitState(DeviceActive(activeAgent: agent, agents: [agent]));
    final session = Session(
      id: 'session-1',
      title: 'Session 1',
      deviceId: agent.id,
      createdAt: DateTime.now(),
      updatedAt: DateTime.now(),
      historyRevision: 1,
    );
    conversationRepository.seedSessions(agent, [session]);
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
    await sessionCubit.selectSession(session);
    messagesController = StreamController<List<CanonicalEvent>>.broadcast();
    loader = _CountingLoader();
  });

  tearDown(() async {
    await messagesController.close();
    await sessionMessagesCubit.close();
    await sessionCubit.close();
    await agentCubit.close();
    capabilities.dispose();
    await conversationRepository.dispose();
    socket.dispose();
    await GetIt.instance.reset();
  });

  Future<void> pumpView(WidgetTester tester, List<CanonicalEvent> messages) async {
    await tester.binding.setSurfaceSize(const Size(1200, 1800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await pumpTestApp(
      tester,
      child: BrainActivityView(
        messagesStream: messagesController.stream,
        initialMessages: messages,
        onSendMessage: (_, {intent = MessageDeliveryIntent.auto, sendStamp}) {},
        sessionId: 'session-1',
        composerSessionId: 'session-1',
        visualState: ConversationVisualState.activeSession,
        viewImageMediaLoader: loader,
        userAttachmentMediaLoader: loader,
      ),
      locale: const Locale('en'),
      agentCubit: agentCubit,
      sessionCubit: sessionCubit,
      sessionMessagesCubit: sessionMessagesCubit,
      capabilities: capabilities,
    );
    await tester.pumpAndSettle();
  }

  String counter(WidgetTester tester) =>
      tester.widget<Text>(find.byKey(ImageLightbox.counterKey)).data!;

  testWidgets('the viewer lists the conversation\'s pictures across galleries and the attachment, in order', (tester) async {
    await pumpView(tester, _conversation());
    await tester.tap(find.byKey(const Key('tool_group_header_v1')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('view_image_thumbnail')), findsNWidgets(4), reason: 'four tappable pictures, the fifth is gone');

    final thumbnails = find.byKey(const Key('view_image_thumbnail'));
    final before = Map<String, int>.from(loader.media);
    await tester.tap(thumbnails.at(1)); // v2, the middle picture of the first gallery
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('view_image_lightbox')), findsOneWidget);
    expect(counter(tester), '3 / 6', reason: 'the attachment is 1, then v1, v2, the missing v3, v4, v5');
    // Only the shown picture's neighbour starts a load; the pressed card's own
    // load is reused and nothing far away is fetched.
    expect(loader.media['a'], (before['a'] ?? 0) + 1, reason: 'the neighbour loads through the same loader');
    expect(loader.media['b'], before['b'], reason: 'the pressed card load is reused');
    expect(loader.media['d'], before['d'], reason: 'far pictures stay unloaded');
    expect(loader.media['e'], before['e'], reason: 'far pictures stay unloaded');
    expect(loader.attachments['photo-1'], 1, reason: 'the attachment was never loaded by the viewer');

    await tester.tap(find.byKey(ImageLightbox.nextKey));
    await tester.pumpAndSettle();
    expect(counter(tester), '4 / 6');
    expect(find.byKey(ImageLightbox.unavailableKey), findsOneWidget, reason: 'the missing picture says so');
    expect(loader.media['c'], isNull, reason: 'a picture known gone is never loaded');
    await tester.tap(find.byKey(ImageLightbox.downloadKey));
    await tester.pumpAndSettle();
    expect(counter(tester), '4 / 6', reason: 'tapping the disabled download control does not dismiss the viewer');

    await tester.tap(find.byKey(ImageLightbox.nextKey));
    await tester.pumpAndSettle();
    expect(counter(tester), '5 / 6', reason: 'the missing picture does not block the way');
    expect(loader.media['d'], (before['d'] ?? 0) + 1);

    await tester.tap(find.byKey(ImageLightbox.nextKey));
    await tester.pumpAndSettle();
    expect(counter(tester), '6 / 6');
    expect(loader.media['e'], (before['e'] ?? 0) + 1);
    expect(
      tester.widget<IconButton>(find.byKey(ImageLightbox.nextKey)).onPressed,
      isNull,
      reason: 'the last picture has no next',
    );

    await tester.tap(find.byKey(const Key('view_image_lightbox_close')));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('open_user_attachment_photo-1')));
    await tester.pumpAndSettle();
    expect(counter(tester), '1 / 6', reason: 'the attached picture is the first picture of the conversation');
    await tester.tap(find.byKey(ImageLightbox.nextKey));
    await tester.pumpAndSettle();
    expect(counter(tester), '2 / 6');
    await tester.tap(find.byKey(const Key('user_attachment_lightbox_close')));
    await tester.pumpAndSettle();
  });

  testWidgets('pictures that arrive while the viewer is open never move the shown one', (tester) async {
    final messages = _conversation();
    await pumpView(tester, messages);
    await tester.tap(find.byKey(const Key('tool_group_header_v1')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('view_image_thumbnail')).at(1));
    await tester.pumpAndSettle();
    expect(counter(tester), '3 / 6');

    messagesController.add([...messages, _viewImage('v6', 'f')]);
    await tester.pumpAndSettle();
    expect(counter(tester), '3 / 6', reason: 'the open viewer keeps its own list');

    await tester.tap(find.byKey(const Key('view_image_lightbox_close')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('view_image_thumbnail')).at(1));
    await tester.pumpAndSettle();
    expect(counter(tester), '3 / 7', reason: 'a new viewer lists the picture that arrived');
  });
}
