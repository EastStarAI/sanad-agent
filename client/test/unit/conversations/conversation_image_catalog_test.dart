import 'dart:collection';
import 'dart:typed_data';

import 'package:flutter/widgets.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/data/repositories/view_image_media_repository.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/media/conversation_image_catalog.dart';

void main() {
  group('ConversationImageCatalog', () {
    test('lists every picture of the conversation in event order and skips what is not a picture', () {
      final catalog = ConversationImageCatalog.fromEvents(_conversationEvents(), sessionId: 'session-1');

      expect(catalog.entries.map((entry) => entry.id), [
        ConversationImageCatalog.attachmentImageId('u1', 'photo-1'),
        ConversationImageCatalog.mediaImageId('v1'),
        ConversationImageCatalog.mediaImageId('v3'),
        ConversationImageCatalog.mediaImageId('s4'),
        ConversationImageCatalog.attachmentImageId('u5', 'photo-2'),
      ], reason: 'running rows without media, non-image attachments, and background copies are not pictures');

      expect(catalog.indexOf(ConversationImageCatalog.mediaImageId('v3')), 2);
      expect(catalog.indexOf('missing'), -1);

      final photo = catalog.entries.first;
      expect(photo.semanticLabel, attachedImageLightboxLabel('first.png'));
      expect(photo.preferredFileName, 'first.png');
      expect(photo.isMissing, isFalse);

      final tool = catalog.entries[1];
      expect(tool.semanticLabel, viewImageLightboxLabel);
      expect(tool.preferredFileName, isNull);
      expect(tool.isMissing, isFalse);

      expect(catalog.entries[2].isMissing, isTrue, reason: 'an unavailable descriptor is still a picture, and it is known gone');
      expect(catalog.entries[4].isMissing, isTrue, reason: 'an unavailable attachment is known gone');
    });

    testWidgets('does not scan event updates until a picture is opened', (tester) async {
      final events = _ReadCountingEvents(_conversationEvents());
      final updated = _ReadCountingEvents(_conversationEvents());

      Future<void> publish(List<CanonicalEvent> events) => tester.pumpWidget(
        ConversationImageCatalogHost(
          events: events,
          sessionId: 'session-1',
          viewImageMediaLoader: null,
          userAttachmentMediaLoader: null,
          child: const SizedBox(),
        ),
      );

      await publish(events);
      await publish(updated);
      expect(events.reads, 0);
      expect(updated.reads, 0);
    });

    test('starts no load until the viewer asks for one picture', () {
      final loader = _CountingLoader();
      final catalog = ConversationImageCatalog.fromEvents(_conversationEvents(), sessionId: 'session-1');
      final image = catalog.entries[1].lightboxImage(mediaLoader: loader, attachmentLoader: loader);

      expect(loader.mediaLoads, isEmpty, reason: 'listing pictures never loads one');
      expect(loader.attachmentLoads, isEmpty);

      image.load!();
      expect(loader.mediaLoads, [List.filled(64, 'a').join()], reason: 'only the asked picture loads, through the same loader');
      expect(catalog.entries[0].lightboxImage(mediaLoader: loader, attachmentLoader: loader).load, isNotNull);
      expect(loader.attachmentLoads, isEmpty);

      final missing = catalog.entries[2].lightboxImage(mediaLoader: loader, attachmentLoader: loader);
      expect(missing.load, isNull);
      expect(missing.knownMissing, isTrue);
    });
  });
}

List<CanonicalEvent> _conversationEvents() => [
  CanonicalEvent(
    id: 'u1',
    kind: EventKind.userMessage,
    text: 'look',
    sessionId: 'session-1',
    timestamp: DateTime.utc(2026, 12, 1),
    metadata: {
      'attachments': [
        _attachment('photo-1', kind: 'image', name: 'first.png'),
        _attachment('file-1', kind: 'file', mimeType: 'text/plain', name: 'notes.txt'),
      ],
    },
  ),
  _viewImage('v1', 'a'),
  _viewImage('v2-running', 'b', status: EventStatus.running, media: false),
  _viewImage('v3', 'c', availability: 'unavailable'),
  CanonicalEvent(
    id: 'shell',
    kind: EventKind.toolCall,
    status: EventStatus.done,
    sessionId: 'session-1',
    tool: const {'name': 'shell_execute', 'output': 'done'},
    timestamp: DateTime.utc(2026, 12, 1),
  ),
  CanonicalEvent(
    id: 'v1-background',
    kind: EventKind.toolCall,
    status: EventStatus.done,
    sessionId: 'session-1',
    tool: {
      'name': 'view_image',
      'media': _mediaJson('a'),
    },
    metadata: const {'origin_kind': 'background_result'},
    timestamp: DateTime.utc(2026, 12, 1),
  ),
  CanonicalEvent(
    id: 's4',
    kind: EventKind.toolCall,
    status: EventStatus.done,
    sessionId: 'session-1',
    tool: {'name': 'system_screenshot', 'output': 'saved', 'media': _mediaJson('d')},
    timestamp: DateTime.utc(2026, 12, 1),
  ),
  CanonicalEvent(
    id: 'u5',
    kind: EventKind.userMessage,
    text: 'and this',
    sessionId: 'session-1',
    timestamp: DateTime.utc(2026, 12, 1),
    metadata: {
      'attachments': [_attachment('photo-2', kind: 'image', name: 'second.png', status: 'unavailable')],
    },
  ),
];

CanonicalEvent _viewImage(
  String id,
  String mediaChar, {
  EventStatus status = EventStatus.done,
  String availability = 'available',
  bool media = true,
}) => CanonicalEvent(
  id: id,
  kind: EventKind.toolCall,
  status: status,
  sessionId: 'session-1',
  tool: {
    'name': 'view_image',
    'output': 'Image Size: 1x1.',
    if (media) 'media': _mediaJson(mediaChar, availability: availability),
  },
  timestamp: DateTime.utc(2026, 12, 1),
);

Map<String, dynamic> _mediaJson(String mediaChar, {String availability = 'available'}) => {
  'media_id': List.filled(64, mediaChar).join(),
  'name': 'view-image.png',
  'mime_type': 'image/png',
  'width': 1,
  'height': 1,
  'availability': availability,
};

Map<String, dynamic> _attachment(
  String id, {
  required String kind,
  required String name,
  String mimeType = 'image/png',
  String status = 'available',
}) => {
  'schemaVersion': 1,
  'id': id,
  'safeName': name,
  'mimeType': mimeType,
  'sizeBytes': 68,
  'sha256': 'a' * 64,
  'kind': kind,
  'mediaId': 'media-$id',
  'status': status,
};

class _ReadCountingEvents extends ListBase<CanonicalEvent> {
  _ReadCountingEvents(this._events);

  final List<CanonicalEvent> _events;
  int reads = 0;

  @override
  int get length => _events.length;

  @override
  set length(int value) => throw UnsupportedError('read-only');

  @override
  CanonicalEvent operator [](int index) {
    reads++;
    return _events[index];
  }

  @override
  void operator []=(int index, CanonicalEvent value) => throw UnsupportedError('read-only');
}

class _CountingLoader implements ViewImageMediaLoader, UserAttachmentMediaLoader {
  final List<String> mediaLoads = [];
  final List<String> attachmentLoads = [];

  @override
  ViewImageMediaLoad load({required ViewImageMedia media, required String sessionId}) {
    mediaLoads.add(media.mediaId);
    return ViewImageMediaLoad(bytes: Future.value(Uint8List(0)), cancel: () {});
  }

  @override
  ViewImageMediaLoad loadAttachment({required UserMessageAttachment attachment, required String sessionId}) {
    attachmentLoads.add(attachment.id);
    return ViewImageMediaLoad(bytes: Future.value(Uint8List(0)), cancel: () {});
  }
}
