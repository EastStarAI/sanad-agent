import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:sanad_client/features/conversations/data/repositories/view_image_media_repository.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/conversation_input/composer_attachment_rail.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/media/conversation_image_catalog.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/media/image_lightbox.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

/// 72 pt cover tiles for every viewed picture of a tool group, under its row.
class ToolGroupMediaThumbnails extends StatelessWidget {
  const ToolGroupMediaThumbnails({super.key, required this.events, this.viewImageMediaLoader});

  final List<CanonicalEvent> events;
  final ViewImageMediaLoader? viewImageMediaLoader;

  @override
  Widget build(BuildContext context) {
    final pictures = events.where(_showsThumbnail).toList(growable: false);
    if (pictures.isEmpty) return const SizedBox.shrink();
    return SizedBox(
      width: double.infinity,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
        child: Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final event in pictures)
              _ToolGroupMediaThumbnail(
                key: ValueKey('tool_group_media_${event.id}'),
                event: event,
                loader: viewImageMediaLoader,
              ),
          ],
        ),
      ),
    );
  }
}

bool _showsThumbnail(CanonicalEvent event) {
  if (event.kind != EventKind.toolCall || (event.toolName != 'view_image' && event.toolName != 'show_image') || event.isError) return false;
  if (event.status == EventStatus.running) return true;
  final media = event.viewImageMedia;
  return media != null && media.isAvailable && (event.sessionId ?? '').isNotEmpty;
}

class _ToolGroupMediaThumbnail extends StatefulWidget {
  const _ToolGroupMediaThumbnail({super.key, required this.event, required this.loader});

  final CanonicalEvent event;
  final ViewImageMediaLoader? loader;

  @override
  State<_ToolGroupMediaThumbnail> createState() => _ToolGroupMediaThumbnailState();
}

class _ToolGroupMediaThumbnailState extends State<_ToolGroupMediaThumbnail> {
  ViewImageMediaLoad? _load;

  @override
  void initState() {
    super.initState();
    _startLoad();
  }

  @override
  void didUpdateWidget(covariant _ToolGroupMediaThumbnail oldWidget) {
    super.didUpdateWidget(oldWidget);
    final previous = oldWidget.event;
    final event = widget.event;
    if (previous.viewImageMedia?.mediaId != event.viewImageMedia?.mediaId ||
        previous.viewImageMedia?.isAvailable != event.viewImageMedia?.isAvailable ||
        previous.sessionId != event.sessionId ||
        previous.status != event.status ||
        previous.isError != event.isError) {
      _load?.cancel();
      _startLoad();
    }
  }

  void _startLoad() {
    _load = null;
    final event = widget.event;
    if (!_showsThumbnail(event) || event.status == EventStatus.running) return;
    _load = (widget.loader ?? ViewImageMediaRepository.local()).load(
      media: event.viewImageMedia!,
      sessionId: event.sessionId!,
    );
  }

  @override
  void dispose() {
    _load?.cancel();
    super.dispose();
  }

  BorderRadius get _radius => BorderRadius.circular(ComposerAttachmentRail.tileRadius);

  Widget _tile(BuildContext context, {Key? key, required Widget child}) {
    final colors = Theme.of(context).colorScheme;
    return Container(
      key: key,
      width: ComposerAttachmentRail.tileSize,
      height: ComposerAttachmentRail.tileSize,
      foregroundDecoration: BoxDecoration(
        borderRadius: _radius,
        border: Border.all(color: colors.outline.withValues(alpha: 0.20)),
      ),
      child: ClipRRect(
        borderRadius: _radius,
        child: ColoredBox(color: colors.surfaceContainerHighest, child: child),
      ),
    );
  }

  Widget _loadingTile(BuildContext context) => _tile(
    context,
    key: ValueKey('tool_group_thumbnail_loading_${widget.event.id}'),
    child: const Center(
      child: SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2)),
    ),
  );

  Widget _pictureTile(BuildContext context, Uint8List bytes) {
    const size = ComposerAttachmentRail.tileSize;
    final pixels = (size * MediaQuery.devicePixelRatioOf(context)).ceil();
    return Semantics(
      button: true,
      label: AppLocalizations.of(context)!.openViewImagePreview,
      child: InkWell(
        key: ValueKey('tool_group_thumbnail_${widget.event.id}'),
        borderRadius: _radius,
        onTap: () => showConversationImageLightbox(
          context,
          imageId: ConversationImageCatalog.mediaImageId(widget.event.id),
          self: LightboxImage(semanticLabel: viewImageLightboxLabel, cachedBytes: bytes),
          dialogKey: const Key('view_image_lightbox'),
          closeKey: const Key('view_image_lightbox_close'),
        ),
        child: _tile(
          context,
          child: Image(
            image: ResizeImage(MemoryImage(bytes), width: pixels, height: pixels, policy: ResizeImagePolicy.fit),
            fit: BoxFit.cover,
            gaplessPlayback: true,
            width: size,
            height: size,
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final event = widget.event;
    if (!_showsThumbnail(event)) return const SizedBox.shrink();
    if (event.status == EventStatus.running) return _loadingTile(context);
    final load = _load;
    if (load == null) return const SizedBox.shrink();
    return FutureBuilder<Uint8List>(
      future: load.bytes,
      initialData: load.cachedBytes,
      builder: (context, snapshot) {
        if (snapshot.hasError) return const SizedBox.shrink();
        final bytes = snapshot.data;
        return bytes == null ? _loadingTile(context) : _pictureTile(context, bytes);
      },
    );
  }
}
