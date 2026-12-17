import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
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
}

PendingSteerRecord _pendingRecord({
  PendingSteerState state = PendingSteerState.pending,
  int revision = 1,
  String? messageId,
  String? turnId,
  String? deliveryMode,
  List<Map<String, dynamic>> attachments = const [],
}) => PendingSteerRecord.fromJson({
  'session_id': 'session-1',
  'request_id': 'steer-1',
  'run_id': 'run-1',
  'generation': 2,
  'text': 'Steer with files',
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
