import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:sanad_client/features/conversations/data/repositories/view_image_media_repository.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/domain/models/device_suspended_request.dart';
import 'package:sanad_client/features/conversations/domain/models/message_delivery_intent.dart';
import 'package:sanad_client/features/conversations/domain/models/session.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/conversation_input_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/conversation_visual_state.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_messages_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_messages_state.dart';
import 'package:sanad_client/features/conversations/presentation/screens/brain_activity_view.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/tools/picture_result_loading_frame.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/tools/picture_result_tile.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/tools/tool_group_tile.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/devices/domain/stores/device_capabilities_store.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_state.dart';
import 'package:sanad_client/infrastructure/socket/hosted_conversation_media.dart';

import '../helpers/fake_conversation_repository.dart';
import '../helpers/fake_device_preferences_repository.dart';
import '../helpers/fake_device_repository.dart';
import '../helpers/fake_socket.dart';
import '../helpers/pump_app.dart';

final Uint8List _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
);

class _CountingLoader implements ViewImageMediaLoader, UserAttachmentMediaLoader {
  final Map<String, int> loads = {};
  final Map<String, Completer<Uint8List>> pending = {};
  final Set<String> failFirst = {};

  @override
  ViewImageMediaLoad load({required ViewImageMedia media, required String sessionId}) {
    final key = String.fromCharCode(media.mediaId.codeUnits.first);
    loads[key] = (loads[key] ?? 0) + 1;
    final completer = pending[key];
    final Future<Uint8List> bytes;
    if (completer != null) {
      bytes = completer.future;
    } else if (failFirst.contains(key) && loads[key] == 1) {
      bytes = Future<Uint8List>.error(
        const HostedMediaFailure(HostedMediaFailureKind.disconnected),
      );
    } else {
      bytes = Future.value(Uint8List.fromList(_png));
    }
    return ViewImageMediaLoad(bytes: bytes, cancel: () {});
  }

  @override
  ViewImageMediaLoad loadAttachment({required UserMessageAttachment attachment, required String sessionId}) =>
      ViewImageMediaLoad(bytes: Future.value(Uint8List.fromList(_png)), cancel: () {});
}

class _TestSessionMessagesCubit extends SessionMessagesCubit {
  _TestSessionMessagesCubit({
    required super.agentCubit,
    required super.sessionCubit,
    required super.conversationRepository,
    required super.preferencesRepository,
  });

  void emitState(SessionMessagesState next) => emit(next);
}

Map<String, dynamic> _media(String mediaChar, {String availability = 'available'}) => {
  'media_id': List.filled(64, mediaChar).join(),
  'name': 'view-image.png',
  'mime_type': 'image/png',
  'width': 1536,
  'height': 1024,
  'availability': availability,
};

CanonicalEvent _generateImage(
  String id, {
  EventStatus status = EventStatus.done,
  String size = 'landscape',
  String mediaChar = 'a',
  String? toolCallId,
  String? error,
  String? rawInput,
  int width = 1536,
  int height = 1024,
  bool executionStarted = true,
  String? displayError,
  String availability = 'available',
}) => CanonicalEvent(
  id: id,
  toolCallId: toolCallId,
  kind: EventKind.toolCall,
  status: status,
  sessionId: 'session-1',
  text: error ?? '',
  tool: {
    'name': 'generate_image',
    'input': rawInput ?? jsonEncode({'prompt': 'a quiet forest', 'size': size}),
    if (status == EventStatus.done) 'output': 'Generated image (${width}×$height, image/png, quality low, size $size).',
    if (status == EventStatus.done) 'media': {..._media(mediaChar, availability: availability), 'width': width, 'height': height},
    if (error != null) 'isError': true,
    if (displayError != null) 'displayError': displayError,
    if (status == EventStatus.running && executionStarted) 'execution_started': true,
  },
  timestamp: DateTime.utc(2026, 12, 31),
);

CanonicalEvent _showImage(
  String id, {
  EventStatus status = EventStatus.done,
  String mediaChar = 'a',
  String? error,
  bool executionStarted = true,
}) => CanonicalEvent(
  id: id,
  kind: EventKind.toolCall,
  status: status,
  sessionId: 'session-1',
  text: error ?? '',
  tool: {
    'name': 'show_image',
    'input': jsonEncode({'path': '/workspace/shot.png'}),
    if (status == EventStatus.done) 'output': 'The picture is shown to the user.',
    if (status == EventStatus.done) 'media': _media(mediaChar),
    if (error != null) 'isError': true,
    if (status == EventStatus.running && executionStarted) 'execution_started': true,
  },
  timestamp: DateTime.utc(2026, 12, 31),
);

CanonicalEvent _tool(String id, String name) => CanonicalEvent(
  id: id,
  kind: EventKind.toolCall,
  status: EventStatus.done,
  sessionId: 'session-1',
  tool: {'name': name, 'output': 'done'},
  timestamp: DateTime.utc(2026, 12, 31, 0, 1),
);

CanonicalEvent _user(String id, String text) => CanonicalEvent(
  id: id,
  kind: EventKind.userMessage,
  status: EventStatus.done,
  sessionId: 'session-1',
  text: text,
  timestamp: DateTime.utc(2026, 12, 31, 0, 0),
);

CanonicalEvent _reply(String id, String text) => CanonicalEvent(
  id: id,
  kind: EventKind.finalAnswer,
  status: EventStatus.done,
  sessionId: 'session-1',
  text: text,
  timestamp: DateTime.utc(2026, 12, 31, 0, 2),
);

DeviceSuspendedRequest _permission(String requestId, String toolCallId) => DeviceSuspendedRequest(
  requestId: requestId,
  sessionId: 'session-1',
  toolCallId: toolCallId,
  toolName: 'generate_image',
  permissionClass: 'image_generation',
  scope: 'once',
  workspaceId: 'ws-1',
  workspaceName: 'repo',
  workspacePath: '/repo',
  toolInput: const {'prompt': 'a quiet forest'},
  tool: const {'name': 'generate_image'},
);

void main() {
  late FakeSanadSocketService socket;
  late FakeDeviceRepository agentRepository;
  late FakeDeviceClientRegistry agentClientRegistry;
  late TestDeviceCubit agentCubit;
  late DeviceCapabilitiesStore capabilities;
  late FakeConversationRepository conversationRepository;
  late SessionCubit sessionCubit;
  late _TestSessionMessagesCubit sessionMessagesCubit;
  late ConversationInputCubit inputCubit;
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
      model: 'm1',
      modelProvider: 'p1',
      createdAt: DateTime.utc(2026, 12, 22),
      updatedAt: DateTime.utc(2026, 12, 22),
    );
    conversationRepository.seedSessions(agent, [session]);
    sessionCubit = SessionCubit(
      agentCubit: agentCubit,
      socketService: socket,
      conversationRepository: conversationRepository,
    );
    sessionMessagesCubit = _TestSessionMessagesCubit(
      agentCubit: agentCubit,
      sessionCubit: sessionCubit,
      conversationRepository: conversationRepository,
      preferencesRepository: FakeDevicePreferencesRepository(),
    );
    inputCubit = ConversationInputCubit(messagesCubit: sessionMessagesCubit);
    await sessionCubit.selectSession(session);
    messagesController = StreamController<List<CanonicalEvent>>.broadcast();
    loader = _CountingLoader();
  });

  tearDown(() async {
    await messagesController.close();
    await inputCubit.close();
    await sessionMessagesCubit.close();
    await sessionCubit.close();
    await agentCubit.close();
    capabilities.dispose();
    await conversationRepository.dispose();
    socket.dispose();
    await GetIt.instance.reset();
  });

  Future<void> pumpTimeline(
    WidgetTester tester,
    List<CanonicalEvent> messages, {
    Size size = const Size(390, 844),
    Locale locale = const Locale('en'),
    List<DeviceSuspendedRequest> pending = const [],
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    sessionMessagesCubit.emitState(
      SessionMessagesState(
        activeSessionId: 'session-1',
        messages: messages,
        nextMessageProviderId: 'p1',
        nextMessageModel: 'm1',
      ),
    );
    await pumpTestApp(
      tester,
      locale: locale,
      agentCubit: agentCubit,
      sessionCubit: sessionCubit,
      sessionMessagesCubit: sessionMessagesCubit,
      conversationInputCubit: inputCubit,
      capabilities: capabilities,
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
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    if (pending.isNotEmpty) {
      await tester.runAsync(() async {
        final ready = inputCubit.stream.firstWhere(
          (s) => s.effectivePendingSuspendedRequests.isNotEmpty,
        );
        sessionMessagesCubit.emitState(
          SessionMessagesState(
            activeSessionId: 'session-1',
            messages: messages,
            nextMessageProviderId: 'p1',
            nextMessageModel: 'm1',
            pendingSuspendedRequest: pending.first,
            pendingSuspendedRequests: pending,
          ),
        );
        await ready;
      });
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  const contentWidthPhone = 390.0 - 2 * 8 - 2 * 8 - 2 * 16;

  Future<void> pumpFrames(WidgetTester tester, {int frames = 6}) async {
    for (var i = 0; i < frames; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  testWidgets('a generated picture stands outside the tool group and keeps no 72 thumbnail', (tester) async {
    await pumpTimeline(
      tester,
      [
        _user('user-1', 'draw me a forest'),
        _tool('read', 'file_read'),
        _tool('shell', 'shell_execute'),
        _generateImage('gen-1'),
        _reply('answer-1', 'Here is the picture.'),
      ],
      locale: const Locale('ar'),
      size: const Size(390, 1400),
    );
    await tester.pumpAndSettle();

    expect(find.byType(ToolGroupTile), findsOneWidget);
    expect(find.byType(GeneratedPicturesTile), findsOneWidget);
    expect(
      find.descendant(of: find.byType(ToolGroupTile), matching: find.byType(GeneratedPicturesTile)),
      findsNothing,
    );
    expect(find.byKey(const ValueKey('tool_group_thumbnail_gen-1')), findsNothing);
    expect(find.byType(GeneratedPicturesTile), findsOneWidget);
    final picture = tester.getRect(find.byKey(const ValueKey('generated_picture_gen-1')));
    final reply = tester.getRect(find.byKey(const Key('assistant_message_body:answer-1')));
    expect(picture.width, closeTo(reply.width, 1), reason: 'as wide as the reply');
  });

  testWidgets('a shown picture stands outside the group as wide as the reply', (tester) async {
    await pumpTimeline(
      tester,
      [
        _user('user-1', 'show me the forest'),
        _tool('read', 'file_read'),
        _tool('shell', 'shell_execute'),
        _showImage('show-1'),
        _reply('answer-1', 'Here it is.'),
      ],
      locale: const Locale('ar'),
      size: const Size(390, 1400),
    );
    await tester.pumpAndSettle();
    expect(find.byType(ToolGroupTile), findsOneWidget);
    expect(find.byType(GeneratedPicturesTile), findsOneWidget);
    expect(find.byKey(const ValueKey('generated_picture_show-1')), findsOneWidget);
    final picture = tester.getRect(find.byKey(const ValueKey('generated_picture_show-1')));
    final reply = tester.getRect(find.byKey(const Key('assistant_message_body:answer-1')));
    expect(picture.width, closeTo(reply.width, 1));
  });

  testWidgets('two shown pictures sit in one row in call order', (tester) async {
    await pumpTimeline(
      tester,
      [
        _user('user-1', 'show both'),
        _showImage('show-1', mediaChar: 'a'),
        _showImage('show-2', mediaChar: 'b'),
        _reply('answer-1', 'Both.'),
      ],
      size: const Size(390, 1200),
    );
    await tester.pumpAndSettle();
    expect(find.byType(GeneratedPicturesTile), findsOneWidget);
    final first = tester.getRect(find.byKey(const ValueKey('generated_picture_show-1')));
    final second = tester.getRect(find.byKey(const ValueKey('generated_picture_show-2')));
    expect(second.top, closeTo(first.top, 1));
    expect(second.left, greaterThan(first.right));
  });

  for (final locale in const [Locale('en'), Locale('ar')]) {
    testWidgets('a failed shown picture stays inside the group with no frame in ${locale.languageCode}', (tester) async {
      await pumpTimeline(
        tester,
        [
          _user('user-1', 'show it'),
          _tool('read', 'file_read'),
          _showImage('show-1', status: EventStatus.error, error: 'Image file was not found.'),
          _tool('shell', 'shell_execute'),
          _reply('answer-1', 'Sorry.'),
        ],
        size: const Size(390, 1200),
        locale: locale,
      );
      await tester.pumpAndSettle();
      expect(find.byType(GeneratedPicturesTile), findsNothing);
      expect(find.byType(ToolGroupTile), findsOneWidget);
      await tester.tap(find.byKey(const Key('tool_group_header_read')));
      await tester.pump();
      expect(find.byKey(const Key('view_image_error')), findsOneWidget);
      expect(find.text(locale.languageCode == 'ar' ? 'تعذّر عرض الصورة.' : 'Could not show the picture.'), findsOneWidget);
      expect(find.text(locale.languageCode == 'ar' ? 'فشل فحص الصورة' : 'Image Inspection Failed'), findsNothing);
    });
  }

  testWidgets('a shown picture uses a plain frame, then removes it on failure', (tester) async {
    final user = _user('user-1', 'show it');
    await pumpTimeline(
      tester,
      [
        user,
        _showImage('show-1', status: EventStatus.running),
      ],
      size: const Size(390, 1200),
    );
    await tester.pump();
    final frame = tester.widget<GeneratedPictureLoadingFrame>(
      find.byType(GeneratedPictureLoadingFrame),
    );
    expect(frame.animated, isFalse);

    messagesController.add([
      user,
      _showImage('show-1', status: EventStatus.error, error: 'Invalid image.'),
    ]);
    await pumpFrames(tester);
    expect(find.byType(GeneratedPicturesTile), findsNothing);
    expect(find.byKey(const Key('view_image_error')), findsOneWidget);
  });

  for (final locale in const [Locale('en'), Locale('ar')]) {
    for (final size in const [Size(390, 1200), Size(1100, 1000)]) {
      testWidgets('three generated pictures sit two in a row in call order at ${size.width.toInt()} ${locale.languageCode}',
          (tester) async {
        final second = Completer<Uint8List>();
        final third = Completer<Uint8List>();
        loader.pending['b'] = second;
        loader.pending['c'] = third;
        await pumpTimeline(
          tester,
          [
            _user('user-1', 'draw three pictures'),
            _generateImage('gen-1', mediaChar: 'a'),
            _generateImage('gen-2', status: EventStatus.running, mediaChar: 'b'),
            _generateImage('gen-3', status: EventStatus.running, mediaChar: 'c'),
            _reply('answer-1', 'Three pictures.'),
          ],
          size: size,
          locale: locale,
        );
        await tester.pump();

        final reply = tester.getRect(find.byKey(const Key('assistant_message_body:answer-1')));
        final slot1 = tester.getRect(find.byKey(const ValueKey('generated_picture_slot_gen-1')));
        final slot2 = tester.getRect(find.byKey(const ValueKey('generated_picture_slot_gen-2')));
        final slot3 = tester.getRect(find.byKey(const ValueKey('generated_picture_slot_gen-3')));
        final rtl = locale.languageCode == 'ar';
        expect(slot2.center.dy, closeTo(slot1.center.dy, 1), reason: 'two in a row');
        expect(slot3.center.dy, greaterThan(slot1.center.dy), reason: 'the third wraps');
        expect(rtl ? slot1.left > slot2.left : slot1.left < slot2.left, isTrue, reason: 'reading order');
        expect(find.byKey(const ValueKey('generated_picture_loading_gen-2')), findsOneWidget);
        expect(find.byKey(const ValueKey('generated_picture_loading_gen-3')), findsOneWidget);

        messagesController.add([
          _generateImage('gen-1', mediaChar: 'a'),
          _generateImage('gen-2', mediaChar: 'b'),
          _generateImage('gen-3', status: EventStatus.running, mediaChar: 'c'),
        ]);
        await tester.pump();
        second.complete(Uint8List.fromList(_png));
        await pumpFrames(tester);
        final picture2 = tester.getRect(find.byKey(const ValueKey('generated_picture_gen-2')));
        final firstNow = tester.getRect(find.byKey(const ValueKey('generated_picture_gen-1')));
        expect(picture2.left, closeTo(slot2.left, 1), reason: 'each appears in its waiting place');
        expect(picture2.top, closeTo(firstNow.top, 1));
        expect(picture2.height, closeTo(firstNow.height, 1));
        expect(find.byKey(const ValueKey('generated_picture_loading_gen-2')), findsNothing);

        messagesController.add([
          _generateImage('gen-1', mediaChar: 'a'),
          _generateImage('gen-2', mediaChar: 'b'),
          _generateImage('gen-3', mediaChar: 'c'),
        ]);
        await tester.pump();
        third.complete(Uint8List.fromList(_png));
        await pumpFrames(tester);
        final picture3 = tester.getRect(find.byKey(const ValueKey('generated_picture_gen-3')));
        final slot3Now = tester.getRect(find.byKey(const ValueKey('generated_picture_slot_gen-3')));
        expect(picture3.left, closeTo(slot3.left, 1));
        expect(picture3.top, greaterThan(picture2.top));
        expect(picture3.top, closeTo(slot3Now.top, 1));
        expect(picture3.width, closeTo((reply.width - 8) / 2, 2));
      });
    }
  }

  testWidgets('the empty frame takes the place and shape its size argument promised', (tester) async {
    for (final (size, ratio) in const [('square', 1.0), ('portrait', 2 / 3), ('landscape', 3 / 2)]) {
      await pumpTimeline(tester, [_generateImage('gen-$size', status: EventStatus.running, size: size)]);
      await tester.pump();
      final frame = tester.getSize(find.byKey(ValueKey('generated_picture_loading_gen-$size')));
      expect(frame.width, closeTo(contentWidthPhone, 1));
      expect(frame.width / frame.height, closeTo(ratio, 0.02), reason: size);
    }
  });

  testWidgets('the finished picture keeps the place and changes shape once', (tester) async {
    await pumpTimeline(tester, [_generateImage('gen-1', status: EventStatus.running, size: 'square')]);
    await tester.pump();
    final frame = tester.getRect(find.byKey(const ValueKey('generated_picture_loading_gen-1')));

    await pumpTimeline(tester, [_generateImage('gen-1', width: 1536, height: 1024)]);
    await pumpFrames(tester);
    final picture = tester.getRect(find.byKey(const ValueKey('generated_picture_gen-1')));
    expect(picture.left, closeTo(frame.left, 1));
    expect(picture.top, closeTo(frame.top, 1));
    expect(picture.width, closeTo(frame.width, 1));
    expect(picture.height, lessThan(frame.height), reason: 'the landscape result changed the frame once');
  });

  testWidgets('a shown picture opens once alongside generated and viewed pictures', (tester) async {
    await pumpTimeline(
      tester,
      [
        _generateImage('gen-1', mediaChar: 'a'),
        _showImage('show-1', mediaChar: 'b'),
        CanonicalEvent(
          id: 'view-1',
          kind: EventKind.toolCall,
          status: EventStatus.done,
          sessionId: 'session-1',
          tool: {'name': 'view_image', 'media': _media('c')},
          timestamp: DateTime.utc(2026, 12, 31, 0, 3),
        ),
      ],
      size: const Size(390, 844),
    );
    await tester.pumpAndSettle();

    final target = find.byKey(const ValueKey('generated_picture_show-1'));
    expect(find.byKey(const ValueKey('tool_group_thumbnail_show-1')), findsNothing);
    await tester.ensureVisible(target);
    await tester.pump();
    await tester.tap(target);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('generated_picture_lightbox')), findsOneWidget);
    expect(tester.widget<Text>(find.byKey(const Key('lightbox_counter'))).data, '2 / 3');
    await tester.tap(find.byKey(const Key('generated_picture_lightbox_close')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('generated_picture_lightbox')), findsNothing);
  });

  testWidgets('a failure shows its display error outside and keeps the whole output in details', (tester) async {
    await pumpTimeline(tester, [
      _generateImage(
        'gen-1',
        status: EventStatus.error,
        error: 'quota reached Ask the user to resolve this before trying again.',
        displayError: 'quota reached',
      ),
    ]);
    await tester.pump();

    expect(find.byKey(const ValueKey('generated_picture_error_gen-1')), findsOneWidget);
    expect(
      tester.getRect(find.text('Image generation failed')).bottom,
      lessThanOrEqualTo(tester.getRect(find.textContaining('quota reached')).top),
      reason: 'the localized failure title sits above the message',
    );
    expect(find.textContaining('quota reached'), findsOneWidget);
    expect(
      find.textContaining('Ask the user to resolve this'),
      findsNothing,
      reason: 'the collapsed card shows the display error only',
    );
    expect(find.byType(GeneratedPicturesTile), findsOneWidget);
    expect(find.byKey(const ValueKey('generated_picture_loading_gen-1')), findsNothing);
    expect(find.byKey(const ValueKey('generated_picture_gen-1')), findsNothing);

    await tester.tap(find.byKey(const ValueKey('generated_picture_details_gen-1')));
    await tester.pumpAndSettle();
    expect(
      find.textContaining('Ask the user to resolve this'),
      findsOneWidget,
      reason: 'the whole tool output stays reachable through the call details',
    );
  });

  testWidgets('a legacy failure result keeps its text unchanged', (tester) async {
    await pumpTimeline(tester, [
      _generateImage(
        'gen-1',
        status: EventStatus.error,
        error: 'quota reached Ask the user to resolve this before trying again.',
      ),
    ]);
    await tester.pump();

    expect(
      find.textContaining('Ask the user to resolve this'),
      findsOneWidget,
      reason: 'an old result shows its text exactly as it arrived',
    );
  });

  testWidgets('a completed picture keeps its tool output reachable through details', (tester) async {
    await pumpTimeline(tester, [_generateImage('gen-1')]);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('tool_fields_view')), findsNothing);

    await tester.tap(find.byKey(const ValueKey('generated_picture_details_gen-1')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('tool_fields_view')), findsOneWidget);
    expect(find.textContaining('Generated image'), findsWidgets);
  });

  testWidgets('an unavailable descriptor keeps its place with the shared unavailable answer', (tester) async {
    await pumpTimeline(tester, [
      _generateImage('gen-1', mediaChar: 'a'),
      _generateImage('gen-2', mediaChar: 'b', availability: 'unavailable'),
    ]);
    await pumpFrames(tester);

    expect(find.byKey(const ValueKey('generated_picture_gen-1')), findsOneWidget);
    expect(find.byKey(const Key('view_image_no_longer_available')), findsOneWidget);
    expect(find.byKey(const ValueKey('generated_picture_gen-2')), findsNothing);
    expect(find.byKey(const ValueKey('generated_picture_loading_gen-2')), findsNothing);
    final slot = tester.getRect(find.byKey(const ValueKey('generated_picture_slot_gen-2')));
    expect(slot.height, greaterThan(100), reason: 'an unavailable slot keeps its shape');
    expect(loader.loads['b'], isNull, reason: 'a gone descriptor is never fetched');
  });

  testWidgets('a failed generated picture load shows the retry of the shared media surface', (tester) async {
    loader.failFirst.add('a');
    await pumpTimeline(tester, [_generateImage('gen-1', mediaChar: 'a')]);
    await pumpFrames(tester);

    expect(find.byKey(const ValueKey('generated_picture_gen-1')), findsNothing);
    expect(find.byKey(const ValueKey('generated_picture_retry_gen-1')), findsOneWidget);
    expect(find.textContaining("couldn't be loaded"), findsOneWidget);
    expect(loader.loads['a'], 1, reason: 'no automatic retry');

    await tester.tap(find.byKey(const ValueKey('generated_picture_retry_gen-1')));
    await pumpFrames(tester);
    expect(find.byKey(const ValueKey('generated_picture_gen-1')), findsOneWidget);
    expect(find.byKey(const ValueKey('generated_picture_retry_gen-1')), findsNothing);
    expect(loader.loads['a'], 2, reason: 'the retry reuses the same loader once');
  });

  testWidgets('one failure of three sits under the two pictures', (tester) async {
    await pumpTimeline(
      tester,
      [
        _generateImage('gen-1', mediaChar: 'a'),
        _generateImage('gen-2', status: EventStatus.error, error: 'quota reached'),
        _generateImage('gen-3', mediaChar: 'c'),
      ],
    );
    await tester.pumpAndSettle();

    final first = tester.getRect(find.byKey(const ValueKey('generated_picture_gen-1')));
    final third = tester.getRect(find.byKey(const ValueKey('generated_picture_gen-3')));
    final error = tester.getRect(find.byKey(const ValueKey('generated_picture_error_gen-2')));
    expect(third.center.dy, closeTo(first.center.dy, 1));
    expect(error.top, greaterThanOrEqualTo(first.bottom), reason: 'the error sits under the pictures');
    expect(find.byKey(const ValueKey('generated_picture_gen-2')), findsNothing);
    expect(find.byKey(const ValueKey('generated_picture_loading_gen-2')), findsNothing);
  });

  testWidgets('start, ask, allow: no frame before execution evidence, then the frame outside', (tester) async {
    final user = _user('user-1', 'draw me a forest');
    final shell = _tool('shell', 'shell_execute');
    final start = _generateImage('gen-1', status: EventStatus.running, toolCallId: 'call-gen-1', executionStarted: false);
    await pumpTimeline(
      tester,
      [user, shell, start],
      pending: [_permission('perm-1', 'call-gen-1')],
      size: const Size(390, 1400),
    );
    await pumpFrames(tester);

    expect(find.byKey(const ValueKey('pending_card:perm-1')), findsOneWidget);
    expect(find.byType(ToolGroupTile), findsOneWidget);
    expect(find.byType(GeneratedPicturesTile), findsNothing);
    expect(find.byKey(const ValueKey('generated_picture_loading_gen-1')), findsNothing);

    // The card is answered but no execution evidence has arrived yet: still no
    // frame, so a denial can never flash one.
    await tester.runAsync(() async {
      final ready = inputCubit.stream.firstWhere(
        (s) => s.effectivePendingSuspendedRequests.isEmpty,
      );
      sessionMessagesCubit.emitState(
        SessionMessagesState(
          activeSessionId: 'session-1',
          messages: [user, shell, start],
          nextMessageProviderId: 'p1',
          nextMessageModel: 'm1',
        ),
      );
      await ready;
    });
    await pumpFrames(tester);
    expect(find.byKey(const ValueKey('generated_picture_loading_gen-1')), findsNothing);
    expect(find.byType(GeneratedPicturesTile), findsNothing);

    // Positive execution evidence folds into the running call.
    messagesController.add([
      user,
      shell,
      _generateImage('gen-1', status: EventStatus.running, toolCallId: 'call-gen-1', executionStarted: true),
    ]);
    await pumpFrames(tester);
    expect(find.byKey(const ValueKey('generated_picture_loading_gen-1')), findsOneWidget);
    expect(find.byType(GeneratedPicturesTile), findsOneWidget);
    expect(find.byType(ToolGroupTile), findsNothing, reason: 'only the ordinary shell call is left');

    messagesController.add([user, shell, _generateImage('gen-1', mediaChar: 'a')]);
    await pumpFrames(tester);
    expect(find.byKey(const ValueKey('generated_picture_gen-1')), findsOneWidget);
    expect(find.byKey(const ValueKey('generated_picture_loading_gen-1')), findsNothing);
  });

  testWidgets('start, ask, deny: no frame ever appears and the refusal stands outside', (tester) async {
    final user = _user('user-1', 'draw me a forest');
    final start = _generateImage('gen-1', status: EventStatus.running, toolCallId: 'call-gen-1', executionStarted: false);
    await pumpTimeline(
      tester,
      [user, start],
      pending: [_permission('perm-1', 'call-gen-1')],
      size: const Size(390, 1400),
    );
    await pumpFrames(tester);
    expect(find.byKey(const ValueKey('generated_picture_loading_gen-1')), findsNothing);

    await tester.runAsync(() async {
      final ready = inputCubit.stream.firstWhere(
        (s) => s.effectivePendingSuspendedRequests.isEmpty,
      );
      sessionMessagesCubit.emitState(
        SessionMessagesState(
          activeSessionId: 'session-1',
          messages: [user, start],
          nextMessageProviderId: 'p1',
          nextMessageModel: 'm1',
        ),
      );
      await ready;
    });
    await pumpFrames(tester);
    expect(find.byKey(const ValueKey('generated_picture_loading_gen-1')), findsNothing);

    messagesController.add([
      user,
      _generateImage('gen-1', status: EventStatus.error, error: 'Permission to generate an image was denied.'),
    ]);
    await pumpFrames(tester);
    expect(find.byKey(const ValueKey('generated_picture_loading_gen-1')), findsNothing);
    expect(find.byKey(const ValueKey('generated_picture_error_gen-1')), findsOneWidget);
    expect(find.textContaining('Permission to generate an image was denied'), findsOneWidget);
  });

  testWidgets('no ask: the frame waits for the execution evidence', (tester) async {
    final user = _user('user-1', 'draw me a forest');
    final start = _generateImage('gen-1', status: EventStatus.running, toolCallId: 'call-gen-1', executionStarted: false);
    await pumpTimeline(tester, [user, start]);
    await pumpFrames(tester);
    expect(find.byKey(const ValueKey('generated_picture_loading_gen-1')), findsNothing);
    expect(find.byType(GeneratedPicturesTile), findsNothing);

    messagesController.add([
      user,
      _generateImage('gen-1', status: EventStatus.running, toolCallId: 'call-gen-1', executionStarted: true),
    ]);
    await pumpFrames(tester);
    expect(find.byKey(const ValueKey('generated_picture_loading_gen-1')), findsOneWidget);
    expect(find.byType(GeneratedPicturesTile), findsOneWidget);
  });

  testWidgets('opening a turn that already runs with the history marker reserves the frame', (tester) async {
    await pumpTimeline(tester, [
      _user('user-1', 'draw me a forest'),
      _generateImage('gen-1', status: EventStatus.running, toolCallId: 'call-gen-1', executionStarted: true),
    ]);
    await pumpFrames(tester);
    expect(find.byKey(const ValueKey('generated_picture_loading_gen-1')), findsOneWidget);
    expect(find.byType(GeneratedPicturesTile), findsOneWidget);
  });

  testWidgets('a cancelled call shows localized status and keeps raw output behind details', (tester) async {
    CanonicalEvent cancelled() => CanonicalEvent(
      id: 'gen-2',
      toolCallId: 'call-gen-2',
      kind: EventKind.toolCall,
      status: EventStatus.cancelled,
      sessionId: 'session-1',
      tool: {
        'name': 'generate_image',
        'input': jsonEncode({'prompt': 'a quiet forest', 'size': 'landscape'}),
        'output': 'Image generation was cancelled before a request was sent.',
      },
      timestamp: DateTime.utc(2026, 12, 31),
    );
    await pumpTimeline(
      tester,
      [_generateImage('gen-1', mediaChar: 'a'), cancelled(), _generateImage('gen-3', mediaChar: 'c')],
      locale: const Locale('ar'),
      size: const Size(390, 1100),
    );
    await tester.pumpAndSettle();

    final first = tester.getRect(find.byKey(const ValueKey('generated_picture_gen-1')));
    final third = tester.getRect(find.byKey(const ValueKey('generated_picture_gen-3')));
    expect(third.center.dy, closeTo(first.center.dy, 1), reason: 'the other pictures do not move');
    expect(find.byKey(const ValueKey('generated_picture_loading_gen-2')), findsNothing);
    expect(find.byKey(const ValueKey('generated_picture_gen-2')), findsNothing);
    final card = find.byKey(const ValueKey('generated_picture_cancelled_gen-2'));
    final rawOutput = find.textContaining('cancelled before a request was sent');
    final prompt = find.textContaining('a quiet forest');
    expect(find.descendant(of: card, matching: find.text('أُلغي توليد الصورة')), findsOneWidget);
    expect(rawOutput, findsNothing);
    expect(prompt, findsNothing);
    await tester.tap(find.byKey(const ValueKey('generated_picture_details_gen-2')));
    await tester.pumpAndSettle();
    expect(rawOutput, findsOneWidget);
    expect(prompt, findsOneWidget);
  });

  testWidgets('mixed ordinary tools and a generated picture: group keeps title and count', (tester) async {
    await pumpTimeline(tester, [
      _user('user-1', 'look and draw'),
      CanonicalEvent(
        id: 'view-1',
        kind: EventKind.toolCall,
        status: EventStatus.done,
        sessionId: 'session-1',
        tool: {'name': 'view_image', 'media': _media('a'), 'output': 'viewed'},
        timestamp: DateTime.utc(2026, 12, 31, 0, 1),
      ),
      _generateImage('gen-1', mediaChar: 'b'),
      _tool('read', 'file_read'),
    ]);
    await tester.pumpAndSettle();

    final group = tester.widget<ToolGroupTile>(find.byType(ToolGroupTile));
    expect(group.item.events.map((event) => event.id), ['view-1', 'read']);
    expect(group.item.toolSummary!.toolCounts.keys, isNot(contains('generate image')));
    expect(find.byKey(const ValueKey('tool_group_thumbnail_gen-1')), findsNothing);
    expect(find.byType(GeneratedPicturesTile), findsOneWidget);
    expect(
      tester.getRect(find.byKey(const ValueKey('generated_picture_gen-1'))).top,
      greaterThanOrEqualTo(tester.getRect(find.byType(ToolGroupTile)).bottom),
    );
  });

  testWidgets('a streaming update of the reply does not load a picture again', (tester) async {
    final messages = [_generateImage('gen-1'), _reply('answer-1', 'Look at this.')];
    await pumpTimeline(tester, messages);
    await tester.pumpAndSettle();
    expect(loader.loads['a'], 1);
    final before = tester.getRect(find.byKey(const ValueKey('generated_picture_gen-1')));

    messagesController.add([_generateImage('gen-1'), _reply('answer-1', 'Look at this. It is a quiet forest.')]);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(loader.loads['a'], 1, reason: 'streaming text never asks for the picture twice');
    expect(tester.getRect(find.byKey(const ValueKey('generated_picture_gen-1'))), before);
  });

  testWidgets('history events look the same as live ones', (tester) async {
    await pumpTimeline(tester, [_generateImage('gen-1', width: 1024, height: 1536)]);
    await tester.pumpAndSettle();
    final live = tester.getRect(find.byKey(const ValueKey('generated_picture_gen-1')));

    await pumpTimeline(
      tester,
      [
        _generateImage(
          'gen-1',
          rawInput: '{"prompt":"a quiet forest","size":"portrait","quality":"low"}',
          width: 1024,
          height: 1536,
          size: 'portrait',
          mediaChar: 'b',
        ),
      ],
    );
    await tester.pumpAndSettle();
    final history = tester.getRect(find.byKey(const ValueKey('generated_picture_gen-1')));
    expect(history, live);
  });
}
