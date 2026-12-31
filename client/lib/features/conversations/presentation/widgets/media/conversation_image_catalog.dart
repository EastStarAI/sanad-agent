import 'package:flutter/widgets.dart';
import 'package:sanad_client/features/conversations/data/repositories/view_image_media_repository.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/media/image_lightbox.dart';

/// The one wording of a tool picture's full-size view.
const String viewImageLightboxLabel = 'View Image full-size preview';

/// The one wording of an attached picture's full-size view.
String attachedImageLightboxLabel(String safeName) => 'Full-size attached image $safeName';

/// One picture of a conversation, before any bytes are loaded.
final class ConversationImageEntry {
  const ConversationImageEntry._({
    required this.id,
    required this.sessionId,
    required this.media,
    required this.attachment,
  });

  final String id;
  final String sessionId;
  final ViewImageMedia? media;
  final UserMessageAttachment? attachment;

  String get semanticLabel =>
      attachment == null ? viewImageLightboxLabel : attachedImageLightboxLabel(attachment!.safeName);

  /// Download name hint: the attachment's safe name; tool pictures keep the
  /// timestamp default.
  String? get preferredFileName => attachment?.safeName;

  /// The descriptor already states this picture is gone.
  bool get isMissing => sessionId.isEmpty || !(media?.isAvailable ?? attachment!.isAvailable);

  /// The viewer's image: bytes start only when the viewer asks for them, and
  /// through the same loader the picture's card uses.
  LightboxImage lightboxImage({
    required ViewImageMediaLoader? mediaLoader,
    required UserAttachmentMediaLoader? attachmentLoader,
  }) {
    final media = this.media;
    final attachment = this.attachment;
    if (isMissing) {
      return LightboxImage(semanticLabel: semanticLabel, preferredFileName: preferredFileName, knownMissing: true);
    }
    return LightboxImage(
      semanticLabel: semanticLabel,
      preferredFileName: preferredFileName,
      load: () => media != null
          ? (mediaLoader ?? ViewImageMediaRepository.local()).load(media: media, sessionId: sessionId)
          : (attachmentLoader ?? ViewImageMediaRepository.local()).loadAttachment(
              attachment: attachment!,
              sessionId: sessionId,
            ),
    );
  }
}

/// Every picture of one conversation, in conversation order.
///
/// Built from the session's event list, never from the mounted cards, so rows
/// the lazy message list has not built still join the viewer's list. Members
/// are completed media tool rows (`view_image`, media-bearing
/// `system_screenshot`) and the images of user attachments, in the order the
/// events hold them; non-image attachments, running rows without media, and
/// the machine-origin copies of moved calls are not members.
final class ConversationImageCatalog {
  ConversationImageCatalog._(this.entries);

  factory ConversationImageCatalog.fromEvents(List<CanonicalEvent> events, {String? sessionId}) {
    final entries = <ConversationImageEntry>[];
    final ids = <String>{};
    void add(ConversationImageEntry entry) {
      if (ids.add(entry.id)) entries.add(entry);
    }

    for (final event in events) {
      if (event.isBackgroundResult) continue;
      final eventSession = event.sessionId ?? sessionId ?? '';
      final media = event.viewImageMedia;
      if (media != null && event.kind == EventKind.toolCall && event.rendersAsMediaCard) {
        add(
          ConversationImageEntry._(
            id: mediaImageId(event.id),
            sessionId: eventSession,
            media: media,
            attachment: null,
          ),
        );
      }
      if (event.kind != EventKind.userMessage) continue;
      for (final attachment in event.userAttachments) {
        if (!attachment.isImage) continue;
        add(
          ConversationImageEntry._(
            id: attachmentImageId(event.id, attachment.id),
            sessionId: eventSession,
            media: null,
            attachment: attachment,
          ),
        );
      }
    }
    return ConversationImageCatalog._(List.unmodifiable(entries));
  }

  static const String _prefix = 'conversation-image';

  /// The catalog identity of a media tool row's picture.
  static String mediaImageId(String eventId) => '$_prefix:media:$eventId';

  /// The catalog identity of one image attachment of a user message.
  static String attachmentImageId(String eventId, String attachmentId) => '$_prefix:attachment:$eventId:$attachmentId';

  final List<ConversationImageEntry> entries;

  int get length => entries.length;

  int indexOf(String id) => entries.indexWhere((entry) => entry.id == id);
}

/// Publishes the current conversation's picture catalog and the image loaders
/// its cards and the viewer share.
class ConversationImageCatalogScope extends InheritedWidget {
  const ConversationImageCatalogScope({
    super.key,
    required this.readCatalog,
    required this.viewImageMediaLoader,
    required this.userAttachmentMediaLoader,
    required super.child,
  });

  final ConversationImageCatalog Function() readCatalog;
  final ViewImageMediaLoader? viewImageMediaLoader;
  final UserAttachmentMediaLoader? userAttachmentMediaLoader;

  static ConversationImageCatalogScope? maybeOf(BuildContext context) =>
      context.getInheritedWidgetOfExactType<ConversationImageCatalogScope>();

  /// The conversation's pictures with [self] in its own slot, or just [self]
  /// when this conversation does not hold [imageId].
  ({List<LightboxImage> images, int index}) open(String imageId, LightboxImage self) {
    final catalog = readCatalog();
    final index = catalog.indexOf(imageId);
    if (index < 0) return (images: [self], index: 0);
    final images = [
      for (final entry in catalog.entries)
        entry.lightboxImage(mediaLoader: viewImageMediaLoader, attachmentLoader: userAttachmentMediaLoader),
    ]..[index] = self;
    return (images: List.unmodifiable(images), index: index);
  }

  @override
  bool updateShouldNotify(ConversationImageCatalogScope oldWidget) =>
      readCatalog != oldWidget.readCatalog ||
      viewImageMediaLoader != oldWidget.viewImageMediaLoader ||
      userAttachmentMediaLoader != oldWidget.userAttachmentMediaLoader;
}

/// Opens [showImageLightbox] on the conversation's pictures at [imageId].
///
/// The list is snapshotted when the viewer opens, so pictures that arrive while
/// it is open never move the shown one. Outside a [ConversationImageCatalogScope]
/// the pressed picture opens alone.
Future<void> showConversationImageLightbox(
  BuildContext context, {
  required String imageId,
  required LightboxImage self,
  required Key dialogKey,
  required Key closeKey,
}) {
  final scope = ConversationImageCatalogScope.maybeOf(context);
  final opening = scope?.open(imageId, self) ?? (images: [self], index: 0);
  return showImageLightbox(
    context,
    images: opening.images,
    initialIndex: opening.index,
    dialogKey: dialogKey,
    closeKey: closeKey,
  );
}

/// Keeps one [ConversationImageCatalog] for the conversation's loaded events
/// and publishes it with the shared image loaders around the timeline.
class ConversationImageCatalogHost extends StatefulWidget {
  const ConversationImageCatalogHost({
    super.key,
    required this.events,
    required this.sessionId,
    required this.viewImageMediaLoader,
    required this.userAttachmentMediaLoader,
    required this.child,
  });

  final List<CanonicalEvent> events;
  final String? sessionId;
  final ViewImageMediaLoader? viewImageMediaLoader;
  final UserAttachmentMediaLoader? userAttachmentMediaLoader;
  final Widget child;

  @override
  State<ConversationImageCatalogHost> createState() => _ConversationImageCatalogHostState();
}

class _ConversationImageCatalogHostState extends State<ConversationImageCatalogHost> {
  ConversationImageCatalog? _catalog;

  ConversationImageCatalog _readCatalog() =>
      _catalog ??= ConversationImageCatalog.fromEvents(widget.events, sessionId: widget.sessionId);

  @override
  void didUpdateWidget(covariant ConversationImageCatalogHost oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(widget.events, oldWidget.events) || widget.sessionId != oldWidget.sessionId) _catalog = null;
  }

  @override
  Widget build(BuildContext context) => ConversationImageCatalogScope(
    readCatalog: _readCatalog,
    viewImageMediaLoader: widget.viewImageMediaLoader,
    userAttachmentMediaLoader: widget.userAttachmentMediaLoader,
    child: widget.child,
  );
}
