import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/data/repositories/view_image_media_repository.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/domain/models/pending_steer_record.dart';
import 'package:sanad_client/features/conversations/domain/models/stop_draft_recovery.dart';
import 'package:sanad_client/features/conversations/domain/stores/device_conversation_store.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/user_attachment_grid.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/user_message_tile.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

void main() {
  late DeviceConversationStore store;

  setUp(() {
    store = DeviceConversationStore()..activateSession('session-1');
  });

  tearDown(() {
    store.dispose();
  });

  testWidgets('pending steer row shows ordered image and file attachments before acceptance', (tester) async {
    store.applyPendingSteer(_pendingRecord(attachments: _attachments));

    final loader = _FakeAttachmentLoader();
    String? cancelledRequestId;
    await tester.pumpWidget(
      _localizedApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: SizedBox(
              width: 600,
              child: UserMessageTile(
                event: store.currentMessages.single,
                sessionId: 'session-1',
                attachmentMediaLoader: loader,
                onCancelPendingSteer: (requestId) async => cancelledRequestId = requestId,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Pending'), findsOneWidget);
    expect(find.byKey(const Key('user_attachment_grid')), findsOneWidget);
    expect(
      tester
          .widgetList<UserAttachmentCard>(find.byType(UserAttachmentCard))
          .map((card) => card.attachment.id)
          .toList(),
      ['image-1', 'file-1'],
    );
    expect(find.byKey(const ValueKey('user_attachment_image-1')), findsOneWidget);
    expect(find.byKey(const ValueKey('user_file_attachment_file-1')), findsOneWidget);
    expect(find.text('report.pdf'), findsOneWidget);
    expect(loader.loadedIds, ['image-1']);

    await tester.tap(find.byTooltip('Delete pending message'));
    await tester.pump();
    expect(cancelledRequestId, 'steer-1');
  });

  testWidgets('pending steer lifecycle-first delivery keeps row and thumbnail until canonical row', (tester) async {
    store.applyPendingSteer(_pendingRecord(attachments: _attachments));
    final loader = _FakeAttachmentLoader();
    await tester.pumpWidget(
      _localizedApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: SizedBox(
              width: 600,
              child: StreamBuilder<List<CanonicalEvent>>(
                stream: store.messages,
                initialData: store.currentMessages,
                builder: (context, snapshot) {
                  final messages = snapshot.data ?? const <CanonicalEvent>[];
                  if (messages.isEmpty) return const SizedBox.shrink();
                  return UserMessageTile(
                    event: messages.first,
                    sessionId: 'session-1',
                    attachmentMediaLoader: loader,
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('user_attachment_grid')), findsOneWidget);
    expect(find.byKey(const ValueKey('user_attachment_image-1')), findsOneWidget);
    expect(find.byKey(const ValueKey('user_file_attachment_file-1')), findsOneWidget);

    store.applyPendingSteer(
      _pendingRecord(
        state: PendingSteerState.delivered,
        revision: 2,
        messageId: 'message-1',
        turnId: 'turn-1',
        deliveryMode: 'user_row',
      ),
    );
    await tester.pumpAndSettle();

    expect(
      store.currentMessages.where((event) => event.requestId == 'steer-1').map((event) => event.id),
      ['user_steer-1'],
    );
    expect(find.byType(UserMessageTile), findsOneWidget);
    expect(find.byKey(const Key('user_attachment_grid')), findsOneWidget);
    expect(find.byKey(const ValueKey('user_attachment_image-1')), findsOneWidget);
    expect(find.byKey(const ValueKey('user_file_attachment_file-1')), findsOneWidget);
    expect(find.text('Pending'), findsNothing);

    final durable = CanonicalEvent(
      id: 'history:session-1:10:user_message:1',
      kind: EventKind.userMessage,
      text: 'Steer with files',
      timestamp: DateTime.utc(2026, 12, 17, 10),
      sessionId: 'session-1',
      runId: 'run-1',
      metadata: {
        'request_id': 'steer-1',
        'message_id': 'message-1',
        'turn_id': 'turn-1',
        'input_kind': 'root_turn',
        'replay_eligible': true,
        'attachments': _attachments,
      },
    );
    store.apply(durable);
    await tester.pumpAndSettle();

    expect(
      store.currentMessages.where((event) => event.requestId == 'steer-1').map((event) => event.id),
      [durable.id],
    );
    expect(find.byType(UserMessageTile), findsOneWidget);
    expect(find.byKey(const Key('user_attachment_grid')), findsOneWidget);
    expect(
      tester
          .widgetList<UserAttachmentCard>(find.byType(UserAttachmentCard))
          .map((card) => card.attachment.id)
          .toList(),
      ['image-1', 'file-1'],
    );
    expect(find.text('Pending'), findsNothing);
  });

  test('pending steer attachments survive hydration, reconnect, and delivered transition without duplicates', () {
    store.applyPendingSteer(_pendingRecord(attachments: _attachments));
    expect(store.currentMessages.single.userAttachments.map((item) => item.id), [
      'image-1',
      'file-1',
    ]);

    store.setHistory(const []);
    store.hydratePendingSteers([
      _pendingRecord(attachments: _attachments),
    ], sessionId: 'session-1');
    expect(store.currentMessages, hasLength(1));
    expect(store.currentMessages.single.userAttachments.map((item) => item.id), [
      'image-1',
      'file-1',
    ]);

    final reconnected = DeviceConversationStore()..activateSession('session-1');
    addTearDown(reconnected.dispose);
    reconnected.hydratePendingSteers([
      _pendingRecord(attachments: _attachments),
    ], sessionId: 'session-1');
    expect(reconnected.currentMessages.single.userAttachments.map((item) => item.id), [
      'image-1',
      'file-1',
    ]);

    final durable = CanonicalEvent(
      id: 'history:session-1:10:user_message:1',
      kind: EventKind.userMessage,
      text: 'Steer with files',
      timestamp: DateTime.utc(2026, 12, 17, 10),
      sessionId: 'session-1',
      runId: 'run-1',
      metadata: {
        'request_id': 'steer-1',
        'message_id': 'message-1',
        'turn_id': 'turn-1',
        'input_kind': 'root_turn',
        'replay_eligible': true,
        'attachments': _attachments,
      },
    );
    store.apply(durable);
    expect(
      store.currentMessages.where((event) => event.requestId == 'steer-1').map((event) => event.id),
      [durable.id],
    );
    expect(store.currentMessages.single.userAttachments.map((item) => item.id), [
      'image-1',
      'file-1',
    ]);

    store.applyPendingSteer(
      _pendingRecord(
        state: PendingSteerState.delivered,
        revision: 2,
        messageId: 'message-1',
        turnId: 'turn-1',
        deliveryMode: 'user_row',
        attachments: const [],
      ),
    );
    expect(
      store.currentMessages.where((event) => event.requestId == 'steer-1').map((event) => event.id),
      [durable.id],
    );
    expect(store.currentMessages.single.userAttachments.map((item) => item.id), [
      'image-1',
      'file-1',
    ]);
  });

  testWidgets('delivered pending steer attachment row renders one ordered grid', (tester) async {
    store.applyPendingSteer(_pendingRecord(attachments: _attachments));
    final durable = CanonicalEvent(
      id: 'history:session-1:10:user_message:1',
      kind: EventKind.userMessage,
      text: 'Steer with files',
      timestamp: DateTime.utc(2026, 12, 17, 10),
      sessionId: 'session-1',
      runId: 'run-1',
      metadata: {
        'request_id': 'steer-1',
        'message_id': 'message-1',
        'turn_id': 'turn-1',
        'input_kind': 'root_turn',
        'replay_eligible': true,
        'attachments': _attachments,
      },
    );
    store.apply(durable);
    store.applyPendingSteer(
      _pendingRecord(
        state: PendingSteerState.delivered,
        revision: 2,
        messageId: 'message-1',
        turnId: 'turn-1',
        deliveryMode: 'user_row',
        attachments: const [],
      ),
    );

    await tester.pumpWidget(
      _localizedApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: SizedBox(
              width: 600,
              child: UserMessageTile(
                event: store.currentMessages.single,
                sessionId: 'session-1',
                attachmentMediaLoader: _FakeAttachmentLoader(),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('user_attachment_grid')), findsOneWidget);
    expect(find.byKey(const ValueKey('user_attachment_image-1')), findsOneWidget);
    expect(find.byKey(const ValueKey('user_file_attachment_file-1')), findsOneWidget);
    expect(find.text('Pending'), findsNothing);
  });

  test('pending_delete recovery keeps text-only draft input and clears the pending row', () {
    store.applyPendingSteer(_pendingRecord(attachments: _attachments));
    expect(store.currentMessages.single.userAttachments.map((item) => item.id), [
      'image-1',
      'file-1',
    ]);

    final recovery = StopDraftRecovery.fromJson({
      'session_id': 'session-1',
      'stop_request_id': 'delete-cmd-1',
      'recovery_reason': 'pending_delete',
      'items': [
        {
          'request_id': 'steer-1',
          'source': 'pending_steer',
          'text': 'Steer with files',
          'received_at': '2026-12-17T10:00:00.000Z',
          'attachments': _attachments,
        },
      ],
    });
    store.applyStopRecovery(recovery);

    expect(recovery.inputs.single.requestId, 'steer-1');
    expect(recovery.inputs.single.text, 'Steer with files');
    expect(store.currentMessages.where((event) => event.kind == EventKind.userMessage), isEmpty);
  });

  testWidgets('pending steer Arabic text with image aligns text and grid right', (tester) async {
    store.applyPendingSteer(
      _pendingRecord(text: 'مرحبا بالعالم', attachments: [_attachments.first]),
    );
    final event = store.currentMessages.single;
    await _pumpMessageTile(tester, event);

    _expectImageAlignment(
      tester,
      eventId: event.id,
      text: 'مرحبا بالعالم',
      rtl: true,
    );
  });

  testWidgets('pending steer English text with image aligns text and grid left', (tester) async {
    store.applyPendingSteer(
      _pendingRecord(text: 'Hello world', attachments: [_attachments.first]),
    );
    final event = store.currentMessages.single;
    await _pumpMessageTile(tester, event);

    _expectImageAlignment(
      tester,
      eventId: event.id,
      text: 'Hello world',
      rtl: false,
    );
  });

  testWidgets('pending steer Arabic text-only keeps right alignment', (tester) async {
    store.applyPendingSteer(_pendingRecord(text: 'مرحبا بالعالم'));
    final event = store.currentMessages.single;
    await _pumpMessageTile(tester, event);

    _expectTextOnlyRight(tester, eventId: event.id, text: 'مرحبا بالعالم');
  });

  testWidgets('delivered user Arabic text with image aligns text and grid right', (tester) async {
    final event = _deliveredEvent(text: 'مرحبا بالعالم');
    await _pumpMessageTile(tester, event);

    _expectImageAlignment(
      tester,
      eventId: event.id,
      text: 'مرحبا بالعالم',
      rtl: true,
    );
  });

  testWidgets('delivered user English text with image aligns text and grid left', (tester) async {
    final event = _deliveredEvent(text: 'Hello world');
    await _pumpMessageTile(tester, event);

    _expectImageAlignment(
      tester,
      eventId: event.id,
      text: 'Hello world',
      rtl: false,
    );
  });

  testWidgets('delivered user Arabic text-only keeps right alignment', (tester) async {
    final event = _deliveredEvent(
      text: 'مرحبا بالعالم',
      withImage: false,
    );
    await _pumpMessageTile(tester, event);

    _expectTextOnlyRight(tester, eventId: event.id, text: 'مرحبا بالعالم');
  });
}

CanonicalEvent _deliveredEvent({
  required String text,
  bool withImage = true,
}) => CanonicalEvent(
  id: 'history:session-1:10:user_message:1',
  kind: EventKind.userMessage,
  text: text,
  timestamp: DateTime.utc(2026, 12, 17, 10),
  sessionId: 'session-1',
  runId: 'run-1',
  metadata: {
    'request_id': 'steer-1',
    'message_id': 'message-1',
    'turn_id': 'turn-1',
    'input_kind': 'root_turn',
    'replay_eligible': true,
    if (withImage) 'attachments': [_attachments.first],
  },
);

Future<void> _pumpMessageTile(
  WidgetTester tester,
  CanonicalEvent event,
) async {
  await tester.pumpWidget(
    _localizedApp(
      home: Scaffold(
        body: SizedBox(
          width: 600,
          child: UserMessageTile(
            event: event,
            sessionId: 'session-1',
            attachmentMediaLoader: _FakeAttachmentLoader(),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void _expectImageAlignment(
  WidgetTester tester, {
  required String eventId,
  required String text,
  required bool rtl,
}) {
  final gridFinder = find.byKey(const Key('user_attachment_grid'));
  expect(gridFinder, findsOneWidget);
  final cardFinder = find.byKey(const ValueKey('user_attachment_image-1'));
  expect(cardFinder, findsOneWidget);
  final gridRect = tester.getRect(gridFinder);
  final cardRect = tester.getRect(cardFinder);
  if (rtl) {
    expect(
      cardRect.right,
      closeTo(gridRect.right, 0.5),
      reason: 'RTL attachment grid starts at the right edge',
    );
  } else {
    expect(
      cardRect.left,
      closeTo(gridRect.left, 0.5),
      reason: 'LTR attachment grid starts at the left edge',
    );
  }

  final richFinder = find.descendant(
    of: find.byKey(Key('user_message_body:$eventId')),
    matching: find.byWidgetPredicate(
      (widget) =>
          widget is RichText && widget.text.toPlainText().contains(text),
    ),
  );
  expect(richFinder, findsOneWidget);
  final paragraph = tester.renderObject<RenderParagraph>(richFinder);
  final origin = tester.getTopLeft(richFinder);
  final boxes = paragraph.getBoxesForSelection(
    TextSelection(
      baseOffset: 0,
      extentOffset: paragraph.text.toPlainText().length,
    ),
  );
  expect(boxes, isNotEmpty);
  if (rtl) {
    final lineRight = origin.dx +
        boxes.map((box) => box.right).reduce((a, b) => a > b ? a : b);
    expect(
      lineRight,
      closeTo(gridRect.right, 2.0),
      reason: 'RTL message text ends at the same right edge as the grid',
    );
  } else {
    final lineLeft = origin.dx +
        boxes.map((box) => box.left).reduce((a, b) => a < b ? a : b);
    expect(
      lineLeft,
      closeTo(gridRect.left, 2.0),
      reason: 'LTR message text starts at the same left edge as the grid',
    );
  }
}

void _expectTextOnlyRight(
  WidgetTester tester, {
  required String eventId,
  required String text,
}) {
  expect(find.byKey(const Key('user_attachment_grid')), findsNothing);
  final bodyRect = tester.getRect(
    find.byKey(Key('user_message_body:$eventId')),
  );
  final richFinder = find.descendant(
    of: find.byKey(Key('user_message_body:$eventId')),
    matching: find.byWidgetPredicate(
      (widget) =>
          widget is RichText && widget.text.toPlainText().contains(text),
    ),
  );
  expect(richFinder, findsOneWidget);
  final paragraph = tester.renderObject<RenderParagraph>(richFinder);
  final origin = tester.getTopLeft(richFinder);
  final boxes = paragraph.getBoxesForSelection(
    TextSelection(
      baseOffset: 0,
      extentOffset: paragraph.text.toPlainText().length,
    ),
  );
  expect(boxes, isNotEmpty);
  final lineRight = origin.dx +
      boxes.map((box) => box.right).reduce((a, b) => a > b ? a : b);
  expect(
    bodyRect.right,
    greaterThan(tester.getRect(find.byType(UserMessageTile)).center.dx),
  );
  expect(
    lineRight,
    closeTo(bodyRect.right, 2.0),
    reason: 'Arabic text-only remains right-aligned',
  );
}

PendingSteerRecord _pendingRecord({
  PendingSteerState state = PendingSteerState.pending,
  int revision = 1,
  String? messageId,
  String? turnId,
  String? deliveryMode,
  String text = 'Steer with files',
  List<Map<String, dynamic>> attachments = const [],
}) => PendingSteerRecord.fromJson({
  'session_id': 'session-1',
  'request_id': 'steer-1',
  'run_id': 'run-1',
  'generation': 2,
  'text': text,
  'received_at': '2026-12-17T10:00:00.000Z',
  'updated_at': '2026-12-17T10:00:00.000Z',
  'state': state.name,
  'revision': revision,
  if (messageId != null) 'message_id': messageId,
  if (turnId != null) 'turn_id': turnId,
  if (deliveryMode != null) 'delivery_mode': deliveryMode,
  if (attachments.isNotEmpty) 'attachments': attachments,
});

final List<Map<String, dynamic>> _attachments = [
  {
    'schemaVersion': 1,
    'id': 'image-1',
    'safeName': 'photo.png',
    'mimeType': 'image/png',
    'sizeBytes': 68,
    'sha256': 'a' * 64,
    'kind': 'image',
    'mediaId': 'media-image-1',
    'status': 'available',
  },
  {
    'schemaVersion': 1,
    'id': 'file-1',
    'safeName': 'report.pdf',
    'mimeType': 'application/pdf',
    'sizeBytes': 128,
    'sha256': 'b' * 64,
    'kind': 'file',
    'mediaId': 'media-file-1',
    'status': 'available',
  },
];

Widget _localizedApp({required Widget home}) => MaterialApp(
  localizationsDelegates: AppLocalizations.localizationsDelegates,
  supportedLocales: AppLocalizations.supportedLocales,
  home: home,
);

class _FakeAttachmentLoader implements UserAttachmentMediaLoader {
  static final Uint8List _png = Uint8List.fromList(
    base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
    ),
  );

  final List<String> loadedIds = [];

  @override
  ViewImageMediaLoad loadAttachment({
    required UserMessageAttachment attachment,
    required String sessionId,
  }) {
    loadedIds.add(attachment.id);
    return ViewImageMediaLoad(
      bytes: Future.value(_png),
      cancel: () {},
    );
  }
}
